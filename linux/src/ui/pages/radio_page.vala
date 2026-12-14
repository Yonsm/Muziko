namespace Muziko {

    /**
     * 电台页：多音源切换、国家地区筛选、分类/榜单切换、搜索历史、直播流验证与添加/.json 导入。
     */
    public class RadioPage : Gtk.Box {
        private PlaybackController controller;
        private MuzikoClient client;
        private Gtk.Box src_box;
        private HashTable<string, Gtk.Button> src_buttons = new HashTable<string, Gtk.Button> (str_hash, str_equal);
        private Gtk.Button btn_src_public;
        private Gtk.Popover region_pop;
        private Gtk.ScrolledWindow? region_scroll = null;
        private Gtk.Box? region_list_box = null;
        private Gtk.Button? region_active_btn = null;
        private bool region_pop_unparented = false;
        private ServiceSummary summary = new ServiceSummary ();
        private string[] enabled_sources = {};
        private SearchBox filter_entry;
        private ChipsBar cat_chips;
        private Gtk.Box list_box;

        private GenericArray<TrackItem> all_radios = new GenericArray<TrackItem> ();
        private GenericArray<TrackItem> search_results = new GenericArray<TrackItem> ();
        private GenericArray<TrackItem> visible_radios = new GenericArray<TrackItem> ();
        private GenericArray<RadioBoard> boards = new GenericArray<RadioBoard> ();
        private GenericArray<CountryOption> countries = new GenericArray<CountryOption> ();
        private string active_cat = "";
        private string active_board = "";
        private bool search_mode = false;
        private bool suppress_filter_change = false;
        private bool loaded = false;
        private uint req_seq = 0;
        private int col_count = 1;
        public signal void loading_changed (bool loading);
        public void cancel_loading () { req_seq++; loading_changed (false); if (all_radios.length == 0) show_empty ("已取消加载"); }

        public int radio_count { get { return (int) all_radios.length; } }

        public signal void list_actions_changed (bool has_tracks);

        private bool alive = true;
        private ulong[] sig_ids = {};
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

        public override void dispose () {
            alive = false;
            foreach (ulong hid in sig_ids) {
                if (hid > 0) controller.disconnect (hid);
            }
            sig_ids = {};
            if (!region_pop_unparented) {
                region_pop_unparented = true;
                region_pop.unparent ();
            }
            base.dispose ();
        }

        public RadioPage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.client = new MuzikoClient ();

            var top_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            top_row.add_css_class ("mz-search-bar");

            src_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            src_box.add_css_class ("mz-seg-box");
            btn_src_public = new Gtk.Button.with_label ("全球 ▾");
            btn_src_public.add_css_class ("mz-chip");
            region_pop = new Gtk.Popover ();
            region_pop.set_parent (btn_src_public);
            btn_src_public.clicked.connect (() => {
                string rid = summary.feed_region_id ("radio");
                if (rid.length == 0) return;
                if (controller.user_store.radio_source == rid) {
                    if (region_scroll == null) rebuild_country_dropdown ();
                    update_region_popover_height ();
                    region_pop.popup ();
                    scroll_region_to_active ();
                } else {
                    switch_source (rid);
                }
            });
            top_row.append (src_box);

            filter_entry = new SearchBox ("电台或链接");
            filter_entry.search_changed.connect (() => {
                if (suppress_filter_change) return;
                if (filter_entry.text.length == 0 && search_mode) {
                    search_mode = false;
                    search_results = new GenericArray<TrackItem> ();
                    render_cats ();
                }
                render_radios ();
            });
            filter_entry.activate.connect (discover_radios);
            filter_entry.history_selected.connect ((kw) => {
                filter_entry.text = kw;
                discover_radios ();
            });
            filter_entry.clear_history_requested.connect (() => {
                controller.user_store.clear_radio_history ();
                render_history ();
            });

            top_row.append (filter_entry);
            append (top_row);

            cat_chips = new ChipsBar (true);
            cat_chips.item_selected.connect ((id) => {
                if (id == "__search_res__") return;
                leave_search ();
                if (summary.feed_is_remote ("radio", controller.user_store.radio_source)) {
                    load_public_board (id);
                } else {
                    active_cat = id;
                    render_cats ();
                    render_radios ();
                }
            });
            append (cat_chips);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.vexpand = true;
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            sync_source_ui ();
            render_history ();

            sig_ids += ctrl.track_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playback_state_changed.connect (sync_playing_rows);
            sig_ids += ctrl.personal_updated.connect (() => {
                render_history ();
            });
        }

        public void set_summary (ServiceSummary sum) {
            req_seq++;
            loading_changed (false);
            summary = sum;
            all_radios = new GenericArray<TrackItem> ();
            search_results = new GenericArray<TrackItem> ();
            visible_radios = new GenericArray<TrackItem> ();
            boards = new GenericArray<RadioBoard> ();
            countries = new GenericArray<CountryOption> ();
            active_cat = "";
            active_board = "";
            search_mode = false;
            if (filter_entry.text.length > 0) {
                suppress_filter_change = true;
                filter_entry.text = "";
                suppress_filter_change = false;
            }
            string[] arr = new string[sum.radio_sources.length];
            for (int i = 0; i < sum.radio_sources.length; i++) arr[i] = sum.radio_sources[i];
            loaded = false;
            set_enabled_sources (arr);
        }

        public void set_enabled_sources (string[] sources) {
            var valid = new GenericArray<string> ();
            foreach (var raw in sources) {
                var s = raw;
                if (s.length == 0) continue;
                bool dup = false;
                for (int i = 0; i < valid.length; i++) {
                    if (valid[i] == s) { dup = true; break; }
                }
                if (!dup) valid.add (s);
            }
            string[] next = new string[valid.length];
            for (int i = 0; i < valid.length; i++) next[i] = valid[i];
            enabled_sources = next;

            bool cur_ok = false;
            foreach (var s in enabled_sources) {
                if (s == controller.user_store.radio_source) { cur_ok = true; break; }
            }
            if (!cur_ok && enabled_sources.length > 0) {
                controller.user_store.radio_source = enabled_sources[0];
                controller.user_store.save ();
            }
            rebuild_source_buttons ();
            sync_source_ui ();
        }

        private void rebuild_source_buttons () {
            Gtk.Widget? child = src_box.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                src_box.remove (child);
                child = next;
            }
            src_buttons.remove_all ();
            string rid = summary.feed_region_id ("radio");
            bool has_region = false;
            foreach (var s in enabled_sources) {
                if (rid.length > 0 && s == rid) {
                    has_region = true;
                    continue;
                }
                var btn = new Gtk.Button.with_label (summary.radio_source_label (s));
                btn.add_css_class ("mz-chip");
                string target = s;
                btn.clicked.connect (() => switch_source (target));
                src_buttons.insert (s, btn);
                src_box.append (btn);
            }
            if (has_region) {
                src_buttons.insert (rid, btn_src_public);
                src_box.append (btn_src_public);
            }
        }

        public void ensure_loaded (bool force = false) {
            if (loaded && !force) return;
            loaded = true;
            sync_source_ui ();
            render_history ();
            string cur = controller.user_store.radio_source;
            if (summary.feed_is_remote ("radio", cur)) {
                string rid = summary.feed_region_id ("radio");
                load_public_board ((rid.length > 0 && cur == rid) ? active_board : "");
            } else {
                load_builtin_radios ();
            }
        }

        public bool has_tracks () {
            return visible_radios.length > 0;
        }

        public GenericArray<TrackItem> current_tracks () {
            return visible_radios;
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (visible_radios.length > 0) render_radios ();
        }

        private bool has_enabled_source (string key) {
            foreach (var s in enabled_sources) {
                if (s == key) return true;
            }
            return false;
        }

        private string current_country_label () {
            var code = controller.user_store.radio_country;
            var name = region_display_name (code, true);
            if (code.length > 0 && name == code.up ()) {
                for (uint i = 0; i < countries.length; i++) {
                    if (countries[i].id.up () == name && countries[i].name.length > 0) return countries[i].name;
                }
            }
            return name;
        }

        private void update_region_popover_height () {
            if (region_scroll == null) return;
            int avail = 420;
            var win = this.get_root () as Gtk.Window;
            if (win != null) {
                int win_h = win.get_height ();
                if (win_h > 0) {
                    Graphene.Rect bounds;
                    if (btn_src_public.compute_bounds (win, out bounds)) {
                        int below = win_h - (int) (bounds.origin.y + bounds.size.height) - 128;
                        int above = (int) bounds.origin.y - 48;
                        avail = int.min (420, int.max (220, int.max (below, above)));
                    } else {
                        avail = int.min (420, int.max (220, win_h - 200));
                    }
                }
            }
            region_scroll.max_content_height = avail;
        }

        private void sync_source_ui () {
            string cur = controller.user_store.radio_source;
            string rid = summary.feed_region_id ("radio");
            src_box.visible = enabled_sources.length > 1 || (rid.length > 0 && has_enabled_source (rid));
            btn_src_public.label = @"$(current_country_label ()) ▾";
            bool multi = enabled_sources.length > 1;
            src_buttons.foreach ((id, btn) => {
                set_chip_active (btn, multi && id == cur);
            });
            if (rid.length > 0 && has_enabled_source (rid) && region_scroll == null) rebuild_country_dropdown ();
        }

        private static void set_chip_active (Gtk.Button btn, bool active) {
            if (active) {
                btn.add_css_class ("active");
            } else {
                btn.remove_css_class ("active");
            }
        }

        private void switch_source (string src) {
            string rid = summary.feed_region_id ("radio");
            controller.user_store.radio_source = src;
            controller.user_store.save ();
            leave_search ();
            search_results = new GenericArray<TrackItem> ();
            boards = new GenericArray<RadioBoard> ();
            active_board = "";
            sync_source_ui ();
            if (summary.feed_is_remote ("radio", src)) {
                load_public_board (active_board);
            } else {
                load_builtin_radios ();
            }
        }

        private void load_builtin_radios () {
            uint seq = ++req_seq;
            show_empty ("正在加载网络电台...");
            loading_changed (true);
            new Thread<void> ("muziko-radios", () => {
                try {
                    var list = client.fetch_radios ();
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        all_radios = list;
                        var subs = controller.user_store.radio_subs;
                        for (int i = 0; i < subs.length; i++) {
                            bool exists = false;
                            for (int j = 0; j < all_radios.length; j++) {
                                if (all_radios[j].canonical_key () == subs[i].canonical_key () ||
                                    (subs[i].url.length > 0 && all_radios[j].url == subs[i].url)) {
                                    exists = true;
                                    break;
                                }
                            }
                            if (!exists) all_radios.add (subs[i].copy ());
                        }
                        render_cats ();
                        render_radios ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        loaded = false;
                        show_error (err, () => load_builtin_radios ());
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void load_public_board (string board_id) {
            string src = controller.user_store.radio_source;
            string rid = summary.feed_region_id ("radio");
            bool is_region = rid.length > 0 && src == rid;
            active_board = board_id;
            leave_search ();
            search_results = new GenericArray<TrackItem> ();
            string req_board = active_board;
            string country = is_region ? controller.user_store.radio_country : src;
            uint seq = ++req_seq;
            show_empty ("正在加载电台榜...");
            loading_changed (true);
            new Thread<void> ("muziko-radio-boards", () => {
                try {
                    var res = client.fetch_radio_boards (req_board, 0, country);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (res.boards.length > 0) {
                            boards = res.boards;
                            bool board_ok = false;
                            for (int i = 0; i < boards.length; i++) {
                                if (boards[i].id == active_board) { board_ok = true; break; }
                            }
                            if (!board_ok) {
                                active_board = res.boards[0].id;
                            }
                        }
                        if (is_region && res.countries.length > 0) {
                            countries = res.countries;
                            rebuild_country_dropdown ();
                        }
                        for (int i = 0; i < res.stations.length; i++) {
                            var s = res.stations[i];
                            if (s.source.length == 0) s.source = src;
                            if (is_region && s.country.length == 0) s.country = controller.user_store.radio_country;
                        }
                        all_radios = res.stations;
                        sync_source_ui ();
                        render_cats ();
                        render_radios ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (all_radios.length == 0) loaded = false;
                        show_error (err, () => load_public_board (board_id));
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void scroll_region_to_active () {
            if (region_scroll == null || region_list_box == null || region_active_btn == null) return;
            var sc = region_scroll;
            var lb = region_list_box;
            var btn = region_active_btn;
            Timeout.add (30, () => {
                if (!alive || !region_pop.visible) return Source.REMOVE;
                Graphene.Rect bounds = Graphene.Rect.zero ();
                if (btn.compute_bounds (lb, out bounds)) {
                    var adj = sc.vadjustment;
                    double target = bounds.origin.y + (bounds.size.height * 0.5) - (adj.page_size * 0.45);
                    adj.value = target.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                }
                return Source.REMOVE;
            });
        }

        private void rebuild_country_dropdown () {
            var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            list.margin_top = 4; list.margin_bottom = 4; list.margin_start = 4; list.margin_end = 4;
            region_list_box = list;
            region_active_btn = null;
            if (countries.length > 0) {
                bool has_global = false;
                for (uint i = 0; i < countries.length; i++) {
                    if (countries[i].id == "") { has_global = true; break; }
                }
                if (!has_global) {
                    var gb = TrackRow.make_menu_btn (region_display_name ("", true), false, null, "");
                    if (controller.user_store.radio_country == "") {
                        gb.add_css_class ("accent");
                        region_active_btn = gb;
                    }
                    gb.clicked.connect (() => {
                        region_pop.popdown ();
                        controller.user_store.radio_country = "";
                        controller.user_store.save ();
                        sync_source_ui ();
                        rebuild_country_dropdown ();
                        if (controller.user_store.radio_source == summary.feed_region_id ("radio")) load_public_board (active_board);
                    });
                    list.append (gb);
                }
                for (uint i = 0; i < countries.length; i++) {
                    var cid = countries[i].id;
                    var mapped = region_display_name (cid, true);
                    var cname = (cid.length > 0 && mapped == cid.up () && countries[i].name.length > 0) ? countries[i].name : mapped;
                    var b = TrackRow.make_menu_btn (cname, false, null, cid);
                    if (cid == controller.user_store.radio_country) {
                        b.add_css_class ("accent");
                        region_active_btn = b;
                    }
                    b.clicked.connect (() => {
                        region_pop.popdown ();
                        controller.user_store.radio_country = cid;
                        controller.user_store.save ();
                        sync_source_ui ();
                        rebuild_country_dropdown ();
                        if (controller.user_store.radio_source == summary.feed_region_id ("radio")) load_public_board (active_board);
                    });
                    list.append (b);
                }
            } else {
                var fallback = summary.feed_regions ("radio");
                for (uint i = 0; i < fallback.length; i++) {
                    var cid = fallback[i];
                    var cname = region_display_name (cid, true);
                    var b = TrackRow.make_menu_btn (cname, false, null, cid);
                    if (cid == controller.user_store.radio_country) {
                        b.add_css_class ("accent");
                        region_active_btn = b;
                    }
                    b.clicked.connect (() => {
                        region_pop.popdown ();
                        controller.user_store.radio_country = cid;
                        controller.user_store.save ();
                        sync_source_ui ();
                        rebuild_country_dropdown ();
                        if (controller.user_store.radio_source == summary.feed_region_id ("radio")) load_public_board (active_board);
                    });
                    list.append (b);
                }
            }
            region_scroll = new Gtk.ScrolledWindow () { max_content_height = 480, propagate_natural_height = true, hscrollbar_policy = Gtk.PolicyType.NEVER };
            region_scroll.child = list;
            update_region_popover_height ();
            region_pop.child = region_scroll;
        }

        private void discover_radios () {
            var q = filter_entry.text.strip ();
            if (q.length == 0) {
                controller.toast_requested ("请输入电台关键词或粘贴电台地址", true);
                return;
            }
            string country = controller.user_store.radio_country;
            bool has_url = q.contains ("http://") || q.contains ("https://");
            uint seq = ++req_seq;
            loading_changed (true);
            if (!has_url) {
                search_mode = true;
                search_results = new GenericArray<TrackItem> ();
                render_cats ();
                show_empty ("正在搜索...");
            } else {
                controller.toast_requested ("正在解析电台…", false);
            }
            new Thread<void> ("muziko-radio-resolve", () => {
                try {
                    var res = client.resolve_radio_input (q, country);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (res.mode == "list" || res.mode == "single") {
                            search_mode = false;
                            filter_entry.text = "";
                            for (int i = (int) res.list.length - 1; i >= 0; i--) {
                                var st = res.list[i];
                                bool exists = false;
                                for (int j = 0; j < all_radios.length; j++) {
                                    if (all_radios[j].url == st.url) { exists = true; break; }
                                }
                                if (!exists) all_radios.insert (0, st);
                                if (res.mode == "single") {
                                    if (!controller.user_store.is_radio_subscribed (st.canonical_key (), st.url)) {
                                        controller.user_store.toggle_radio_sub (st);
                                        controller.personal_updated ();
                                    }
                                }
                            }
                            render_cats ();
                            render_radios ();
                            controller.toast_requested (res.mode == "single" && res.list.length > 0 ? @"已收藏电台：$(res.list[0].title)" : @"已导入 $(res.list.length) 个电台", false);
                            return Source.REMOVE;
                        }
                        controller.user_store.push_radio_history (q);
                        render_history ();
                        search_mode = true;
                        search_results = res.list;
                        render_cats ();
                        render_radios ();
                        controller.toast_requested (res.list.length == 0 ? "未发现新电台" : @"已发现 $(res.list.length) 个电台", res.list.length == 0);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (search_mode || (all_radios.length == 0 && search_results.length == 0)) {
                            show_error (err, () => discover_radios ());
                        } else {
                            controller.toast_requested (err.length > 0 ? err : "操作失败", true);
                        }
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void render_history () {
            filter_entry.set_history (controller.user_store.radio_hist);
        }

        private void render_cats () {
            var items = new GenericArray<ChipItem> ();
            if (search_mode) {
                items.add (new ChipItem ("__search_res__", @"搜索结果 · $(search_results.length)", true));
            }
            if (summary.feed_is_remote ("radio", controller.user_store.radio_source)) {
                for (int i = 0; i < boards.length; i++) {
                    items.add (new ChipItem (boards[i].id, boards[i].name, !search_mode && boards[i].id == active_board));
                }
                cat_chips.set_items (items);
                return;
            }
            string[] order = { "音乐", "国际", "交通", "新闻", "文艺", "综合" };
            var counts = new HashTable<string, int> (str_hash, str_equal);
            var extras = new GenericArray<string> ();
            for (int i = 0; i < all_radios.length; i++) {
                var c = all_radios[i].category.length > 0 ? all_radios[i].category : "综合";
                if (!counts.contains (c)) {
                    bool in_order = false;
                    foreach (var o in order) if (o == c) { in_order = true; break; }
                    if (!in_order) extras.add (c);
                }
                counts.insert (c, counts.lookup (c) + 1);
            }
            items.add (new ChipItem ("", @"全部 ($(all_radios.length))", !search_mode && active_cat == ""));
            foreach (var c in order) {
                int n = counts.lookup (c);
                if (n > 0) items.add (new ChipItem (c, @"$c ($n)", !search_mode && active_cat == c));
            }
            for (int i = 0; i < extras.length; i++) {
                var c = extras[i];
                int n = counts.lookup (c);
                if (n > 0) items.add (new ChipItem (c, @"$c ($n)", !search_mode && active_cat == c));
            }
            cat_chips.set_items (items);
        }

        private void sync_playing_rows () {
            if (alive) TrackRow.sync_rows (rendered_rows, controller);
        }

        private void render_radios () {
            TrackRow.clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            visible_radios = new GenericArray<TrackItem> ();
            if (search_mode) {
                for (int i = 0; i < search_results.length; i++) visible_radios.add (search_results[i]);
            } else {
                var kw = filter_entry.text.strip ().down ();
                bool is_non_builtin = summary.feed_is_remote ("radio", controller.user_store.radio_source);
                for (int i = 0; i < all_radios.length; i++) {
                    var r = all_radios[i];
                    var cat = r.category.length > 0 ? r.category : "综合";
                    if (!is_non_builtin && active_cat.length > 0 && cat != active_cat) continue;
                    if (kw.length > 0 && !r.title.down ().contains (kw) && !cat.down ().contains (kw) && !r.subtitle ().down ().contains (kw)) continue;
                    visible_radios.add (r);
                }
            }

            list_actions_changed (visible_radios.length > 0);
            if (visible_radios.length == 0) {
                show_empty (search_mode ? "未找到匹配的电台" : "没有匹配的电台");
                return;
            }

            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;

            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            for (int i = 0; i < visible_radios.length; i++) {
                var item = visible_radios[i];

                var line = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                line.hexpand = true;
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    controller.user_store.is_radio_subscribed (item.canonical_key (), item.url),
                    "",
                    controller,
                    false,
                    false,
                    i + 1
                );
                int row_idx = i;
                row.play_requested.connect (() => {
                    var single = new GenericArray<TrackItem> ();
                    single.add (visible_radios[row_idx]);
                    controller.play_list (single, 0);
                });
                rendered_rows.add (row);
                line.append (row);

                grid.attach (line, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
        }


        private void show_error (string msg, owned TrackRow.RowAction? on_retry = null) {
            TrackRow.clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            list_actions_changed (false);
            list_box.append (TrackRow.make_error_box (msg, (owned) on_retry));
        }

        private void show_empty (string msg) {
            TrackRow.clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            var lbl = new Gtk.Label (msg);
            lbl.add_css_class ("mz-muted");
            lbl.margin_top = 48;
            lbl.margin_bottom = 48;
            list_box.append (lbl);
        }

        public void focus_search () { filter_entry.grab_focus (); }

        private void leave_search () {
            if (!search_mode) return;
            search_mode = false;
            suppress_filter_change = true;
            filter_entry.text = "";
            suppress_filter_change = false;
        }

        public bool exit_search () {
            if (!search_mode && filter_entry.text.length == 0) return false;
            search_mode = false;
            search_results = new GenericArray<TrackItem> ();
            filter_entry.text = "";
            render_cats ();
            render_radios ();
            return true;
        }
    }
}

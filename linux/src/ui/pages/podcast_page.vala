namespace Muziko {

    /**
     * 播客页（与 Web/Apple/Android/Windows 对齐两级结构）：
     * - 目录层：子源切换、国家地区筛选、分类榜、搜索历史、频道列表（行内保留 ▶ 进入并智能续播）
     * - 单集层：返回栏、只看未听过滤、收藏频道与单集列表
     */
    public class PodcastPage : Gtk.Box {

        private PlaybackController controller;
        private MuzikoClient client;
        private Gtk.Box browse_box;
        private Gtk.Box src_box;
        private Gtk.Button btn_src_builtin;
        private Gtk.Button btn_src_public;
        private Gtk.Popover region_pop;
        private bool region_pop_unparented = false;
        private ServiceSummary summary = new ServiceSummary ();
        private GenericArray<string> enabled_sources = new GenericArray<string> ();
        private Gtk.SearchEntry search_entry;
        private ChipsBar hist_chips;
        private ChipsBar board_chips;
        private Gtk.Box list_box;

        private GenericArray<PodcastBoard> boards = new GenericArray<PodcastBoard> ();
        private GenericArray<PodcastFeed> feeds = new GenericArray<PodcastFeed> ();
        private string active_genre = "";
        private string loading_feed_url = "";
        private bool loaded = false;
        private uint req_seq = 0;
        private int col_count = 1;

        public signal void loading_changed (bool loading);
        public signal void list_actions_changed (bool has_tracks);
        public signal void open_queue_requested ();

        public int feed_count { get { return (int) feeds.length; } }

        private bool alive = true;
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

        public void cancel_loading () {
            req_seq++;
            bool was_feed = loading_feed_url.length > 0;
            loading_feed_url = "";
            loading_changed (false);
            if (feeds.length == 0) show_empty ("已取消加载");
            else if (was_feed) render_feeds ();
        }

        public override void dispose () {
            alive = false;
            if (!region_pop_unparented) {
                region_pop_unparented = true;
                region_pop.unparent ();
            }
            base.dispose ();
        }

        public PodcastPage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.client = new MuzikoClient ();

            // 目录层工具栏
            browse_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            var top_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            top_row.add_css_class ("mz-search-bar");

            src_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            src_box.add_css_class ("mz-seg-box");
            btn_src_builtin = new Gtk.Button.with_label ("精选");
            btn_src_builtin.add_css_class ("mz-chip");
            btn_src_builtin.clicked.connect (() => {
                string target = enabled_sources.length > 0 ? enabled_sources[0] : "";
                for (int i = 0; i < enabled_sources.length; i++) {
                    if (!summary.feed_is_remote ("podcast", enabled_sources[i])) { target = enabled_sources[i]; break; }
                }
                switch_source (target);
            });
            btn_src_public = new Gtk.Button.with_label ("中国 ▾");
            btn_src_public.add_css_class ("mz-chip");
            region_pop = new Gtk.Popover ();
            region_pop.set_parent (btn_src_public);
            rebuild_region_popover ();
            btn_src_public.clicked.connect (() => {
                string rid = summary.feed_region_id ("podcast");
                if (rid.length == 0) return;
                if (controller.user_store.podcast_source == rid) {
                    region_pop.popup ();
                } else {
                    switch_source (rid);
                }
            });
            src_box.append (btn_src_builtin);
            src_box.append (btn_src_public);
            top_row.append (src_box);

            search_entry = new Gtk.SearchEntry ();
            search_entry.placeholder_text = "播客或网址";
            search_entry.hexpand = true;
            search_entry.add_css_class ("mz-search-entry");
            search_entry.activate.connect (discover_podcasts);

            top_row.append (search_entry);
            browse_box.append (top_row);

            hist_chips = new ChipsBar (false);
            hist_chips.visible = false;
            hist_chips.item_selected.connect ((id) => {
                if (id == "__clear__") {
                    controller.user_store.clear_podcast_history ();
                    render_history ();
                    return;
                }
                search_entry.text = id;
                discover_podcasts ();
            });
            browse_box.append (hist_chips);

            board_chips = new ChipsBar (true);
            board_chips.visible = false;
            board_chips.item_selected.connect ((id) => load_public_board (id));
            browse_box.append (board_chips);
            append (browse_box);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.vexpand = true;
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            sync_source_ui ();
            render_history ();

            ctrl.track_changed.connect ((_) => { if (alive) render_feeds (); });
            ctrl.personal_updated.connect (() => {
                if (alive) render_history ();
            });
        }

        public void set_summary (ServiceSummary sum) {
            summary = sum;
            set_enabled_sources (sum.podcast_sources);
            loaded = false;
        }

        public void set_enabled_sources (GenericArray<string> list) {
            enabled_sources = new GenericArray<string> ();
            for (int i = 0; i < list.length; i++) enabled_sources.add (list[i]);
            bool cur_ok = false;
            for (int i = 0; i < enabled_sources.length; i++) {
                if (enabled_sources[i] == controller.user_store.podcast_source) { cur_ok = true; break; }
            }
            if (!cur_ok && enabled_sources.length > 0) {
                controller.user_store.podcast_source = enabled_sources[0];
                controller.user_store.save ();
            }
            sync_source_ui ();
        }

        public void ensure_loaded (bool force = false) {
            if (loaded && !force) return;
            loaded = true;
            sync_source_ui ();
            render_history ();
            if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) {
                load_public_board (active_genre);
            } else {
                load_builtin_feeds ();
            }
        }

        public void open_feed (PodcastFeed feed, bool open_queue = true) {
            var cur = controller.current_track ();
            var q = controller.user_store.queue;
            if (cur != null && cur.kind == "podcast" && cur.feed_url.length > 0 && cur.feed_url == feed.url && q.length > 1) {
                bool all_same = true;
                for (int i = 0; i < q.length; i++) if (q[i].kind != "podcast" || q[i].feed_url != feed.url) { all_same = false; break; }
                if (all_same) {
                    if (open_queue) open_queue_requested ();
                    else controller.toggle_play ();
                    return;
                }
            }
            load_feed (feed, open_queue);
        }

        public bool has_tracks () { return false; }
        public GenericArray<TrackItem> current_tracks () { return new GenericArray<TrackItem> (); }

        public void play_current_or_first () {
            if (feeds.length > 0) open_feed (feeds[0], false);
            else controller.toast_requested ("暂无可播放内容", false);
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (feeds.length > 0) render_feeds ();
        }

        private string current_country_label () {
            return region_display_name (controller.user_store.podcast_country, false);
        }

        private void rebuild_region_popover () {
            var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            list.margin_top = 4; list.margin_bottom = 4; list.margin_start = 4; list.margin_end = 4;
            var regions = summary.feed_regions ("podcast");
            for (uint i = 0; i < regions.length; i++) {
                string cid = regions[i];
                string cname = region_display_name (cid, false);
                var b = TrackRow.make_menu_btn (cname, false, null, cid);
                if (cid == controller.user_store.podcast_country) b.add_css_class ("accent");
                b.clicked.connect (() => {
                    region_pop.popdown ();
                    controller.user_store.podcast_country = cid;
                    controller.user_store.save ();
                    sync_source_ui ();
                    if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) load_public_board (active_genre);
                });
                list.append (b);
            }
            var sc = new Gtk.ScrolledWindow () { max_content_height = 300, propagate_natural_height = true, hscrollbar_policy = Gtk.PolicyType.NEVER };
            sc.child = list;
            region_pop.child = sc;
        }

        private void sync_source_ui () {
            string rid = summary.feed_region_id ("podcast");
            string local_id = "";
            bool has_p = false;
            for (int i = 0; i < enabled_sources.length; i++) {
                if (rid.length > 0 && enabled_sources[i] == rid) has_p = true;
                else if (local_id.length == 0) local_id = enabled_sources[i];
            }
            btn_src_builtin.visible = local_id.length > 0;
            if (local_id.length > 0) btn_src_builtin.label = summary.podcast_source_label (local_id);
            btn_src_public.visible = has_p;
            btn_src_public.label = @"$(current_country_label ()) ▾";
            src_box.visible = enabled_sources.length > 1 || has_p;
            bool multi = (local_id.length > 0) && has_p;
            bool is_pub = summary.feed_is_remote ("podcast", controller.user_store.podcast_source);
            if (multi && is_pub) btn_src_public.add_css_class ("active"); else btn_src_public.remove_css_class ("active");
            if (multi && !is_pub) btn_src_builtin.add_css_class ("active"); else btn_src_builtin.remove_css_class ("active");
            board_chips.visible = is_pub && boards.length > 0;
            rebuild_region_popover ();
        }

        private void switch_source (string src) {
            controller.user_store.podcast_source = src;
            controller.user_store.save ();
            sync_source_ui ();
            if (summary.feed_is_remote ("podcast", src)) {
                load_public_board (active_genre);
            } else {
                load_builtin_feeds ();
            }
        }

        private void load_builtin_feeds () {
            uint seq = ++req_seq;
            show_empty ("正在加载播客频道...");
            loading_changed (true);
            new Thread<void> ("muziko-podcasts", () => {
                try {
                    var list = client.fetch_podcasts ();
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        feeds = list;
                        var subs = controller.user_store.podcast_subs;
                        for (int i = 0; i < subs.length; i++) {
                            bool exists = false;
                            for (int j = 0; j < feeds.length; j++) {
                                if (feeds[j].url == subs[i].url) { exists = true; break; }
                            }
                            if (!exists) feeds.add (subs[i]);
                        }
                        render_feeds ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        loaded = false;
                        show_empty (@"加载播客失败：$err");
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void load_public_board (string genre) {
            active_genre = genre;
            string country = controller.user_store.podcast_country;
            uint seq = ++req_seq;
            show_empty ("正在加载播客榜...");
            loading_changed (true);
            new Thread<void> ("muziko-pod-boards", () => {
                try {
                    var res = client.fetch_podcast_boards (genre, 20, country);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (res.boards.length > 0) boards = res.boards;
                        feeds = res.feeds;
                        render_board_chips ();
                        render_feeds ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (feeds.length == 0) loaded = false;
                        show_empty (@"加载播客榜失败：$err");
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void discover_podcasts () {
            var q = search_entry.text;
            if (q.length == 0) {
                controller.toast_requested ("请输入播客关键词或粘贴订阅地址", true);
                return;
            }
            string country = controller.user_store.podcast_country;
            uint seq = ++req_seq;
            show_empty ("正在解析播客...");
            loading_changed (true);
            new Thread<void> ("muziko-pod-resolve", () => {
                try {
                    var res = client.resolve_podcast_input (q, country);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (res.mode == "single" && res.feed != null) {
                            search_entry.text = "";
                            controller.user_store.add_podcast_sub (res.feed);
                            controller.personal_updated ();
                            feeds.insert (0, res.feed);
                            render_feeds ();
                            controller.toast_requested (@"已收藏播客：$(res.feed.name)", false);
                            if (res.episodes.length > 0) {
                                controller.play_list (res.episodes, pick_resume_index (res.episodes));
                                open_queue_requested ();
                            }
                            return Source.REMOVE;
                        }
                        if (res.mode == "list") search_entry.text = "";
                        else { controller.user_store.push_podcast_history (q); render_history (); }
                        if (res.list.length == 0) {
                            controller.toast_requested ("未发现相关播客", true);
                            render_feeds ();
                            return Source.REMOVE;
                        }
                        feeds = res.list;
                        controller.toast_requested (res.mode == "list" ? @"已导入 $(res.list.length) 个播客频道" : @"已发现 $(res.list.length) 个播客频道", false);
                        render_feeds ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        controller.toast_requested (@"操作失败：$err", true);
                        render_feeds ();
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void render_history () {
            var hist = controller.user_store.podcast_hist;
            if (hist.length == 0) {
                hist_chips.visible = false;
                return;
            }
            var items = new GenericArray<ChipItem> ();
            for (int i = 0; i < hist.length; i++) {
                items.add (new ChipItem (hist[i], hist[i], false));
            }
            items.add (new ChipItem ("__clear__", "清空历史", false));
            hist_chips.set_items (items);
            hist_chips.visible = true;
        }

        private void render_board_chips () {
            if (!summary.feed_is_remote ("podcast", controller.user_store.podcast_source) || boards.length == 0) {
                board_chips.visible = false;
                return;
            }
            var items = new GenericArray<ChipItem> ();
            for (int i = 0; i < boards.length; i++) {
                items.add (new ChipItem (boards[i].id, boards[i].name, boards[i].id == active_genre));
            }
            board_chips.set_items (items);
            board_chips.visible = true;
        }

        private void render_feeds () {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            list_actions_changed (feeds.length > 0);
            if (feeds.length == 0) {
                show_empty ("暂无播客频道，试试上方关键词发现");
                return;
            }
            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;
            for (int i = 0; i < feeds.length; i++) {
                var f = feeds[i];
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
                row.add_css_class ("mz-row");
                row.hexpand = true;

                row.append (new CoverImage (f.pic, 46, false, "podcast"));

                var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                info.hexpand = true;
                info.valign = Gtk.Align.CENTER;
                var title_lbl = new Gtk.Label (f.name);
                title_lbl.xalign = 0.0f;
                title_lbl.ellipsize = Pango.EllipsizeMode.END;
                title_lbl.add_css_class ("mz-row-title");
                var sub_lbl = new Gtk.Label (f.category.length > 0 ? f.category : "播客频道");
                sub_lbl.xalign = 0.0f;
                sub_lbl.ellipsize = Pango.EllipsizeMode.END;
                sub_lbl.add_css_class ("mz-row-sub");
                info.append (title_lbl);
                info.append (sub_lbl);
                var click = new Gtk.GestureClick ();
                click.button = Gdk.BUTTON_PRIMARY;
                var feed_open = f;
                click.released.connect (() => open_feed (feed_open, true));
                info.add_controller (click);
                row.append (info);

                if (f.url.length > 0 && loading_feed_url == f.url) {
                    var sp = new Gtk.Spinner ();
                    sp.spinning = true;
                    sp.set_size_request (34, 34);
                    sp.valign = Gtk.Align.CENTER;
                    sp.add_css_class ("mz-accent-spinner");
                    row.append (sp);
                } else {
                    var play_btn = new Gtk.Button.from_icon_name ("mz-play-symbolic");
                    play_btn.add_css_class ("mz-icon-btn");
                    play_btn.valign = Gtk.Align.CENTER;
                    play_btn.tooltip_text = "播放播客";
                    var feed_play = f;
                    play_btn.clicked.connect (() => open_feed (feed_play, false));
                    row.append (play_btn);
                }

                var feed_menu = f;
                var rclick = new Gtk.GestureClick ();
                rclick.button = Gdk.BUTTON_SECONDARY;
                rclick.pressed.connect ((n_press, x, y) => {
                    var pop = new Gtk.Popover ();
                    pop.has_arrow = false;
                    pop.set_parent (row);
                    pop.pointing_to = { (int) x, (int) y, 1, 1 };
                    pop.closed.connect (() => pop.unparent ());
                    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                    box.margin_top = 6; box.margin_bottom = 6; box.margin_start = 6; box.margin_end = 6;
                    var b_play = TrackRow.make_menu_btn ("立即播放", false, "mz-play-symbolic");
                    b_play.clicked.connect (() => { pop.popdown (); open_feed (feed_menu, false); });
                    bool subbed = controller.user_store.is_podcast_subscribed (feed_menu.url);
                    var b_sub = TrackRow.make_menu_btn (subbed ? "取消订阅" : "订阅频道", false, subbed ? "mz-heart-fill-symbolic" : "mz-heart-symbolic");
                    b_sub.clicked.connect (() => {
                        pop.popdown ();
                        bool added = controller.user_store.toggle_podcast_sub (feed_menu);
                        controller.toast_requested (added ? @"已订阅：$(feed_menu.name)" : @"已取消订阅：$(feed_menu.name)", false);
                        controller.personal_updated ();
                    });
                    box.append (b_play); box.append (b_sub);
                    pop.child = box;
                    pop.popup ();
                });
                row.add_controller (rclick);

                grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
        }

        private int pick_resume_index (GenericArray<TrackItem> list) {
            if (list.length == 0) return 0;
            var hist = controller.user_store.history;
            for (int h = 0; h < hist.length; h++) {
                var hk = hist[h].canonical_key ();
                for (int i = 0; i < list.length; i++) {
                    if (list[i].canonical_key () == hk) {
                        var prog = controller.user_store.progress.lookup (hk);
                        if (prog == null || !prog.played) return i;
                    }
                }
            }
            for (int i = 0; i < list.length; i++) {
                var prog = controller.user_store.progress.lookup (list[i].canonical_key ());
                if (prog == null || !prog.played) return i;
            }
            return 0;
        }

        private void load_feed (PodcastFeed feed, bool open_queue = true) {
            req_seq++;
            uint seq = req_seq;
            loading_feed_url = feed.url;
            render_feeds ();
            loading_changed (true);

            new Thread<void> ("muziko-pod-ep", () => {
                try {
                    var list = client.fetch_podcast_episodes (feed);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_feed_url = "";
                        loading_changed (false);
                        if (list.length == 0) {
                            for (uint i = 0; i < feeds.length; i++) if (feeds[i].url == feed.url) { feeds.remove_index (i); break; }
                            controller.toast_requested ("该播客暂无内容，已隐藏", false);
                            render_feeds ();
                            return Source.REMOVE;
                        }
                        render_feeds ();
                        controller.play_list (list, pick_resume_index (list));
                        if (open_queue) open_queue_requested ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_feed_url = "";
                        loading_changed (false);
                        render_feeds ();
                        controller.toast_requested (@"节目加载失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }
            var cur_key = cur != null ? cur.canonical_key () : "";
            for (int i = 0; i < list.length; i++) {
                var ep = list[i];
                var prog = controller.user_store.progress.lookup (ep.canonical_key ());
                bool finished = prog != null && prog.played;
                string badge = finished ? "已听" : ((prog != null && prog.position > 5.0)
                    ? @"续播 $(format_time (prog.position))"
                    : "播客");
                var row = new TrackRow (
                    ep,
                    cur_key.length > 0 && cur_key == ep.canonical_key (),
                    controller.is_track_favorite (ep),
                    badge,
                    controller,
                    false,
                    false,
                    i + 1
                );
                int row_idx = i;
                row.play_requested.connect (() => controller.play_list (list, row_idx));
                rendered_rows.add (row);
                grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
        }

        private void show_empty (string msg) {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            var wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 10) { halign = Gtk.Align.CENTER, margin_top = 48, margin_bottom = 48 };
            var lbl = new Gtk.Label (msg); lbl.add_css_class ("mz-muted"); wrap.append (lbl);
            list_box.append (wrap);
        }

        public void focus_search () { search_entry.grab_focus (); }

        public bool exit_search () {
            if (search_entry.text.length == 0) return false;
            search_entry.text = "";
            ensure_loaded (true);
            return true;
        }

        private static void clear_box (Gtk.Box box) {
            Gtk.Widget? child = box.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                box.remove (child);
                child = next;
            }
        }
    }
}

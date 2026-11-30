namespace Muziko {

    /**
     * 播客页：子源切换、国家地区筛选、分类榜、搜索历史、频道订阅收藏、RSS/.json 列表导入与只看未听过滤。
     */
    public class PodcastPage : Gtk.Box {

        private PlaybackController controller;
        private MuzikoClient client;
        private Gtk.Box src_box;
        private Gtk.Button btn_src_builtin;
        private Gtk.Button btn_src_public;
        private Gtk.Popover region_pop;
        private bool region_pop_unparented = false;
        private ServiceSummary summary = new ServiceSummary ();
        private GenericArray<string> enabled_sources = new GenericArray<string> ();
        private Gtk.SearchEntry search_entry;
        private Gtk.ToggleButton btn_unheard;
        private Gtk.Button btn_sub;
        private ChipsBar hist_chips;
        private ChipsBar board_chips;
        private ChipsBar feed_chips;
        private Gtk.Box list_box;

        private GenericArray<PodcastBoard> boards = new GenericArray<PodcastBoard> ();
        private GenericArray<PodcastFeed> feeds = new GenericArray<PodcastFeed> ();
        private PodcastFeed? active_feed = null;
        private GenericArray<TrackItem> episodes = new GenericArray<TrackItem> ();
        private string active_genre = "";
        private bool unheard_only = false;
        private bool loaded = false;
        private uint req_seq = 0;
        private int col_count = 1;
        public signal void loading_changed (bool loading);
        public void cancel_loading () { req_seq++; loading_changed (false); if (episodes.length == 0 && feeds.length == 0) show_empty ("已取消加载"); }

        public int feed_count { get { return (int) feeds.length; } }

        public signal void add_to_playlist_requested (TrackItem track);
        public signal void list_actions_changed (bool has_tracks);

        private bool alive = true;
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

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

            var top_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);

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

            var search_wrap = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            search_wrap.add_css_class ("mz-search-bar");
            search_wrap.hexpand = true;

            search_entry = new Gtk.SearchEntry ();
            search_entry.placeholder_text = "播客或网址";
            search_entry.hexpand = true;
            search_entry.add_css_class ("mz-search-entry");
            search_entry.activate.connect (discover_podcasts);
            search_wrap.append (search_entry);

            var btn_discover = new Gtk.Button.with_label ("搜索");
            btn_discover.add_css_class ("mz-btn-primary");
            btn_discover.clicked.connect (discover_podcasts);

            btn_sub = new Gtk.Button.with_label ("收藏频道");
            btn_sub.add_css_class ("mz-btn-soft");
            btn_sub.visible = false;
            btn_sub.clicked.connect (() => {
                if (active_feed == null) return;
                bool added = controller.user_store.toggle_podcast_sub (active_feed);
                controller.personal_updated ();
                update_sub_button ();
                controller.toast_requested (added ? @"已收藏播客：$(active_feed.name)" : @"已取消收藏：$(active_feed.name)", false);
            });

            btn_unheard = new Gtk.ToggleButton ();
            var unheard_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            unheard_box.append (new Gtk.Image.from_icon_name ("view-filter-symbolic"));
            unheard_box.append (new Gtk.Label ("未听"));
            btn_unheard.child = unheard_box;
            btn_unheard.add_css_class ("mz-btn-soft");
            btn_unheard.visible = false;
            btn_unheard.toggled.connect (() => {
                unheard_only = btn_unheard.active;
                if (unheard_only) btn_unheard.add_css_class ("active");
                else btn_unheard.remove_css_class ("active");
                render_episodes ();
            });

            top_row.append (search_wrap);
            top_row.append (btn_discover);
            top_row.append (btn_unheard);
            top_row.append (btn_sub);
            append (top_row);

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
            append (hist_chips);

            board_chips = new ChipsBar (true);
            board_chips.visible = false;
            board_chips.item_selected.connect ((id) => load_public_board (id));
            append (board_chips);

            feed_chips = new ChipsBar (true);
            feed_chips.item_selected.connect (on_feed_selected);
            append (feed_chips);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            sync_source_ui ();
            render_history ();

            ctrl.track_changed.connect (sync_playing_rows);
            ctrl.playback_state_changed.connect (sync_playing_rows);
            ctrl.personal_updated.connect (() => {
                update_sub_button ();
                render_history ();
                render_episodes ();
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
            if (!cur_ok) {
                controller.user_store.podcast_source = enabled_sources[0];
                controller.user_store.save ();
            }
            sync_source_ui ();
        }

        public void ensure_loaded (bool force = false) {
            if (loaded && !force) return;
            if (force && active_feed != null) { load_feed (active_feed); return; }
            loaded = true;
            sync_source_ui ();
            render_history ();
            if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) {
                load_public_board (active_genre);
            } else {
                load_builtin_feeds ();
            }
        }

        public void open_feed (PodcastFeed feed) {
            loaded = true;
            bool exists = false;
            for (int i = 0; i < feeds.length; i++) {
                if (feeds[i].url == feed.url || feeds[i].id == feed.id) {
                    exists = true;
                    break;
                }
            }
            if (!exists) feeds.insert (0, feed);
            render_feed_chips ();
            load_feed (feed);
        }

        public bool has_tracks () {
            return visible_episodes ().length > 0;
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (episodes.length > 0) render_episodes ();
        }

        public void play_all () {
            var list = visible_episodes ();
            if (list.length == 0) {
                controller.toast_requested ("当前没有可播放的节目", false);
                return;
            }
            controller.play_list (list, 0);
            controller.toast_requested (@"正在播放全部 · 共 $(list.length) 期", false);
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
                var b = new Gtk.Button.with_label (cname);
                b.add_css_class ("flat");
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
                        render_feed_chips ();
                        if (feeds.length > 0) load_feed (feeds[0]);
                        else show_empty ("暂无播客频道，试试上方关键词发现");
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
                        render_feed_chips ();
                        if (feeds.length > 0) {
                            load_feed (feeds[0]);
                        } else {
                            active_feed = null;
                            episodes = new GenericArray<TrackItem> ();
                            update_sub_button ();
                            show_empty ("该地区/分类暂无播客");
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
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
                            active_feed = res.feed;
                            episodes = res.episodes;
                            render_feed_chips ();
                            update_sub_button ();
                            render_episodes ();
                            controller.toast_requested (@"已收藏播客：$(res.feed.name)", false);
                            return Source.REMOVE;
                        }
                        if (res.mode == "list") search_entry.text = "";
                        else { controller.user_store.push_podcast_history (q); render_history (); }
                        if (res.list.length == 0) {
                            controller.toast_requested ("未发现相关播客", true);
                            render_episodes ();
                            return Source.REMOVE;
                        }
                        for (int i = (int) res.list.length - 1; i >= 0; i--) {
                            bool exists = false;
                            for (int j = 0; j < feeds.length; j++) {
                                if (feeds[j].url == res.list[i].url) { exists = true; break; }
                            }
                            if (!exists) feeds.insert (0, res.list[i]);
                        }
                        controller.toast_requested (res.mode == "list" ? @"已导入 $(res.list.length) 个播客频道" : @"已发现 $(res.list.length) 个播客频道", false);
                        render_feed_chips ();
                        load_feed (feeds[0]);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        controller.toast_requested (@"操作失败：$err", true);
                        render_episodes ();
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

        private void render_feed_chips () {
            var items = new GenericArray<ChipItem> ();
            for (int i = 0; i < feeds.length; i++) {
                bool active = active_feed != null && feeds[i].id == active_feed.id;
                items.add (new ChipItem (feeds[i].id, feeds[i].name, active));
            }
            feed_chips.set_items (items);
        }

        private void update_sub_button () {
            if (active_feed == null) {
                btn_sub.visible = false;
                return;
            }
            btn_sub.visible = true;
            bool subbed = controller.user_store.is_podcast_subscribed (active_feed.url);
            btn_sub.label = subbed ? "已收藏" : "收藏频道";
            if (subbed) btn_sub.add_css_class ("active");
            else btn_sub.remove_css_class ("active");
        }

        private void on_feed_selected (string id) {
            for (int i = 0; i < feeds.length; i++) {
                if (feeds[i].id == id) {
                    load_feed (feeds[i]);
                    return;
                }
            }
        }

        private void load_feed (PodcastFeed feed) {
            req_seq++;
            uint seq = req_seq;
            active_feed = feed;
            episodes = new GenericArray<TrackItem> ();
            render_feed_chips ();
            update_sub_button ();
            show_empty (@"正在加载「$(feed.name)」节目...");
            loading_changed (true);

            new Thread<void> ("muziko-pod-ep", () => {
                try {
                    var list = client.fetch_podcast_episodes (feed);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (list.length == 0) {
                            for (uint i = 0; i < feeds.length; i++) if (feeds[i].url == feed.url) { feeds.remove_index (i); break; }
                            active_feed = null; render_feed_chips (); update_sub_button (); controller.toast_requested ("该播客暂无内容，已隐藏", false);
                            if (feeds.length > 0) load_feed (feeds[0]); else show_empty ("暂无播客频道");
                            return Source.REMOVE;
                        }
                        episodes = list;
                        render_episodes ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        show_empty (@"节目加载失败：$err");
                        return Source.REMOVE;
                    });
                }
            });
        }

        private GenericArray<TrackItem> visible_episodes () {
            if (!unheard_only) return episodes;
            var result = new GenericArray<TrackItem> ();
            for (int i = 0; i < episodes.length; i++) {
                var prog = controller.user_store.progress.lookup (episodes[i].canonical_key ());
                bool played = prog != null && prog.played;
                if (!played) result.add (episodes[i]);
            }
            return result;
        }

        private void sync_playing_rows () {
            if (alive) TrackRow.sync_rows (rendered_rows, controller);
        }

        private void render_episodes () {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            bool has_played = false, has_unheard = false;
            for (int i = 0; i < episodes.length && !(has_played && has_unheard); i++) {
                var prog = controller.user_store.progress.lookup (episodes[i].canonical_key ());
                if (prog != null && prog.played) has_played = true;
                else has_unheard = true;
            }
            btn_unheard.visible = unheard_only || (has_played && has_unheard);
            var list = visible_episodes ();
            list_actions_changed (list.length > 0);
            if (list.length == 0) {
                show_empty (unheard_only ? "暂无未听节目" : "暂无节目");
                return;
            }
            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;

            var cur = controller.current_track ();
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
                    controller.user_store.is_favorite (ep.canonical_key ()),
                    badge,
                    controller,
                    false,
                    false,
                    i + 1
                );
                row.play_requested.connect (() => controller.play_now_top (ep));
                row.add_playlist_requested.connect ((t) => add_to_playlist_requested (t));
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

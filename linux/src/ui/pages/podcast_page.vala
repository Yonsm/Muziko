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
        private Gtk.ScrolledWindow? region_scroll = null;
        private Gtk.Box? region_list_box = null;
        private Gtk.Button? region_active_btn = null;
        private bool region_pop_unparented = false;
        private ServiceSummary summary = new ServiceSummary ();
        private GenericArray<string> enabled_sources = new GenericArray<string> ();
        private SearchBox search_entry;
        private ChipsBar board_chips;
        private Gtk.Box list_box;

        private GenericArray<PodcastBoard> boards = new GenericArray<PodcastBoard> ();
        private GenericArray<PodcastFeed> feeds = new GenericArray<PodcastFeed> ();
        private string active_genre = "";
        private string active_category = "";
        private string local_filter = "";
        private bool in_search_mode = false;
        private string loading_feed_url = "";
        private bool loaded = false;
        private uint req_seq = 0;
        private int col_count = 1;

        public signal void loading_changed (bool loading);
        public signal void list_actions_changed (bool has_tracks);
        public signal void open_queue_requested ();

        public int feed_count { get { return (int) feeds.length; } }

        private bool alive = true;
        private ulong[] sig_ids = {};
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();
        private HashTable<string, Gtk.Box> rendered_feed_rows = new HashTable<string, Gtk.Box> (str_hash, str_equal);

        public void cancel_loading () {
            req_seq++;
            bool was_feed = loading_feed_url.length > 0;
            loading_feed_url = "";
            loading_changed (false);
            render_board_chips ();
            if (feeds.length == 0) show_empty (tr ("已取消加载", "Loading cancelled"));
            else if (was_feed) sync_feed_rows ();
        }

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
            btn_src_builtin = new Gtk.Button.with_label (tr ("精选", "Featured"));
            btn_src_builtin.add_css_class ("mz-chip");
            btn_src_builtin.clicked.connect (() => {
                string target = enabled_sources.length > 0 ? enabled_sources[0] : "";
                for (int i = 0; i < enabled_sources.length; i++) {
                    if (!summary.feed_is_remote ("podcast", enabled_sources[i])) { target = enabled_sources[i]; break; }
                }
                switch_source (target);
            });
            btn_src_public = new Gtk.Button.with_label (tr ("中国 ▾", "China ▾"));
            btn_src_public.add_css_class ("mz-chip");
            region_pop = new Gtk.Popover ();
            region_pop.set_parent (btn_src_public);
            rebuild_region_popover ();
            btn_src_public.clicked.connect (() => {
                string rid = summary.feed_region_id ("podcast");
                if (rid.length == 0) return;
                if (controller.user_store.podcast_source == rid) {
                    update_region_popover_height ();
                    region_pop.popup ();
                    scroll_region_to_active ();
                } else {
                    switch_source (rid);
                }
            });
            src_box.append (btn_src_builtin);
            src_box.append (btn_src_public);
            top_row.append (src_box);

            search_entry = new SearchBox (tr ("播客或链接", "Podcast or link"));
            search_entry.activate.connect (discover_podcasts);
            search_entry.search_changed.connect (() => {
                var txt = search_entry.text.strip ();
                if (txt.length == 0) {
                    local_filter = "";
                    if (in_search_mode) {
                        in_search_mode = false;
                        ensure_loaded (true);
                    } else if (!summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) {
                        render_feeds ();
                    }
                } else if (!in_search_mode && !summary.feed_is_remote ("podcast", controller.user_store.podcast_source) && !txt.contains ("://")) {
                    local_filter = txt.down ();
                    render_feeds ();
                }
            });
            search_entry.history_selected.connect ((kw) => {
                search_entry.text = kw;
                discover_podcasts ();
            });
            search_entry.clear_history_requested.connect (() => {
                controller.user_store.clear_podcast_history ();
                render_history ();
            });

            top_row.append (search_entry);
            browse_box.append (top_row);

            board_chips = new ChipsBar (true);
            board_chips.visible = false;
            board_chips.item_selected.connect ((id) => {
                if (in_search_mode) {
                    if (id == "__search_res__") return;
                    in_search_mode = false;
                    search_entry.text = "";
                    local_filter = "";
                    if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) load_public_board (id);
                    else {
                        active_category = id;
                        load_builtin_feeds ();
                    }
                    return;
                }
                if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) {
                    load_public_board (id);
                } else {
                    active_category = id;
                    render_board_chips ();
                    render_feeds ();
                }
            });
            browse_box.append (board_chips);
            append (browse_box);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            sync_source_ui ();
            render_history ();

            sig_ids += ctrl.track_changed.connect ((_) => { if (alive) sync_feed_rows (); });
            sig_ids += ctrl.playback_state_changed.connect ((_) => { if (alive) sync_feed_rows (); });
            sig_ids += ctrl.personal_updated.connect (() => {
                if (alive) render_history ();
            });
        }

        public void set_summary (ServiceSummary sum) {
            req_seq++;
            loading_feed_url = "";
            loading_changed (false);
            summary = sum;
            boards = new GenericArray<PodcastBoard> ();
            feeds = new GenericArray<PodcastFeed> ();
            active_genre = "";
            active_category = "";
            local_filter = "";
            in_search_mode = false;
            if (search_entry.text.length > 0) search_entry.text = "";
            loaded = false;
            set_enabled_sources (sum.podcast_sources);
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
            else controller.toast_requested (tr ("暂无可播放内容", "Nothing to play"), false);
        }

        public void play_random () {
            if (feeds.length > 0) open_feed (feeds[Random.int_range (0, (int) feeds.length)], false);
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

        private void rebuild_region_popover () {
            var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            list.margin_top = 4; list.margin_bottom = 4; list.margin_start = 4; list.margin_end = 4;
            region_list_box = list;
            region_active_btn = null;
            var regions = summary.feed_regions ("podcast");
            for (uint i = 0; i < regions.length; i++) {
                string cid = regions[i];
                string cname = region_display_name (cid, false);
                var b = TrackRow.make_menu_btn (cname, false, null, cid);
                if (cid == controller.user_store.podcast_country) {
                    b.add_css_class ("accent");
                    region_active_btn = b;
                }
                b.clicked.connect (() => {
                    region_pop.popdown ();
                    controller.user_store.podcast_country = cid;
                    controller.user_store.save ();
                    sync_source_ui ();
                    rebuild_region_popover ();
                    if (summary.feed_is_remote ("podcast", controller.user_store.podcast_source)) load_public_board (active_genre);
                });
                list.append (b);
            }
            region_scroll = new Gtk.ScrolledWindow () { max_content_height = 480, propagate_natural_height = true, hscrollbar_policy = Gtk.PolicyType.NEVER };
            region_scroll.child = list;
            update_region_popover_height ();
            region_pop.child = region_scroll;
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
            render_board_chips ();
            rebuild_region_popover ();
        }

        private void switch_source (string src) {
            in_search_mode = false;
            local_filter = "";
            active_category = "";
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
            show_empty (tr ("正在加载播客频道…", "Loading podcasts…"));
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
                        in_search_mode = false;
                        render_board_chips ();
                        render_feeds ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        loaded = false;
                        show_error (err, () => load_builtin_feeds ());
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void load_public_board (string genre) {
            active_genre = genre;
            string country = controller.user_store.podcast_country;
            uint seq = ++req_seq;
            if (!in_search_mode && boards.length == 0) board_chips.show_skeleton ();
            show_empty (tr ("正在加载播客榜…", "Loading podcast charts…"));
            loading_changed (true);
            new Thread<void> ("muziko-pod-boards", () => {
                try {
                    var res = client.fetch_podcast_boards (genre, 20, country);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        in_search_mode = false;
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
                        render_board_chips ();
                        if (feeds.length == 0) loaded = false;
                        show_error (err, () => load_public_board (genre));
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void discover_podcasts () {
            var q = search_entry.text.strip ();
            if (q.length == 0) {
                controller.toast_requested (tr ("请输入播客关键词或粘贴订阅地址", "Enter a keyword or paste a feed URL"), true);
                return;
            }
            string country = controller.user_store.podcast_country;
            bool has_url = q.contains ("http://") || q.contains ("https://");
            if (!has_url) feeds = new GenericArray<PodcastFeed> ();
            uint seq = ++req_seq;
            show_empty (tr ("正在解析播客…", "Resolving podcast…"));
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
                            controller.toast_requested (tr (@"已收藏播客：$(res.feed.name)", @"Followed: $(res.feed.name)"), false);
                            if (res.episodes.length > 0) {
                                controller.play_list (res.episodes, pick_resume_index (res.episodes));
                                open_queue_requested ();
                            }
                            return Source.REMOVE;
                        }
                        if (res.mode == "list") search_entry.text = "";
                        else { controller.user_store.push_podcast_history (q); render_history (); }
                        if (res.list.length == 0) {
                            controller.toast_requested (tr ("未发现相关播客", "No podcasts found"), true);
                            render_feeds ();
                            return Source.REMOVE;
                        }
                        feeds = res.list;
                        in_search_mode = (res.mode != "list");
                        local_filter = "";
                        controller.toast_requested (res.mode == "list" ? tr (@"已导入 $(res.list.length) 个播客频道", @"Imported $(res.list.length) podcasts") : tr (@"已发现 $(res.list.length) 个播客频道", @"Found $(res.list.length) podcasts"), false);
                        render_board_chips ();
                        render_feeds ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (feeds.length == 0) {
                            show_error (err, () => discover_podcasts ());
                        } else {
                            controller.toast_requested (err.length > 0 ? err : tr ("操作失败", "Operation failed"), true);
                            render_feeds ();
                        }
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void render_history () {
            search_entry.set_history (controller.user_store.podcast_hist);
        }

        private GenericArray<PodcastFeed> visible_feeds () {
            var out = new GenericArray<PodcastFeed> ();
            bool is_pub = summary.feed_is_remote ("podcast", controller.user_store.podcast_source);
            for (int i = 0; i < feeds.length; i++) {
                var f = feeds[i];
                if (!is_pub && !in_search_mode) {
                    if (active_category.length > 0 && f.category.strip () != active_category) continue;
                    if (local_filter.length > 0 && !f.name.down ().contains (local_filter) && !f.category.down ().contains (local_filter)) continue;
                }
                out.add (f);
            }
            return out;
        }

        private void render_board_chips () {
            var items = new GenericArray<ChipItem> ();
            bool is_pub = summary.feed_is_remote ("podcast", controller.user_store.podcast_source);
            if (in_search_mode) {
                items.add (new ChipItem ("__search_res__", tr (@"搜索结果 · $(feeds.length)", @"Results · $(feeds.length)"), true));
            }
            if (is_pub) {
                for (int i = 0; i < boards.length; i++) {
                    items.add (new ChipItem (boards[i].id, boards[i].name, !in_search_mode && boards[i].id == active_genre));
                }
            } else if (!in_search_mode) {
                var raw_cats = new GenericArray<string> ();
                for (int i = 0; i < feeds.length; i++) raw_cats.add (feeds[i].category.strip ());
                ChipsBar.append_category_chips (items, raw_cats, feeds.length, ref active_category, true, 2);
            }
            if (items.length == 0) {
                board_chips.visible = false;
                return;
            }
            board_chips.set_items (items);
            board_chips.visible = true;
        }

        private void sync_feed_rows () {
            var cur_tr = controller.current_track ();
            bool is_pl = controller.is_playing || controller.is_buffering;
            rendered_feed_rows.foreach ((url, row) => {
                bool active = cur_tr != null && cur_tr.kind == "podcast" && url.length > 0 && cur_tr.feed_url == url;
                TrackRow.sync_collection_row (row, active, is_pl, url.length > 0 && loading_feed_url == url);
            });
        }

        private void render_feeds () {
            TrackRow.clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_feed_rows.remove_all ();
            var list = visible_feeds ();
            list_actions_changed (list.length > 0);
            if (list.length == 0) {
                show_empty (local_filter.length > 0 ? tr ("没有匹配的播客频道", "No matching podcasts") : tr ("暂无播客频道，试试上方关键词发现", "No podcasts yet. Search above to discover."));
                return;
            }
            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;
            var cur_tr = controller.current_track ();
            for (int i = 0; i < list.length; i++) {
                var f = list[i];
                var row = TrackRow.make_collection_row (
                    f.pic, "podcast", f.name, f.category.length > 0 ? f.category : tr ("播客频道", "Podcast"),
                    () => open_feed (f, false),
                    () => open_feed (f, true),
                    (anchor, x, y) => {
                        Gtk.Box box;
                        var pop = TrackRow.make_popover (anchor, out box, x, y);
                        var b_play = TrackRow.make_menu_btn (tr ("立即播放", "Play"), false, "mz-play-symbolic");
                        b_play.clicked.connect (() => { pop.popdown (); open_feed (f, false); });
                        box.append (b_play);
                        if (controller.library_enabled) {
                            var b_dl = TrackRow.make_menu_btn (tr ("下载频道", "Download"), false, "mz-download-symbolic");
                            b_dl.clicked.connect (() => { pop.popdown (); var psrc = controller.user_store.podcast_source; var pcountry = summary.feed_is_remote ("podcast", psrc) ? controller.user_store.podcast_country : ""; new Thread<void> ("muziko-pod-dl", () => { try { var ep_list = client.fetch_podcast_episodes (f, psrc, pcountry); Idle.add (() => { if (alive) controller.download_tracks_requested (ep_list, tr ("播客/", "Podcasts/") + f.name); return Source.REMOVE; }); } catch (ServiceError e) { var err = e.message; Idle.add (() => { if (alive) controller.toast_requested (err.length > 0 ? err : tr ("下载频道失败", "Failed to download show"), true); return Source.REMOVE; }); } }); });
                            box.append (b_dl);
                        }
                        bool subbed = controller.user_store.is_podcast_subscribed (f.url);
                        var b_sub = TrackRow.make_menu_btn (subbed ? tr ("取消订阅", "Unfollow") : tr ("订阅频道", "Follow"), false, subbed ? "mz-heart-fill-symbolic" : "mz-heart-symbolic");
                        b_sub.clicked.connect (() => {
                            pop.popdown ();
                            bool added = controller.user_store.toggle_podcast_sub (f);
                            controller.toast_requested (added ? tr (@"已订阅：$(f.name)", @"Followed: $(f.name)") : tr (@"已取消订阅：$(f.name)", @"Unfollowed: $(f.name)"), false);
                            controller.personal_updated ();
                        });
                        box.append (b_sub);
                        if (f.url.length > 0) {
                            var b_copy = TrackRow.make_menu_btn (tr ("复制链接", "Copy"), false, "mz-ext-symbolic");
                            b_copy.clicked.connect (() => { pop.popdown (); get_clipboard ().set_text (f.url); controller.toast_requested (tr ("已复制", "Copied"), false); });
                            box.append (b_copy);
                        }
                        pop.popup ();
                    },
                    f.url.length > 0 && loading_feed_url == f.url,
                    "",
                    cur_tr != null && cur_tr.kind == "podcast" && f.url.length > 0 && cur_tr.feed_url == f.url,
                    controller.is_playing || controller.is_buffering
                );
                if (f.url.length > 0) rendered_feed_rows.insert (f.url, row);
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
            sync_feed_rows ();
            loading_changed (true);

            var psrc = controller.user_store.podcast_source;
            var pcountry = summary.feed_is_remote ("podcast", psrc) ? controller.user_store.podcast_country : "";
            new Thread<void> ("muziko-pod-ep", () => {
                try {
                    var list = client.fetch_podcast_episodes (feed, psrc, pcountry);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_feed_url = "";
                        loading_changed (false);
                        if (list.length == 0) {
                            for (uint i = 0; i < feeds.length; i++) if (feeds[i].url == feed.url) { feeds.remove_index (i); break; }
                            controller.toast_requested (tr ("该播客暂无内容，已隐藏", "No episodes available, hidden"), false);
                            render_feeds ();
                            return Source.REMOVE;
                        }
                        sync_feed_rows ();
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
                        sync_feed_rows ();
                        controller.toast_requested (err.length > 0 ? err : tr ("节目加载失败", "Failed to load episodes"), true);
                        return Source.REMOVE;
                    });
                }
            });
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
            var wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 10) { halign = Gtk.Align.CENTER, margin_top = 25, margin_bottom = 25 };
            var lbl = new Gtk.Label (msg) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER }; lbl.add_css_class ("mz-muted"); wrap.append (lbl);
            list_box.append (wrap);
        }

        public void focus_search () { search_entry.grab_focus (); }

        public bool exit_search () {
            if (!in_search_mode && search_entry.text.length == 0 && local_filter.length == 0) return false;
            in_search_mode = false;
            local_filter = "";
            search_entry.text = "";
            ensure_loaded (true);
            return true;
        }
    }
}

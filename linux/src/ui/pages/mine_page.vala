namespace Muziko {

    /**
     * 我的页：横向胶囊切换「音乐收藏 / 播客收藏 / 电台收藏 / 最近播放 / 自建歌单 / + 新建歌单」，
     * 圆角卡片内联展示曲目或播客频道，自建歌单曲目右侧保留 ✕ 移出按钮。
     */
    public class MinePage : Gtk.Box {
        private PlaybackController controller;
        private SearchBox filter_entry;
        private ChipsBar tabs_bar;
        private Gtk.Box list_box;

        private string mode = "fav"; // "fav" | "localpls" | "cloud:<src>" | "podcast" | "radio" | "hist"
        private string filter_query = "";
        private int col_count = 1;
        private bool podcast_enabled = true;
        private bool radio_enabled = true;
        private ServiceSummary summary = new ServiceSummary ();
        private HashTable<string, GenericArray<TrackItem>> cloud_pls = new HashTable<string, GenericArray<TrackItem>> (str_hash, str_equal);
        private HashTable<string, string> cloud_errors = new HashTable<string, string> (str_hash, str_equal);
        private GenericSet<string> cloud_loading = new GenericSet<string> (str_hash, str_equal);
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();
        private HashTable<string, Gtk.Box> rendered_coll_rows = new HashTable<string, Gtk.Box> (str_hash, str_equal);
        private string last_render_sig = "";
        private bool alive = true;
        private ulong[] sig_ids = {};

        public override void dispose () {
            alive = false;
            foreach (ulong hid in sig_ids) {
                if (hid > 0) controller.disconnect (hid);
            }
            sig_ids = {};
            base.dispose ();
        }

        public signal void download_tracks_requested (GenericArray<TrackItem> tracks);
        public signal void open_podcast_requested (PodcastFeed feed);
        public signal void open_queue_requested ();
        public signal void list_actions_changed (bool has_tracks, bool has_downloadable);
        public signal void transfer_probe_requested (string text);
        public signal void playlist_context_requested (PlaylistInfo pl, Gtk.Widget anchor, double x, double y);
        public signal void online_playlist_context_requested (TrackItem pl, Gtk.Widget anchor, double x, double y);

        public void set_summary (ServiceSummary sum) { this.summary = sum; refresh (); }
        public void invalidate_cloud_cache (string src = "", bool force = false) {
            if (src.length == 0) {
                cloud_pls.remove_all ();
                cloud_errors.remove_all ();
                if (mode.has_prefix ("cloud:")) load_cloud_playlists (mode.substring (6), force);
                return;
            }
            cloud_pls.remove (src);
            cloud_errors.remove (src);
            if (force || mode == @"cloud:$src") load_cloud_playlists (src, force);
        }
        public string current_mode () { return mode; }
        public void clear_filter () { filter_query = ""; filter_entry.text = ""; render_list (); }
        public bool is_fav_mode () { return mode == "fav"; }
        public void select_local_playlists () { mode = "localpls"; controller.user_store.mine_tab = "localpls"; refresh (); }

        public MinePage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.mode = UserStore.normalize_mine_tab (controller.user_store.mine_tab);

            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            bar.add_css_class ("mz-search-bar");
            filter_entry = new SearchBox (tr ("名称、歌手或天书", "Name, artist, or Tianshu"));
            filter_entry.search_changed.connect (() => {
                var next = filter_entry.text.strip ().down ();
                if (next == filter_query) return;
                filter_query = next;
                render_list ();
            });
            filter_entry.activate.connect (() => {
                var raw = filter_entry.text.strip ();
                if (raw.length > 0 && rendered_rows.length == 0 && rendered_coll_rows.size () == 0) transfer_probe_requested (raw);
            });
            bar.append (filter_entry);
            append (bar);

            tabs_bar = new ChipsBar (true);
            tabs_bar.item_selected.connect (on_chip_clicked);
            append (tabs_bar);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            sig_ids += ctrl.track_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playback_state_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playlist_loading_changed.connect (sync_playing_rows);
            sig_ids += ctrl.personal_updated.connect (() => { if (alive) refresh (true); });
            sig_ids += ctrl.vips_changed.connect (() => { if (alive) refresh (); });
            refresh ();
        }

        private void sync_playing_rows () {
            if (!alive) return;
            TrackRow.sync_rows (rendered_rows, controller);
            var cur_tr = controller.current_track ();
            bool has_q = controller.user_store.queue.length > 0, is_pl = controller.is_playing || controller.is_buffering;
            rendered_coll_rows.foreach ((key, row) => {
                bool active = key.has_prefix ("pod:")
                    ? (cur_tr != null && cur_tr.kind == "podcast" && key.length > 4 && cur_tr.feed_url == key.substring (4))
                    : (has_q && controller.active_playlist_key == key);
                TrackRow.sync_collection_row (row, active, is_pl, !key.has_prefix ("pod:") && controller.loading_playlist_key == key);
            });
        }

        public void set_enabled_modules (bool podcast, bool radio) {
            podcast_enabled = podcast;
            radio_enabled = radio;
            if ((mode == "podcast" && !podcast_enabled) || (mode == "radio" && !radio_enabled)) {
                mode = "hist";
                controller.user_store.mine_tab = "hist";
            }
            refresh ();
        }

        private GenericArray<string> cloud_sources () {
            var out = new GenericArray<string> ();
            if (summary.read_only) return out;
            for (int i = 0; i < summary.source_meta.length; i++) {
                var m = summary.source_meta[i];
                if (!m.has_user_playlists) continue;
                for (int j = 0; j < controller.vips.length; j++) {
                    if (controller.vips[j].platform == m.id && controller.vips[j].logged_in && controller.vips[j].token_state != "invalid") { out.add (m.id); break; }
                }
            }
            return out;
        }

        private string cloud_playlist_label (string src) {
            for (int i = 0; i < summary.source_meta.length; i++) {
                var m = summary.source_meta[i];
                if (m.id == src) return m.playlist_name.length > 0 ? m.playlist_name : (m.short_name.length > 0 ? m.short_name : src.up ());
            }
            return src.up ();
        }

        public void load_cloud_playlists (string src, bool refresh = false) {
            if (src.length == 0 || summary.read_only || cloud_loading.contains (src)) return;
            cloud_loading.add (src);
            cloud_errors.remove (src);
            var cur = cloud_pls.lookup (src);
            if ((cur == null || cur.length == 0) && mode == @"cloud:$src") render_list ();
            new Thread<void> ("muziko-cloud-pls", () => {
                var list = new GenericArray<TrackItem> ();
                string err_msg = "";
                try {
                    list = new MuzikoClient ().fetch_online_playlists (src, "", true, 50, 0, refresh).tracks;
                } catch (ServiceError e) { err_msg = e.message; }
                Idle.add (() => {
                    if (!alive) return Source.REMOVE;
                    cloud_loading.remove (src);
                    if (err_msg.length > 0) {
                        cloud_errors.insert (src, err_msg);
                        var existing = cloud_pls.lookup (src);
                        if (existing != null && existing.length > 0) controller.toast_requested (err_msg, true);
                    } else {
                        cloud_errors.remove (src);
                        cloud_pls.insert (src, list);
                    }
                    if (mode == @"cloud:$src") { render_tabs (); render_list (); }
                    return Source.REMOVE;
                });
            });
        }

        private bool matches_track (TrackItem t) {
            if (filter_query.length == 0) return true;
            return t.title.down ().contains (filter_query) || t.artist.down ().contains (filter_query) || t.album.down ().contains (filter_query);
        }

        public GenericArray<TrackItem> current_tracks () {
            GenericArray<TrackItem> src = new GenericArray<TrackItem> ();
            if (mode == "fav") src = controller.user_store.favorites;
            else if (mode == "podcast") src = controller.user_store.podcast_fav_episodes;
            else if (mode == "radio") src = controller.user_store.radio_subs;
            else if (mode == "hist") src = controller.user_store.history;
            if (filter_query.length == 0) return UserStore.sort_tracks (src, controller.user_store.sort);
            var result = new GenericArray<TrackItem> ();
            for (int i = 0; i < src.length; i++) if (matches_track (src[i])) result.add (src[i]);
            return UserStore.sort_tracks (result, controller.user_store.sort);
        }

        public void focus_search () { filter_entry.grab_focus (); }

        public bool exit_search () {
            if (filter_query.length == 0 && filter_entry.text.length == 0) return false;
            filter_query = "";
            filter_entry.text = "";
            render_list ();
            return true;
        }

        public bool has_downloadable () {
            var list = current_tracks ();
            for (int i = 0; i < list.length; i++) {
                if (list[i].is_downloadable ()) return true;
            }
            return false;
        }

        public bool supports_download () {
            return mode != "radio" && mode != "localpls" && !mode.has_prefix ("cloud:");
        }

        public bool is_local_playlists_mode () {
            return mode == "localpls";
        }

        public bool is_radio_mode () {
            return mode == "radio";
        }

        public bool is_podcast_mode () {
            return mode == "podcast";
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            render_list ();
        }

        public new void activate () {
            var saved = UserStore.normalize_mine_tab (controller.user_store.mine_tab);
            mode = saved;
            refresh ();
        }

        private string compute_render_sig () {
            var sb = new StringBuilder ();
            sb.append (mode); sb.append ("|");
            sb.append (filter_query); sb.append ("|");
            sb.append (controller.user_store.sort); sb.append ("|");
            sb.append (col_count.to_string ()); sb.append ("|");
            if (mode == "localpls") {
                var pls = controller.user_store.playlists;
                for (int i = 0; i < pls.length; i++) {
                    sb.append (pls[i].id); sb.append (":"); sb.append (pls[i].name); sb.append (":");
                    sb.append (pls[i].items.length.to_string ()); sb.append (";");
                }
            } else if (mode.has_prefix ("cloud:")) {
                var src = mode.substring (6);
                var list = cloud_pls.lookup (src);
                sb.append (cloud_loading.contains (src) ? "L|" : "D|");
                sb.append (cloud_errors.lookup (src) ?? ""); sb.append ("|");
                if (list != null) {
                    for (int i = 0; i < list.length; i++) {
                        sb.append (list[i].source); sb.append (":"); sb.append (list[i].rid); sb.append (";");
                    }
                }
            } else if (mode == "podcast") {
                var subs = controller.user_store.podcast_subs;
                for (int i = 0; i < subs.length; i++) { sb.append (subs[i].url); sb.append (";"); }
                sb.append ("|");
                var eps = controller.user_store.podcast_fav_episodes;
                for (int i = 0; i < eps.length; i++) { sb.append (eps[i].canonical_key ()); sb.append (";"); }
            } else {
                var list = current_tracks ();
                for (int i = 0; i < list.length; i++) { sb.append (list[i].canonical_key ()); sb.append (";"); }
            }
            return sb.str;
        }

        public void refresh (bool soft = false) {
            var csrcs = cloud_sources ();
            bool has_pod = controller.user_store.podcast_subs.length + controller.user_store.podcast_fav_episodes.length > 0;
            bool cloud_ok = false;
            if (mode.has_prefix ("cloud:")) {
                var s = mode.substring (6);
                for (int i = 0; i < csrcs.length; i++) if (csrcs[i] == s) { cloud_ok = true; break; }
            }
            if ((mode.has_prefix ("cloud:") && !cloud_ok) ||
                (mode == "podcast" && (!podcast_enabled || !has_pod)) ||
                (mode == "radio" && (!radio_enabled || controller.user_store.radio_subs.length == 0))) {
                mode = "hist";
                controller.user_store.mine_tab = "hist";
            }
            render_tabs ();
            if (soft && compute_render_sig () == last_render_sig) {
                sync_playing_rows ();
                return;
            }
            render_list ();
        }

        private void render_tabs () {
            var items = new GenericArray<ChipItem> ();
            items.add (new ChipItem ("hist", tr ("最近播放", "Recent"), mode == "hist"));
            var fav_n = controller.user_store.favorites.length;
            items.add (new ChipItem ("fav", fav_n > 0 ? tr (@"音乐收藏 ($fav_n)", @"Music ($fav_n)") : tr ("音乐收藏", "Music"), mode == "fav"));
            var pod_n = controller.user_store.podcast_subs.length + controller.user_store.podcast_fav_episodes.length;
            if (podcast_enabled && pod_n > 0) items.add (new ChipItem ("podcast", tr (@"播客收藏 ($pod_n)", @"Podcast ($pod_n)"), mode == "podcast"));
            var rad_n = controller.user_store.radio_subs.length;
            if (radio_enabled && rad_n > 0) items.add (new ChipItem ("radio", tr (@"电台收藏 ($rad_n)", @"Radio ($rad_n)"), mode == "radio"));
            var pls = controller.user_store.playlists;
            items.add (new ChipItem ("localpls", pls.length > 0 ? tr (@"自建歌单 ($(pls.length))", @"Playlists ($(pls.length))") : tr ("自建歌单", "Playlists"), mode == "localpls"));
            var csrcs = cloud_sources ();
            for (int i = 0; i < csrcs.length; i++) {
                var s = csrcs[i];
                var cached = cloud_pls.lookup (s);
                var base_lbl = cloud_playlist_label (s);
                var lbl = (cached != null && cached.length > 0) ? @"$base_lbl ($(cached.length))" : base_lbl;
                items.add (new ChipItem (@"cloud:$s", lbl, mode == @"cloud:$s"));
            }
            tabs_bar.set_items (items);
        }

        private void on_chip_clicked (string id) {
            mode = id;
            controller.user_store.mine_tab = id;
            controller.user_store.save ();
            refresh ();
        }

        private void render_list () {
            last_render_sig = compute_render_sig ();
            TrackRow.clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            if (mode == "localpls") {
                list_actions_changed (false, false);
                var raw_pls = controller.user_store.playlists;
                var pls = new GenericArray<PlaylistInfo> ();
                for (int i = 0; i < raw_pls.length; i++) {
                    if (filter_query.length == 0 || raw_pls[i].name.down ().contains (filter_query)) pls.add (raw_pls[i]);
                }
                if (controller.user_store.sort != "") { bool desc = controller.user_store.sort.has_suffix ("_desc"); pls.sort_with_data ((a, b) => { int c = (a.name ?? "").collate (b.name ?? ""); return desc ? -c : c; }); }
                var grid = new Gtk.Grid (); grid.column_homogeneous = true; grid.column_spacing = 14; grid.row_spacing = 4;
                int shown = 0;
                for (int i = 0; i < pls.length; i++) {
                    var pl = pls[i];
                    string pic = "";
                    for (int j = 0; j < pl.items.length; j++) if (pl.items[j].pic.length > 0) { pic = pl.items[j].pic; break; }
                    var pl_key = "local:" + pl.id;
                    var row = TrackRow.make_collection_row (
                        pic, "library", pl.name, pl.items.length > 0 ? tr (@"$(pl.items.length) 首", @"$(pl.items.length) tracks") : tr ("空歌单", "Empty"),
                        () => {
                            if (controller.active_playlist_key == pl_key && controller.user_store.queue.length > 0) { controller.toggle_play (); return; }
                            if (pl.items.length > 0) { controller.play_list (UserStore.sort_tracks (pl.items, controller.user_store.sort), 0); controller.active_playlist_key = pl_key; controller.active_queue_title = pl.name; controller.playback_state_changed (); } else controller.toast_requested (tr ("歌单还是空的", "Playlist is empty"), false);
                        },
                        () => {
                            if (controller.active_playlist_key == pl_key && controller.user_store.queue.length > 0) { open_queue_requested (); return; }
                            if (pl.items.length > 0) { controller.play_list (UserStore.sort_tracks (pl.items, controller.user_store.sort), 0); controller.active_playlist_key = pl_key; controller.active_queue_title = pl.name; controller.playback_state_changed (); open_queue_requested (); } else controller.toast_requested (tr ("歌单还是空的", "Playlist is empty"), false);
                        },
                        (anchor, x, y) => playlist_context_requested (pl, anchor, x, y),
                        false, "",
                        controller.active_playlist_key == pl_key && controller.user_store.queue.length > 0,
                        controller.is_playing || controller.is_buffering
                    );
                    rendered_coll_rows.insert (pl_key, row);
                    grid.attach (row, shown % col_count, shown / col_count, 1, 1); shown++;
                }
                if (shown == 0) { var lbl = new Gtk.Label (filter_query.length > 0 ? tr ("没有匹配的歌单", "No matching playlists") : tr ("暂无自建歌单", "No playlists yet")) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER }; lbl.add_css_class ("mz-muted"); lbl.margin_top = 25; lbl.margin_bottom = 25; list_box.append (lbl); }
                else list_box.append (grid);
                return;
            }
            if (mode.has_prefix ("cloud:")) {
                list_actions_changed (false, false);
                var src = mode.substring (6);
                var raw_list = cloud_pls.lookup (src);
                if (raw_list == null) {
                    string? cerr = cloud_errors.lookup (src);
                    if (cerr != null && cerr.length > 0 && !cloud_loading.contains (src)) {
                        list_box.append (TrackRow.make_error_box (cerr, () => load_cloud_playlists (src, true)));
                        return;
                    }
                    if (!cloud_loading.contains (src)) { load_cloud_playlists (src); return; }
                    var lbl = new Gtk.Label (tr ("正在加载云端歌单…", "Loading cloud playlists…")) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER }; lbl.add_css_class ("mz-muted"); lbl.margin_top = 25; lbl.margin_bottom = 25; list_box.append (lbl);
                    return;
                }
                var filtered = new GenericArray<TrackItem> ();
                for (int i = 0; i < raw_list.length; i++) {
                    var pl = raw_list[i];
                    if (filter_query.length == 0 || pl.title.down ().contains (filter_query) || pl.artist.down ().contains (filter_query)) filtered.add (pl);
                }
                var list = controller.user_store.sort != "" ? UserStore.sort_tracks (filtered, controller.user_store.sort.has_suffix ("_desc") ? "title_desc" : "title") : filtered;
                var grid = new Gtk.Grid (); grid.column_homogeneous = true; grid.column_spacing = 14; grid.row_spacing = 4;
                for (int i = 0; i < list.length; i++) {
                    var pl = list[i];
                    var row = TrackRow.make_collection_row (
                        pl.pic, "online", pl.title, pl.artist.length > 0 ? pl.artist : tr ("在线歌单", "Online Playlist"),
                        () => controller.open_playlist_async (pl.source, pl.rid, false),
                        () => controller.open_playlist_async (pl.source, pl.rid, true),
                        (anchor, x, y) => online_playlist_context_requested (pl, anchor, x, y),
                        controller.loading_playlist_key == (pl.source + ":" + pl.rid), "",
                        controller.active_playlist_key == (pl.source + ":" + pl.rid) && controller.user_store.queue.length > 0,
                        controller.is_playing || controller.is_buffering
                    );
                    rendered_coll_rows.insert (pl.source + ":" + pl.rid, row);
                    grid.attach (row, i % col_count, i / col_count, 1, 1);
                }
                if (list.length == 0) {
                    string? cerr = cloud_errors.lookup (src);
                    if (cerr != null && cerr.length > 0 && !cloud_loading.contains (src)) {
                        list_box.append (TrackRow.make_error_box (cerr, () => load_cloud_playlists (src, true)));
                    } else if (cloud_loading.contains (src)) {
                        var lbl = new Gtk.Label (tr ("正在加载云端歌单…", "Loading cloud playlists…")) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER }; lbl.add_css_class ("mz-muted"); lbl.margin_top = 25; lbl.margin_bottom = 25; list_box.append (lbl);
                    } else {
                        var wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { halign = Gtk.Align.CENTER, margin_top = 25, margin_bottom = 25 };
                        var lbl = new Gtk.Label (filter_query.length > 0 ? tr ("没有匹配的云端歌单", "No matching cloud playlists") : tr ("暂无云端歌单", "No cloud playlists")) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER };
                        lbl.add_css_class ("mz-muted");
                        wrap.append (lbl);
                        if (filter_query.length == 0) {
                            var btn_reload = new Gtk.Button.with_label (tr ("重新加载", "Reload"));
                            btn_reload.add_css_class ("mz-btn-soft");
                            btn_reload.halign = Gtk.Align.CENTER;
                            btn_reload.clicked.connect (() => load_cloud_playlists (src, true));
                            wrap.append (btn_reload);
                        }
                        list_box.append (wrap);
                    }
                } else list_box.append (grid);
                return;
            }
            if (mode == "podcast") {
                var all_subs = controller.user_store.podcast_subs;
                var all_eps = controller.user_store.podcast_fav_episodes;
                var subs = new GenericArray<PodcastFeed> ();
                for (int i = 0; i < all_subs.length; i++) {
                    if (filter_query.length == 0 || all_subs[i].name.down ().contains (filter_query) || all_subs[i].category.down ().contains (filter_query)) subs.add (all_subs[i]);
                }
                var pod_eps = new GenericArray<TrackItem> ();
                for (int i = 0; i < all_eps.length; i++) if (matches_track (all_eps[i])) pod_eps.add (all_eps[i]);
                if (controller.user_store.sort != "") { bool desc = controller.user_store.sort.has_suffix ("_desc"); subs.sort_with_data ((a, b) => { int c = (a.name ?? "").collate (b.name ?? ""); return desc ? -c : c; }); }
                pod_eps = UserStore.sort_tracks (pod_eps, controller.user_store.sort);
                bool only_eps = subs.length == 0 && pod_eps.length > 0;
                list_actions_changed (only_eps, only_eps && has_downloadable ());
                if (subs.length == 0 && pod_eps.length == 0) {
                    var lbl = new Gtk.Label (filter_query.length > 0 ? tr ("没有匹配的曲目", "No matching items") : tr ("暂无播客收藏，订阅频道或收藏单集后会显示在这里", "No podcast favorites yet. Follow shows or favorite episodes to see them here.")) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER };
                    lbl.add_css_class ("mz-muted");
                    lbl.margin_top = 25;
                    lbl.margin_bottom = 25;
                    list_box.append (lbl);
                    return;
                }
                {
                    var grid = new Gtk.Grid ();
                    grid.column_homogeneous = true;
                    grid.column_spacing = 14;
                    grid.row_spacing = 4;
                    var cur_tr = controller.current_track ();
                    var cur_key = cur_tr != null ? cur_tr.canonical_key () : "";
                    for (int i = 0; i < subs.length; i++) {
                        var feed = subs[i];
                        var row = TrackRow.make_collection_row (
                            feed.pic, "podcast", feed.name, feed.category.length > 0 ? feed.category : tr ("播客频道", "Podcast"),
                            () => open_podcast_requested (feed),
                            () => open_podcast_requested (feed),
                            (anchor, x, y) => {
                                Gtk.Box box;
                                var pop = TrackRow.make_popover (anchor, out box, x, y);
                                var b_play = TrackRow.make_menu_btn (tr ("立即播放", "Play"), false, "mz-play-symbolic");
                                b_play.clicked.connect (() => { pop.popdown (); open_podcast_requested (feed); });
                                box.append (b_play);
                                if (controller.library_enabled) {
                                    var b_dl = TrackRow.make_menu_btn (tr ("下载频道", "Download"), false, "mz-download-symbolic");
                                    b_dl.clicked.connect (() => { pop.popdown (); new Thread<void> ("muziko-pod-dl", () => { try { var list = new MuzikoClient ().fetch_podcast_episodes (feed); Idle.add (() => { if (alive) controller.download_tracks_requested (list, tr ("播客/", "Podcasts/") + feed.name); return Source.REMOVE; }); } catch (ServiceError e) { var err = e.message; Idle.add (() => { if (alive) controller.toast_requested (err.length > 0 ? err : tr ("下载频道失败", "Failed to download show"), true); return Source.REMOVE; }); } }); });
                                    box.append (b_dl);
                                }
                                var b_unsub = TrackRow.make_menu_btn (tr ("取消订阅", "Unfollow"), false, "mz-heart-fill-symbolic");
                                b_unsub.clicked.connect (() => { pop.popdown (); controller.user_store.toggle_podcast_sub (feed); controller.personal_updated (); controller.toast_requested (tr (@"已取消订阅：$(feed.name)", @"Unfollowed: $(feed.name)"), false); });
                                box.append (b_unsub);
                                if (feed.url.length > 0) {
                                    var b_copy = TrackRow.make_menu_btn (tr ("复制链接", "Copy"), false, "mz-ext-symbolic");
                                    b_copy.clicked.connect (() => { pop.popdown (); get_clipboard ().set_text (feed.url); controller.toast_requested (tr ("已复制", "Copied"), false); });
                                    box.append (b_copy);
                                }
                                pop.popup ();
                            },
                            false, tr ("订阅", "Show"),
                            cur_tr != null && cur_tr.kind == "podcast" && cur_tr.feed_url.length > 0 && cur_tr.feed_url == feed.url,
                            controller.is_playing || controller.is_buffering
                        );
                        if (feed.url.length > 0) rendered_coll_rows.insert ("pod:" + feed.url, row);
                        grid.attach (row, i % col_count, i / col_count, 1, 1);
                    }
                    for (int j = 0; j < pod_eps.length; j++) {
                        int ep_idx = j;
                        var ep = pod_eps[j];
                        var ep_row = new TrackRow (ep, cur_key.length > 0 && cur_key == ep.canonical_key (), true, ep.source_badge (), controller);
                        ep_row.play_requested.connect (() => controller.play_list (pod_eps, ep_idx));
                        rendered_rows.add (ep_row);
                        int pos = (int) subs.length + j;
                        grid.attach (ep_row, pos % col_count, pos / col_count, 1, 1);
                    }
                    list_box.append (grid);
                }
                return;
            }

            var list = current_tracks ();
            list_actions_changed (list.length > 0, has_downloadable ());
            if (list.length == 0) {
                string empty = filter_query.length > 0 ? tr ("没有匹配的曲目", "No matching tracks") : (mode == "fav"
                    ? tr ("暂无收藏，在播放条或播放页点击爱心即可收藏", "No favorites yet. Click the heart icon to save tracks.")
                    : (mode == "radio"
                        ? tr ("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet.")
                        : (mode == "hist" ? tr ("暂无最近播放记录", "No recent playback history") : tr ("歌单为空，可在正在播放浮层或右键菜单加入曲目", "Playlist is empty. Add tracks from Now Playing or the context menu."))));
                var lbl = new Gtk.Label (empty) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER };
                lbl.add_css_class ("mz-muted");
                lbl.margin_top = 25;
                lbl.margin_bottom = 25;
                list_box.append (lbl);
                return;
            }

            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;

            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";

            for (int i = 0; i < list.length; i++) {
                var item = list[i];
                bool is_fav = controller.is_track_favorite (item);
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    is_fav,
                    item.source_badge (),
                    controller,
                    false,
                    true,
                    i + 1
                );
                int row_idx = i;
                row.play_requested.connect (() => {
                    var picked = list[row_idx];
                    if (picked.kind == "radio" || (mode == "hist" && picked.kind == "podcast")) {
                        var single = new GenericArray<TrackItem> ();
                        single.add (picked);
                        controller.play_list (single, 0);
                    } else if (mode == "hist") {
                        var music = new GenericArray<TrackItem> ();
                        int m_idx = 0;
                        for (int k = 0; k < list.length; k++) {
                            if (list[k].kind != "radio" && list[k].kind != "podcast") {
                                if (k == row_idx) m_idx = music.length;
                                music.add (list[k]);
                            }
                        }
                        controller.play_list (music, m_idx);
                    } else {
                        controller.play_list (list, row_idx);
                    }
                });
                rendered_rows.add (row);
                grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
        }
    }
}

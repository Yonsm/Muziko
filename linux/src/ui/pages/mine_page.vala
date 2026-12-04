namespace Muziko {

    /**
     * 我的页：横向胶囊切换「音乐收藏 / 播客收藏 / 电台收藏 / 最近播放 / 自建歌单 / + 新建歌单」，
     * 圆角卡片内联展示曲目或播客频道，自建歌单曲目右侧保留 ✕ 移出按钮。
     */
    public class MinePage : Gtk.Box {
        private PlaybackController controller;
        private Gtk.SearchEntry filter_entry;
        private ChipsBar tabs_bar;
        private Gtk.Box list_box;

        private string mode = "fav"; // "fav" | "podcast" | "radio" | "hist" | "pl"
        private string active_playlist_id = "";
        private string filter_query = "";
        private int col_count = 1;
        private bool podcast_enabled = true;
        private bool radio_enabled = true;
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

        public signal void download_tracks_requested (GenericArray<TrackItem> tracks);
        public signal void open_podcast_requested (PodcastFeed feed);
        public signal void list_actions_changed (bool has_tracks, bool has_downloadable);
        public signal void playlist_context_requested (PlaylistInfo pl, Gtk.Widget anchor);

        public MinePage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.mode = UserStore.normalize_mine_tab (controller.user_store.mine_tab);

            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            bar.add_css_class ("mz-search-bar");
            filter_entry = new Gtk.SearchEntry ();
            filter_entry.placeholder_text = "筛选当前列表";
            filter_entry.hexpand = true;
            filter_entry.add_css_class ("mz-search-entry");
            filter_entry.search_changed.connect (() => {
                var next = filter_entry.text.strip ().down ();
                if (next == filter_query) return;
                filter_query = next;
                render_list ();
            });
            bar.append (filter_entry);
            append (bar);

            tabs_bar = new ChipsBar (true);
            tabs_bar.item_selected.connect (on_chip_clicked);
            tabs_bar.item_secondary_clicked.connect ((id, anchor) => {
                if (!id.has_prefix ("pl:")) return;
                var pid = id.substring (3);
                var pls = controller.user_store.playlists;
                for (int i = 0; i < pls.length; i++) if (pls[i].id == pid) { playlist_context_requested (pls[i], anchor); return; }
            });
            append (tabs_bar);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.vexpand = true;
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            ctrl.track_changed.connect (sync_playing_rows);
            ctrl.playback_state_changed.connect (sync_playing_rows);
            ctrl.personal_updated.connect (refresh);
            ctrl.vips_changed.connect (refresh);
            refresh ();
        }

        private void sync_playing_rows () {
            TrackRow.sync_rows (rendered_rows, controller);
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

        public void select_playlist (string pl_id) {
            mode = "pl";
            active_playlist_id = pl_id;
            refresh ();
        }

        public PlaylistInfo? active_playlist () {
            if (mode != "pl" || active_playlist_id.length == 0) return null;
            var pls = controller.user_store.playlists;
            for (int i = 0; i < pls.length; i++) if (pls[i].id == active_playlist_id) return pls[i];
            return null;
        }

        private bool matches_track (TrackItem t) {
            if (filter_query.length == 0) return true;
            return t.title.down ().contains (filter_query) || t.artist.down ().contains (filter_query) || t.album.down ().contains (filter_query);
        }

        public GenericArray<TrackItem> current_tracks () {
            GenericArray<TrackItem> src = new GenericArray<TrackItem> ();
            if (mode == "fav") src = controller.user_store.favorites;
            else if (mode == "radio") src = controller.user_store.radio_subs;
            else if (mode == "hist") src = controller.user_store.history;
            else if (mode != "podcast") {
                var pls = controller.user_store.playlists;
                for (int i = 0; i < pls.length; i++) if (pls[i].id == active_playlist_id) { src = pls[i].items; break; }
            }
            if (filter_query.length == 0) return src;
            var out = new GenericArray<TrackItem> ();
            for (int i = 0; i < src.length; i++) if (matches_track (src[i])) out.add (src[i]);
            return out;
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
            return mode != "podcast" && mode != "radio";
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

        public void activate () {
            if (mode == "pl" && active_playlist () != null) {
                refresh ();
                return;
            }
            var saved = UserStore.normalize_mine_tab (controller.user_store.mine_tab);
            string[] order = { saved, "hist", "fav", "podcast", "radio" };
            mode = "hist"; active_playlist_id = "";
            bool has_pod = controller.user_store.podcast_subs.length + controller.user_store.podcast_fav_episodes.length > 0;
            foreach (var id in order) {
                bool ok = (id == "hist" && controller.user_store.history.length > 0) || (id == "fav" && controller.user_store.favorites.length > 0) || (id == "podcast" && podcast_enabled && has_pod) || (id == "radio" && radio_enabled && controller.user_store.radio_subs.length > 0);
                if (ok) { mode = id; break; }
            }
            render_tabs (); render_list ();
        }

        public void refresh () {
            if (mode == "pl" && active_playlist () == null) { mode = "fav"; active_playlist_id = ""; }
            bool has_pod = controller.user_store.podcast_subs.length + controller.user_store.podcast_fav_episodes.length > 0;
            if ((mode == "podcast" && (!podcast_enabled || !has_pod)) ||
                (mode == "radio" && (!radio_enabled || controller.user_store.radio_subs.length == 0))) {
                mode = "hist";
                controller.user_store.mine_tab = "hist";
            }
            render_tabs ();
            render_list ();
        }

        private void render_tabs () {
            var items = new GenericArray<ChipItem> ();
            items.add (new ChipItem ("hist", "最近播放", mode == "hist"));
            var fav_n = controller.user_store.favorites.length;
            items.add (new ChipItem ("fav", fav_n > 0 ? @"音乐收藏 ($fav_n)" : "音乐收藏", mode == "fav"));
            var pod_n = controller.user_store.podcast_subs.length + controller.user_store.podcast_fav_episodes.length;
            if (podcast_enabled && pod_n > 0) {
                items.add (new ChipItem ("podcast", @"播客收藏 ($pod_n)", mode == "podcast"));
            }
            var rad_n = controller.user_store.radio_subs.length;
            if (radio_enabled && rad_n > 0) {
                items.add (new ChipItem ("radio", @"电台收藏 ($rad_n)", mode == "radio"));
            }
            var pls = controller.user_store.playlists;
            for (int i = 0; i < pls.length; i++) {
                var pl = pls[i];
                var lbl = pl.items.length > 0 ? @"$(pl.name) ($(pl.items.length))" : pl.name;
                items.add (new ChipItem (@"pl:$(pl.id)", lbl, mode == "pl" && active_playlist_id == pl.id));
            }
            tabs_bar.set_items (items);
        }

        private void on_chip_clicked (string id) {
            if (id == "fav" || id == "podcast" || id == "radio" || id == "hist") {
                mode = id;
                active_playlist_id = "";
                controller.user_store.mine_tab = id;
                controller.user_store.save ();
                refresh ();
                return;
            }
            if (id.has_prefix ("pl:")) {
                mode = "pl";
                active_playlist_id = id.substring (3);
                refresh ();
            }
        }


        private void render_list () {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            if (mode == "podcast") {
                var all_subs = controller.user_store.podcast_subs;
                var all_eps = controller.user_store.podcast_fav_episodes;
                var subs = new GenericArray<PodcastFeed> ();
                for (int i = 0; i < all_subs.length; i++) {
                    if (filter_query.length == 0 || all_subs[i].name.down ().contains (filter_query) || all_subs[i].category.down ().contains (filter_query)) subs.add (all_subs[i]);
                }
                var pod_eps = new GenericArray<TrackItem> ();
                for (int i = 0; i < all_eps.length; i++) if (matches_track (all_eps[i])) pod_eps.add (all_eps[i]);
                list_actions_changed (false, false);
                if (subs.length == 0 && pod_eps.length == 0) {
                    var lbl = new Gtk.Label (filter_query.length > 0 ? "没有匹配的曲目" : "暂无播客收藏，订阅频道或收藏单集后会显示在这里");
                    lbl.add_css_class ("mz-muted");
                    lbl.margin_top = 48;
                    lbl.margin_bottom = 48;
                    list_box.append (lbl);
                    return;
                }
                {
                    var grid = new Gtk.Grid ();
                    grid.column_homogeneous = true;
                    grid.column_spacing = 14;
                    grid.row_spacing = 4;
                    for (int i = 0; i < subs.length; i++) {
                        var feed = subs[i];
                        var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
                        row.add_css_class ("mz-row");
                        row.hexpand = true;

                        var cover = new CoverImage (feed.pic, 46, false, "podcast");
                        row.append (cover);

                        var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                        info.hexpand = true;
                        info.valign = Gtk.Align.CENTER;
                        var title_lbl = new Gtk.Label (feed.name);
                        title_lbl.xalign = 0.0f;
                        title_lbl.ellipsize = Pango.EllipsizeMode.END;
                        title_lbl.add_css_class ("mz-row-title");
                        var sub_lbl = new Gtk.Label (feed.category.length > 0 ? feed.category : "播客频道");
                        sub_lbl.xalign = 0.0f;
                        sub_lbl.add_css_class ("mz-row-sub");
                        info.append (title_lbl);
                        info.append (sub_lbl);
                        row.append (info);

                        var tag = new Gtk.Label ("订阅");
                        tag.add_css_class ("mz-tag");
                        tag.valign = Gtk.Align.CENTER;
                        row.append (tag);

                        var unsub_btn = new Gtk.Button.from_icon_name ("mz-heart-fill-symbolic");
                        unsub_btn.add_css_class ("mz-icon-btn");
                        unsub_btn.add_css_class ("fav-on");
                        unsub_btn.tooltip_text = "取消订阅";
                        unsub_btn.clicked.connect (() => {
                            controller.user_store.toggle_podcast_sub (feed);
                            controller.personal_updated ();
                            controller.toast_requested (@"已取消订阅：$(feed.name)", false);
                        });
                        row.append (unsub_btn);

                        var cur_tr = controller.current_track ();
                        if (cur_tr != null && cur_tr.kind == "podcast" && cur_tr.feed_url.length > 0 && cur_tr.feed_url == feed.url) {
                            row.add_css_class ("playing");
                        }
                        var click = new Gtk.GestureClick ();
                        click.button = Gdk.BUTTON_PRIMARY;
                        click.released.connect (() => open_podcast_requested (feed));
                        row.add_controller (click);

                        grid.attach (row, i % col_count, i / col_count, 1, 1);
                    }
                    for (int j = 0; j < pod_eps.length; j++) {
                        int ep_idx = j;
                        var ep = pod_eps[j];
                        var ep_row = new TrackRow (
                            ep, controller, ep.source_badge (), true, false,
                            () => controller.play_list (pod_eps, ep_idx),
                            null, null, null, null, null, null
                        );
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
                string empty = filter_query.length > 0 ? "没有匹配的曲目" : (mode == "fav"
                    ? "暂无收藏，在播放条或播放页点击爱心即可收藏"
                    : (mode == "radio"
                        ? "暂无电台收藏，在播放条或播放页点击爱心即可收藏"
                        : (mode == "hist" ? "暂无最近播放记录" : "歌单为空，可在正在播放浮层或右键菜单加入曲目")));
                var lbl = new Gtk.Label (empty);
                lbl.add_css_class ("mz-muted");
                lbl.margin_top = 48;
                lbl.margin_bottom = 48;
                list_box.append (lbl);
                return;
            }

            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;

            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            string pl_id = mode == "pl" ? active_playlist_id : "";

            for (int i = 0; i < list.length; i++) {
                var item = list[i];
                bool is_fav = controller.is_track_favorite (item);
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    is_fav,
                    item.source_badge (),
                    controller,
                    pl_id.length > 0,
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
                if (pl_id.length > 0) {
                    string target_pl = pl_id;
                    row.remove_playlist_requested.connect ((key) => {
                        controller.user_store.remove_from_playlist (target_pl, key);
                        controller.personal_updated ();
                        controller.toast_requested ("已移出歌单", false);
                    });
                }
                rendered_rows.add (row);
                grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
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

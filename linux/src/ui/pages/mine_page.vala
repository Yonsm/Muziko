namespace Muziko {

    /**
     * 我的页：横向胶囊切换「音乐收藏 / 播客收藏 / 电台收藏 / 最近播放 / 自建歌单 / + 新建歌单」，
     * 圆角卡片内联展示曲目或播客频道，自建歌单曲目右侧保留 ✕ 移出按钮。
     */
    public class MinePage : Gtk.Box {
        private PlaybackController controller;
        private ChipsBar tabs_bar;
        private Gtk.Box list_box;

        private string mode = "fav"; // "fav" | "podcasts" | "radios" | "hist" | "pl"
        private string active_playlist_id = "";
        private int col_count = 1;
        private bool podcast_enabled = true;
        private bool radio_enabled = true;
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

        public signal void add_to_playlist_requested (TrackItem track);
        public signal void download_tracks_requested (GenericArray<TrackItem> tracks);
        public signal void open_podcast_requested (PodcastFeed feed);
        public signal void list_actions_changed (bool has_tracks, bool has_downloadable);

        public MinePage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.mode = UserStore.normalize_mine_tab (controller.user_store.mine_tab);

            tabs_bar = new ChipsBar (true, true);
            tabs_bar.item_selected.connect (on_chip_clicked);
            append (tabs_bar);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);
            append (card);

            ctrl.track_changed.connect (sync_playing_rows);
            ctrl.playback_state_changed.connect (sync_playing_rows);
            ctrl.personal_updated.connect (refresh);
            refresh ();
        }

        private void sync_playing_rows () {
            TrackRow.sync_rows (rendered_rows, controller);
        }

        public void set_enabled_modules (bool podcast, bool radio) {
            podcast_enabled = podcast;
            radio_enabled = radio;
            if ((mode == "podcasts" && !podcast_enabled) || (mode == "radios" && !radio_enabled)) {
                mode = "fav";
                controller.user_store.mine_tab = "fav";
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

        public GenericArray<TrackItem> current_tracks () {
            if (mode == "fav") return controller.user_store.favorites;
            if (mode == "radios") return controller.user_store.radio_subs;
            if (mode == "hist") return controller.user_store.history;
            if (mode == "podcasts") return controller.user_store.podcast_ep_favs;
            var pls = controller.user_store.playlists;
            for (int i = 0; i < pls.length; i++) {
                if (pls[i].id == active_playlist_id) return pls[i].items;
            }
            return new GenericArray<TrackItem> ();
        }

        public bool has_downloadable () {
            var list = current_tracks ();
            for (int i = 0; i < list.length; i++) {
                if (list[i].is_downloadable ()) return true;
            }
            return false;
        }

        public bool supports_download () {
            return mode != "podcasts" && mode != "radios";
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            render_list ();
        }

        public void play_all () {
            var list = current_tracks ();
            if (list.length == 0) {
                controller.toast_requested ("当前列表为空", false);
                return;
            }
            controller.play_list (list, 0);
            controller.toast_requested (@"正在播放全部 · 共 $(list.length) 首", false);
        }

        public void activate () {
            var saved = UserStore.normalize_mine_tab (controller.user_store.mine_tab);
            string[] order = { saved, "hist", "fav", "podcasts", "radios" };
            mode = "hist"; active_playlist_id = "";
            foreach (var id in order) {
                bool ok = (id == "hist" && controller.user_store.history.length > 0) || (id == "fav" && controller.user_store.favorites.length > 0) || (id == "podcasts" && podcast_enabled && (controller.user_store.podcast_subs.length > 0 || controller.user_store.podcast_ep_favs.length > 0)) || (id == "radios" && radio_enabled && controller.user_store.radio_subs.length > 0);
                if (ok) { mode = id; break; }
            }
            render_tabs (); render_list ();
        }

        public void refresh () {
            if (mode != "pl" && ((mode == "podcasts" && !podcast_enabled) || (mode == "radios" && !radio_enabled))) mode = "hist";
            render_tabs ();
            render_list ();
        }

        private void render_tabs () {
            var items = new GenericArray<ChipItem> ();
            items.add (new ChipItem ("hist", "最近播放", mode == "hist"));
            var fav_n = controller.user_store.favorites.length;
            items.add (new ChipItem ("fav", fav_n > 0 ? @"音乐收藏 ($fav_n)" : "音乐收藏", mode == "fav"));
            if (podcast_enabled) {
                var pod_n = controller.user_store.podcast_subs.length + controller.user_store.podcast_ep_favs.length;
                items.add (new ChipItem ("podcasts", pod_n > 0 ? @"播客收藏 ($pod_n)" : "播客收藏", mode == "podcasts"));
            }
            if (radio_enabled) {
                var rad_n = controller.user_store.radio_subs.length;
                items.add (new ChipItem ("radios", rad_n > 0 ? @"电台收藏 ($rad_n)" : "电台收藏", mode == "radios"));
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
            if (id == "fav" || id == "podcasts" || id == "radios" || id == "hist") {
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
            if (mode == "podcasts") {
                var subs = controller.user_store.podcast_subs;
                var eps = controller.user_store.podcast_ep_favs;
                list_actions_changed (eps.length > 0, false);
                if (subs.length == 0 && eps.length == 0) {
                    var lbl = new Gtk.Label ("暂无播客收藏，在播客页点击「收藏频道」或单集爱心即可收录");
                    lbl.add_css_class ("mz-muted");
                    lbl.margin_top = 48;
                    lbl.margin_bottom = 48;
                    list_box.append (lbl);
                    return;
                }
                if (subs.length > 0) {
                    var grid = new Gtk.Grid ();
                    grid.column_homogeneous = true;
                    grid.column_spacing = 14;
                    grid.row_spacing = 4;
                    for (int i = 0; i < subs.length; i++) {
                        var feed = subs[i];
                        var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
                        row.add_css_class ("mz-row");
                        row.hexpand = true;

                        var cover = new CoverImage (feed.pic, 46, false, "%02d".printf (i + 1));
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

                        var unsub_btn = new Gtk.Button.from_icon_name ("emblem-favorite-symbolic");
                        unsub_btn.add_css_class ("mz-icon-btn");
                        unsub_btn.add_css_class ("fav-on");
                        unsub_btn.tooltip_text = "取消收藏";
                        unsub_btn.clicked.connect (() => {
                            controller.user_store.toggle_podcast_sub (feed);
                            controller.personal_updated ();
                            controller.toast_requested (@"已取消收藏：$(feed.name)", false);
                        });
                        row.append (unsub_btn);

                        var click = new Gtk.GestureClick ();
                        click.button = Gdk.BUTTON_PRIMARY;
                        click.released.connect (() => open_podcast_requested (feed));
                        info.add_controller (click);

                        grid.attach (row, i % col_count, i / col_count, 1, 1);
                    }
                    list_box.append (grid);
                }
                if (eps.length > 0) {
                    var ep_grid = new Gtk.Grid ();
                    ep_grid.column_homogeneous = true;
                    ep_grid.column_spacing = 14;
                    ep_grid.row_spacing = 4;
                    var cur = controller.current_track ();
                    var cur_key = cur != null ? cur.canonical_key () : "";
                    for (int i = 0; i < eps.length; i++) {
                        var item = eps[i];
                        var row = new TrackRow (
                            item,
                            cur_key.length > 0 && cur_key == item.canonical_key (),
                            true,
                            "播客单集",
                            controller,
                            false,
                            false,
                            i + 1
                        );
                        row.play_requested.connect (() => controller.play_now_top (item));
                        row.add_playlist_requested.connect ((t) => add_to_playlist_requested (t));
                        rendered_rows.add (row);
                        ep_grid.attach (row, i % col_count, i / col_count, 1, 1);
                    }
                    list_box.append (ep_grid);
                }
                return;
            }

            var list = current_tracks ();
            list_actions_changed (list.length > 0, has_downloadable ());
            if (list.length == 0) {
                string empty = mode == "fav"
                    ? "暂无收藏，点击曲目右侧爱心即可收藏"
                    : (mode == "radios"
                        ? "暂无电台收藏，点击任意电台右侧爱心即可收藏"
                        : (mode == "hist" ? "暂无最近播放记录" : "歌单为空，可在正在播放浮层或右键菜单加入曲目"));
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
                bool is_fav = item.kind == "radio"
                    ? controller.user_store.is_radio_subscribed (item.canonical_key (), item.url)
                    : controller.user_store.is_favorite (item.canonical_key ());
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
                row.play_requested.connect (() => controller.play_now_top (item));
                row.add_playlist_requested.connect ((t) => add_to_playlist_requested (t));
                row.download_requested.connect ((t) => {
                    var single = new GenericArray<TrackItem> ();
                    single.add (t);
                    download_tracks_requested (single);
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

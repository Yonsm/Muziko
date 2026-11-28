namespace Muziko {

    /**
     * 曲库页：统一使用「全部合集」筛选，支持后台自动扫描、选择音乐目录、重扫与分页加载。
     */
    public class LibraryPage : Gtk.Box {
        private const int PAGE_SIZE = 120;

        private PlaybackController controller;
        private MuzikoClient client;
        private Gtk.DropDown dir_dropdown;
        private Gtk.SearchEntry filter_entry;
        private Gtk.Label lbl_meta;
        private Gtk.ProgressBar scan_bar;
        private Gtk.Box list_box;
        private Gtk.Button btn_load_more;

        private GenericArray<string> dir_values = new GenericArray<string> ();
        private GenericArray<TrackItem> tracks = new GenericArray<TrackItem> ();
        private string active_dir = "";
        private string active_query = "";
        private int total_count = 0;
        private int col_count = 1;
        private uint req_seq = 0;
        private uint scan_poll_id = 0;
        private uint scan_anim_id = 0;
        private uint scan_hide_id = 0;
        private int64 scan_bar_since = 0;
        private bool updating_dropdown = false;

        public int total_tracks { get { return total_count; } }

        public signal void add_to_playlist_requested (TrackItem track);
        public signal void library_count_changed (int count);
        public signal void choose_directory_requested ();
        public signal void sources_reloaded (ServiceSummary summary);
        private bool remote_mode = false;
        private bool is_scanning = false;
        private bool alive = true;
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();

        public void set_remote_mode (bool remote) { remote_mode = remote; }

        public override void dispose () {
            alive = false;
            if (scan_poll_id > 0) { Source.remove (scan_poll_id); scan_poll_id = 0; }
            if (scan_anim_id > 0) { Source.remove (scan_anim_id); scan_anim_id = 0; }
            if (scan_hide_id > 0) { Source.remove (scan_hide_id); scan_hide_id = 0; }
            base.dispose ();
        }

        public LibraryPage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.client = new MuzikoClient ();

            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);

            dir_values.add ("");
            dir_dropdown = new Gtk.DropDown.from_strings ({ "全部合集" });
            dir_dropdown.visible = false;
            dir_dropdown.notify["selected"].connect (() => {
                if (updating_dropdown) return;
                uint idx = dir_dropdown.selected;
                if (idx < dir_values.length) {
                    active_dir = dir_values[(int) idx];
                    refresh (false);
                }
            });
            bar.append (dir_dropdown);

            var search_wrap = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            search_wrap.add_css_class ("mz-search-bar");
            search_wrap.hexpand = true;

            filter_entry = new Gtk.SearchEntry ();
            filter_entry.placeholder_text = "筛选歌曲或歌手";
            filter_entry.hexpand = true;
            filter_entry.add_css_class ("mz-search-entry");
            filter_entry.activate.connect (() => {
                active_query = filter_entry.text;
                refresh (false);
            });
            filter_entry.search_changed.connect (() => {
                if (filter_entry.text.length == 0 && active_query.length > 0) {
                    active_query = "";
                    refresh (false);
                }
            });
            search_wrap.append (filter_entry);
            bar.append (search_wrap);

            var btn_search = new Gtk.Button.with_label ("搜索");
            btn_search.add_css_class ("mz-btn-primary");
            btn_search.clicked.connect (() => {
                active_query = filter_entry.text;
                refresh (false);
            });
            bar.append (btn_search);

            lbl_meta = new Gtk.Label ("");
            lbl_meta.add_css_class ("mz-muted");
            bar.append (lbl_meta);
            append (bar);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            var list_overlay = new Gtk.Overlay ();
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            list_overlay.child = list_box;
            scan_bar = new Gtk.ProgressBar ();
            scan_bar.add_css_class ("mz-scan-bar");
            scan_bar.pulse_step = 0.28;
            scan_bar.valign = Gtk.Align.START;
            scan_bar.can_target = false;
            scan_bar.visible = false;
            list_overlay.add_overlay (scan_bar);
            card.append (list_overlay);
            append (card);

            btn_load_more = new Gtk.Button.with_label ("继续加载");
            btn_load_more.add_css_class ("mz-btn-soft");
            btn_load_more.halign = Gtk.Align.CENTER;
            btn_load_more.visible = false;
            btn_load_more.clicked.connect (load_more);
            append (btn_load_more);

            ctrl.track_changed.connect (sync_playing_rows);
            ctrl.playback_state_changed.connect (sync_playing_rows);
            ctrl.personal_updated.connect (render_tracks);
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (tracks.length > 0) render_tracks ();
        }

        public void play_all () {
            if (tracks.length == 0) {
                controller.toast_requested ("当前曲库为空", false);
                return;
            }
            controller.play_list (tracks, 0);
            controller.toast_requested (@"正在播放全部 · 共 $(tracks.length) 首", false);
        }

        public void sync_scan_bar (bool on) {
            if (!alive) return;
            if (on) {
                is_scanning = true;
                if (scan_hide_id > 0) { Source.remove (scan_hide_id); scan_hide_id = 0; }
                if (scan_bar_since == 0) scan_bar_since = GLib.get_monotonic_time ();
                scan_bar.visible = true;
                if (scan_anim_id == 0) {
                    scan_anim_id = Timeout.add (90, () => {
                        if (!alive || !scan_bar.visible) { scan_anim_id = 0; return Source.REMOVE; }
                        scan_bar.pulse ();
                        return Source.CONTINUE;
                    });
                }
                return;
            }
            if (scan_bar_since == 0) return;
            int elapsed_ms = (int) ((GLib.get_monotonic_time () - scan_bar_since) / 1000);
            scan_bar_since = 0;
            uint wait_ms = elapsed_ms < 1000 ? (uint) (1000 - elapsed_ms) : 0;
            if (scan_hide_id > 0) Source.remove (scan_hide_id);
            scan_hide_id = Timeout.add (wait_ms, () => {
                scan_hide_id = 0;
                if (alive) scan_bar.visible = false;
                if (scan_anim_id > 0) { Source.remove (scan_anim_id); scan_anim_id = 0; }
                return Source.REMOVE;
            });
        }

        public void trigger_rescan () {
            is_scanning = true;
            sync_scan_bar (true);
            if (tracks.length == 0) render_tracks ();
            new Thread<void> ("muziko-rescan", () => {
                try {
                    client.rescan_local ();
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        refresh (true);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_scanning = false;
                        sync_scan_bar (false);
                        if (tracks.length == 0) render_tracks ();
                        controller.toast_requested (@"重扫失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        public void refresh (bool include_dirs) {
            req_seq++;
            uint seq = req_seq;
            var dir = active_dir;
            var q = active_query;
            if (scan_poll_id > 0) {
                Source.remove (scan_poll_id);
                scan_poll_id = 0;
            }

            new Thread<void> ("muziko-local", () => {
                try {
                    var page = client.fetch_local (dir, q, 0, PAGE_SIZE, include_dirs);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        if (page.health != null) {
                            active_query = "";
                            filter_entry.text = "";
                            sources_reloaded (page.health);
                            return Source.REMOVE;
                        }
                        tracks = page.tracks;
                        total_count = page.total;
                        lbl_meta.label = @"$(page.total) 首曲目";
                        is_scanning = page.scanning;
                        sync_scan_bar (page.scanning);
                        if (include_dirs) rebuild_dir_dropdown (page);
                        update_load_more ();
                        render_tracks ();
                        library_count_changed (total_count);

                        if (page.scanning) {
                            scan_poll_id = Timeout.add (800, () => {
                                scan_poll_id = 0;
                                if (!alive) return Source.REMOVE;
                                refresh (true);
                                return Source.REMOVE;
                            });
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        is_scanning = false;
                        sync_scan_bar (false);
                        lbl_meta.label = "—";
                        show_empty (@"加载失败：$err");
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void load_more () {
            uint seq = req_seq;
            var dir = active_dir;
            var q = active_query;
            int offset = (int) tracks.length;
            btn_load_more.sensitive = false;
            btn_load_more.label = "加载中...";

            new Thread<void> ("muziko-local-more", () => {
                try {
                    var page = client.fetch_local (dir, q, offset, PAGE_SIZE, false);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        for (int i = 0; i < page.tracks.length; i++) {
                            tracks.add (page.tracks[i]);
                        }
                        total_count = page.total;
                        update_load_more ();
                        render_tracks ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        update_load_more ();
                        controller.toast_requested (@"加载失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void rebuild_dir_dropdown (LocalLibraryPage page) {
            updating_dropdown = true;
            dir_values = new GenericArray<string> ();
            var labels = new GenericArray<string> ();

            dir_values.add ("");
            labels.add (@"全部合集 ($(page.total))");
            uint selected_idx = 0;

            for (int i = 0; i < page.dirs.length; i++) {
                var d = page.dirs[i];
                dir_values.add (d);
                int cnt = page.dir_counts.lookup (d);
                labels.add (cnt > 0 ? @"$d ($cnt)" : d);
                if (d == active_dir) selected_idx = (uint) (i + 1);
            }

            dir_dropdown.visible = page.dirs.length > 0;
            string[] arr = new string[labels.length];
            for (int i = 0; i < labels.length; i++) arr[i] = labels[i];
            dir_dropdown.model = new Gtk.StringList (arr);
            dir_dropdown.selected = selected_idx;
            updating_dropdown = false;
        }

        private void update_load_more () {
            int rem = total_count - (int) tracks.length;
            btn_load_more.visible = rem > 0;
            if (rem > 0) {
                btn_load_more.label = @"继续加载（剩余 $rem 首）";
            }
        }

        private void sync_playing_rows () {
            if (alive) TrackRow.sync_rows (rendered_rows, controller);
        }

        private void render_tracks () {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            if (tracks.length == 0) {
                if (is_scanning) {
                    show_empty ("正在扫描曲库...");
                } else if (!remote_mode && active_query.length == 0 && filter_entry.text.length == 0 && active_dir.length == 0) {
                    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
                    box.halign = Gtk.Align.CENTER;
                    box.margin_top = 48; box.margin_bottom = 48;
                    var lbl = new Gtk.Label ("暂无本地音频");
                    lbl.add_css_class ("mz-muted");
                    var btn = new Gtk.Button.with_label ("切换曲库目录");
                    btn.add_css_class ("mz-btn-primary");
                    btn.halign = Gtk.Align.CENTER;
                    btn.clicked.connect (() => choose_directory_requested ());
                    box.append (lbl); box.append (btn);
                    list_box.append (box);
                } else {
                    show_empty (remote_mode ? "远程曲库暂无音频" : "没有匹配的曲目");
                }
                return;
            }
            var grid = new Gtk.Grid ();
            grid.column_homogeneous = true;
            grid.column_spacing = 14;
            grid.row_spacing = 4;

            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            for (int i = 0; i < tracks.length; i++) {
                var item = tracks[i];
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    controller.user_store.is_favorite (item.canonical_key ()),
                    "",
                    controller,
                    false,
                    false,
                    i + 1
                );
                row.play_requested.connect (() => controller.play_now_top (item));
                row.add_playlist_requested.connect ((t) => add_to_playlist_requested (t));
                rendered_rows.add (row);
                grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
            list_box.append (grid);
        }

        private void show_empty (string msg) {
            clear_box (list_box);
            rendered_rows = new GenericArray<TrackRow> ();
            var lbl = new Gtk.Label (msg);
            lbl.add_css_class ("mz-muted");
            lbl.margin_top = 48;
            lbl.margin_bottom = 48;
            list_box.append (lbl);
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

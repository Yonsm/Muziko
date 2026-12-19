namespace Muziko {

    /**
     * 曲库页：统一使用「全部合集」筛选，支持后台自动扫描、选择音乐目录、重扫与分页加载。
     */
    public class LibraryPage : Gtk.Box {
        private const int PAGE_SIZE = 200;
        private int local_offset = 0;

        private PlaybackController controller;
        private MuzikoClient client;
        private ChipsBar dir_chips;
        private SearchBox filter_entry;
        private Gtk.Box list_box;
        private Gtk.Grid? tracks_grid = null;
        private Gtk.Button btn_load_more;

        private GenericArray<string> all_dirs = new GenericArray<string> ();
        private HashTable<string, int> dir_counts = new HashTable<string, int> (str_hash, str_equal);
        private GenericArray<TrackItem> raw_tracks = new GenericArray<TrackItem> ();
        private GenericArray<TrackItem> tracks = new GenericArray<TrackItem> ();
        private string active_dir = "";
        private string active_query = "";
        private int total_count = 0;
        private int col_count = 1;
        private uint req_seq = 0;
        private uint scan_poll_id = 0;

        public int total_tracks { get { int all_n = dir_counts.lookup (""); return all_n > 0 ? all_n : total_count; } }
        public string current_dir { get { return active_dir; } }

        public signal void choose_directory_requested ();
        public signal void transfer_imported (TransferImportResult res);
        public signal void loading_changed (bool loading);
        public signal void dir_context_requested (string dir, Gtk.Widget anchor, double x, double y);
        private bool remote_mode = false;
        private bool is_scanning = false;
        private bool alive = true;
        private ulong[] sig_ids = {};
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();
        private HashTable<string, Gtk.Box> rendered_coll_rows = new HashTable<string, Gtk.Box> (str_hash, str_equal);

        public void set_remote_mode (bool remote) { remote_mode = remote; }

        public override void dispose () {
            alive = false;
            foreach (ulong hid in sig_ids) {
                if (hid > 0) controller.disconnect (hid);
            }
            sig_ids = {};
            if (scan_poll_id > 0) { Source.remove (scan_poll_id); scan_poll_id = 0; }
            base.dispose ();
        }

        public LibraryPage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.client = new MuzikoClient ();

            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            bar.add_css_class ("mz-search-bar");

            filter_entry = new SearchBox (tr ("歌曲、歌手或天书", "Song, artist, or Tianshu"));
            filter_entry.activate.connect (() => {
                active_query = filter_entry.text.strip ();
                refresh (false);
            });
            filter_entry.search_changed.connect (() => {
                if (filter_entry.text.length == 0 && active_query.length > 0) {
                    active_query = "";
                    refresh (false);
                }
            });
            bar.append (filter_entry);
            append (bar);

            dir_chips = new ChipsBar (true);
            dir_chips.visible = false;
            dir_chips.item_selected.connect ((id) => {
                if (id != active_dir) { active_dir = id; render_dir_chips (); refresh (false); }
            });
            append (dir_chips);

            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            card.add_css_class ("mz-card");
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            card.append (list_box);

            btn_load_more = new Gtk.Button.with_label (tr ("加载更多", "Load More"));
            btn_load_more.add_css_class ("mz-btn-soft");
            btn_load_more.halign = Gtk.Align.CENTER;
            btn_load_more.margin_top = 8;
            btn_load_more.margin_bottom = 4;
            btn_load_more.visible = false;
            btn_load_more.clicked.connect (load_more);
            card.append (btn_load_more);
            append (card);

            sig_ids += ctrl.track_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playback_state_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playlist_loading_changed.connect (sync_playing_rows);
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (tracks.length > 0) render_tracks ();
        }

        public GenericArray<TrackItem> current_tracks () {
            return tracks;
        }

        public void sync_scan_bar (bool on) {
            if (!alive) return;
            if (on) is_scanning = true;
            loading_changed (on);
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
                        controller.toast_requested (err.length > 0 ? err : tr ("重扫失败", "Rescan failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private static GenericArray<TrackItem> sort_local_items (GenericArray<TrackItem> list, string sort) {
            if (UserStore.normalize_sort (sort) == "" || list.length <= 1) return list;
            var dirs = new GenericArray<TrackItem> ();
            var items = new GenericArray<TrackItem> ();
            for (int i = 0; i < list.length; i++) {
                if (list[i].kind == "playlist") dirs.add (list[i]); else items.add (list[i]);
            }
            var out_list = UserStore.sort_tracks (dirs, sort.has_suffix ("_desc") ? "title_desc" : "title");
            var sorted_items = UserStore.sort_tracks (items, sort);
            for (int i = 0; i < sorted_items.length; i++) out_list.add (sorted_items[i]);
            return out_list;
        }

        public void apply_sort () {
            tracks = sort_local_items (raw_tracks, controller.user_store.sort);
            render_tracks ();
        }

        public void refresh (bool include_dirs) {
            req_seq++;
            btn_load_more.sensitive = true;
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
                        if (page.transfer != null) {
                            active_query = "";
                            filter_entry.text = "";
                            transfer_imported (page.transfer);
                            if (page.transfer.kind != "sources") refresh (true);
                            return Source.REMOVE;
                        }
                        raw_tracks = page.tracks;
                        tracks = sort_local_items (raw_tracks, controller.user_store.sort);
                        local_offset = (int) page.tracks.length;
                        total_count = page.total;
                        is_scanning = page.scanning;
                        sync_scan_bar (page.scanning);
                        if (include_dirs) rebuild_dir_dropdown (page);
                        update_load_more ();
                        render_tracks ();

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
                        show_error (err, () => refresh (include_dirs));
                        return Source.REMOVE;
                    });
                }
            });
        }

        public void try_load_more () {
            if (btn_load_more.visible && btn_load_more.sensitive) load_more ();
        }

        private void load_more () {
            if (!btn_load_more.sensitive || local_offset >= total_count) return;
            uint seq = req_seq;
            var dir = active_dir;
            var q = active_query;
            int offset = local_offset;
            btn_load_more.sensitive = false;
            btn_load_more.label = tr ("加载中…", "Loading…");

            new Thread<void> ("muziko-local-more", () => {
                try {
                    var page = client.fetch_local (dir, q, offset, PAGE_SIZE, false);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        int start = (int) tracks.length;
                        var seen = new GenericSet<string> (str_hash, str_equal);
                        for (int i = 0; i < raw_tracks.length; i++) seen.add (raw_tracks[i].canonical_key ());
                        var fresh = new GenericArray<TrackItem> ();
                        for (int i = 0; i < page.tracks.length; i++) {
                            var k = page.tracks[i].canonical_key ();
                            if (!seen.contains (k)) {
                                seen.add (k);
                                raw_tracks.add (page.tracks[i]);
                                fresh.add (page.tracks[i]);
                            }
                        }
                        var sorted_fresh = sort_local_items (fresh, controller.user_store.sort);
                        for (int i = 0; i < sorted_fresh.length; i++) tracks.add (sorted_fresh[i]);
                        local_offset += (int) page.tracks.length;
                        total_count = page.tracks.length == 0 ? local_offset : page.total;
                        update_load_more ();
                        if (tracks_grid != null && start > 0) append_track_rows (start);
                        else render_tracks ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        update_load_more ();
                        controller.toast_requested (err.length > 0 ? err : tr ("加载失败", "Failed to load"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void rebuild_dir_dropdown (LocalLibraryPage page) {
            all_dirs = page.dirs;
            dir_counts = page.dir_counts;
            bool has_dirs = page.dirs.length > 0;
            if (!page.scanning || has_dirs) ConfigStore.set_has_local_dirs (has_dirs);
            bool dir_missing = false;
            if (active_dir.length > 0) {
                bool found = false;
                for (int i = 0; i < all_dirs.length; i++) {
                    if (all_dirs[i] == active_dir) { found = true; break; }
                }
                if (!found) {
                    active_dir = "";
                    dir_missing = true;
                }
            }
            render_dir_chips ();
            if (dir_missing) refresh (false);
        }

        private void render_dir_chips () {
            if (all_dirs.length == 0) { dir_chips.visible = false; return; }
            int all_n = total_tracks;
            var items = new GenericArray<ChipItem> ();
            items.add (new ChipItem ("", tr (@"全部 ($all_n)", @"All ($all_n)"), active_dir == ""));
            for (int i = 0; i < all_dirs.length; i++) {
                var d = all_dirs[i];
                var name = d == "." ? tr ("曲库", "Library") : d;
                int cnt = dir_counts.lookup (d);
                items.add (new ChipItem (d, cnt > 0 ? @"$name ($cnt)" : name, active_dir == d));
            }
            dir_chips.set_items (items);
            dir_chips.visible = true;
        }



        private void update_load_more () {
            int rem = total_count - local_offset;
            btn_load_more.visible = rem > 0;
            if (rem > 0) {
                btn_load_more.label = tr (@"加载更多（剩余 $rem 首）", @"Load More ($rem left)");
            }
        }

        private void sync_playing_rows () {
            if (!alive) return;
            TrackRow.sync_rows (rendered_rows, controller);
            bool has_q = controller.user_store.queue.length > 0, is_pl = controller.is_playing || controller.is_buffering;
            rendered_coll_rows.foreach ((key, row) => TrackRow.sync_collection_row (row, has_q && controller.active_playlist_key == key, is_pl, controller.loading_playlist_key == key));
        }

        private void append_track_rows (int start_idx) {
            if (tracks_grid == null) return;
            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            var playable = new GenericArray<TrackItem> ();
            for (int k = 0; k < tracks.length; k++) if (tracks[k].kind != "playlist") playable.add (tracks[k]);
            int grid_pos = rendered_rows.length;
            for (int i = start_idx; i < tracks.length; i++) {
                var item = tracks[i];
                if (item.kind == "playlist") continue;
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    controller.user_store.is_favorite (item.canonical_key ()),
                    "",
                    controller,
                    false,
                    false,
                    grid_pos + 1
                );
                int row_idx = grid_pos;
                row.play_requested.connect (() => controller.play_list (playable, row_idx));
                rendered_rows.add (row);
                tracks_grid.attach (row, grid_pos % col_count, grid_pos / col_count, 1, 1);
                grid_pos++;
            }
        }

        private void render_tracks () {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            var sub_items = new GenericArray<TrackItem> ();
            for (int i = 0; i < tracks.length; i++) if (tracks[i].kind == "playlist") sub_items.add (tracks[i]);
            if (sub_items.length > 0) {
                var sgrid = new Gtk.Grid ();
                sgrid.column_homogeneous = true; sgrid.column_spacing = 14; sgrid.row_spacing = 4;
                for (int i = 0; i < sub_items.length; i++) {
                    var sd = sub_items[i];
                    var sd_dir = sd.rid;
                    var dir_key = "_libdir:" + sd_dir;
                    var row = TrackRow.make_collection_row (
                        "", "library", sd.title, sd.artist.length > 0 ? sd.artist : tr ("目录", "Folder"),
                        () => controller.open_playlist_async ("_libdir", sd_dir, false, 500),
                        () => controller.open_playlist_async ("_libdir", sd_dir, true, 500),
                        (anchor, x, y) => dir_context_requested (sd_dir, anchor, x, y),
                        controller.loading_playlist_key == dir_key, "",
                        controller.active_playlist_key == dir_key && controller.user_store.queue.length > 0,
                        controller.is_playing || controller.is_buffering
                    );
                    rendered_coll_rows.insert (dir_key, row);
                    sgrid.attach (row, i % col_count, i / col_count, 1, 1);
                }
                list_box.append (sgrid);
            }
            if (tracks.length == 0) {
                if (is_scanning) {
                    show_empty (tr ("正在扫描曲库…", "Scanning library…"));
                } else if (!remote_mode && active_query.length == 0 && filter_entry.text.length == 0 && active_dir.length == 0) {
                    var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
                    box.halign = Gtk.Align.CENTER;
                    box.margin_top = 25; box.margin_bottom = 25;
                    var lbl = new Gtk.Label (tr ("暂无本地音频", "No local audio files"));
                    lbl.add_css_class ("mz-muted");
                    var btn = new Gtk.Button.with_label (tr ("选择目录", "Choose Folder"));
                    btn.add_css_class ("mz-btn-primary");
                    btn.halign = Gtk.Align.CENTER;
                    btn.clicked.connect (() => choose_directory_requested ());
                    box.append (lbl); box.append (btn);
                    list_box.append (box);
                } else {
                    show_empty (remote_mode ? tr ("远程曲库暂无音频", "No audio files in remote library") : tr ("没有匹配的曲目", "No matching tracks"));
                }
                return;
            }
            tracks_grid = new Gtk.Grid ();
            tracks_grid.column_homogeneous = true;
            tracks_grid.column_spacing = 14;
            tracks_grid.row_spacing = 4;
            append_track_rows (0);
            list_box.append (tracks_grid);
        }

        public void show_error (string msg, owned TrackRow.RowAction? on_retry = null) {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            list_box.append (TrackRow.make_error_box (msg, (owned) on_retry));
        }

        private void show_empty (string msg) {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            var lbl = new Gtk.Label (msg);
            lbl.add_css_class ("mz-muted");
            lbl.wrap = true;
            lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
            lbl.justify = Gtk.Justification.CENTER;
            lbl.margin_top = 25;
            lbl.margin_bottom = 25;
            list_box.append (lbl);
        }

        public void focus_search () { filter_entry.grab_focus (); }

        public bool exit_search () {
            if (active_query.length == 0 && filter_entry.text.length == 0) return false;
            active_query = "";
            filter_entry.text = "";
            refresh (true);
            return true;
        }
    }
}

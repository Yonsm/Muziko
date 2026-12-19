namespace Muziko {

    /**
     * 发现页：音源筛选胶囊、最近搜索、官方榜单胶囊（左右翻页、切音源保留所属榜单、加载中与失败重试）、
     * 批量下载、播放全部与分页加载。
     */
    public class DiscoverPage : Gtk.Box {
        private PlaybackController controller;
        private MuzikoClient client;
        private Gtk.Box source_bar;
        private SearchBox search_entry;
        private ChipsBar board_chips;
        private Gtk.Box list_box;
        private Gtk.Grid? tracks_grid = null;
        private Gtk.Button btn_load_more;

        private ServiceSummary summary = new ServiceSummary ();
        private GenericArray<string> sources = new GenericArray<string> ();
        private GenericArray<BoardInfo> all_boards = new GenericArray<BoardInfo> ();
        private HashTable<string, string> saved_board_by_src = new HashTable<string, string> (str_hash, str_equal);
        private string active_source = "";
        private string active_board_id = "";
        private bool in_search_mode = false;
        private GenericArray<TrackItem> current_tracks = new GenericArray<TrackItem> ();
        private string board_query = "";
        private string search_query = "";
        private string search_source = "";
        private int board_offset = 0;
        private uint req_seq = 0;
        private int col_count = 1;
        private int last_layout_width = 0;
        private bool collapse_sources = false;
        private bool loaded = false;
        public signal void loading_changed (bool loading);
        public signal void open_queue_requested ();
        public signal void populate_online_playlist_menu (Gtk.Box box, Gtk.Popover pop, TrackItem pl);
        public void cancel_loading () { req_seq++; loading_changed (false); btn_load_more.sensitive = true; btn_load_more.label = tr ("加载更多", "Load More"); render_board_chips (); if (current_tracks.length == 0) show_empty (tr ("已取消加载", "Loading cancelled")); }
        private GenericArray<TrackRow> rendered_rows = new GenericArray<TrackRow> ();
        private HashTable<string, Gtk.Box> rendered_coll_rows = new HashTable<string, Gtk.Box> (str_hash, str_equal);

        public signal void download_tracks_requested (GenericArray<TrackItem> tracks, string dir);
        public signal void list_actions_changed (bool has_tracks, bool has_downloadable);

        private BoardInfo? active_board_obj () {
            for (int i = 0; i < all_boards.length; i++) if (all_boards[i].id == active_board_id) return all_boards[i];
            return null;
        }
        public string current_board_name () { var b = active_board_obj (); return (!in_search_mode && b != null) ? b.name : ""; }
        public string current_search_query () { return in_search_mode ? search_entry.text.strip () : ""; }
        private bool is_playlist_board () { var b = active_board_obj (); return b != null && b.is_playlists (); }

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

        public DiscoverPage (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 14);
            this.controller = ctrl;
            this.client = new MuzikoClient ();
            this.active_source = ctrl.user_store.online_source;

            // 搜索与音源筛选条
            var top_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            top_row.add_css_class ("mz-search-bar");
            source_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            source_bar.add_css_class ("mz-seg-box");

            search_entry = new SearchBox (tr ("歌曲、歌手或链接", "Songs, artists, or URL"));
            search_entry.search_changed.connect (() => { if (search_entry.text.length == 0 && in_search_mode) show_board_for_source (); });
            search_entry.activate.connect (trigger_search);
            search_entry.history_selected.connect ((kw) => {
                search_entry.text = kw;
                trigger_search ();
            });
            search_entry.clear_history_requested.connect (() => {
                controller.user_store.clear_search_history ();
                render_search_history ();
            });

            top_row.append (source_bar);
            top_row.append (search_entry);
            append (top_row);

            // 官方榜单胶囊栏（带左右翻页箭头）
            board_chips = new ChipsBar (true);
            board_chips.item_selected.connect (on_board_chip_clicked);
            append (board_chips);

            // 圆角曲目列表卡片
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
            btn_load_more.clicked.connect (load_more_board);
            card.append (btn_load_more);
            append (card);

            sig_ids += ctrl.track_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playback_state_changed.connect (sync_playing_rows);
            sig_ids += ctrl.playlist_loading_changed.connect (sync_playing_rows);
            sig_ids += ctrl.personal_updated.connect (() => {
                render_search_history ();
            });
            sig_ids += ctrl.vips_changed.connect (render_tracks);

            render_search_history ();
        }

        public void set_active_source (string id) {
            active_source = id;
            controller.user_store.online_source = id;
            controller.user_store.save ();
        }

        public void load_summary (ServiceSummary sum) {
            summary = sum;
            load_initial (sum.online_sources);
        }

        public void load_initial (GenericArray<string> online_sources) {
            sources = online_sources;
            if (active_source.length > 0) {
                bool valid = false;
                for (int i = 0; i < online_sources.length; i++) {
                    if (online_sources[i] == active_source) { valid = true; break; }
                }
                if (!valid) {
                    active_source = "";
                    controller.user_store.online_source = "";
                }
            }
            if (last_layout_width > 0) {
                collapse_sources = should_collapse_sources (last_layout_width);
            }
            render_source_bar ();
            if (!in_search_mode && filtered_boards ().length == 0) board_chips.show_skeleton ();
            show_empty (tr ("正在加载榜单…", "Loading charts…"));
            loaded = true;
            uint seq = ++req_seq;
            loading_changed (true);

            new Thread<void> ("muziko-boards", () => {
                try {
                    var res = client.fetch_boards_with_first ("", true, 30);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        all_boards = res.boards;
                        if (active_source.length == 0 && res.first_board_id.length > 0 && res.boards.length > 0 && res.boards[0].id == res.first_board_id) {
                            in_search_mode = false;
                            active_board_id = res.first_board_id;
                            saved_board_by_src.insert ("", active_board_id);
                            current_tracks = res.tracks;
                            board_offset = (int) res.tracks.length;
                            btn_load_more.visible = res.has_more && board_offset < 500;
                            render_board_chips ();
                            if (res.tracks.length == 0 && res.first_error.length > 0) {
                                loaded = false;
                                show_error (res.first_error, () => load_board (active_board_id));
                            } else {
                                render_tracks ();
                            }
                        } else {
                            show_board_for_source ();
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        render_board_chips ();
                        if (current_tracks.length == 0) loaded = false;
                        show_error (err, () => load_initial (sources));
                        return Source.REMOVE;
                    });
                }
            });
        }

        public void ensure_loaded () {
            if (loaded || current_tracks.length > 0 || sources.length == 0) return;
            load_initial (sources);
        }

        public void refresh () {
            if (in_search_mode && search_entry.text.length > 0) trigger_search ();
            else if (active_board_id.length > 0) load_board (active_board_id);
            else if (sources.length > 0) load_initial (sources);
        }

        public GenericArray<TrackItem> get_current_tracks () {
            return current_tracks;
        }

        public bool has_downloadable () {
            for (int i = 0; i < current_tracks.length; i++) {
                if (current_tracks[i].is_downloadable ()) return true;
            }
            return false;
        }

        public void set_column_count (int cols) {
            int clamped = cols.clamp (1, 3);
            if (col_count == clamped) return;
            col_count = clamped;
            if (current_tracks.length > 0) render_tracks ();
        }

        private bool should_collapse_sources (int width) {
            if (sources.length <= 1 || width <= 0) return false;
            int est_bar = ((int) sources.length + 1) * 66 + 24;
            return width < int.max (680, est_bar + 380);
        }

        public void set_layout_width (int width) {
            last_layout_width = width;
            bool next_collapse = should_collapse_sources (width);
            if (next_collapse == collapse_sources) return;
            collapse_sources = next_collapse;
            render_source_bar ();
        }

        private void select_source (string id) {
            if (active_source == id) return;
            active_source = id;
            controller.user_store.online_source = id;
            controller.user_store.save ();
            render_source_bar ();
            if (in_search_mode && search_entry.text.length > 0) {
                trigger_search ();
            } else {
                show_board_for_source ();
            }
        }

        private void render_source_bar () {
            TrackRow.clear_box (source_bar);
            if (sources.length <= 1) {
                source_bar.visible = false;
                active_source = sources.length == 1 ? sources[0] : "";
                return;
            }
            source_bar.visible = true;
            if (collapse_sources) {
                string cur_lbl = active_source.length == 0 ? tr ("全部", "All") : summary.source_short_name (active_source);
                var btn = new Gtk.Button.with_label (@"$cur_lbl ▾");
                btn.add_css_class ("mz-chip");
                btn.add_css_class ("active");
                btn.clicked.connect (() => {
                    Gtk.Box box;
                    var pop = TrackRow.make_popover (btn, out box);
                    var b_all = TrackRow.make_menu_btn (tr ("全部", "All"));
                    if (active_source.length == 0) b_all.add_css_class ("accent");
                    b_all.clicked.connect (() => { pop.popdown (); select_source (""); });
                    box.append (b_all);
                    for (int i = 0; i < sources.length; i++) {
                        string sid = sources[i];
                        var b = TrackRow.make_menu_btn (summary.source_short_name (sid));
                        if (active_source == sid) b.add_css_class ("accent");
                        b.clicked.connect (() => { pop.popdown (); select_source (sid); });
                        box.append (b);
                    }
                    pop.popup ();
                });
                source_bar.append (btn);
                return;
            }
            add_source_btn ("", tr ("全部", "All"));
            for (int i = 0; i < sources.length; i++) {
                var id = sources[i];
                add_source_btn (id, summary.source_short_name (id));
            }
        }

        private void add_source_btn (string id, string label) {
            var btn = new Gtk.Button.with_label (label);
            btn.add_css_class ("mz-chip");
            if (active_source == id) btn.add_css_class ("active");
            btn.clicked.connect (() => select_source (id));
            source_bar.append (btn);
        }

        private void render_search_history () {
            search_entry.set_history (controller.user_store.search_hist);
        }

        private GenericArray<BoardInfo> filtered_boards () {
            var result = new GenericArray<BoardInfo> ();
            for (int i = 0; i < all_boards.length; i++) {
                if (active_source.length == 0 || all_boards[i].source == active_source) {
                    result.add (all_boards[i]);
                }
            }
            return result;
        }

        private void render_board_chips () {
            var items = new GenericArray<ChipItem> ();
            if (in_search_mode) {
                items.add (new ChipItem ("__search__", tr (@"搜索结果 · $(current_tracks.length)", @"Results · $(current_tracks.length)"), true));
            }
            var boards = filtered_boards ();
            for (int i = 0; i < boards.length; i++) {
                bool active = !in_search_mode && boards[i].id == active_board_id;
                items.add (new ChipItem (boards[i].id, boards[i].name, active));
            }
            board_chips.set_items (items);
        }

        private void on_board_chip_clicked (string id) {
            if (id == "__search__") return;
            saved_board_by_src.insert (active_source, id);
            load_board (id);
        }

        private void show_board_for_source () {
            in_search_mode = false;
            var boards = filtered_boards ();
            if (boards.length == 0) {
                req_seq++;
                loading_changed (false);
                active_board_id = "";
                current_tracks = new GenericArray<TrackItem> ();
                btn_load_more.visible = false;
                btn_load_more.sensitive = true;
                btn_load_more.label = tr ("加载更多", "Load More");
                render_board_chips ();
                list_actions_changed (false, false);
                show_empty (tr ("输入歌名或歌手搜索", "Enter a song or artist to search"));
                return;
            }
            // 切音源时保留该音源下曾选中的所属榜单
            string? remembered = saved_board_by_src.lookup (active_source);
            string target = boards[0].id;
            if (remembered != null) {
                for (int i = 0; i < boards.length; i++) {
                    if (boards[i].id == remembered) {
                        target = remembered;
                        break;
                    }
                }
            }
            saved_board_by_src.insert (active_source, target);
            load_board (target);
        }

        private void load_board (string board_id, string query = "") {
            if (query.length == 0 && in_search_mode) { in_search_mode = false; search_entry.text = ""; }
            else if (query.length > 0) { in_search_mode = false; }
            active_board_id = board_id;
            board_query = query;
            req_seq++;
            uint seq = req_seq;
            board_offset = 0;
            current_tracks = new GenericArray<TrackItem> ();
            btn_load_more.visible = false;
            btn_load_more.sensitive = true;
            btn_load_more.label = tr ("加载更多", "Load More");
            render_board_chips ();
            show_empty (is_playlist_board () ? tr ("正在加载歌单…", "Loading playlists…") : tr ("正在加载榜单…", "Loading charts…"));
            list_actions_changed (false, false);
            loading_changed (true);

            new Thread<void> ("muziko-board-load", () => {
                try {
                    var res = client.fetch_board_tracks_page (board_id, 30, 0, query);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        current_tracks = res.tracks;
                        board_offset = (int) res.tracks.length;
                        btn_load_more.visible = res.has_more && board_offset < 500;
                        render_tracks ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        if (current_tracks.length == 0) loaded = false;
                        show_error (err, () => load_board (board_id, query));
                        return Source.REMOVE;
                    });
                }
            });
        }

        public void show_online_playlist_menu (Gtk.Widget anchor, TrackItem pl, double x = -1, double y = -1) {
            Gtk.Box box;
            var pop = TrackRow.make_popover (anchor, out box, x, y);
            var b_play = TrackRow.make_menu_btn (tr ("立即播放", "Play"), false, "mz-play-symbolic");
            b_play.clicked.connect (() => { pop.popdown (); controller.open_playlist_async (pl.source, pl.rid, false); });
            box.append (b_play);
            if (controller.library_enabled) {
                var b_dl = TrackRow.make_menu_btn (tr ("下载歌单", "Download"), false, "mz-download-symbolic");
                b_dl.clicked.connect (() => {
                    pop.popdown ();
                    new Thread<void> ("muziko-pl-dl", () => {
                        try {
                            TrackItem? m;
                            var ts = client.fetch_online_playlist_detail (pl.source, pl.rid, "", 500, 0, out m);
                            Idle.add (() => { if (alive) download_tracks_requested (ts, tr ("歌单/", "Playlists/") + pl.title); return Source.REMOVE; });
                        } catch (ServiceError e) {
                            var err = e.message;
                            Idle.add (() => { if (alive) controller.toast_requested (err.length > 0 ? err : tr ("下载歌单失败", "Failed to download playlist"), true); return Source.REMOVE; });
                        }
                    });
                });
                box.append (b_dl);
            }
            var b_imp = TrackRow.make_menu_btn (tr ("存为歌单", "Save"), false, "mz-playlist-add-symbolic");
            b_imp.clicked.connect (() => { pop.popdown (); import_online_playlist (pl); });
            box.append (b_imp);
            if (!summary.read_only) {
                populate_online_playlist_menu (box, pop, pl);
            }
            pop.popup ();
        }

        private void import_online_playlist (TrackItem pl) {
            controller.toast_requested (tr ("正在存为歌单…", "Saving playlist…"), false);
            new Thread<void> ("muziko-pl-import", () => {
                try {
                    TrackItem? meta;
                    var tracks = client.fetch_online_playlist_detail (pl.source, pl.rid, "", 500, 0, out meta);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        if (tracks.length == 0) { controller.toast_requested (tr ("该歌单暂无曲目", "No tracks in this playlist"), false); return Source.REMOVE; }
                        var name = pl.title.length > 0 ? pl.title : (meta != null && meta.title.length > 0 ? meta.title : tr ("自建歌单", "My Playlist"));
                        var created = controller.user_store.create_playlist (name);
                        if (created == null) { controller.toast_requested (tr ("已存在同名歌单", "A playlist with this name already exists"), true); return Source.REMOVE; }
                        controller.user_store.add_tracks_to_playlist (created.id, tracks);
                        controller.personal_updated ();
                        controller.toast_requested (tr (@"已存为歌单「$name」（$(tracks.length) 首）", @"Saved as \"$name\" ($(tracks.length) tracks)"), false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => { if (alive) controller.toast_requested (err.length > 0 ? err : tr ("存为歌单失败", "Failed to save playlist"), true); return Source.REMOVE; });
                }
            });
        }

        public void try_load_more () {
            if (btn_load_more.visible && btn_load_more.sensitive) load_more_board ();
        }

        private void load_more_board () {
            bool is_search = in_search_mode;
            int max_off = is_search ? 300 : 500;
            if ((is_search ? search_query.length == 0 : active_board_id.length == 0) || board_offset >= max_off || !btn_load_more.sensitive) return;
            uint seq = req_seq;
            string bid = active_board_id;
            string q = is_search ? search_query : board_query;
            string src = search_source;
            int offset = board_offset;
            btn_load_more.sensitive = false;
            btn_load_more.label = tr ("加载中…", "Loading…");

            new Thread<void> ("muziko-board-more", () => {
                try {
                    var res = is_search ? client.search_online (q, src, 30, offset) : client.fetch_board_tracks_page (bid, 30, offset, q);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        btn_load_more.label = tr ("加载更多", "Load More");
                        int start = (int) current_tracks.length;
                        var seen = new GenericSet<string> (str_hash, str_equal);
                        for (int i = 0; i < current_tracks.length; i++) seen.add (current_tracks[i].canonical_key ());
                        for (int i = 0; i < res.tracks.length; i++) {
                            var k = res.tracks[i].canonical_key ();
                            if (!seen.contains (k)) {
                                seen.add (k);
                                current_tracks.add (res.tracks[i]);
                            }
                        }
                        int added = (int) current_tracks.length - start;
                        board_offset += is_search ? 30 : (int) res.tracks.length;
                        btn_load_more.visible = res.has_more && (is_search ? added > 0 : res.tracks.length > 0) && board_offset < max_off;
                        if (added > 0) {
                            if (is_search) render_board_chips ();
                            if (tracks_grid != null && start > 0) {
                                append_track_rows (start);
                                bool has_dl = false;
                                for (int i = 0; i < current_tracks.length; i++) { if (current_tracks[i].is_downloadable ()) { has_dl = true; break; } }
                                list_actions_changed (current_tracks.length > 0, has_dl);
                            } else {
                                render_tracks ();
                            }
                        } else if (tracks_grid == null) {
                            render_tracks ();
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        btn_load_more.sensitive = true;
                        btn_load_more.label = tr ("加载更多", "Load More");
                        controller.toast_requested (err, true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void trigger_search () {
            var q = search_entry.text.strip ();
            if (q.length == 0) {
                show_board_for_source ();
                return;
            }
            if (q.contains ("http://") || q.contains ("https://")) {
                controller.toast_requested (tr ("正在解析歌单链接…", "Resolving playlist URL…"), false);
                new Thread<void> ("muziko-pl-resolve", () => {
                    try {
                        TrackItem? meta;
                        var tracks = client.fetch_online_playlist_detail ("", "", q, 500, 0, out meta);
                        Idle.add (() => {
                            if (!alive) return Source.REMOVE;
                            if (tracks.length == 0) { controller.toast_requested (tr ("未解析到可播放曲目", "No playable tracks found"), true); return Source.REMOVE; }
                            search_entry.text = "";
                            controller.play_list (tracks, 0);
                            var name = (meta != null && meta.title.length > 0) ? meta.title : tr ("在线歌单", "Online Playlist");
                            if (meta != null && meta.title.length > 0) controller.active_queue_title = meta.title;
                            open_queue_requested ();
                            controller.toast_requested (tr (@"已加载「$name」（$(tracks.length) 首）", @"Loaded \"$name\" ($(tracks.length) tracks)"), false);
                            return Source.REMOVE;
                        });
                    } catch (ServiceError e) {
                        var err = e.message;
                        Idle.add (() => { if (alive) controller.toast_requested (err.length > 0 ? err : tr ("解析歌单失败", "Failed to resolve playlist"), true); return Source.REMOVE; });
                    }
                });
                return;
            }
            if (!in_search_mode && is_playlist_board ()) {
                load_board (active_board_id, q);
                return;
            }
            controller.user_store.push_search_history (q);
            render_search_history ();

            req_seq++;
            uint seq = req_seq;
            in_search_mode = true;
            board_offset = 0;
            search_query = q;
            search_source = active_source;
            btn_load_more.visible = false;
            btn_load_more.sensitive = true;
            btn_load_more.label = tr ("加载更多", "Load More");
            current_tracks = new GenericArray<TrackItem> ();
            render_board_chips ();
            show_empty (tr ("正在搜索…", "Searching…"));
            list_actions_changed (false, false);
            loading_changed (true);

            var src = active_source;
            new Thread<void> ("muziko-search", () => {
                try {
                    var res = client.search_online (q, src, 30, 0);
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        current_tracks = res.tracks;
                        board_offset = 30;
                        btn_load_more.visible = res.has_more && res.tracks.length > 0 && board_offset < 300;
                        render_board_chips ();
                        if (res.tracks.length == 0 && res.error.length > 0) {
                            show_error (res.error, () => trigger_search ());
                        } else {
                            render_tracks ();
                            if (res.tracks.length > 0 && res.incomplete.length > 0) {
                                var sb = new StringBuilder ();
                                for (int i = 0; i < res.incomplete.length; i++) {
                                    if (i > 0) sb.append (tr ("、", ", "));
                                    sb.append (summary.source_short_name (res.incomplete[i]));
                                }
                                controller.toast_requested (tr (@"部分音源超时，已展示其余结果（$(sb.str)）", @"Some sources timed out ($(sb.str))"), false);
                            }
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || seq != req_seq) return Source.REMOVE;
                        loading_changed (false);
                        show_error (err, () => trigger_search ());
                        return Source.REMOVE;
                    });
                }
            });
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
            for (int i = start_idx; i < current_tracks.length; i++) {
                var item = current_tracks[i];
                if (item.kind == "playlist") {
                    var pl = item;
                    var pl_key = pl.source + ":" + pl.rid;
                    var prow = TrackRow.make_collection_row (
                        pl.pic, "online", pl.title, pl.artist.length > 0 ? pl.artist : tr ("在线歌单", "Online Playlist"),
                        () => controller.open_playlist_async (pl.source, pl.rid, false),
                        () => controller.open_playlist_async (pl.source, pl.rid, true),
                        (anchor, x, y) => show_online_playlist_menu (anchor, pl, x, y),
                        controller.loading_playlist_key == pl_key, "",
                        controller.active_playlist_key == pl_key && controller.user_store.queue.length > 0,
                        controller.is_playing || controller.is_buffering
                    );
                    rendered_coll_rows.insert (pl_key, prow);
                    tracks_grid.attach (prow, i % col_count, i / col_count, 1, 1);
                    continue;
                }
                var row = new TrackRow (
                    item,
                    cur_key.length > 0 && cur_key == item.canonical_key (),
                    controller.user_store.is_favorite (item.canonical_key ()),
                    (in_search_mode && active_source.length == 0 && sources.length > 1) ? item.source_badge () : "",
                    controller,
                    false,
                    true,
                    i + 1
                );
                int row_idx = i;
                row.play_requested.connect (() => {
                    if (in_search_mode) controller.play_insert_next (current_tracks[row_idx]);
                    else controller.play_list (current_tracks, row_idx);
                });
                rendered_rows.add (row);
                tracks_grid.attach (row, i % col_count, i / col_count, 1, 1);
            }
        }

        private void render_tracks () {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            bool has_dl = false;
            for (int i = 0; i < current_tracks.length; i++) {
                if (current_tracks[i].is_downloadable ()) {
                    has_dl = true;
                    break;
                }
            }
            list_actions_changed (current_tracks.length > 0, has_dl);

            if (current_tracks.length == 0) {
                var msg = in_search_mode ? tr ("未找到匹配结果", "No matching results")
                    : is_playlist_board () ? (board_query.length > 0 ? tr (@"未找到与「$board_query」匹配的歌单", @"No playlists matching \"$board_query\"") : tr ("暂无推荐歌单", "No playlists available"))
                    : filtered_boards ().length == 0 ? tr ("输入歌名或歌手搜索", "Enter a song or artist to search")
                    : tr ("选择榜单或输入歌名搜索", "Select a chart or search above");
                show_empty (msg);
                return;
            }

            tracks_grid = new Gtk.Grid ();
            tracks_grid.column_homogeneous = true;
            tracks_grid.column_spacing = 14;
            tracks_grid.row_spacing = 4;
            append_track_rows (0);
            list_box.append (tracks_grid);
        }

        private void show_empty (string text) {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            var wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            wrap.halign = Gtk.Align.CENTER;
            wrap.margin_top = 25;
            wrap.margin_bottom = 25;

            var lbl = new Gtk.Label (text);
            lbl.add_css_class ("mz-muted");
            lbl.wrap = true;
            lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
            lbl.justify = Gtk.Justification.CENTER;
            wrap.append (lbl);
            list_box.append (wrap);
        }

        private void show_error (string text, owned TrackRow.RowAction? on_retry = null) {
            TrackRow.clear_box (list_box);
            tracks_grid = null;
            rendered_rows = new GenericArray<TrackRow> ();
            rendered_coll_rows.remove_all ();
            list_actions_changed (false, false);
            list_box.append (TrackRow.make_error_box (text, (owned) on_retry));
        }

        public void focus_search () { search_entry.grab_focus (); }

        public bool exit_search () {
            if (!in_search_mode && board_query.length == 0 && search_entry.text.length == 0) return false;
            search_entry.text = "";
            in_search_mode = false;
            board_query = "";
            show_board_for_source ();
            return true;
        }
    }
}

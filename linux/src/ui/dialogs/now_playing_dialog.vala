namespace Muziko {

    /**
     * 沉浸式播放与队列浮层（对标 macOS NowPlayingSheetView 3/2/1 列响应式与虚拟标签）：
     * - >= 1000px：3 列（封面信息 | 歌词 | 队列），顶栏分段锁定「封面 | 歌词 | 队列 (X/N)」
     * - >= 720px：2 列（封面信息 | 歌词或队列），顶栏分段「歌词 | 队列 (X/N)」
     * - < 720px：1 列，顶栏分段「封面 | 歌词 | 队列 (X/N)」
     * - 嵌入态（>= 720px）隐藏与底部 Dock 重复的进度条/播控，仅保留核心动作 + Dock 溢出折叠控件
     */
    public class NowPlayingDialog : Gtk.Box {
        private PlaybackController controller;
        private Gtk.Box sheet;
        private Gtk.CenterBox top_bar;
        private Gtk.Box seg_box;
        private Gtk.Box np_columns;
        private Gtk.Box np_left;
        private Gtk.ScrolledWindow np_left_scroller;
        private Gtk.Box cover_slot;
        private Gtk.Overlay lrc_overlay;
        private Gtk.Box queue_pane;
        private Gtk.Button btn_tab_cover;
        private Gtk.Button btn_tab_lyric;
        private Gtk.Button btn_tab_queue;

        public int layout_cols { get; private set; default = 2; }
        public string active_pane { get; private set; default = "cover"; }
        private bool is_embedded = false;
        private int cur_cw = 900;
        private int cur_ch = 620;
        private bool dock_loop_hidden = false;
        private bool dock_speed_hidden = false;
        private bool dock_sleep_hidden = false;
        private bool dock_vol_slider_hidden = false;
        private DialogToastHost toast_host;
        private ulong[] sig_ids = {};

        // 正在播放左栏控件
        private CoverImage big_cover;
        private Gtk.Label lbl_title;
        private Gtk.Label lbl_sub;
        private Gtk.Box meta_tags;
        private Gtk.Box head_actions;
        private Gtk.Button btn_download;
        private Gtk.Button btn_delete;
        private Gtk.Button btn_info;
        private Gtk.Button btn_fav;
        private Gtk.Box prog_box;
        private Gtk.Scale seek_scale;
        private Gtk.Box times_box;
        private Gtk.Label lbl_live;
        private Gtk.Label lbl_cur;
        private Gtk.Label lbl_tot;
        private Gtk.Box transport_box;
        private Gtk.Button btn_prev;
        private Gtk.Button btn_play;
        private Gtk.Button btn_next;
        private Gtk.Grid tools_grid;
        private Gtk.Button btn_loop;
        private Gtk.Image ico_loop;
        private Gtk.Label lbl_loop;
        private Gtk.Button btn_speed;
        private Gtk.Label lbl_speed;
        private Gtk.Button btn_sleep;
        private Gtk.Label lbl_sleep;
        private Gtk.Button btn_pl;
        private Gtk.Box embedded_deck;
        private Gtk.Box deck_row1;
        private Gtk.Box deck_row2;
        private Gtk.Button ed_btn_fav;
        private Gtk.Image ed_ico_fav;
        private Gtk.Label ed_lbl_fav;
        private Gtk.Button ed_btn_pl;
        private Gtk.Button ed_btn_dl;
        private Gtk.Button ed_btn_del;
        private Gtk.Button ed_btn_info;
        private Gtk.Button ed_btn_loop;
        private Gtk.Image ed_ico_loop;
        private Gtk.Label ed_lbl_loop;
        private Gtk.Button ed_btn_speed;
        private Gtk.Label ed_lbl_speed;
        private Gtk.Button ed_btn_sleep;
        private Gtk.Label ed_lbl_sleep;
        private Gtk.Box vol_row;
        private Gtk.Button btn_mute;
        private Gtk.Scale vol_scale;

        // 同步歌词右栏
        private Gtk.ScrolledWindow lrc_scroller;
        private Gtk.Box lrc_box;
        private int64 lrc_pause_until_us = 0;

        // 播放队列面板
        private Gtk.Button btn_queue_more;
        private Gtk.ScrolledWindow queue_scroller;
        private Gtk.Box queue_box;
        private GenericArray<Gtk.Box> queue_rows = new GenericArray<Gtk.Box> ();
        private GenericArray<int> queue_row_indices = new GenericArray<int> ();
        private string rendered_queue_sig = "";
        private bool podcast_unheard_only = false;
        private int drag_from_idx = -1;

        private bool updating_seek = false;
        private bool updating_vol = false;
        private uint close_timer_id = 0;
        private bool sheet_open = false;

        public signal void add_to_playlist_requested (TrackItem track);
        public signal void download_tracks_requested (GenericArray<TrackItem> tracks);
        public signal void save_queue_playlist_requested (GenericArray<TrackItem> tracks);
        public signal void delete_local_requested (TrackItem track);
        public signal void open_state_changed (bool open);
        public signal void mode_changed (string pane, int cols);

        public NowPlayingDialog (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.controller = ctrl;
            this.hexpand = true;
            this.vexpand = true;
            this.visible = false;
            add_css_class ("mz-backdrop");

            var bg_click = new Gtk.GestureClick ();
            bg_click.released.connect ((n, x, y) => {
                if (pick (x, y, Gtk.PickFlags.DEFAULT) == this) close_sheet ();
            });
            add_controller (bg_click);

            sheet = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            sheet.add_css_class ("mz-sheet");
            sheet.halign = Gtk.Align.FILL;
            sheet.valign = Gtk.Align.FILL;
            sheet.hexpand = true;
            sheet.vexpand = true;
            sheet.overflow = Gtk.Overflow.HIDDEN;

            sheet.append (build_top_bar ());

            np_columns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 28);
            np_columns.margin_top = 8;
            np_columns.margin_bottom = 18;
            np_columns.margin_start = 14;
            np_columns.margin_end = 14;
            np_columns.vexpand = true;
            np_columns.hexpand = true;

            np_left_scroller = new Gtk.ScrolledWindow ();
            np_left_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            np_left_scroller.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;
            np_left_scroller.propagate_natural_width = false;
            np_left_scroller.propagate_natural_height = false;
            np_left_scroller.hexpand = true;
            np_left_scroller.vexpand = true;
            np_left_scroller.child = build_left_column ();
            np_columns.append (np_left_scroller);
            np_columns.append (build_lyrics_column ());
            np_columns.append (build_queue_pane ());
            sheet.append (np_columns);

            toast_host = new DialogToastHost (sheet, ctrl, 14);
            toast_host.overlay.halign = Gtk.Align.FILL;
            toast_host.overlay.valign = Gtk.Align.FILL;
            toast_host.overlay.hexpand = true;
            toast_host.overlay.vexpand = true;
            append (toast_host.overlay);

            sig_ids = {
                ctrl.track_changed.connect (sync_track),
                ctrl.playback_state_changed.connect (sync_state),
                ctrl.progress_updated.connect (sync_progress),
                ctrl.lyrics_updated.connect (sync_lyrics),
                ctrl.queue_updated.connect (sync_queue),
                ctrl.personal_updated.connect (sync_track),
                ctrl.volume_updated.connect (sync_volume),
                ctrl.sleep_updated.connect (sync_sleep)
            };
        }

        public override void dispose () {
            if (close_timer_id > 0) { Source.remove (close_timer_id); close_timer_id = 0; }
            toast_host.detach ();
            foreach (ulong id in sig_ids) {
                if (id > 0) controller.disconnect (id);
            }
            sig_ids = {};
            base.dispose ();
        }

        public bool is_open () { return sheet_open; }
        public bool is_queue_visible () { return sheet_open && (layout_cols == 3 || active_pane == "queue"); }
        public Gtk.Widget segment_widget () { return seg_box; }

        public void set_dock_overflow (bool loop_h, bool speed_h, bool sleep_h, bool vol_slider_h) {
            dock_loop_hidden = loop_h;
            dock_speed_hidden = speed_h;
            dock_sleep_hidden = sleep_h;
            dock_vol_slider_hidden = vol_slider_h;
            repack_embedded_deck ();
        }

        public void set_embedded (bool on) {
            is_embedded = on;
            if (on) { add_css_class ("mz-embedded"); sheet.add_css_class ("mz-sheet-embedded"); }
            else { remove_css_class ("mz-embedded"); sheet.remove_css_class ("mz-sheet-embedded"); }
            top_bar.visible = !on;
            np_columns.margin_top = on ? 62 : 8;
            if (!on && seg_box.get_parent () != top_bar) {
                var p = seg_box.get_parent ();
                if (p is Gtk.Box) ((Gtk.Box) p).remove (seg_box);
                top_bar.center_widget = seg_box;
            }
            sync_embedded_controls ();
        }

        public void open_sheet (string target_pane = "cover") {
            if (close_timer_id > 0) { Source.remove (close_timer_id); close_timer_id = 0; }
            sheet_open = true;
            can_target = true;
            visible = true;
            toast_host.set_active (true);
            sync_track ();
            sync_state ();
            sync_progress (controller.position, controller.duration);
            sync_volume ();
            sync_sleep ();
            switch_pane (target_pane, true);
            open_state_changed (true);
            Idle.add (() => { if (sheet_open) add_css_class ("open"); return Source.REMOVE; });
        }

        public void close_sheet () {
            if (!sheet_open) return;
            sheet_open = false;
            can_target = false;
            toast_host.set_active (false);
            remove_css_class ("open");
            open_state_changed (false);
            var s = Gtk.Settings.get_default ();
            if (s != null && !s.gtk_enable_animations) { visible = false; return; }
            if (close_timer_id > 0) Source.remove (close_timer_id);
            close_timer_id = Timeout.add (180, () => { close_timer_id = 0; if (!sheet_open) visible = false; return Source.REMOVE; });
        }

        public void set_layout_width (int w, int h) {
            if (w <= 0) return;
            int next_cols = w >= 1000 ? 3 : (w >= 720 ? 2 : 1);
            bool cols_changed = next_cols != layout_cols;
            layout_cols = next_cols;
            int cw = int.max (300, w);
            int ch = h > 0 ? int.max (360, h) : 620;
            int eff_ch = is_embedded ? int.max (240, ch - (w < 720 ? 228 : 156)) : ch;
            cur_cw = cw;
            cur_ch = eff_ch;
            toast_host.overlay.margin_start = 0;
            toast_host.overlay.margin_end = 0;
            toast_host.overlay.margin_top = 0;
            toast_host.overlay.margin_bottom = 0;
            sheet.set_size_request (-1, -1);

            if (layout_cols == 2 && active_pane == "cover") active_pane = "lyric";
            apply_responsive_np ();
            sync_segment_bar ();
            if (visible && cols_changed) {
                if (layout_cols == 3 || active_pane == "queue") sync_queue ();
                if (layout_cols == 3 || active_pane == "lyric") sync_lyrics ();
                mode_changed (active_pane, layout_cols);
            }
        }

        private void sync_embedded_controls () {
            if (head_actions == null) return;
            head_actions.visible = !is_embedded;
            prog_box.visible = !is_embedded;
            transport_box.visible = !is_embedded;
            tools_grid.visible = !is_embedded;
            embedded_deck.visible = is_embedded;
            repack_embedded_deck ();
        }

        private void repack_embedded_deck () {
            if (deck_row1 == null || deck_row2 == null || vol_row == null) return;
            Gtk.Button[] ov_all = { ed_btn_loop, ed_btn_speed, ed_btn_sleep };
            foreach (var b in ov_all) {
                var p = b.get_parent ();
                if (p is Gtk.Box) ((Gtk.Box) p).remove (b);
            }
            var active_ov = new GenericArray<Gtk.Button> ();
            if (dock_loop_hidden) active_ov.add (ed_btn_loop);
            if (dock_speed_hidden) active_ov.add (ed_btn_speed);
            if (dock_sleep_hidden) active_ov.add (ed_btn_sleep);

            if (active_ov.length == 1) {
                deck_row1.append (active_ov[0]);
                deck_row2.visible = false;
            } else if (active_ov.length >= 2) {
                for (int i = 0; i < active_ov.length; i++) deck_row2.append (active_ov[i]);
                deck_row2.visible = true;
            } else {
                deck_row2.visible = false;
            }
            vol_row.visible = !is_embedded || dock_vol_slider_hidden;
        }

        private void apply_responsive_np () {
            if (np_columns == null || np_left_scroller == null || lrc_overlay == null || queue_pane == null) return;
            if (layout_cols == 3) {
                np_columns.homogeneous = true;
                np_columns.spacing = 24;
                np_columns.margin_start = 14;
                np_columns.margin_end = 14;
                np_left_scroller.visible = true;
                lrc_overlay.visible = true;
                queue_pane.visible = true;
                int col_w = int.max (220, (cur_cw - 28 - 48) / 3);
                int cov_sz = int.min (260, int.max (88, int.min (col_w - 24, cur_ch - 220)));
                big_cover.set_box_size (cov_sz);
            } else if (layout_cols == 2) {
                np_columns.homogeneous = true;
                np_columns.spacing = 28;
                np_columns.margin_start = 14;
                np_columns.margin_end = 14;
                np_left_scroller.visible = true;
                lrc_overlay.visible = (active_pane != "queue");
                queue_pane.visible = (active_pane == "queue");
                int col_w = int.max (240, (cur_cw - 28 - 28) / 2);
                int cov_sz = int.min (260, int.max (88, int.min (col_w - 36, cur_ch - 220)));
                big_cover.set_box_size (cov_sz);
            } else {
                np_columns.homogeneous = false;
                np_columns.spacing = 0;
                np_columns.margin_start = 18;
                np_columns.margin_end = 18;
                np_left_scroller.visible = (active_pane == "cover");
                lrc_overlay.visible = (active_pane == "lyric");
                queue_pane.visible = (active_pane == "queue");
                int cov_sz = int.min (240, int.max (88, int.min (cur_cw - 72, cur_ch - 210)));
                big_cover.set_box_size (cov_sz);
            }
            set_queue_more_visible (is_queue_visible () && controller.user_store.queue.length > 0);
        }

        private void sync_segment_bar () {
            if (seg_box == null) return;
            if (layout_cols == 3) {
                seg_box.add_css_class ("mz-seg-locked");
                btn_tab_cover.visible = true;
                btn_tab_lyric.visible = true;
                btn_tab_queue.visible = true;
                btn_tab_cover.add_css_class ("active");
                btn_tab_lyric.add_css_class ("active");
                btn_tab_queue.add_css_class ("active");
            } else if (layout_cols == 2) {
                seg_box.remove_css_class ("mz-seg-locked");
                btn_tab_cover.visible = false;
                btn_tab_lyric.visible = true;
                btn_tab_queue.visible = true;
                if (active_pane == "queue") {
                    btn_tab_queue.add_css_class ("active");
                    btn_tab_lyric.remove_css_class ("active");
                } else {
                    btn_tab_lyric.add_css_class ("active");
                    btn_tab_queue.remove_css_class ("active");
                }
            } else {
                seg_box.remove_css_class ("mz-seg-locked");
                btn_tab_cover.visible = true;
                btn_tab_lyric.visible = true;
                btn_tab_queue.visible = true;
                if (active_pane == "cover") btn_tab_cover.add_css_class ("active"); else btn_tab_cover.remove_css_class ("active");
                if (active_pane == "lyric") btn_tab_lyric.add_css_class ("active"); else btn_tab_lyric.remove_css_class ("active");
                if (active_pane == "queue") btn_tab_queue.add_css_class ("active"); else btn_tab_queue.remove_css_class ("active");
            }
        }

        private Gtk.CenterBox build_top_bar () {
            top_bar = new Gtk.CenterBox ();
            var bar = top_bar;
            bar.margin_top = 12;
            bar.margin_bottom = 4;
            bar.margin_start = 20;
            bar.margin_end = 16;

            seg_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
            var seg = seg_box;
            seg.add_css_class ("mz-modal-seg");
            seg.halign = Gtk.Align.CENTER;
            seg.valign = Gtk.Align.CENTER;

            btn_tab_cover = new Gtk.Button.with_label (tr ("封面", "Cover"));
            btn_tab_cover.add_css_class ("mz-chip");
            btn_tab_cover.clicked.connect (() => { if (layout_cols == 1) switch_pane ("cover"); });

            btn_tab_lyric = new Gtk.Button.with_label (tr ("歌词", "Lyrics"));
            btn_tab_lyric.add_css_class ("mz-chip");
            btn_tab_lyric.clicked.connect (() => { if (layout_cols != 3) switch_pane ("lyric"); });

            btn_tab_queue = new Gtk.Button.with_label (tr ("队列 (0)", "Queue (0)"));
            btn_tab_queue.add_css_class ("mz-chip");
            btn_tab_queue.clicked.connect (() => {
                if (layout_cols == 3) locate_current_in_queue ();
                else switch_pane ("queue");
            });

            seg.append (btn_tab_cover);
            seg.append (btn_tab_lyric);
            seg.append (btn_tab_queue);

            var btn_close = new Gtk.Button ();
            var back_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            var back_ico = new Gtk.Image.from_icon_name ("mz-chev-l-symbolic") { pixel_size = 16 };
            back_box.append (back_ico);
            back_box.append (new Gtk.Label (tr ("返回", "Back")));
            btn_close.child = back_box;
            btn_close.add_css_class ("mz-modal-back");
            btn_close.add_css_class ("mz-modal-back-pill");
            btn_close.valign = Gtk.Align.CENTER;
            btn_close.tooltip_text = tr ("返回 (Esc)", "Back (Esc)");
            btn_close.clicked.connect (close_sheet);
            bar.start_widget = btn_close;

            bar.center_widget = seg;

            btn_queue_more = new Gtk.Button.from_icon_name ("mz-grip-symbolic");
            btn_queue_more.add_css_class ("mz-modal-back");
            btn_queue_more.valign = Gtk.Align.CENTER;
            btn_queue_more.tooltip_text = tr ("队列操作", "Queue Actions");
            set_queue_more_visible (false);
            btn_queue_more.clicked.connect (() => open_queue_menu (btn_queue_more));
            bar.end_widget = btn_queue_more;

            return bar;
        }

        private Gtk.Box build_left_column () {
            np_left = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            np_left.hexpand = true;
            np_left.vexpand = true;
            var left = np_left;

            cover_slot = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            cover_slot.vexpand = true;
            cover_slot.hexpand = true;
            big_cover = new CoverImage ("", 260, true);
            big_cover.vexpand = true;
            big_cover.halign = Gtk.Align.CENTER;
            big_cover.valign = Gtk.Align.CENTER;
            var cover_click = new Gtk.GestureClick ();
            cover_click.released.connect (() => {
                if (layout_cols == 2) switch_pane (active_pane == "queue" ? "lyric" : "queue");
                else if (layout_cols == 1) switch_pane ("lyric");
            });
            big_cover.add_controller (cover_click);
            cover_slot.append (big_cover);
            left.append (cover_slot);

            var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            head.margin_top = 4;
            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            info.hexpand = true;

            lbl_title = new Gtk.Label (tr ("未在播放", "Not Playing"));
            lbl_title.xalign = 0.5f;
            lbl_title.halign = Gtk.Align.CENTER;
            lbl_title.justify = Gtk.Justification.CENTER;
            lbl_title.ellipsize = Pango.EllipsizeMode.END;
            lbl_title.add_css_class ("mz-brand-title");

            lbl_sub = new Gtk.Label (tr ("选择曲目、播客或电台开始聆听", "Pick a song, podcast, or radio station to start"));
            lbl_sub.xalign = 0.5f;
            lbl_sub.halign = Gtk.Align.CENTER;
            lbl_sub.justify = Gtk.Justification.CENTER;
            lbl_sub.ellipsize = Pango.EllipsizeMode.END;
            lbl_sub.add_css_class ("mz-row-sub");

            meta_tags = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            meta_tags.halign = Gtk.Align.CENTER;
            meta_tags.margin_top = 4;

            info.append (lbl_title);
            info.append (lbl_sub);
            info.append (meta_tags);
            head.append (info);

            head_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            head_actions.valign = Gtk.Align.CENTER;

            btn_download = new Gtk.Button.from_icon_name ("mz-download-symbolic");
            btn_download.add_css_class ("mz-icon-btn");
            btn_download.add_css_class ("mz-np-icon");
            btn_download.halign = Gtk.Align.CENTER;
            btn_download.valign = Gtk.Align.CENTER;
            btn_download.tooltip_text = tr ("下载当前曲目到曲库", "Download track to library");
            btn_download.clicked.connect (on_download_current);

            btn_delete = new Gtk.Button.from_icon_name ("mz-trash-symbolic");
            btn_delete.add_css_class ("mz-icon-btn");
            btn_delete.add_css_class ("mz-np-icon");
            btn_delete.halign = Gtk.Align.CENTER;
            btn_delete.valign = Gtk.Align.CENTER;
            btn_delete.tooltip_text = tr ("从曲库删除", "Delete from library");
            btn_delete.visible = false;
            btn_delete.clicked.connect (on_delete_current);

            btn_info = new Gtk.Button.from_icon_name ("mz-info-symbolic");
            btn_info.add_css_class ("mz-icon-btn");
            btn_info.add_css_class ("mz-np-icon");
            btn_info.halign = Gtk.Align.CENTER;
            btn_info.valign = Gtk.Align.CENTER;
            btn_info.tooltip_text = tr ("曲目详情与链接", "Track Details");
            btn_info.clicked.connect (on_info_current);

            btn_fav = new Gtk.Button.from_icon_name ("mz-heart-symbolic");
            btn_fav.add_css_class ("mz-icon-btn");
            btn_fav.add_css_class ("mz-np-icon");
            btn_fav.halign = Gtk.Align.CENTER;
            btn_fav.valign = Gtk.Align.CENTER;
            btn_fav.tooltip_text = tr ("收藏", "Favorite");
            btn_fav.clicked.connect (on_fav_current);

            head_actions.append (btn_download);
            head_actions.append (btn_delete);
            head_actions.append (btn_info);
            head_actions.append (btn_fav);
            head.append (head_actions);
            left.append (head);

            // 嵌入态零冗余动作区（基础 4 键 + Dock 溢出折叠项）
            embedded_deck = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            embedded_deck.visible = false;
            deck_row1 = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { homogeneous = true };
            deck_row2 = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { homogeneous = true, visible = false };

            ed_btn_fav = make_tool_card ("mz-heart-symbolic", tr ("收藏", "Favorite"), out ed_lbl_fav, out ed_ico_fav);
            ed_btn_fav.clicked.connect (on_fav_current);
            Gtk.Label dummy_ed_pl; Gtk.Image dummy_ed_pl_ico;
            ed_btn_pl = make_tool_card ("mz-playlist-add-symbolic", tr ("歌单", "Playlist"), out dummy_ed_pl, out dummy_ed_pl_ico);
            ed_btn_pl.clicked.connect (on_playlist_current);
            Gtk.Label dummy_ed_dl; Gtk.Image dummy_ed_dl_ico;
            ed_btn_dl = make_tool_card ("mz-download-symbolic", tr ("下载", "Download"), out dummy_ed_dl, out dummy_ed_dl_ico);
            ed_btn_dl.clicked.connect (on_download_current);
            Gtk.Label dummy_ed_del; Gtk.Image dummy_ed_del_ico;
            ed_btn_del = make_tool_card ("mz-trash-symbolic", tr ("删除", "Delete"), out dummy_ed_del, out dummy_ed_del_ico);
            ed_btn_del.visible = false;
            ed_btn_del.clicked.connect (on_delete_current);
            Gtk.Label dummy_ed_info; Gtk.Image dummy_ed_info_ico;
            ed_btn_info = make_tool_card ("mz-info-symbolic", tr ("详情", "Details"), out dummy_ed_info, out dummy_ed_info_ico);
            ed_btn_info.clicked.connect (on_info_current);

            ed_btn_loop = make_tool_card ("mz-repeat-symbolic", tr ("列表循环", "Repeat All"), out ed_lbl_loop, out ed_ico_loop);
            ed_btn_loop.clicked.connect (() => controller.cycle_play_mode ());
            Gtk.Image dummy_ed_spd_ico;
            ed_btn_speed = make_tool_card ("mz-speed-symbolic", "1.0x", out ed_lbl_speed, out dummy_ed_spd_ico);
            ed_btn_speed.clicked.connect (() => controller.cycle_speed ());
            Gtk.Image dummy_ed_slp_ico;
            ed_btn_sleep = make_tool_card ("mz-sleep-symbolic", tr ("睡眠定时", "Sleep Timer"), out ed_lbl_sleep, out dummy_ed_slp_ico);
            ed_btn_sleep.clicked.connect (() => controller.cycle_sleep_timer ());

            deck_row1.append (ed_btn_fav);
            deck_row1.append (ed_btn_pl);
            deck_row1.append (ed_btn_dl);
            deck_row1.append (ed_btn_del);
            deck_row1.append (ed_btn_info);
            embedded_deck.append (deck_row1);
            embedded_deck.append (deck_row2);
            left.append (embedded_deck);

            // 进度条（窄屏独立态显示；电台直播时切换为 LIVE 实时直播 徽标）
            prog_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            seek_scale = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0.0, 1000.0, 1.0);
            seek_scale.draw_value = false;
            seek_scale.add_css_class ("mz-scale");
            seek_scale.change_value.connect ((scroll, val) => {
                if (!updating_seek && controller.duration > 0.0) {
                    controller.seek ((val.clamp (0.0, 1000.0) / 1000.0) * controller.duration);
                }
                return false;
            });

            times_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            lbl_cur = new Gtk.Label ("00:00");
            lbl_cur.add_css_class ("mz-muted");
            var t_sp = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            t_sp.hexpand = true;
            lbl_tot = new Gtk.Label ("00:00");
            lbl_tot.add_css_class ("mz-muted");
            times_box.append (lbl_cur);
            times_box.append (t_sp);
            times_box.append (lbl_tot);

            lbl_live = new Gtk.Label (tr ("LIVE 实时直播", "LIVE"));
            lbl_live.add_css_class ("mz-live-pill");
            lbl_live.halign = Gtk.Align.CENTER;
            lbl_live.margin_top = 6;
            lbl_live.margin_bottom = 6;
            lbl_live.visible = false;

            prog_box.append (seek_scale);
            prog_box.append (times_box);
            prog_box.append (lbl_live);
            left.append (prog_box);

            // 3 键主播控（窄屏独立态显示）
            transport_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 20);
            transport_box.halign = Gtk.Align.CENTER;

            btn_prev = new Gtk.Button.from_icon_name ("mz-prev-symbolic");
            btn_prev.add_css_class ("mz-icon-btn");
            btn_prev.valign = Gtk.Align.CENTER;
            btn_prev.tooltip_text = tr ("上一首 (←)", "Previous (←)");
            btn_prev.clicked.connect (() => controller.play_previous ());

            btn_play = new Gtk.Button.from_icon_name ("mz-play-symbolic");
            btn_play.add_css_class ("mz-play-main-lg");
            btn_play.valign = Gtk.Align.CENTER;
            btn_play.tooltip_text = tr ("播放 / 暂停 (Space)", "Play / Pause (Space)");
            btn_play.clicked.connect (() => controller.toggle_play ());

            btn_next = new Gtk.Button.from_icon_name ("mz-next-symbolic");
            btn_next.add_css_class ("mz-icon-btn");
            btn_next.valign = Gtk.Align.CENTER;
            btn_next.tooltip_text = tr ("下一首 (→)", "Next (→)");
            btn_next.clicked.connect (() => controller.play_next (false));

            transport_box.append (btn_prev);
            transport_box.append (btn_play);
            transport_box.append (btn_next);
            left.append (transport_box);

            // 4 格工具卡（窄屏独立态显示）
            tools_grid = new Gtk.Grid ();
            tools_grid.column_homogeneous = true;
            tools_grid.column_spacing = 8;

            btn_loop = make_tool_card ("mz-repeat-symbolic", tr ("列表循环", "Repeat All"), out lbl_loop, out ico_loop);
            btn_loop.clicked.connect (() => { controller.cycle_play_mode (); });

            Gtk.Image ico_speed, ico_sleep, ico_pl;
            btn_speed = make_tool_card ("mz-speed-symbolic", "1.0x", out lbl_speed, out ico_speed);
            btn_speed.clicked.connect (() => { controller.cycle_speed (); });

            btn_sleep = make_tool_card ("mz-sleep-symbolic", tr ("睡眠定时", "Sleep Timer"), out lbl_sleep, out ico_sleep);
            btn_sleep.clicked.connect (() => controller.cycle_sleep_timer ());

            Gtk.Label dummy_pl;
            btn_pl = make_tool_card ("mz-playlist-add-symbolic", tr ("加入歌单", "Add to Playlist"), out dummy_pl, out ico_pl);
            btn_pl.clicked.connect (on_playlist_current);

            tools_grid.attach (btn_loop, 0, 0, 1, 1);
            tools_grid.attach (btn_speed, 1, 0, 1, 1);
            tools_grid.attach (btn_sleep, 2, 0, 1, 1);
            tools_grid.attach (btn_pl, 3, 0, 1, 1);
            left.append (tools_grid);

            // 音量条（窄屏始终显示；嵌入态仅当 Dock 音量滑块溢出时显示）
            vol_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btn_mute = new Gtk.Button.from_icon_name ("mz-vol-symbolic");
            btn_mute.add_css_class ("mz-icon-btn");
            btn_mute.valign = Gtk.Align.CENTER;
            btn_mute.clicked.connect (() => controller.toggle_mute ());

            vol_scale = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0.0, 1.0, 0.02);
            vol_scale.draw_value = false;
            vol_scale.hexpand = true;
            vol_scale.add_css_class ("mz-scale");
            vol_scale.value_changed.connect (() => {
                if (!updating_vol) controller.set_volume (vol_scale.get_value ());
            });
            vol_row.append (btn_mute);
            vol_row.append (vol_scale);
            left.append (vol_row);

            return left;
        }

        private static Gtk.Overlay wrap_scroll_fade (Gtk.ScrolledWindow sc, bool fade_bottom = false) {
            var ov = new Gtk.Overlay () { hexpand = true, vexpand = true, child = sc };
            var top_fade = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { valign = Gtk.Align.START, can_target = false };
            top_fade.add_css_class ("mz-scroll-fade-t");
            ov.add_overlay (top_fade);
            if (fade_bottom) {
                var bot_fade = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { valign = Gtk.Align.END, can_target = false };
                bot_fade.add_css_class ("mz-scroll-fade-b");
                ov.add_overlay (bot_fade);
            }
            return ov;
        }

        private Gtk.Overlay build_lyrics_column () {
            lrc_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            lrc_box.margin_top = 80;
            lrc_box.margin_bottom = 100;

            lrc_scroller = new Gtk.ScrolledWindow ();
            lrc_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            lrc_scroller.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;
            lrc_scroller.propagate_natural_width = false;
            lrc_scroller.propagate_natural_height = false;
            lrc_scroller.hexpand = true;
            lrc_scroller.vexpand = true;
            lrc_scroller.child = lrc_box;

            var scroll_ctrl = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL);
            scroll_ctrl.scroll.connect ((dx, dy) => {
                lrc_pause_until_us = get_monotonic_time () + 4500000;
                return false;
            });
            lrc_scroller.add_controller (scroll_ctrl);

            lrc_overlay = wrap_scroll_fade (lrc_scroller, true);
            return lrc_overlay;
        }

        private Gtk.Box build_queue_pane () {
            queue_pane = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            queue_pane.add_css_class ("mz-card");
            queue_pane.hexpand = true;
            queue_pane.vexpand = true;

            queue_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            queue_box.margin_top = 8;
            queue_box.margin_end = 10;
            queue_scroller = new Gtk.ScrolledWindow ();
            queue_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            queue_scroller.propagate_natural_width = false;
            queue_scroller.propagate_natural_height = false;
            queue_scroller.hexpand = true;
            queue_scroller.vexpand = true;
            queue_scroller.child = queue_box;

            queue_pane.append (wrap_scroll_fade (queue_scroller));
            return queue_pane;
        }

        private void on_download_current () {
            var cur = controller.current_track ();
            if (cur != null && cur.is_downloadable ()) {
                var list = new GenericArray<TrackItem> ();
                list.add (cur.copy ());
                download_tracks_requested (list);
            }
        }

        private void on_delete_current () {
            var cur = controller.current_track ();
            if (cur != null && cur.kind == "library" && cur.local_file ().length > 0) {
                delete_local_requested (cur.copy ());
            }
        }

        private void on_info_current () {
            var cur = controller.current_track ();
            if (cur != null) TrackRow.show_track_info_dialog (this.get_root () as Gtk.Window, cur.copy (), controller);
        }

        private void on_fav_current () {
            var cur = controller.current_track ();
            if (cur != null) controller.toggle_favorite (cur.copy ());
        }

        private void on_playlist_current () {
            var cur = controller.current_track ();
            if (cur != null && cur.kind != "radio") add_to_playlist_requested (cur.copy ());
            else if (cur == null) controller.toast_requested (tr ("当前未在播放", "Nothing is playing"), false);
        }

        private Gtk.Button make_tool_card (string icon_name, string text, out Gtk.Label out_lbl, out Gtk.Image out_ico) {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            box.halign = Gtk.Align.CENTER;
            box.valign = Gtk.Align.CENTER;
            var ico = new Gtk.Image.from_icon_name (icon_name);
            ico.pixel_size = 15;
            var lbl = new Gtk.Label (text);
            lbl.ellipsize = Pango.EllipsizeMode.END;
            box.append (ico);
            box.append (lbl);
            out_lbl = lbl;
            out_ico = ico;

            var btn = new Gtk.Button ();
            btn.child = box;
            btn.add_css_class ("mz-tool-card");
            return btn;
        }

        private void set_queue_more_visible (bool on) {
            btn_queue_more.opacity = on ? 1.0 : 0.0;
            btn_queue_more.sensitive = on;
            btn_queue_more.can_target = on;
            btn_queue_more.can_focus = on;
        }

        public void switch_pane (string target, bool from_open = false) {
            string norm = target;
            if (layout_cols == 2 && norm == "cover") norm = "lyric";
            bool already_same = !from_open && active_pane == norm;
            if (already_same) {
                if (layout_cols == 3 || norm == "queue") {
                    if (!is_current_queue_row_visible ()) locate_current_in_queue ();
                    else if (queue_scroller.vadjustment.value > 4.0) queue_scroller.vadjustment.value = 0.0;
                }
                return;
            }
            active_pane = norm;
            np_left_scroller.remove_css_class ("mz-pane-in");
            lrc_overlay.remove_css_class ("mz-pane-in");
            queue_pane.remove_css_class ("mz-pane-in");
            apply_responsive_np ();
            if (!from_open && layout_cols < 3) {
                Gtk.Widget pane = active_pane == "queue" ? (Gtk.Widget) queue_pane : (active_pane == "lyric" ? (Gtk.Widget) lrc_overlay : (Gtk.Widget) np_left_scroller);
                pane.add_css_class ("mz-pane-in");
            }
            sync_segment_bar ();
            if (layout_cols == 3 || active_pane == "queue") {
                sync_queue ();
                Idle.add (() => {
                    locate_current_in_queue ();
                    return Source.REMOVE;
                });
            }
            if (layout_cols == 3 || active_pane == "lyric") {
                sync_lyrics ();
            }
            mode_changed (active_pane, layout_cols);
        }

        private void update_queue_playing_in_place () {
            var q = controller.user_store.queue;
            int cur_idx = controller.user_store.queue_index;
            string cnt = (q.length > 0 && cur_idx >= 0) ? @"$(cur_idx + 1)/$(q.length)" : @"$(q.length)";
            btn_tab_queue.label = tr (@"队列 ($cnt)", @"Queue ($cnt)");
            set_queue_more_visible (is_queue_visible () && q.length > 0);
            for (int i = 0; i < queue_rows.length; i++) {
                if (queue_row_indices[i] == cur_idx) queue_rows[i].add_css_class ("playing");
                else queue_rows[i].remove_css_class ("playing");
            }
        }

        private void sync_track () {
            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            update_queue_playing_in_place ();

            seek_scale.visible = !is_radio;
            times_box.visible = !is_radio;
            lbl_live.visible = is_radio;
            seek_scale.sensitive = cur != null && !is_radio && controller.duration > 0.0;
            btn_info.sensitive = cur != null;
            btn_fav.sensitive = cur != null;
            ed_btn_info.sensitive = cur != null;
            ed_btn_fav.sensitive = cur != null;

            TrackRow.clear_box (meta_tags);
            if (cur == null) {
                lbl_title.label = tr ("未在播放", "Not Playing");
                lbl_sub.label = tr ("选择曲目、播客或电台开始聆听", "Pick a song, podcast, or radio station to start");
                big_cover.set_cover_url ("", "");
                btn_download.visible = false;
                btn_delete.visible = false;
                ed_btn_dl.visible = false;
                ed_btn_del.visible = false;
                btn_fav.remove_css_class ("fav-on");
                btn_fav.icon_name = "mz-heart-symbolic";
                ed_btn_fav.remove_css_class ("active");
                ed_ico_fav.icon_name = "mz-heart-symbolic";
                ed_lbl_fav.label = tr ("收藏", "Favorite");
                repack_embedded_deck ();
                sync_state ();
                return;
            }
            lbl_title.label = cur.title;
            big_cover.set_cover_url (controller.active_cover.length > 0 ? controller.active_cover : cur.pic, cur.kind);
            bool can_dl = controller.library_enabled && cur.is_downloadable ();
            bool can_del = !can_dl && controller.library_enabled && cur.kind == "library" && cur.local_file ().length > 0;
            btn_download.visible = can_dl;
            btn_delete.visible = can_del;
            ed_btn_dl.visible = can_dl;
            ed_btn_del.visible = can_del;

            bool can_fav = controller.can_favorite (cur);
            btn_fav.visible = can_fav;
            ed_btn_fav.visible = can_fav;
            bool fav = can_fav && controller.is_track_favorite (cur);
            btn_fav.icon_name = fav ? "mz-heart-fill-symbolic" : "mz-heart-symbolic";
            btn_fav.tooltip_text = fav ? tr ("取消收藏", "Unfavorite") : tr ("收藏", "Favorite");
            if (fav) btn_fav.add_css_class ("fav-on");
            else btn_fav.remove_css_class ("fav-on");
            ed_ico_fav.icon_name = fav ? "mz-heart-fill-symbolic" : "mz-heart-symbolic";
            ed_lbl_fav.label = fav ? tr ("已收藏", "Favorited") : tr ("收藏", "Favorite");
            if (fav) ed_btn_fav.add_css_class ("active");
            else ed_btn_fav.remove_css_class ("active");

            add_meta_tag (cur.source_badge ());
            if (cur.kind == "online") {
                add_meta_tag (controller.config.audio_quality.label ());
                if (cur.vip_tag.length > 0) add_meta_tag (cur.vip_tag);
            } else if (cur.kind == "radio") {
                add_meta_tag (tr ("实时直播", "LIVE"));
            } else if (cur.kind == "library" && cur.dir.length > 0) {
                add_meta_tag (cur.dir);
            }
            repack_embedded_deck ();
            sync_state ();
        }

        private void add_meta_tag (string text) {
            var lbl = new Gtk.Label (text);
            lbl.ellipsize = Pango.EllipsizeMode.END;
            lbl.max_width_chars = 18;
            lbl.add_css_class ("mz-tag");
            meta_tags.append (lbl);
        }

        private void sync_state () {
            bool playing = controller.is_playing || controller.is_buffering;
            btn_play.icon_name = playing ? "mz-pause-symbolic" : "mz-play-symbolic";
            if (controller.is_buffering) btn_play.add_css_class ("buffering");
            else btn_play.remove_css_class ("buffering");
            if (playing) big_cover.remove_css_class ("paused");
            else big_cover.add_css_class ("paused");

            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            bool can_pl = cur == null || cur.kind != "radio";
            bool has_q = controller.user_store.queue.length > 0;
            btn_prev.sensitive = has_q;
            btn_next.sensitive = has_q;
            btn_pl.visible = can_pl;
            btn_pl.sensitive = cur != null && can_pl;
            ed_btn_pl.visible = can_pl;
            ed_btn_pl.sensitive = cur != null && can_pl;
            btn_play.sensitive = cur != null;
            if (cur != null) {
                lbl_sub.label = cur.display_subtitle () + (controller.is_proxied ? tr (" · 代理", " · Proxy") : "");
            }

            var mode = controller.config.play_mode;
            string mode_ico;
            switch (mode) {
                case PlayMode.SINGLE: mode_ico = "mz-repeat-1-symbolic"; break;
                case PlayMode.SHUFFLE: mode_ico = "mz-shuffle-symbolic"; break;
                case PlayMode.ORDER: mode_ico = "mz-order-symbolic"; break;
                default: mode_ico = "mz-repeat-symbolic"; break;
            }
            lbl_loop.label = mode.label ();
            ico_loop.icon_name = mode_ico;
            ed_lbl_loop.label = mode.label ();
            ed_ico_loop.icon_name = mode_ico;
            if (mode != PlayMode.LIST) { btn_loop.add_css_class ("active"); ed_btn_loop.add_css_class ("active"); }
            else { btn_loop.remove_css_class ("active"); ed_btn_loop.remove_css_class ("active"); }

            double spd = is_radio ? 1.0 : controller.current_speed ();
            string spd_str = PlaybackController.format_speed (spd);
            lbl_speed.label = spd_str;
            ed_lbl_speed.label = spd_str;
            btn_speed.sensitive = !is_radio;
            ed_btn_speed.sensitive = !is_radio;
            btn_speed.tooltip_text = is_radio ? tr ("直播流不支持倍速", "Speed unavailable for live streams") : tr ("切换播放倍速", "Playback Speed");
            if (!is_radio && Math.fabs (spd - 1.0) > 0.01) { btn_speed.add_css_class ("active"); ed_btn_speed.add_css_class ("active"); }
            else { btn_speed.remove_css_class ("active"); ed_btn_speed.remove_css_class ("active"); }
        }

        private void sync_progress (double pos, double dur) {
            var cur = controller.current_track ();
            seek_scale.sensitive = cur != null && cur.kind != "radio" && dur > 0.0;
            lbl_cur.label = format_time (pos);
            lbl_tot.label = dur > 0.0 ? format_time (dur) : "00:00";
            updating_seek = true;
            seek_scale.set_value (dur > 0.0 ? (pos / dur).clamp (0.0, 1.0) * 1000.0 : 0.0);
            updating_seek = false;
        }

        private void sync_volume () {
            updating_vol = true;
            bool muted = controller.user_store.muted || controller.user_store.volume <= 0.001;
            vol_scale.set_value (muted ? 0.0 : controller.user_store.volume);
            btn_mute.icon_name = muted ? "mz-vol-mute-symbolic" : "mz-vol-symbolic";
            if (muted) btn_mute.add_css_class ("active");
            else btn_mute.remove_css_class ("active");
            updating_vol = false;
        }

        private void sync_sleep () {
            int left = controller.sleep_remaining_secs ();
            if (left > 0) {
                string t = format_time (left);
                lbl_sleep.label = t;
                ed_lbl_sleep.label = t;
                btn_sleep.add_css_class ("active");
                ed_btn_sleep.add_css_class ("active");
            } else {
                string t = tr ("睡眠定时", "Sleep Timer");
                lbl_sleep.label = t;
                ed_lbl_sleep.label = t;
                btn_sleep.remove_css_class ("active");
                ed_btn_sleep.remove_css_class ("active");
            }
        }

        private GenericArray<Gtk.Button> lyric_buttons = new GenericArray<Gtk.Button> ();
        private GenericArray<LyricLine>? rendered_lyrics = null;
        private int rendered_active_lrc = -2;

        private void mark_lyric_state (int idx, bool on) {
            if (idx < 0 || idx >= lyric_buttons.length) return;
            if (on) lyric_buttons[idx].add_css_class ("active"); else lyric_buttons[idx].remove_css_class ("active");
            if (idx > 0) { if (on) lyric_buttons[idx - 1].add_css_class ("near"); else lyric_buttons[idx - 1].remove_css_class ("near"); }
            if (idx + 1 < lyric_buttons.length) { if (on) lyric_buttons[idx + 1].add_css_class ("near"); else lyric_buttons[idx + 1].remove_css_class ("near"); }
        }

        private void sync_lyrics () {
            var lines = controller.lyrics;
            int active = controller.active_lyric_idx;

            if (lines.length > 0 && rendered_lyrics == lines && lyric_buttons.length == lines.length) {
                if (rendered_active_lrc == active) return;
                mark_lyric_state (rendered_active_lrc, false);
                mark_lyric_state (active, true);
                rendered_active_lrc = active;
                scroll_to_active_lyric (active, (int) lines.length);
                return;
            }

            TrackRow.clear_box (lrc_box);
            lyric_buttons = new GenericArray<Gtk.Button> ();
            rendered_lyrics = lines;
            rendered_active_lrc = active;

            if (lines.length == 0) {
                lrc_box.margin_top = 0;
                lrc_box.margin_bottom = 0;
                lrc_scroller.vscrollbar_policy = Gtk.PolicyType.NEVER;
                lrc_scroller.vadjustment.value = 0.0;
                var cur = controller.current_track ();
                string title = tr ("暂无同步歌词", "No Lyrics");
                string sub = tr ("纯音乐或当前曲目暂未收录歌词", "Instrumental or lyrics not available");
                if (cur == null) {
                    title = tr ("未在播放", "Not Playing");
                    sub = tr ("从曲库、发现、播客或电台挑选内容开始聆听", "Pick a track from Library, Discover, Podcast, or Radio");
                } else if (cur.kind == "radio") {
                    title = tr ("网络电台直播中", "Live Radio");
                    sub = tr ("实时音频流，无需歌词同步", "Live audio stream — no lyrics");
                } else if (cur.kind == "podcast") {
                    title = tr ("播客收听中", "Playing Podcast");
                    sub = tr ("自动记录收听进度，下次打开可断点续播", "Progress is saved automatically for resuming");
                } else if (cur.album.length > 0) {
                    sub = tr (@"专辑：$(cur.album)", @"Album: $(cur.album)");
                }

                var empty = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
                empty.hexpand = true;
                empty.vexpand = true;
                empty.halign = Gtk.Align.CENTER;
                empty.valign = Gtk.Align.CENTER;

                var t = new Gtk.Label (title) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER };
                t.add_css_class ("mz-row-title");
                var s = new Gtk.Label (sub) { wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, justify = Gtk.Justification.CENTER };
                s.add_css_class ("mz-muted");
                empty.append (t);
                empty.append (s);
                lrc_box.append (empty);
                return;
            }

            lrc_box.margin_top = 80;
            lrc_box.margin_bottom = 100;
            lrc_scroller.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;

            for (int i = 0; i < lines.length; i++) {
                var ln = lines[i];
                var lbl = new Gtk.Label (ln.text);
                lbl.xalign = 0.0f;
                lbl.wrap = true;
                lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
                var btn = new Gtk.Button ();
                btn.child = lbl;
                btn.halign = Gtk.Align.FILL;
                btn.add_css_class ("mz-lyric-line");
                double target_sec = ln.time_sec;
                btn.clicked.connect (() => {
                    lrc_pause_until_us = 0;
                    controller.seek (target_sec);
                });
                lyric_buttons.add (btn);
                lrc_box.append (btn);
            }

            mark_lyric_state (active, true);
            scroll_to_active_lyric (active, (int) lines.length);
        }

        private void scroll_to_active_lyric (int active, int total) {
            if (active < 0 || total <= 0 || get_monotonic_time () <= lrc_pause_until_us) return;
            Idle.add (() => {
                var adj = lrc_scroller.vadjustment;
                double target;
                Graphene.Rect bounds = Graphene.Rect.zero ();
                if (active < lyric_buttons.length && lyric_buttons[active].compute_bounds (lrc_box, out bounds)) {
                    target = bounds.origin.y + (bounds.size.height * 0.5) - (adj.page_size * 0.42);
                } else {
                    double ratio = (double) active / (double) total;
                    target = (adj.upper * ratio) - (adj.page_size * 0.4);
                }
                adj.value = target.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                return Source.REMOVE;
            });
        }

        private void open_queue_menu (Gtk.Widget anchor) {
            Gtk.Box box;
            var pop = TrackRow.make_popover (anchor, out box);
            if (populate_queue_menu (box, pop)) pop.popup ();
        }

        public bool populate_queue_menu (Gtk.Box box, Gtk.Popover pop) {
            var q = controller.user_store.queue;
            if (!is_queue_visible () || q.length == 0) return false;
            int cur_idx = controller.user_store.queue_index;
            var pod_feed = queue_podcast_feed ();
            bool has_dl = false, has_music = false, has_played = false, has_unheard = false;
            for (int i = 0; i < q.length; i++) {
                if (controller.library_enabled && q[i].is_downloadable ()) has_dl = true;
                if (q[i].kind != "radio" && q[i].kind != "podcast") has_music = true;
                if (q[i].kind == "podcast") {
                    var prog = controller.user_store.progress.lookup (q[i].canonical_key ());
                    if (prog != null && prog.played) has_played = true; else has_unheard = true;
                }
            }
            bool has_top = false;
            if (pod_feed != null) {
                if (podcast_unheard_only || (has_played && has_unheard)) {
                    var b = TrackRow.make_menu_btn (podcast_unheard_only ? tr ("显示全部", "Show All") : tr ("只看未听", "Unheard Only"), false, "mz-podcast-symbolic");
                    b.clicked.connect (() => { pop.popdown (); podcast_unheard_only = !podcast_unheard_only; sync_queue (); });
                    box.append (b); has_top = true;
                }
                bool sub = controller.user_store.is_podcast_subscribed (pod_feed.url);
                var bf = TrackRow.make_menu_btn (sub ? tr ("取消订阅", "Unfollow") : tr ("订阅频道", "Follow"), false, sub ? "mz-heart-fill-symbolic" : "mz-heart-symbolic");
                bf.clicked.connect (() => {
                    pop.popdown ();
                    bool added = controller.user_store.toggle_podcast_sub (pod_feed);
                    controller.personal_updated ();
                    controller.toast_requested (added ? tr (@"已订阅：$(pod_feed.name)", @"Followed: $(pod_feed.name)") : tr (@"已取消订阅：$(pod_feed.name)", @"Unfollowed: $(pod_feed.name)"), false);
                    sync_queue ();
                });
                box.append (bf); has_top = true;
            } else if (has_music) {
                var bs = TrackRow.make_menu_btn (tr ("存为歌单", "Save as Playlist"), false, "mz-playlist-add-symbolic");
                bs.clicked.connect (() => {
                    pop.popdown ();
                    var music = new GenericArray<TrackItem> ();
                    for (int i = 0; i < q.length; i++) if (q[i].kind != "radio" && q[i].kind != "podcast") music.add (q[i]);
                    if (music.length > 0) save_queue_playlist_requested (music);
                });
                box.append (bs); has_top = true;
            }
            if (has_dl) {
                var bd = TrackRow.make_menu_btn (tr ("下载全部", "Download"), false, "mz-download-symbolic");
                bd.clicked.connect (() => { pop.popdown (); download_tracks_requested (q); });
                box.append (bd); has_top = true;
            }
            if (has_top && (cur_idx >= 0 || q.length >= 2)) box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            if (cur_idx >= 0) {
                var bl = TrackRow.make_menu_btn (tr ("定位当前", "Locate Current"), false, "mz-play-symbolic");
                bl.clicked.connect (() => { pop.popdown (); locate_current_in_queue (); });
                box.append (bl);
            }
            if (q.length >= 2) {
                var bsh = TrackRow.make_menu_btn (tr ("打乱队列", "Shuffle Queue"), false, "mz-shuffle-symbolic");
                bsh.clicked.connect (() => { pop.popdown (); controller.shuffle_queue (); });
                box.append (bsh);
                var qs = controller.queue_sort_mode;
                var bsort = TrackRow.make_menu_btn (UserStore.sort_label (qs), false, "mz-sort-symbolic");
                bsort.clicked.connect (() => {
                    pop.popdown ();
                    controller.sort_queue (UserStore.next_sort (qs, false));
                });
                box.append (bsort);
            }
            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var bc = TrackRow.make_menu_btn (tr ("清空队列", "Clear Queue"), true, "mz-trash-symbolic");
            bc.clicked.connect (() => { pop.popdown (); controller.clear_queue (); });
            box.append (bc);
            return true;
        }

        private PodcastFeed? queue_podcast_feed () {
            TrackItem? src = controller.current_track ();
            if (src == null || src.kind != "podcast" || src.feed_url.length == 0) {
                src = null;
                var q = controller.user_store.queue;
                for (int i = 0; i < q.length; i++) {
                    if (q[i].kind == "podcast" && q[i].feed_url.length > 0) { src = q[i]; break; }
                }
            }
            if (src == null) return null;
            var f = new PodcastFeed ();
            f.id = src.feed_url;
            f.name = src.feed_name.length > 0 ? src.feed_name : (src.artist.length > 0 ? src.artist : src.title);
            f.url = src.feed_url;
            f.pic = src.pic;
            f.category = src.category;
            return f;
        }

        private string compute_queue_signature (GenericArray<TrackItem> q, bool hide_played, int cur_idx) {
            var sb = new StringBuilder ();
            sb.append (hide_played ? "1:" : "0:");
            sb.append (q.length.to_string ());
            for (int i = 0; i < q.length; i++) {
                var k = q[i].canonical_key ();
                sb.append_c ('|');
                sb.append (k);
                if (hide_played && q[i].kind == "podcast") {
                    var prog = controller.user_store.progress.lookup (k);
                    sb.append ((prog != null && prog.played && i != cur_idx) ? ":h" : ":s");
                }
            }
            return sb.str;
        }

        private void sync_queue () {
            var q = controller.user_store.queue;
            int cur_idx = controller.user_store.queue_index;
            var pod_feed = q.length > 0 ? queue_podcast_feed () : null;
            if (pod_feed == null) podcast_unheard_only = false;
            bool hide_played = pod_feed != null && podcast_unheard_only;
            string sig = compute_queue_signature (q, hide_played, cur_idx);
            if (sig == rendered_queue_sig && (q.length == 0 || queue_rows.length > 0)) {
                update_queue_playing_in_place ();
                return;
            }
            rendered_queue_sig = sig;
            drag_from_idx = -1;
            double prev_scroll = queue_scroller != null && queue_scroller.vadjustment != null ? queue_scroller.vadjustment.value : 0.0;
            queue_rows = new GenericArray<Gtk.Box> ();
            queue_row_indices = new GenericArray<int> ();
            update_queue_playing_in_place ();

            TrackRow.clear_box (queue_box);
            if (q.length == 0) {
                var empty = new Gtk.Label (tr ("播放队列为空，点击任意曲目即可开始播放", "Queue is empty. Click any track to start playing."));
                empty.add_css_class ("mz-muted");
                empty.margin_top = 48;
                empty.margin_bottom = 48;
                queue_box.append (empty);
                return;
            }
            var vis_indices = new GenericArray<int> ();
            for (int i = 0; i < q.length; i++) {
                var item = q[i];
                bool is_cur = i == cur_idx;
                if (hide_played && !is_cur && item.kind == "podcast") {
                    var prog = controller.user_store.progress.lookup (item.canonical_key ());
                    if (prog != null && prog.played) continue;
                }
                vis_indices.add (i);
            }
            bool show_grip = vis_indices.length > 1;
            for (int vi = 0; vi < vis_indices.length; vi++) {
                int idx = vis_indices[vi];
                var item = q[idx];
                bool is_cur = idx == cur_idx;

                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
                row.add_css_class ("mz-row");
                if (is_cur) row.add_css_class ("playing");

                var cover = new CoverImage (item.pic, 46, false, item.kind);
                row.append (cover);

                var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                info.hexpand = true;
                info.valign = Gtk.Align.CENTER;

                var t_lbl = new Gtk.Label (item.title);
                t_lbl.xalign = 0.0f;
                t_lbl.ellipsize = Pango.EllipsizeMode.END;
                t_lbl.add_css_class ("mz-row-title");

                string sub_text = item.artist.length > 0 ? item.artist : item.source_badge ();
                if (item.kind == "podcast") {
                    var parts = new GenericArray<string> ();
                    if (item.artist.length > 0) parts.add (item.artist);
                    if (item.duration.length > 0) parts.add (item.duration);
                    var ep_prog = controller.user_store.progress.lookup (item.canonical_key ());
                    if (ep_prog != null && ep_prog.played) parts.add (tr ("已听", "Played"));
                    if (parts.length > 0) sub_text = string.joinv (" · ", parts.data);
                }
                var s_lbl = new Gtk.Label (sub_text);
                s_lbl.xalign = 0.0f;
                s_lbl.ellipsize = Pango.EllipsizeMode.END;
                s_lbl.add_css_class ("mz-row-sub");

                info.append (t_lbl);
                info.append (s_lbl);
                row.append (info);

                if (item.vip_tag.length > 0) {
                    bool unlocked = controller.is_vip_playable (item);
                    var vip = new Gtk.Label (item.vip_tag);
                    vip.valign = Gtk.Align.CENTER;
                    vip.add_css_class (unlocked ? "mz-vip-on" : "mz-vip-off");
                    row.append (vip);
                }

                var q_item = item.copy ();
                if (show_grip) {
                    var grip = new Gtk.Image.from_icon_name ("mz-drag-symbolic");
                    grip.valign = Gtk.Align.CENTER;
                    grip.add_css_class ("mz-muted");
                    grip.add_css_class ("mz-queue-grip");
                    grip.cursor = new Gdk.Cursor.from_name ("grab", null);
                    grip.tooltip_text = tr ("拖拽排序", "Drag to reorder");
                    var drag = new Gtk.DragSource ();
                    drag.actions = Gdk.DragAction.MOVE;
                    drag.prepare.connect (() => {
                        var val = Value (typeof (int));
                        val.set_int (idx);
                        return new Gdk.ContentProvider.for_value (val);
                    });
                    drag.drag_begin.connect ((gdk_drag) => {
                        drag_from_idx = idx;
                        var paintable = new Gtk.WidgetPaintable (row).get_current_image ();
                        drag.set_icon (paintable, 24, row.get_height () / 2);
                        row.add_css_class ("dragging");
                    });
                    drag.drag_end.connect ((gdk_drag, delete_data) => {
                        row.remove_css_class ("dragging");
                        drag_from_idx = -1;
                    });
                    grip.add_controller (drag);
                    row.append (grip);
                }

                var more_btn = new Gtk.Button.from_icon_name ("mz-more-symbolic");
                more_btn.add_css_class ("mz-icon-btn");
                more_btn.valign = Gtk.Align.CENTER;
                more_btn.tooltip_text = tr ("更多操作", "More");
                more_btn.clicked.connect (() => {
                    TrackRow.show_track_menu (
                        more_btn, -1, -1, q_item, controller,
                        () => controller.play_index (idx),
                        null,
                        () => controller.remove_from_queue (idx),
                        () => add_to_playlist_requested (q_item.copy ())
                    );
                });
                row.append (more_btn);

                var click = new Gtk.GestureClick ();
                click.button = Gdk.BUTTON_PRIMARY;
                click.pressed.connect (() => row.set_state_flags (Gtk.StateFlags.ACTIVE, false));
                click.stopped.connect (() => row.unset_state_flags (Gtk.StateFlags.ACTIVE));
                click.released.connect (() => {
                    if (idx == controller.user_store.queue_index) {
                        if (controller.is_playing || controller.is_buffering) {
                            if (layout_cols == 1) switch_pane ("cover");
                            else if (layout_cols == 2) switch_pane ("lyric");
                        } else controller.play ();
                    } else {
                        controller.play_index (idx);
                    }
                });
                info.add_controller (click);

                var cover_click = new Gtk.GestureClick ();
                cover_click.button = Gdk.BUTTON_PRIMARY;
                cover_click.pressed.connect (() => row.set_state_flags (Gtk.StateFlags.ACTIVE, false));
                cover_click.stopped.connect (() => row.unset_state_flags (Gtk.StateFlags.ACTIVE));
                cover_click.released.connect (() => {
                    if (idx == controller.user_store.queue_index) controller.toggle_play ();
                    else controller.play_index (idx);
                });
                cover.add_controller (cover_click);

                var q_rclick = new Gtk.GestureClick ();
                q_rclick.button = Gdk.BUTTON_SECONDARY;
                q_rclick.pressed.connect ((n_press, x, y) => {
                    TrackRow.show_track_menu (
                        row, x, y, q_item, controller,
                        () => controller.play_index (idx),
                        null,
                        () => controller.remove_from_queue (idx),
                        () => add_to_playlist_requested (q_item.copy ())
                    );
                });
                row.add_controller (q_rclick);

                var drop = new Gtk.DropTarget (typeof (int), Gdk.DragAction.MOVE);
                drop.enter.connect ((x, y) => {
                    if (drag_from_idx >= 0 && drag_from_idx != idx) {
                        row.remove_css_class ("drag-over-top");
                        row.remove_css_class ("drag-over-bottom");
                        row.add_css_class (drag_from_idx < idx ? "drag-over-bottom" : "drag-over-top");
                    }
                    return Gdk.DragAction.MOVE;
                });
                drop.leave.connect (() => {
                    row.remove_css_class ("drag-over-top");
                    row.remove_css_class ("drag-over-bottom");
                });
                drop.drop.connect ((val, x, y) => {
                    row.remove_css_class ("drag-over-top");
                    row.remove_css_class ("drag-over-bottom");
                    int from_idx = val.get_int ();
                    if (from_idx != idx) {
                        controller.move_queue_item (from_idx, idx);
                    }
                    return true;
                });
                row.add_controller (drop);

                queue_rows.add (row);
                queue_row_indices.add (idx);
                queue_box.append (row);
            }
            if (prev_scroll > 0.0) {
                Idle.add (() => {
                    var adj = queue_scroller.vadjustment;
                    adj.value = prev_scroll.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                    return Source.REMOVE;
                });
            }
        }

        private bool is_current_queue_row_visible () {
            int cur = controller.user_store.queue_index;
            if (cur < 0 || queue_rows.length == 0) return true;
            var adj = queue_scroller.vadjustment;
            for (int i = 0; i < queue_rows.length; i++) {
                if (queue_row_indices[i] == cur) {
                    Graphene.Rect bounds = Graphene.Rect.zero ();
                    if (queue_rows[i].compute_bounds (queue_box, out bounds)) {
                        double top = bounds.origin.y;
                        double bot = top + bounds.size.height;
                        return bot > adj.value + 16.0 && top < adj.value + adj.page_size - 16.0;
                    }
                    break;
                }
            }
            return true;
        }

        private void locate_current_in_queue () {
            int cur = controller.user_store.queue_index;
            int total = (int) controller.user_store.queue.length;
            if (cur < 0 || total <= 0) return;
            var adj = queue_scroller.vadjustment;
            double target = -1.0;
            for (int i = 0; i < queue_rows.length; i++) {
                if (queue_row_indices[i] == cur) {
                    Graphene.Rect bounds = Graphene.Rect.zero ();
                    if (queue_rows[i].compute_bounds (queue_box, out bounds)) {
                        target = bounds.origin.y + (bounds.size.height * 0.5) - (adj.page_size * 0.38);
                    }
                    break;
                }
            }
            if (target < 0.0) {
                double ratio = (double) cur / (double) total;
                target = (adj.upper * ratio) - (adj.page_size * 0.35);
            }
            adj.value = target.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
        }
    }
}

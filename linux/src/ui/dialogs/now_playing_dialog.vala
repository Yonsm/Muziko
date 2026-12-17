namespace Muziko {

    /**
     * 沉浸式播放与队列浮层（对标 NowPlayingSheetView.swift 与 Web #sheetBackdrop）：
     * - 顶栏分段切换「播放中 / 队列 (N)」与关闭按钮（Esc 关闭）
     * - 左栏：大封面 + 标题/歌手/元数据标签 + 下载/收藏 + 进度条 + 3 键主播控 + 4 格工具卡 + 音量条
     * - 右栏：同步歌词（上下渐隐遮罩、点击跳转、手动滚动暂停自动跟随 4.5s、场景化空态）
     * - 队列面板：定位、打乱、下载、清空、拖拽排序、封面、来源标签、收藏与移出
     */
    public class NowPlayingDialog : Gtk.Box {
        private PlaybackController controller;
        private Gtk.Box sheet;
        private Gtk.CenterBox top_bar;
        private Gtk.Box seg_box;
        private Gtk.Box np_grid;
        private Gtk.Box np_left;
        private Gtk.Box cover_slot;
        private Gtk.Overlay lrc_overlay;
        private Gtk.Stack stack;
        private Gtk.Button btn_tab_np;
        private Gtk.Button btn_tab_queue;
        private bool is_narrow = false;
        private bool is_embedded = false;
        private int embedded_bottom = 0;
        private bool lyrics_in_cover = false;
        private int cur_cw = 900;
        private int cur_ch = 620;
        private DialogToastHost toast_host;
        private ulong[] sig_ids = {};

        // 正在播放左栏控件
        private CoverImage big_cover;
        private Gtk.Label lbl_title;
        private Gtk.Label lbl_sub;
        private Gtk.Box meta_tags;
        private Gtk.Button btn_download;
        private Gtk.Button btn_delete;
        private Gtk.Button btn_info;
        private Gtk.Button btn_fav;
        private Gtk.Scale seek_scale;
        private Gtk.Box times_box;
        private Gtk.Label lbl_live;
        private Gtk.Label lbl_cur;
        private Gtk.Label lbl_tot;
        private Gtk.Button btn_prev;
        private Gtk.Button btn_play;
        private Gtk.Button btn_next;
        private Gtk.Button btn_loop;
        private Gtk.Image ico_loop;
        private Gtk.Label lbl_loop;
        private Gtk.Button btn_speed;
        private Gtk.Label lbl_speed;
        private Gtk.Button btn_sleep;
        private Gtk.Label lbl_sleep;
        private Gtk.Button btn_pl;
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

        public signal void add_to_playlist_requested (TrackItem track);
        public signal void download_tracks_requested (GenericArray<TrackItem> tracks);
        public signal void save_queue_playlist_requested (GenericArray<TrackItem> tracks);
        public signal void delete_local_requested (TrackItem track);
        public signal void open_state_changed (bool open);
        public signal void mode_changed (bool queue_mode);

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

            stack = new Gtk.Stack ();
            stack.vexpand = true;
            stack.hexpand = true;
            stack.add_named (build_now_playing_pane (), "np");
            stack.add_named (build_queue_pane (), "queue");
            sheet.append (stack);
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
            toast_host.detach ();
            foreach (ulong id in sig_ids) {
                if (id > 0) controller.disconnect (id);
            }
            sig_ids = {};
            base.dispose ();
        }

        public bool is_open () { return visible; }
        public bool is_queue_open () { return visible && stack.visible_child_name == "queue"; }
        public bool is_lyrics_in_cover () { return lyrics_in_cover; }
        public Gtk.Widget segment_widget () { return seg_box; }

        public void set_embedded (bool on, int bottom_pad = 108) {
            is_embedded = on;
            embedded_bottom = on ? bottom_pad : 0;
            if (on) { add_css_class ("mz-embedded"); sheet.add_css_class ("mz-sheet-embedded"); }
            else { remove_css_class ("mz-embedded"); sheet.remove_css_class ("mz-sheet-embedded"); }
            top_bar.visible = !on;
            if (!on && seg_box.get_parent () != top_bar) {
                var p = seg_box.get_parent ();
                if (p is Gtk.Box) ((Gtk.Box) p).remove (seg_box);
                top_bar.center_widget = seg_box;
            }
            sheet.margin_bottom = embedded_bottom;
        }

        public void open_sheet (bool queue_mode, bool show_lyrics = false) {
            lyrics_in_cover = show_lyrics;
            visible = true;
            toast_host.set_active (true);
            sync_track ();
            sync_state ();
            sync_progress (controller.position, controller.duration);
            sync_volume ();
            sync_sleep ();
            apply_responsive_np ();
            switch_mode (queue_mode, true);
            open_state_changed (true);
        }

        public void close_sheet () { toast_host.set_active (false); visible = false; open_state_changed (false); }

        public void set_layout_width (int w, int h) {
            if (w <= 0) return;
            bool next_narrow = w < 720;
            int cw = int.min (1080, int.max (300, w));
            int ch = h > 0 ? int.max (400, h) : 620;
            int eff_ch = is_embedded ? int.max (360, ch - embedded_bottom - 52) : ch;
            cur_cw = cw;
            cur_ch = eff_ch;
            is_narrow = next_narrow;
            toast_host.overlay.margin_start = 0;
            toast_host.overlay.margin_end = 0;
            toast_host.overlay.margin_top = 0;
            toast_host.overlay.margin_bottom = 0;
            sheet.set_size_request (-1, -1);
            int outer_pad = int.max (0, (w - cw) / 2);
            if (queue_scroller != null) {
                queue_scroller.margin_start = outer_pad;
                queue_scroller.margin_end = outer_pad;
                queue_scroller.max_content_width = int.max (240, cw - 44);
                queue_scroller.max_content_height = int.max (200, eff_ch - (is_embedded ? 36 : 84));
            }
            if (lrc_scroller != null) {
                lrc_scroller.max_content_height = next_narrow ? int.max (140, eff_ch - 360) : int.max (200, eff_ch - (is_embedded ? 48 : 96));
            }
            apply_responsive_np ();
            if (!next_narrow && np_grid != null && outer_pad > 0) {
                np_grid.margin_start += outer_pad;
                np_grid.margin_end += outer_pad;
            }
        }

        private void apply_responsive_np () {
            if (lrc_overlay == null || np_grid == null || cover_slot == null) return;
            if (is_narrow) {
                np_grid.homogeneous = false;
                np_left.set_size_request (-1, -1);
                np_left.hexpand = true;
                np_grid.spacing = 0;
                np_grid.margin_start = 18;
                np_grid.margin_end = 18;
                int cov_sz = int.min (240, int.max (140, int.min (cur_cw - 72, cur_ch - 360)));
                big_cover.set_box_size (cov_sz);
                if (lrc_overlay.get_parent () != cover_slot) {
                    if (lrc_overlay.get_parent () != null) ((Gtk.Box) lrc_overlay.get_parent ()).remove (lrc_overlay);
                    cover_slot.append (lrc_overlay);
                }
                big_cover.visible = !lyrics_in_cover;
                lrc_overlay.visible = lyrics_in_cover;
            } else {
                int mx = cur_cw < 780 ? 20 : 28;
                int sp = cur_cw < 780 ? 20 : 32;
                np_grid.homogeneous = true;
                np_left.set_size_request (-1, -1);
                np_left.hexpand = true;
                np_grid.spacing = sp;
                np_grid.margin_start = mx;
                np_grid.margin_end = mx;
                int col_w = (cur_cw - mx * 2 - sp) / 2;
                int cov_sz = int.min (260, int.max (120, int.min (col_w - 36, cur_ch - (is_embedded ? 320 : 360))));
                big_cover.set_box_size (cov_sz);
                if (lrc_overlay.get_parent () != np_grid) {
                    if (lrc_overlay.get_parent () != null) ((Gtk.Box) lrc_overlay.get_parent ()).remove (lrc_overlay);
                    np_grid.append (lrc_overlay);
                }
                big_cover.visible = true;
                lrc_overlay.visible = true;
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

            btn_tab_np = new Gtk.Button.with_label (tr ("播放中", "Now Playing"));
            btn_tab_np.add_css_class ("mz-chip");
            btn_tab_np.clicked.connect (() => switch_mode (false));

            btn_tab_queue = new Gtk.Button.with_label (tr ("队列 (0)", "Queue (0)"));
            btn_tab_queue.add_css_class ("mz-chip");
            btn_tab_queue.clicked.connect (() => switch_mode (true));

            seg.append (btn_tab_np);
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

        private Gtk.Box build_now_playing_pane () {
            np_grid = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 32);
            np_grid.margin_top = 8;
            np_grid.margin_bottom = 18;
            np_grid.margin_start = 28;
            np_grid.margin_end = 28;
            np_grid.vexpand = true;

            // 左栏：大封面（窄屏点击可原地切歌词）+ 贴底信息/播控/4 格工具卡/音量
            np_left = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            np_left.set_size_request (340, -1);
            np_left.vexpand = true;
            var left = np_left;
            var grid = np_grid;

            cover_slot = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            cover_slot.vexpand = true;
            cover_slot.hexpand = true;
            big_cover = new CoverImage ("", 260, true);
            big_cover.vexpand = true;
            big_cover.halign = Gtk.Align.CENTER;
            big_cover.valign = Gtk.Align.CENTER;
            var cover_click = new Gtk.GestureClick ();
            cover_click.released.connect (() => {
                var cur = controller.current_track ();
                bool supports_lrc = cur != null && cur.kind != "radio" && cur.kind != "podcast";
                if (is_narrow && supports_lrc && controller.lyrics.length > 0) { lyrics_in_cover = true; apply_responsive_np (); }
            });
            big_cover.add_controller (cover_click);
            cover_slot.append (big_cover);
            left.append (cover_slot);

            var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            head.margin_top = 4;
            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            info.hexpand = true;

            lbl_title = new Gtk.Label (tr ("未在播放", "Not Playing"));
            lbl_title.xalign = 0.0f;
            lbl_title.ellipsize = Pango.EllipsizeMode.END;
            lbl_title.add_css_class ("mz-brand-title");

            lbl_sub = new Gtk.Label (tr ("选择曲目、播客或电台开始聆听", "Pick a song, podcast, or radio station to start"));
            lbl_sub.xalign = 0.0f;
            lbl_sub.ellipsize = Pango.EllipsizeMode.END;
            lbl_sub.add_css_class ("mz-row-sub");

            meta_tags = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            meta_tags.margin_top = 4;

            info.append (lbl_title);
            info.append (lbl_sub);
            info.append (meta_tags);
            head.append (info);

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            actions.valign = Gtk.Align.CENTER;

            btn_download = new Gtk.Button.from_icon_name ("mz-download-symbolic");
            btn_download.add_css_class ("mz-icon-btn");
            btn_download.add_css_class ("mz-np-icon");
            btn_download.halign = Gtk.Align.CENTER;
            btn_download.valign = Gtk.Align.CENTER;
            btn_download.tooltip_text = tr ("下载当前曲目到曲库", "Download track to library");
            btn_download.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.is_downloadable ()) {
                    var list = new GenericArray<TrackItem> ();
                    list.add (cur.copy ());
                    download_tracks_requested (list);
                }
            });

            btn_delete = new Gtk.Button.from_icon_name ("mz-trash-symbolic");
            btn_delete.add_css_class ("mz-icon-btn");
            btn_delete.add_css_class ("mz-np-icon");
            btn_delete.halign = Gtk.Align.CENTER;
            btn_delete.valign = Gtk.Align.CENTER;
            btn_delete.tooltip_text = tr ("从曲库删除", "Delete from library");
            btn_delete.visible = false;
            btn_delete.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.kind == "library" && cur.local_file ().length > 0) {
                    delete_local_requested (cur.copy ());
                }
            });

            btn_info = new Gtk.Button.from_icon_name ("mz-info-symbolic");
            btn_info.add_css_class ("mz-icon-btn");
            btn_info.add_css_class ("mz-np-icon");
            btn_info.halign = Gtk.Align.CENTER;
            btn_info.valign = Gtk.Align.CENTER;
            btn_info.tooltip_text = tr ("曲目详情与链接", "Track Details");
            btn_info.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null) TrackRow.show_track_info_dialog (this.get_root () as Gtk.Window, cur.copy (), controller);
            });

            btn_fav = new Gtk.Button.from_icon_name ("mz-heart-symbolic");
            btn_fav.add_css_class ("mz-icon-btn");
            btn_fav.add_css_class ("mz-np-icon");
            btn_fav.halign = Gtk.Align.CENTER;
            btn_fav.valign = Gtk.Align.CENTER;
            btn_fav.tooltip_text = tr ("收藏", "Favorite");
            btn_fav.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null) controller.toggle_favorite (cur.copy ());
            });

            actions.append (btn_download);
            actions.append (btn_delete);
            actions.append (btn_info);
            actions.append (btn_fav);
            head.append (actions);
            left.append (head);

            // 进度条（电台直播时切换为 LIVE 实时直播 徽标）
            var prog_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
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

            // 3 键主播控
            var transport = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 20);
            transport.halign = Gtk.Align.CENTER;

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

            transport.append (btn_prev);
            transport.append (btn_play);
            transport.append (btn_next);
            left.append (transport);

            // 4 格工具卡（循环模式 / 倍速 / 实时 MM:SS 睡眠定时 / 加入歌单）
            var tools = new Gtk.Grid ();
            tools.column_homogeneous = true;
            tools.column_spacing = 8;

            btn_loop = make_tool_card ("mz-repeat-symbolic", tr ("列表循环", "Repeat All"), out lbl_loop, out ico_loop);
            btn_loop.clicked.connect (() => { controller.cycle_play_mode (); });

            Gtk.Image ico_speed, ico_sleep, ico_pl;
            btn_speed = make_tool_card ("mz-speed-symbolic", "1.0x", out lbl_speed, out ico_speed);
            btn_speed.clicked.connect (() => { controller.cycle_speed (); });

            btn_sleep = make_tool_card ("mz-sleep-symbolic", tr ("睡眠定时", "Sleep Timer"), out lbl_sleep, out ico_sleep);
            btn_sleep.clicked.connect (() => controller.cycle_sleep_timer ());

            Gtk.Label dummy_pl;
            btn_pl = make_tool_card ("mz-playlist-add-symbolic", tr ("加入歌单", "Add to Playlist"), out dummy_pl, out ico_pl);
            btn_pl.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.kind != "radio") add_to_playlist_requested (cur.copy ());
                else if (cur == null) controller.toast_requested (tr ("当前未在播放", "Nothing is playing"), false);
            });

            tools.attach (btn_loop, 0, 0, 1, 1);
            tools.attach (btn_speed, 1, 0, 1, 1);
            tools.attach (btn_sleep, 2, 0, 1, 1);
            tools.attach (btn_pl, 3, 0, 1, 1);
            left.append (tools);

            // 音量条
            var vol_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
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

            grid.append (left);

            // 右栏：同步歌词 + 上下渐隐遮罩 + 手动滚动暂停自动跟随 4.5s
            lrc_overlay = new Gtk.Overlay ();
            lrc_overlay.hexpand = true;
            lrc_overlay.vexpand = true;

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
            var lrc_bg_click = new Gtk.GestureClick ();
            lrc_bg_click.released.connect ((n, x, y) => {
                if (is_narrow && lyrics_in_cover) {
                    var hit = lrc_scroller.pick (x, y, Gtk.PickFlags.DEFAULT);
                    if (hit == null || !(hit is Gtk.Button || hit.get_ancestor (typeof (Gtk.Button)) != null)) {
                        lyrics_in_cover = false;
                        apply_responsive_np ();
                    }
                }
            });
            lrc_scroller.add_controller (lrc_bg_click);

            var scroll_ctrl = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL);
            scroll_ctrl.scroll.connect ((dx, dy) => {
                lrc_pause_until_us = get_monotonic_time () + 4500000;
                return false;
            });
            lrc_scroller.add_controller (scroll_ctrl);

            lrc_overlay.child = lrc_scroller;

            var fade_top = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            fade_top.add_css_class ("mz-lrc-fade-top");
            fade_top.valign = Gtk.Align.START;
            fade_top.can_target = false;
            lrc_overlay.add_overlay (fade_top);

            var fade_bottom = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            fade_bottom.add_css_class ("mz-lrc-fade-bottom");
            fade_bottom.valign = Gtk.Align.END;
            fade_bottom.can_target = false;
            lrc_overlay.add_overlay (fade_bottom);

            grid.append (lrc_overlay);
            return grid;
        }

        private Gtk.Box build_queue_pane () {
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.margin_top = 8;
            root.margin_bottom = 18;
            root.margin_start = 22;
            root.margin_end = 22;
            root.vexpand = true;


            queue_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            queue_scroller = new Gtk.ScrolledWindow ();
            queue_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            queue_scroller.propagate_natural_width = false;
            queue_scroller.propagate_natural_height = false;
            queue_scroller.hexpand = true;
            queue_scroller.vexpand = true;
            queue_scroller.child = queue_box;

            root.append (queue_scroller);
            return root;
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

        private void switch_mode (bool queue_mode, bool from_open = false) {
            bool already_same = !from_open && stack.visible_child_name == (queue_mode ? "queue" : "np");
            if (!queue_mode && stack.visible_child_name == "np" && is_narrow && lyrics_in_cover) {
                lyrics_in_cover = false;
                apply_responsive_np ();
            }
            if (already_same) {
                if (queue_mode) locate_current_in_queue ();
                return;
            }
            stack.visible_child_name = queue_mode ? "queue" : "np";
            set_queue_more_visible (queue_mode && controller.user_store.queue.length > 0);
            if (queue_mode) {
                btn_tab_queue.add_css_class ("active");
                btn_tab_np.remove_css_class ("active");
                sync_queue ();
                Idle.add (() => {
                    locate_current_in_queue ();
                    return Source.REMOVE;
                });
            } else {
                btn_tab_np.add_css_class ("active");
                btn_tab_queue.remove_css_class ("active");
                sync_lyrics ();
            }
            mode_changed (queue_mode);
        }

        private void update_queue_playing_in_place () {
            var q = controller.user_store.queue;
            int cur_idx = controller.user_store.queue_index;
            string cnt = (q.length > 0 && cur_idx >= 0) ? @"$(cur_idx + 1)/$(q.length)" : @"$(q.length)";
            btn_tab_queue.label = tr (@"队列 ($cnt)", @"Queue ($cnt)");
            set_queue_more_visible (stack.visible_child_name == "queue" && q.length > 0);
            for (int i = 0; i < queue_rows.length; i++) {
                if (queue_row_indices[i] == cur_idx) queue_rows[i].add_css_class ("playing");
                else queue_rows[i].remove_css_class ("playing");
            }
        }

        private void sync_track () {
            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            bool supports_lrc = cur != null && cur.kind != "radio" && cur.kind != "podcast";
            if (!supports_lrc && lyrics_in_cover) {
                lyrics_in_cover = false;
                apply_responsive_np ();
            }
            update_queue_playing_in_place ();

            seek_scale.visible = !is_radio;
            times_box.visible = !is_radio;
            lbl_live.visible = is_radio;
            seek_scale.sensitive = cur != null && !is_radio && controller.duration > 0.0;
            btn_info.sensitive = cur != null;
            btn_fav.sensitive = cur != null;

            TrackRow.clear_box (meta_tags);
            if (cur == null) {
                lbl_title.label = tr ("未在播放", "Not Playing");
                lbl_sub.label = tr ("选择曲目、播客或电台开始聆听", "Pick a song, podcast, or radio station to start");
                big_cover.set_cover_url ("", "");
                btn_download.visible = false;
                btn_delete.visible = false;
                btn_fav.remove_css_class ("fav-on");
                btn_fav.icon_name = "mz-heart-symbolic";
                sync_state ();
                return;
            }
            lbl_title.label = cur.title;
            big_cover.set_cover_url (controller.active_cover.length > 0 ? controller.active_cover : cur.pic, cur.kind);
            bool can_dl = controller.library_enabled && cur.is_downloadable ();
            bool can_del = !can_dl && controller.library_enabled && cur.kind == "library" && cur.local_file ().length > 0;
            btn_download.visible = can_dl;
            btn_delete.visible = can_del;

            bool can_fav = controller.can_favorite (cur);
            btn_fav.visible = can_fav;
            bool fav = can_fav && controller.is_track_favorite (cur);
            btn_fav.icon_name = fav ? "mz-heart-fill-symbolic" : "mz-heart-symbolic";
            btn_fav.tooltip_text = fav ? tr ("取消收藏", "Unfavorite") : tr ("收藏", "Favorite");
            if (fav) btn_fav.add_css_class ("fav-on");
            else btn_fav.remove_css_class ("fav-on");

            add_meta_tag (cur.source_badge ());
            if (cur.kind == "online") {
                add_meta_tag (controller.config.audio_quality.label ());
                if (cur.vip_tag.length > 0) add_meta_tag (cur.vip_tag);
            } else if (cur.kind == "radio") {
                add_meta_tag (tr ("实时直播", "LIVE"));
            } else if (cur.kind == "library" && cur.dir.length > 0) {
                add_meta_tag (cur.dir);
            }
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
            btn_play.sensitive = cur != null;
            if (cur != null) {
                lbl_sub.label = cur.display_subtitle () + (controller.is_proxied ? tr (" · 代理", " · Proxy") : "");
            }

            var mode = controller.config.play_mode;
            lbl_loop.label = mode.label ();
            switch (mode) {
                case PlayMode.SINGLE: ico_loop.icon_name = "mz-repeat-1-symbolic"; break;
                case PlayMode.SHUFFLE: ico_loop.icon_name = "mz-shuffle-symbolic"; break;
                case PlayMode.ORDER: ico_loop.icon_name = "mz-order-symbolic"; break;
                default: ico_loop.icon_name = "mz-repeat-symbolic"; break;
            }
            if (mode != PlayMode.LIST) btn_loop.add_css_class ("active");
            else btn_loop.remove_css_class ("active");

            double spd = is_radio ? 1.0 : controller.current_speed ();
            lbl_speed.label = PlaybackController.format_speed (spd);
            btn_speed.sensitive = !is_radio;
            btn_speed.tooltip_text = is_radio ? tr ("直播流不支持倍速", "Speed unavailable for live streams") : tr ("切换播放倍速", "Playback Speed");
            if (!is_radio && Math.fabs (spd - 1.0) > 0.01) btn_speed.add_css_class ("active");
            else btn_speed.remove_css_class ("active");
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
                lbl_sleep.label = format_time (left);
                btn_sleep.add_css_class ("active");
            } else {
                lbl_sleep.label = tr ("睡眠定时", "Sleep Timer");
                btn_sleep.remove_css_class ("active");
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
            if (stack.visible_child_name != "queue" || q.length == 0) return false;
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
            for (int i = 0; i < q.length; i++) {
                var item = q[i];
                int idx = i;
                bool is_cur = i == cur_idx;
                if (hide_played && !is_cur && item.kind == "podcast") {
                    var prog = controller.user_store.progress.lookup (item.canonical_key ());
                    if (prog != null && prog.played) continue;
                }

                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                row.add_css_class ("mz-row");
                if (is_cur) row.add_css_class ("playing");

                var grip = new Gtk.Image.from_icon_name ("mz-grip-symbolic");
                grip.add_css_class ("mz-muted");
                row.append (grip);

                var cover = new CoverImage (item.pic, 40, false, item.kind);
                row.append (cover);

                var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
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

                var tag = new Gtk.Label (item.source_badge ());
                tag.valign = Gtk.Align.CENTER;
                tag.add_css_class ("mz-tag");
                row.append (tag);

                var rm_btn = new Gtk.Button.from_icon_name ("mz-minus-circle-symbolic");
                rm_btn.add_css_class ("mz-icon-btn");
                rm_btn.valign = Gtk.Align.CENTER;
                rm_btn.tooltip_text = tr ("移出队列", "Remove from Queue");
                rm_btn.clicked.connect (() => controller.remove_from_queue (idx));
                row.append (rm_btn);

                var click = new Gtk.GestureClick ();
                click.button = Gdk.BUTTON_PRIMARY;
                click.pressed.connect (() => row.set_state_flags (Gtk.StateFlags.ACTIVE, false));
                click.stopped.connect (() => row.unset_state_flags (Gtk.StateFlags.ACTIVE));
                click.released.connect (() => {
                    if (idx == controller.user_store.queue_index) {
                        if (controller.is_playing || controller.is_buffering) switch_mode (false);
                        else controller.play ();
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
                    if (idx == controller.user_store.queue_index) {
                        if (controller.is_playing || controller.is_buffering) switch_mode (false);
                        else controller.play ();
                    } else {
                        controller.play_index (idx);
                    }
                });
                cover.add_controller (cover_click);

                var q_item = item.copy ();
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

                // GTK4 原生拖拽排序（带行快照浮层与插入指示线）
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

namespace Muziko {

    /**
     * 主窗口：
     * - 顶栏：左侧品牌图标 +「众乐乐」+「独乐乐 · 不如众乐乐」（点击打开关于；窄屏拆为双底栏时同步隐藏口号）
     * - 顶栏右侧按当前页动态展示动作（发现页：下载/会员/播放；曲库页：选择目录/重扫/播放；播客/电台页：播放；我的页：下载/数据下拉/播放）
     * - 主区 5 大页面 + 底部悬浮自适应 Dock + 统一 8 组快捷键（Space / ← → / Shift+←→ / Ctrl+↑↓ / M / L Q / F / / Esc）
     */
    public class MainWindow : Gtk.ApplicationWindow {
        private PlaybackController controller;
        private MuzikoClient client;
        private ServiceSummary summary = new ServiceSummary ();

        private Gtk.Box header_box;
        private Gtk.Overlay header_overlay;
        private Gtk.Box header_seg_slot;
        private Gtk.Label lbl_brand_title;
        private Gtk.Label lbl_slogan;
        private Gtk.Box? update_dot_brand = null; private uint silent_update_timer_id = 0;
        private UpdateInfo? available_update = null; private AboutDialog? active_about_dialog = null;

        private Gtk.ProgressBar boot_progress;
        private Gtk.Stack page_stack;
        private FloatingDock dock;
        private Gtk.Label toast_lbl;
        private Gtk.Box dl_bar;
        private Gtk.Label dl_lbl;
        private NowPlayingDialog now_playing_sheet;

        private DiscoverPage discover_page;
        private LibraryPage library_page;
        private PodcastPage podcast_page;
        private RadioPage radio_page;
        private MinePage mine_page;
        private GenericArray<Gtk.ScrolledWindow> page_scrollers = new GenericArray<Gtk.ScrolledWindow> ();

        private string active_tab = "";
        private int logged_vip_count = 0;
        private uint toast_timer_id = 0;
        private bool boot_connecting = false;
        private uint boot_slow_timer_id = 0;
        private uint boot_pulse_timer_id = 0;
        private uint tab_bar_timer_id = 0;
        private int64 tab_bar_since = 0;
        private uint tab_slow_id = 0;
        private Gtk.Box slow_bar;
        private bool slow_bar_wanted = false;
        private HashTable<string, bool> tab_loading = new HashTable<string, bool> (str_hash, str_equal);
        private int boot_gen = 0;
        private bool dl_running = false;
        private bool dl_checking = false;
        private int dl_seq = 0;
        private Gtk.ProgressBar dl_prog;
        private int alive_flag = 1;
        private bool alive {
            get { return AtomicInt.get (ref alive_flag) != 0; }
            set { AtomicInt.set (ref alive_flag, value ? 1 : 0); }
        }
        private GenericArray<string> visible_tabs = new GenericArray<string> ();

        public MainWindow (Gtk.Application app, PlaybackController ctrl) {
            Object (
                application: app,
                title: tr ("众乐乐", "Muziko"),
                default_width: ctrl.config.window_w,
                default_height: ctrl.config.window_h
            );
            set_size_request (360, 480);
            if (ctrl.config.window_max) maximize ();
            this.controller = ctrl;
            this.client = new MuzikoClient ();
            add_css_class ("muziko-window");

            var overlay = new Gtk.Overlay ();
            var main_vbox = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            header_box = build_header ();
            header_seg_slot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER, visible = false };
            header_overlay = new Gtk.Overlay () { child = header_box };
            header_overlay.add_overlay (header_seg_slot);
            main_vbox.append (header_overlay);

            page_stack = new Gtk.Stack ();
            page_stack.transition_type = Gtk.StackTransitionType.CROSSFADE;
            page_stack.transition_duration = 140;
            page_stack.vexpand = true;
            page_stack.hexpand = true;

            discover_page = new DiscoverPage (ctrl);
            library_page = new LibraryPage (ctrl);
            podcast_page = new PodcastPage (ctrl);
            radio_page = new RadioPage (ctrl);
            mine_page = new MinePage (ctrl);

            page_stack.add_named (wrap_scroll (discover_page), "online");
            page_stack.add_named (wrap_scroll (library_page), "library");
            page_stack.add_named (wrap_scroll (podcast_page), "podcast");
            page_stack.add_named (wrap_scroll (radio_page), "radio");
            page_stack.add_named (wrap_scroll (mine_page), "mine");

            var page_overlay = new Gtk.Overlay ();
            page_overlay.vexpand = true;
            page_overlay.hexpand = true;
            page_overlay.child = page_stack;
            boot_progress = new Gtk.ProgressBar ();
            boot_progress.add_css_class ("mz-scan-bar");
            boot_progress.height_request = 2;
            boot_progress.valign = Gtk.Align.START;
            boot_progress.can_target = false;
            boot_progress.visible = false;
            slow_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { halign = Gtk.Align.CENTER, valign = Gtk.Align.START, margin_top = 8, visible = false };
            slow_bar.add_css_class ("mz-dl-bar");
            var slow_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            slow_row.add_css_class ("mz-dl-row");
            var slow_lbl = new Gtk.Label (tr ("网络较慢", "Slow Network")); slow_lbl.add_css_class ("mz-dl-lbl");
            var btn_slow_cancel = new Gtk.Button.with_label (tr ("取消", "Cancel"));
            btn_slow_cancel.add_css_class ("mz-btn-soft");
            btn_slow_cancel.add_css_class ("mz-btn-sm");
            btn_slow_cancel.valign = Gtk.Align.CENTER;
            btn_slow_cancel.clicked.connect (() => { if (active_tab == "online") discover_page.cancel_loading (); else if (active_tab == "podcast") podcast_page.cancel_loading (); else if (active_tab == "radio") radio_page.cancel_loading (); });
            slow_row.append (slow_lbl); slow_row.append (btn_slow_cancel);
            slow_bar.append (slow_row);
            page_overlay.add_overlay (slow_bar);

            now_playing_sheet = new NowPlayingDialog (ctrl);
            now_playing_sheet.add_to_playlist_requested.connect ((t) => {
                PlaylistDialog.show_add_track (this, controller, t);
            });
            now_playing_sheet.download_tracks_requested.connect ((ts) => start_batch_download (ts));
            now_playing_sheet.save_queue_playlist_requested.connect ((ts) => {
                PlaylistDialog.show_create (this, controller, null, ts, controller.active_queue_title);
            });
            now_playing_sheet.delete_local_requested.connect (confirm_delete_local_track);
            now_playing_sheet.open_state_changed.connect ((open) => { sync_np_embed (); });
            now_playing_sheet.mode_changed.connect ((pane, cols) => { dock.set_overlay_mode (now_playing_sheet.is_open (), pane, cols); });
            page_overlay.add_overlay (now_playing_sheet);

            dock = new FloatingDock (ctrl);
            dock.tab_selected.connect (switch_tab);
            dock.overflow_changed.connect (() => {
                now_playing_sheet.set_dock_overflow (dock.loop_hidden, dock.speed_hidden, dock.sleep_hidden, dock.vol_slider_hidden);
            });
            dock.open_now_playing.connect ((target) => {
                if (now_playing_sheet.is_open ()) {
                    int cols = now_playing_sheet.layout_cols;
                    if (cols == 3) { now_playing_sheet.close_sheet (); return; }
                    if (cols == 2) {
                        if (target == "cover" || now_playing_sheet.active_pane == target) { now_playing_sheet.close_sheet (); return; }
                    } else if (now_playing_sheet.active_pane == target) {
                        now_playing_sheet.close_sheet (); return;
                    }
                }
                open_now_playing_dialog (target);
            });
            dock.play_current_requested.connect (trigger_play_or_fallback);
            page_overlay.add_overlay (dock);

            main_vbox.append (page_overlay);

            overlay.child = main_vbox;
            overlay.add_overlay (boot_progress);

            controller.download_tracks_requested.connect ((ts, dir) => start_batch_download (ts, dir));
            controller.delete_local_requested.connect (confirm_delete_local_track);

            dl_bar = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { halign = Gtk.Align.CENTER, valign = Gtk.Align.START, margin_top = 10, visible = false, overflow = Gtk.Overflow.HIDDEN };
            dl_bar.add_css_class ("mz-dl-bar");
            var dl_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            dl_row.add_css_class ("mz-dl-row");
            var dl_spin = new Gtk.Spinner () { spinning = true, valign = Gtk.Align.CENTER };
            dl_spin.set_size_request (14, 14);
            dl_lbl = new Gtk.Label (tr ("下载中…", "Downloading…")) { width_chars = 10, xalign = 0.0f };
            dl_lbl.add_css_class ("mz-dl-lbl");
            var btn_dl_cancel = new Gtk.Button.with_label (tr ("取消", "Cancel"));
            btn_dl_cancel.add_css_class ("mz-btn-soft");
            btn_dl_cancel.add_css_class ("mz-btn-sm");
            btn_dl_cancel.add_css_class ("mz-btn-danger");
            btn_dl_cancel.valign = Gtk.Align.CENTER;
            btn_dl_cancel.clicked.connect (() => {
                if (!dl_running) return;
                AtomicInt.add (ref dl_seq, 1);
                dl_running = false;
                dl_prog.fraction = 0.06;
                dl_bar.tooltip_text = null;
                sync_slow_bar ();
                controller.toast_requested (tr ("已取消下载", "Download cancelled"), false);
                client.cancel_downloads ();
            });
            dl_row.append (dl_spin);
            dl_row.append (dl_lbl);
            dl_row.append (btn_dl_cancel);
            dl_prog = new Gtk.ProgressBar () { fraction = 0.06, hexpand = true };
            dl_prog.add_css_class ("mz-scan-bar");
            dl_bar.append (dl_row);
            dl_bar.append (dl_prog);
            overlay.add_overlay (dl_bar);

            // 顶部居中 Toast
            toast_lbl = new Gtk.Label ("");
            toast_lbl.add_css_class ("mz-toast");
            toast_lbl.halign = Gtk.Align.CENTER;
            toast_lbl.valign = Gtk.Align.CENTER;
            toast_lbl.margin_top = 0;
            toast_lbl.can_target = false;
            toast_lbl.visible = false;
            var tc = new Gtk.GestureClick ();
            tc.released.connect (() => { if (!exporting) { toast_lbl.visible = false; toast_lbl.can_target = false; sync_slow_bar (); } });
            toast_lbl.add_controller (tc);
            overlay.add_overlay (toast_lbl);



            child = overlay;

            wire_signals ();
            setup_shortcuts ();
            setup_responsive_layout ();
            sync_responsive ();

            var initial_tab = ctrl.user_store.active_tab.length > 0 ? ctrl.user_store.active_tab : "library";
            switch_tab (initial_tab);
            bootstrap_service ();
            schedule_silent_update_check ();
        }

        private Gtk.Box build_header () {
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            header.add_css_class ("mz-header");

            var brand_btn = new Gtk.Button ();
            brand_btn.add_css_class ("mz-brand-btn");
            brand_btn.tooltip_text = tr ("关于与主题设置", "Settings & App Info");

            var brand_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 11);
            brand_box.valign = Gtk.Align.CENTER;
            var mark_wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            mark_wrap.add_css_class ("mz-brand-mark");
            mark_wrap.halign = Gtk.Align.CENTER;
            mark_wrap.valign = Gtk.Align.CENTER;
            mark_wrap.append (new BrandMark (26));

            lbl_brand_title = new Gtk.Label (tr ("众乐乐", "Muziko"));
            lbl_brand_title.add_css_class ("mz-brand-title");

            lbl_slogan = new Gtk.Label (tr ("独乐乐 · 不如众乐乐", "One World · One Rhythm"));
            lbl_slogan.add_css_class ("mz-brand-sub");
            lbl_slogan.ellipsize = Pango.EllipsizeMode.END;

            update_dot_brand = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { halign = Gtk.Align.END, valign = Gtk.Align.START, can_target = false, visible = false };
            update_dot_brand.add_css_class ("mz-update-dot");
            var mark_ov = new Gtk.Overlay () { valign = Gtk.Align.CENTER, child = mark_wrap };
            mark_ov.add_overlay (update_dot_brand);
            brand_box.append (mark_ov);
            brand_box.append (lbl_brand_title);
            brand_btn.child = brand_box;
            brand_btn.clicked.connect (open_about_dialog);
            header.append (brand_btn);

            header.append (lbl_slogan);

            var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            spacer.hexpand = true;
            header.append (spacer);

            var idle_click = new Gtk.GestureClick ();
            idle_click.pressed.connect (() => { this.set_focus (null); });
            header.add_controller (idle_click);

            var btn_more = new Gtk.Button.from_icon_name ("mz-grip-symbolic");
            btn_more.add_css_class ("mz-icon-btn");
            btn_more.add_css_class ("mz-header-menu");
            btn_more.valign = Gtk.Align.CENTER;
            btn_more.tooltip_text = tr ("菜单", "Menu");
            btn_more.clicked.connect (() => open_header_menu (btn_more));
            header.append (btn_more);

            return header;
        }

        private Gtk.ScrolledWindow wrap_scroll (Gtk.Widget page) {
            page.margin_top = 6;
            page.margin_bottom = 12;
            page.margin_start = 16;
            page.margin_end = 16;
            var sw = new Gtk.ScrolledWindow ();
            sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
            sw.vexpand = true;
            sw.hexpand = true;
            sw.child = page;
            page_scrollers.add (sw);
            sw.vadjustment.value_changed.connect (() => {
                var adj = sw.vadjustment;
                if (adj.upper <= adj.page_size + 40.0 || adj.value + adj.page_size < adj.upper - 360.0) return;
                if (page == discover_page) discover_page.try_load_more ();
                else if (page == library_page) library_page.try_load_more ();
            });
            return sw;
        }

        private void wire_signals () {
            controller.toast_requested.connect ((msg, err) => show_toast (msg, err));
            controller.raise_requested.connect (() => present ());
            controller.quit_requested.connect (() => {
                if (application != null) application.quit ();
            });
            controller.open_now_playing_requested.connect (() => open_now_playing_dialog ("cover"));
            controller.open_queue_requested.connect (() => open_now_playing_dialog ("queue"));

            discover_page.download_tracks_requested.connect ((ts, dir) => start_batch_download (ts, dir));
            discover_page.open_queue_requested.connect (() => open_now_playing_dialog ("queue"));
            library_page.dir_context_requested.connect ((dir, anchor, x, y) => {
                Gtk.Box box;
                var pop = TrackRow.make_popover (anchor, out box, x, y);
                var bp = TrackRow.make_menu_btn (tr ("立即播放", "Play Now"), false, "mz-play-symbolic");
                bp.clicked.connect (() => { pop.popdown (); controller.open_playlist_async ("_libdir", dir, false, 500); });
                box.append (bp);
                if (!summary.is_remote () && summary.root_dir.length > 0) {
                    var bo = TrackRow.make_menu_btn (tr ("打开目录", "Open Folder"), false, "mz-folder-symbolic");
                    bo.clicked.connect (() => { pop.popdown (); var t = dir == "." ? summary.root_dir : Path.build_filename (summary.root_dir, dir); try { AppInfo.launch_default_for_uri (File.new_for_path (t).get_uri (), null); } catch (Error e) {} });
                    box.append (bo);
                }
                if (!is_podcast_dir (dir)) append_push_menu_items (box, pop, "", null, dir);
                pop.popup ();
            });
            library_page.choose_directory_requested.connect (() => choose_library_directory ());
            library_page.transfer_imported.connect ((tr) => apply_transfer_imported (tr.kind, tr.health, tr.vips));
            mine_page.transfer_probe_requested.connect ((q) => handle_scheme_uri (q, true));

            library_page.loading_changed.connect ((on) => set_tab_loading ("library", on));
            discover_page.loading_changed.connect ((on) => set_tab_loading ("online", on));
            podcast_page.loading_changed.connect ((on) => set_tab_loading ("podcast", on));
            radio_page.loading_changed.connect ((on) => set_tab_loading ("radio", on));

            mine_page.download_tracks_requested.connect ((ts) => start_batch_download (ts));
            mine_page.open_podcast_requested.connect ((feed) => podcast_page.open_feed (feed, true));
            mine_page.open_queue_requested.connect (() => open_now_playing_dialog ("queue"));
            mine_page.playlist_context_requested.connect ((pl, anchor, x, y) => show_playlist_menu (anchor, pl, x, y));
            mine_page.online_playlist_context_requested.connect ((pl, anchor, x, y) => discover_page.show_online_playlist_menu (anchor, pl, x, y));
            discover_page.populate_online_playlist_menu.connect ((box, pop, pl) => {
                append_push_menu_items (box, pop, pl.title, null, "", pl.source, pl.rid);
            });
            podcast_page.open_queue_requested.connect (() => open_now_playing_dialog ("queue"));
        }

        private bool focus_active_search () {
            if (now_playing_sheet.is_open ()) return false;
            if (active_tab == "online") { discover_page.focus_search (); return true; }
            if (active_tab == "library") { library_page.focus_search (); return true; }
            if (active_tab == "podcast") { podcast_page.focus_search (); return true; }
            if (active_tab == "radio") { radio_page.focus_search (); return true; }
            if (active_tab == "mine") { mine_page.focus_search (); return true; }
            return false;
        }

        private void setup_shortcuts () {
            var key_ctrl = new Gtk.EventControllerKey ();
            key_ctrl.key_pressed.connect ((keyval, keycode, state) => {
                bool ctrl = (state & Gdk.ModifierType.CONTROL_MASK) != 0;
                bool shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                if ((state & (Gdk.ModifierType.ALT_MASK | Gdk.ModifierType.SUPER_MASK)) != 0) return false;
                var focus = get_focus ();
                bool editing = focus is Gtk.Editable || focus is Gtk.TextView;
                if (ctrl && !shift) {
                    if (keyval == Gdk.Key.Up || keyval == Gdk.Key.Down) { controller.set_volume ((controller.user_store.muted ? 0.0 : controller.volume) + (keyval == Gdk.Key.Up ? 0.05 : -0.05)); return true; }
                    if (!editing && keyval == Gdk.Key.Left) { controller.play_previous (); return true; }
                    if (!editing && keyval == Gdk.Key.Right) { controller.play_next (false); return true; }
                    if (keyval == Gdk.Key.f || keyval == Gdk.Key.F) return focus_active_search ();
                    if (keyval == Gdk.Key.r || keyval == Gdk.Key.R) { refresh_current_tab (); return true; }
                    if (keyval == Gdk.Key.comma) { open_about_dialog (); return true; }
                    if (keyval == Gdk.Key.i || keyval == Gdk.Key.I) { var cur = controller.current_track (); if (cur != null) TrackRow.show_track_info_dialog (this, cur.copy (), controller); return true; }
                    if (keyval >= Gdk.Key.@1 && keyval <= Gdk.Key.@5) { uint idx = keyval - Gdk.Key.@1; if (idx < visible_tabs.length) { switch_tab (visible_tabs[idx]); return true; } }
                    return false;
                }
                if (shift && !ctrl) {
                    if (!editing && (keyval == Gdk.Key.Left || keyval == Gdk.Key.Right)) {
                        var cur = controller.current_track ();
                        if (cur != null && cur.kind != "radio" && controller.duration > 0.1) controller.seek (controller.position + (keyval == Gdk.Key.Right ? 1 : -1) * (cur.kind == "podcast" ? 15.0 : 5.0));
                        return true;
                    }
                    return false;
                }
                if (ctrl || shift) return false;
                if (keyval == Gdk.Key.F5) { refresh_current_tab (); return true; }
                if (keyval == Gdk.Key.Escape) {
                    if (now_playing_sheet.is_open ()) { now_playing_sheet.close_sheet (); return true; }
                    bool exited = (active_tab == "online" && discover_page.exit_search ()) ||
                                  (active_tab == "library" && library_page.exit_search ()) ||
                                  (active_tab == "podcast" && podcast_page.exit_search ()) ||
                                  (active_tab == "radio" && radio_page.exit_search ()) ||
                                  (active_tab == "mine" && mine_page.exit_search ());
                    if (exited) { this.set_focus (null); return true; }
                    return false;
                }
                if (editing) return false;
                switch (keyval) {
                    case Gdk.Key.space: trigger_play_or_fallback (); return true;
                    case Gdk.Key.Left: controller.play_previous (); return true;
                    case Gdk.Key.Right: controller.play_next (false); return true;
                    case Gdk.Key.m: case Gdk.Key.M: controller.toggle_mute (); return true;
                    case Gdk.Key.f: case Gdk.Key.F: { var cur = controller.current_track (); if (cur != null) controller.toggle_favorite (cur); return true; }
                    case Gdk.Key.i: case Gdk.Key.I: { var cur = controller.current_track (); if (cur != null) TrackRow.show_track_info_dialog (this, cur.copy (), controller); return true; }
                    case Gdk.Key.l: case Gdk.Key.L:
                        if (now_playing_sheet.is_open () && (now_playing_sheet.layout_cols == 3 || now_playing_sheet.active_pane == "lyric")) now_playing_sheet.close_sheet ();
                        else {
                            var cur = controller.current_track ();
                            if (cur != null && cur.supports_lyrics ()) open_now_playing_dialog ("lyric");
                        }
                        return true;
                    case Gdk.Key.q: case Gdk.Key.Q:
                        if (now_playing_sheet.is_queue_visible ()) now_playing_sheet.close_sheet ();
                        else open_now_playing_dialog ("queue");
                        return true;
                    case Gdk.Key.slash: return focus_active_search ();
                    default: return false;
                }
            });
            ((Gtk.Widget) this).add_controller (key_ctrl);

            var back_click = new Gtk.GestureClick ();
            back_click.button = 8;
            back_click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            back_click.released.connect (() => {
                if (now_playing_sheet.is_open ()) now_playing_sheet.close_sheet ();
            });
            ((Gtk.Widget) this).add_controller (back_click);
        }

        private int last_layout_width = -1;
        private uint window_save_timer_id = 0;

        private void schedule_save_window () {
            if (window_save_timer_id > 0) { Source.remove (window_save_timer_id); window_save_timer_id = 0; }
            window_save_timer_id = Timeout.add (400, () => {
                window_save_timer_id = 0;
                save_window_state ();
                return Source.REMOVE;
            });
        }

        public void save_window_state () {
            if (window_save_timer_id > 0) { Source.remove (window_save_timer_id); window_save_timer_id = 0; }
            if (!alive) return;
            int alloc_w = get_width ();
            int alloc_h = get_height ();
            if (get_mapped () && !maximized && !fullscreened && alloc_w >= 360 && alloc_h >= 480) {
                controller.config.window_w = alloc_w;
                controller.config.window_h = alloc_h;
            }
            controller.config.window_max = maximized;
            ConfigStore.save_window (controller.config);
        }

        private void setup_responsive_layout () {
            notify["default-width"].connect (sync_responsive);
            notify["default-height"].connect (sync_responsive);
            notify["maximized"].connect (() => {
                if (alive && get_mapped ()) {
                    controller.config.window_max = maximized;
                    schedule_save_window ();
                }
                Idle.add (() => {
                    if (alive) sync_responsive ();
                    return Source.REMOVE;
                });
            });
            ((Gtk.Widget) this).realize.connect (() => {
                var surf = get_surface ();
                if (surf != null) {
                    surf.notify["width"].connect (() => {
                        if (alive) sync_responsive ();
                    });
                    surf.notify["height"].connect (() => {
                        if (alive) sync_responsive ();
                    });
                }
                Idle.add (() => {
                    if (alive) sync_responsive ();
                    return Source.REMOVE;
                });
            });
            close_request.connect (() => {
                save_window_state ();
                alive = false;
                exporting = false;
                end_boot_connect ();
                if (toast_timer_id > 0) { Source.remove (toast_timer_id); toast_timer_id = 0; }
                if (boot_pulse_timer_id > 0) { Source.remove (boot_pulse_timer_id); boot_pulse_timer_id = 0; }
                if (tab_bar_timer_id > 0) { Source.remove (tab_bar_timer_id); tab_bar_timer_id = 0; }
                if (tab_slow_id > 0) { Source.remove (tab_slow_id); tab_slow_id = 0; }
                if (silent_update_timer_id > 0) { Source.remove (silent_update_timer_id); silent_update_timer_id = 0; } active_about_dialog = null;
                return false;
            });
        }

        private void sync_responsive () {
            int alloc_w = get_width ();
            int alloc_h = get_height ();
            if (get_mapped () && !maximized && !fullscreened && alloc_w >= 360 && alloc_h >= 480) {
                if (controller.config.window_w != alloc_w || controller.config.window_h != alloc_h) {
                    controller.config.window_w = alloc_w;
                    controller.config.window_h = alloc_h;
                    schedule_save_window ();
                }
            }
            int w = alloc_w;
            if (w <= 0) {
                var surf = get_surface ();
                if (surf != null) w = surf.get_width ();
            }
            if (w <= 0) w = default_width;
            int h = alloc_h > 0 ? alloc_h : default_height;
            now_playing_sheet.set_layout_width (w, h);
            if (w == last_layout_width) return;
            last_layout_width = w;
            dock.set_layout_width (w);
            now_playing_sheet.set_dock_overflow (dock.loop_hidden, dock.speed_hidden, dock.sleep_hidden, dock.vol_slider_hidden);

            int hpad = w <= 430 ? 12 : 16;
            int bpad = w < 720 ? 184 : 112;
            header_overlay.margin_start = hpad;
            header_overlay.margin_end = hpad;
            Gtk.Widget[] pages = { discover_page, library_page, podcast_page, radio_page, mine_page };
            foreach (var p in pages) {
                p.margin_start = hpad;
                p.margin_end = hpad;
                p.margin_bottom = bpad;
            }
            for (int i = 0; i < page_scrollers.length; i++) {
                var vsb = page_scrollers[i].get_vscrollbar ();
                if (vsb != null) vsb.margin_bottom = bpad;
            }

            int cols = w >= 1200 ? 3 : (w >= 720 ? 2 : 1);
            discover_page.set_layout_width (w);
            discover_page.set_column_count (cols);
            library_page.set_column_count (cols);
            podcast_page.set_column_count (cols);
            radio_page.set_column_count (cols);
            mine_page.set_column_count (cols);
            sync_np_embed ();
        }

        private void sync_np_embed () {
            bool open = now_playing_sheet.is_open ();
            lbl_brand_title.visible = !open || last_layout_width >= 580;
            lbl_slogan.visible = !open && last_layout_width >= 800;
            dock.set_overlay_mode (open, now_playing_sheet.active_pane, now_playing_sheet.layout_cols);
            dl_bar.margin_top = open ? 54 : 10;
            var seg = now_playing_sheet.segment_widget ();
            if (open) {
                if (seg.get_parent () != header_seg_slot) {
                    var p = seg.get_parent ();
                    if (p is Gtk.CenterBox) ((Gtk.CenterBox) p).center_widget = null;
                    else if (p is Gtk.Box) ((Gtk.Box) p).remove (seg);
                    header_seg_slot.append (seg);
                }
                header_seg_slot.visible = true;
                now_playing_sheet.set_embedded (true, last_layout_width < 720 ? 184 : 108);
                int w = get_width (); if (w <= 0) w = default_width;
                int h = get_height (); if (h <= 0) h = default_height;
                now_playing_sheet.set_layout_width (w, h);
            } else {
                header_seg_slot.visible = false;
                now_playing_sheet.set_embedded (false, 0);
            }
        }

        private void refresh_vip_count () {
            new Thread<void> ("muziko-vip-count", () => {
                GenericArray<VIPStatus>? vips = null;
                int cnt = 0;
                try {
                    vips = client.fetch_vips ();
                    for (int i = 0; i < vips.length; i++) {
                        if (vips[i].logged_in && vips[i].token_state != "invalid") cnt++;
                    }
                } catch (ServiceError e) {}
                Idle.add (() => {
                    if (!alive) return Source.REMOVE;
                    if (vips != null) controller.update_vips (vips);
                    logged_vip_count = cnt;
                    return Source.REMOVE;
                });
            });
        }

        private void show_progress_pulse () {
            boot_progress.visible = true;
            boot_progress.pulse ();
            if (boot_pulse_timer_id == 0) {
                boot_pulse_timer_id = Timeout.add (80, () => {
                    if (!alive || !boot_progress.visible) { boot_pulse_timer_id = 0; return Source.REMOVE; }
                    boot_progress.pulse ();
                    return Source.CONTINUE;
                });
            }
        }

        private void begin_boot_connect () {
            if (boot_slow_timer_id > 0) { Source.remove (boot_slow_timer_id); boot_slow_timer_id = 0; }
            boot_connecting = true;
            boot_slow_timer_id = Timeout.add (2000, () => {
                boot_slow_timer_id = 0;
                if (alive && boot_connecting) show_progress_pulse ();
                return Source.REMOVE;
            });
        }

        private void end_boot_connect () {
            boot_connecting = false;
            if (boot_slow_timer_id > 0) { Source.remove (boot_slow_timer_id); boot_slow_timer_id = 0; }
            if (alive) sync_active_tab_loading ();
        }

        private void bootstrap_service () {
            int gen = ++boot_gen;
            begin_boot_connect ();
            new Thread<void> ("muziko-init", () => {
                try {
                    var sum = client.fetch_summary ();
                    Idle.add (() => {
                        if (!alive || gen != boot_gen) return Source.REMOVE;
                        end_boot_connect ();
                        summary = sum;
                        if (sum.remote_error.length > 0) {
                            library_page.set_remote_mode (sum.is_remote ());
                            library_page.show_error (tr (@"无法连接远程服务：$(sum.remote_error)", @"Cannot connect to remote service: $(sum.remote_error)"), () => bootstrap_service ());
                            show_toast (tr (@"无法连接远程服务：$(sum.remote_error)", @"Cannot connect to remote service: $(sum.remote_error)"), true);
                            return Source.REMOVE;
                        }
                        apply_loaded_summary (sum, true);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || gen != boot_gen) return Source.REMOVE;
                        end_boot_connect ();
                        var msg = summary.is_remote () ? tr (@"无法连接远程服务：$err", @"Cannot connect to remote service: $err") : tr (@"初始化失败：$err", @"Initialization failed: $err");
                        library_page.show_error (msg, () => bootstrap_service ());
                        show_toast (msg, true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void apply_loaded_summary (ServiceSummary sum, bool refresh_lib) {
            bool had_lib = summary != null && summary.has_source_tab ("library");
            if (!refresh_lib && sum.root_dir.length == 0 && !sum.is_remote () && summary != null && !summary.is_remote ()) {
                sum.root_dir = summary.root_dir;
            }
            summary = sum;
            controller.library_enabled = sum.can_write_library ();
            bool has_lib = sum.has_source_tab ("library");
            bool has_online = sum.has_source_tab ("online") && sum.online_sources.length > 0;
            bool has_pod = sum.has_source_tab ("podcast");
            bool has_rad = sum.has_source_tab ("radio");

            var ordered = new GenericArray<string> ();
            for (int i = 0; i < sum.sources.length; i++) {
                var s = sum.sources[i];
                if ((s == "library" && has_lib) || (s == "online" && has_online) || (s == "radio" && has_rad) || (s == "podcast" && has_pod)) {
                    bool dup = false;
                    for (int j = 0; j < ordered.length; j++) if (ordered[j] == s) { dup = true; break; }
                    if (!dup) ordered.add (s);
                }
            }
            ordered.add ("mine");
            visible_tabs = ordered;
            dock.set_visible_tabs (ordered);

            string focus_tab = "";
            if (sum.focus.length > 0) {
                var parts = sum.focus.split (":", 2);
                focus_tab = parts[0];
                string fid = parts.length > 1 ? parts[1] : "";
                if (focus_tab == "online" && fid.length > 0) {
                    for (int i = 0; i < sum.online_sources.length; i++) {
                        if (sum.online_sources[i] == fid) { discover_page.set_active_source (fid); break; }
                    }
                } else if (focus_tab == "podcast" && fid.length > 0) {
                    for (int i = 0; i < sum.podcast_sources.length; i++) {
                        if (sum.podcast_sources[i] == fid) { controller.user_store.podcast_source = fid; controller.user_store.save (); break; }
                    }
                } else if (focus_tab == "radio" && fid.length > 0) {
                    for (int i = 0; i < sum.radio_sources.length; i++) {
                        if (sum.radio_sources[i] == fid) { controller.user_store.radio_source = fid; controller.user_store.save (); break; }
                    }
                }
            }

            if (has_online) discover_page.load_summary (sum);
            else discover_page.cancel_loading ();
            podcast_page.set_summary (sum);
            radio_page.set_summary (sum);
            mine_page.set_summary (sum);
            mine_page.invalidate_cloud_cache ();
            mine_page.set_enabled_modules (has_pod, has_rad);
            library_page.set_remote_mode (sum.is_remote ());
            if ((refresh_lib || !had_lib) && has_lib) {
                if (sum.library_scanning) library_page.sync_scan_bar (true);
                library_page.refresh (true);
            }
            bool focus_visible = false;
            if (focus_tab.length > 0) {
                for (int i = 0; i < ordered.length; i++) if (ordered[i] == focus_tab) { focus_visible = true; break; }
            }
            bool cur_visible = false;
            for (int i = 0; i < ordered.length; i++) if (ordered[i] == active_tab) { cur_visible = true; break; }
            if (focus_visible && active_tab != focus_tab) {
                switch_tab (focus_tab);
            } else if (!cur_visible) {
                switch_tab (ordered.length > 0 ? ordered[0] : "mine");
            } else if (active_tab == "podcast") {
                podcast_page.ensure_loaded (true);
            } else if (active_tab == "radio") {
                radio_page.ensure_loaded (true);
            }
            if (sum.message.length > 0) controller.toast_requested (sum.message, false);
            refresh_vip_count ();
        }

        private void switch_tab (string tab_id) {
            bool same_tab = active_tab == tab_id;
            if (now_playing_sheet.is_open ()) {
                now_playing_sheet.close_sheet ();
                if (same_tab) return;
            }
            if (same_tab) {
                var sw = page_stack.get_visible_child () as Gtk.ScrolledWindow;
                if (sw != null && sw.vadjustment != null && sw.vadjustment.value > 4.0) sw.vadjustment.value = 0.0;
                return;
            }
            this.set_focus (null);
            active_tab = tab_id;
            controller.user_store.active_tab = tab_id;
            controller.user_store.save ();
            page_stack.visible_child_name = tab_id;
            dock.set_active_tab (tab_id);

            if (tab_id == "online") discover_page.ensure_loaded ();
            else if (tab_id == "library") {
                if (dl_running) library_page.refresh (true);
            }
            else if (tab_id == "podcast") podcast_page.ensure_loaded ();
            else if (tab_id == "radio") radio_page.ensure_loaded ();
            else if (tab_id == "mine") mine_page.activate ();

            sync_active_tab_loading ();
        }

        private void refresh_current_tab () {
            if (now_playing_sheet.is_open ()) return;
            switch (active_tab) {
                case "library":
                    if (controller.library_enabled) library_page.trigger_rescan ();
                    else library_page.refresh (true);
                    break;
                case "online":
                    discover_page.refresh ();
                    break;
                case "podcast":
                    podcast_page.ensure_loaded (true);
                    break;
                case "radio":
                    radio_page.ensure_loaded (true);
                    break;
                case "mine":
                    var m = mine_page.current_mode ();
                    if (m.has_prefix ("cloud:")) mine_page.load_cloud_playlists (m.substring (6), true);
                    else mine_page.refresh ();
                    break;
            }
        }

        private void set_tab_loading (string tab, bool on) {
            tab_loading.insert (tab, on);
            if (tab == active_tab) sync_active_tab_loading ();
        }

        private void sync_slow_bar () {
            dl_bar.margin_top = now_playing_sheet.is_open () ? 54 : 10;
            dl_bar.visible = dl_running && !toast_lbl.visible;
            slow_bar.visible = slow_bar_wanted && !dl_running && !toast_lbl.visible;
        }

        private void sync_active_tab_loading () {
            if (tab_slow_id > 0) { Source.remove (tab_slow_id); tab_slow_id = 0; }
            slow_bar_wanted = false;
            sync_slow_bar ();
            bool on = tab_loading.lookup (active_tab);
            if (tab_bar_timer_id > 0) { Source.remove (tab_bar_timer_id); tab_bar_timer_id = 0; }
            if (on) {
                if (active_tab != "library") {
                    string cur_tab = active_tab;
                    tab_slow_id = Timeout.add (5000, () => {
                        tab_slow_id = 0;
                        if (alive && active_tab == cur_tab && tab_loading.lookup (cur_tab)) {
                            slow_bar_wanted = true;
                            sync_slow_bar ();
                        }
                        return Source.REMOVE;
                    });
                }
                if (tab_bar_since > 0) { boot_progress.visible = true; return; }
                tab_bar_timer_id = Timeout.add (2000, () => {
                    tab_bar_timer_id = 0;
                    if (!alive || !tab_loading.lookup (active_tab)) return Source.REMOVE;
                    tab_bar_since = GLib.get_monotonic_time ();
                    show_progress_pulse ();
                    return Source.REMOVE;
                });
            } else if (tab_bar_since > 0) {
                int elapsed = (int) ((GLib.get_monotonic_time () - tab_bar_since) / 1000);
                tab_bar_since = 0;
                uint wait = elapsed < 1000 ? (uint) (1000 - elapsed) : 0;
                tab_bar_timer_id = Timeout.add (wait, () => {
                    tab_bar_timer_id = 0;
                    if (alive && !boot_connecting) boot_progress.visible = false;
                    return Source.REMOVE;
                });
            } else if (!boot_connecting) {
                boot_progress.visible = false;
            }
        }

        private void open_header_menu (Gtk.Widget anchor) {
            Gtk.Box box;
            var pop = TrackRow.make_popover (anchor, out box);
            bool has_top = false;
            if (now_playing_sheet.is_open ()) {
                has_top = now_playing_sheet.populate_queue_menu (box, pop);
            } else {
                var m_mode = mine_page.current_mode ();
                var playable = new GenericArray<TrackItem> ();
                GenericArray<TrackItem>? src_list = null;
                if (active_tab == "online") src_list = discover_page.get_current_tracks ();
                else if (active_tab == "library") src_list = library_page.current_tracks ();
                else if (active_tab == "mine" && (m_mode == "fav" || m_mode == "hist" || (m_mode == "podcast" && controller.user_store.podcast_subs.length == 0))) src_list = mine_page.current_tracks ();
                if (src_list != null) {
                    for (int i = 0; i < src_list.length; i++) {
                        var t = src_list[i];
                        if (t.kind != "playlist" && t.kind != "podcast_feed" && t.kind != "radio") playable.add (t);
                    }
                }
                bool is_cloud = active_tab == "mine" && m_mode.has_prefix ("cloud:");
                var cur_dir = library_page.current_dir; if (cur_dir.length == 0) cur_dir = "*";
                bool has_all_lib = active_tab == "library" && cur_dir == "*" && library_page.total_tracks > 0;
                int shuf_count = active_tab == "podcast" ? podcast_page.feed_count : (active_tab == "radio" ? (int) radio_page.current_tracks ().length : 0);
                if (playable.length > 0 || has_all_lib) {
                    var bp = TrackRow.make_menu_btn (tr ("播放全部", "Play"), false, "mz-playlist-play-symbolic");
                    bp.clicked.connect (() => {
                        pop.popdown ();
                        if (playable.length == 0 && has_all_lib) {
                            controller.open_playlist_async ("_libdir", "*", false, 500);
                        } else if (active_tab == "mine" && m_mode == "hist") {
                            var list = new GenericArray<TrackItem> ();
                            if (playable[0].kind == "podcast") list.add (playable[0]);
                            else for (int i = 0; i < playable.length; i++) if (playable[i].kind != "podcast") list.add (playable[i]);
                            if (list.length > 0) controller.play_list (list, 0);
                        } else controller.play_list (playable, 0);
                    });
                    box.append (bp); has_top = true;
                } else if (shuf_count > 1) {
                    var bs = TrackRow.make_menu_btn (tr ("随机播放", "Shuffle"), false, "mz-shuffle-symbolic");
                    bs.clicked.connect (() => {
                        pop.popdown ();
                        if (active_tab == "podcast") podcast_page.play_random ();
                        else { var rs = radio_page.current_tracks (); if (rs.length > 0) { var list = new GenericArray<TrackItem> (); list.add (rs[Random.int_range (0, (int) rs.length)]); controller.play_list (list, 0); } }
                    });
                    box.append (bs); has_top = true;
                }
                if (controller.library_enabled) {
                    if (active_tab == "online" && discover_page.has_downloadable ()) {
                        var bd = TrackRow.make_menu_btn (tr ("下载全部", "Download"), false, "mz-download-symbolic");
                        bd.clicked.connect (() => { pop.popdown (); var bn = discover_page.current_board_name (); start_batch_download (discover_page.get_current_tracks (), bn.length > 0 ? tr ("榜单/", "Charts/") + bn : ""); });
                        box.append (bd); has_top = true;
                    } else if (active_tab == "mine" && mine_page.supports_download () && mine_page.has_downloadable ()) {
                        var bd = TrackRow.make_menu_btn (tr ("下载全部", "Download"), false, "mz-download-symbolic");
                        bd.clicked.connect (() => { pop.popdown (); start_batch_download (mine_page.current_tracks (), mine_page.is_fav_mode () ? tr ("歌单/音乐收藏", "Playlists/Favorites") : ""); });
                        box.append (bd); has_top = true;
                    }
                }
                if (active_tab != "mine" || is_cloud) {
                    var br = TrackRow.make_menu_btn (tr ("刷新列表", "Refresh"), false, "mz-repeat-symbolic");
                    br.clicked.connect (() => { pop.popdown (); refresh_current_tab (); });
                    box.append (br); has_top = true;
                }
                if (active_tab == "library" && !summary.is_remote () && summary.root_dir.length > 0) {
                    var bo = TrackRow.make_menu_btn (tr ("打开目录", "Open Folder"), false, "mz-folder-symbolic");
                    bo.clicked.connect (() => {
                        pop.popdown ();
                        var cur = library_page.current_dir;
                        var target = (cur.length == 0 || cur == ".") ? summary.root_dir : Path.build_filename (summary.root_dir, cur);
                        try { AppInfo.launch_default_for_uri (File.new_for_path (target).get_uri (), null); } catch (Error e) {}
                    });
                    box.append (bo); has_top = true;
                } else if (active_tab == "mine" && m_mode == "localpls") {
                    var bn = TrackRow.make_menu_btn (tr ("新建歌单", "New Playlist"), false, "mz-playlist-add-symbolic");
                    bn.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_create (this, controller, (pl_id) => mine_page.select_local_playlists ()); });
                    box.append (bn); has_top = true;
                }
                if (active_tab == "library" || active_tab == "mine") {
                    var s = controller.user_store.sort;
                    var bsort = TrackRow.make_menu_btn (UserStore.sort_label (s), false, "mz-sort-symbolic");
                    bsort.clicked.connect (() => {
                        pop.popdown ();
                        controller.user_store.sort = UserStore.next_sort (s);
                        controller.active_playlist_key = "";
                        controller.user_store.save ();
                        library_page.apply_sort ();
                        if (active_tab == "mine") mine_page.refresh ();
                    });
                    box.append (bsort); has_top = true;
                }
                if (active_tab == "mine" && m_mode == "hist" && controller.user_store.history.length > 0) {
                    if (has_top) box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                    var bc = TrackRow.make_menu_btn (tr ("清空历史", "Clear History"), true, "mz-trash-symbolic");
                    bc.clicked.connect (() => {
                        pop.popdown ();
                        PlaylistDialog.show_confirm (this, tr ("清空最近播放", "Clear Recent History"), tr ("确定清空最近播放记录？此操作不可撤销。", "Clear all recent playback history? This cannot be undone."), tr ("清空", "Clear"), () => {
                            controller.user_store.clear_history (); mine_page.refresh (); show_toast (tr ("已清空最近播放", "Recent history cleared"), false);
                        });
                    });
                    box.append (bc); has_top = true;
                }
                bool can_push_lib = active_tab == "library" && (playable.length > 0 || has_all_lib) && !is_podcast_dir (cur_dir);
                bool can_push_fav = false;
                if (active_tab == "mine" && m_mode == "fav") {
                    var favs = controller.user_store.favorites;
                    for (int i = 0; i < favs.length; i++) if (favs[i].kind != "radio" && favs[i].kind != "podcast") { can_push_fav = true; break; }
                }
                if (can_push_lib || can_push_fav) {
                    if (append_push_menu_items (box, pop, can_push_lib ? "" : tr ("音乐收藏", "Favorites"), can_push_lib ? null : controller.user_store.favorites, can_push_lib ? cur_dir : "", "", "", has_top)) {
                        has_top = true;
                    }
                }
            }
            if (has_top) box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            if (!summary.read_only) {
                var bs = TrackRow.make_menu_btn (tr ("动态音源", "Sources"), false, "mz-sliders-symbolic");
                bs.clicked.connect (() => { pop.popdown (); open_sources_dialog (false); });
                box.append (bs);
            }
            if (summary.has_vip_sources ()) {
                var ba = TrackRow.make_menu_btn (tr ("平台账号", "Accounts"), false, "mz-user-symbolic");
                ba.clicked.connect (() => { pop.popdown (); open_member_dialog (); });
                box.append (ba);
            }
            var bset = TrackRow.make_menu_btn (tr ("偏好设置", "Settings"), false, "mz-settings-symbolic");
            bset.clicked.connect (() => { pop.popdown (); open_about_dialog (); });
            box.append (bset);
            pop.popup ();
        }

        private GenericArray<string> exportable_playlist_sources () {
            var out = new GenericArray<string> ();
            if (summary.read_only) return out;
            for (int i = 0; i < summary.source_meta.length; i++) {
                var m = summary.source_meta[i];
                if (!m.can_export_playlist) continue;
                for (int j = 0; j < controller.vips.length; j++) {
                    if (controller.vips[j].platform == m.id && controller.vips[j].logged_in && controller.vips[j].token_state != "invalid") { out.add (m.id); break; }
                }
            }
            return out;
        }

        private string source_short_label (string id) {
            for (int i = 0; i < summary.source_meta.length; i++) {
                var m = summary.source_meta[i];
                if (m.id == id) return m.short_name.length > 0 ? m.short_name : (m.name.length > 0 ? m.name : id.up ());
            }
            return id.up ();
        }

        private bool append_push_menu_items (Gtk.Box box, Gtk.Popover pop, string name, GenericArray<TrackItem>? tracks, string dir, string from_source = "", string from_id = "", bool leading_sep = true) {
            if (exporting) return false;
            var exp = exportable_playlist_sources ();
            bool added = false;
            for (int i = 0; i < exp.length; i++) {
                var s = exp[i];
                if (from_source.length > 0 && s == from_source) continue;
                if (!added && leading_sep) box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                added = true;
                var b = TrackRow.make_menu_btn (tr (@"推至$(source_short_label (s))", @"Push to $(source_short_label (s))"), false, "mz-ext-symbolic");
                b.clicked.connect (() => { pop.popdown (); export_playlist_async (s, name, tracks, dir, from_source, from_id); });
                box.append (b);
            }
            return added;
        }

        private int exporting_flag = 0;
        private bool exporting {
            get { return AtomicInt.get (ref exporting_flag) != 0; }
            set { AtomicInt.set (ref exporting_flag, value ? 1 : 0); }
        }

        private void export_playlist_async (string target_source, string name, GenericArray<TrackItem>? tracks, string dir, string from_source = "", string from_id = "") {
            if (exporting) return;
            exporting = true;
            GenericArray<TrackItem>? tracks_snap = null;
            if (tracks != null) {
                tracks_snap = new GenericArray<TrackItem> ();
                for (int i = 0; i < tracks.length; i++) tracks_snap.add (tracks[i].copy ());
            }
            var sl = source_short_label (target_source);
            show_toast (tr (@"正在推至$sl…", @"Pushing to $sl…"), false, true);
            new Thread<void> ("muziko-export-poll", () => {
                var cli = new MuzikoClient ();
                string last_msg = "";
                while (exporting && alive) {
                    Thread.usleep (800000);
                    if (!exporting || !alive) break;
                    var msg = cli.fetch_export_progress (target_source);
                    if (exporting && alive && msg.length > 0 && msg != last_msg) {
                        last_msg = msg;
                        Idle.add (() => { if (alive && exporting) show_toast (msg, false, true); return Source.REMOVE; });
                    }
                }
            });
            new Thread<void> ("muziko-export", () => {
                try {
                    var msg = new MuzikoClient ().export_playlist (target_source, name, tracks_snap, dir, from_source, from_id);
                    Idle.add (() => { exporting = false; if (!alive) return Source.REMOVE; show_toast (msg.length > 0 ? msg : tr (@"已推至$sl", @"Pushed to $sl"), false, true); mine_page.invalidate_cloud_cache (target_source); return Source.REMOVE; });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => { exporting = false; if (alive) show_toast (err.length > 0 ? err : tr ("推送失败", "Push failed"), true, true); return Source.REMOVE; });
                }
            });
        }

        private static bool is_podcast_dir (string dir) {
            var parts = dir.strip ().split ("/");
            foreach (var p in parts) {
                if (p.length == 0) continue;
                var seg = p.down ();
                return seg == "播客" || seg == "podcasts";
            }
            return false;
        }


        private void show_playlist_menu (Gtk.Widget anchor, PlaylistInfo pl, double x = -1, double y = -1) {
            Gtk.Box box;
            var pop = TrackRow.make_popover (anchor, out box, x, y);
            var b_play = TrackRow.make_menu_btn (tr ("立即播放", "Play Now"), false, "mz-play-symbolic");
            b_play.clicked.connect (() => {
                pop.popdown ();
                var pl_key = "local:" + pl.id;
                if (controller.active_playlist_key == pl_key && controller.user_store.queue.length > 0) { controller.toggle_play (); return; }
                if (pl.items.length > 0) { controller.play_list (UserStore.sort_tracks (pl.items, controller.user_store.sort), 0); controller.active_playlist_key = pl_key; controller.active_queue_title = pl.name; }
                else show_toast (tr ("歌单还是空的", "Playlist is empty"), false);
            });
            box.append (b_play);
            bool has_dl = false, has_syncable = false;
            for (int i = 0; i < pl.items.length; i++) {
                if (pl.items[i].is_downloadable ()) has_dl = true;
                if (pl.items[i].kind != "radio" && pl.items[i].kind != "podcast") has_syncable = true;
            }
            if (controller.library_enabled && has_dl) {
                var b_dl = TrackRow.make_menu_btn (tr ("下载歌单", "Download Playlist"), false, "mz-download-symbolic");
                b_dl.clicked.connect (() => { pop.popdown (); start_batch_download (pl.items, tr ("歌单/", "Playlists/") + pl.name); });
                box.append (b_dl);
            }
            if (has_syncable) append_push_menu_items (box, pop, pl.name, pl.items, "");
            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var b_ren = TrackRow.make_menu_btn (tr ("重新命名", "Rename"), false, "mz-edit-symbolic");
            b_ren.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_rename (this, controller, pl); });
            var b_del = TrackRow.make_menu_btn (tr ("删除歌单", "Delete"), true, "mz-trash-symbolic");
            b_del.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_delete (this, controller, pl); });
            box.append (b_ren); box.append (b_del);
            pop.popup ();
        }

        private void trigger_play_or_fallback () {
            if (controller.current_track () != null) {
                controller.toggle_play ();
                return;
            }
            if (active_tab == "podcast") {
                podcast_page.play_current_or_first ();
                return;
            }
            var list = current_tab_playable_tracks ();
            if (list.length > 0) {
                if (list[0].kind == "radio") {
                    var single = new GenericArray<TrackItem> ();
                    single.add (list[0]);
                    controller.play_list (single, 0);
                } else {
                    controller.play_list (list, 0);
                }
            } else if (active_tab == "mine" && mine_page.is_podcast_mode () && controller.user_store.podcast_subs.length > 0) {
                podcast_page.open_feed (controller.user_store.podcast_subs[0], false);
            } else if (active_tab == "mine" && mine_page.is_podcast_mode () && controller.user_store.podcast_fav_episodes.length > 0) {
                controller.play_list (controller.user_store.podcast_fav_episodes, 0);
            } else {
                show_toast (tr ("暂无可播放内容", "Nothing to play"), false);
            }
        }

        private GenericArray<TrackItem> current_tab_playable_tracks () {
            if (active_tab == "online") return discover_page.get_current_tracks ();
            if (active_tab == "library") return library_page.current_tracks ();
            if (active_tab == "podcast") return podcast_page.current_tracks ();
            if (active_tab == "radio") return radio_page.current_tracks ();
            if (active_tab == "mine") return mine_page.current_tracks ();
            return new GenericArray<TrackItem> ();
        }

        private void confirm_clear_data (Gtk.Window? host = null) {
            var dlg = new Gtk.AlertDialog ("%s", tr ("清除数据", "Clear Data")) { detail = tr ("「清空数据」仅清空本机收藏、历史、歌单、进度与设置；「彻底清理」将删除所有应用数据、账号凭据、自定义音源与缓存并退出（不影响本地曲库文件）。此操作不可撤销。", "\"Clear Data\" resets local favorites, history, playlists, progress, and settings. \"Wipe All\" removes all app data, accounts, sources, and caches and quits (local music files are kept). This cannot be undone."), buttons = { tr ("取消", "Cancel"), tr ("清空数据", "Clear Data"), tr ("彻底清理", "Wipe All") }, cancel_button = 0, default_button = 0, modal = true };
            dlg.choose.begin (host ?? this, null, (obj, res) => {
                int idx = 0; try { idx = dlg.choose.end (res); } catch (Error e) { return; }
                if (idx == 2) {
                    EmbeddedService.shared ().close ();
                    try { Process.spawn_sync (null, { "rm", "-rf", "--", Path.get_dirname (ConfigStore.data_file_path ()), Path.build_filename (Environment.get_user_cache_dir (), "muziko") }, null, SpawnFlags.SEARCH_PATH, null); } catch (Error e) {}
                    Posix._exit (0);
                } else if (idx == 1) {
                    controller.clear_queue (); controller.user_store.clear_all (); ThemeManager.shared ().apply (controller.user_store.theme); controller.reload_settings (); controller.personal_updated (); show_toast (tr ("已清除本机数据", "Local data cleared"), false);
                }
            });
        }

        private void choose_library_directory (Gtk.Window? host = null, owned ModalActionCallback? on_done = null) {
            PortalDialogs.select_music_directory (host ?? this, (dir_path) => {
                controller.config.local_music_dir = dir_path;
                ConfigStore.save (controller.config);
                try {
                    EmbeddedService.shared ().open (dir_path);
                    show_toast (tr (@"已切换音乐目录：$dir_path", @"Music folder changed: $dir_path"), false);
                    library_page.refresh (true);
                    if (on_done != null) on_done ();
                } catch (ServiceError e) {
                    show_toast (e.message.length > 0 ? e.message : tr ("切换目录失败", "Failed to change folder"), true);
                }
            });
        }

        private void open_now_playing_dialog (string target_pane = "cover") {
            int w = get_width (); if (w <= 0) w = default_width;
            int h = get_height (); if (h <= 0) h = default_height;
            now_playing_sheet.set_layout_width (w, h);
            now_playing_sheet.open_sheet (target_pane);
        }

        private void open_member_dialog (Gtk.Window? host = null) {
            if (!summary.has_vip_sources ()) return;
            var dlg = new MemberDialog (host ?? this, controller, summary);
            dlg.vips_updated.connect ((list) => {
                if (list != null) {
                    int cnt = 0;
                    for (int i = 0; i < list.length; i++) {
                        if (list[i].logged_in && list[i].token_state != "invalid") cnt++;
                    }
                    logged_vip_count = cnt;
                    controller.update_vips (list);
                    if (active_tab == "online") discover_page.refresh ();
                } else {
                    refresh_vip_count ();
                }
            });
            dlg.present ();
        }

        private void sync_update_dot () {
            if (update_dot_brand != null) update_dot_brand.visible = available_update != null && available_update.is_actionable (controller.user_store);
        }
        private void schedule_silent_update_check () {
            if (!controller.user_store.auto_check_update) return;
            int64 last = ConfigStore.last_update_check_at (); if (last > 0 && GLib.get_real_time () / 1000000 - last < 604800) return;
            if (silent_update_timer_id > 0) Source.remove (silent_update_timer_id);
            silent_update_timer_id = Timeout.add_seconds (8, () => {
                silent_update_timer_id = 0; if (!alive || !controller.user_store.auto_check_update) return Source.REMOVE;
                new Thread<void> ("muziko-update-silent", () => {
                    try {
                        var info = new MuzikoClient ().check_update (false);
                        Idle.add (() => {
                            if (!alive) return Source.REMOVE;
                            ConfigStore.set_last_update_check_at (GLib.get_real_time () / 1000000); available_update = info; sync_update_dot ();
                            if (active_about_dialog != null && !active_about_dialog.is_closed) active_about_dialog.set_update_info (info);
                            return Source.REMOVE;
                        });
                    } catch (ServiceError e) {}
                });
                return Source.REMOVE;
            });
        }

        private void open_about_dialog () {
            var dlg = new AboutDialog (this, controller, summary, available_update); active_about_dialog = dlg;
            dlg.close_request.connect (() => { if (active_about_dialog == dlg) active_about_dialog = null; return false; });
            dlg.remote_changed.connect (() => bootstrap_service ());
            dlg.choose_directory_requested.connect (() => choose_library_directory (dlg, () => dlg.refresh_remote_rows ()));
            dlg.vip_requested.connect (() => open_member_dialog (dlg));
            dlg.transfer_requested.connect ((k) => open_transfer_dialog (k, dlg));
            dlg.clear_data_requested.connect (() => confirm_clear_data (dlg));
            dlg.sources_requested.connect ((ed) => open_sources_dialog (ed, dlg));
            dlg.update_state_changed.connect ((info) => { available_update = info; sync_update_dot (); });
            dlg.present ();
        }

        private SourcesResult? cur_sources = null;
        private delegate void SourceOpFunc (string? toggle, string? del, string? move);
        private delegate void SourcePreviewFunc (string raw, bool exit_after, bool copy_after);

        private static string source_row_group (string id) {
            if (id.contains (".")) return "";
            int idx = id.index_of (":");
            return idx < 0 ? "_tab" : id.substring (0, idx);
        }

        private void render_sources_rows (Gtk.Box rows_box, Gtk.ScrolledWindow rows_sc, Gtk.Widget tv_wrap, Gtk.Button btn_tab_sw, Gtk.Button btn_tab_ed, bool edit_mode, SourceOpFunc on_op) {
            rows_sc.visible = !edit_mode; tv_wrap.visible = edit_mode;
            if (edit_mode) { btn_tab_ed.add_css_class ("active"); btn_tab_sw.remove_css_class ("active"); }
            else { btn_tab_sw.add_css_class ("active"); btn_tab_ed.remove_css_class ("active"); }
            if (cur_sources == null || edit_mode) return;
            double prev_v = rows_sc.vadjustment.value;
            TrackRow.clear_box (rows_box);
            var rows = cur_sources.rows;
            var grp_first = new HashTable<string, int> (str_hash, str_equal);
            var grp_last = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < rows.length; i++) {
                var g = source_row_group (rows[i].id);
                if (g.length > 0) {
                    if (!grp_first.contains (g)) grp_first.insert (g, i);
                    grp_last.insert (g, i);
                }
            }
            for (int i = 0; i < rows.length; i++) {
                var r = rows[i];
                var id = r.id;
                var g = source_row_group (id);
                int level = id.contains (".") ? 2 : (id.contains (":") ? 1 : 0);
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4) { valign = Gtk.Align.CENTER };
                var cb = new Gtk.CheckButton () { active = r.on, valign = Gtk.Align.CENTER };
                cb.toggled.connect (() => {
                    if (cb.active != r.on) on_op (id, null, null);
                });
                var lbl = new Gtk.Label (r.label) { hexpand = true, xalign = 0.0f, ellipsize = Pango.EllipsizeMode.END };
                if (level == 0) lbl.add_css_class ("mz-section-title");
                else if (level == 2) lbl.add_css_class ("mz-muted");
                var lbl_click = new Gtk.GestureClick ();
                lbl_click.released.connect (() => on_op (id, null, null));
                lbl.add_controller (lbl_click);
                row.append (cb);
                row.append (lbl);
                if (g.length > 0) {
                    var b_up = new Gtk.Button.with_label ("↑") { sensitive = i > grp_first.lookup (g), tooltip_text = tr ("上移", "Move Up"), valign = Gtk.Align.CENTER };
                    b_up.add_css_class ("mz-btn-soft"); b_up.add_css_class ("mz-btn-sm");
                    b_up.clicked.connect (() => on_op (null, null, id + ":up"));
                    var b_dn = new Gtk.Button.with_label ("↓") { sensitive = i < grp_last.lookup (g), tooltip_text = tr ("下移", "Move Down"), valign = Gtk.Align.CENTER };
                    b_dn.add_css_class ("mz-btn-soft"); b_dn.add_css_class ("mz-btn-sm");
                    b_dn.clicked.connect (() => on_op (null, null, id + ":down"));
                    row.append (b_up);
                    row.append (b_dn);
                }
                var b_del = new Gtk.Button.with_label ("✕") { sensitive = id != "library", tooltip_text = tr ("删除", "Delete"), valign = Gtk.Align.CENTER };
                b_del.add_css_class ("mz-btn-soft"); b_del.add_css_class ("mz-btn-sm");
                b_del.clicked.connect (() => on_op (null, id, null));
                row.append (b_del);
                rows_box.append (row);
            }
            Idle.add (() => { rows_sc.vadjustment.value = prev_v; return Source.REMOVE; });
        }

        private void open_sources_dialog (bool initial_edit, Gtk.Window? host = null) {
            cur_sources = null;
            bool edit_mode = initial_edit;
            bool loading = true;
            bool busy = false;
            bool saving = false;
            bool dlg_alive = true;
            var parent_win = host ?? this;
            var win = new Gtk.Window () { transient_for = parent_win, modal = true, title = tr ("动态音源", "Sources") };
            prepare_modal_window (win, parent_win, 500, -1, true);
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var hdr = new ModalHeader (tr ("动态音源", "Sources"));
            var seg = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2) { halign = Gtk.Align.CENTER };
            seg.add_css_class ("mz-modal-seg");
            var btn_tab_sw = new Gtk.Button.with_label (tr ("开关", "Switches")) { sensitive = false };
            btn_tab_sw.add_css_class ("mz-chip");
            var btn_tab_ed = new Gtk.Button.with_label (tr ("编辑", "Edit")) { sensitive = false };
            btn_tab_ed.add_css_class ("mz-chip");
            if (edit_mode) btn_tab_ed.add_css_class ("active"); else btn_tab_sw.add_css_class ("active");
            seg.append (btn_tab_sw); seg.append (btn_tab_ed);
            hdr.set_center_widget (seg);
            win.set_titlebar (hdr);
            win.close_request.connect (() => saving);
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 10) { vexpand = true, margin_top = 6, margin_bottom = 16, margin_start = 20, margin_end = 20 };
            var rows_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) { margin_end = 8 };
            var loading_lbl = new Gtk.Label (tr ("正在加载音源配置…", "Loading source config…"));
            loading_lbl.add_css_class ("mz-muted");
            loading_lbl.margin_top = 24;
            rows_box.append (loading_lbl);
            var rows_sc = new Gtk.ScrolledWindow () { vexpand = true, hscrollbar_policy = Gtk.PolicyType.NEVER, overlay_scrolling = false, child = rows_box, visible = !edit_mode };
            var tv = new Gtk.TextView () { monospace = true, wrap_mode = Gtk.WrapMode.NONE, sensitive = false };
            var tv_sc = new Gtk.ScrolledWindow () { vexpand = true, child = tv };
            var tv_ph = new Gtk.Label (tr ("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / config URL")) {
                xalign = 0.0f, halign = Gtk.Align.START, valign = Gtk.Align.START, can_target = false
            };
            tv_ph.add_css_class ("mz-cookie-placeholder");
            var tv_ov = new Gtk.Overlay () { vexpand = true, visible = edit_mode };
            tv_ov.child = tv_sc;
            tv_ov.add_overlay (tv_ph);
            tv.buffer.changed.connect (() => { tv_ph.visible = tv.buffer.text.length == 0; });
            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var btn_cp = new Gtk.Button.with_label (tr ("天书", "Tianshu")) { sensitive = false }; btn_cp.add_css_class ("mz-btn-soft");
            var btn_reset = new Gtk.Button.with_label (tr ("默认", "Default")) { sensitive = false }; btn_reset.add_css_class ("mz-btn-soft");
            var sp = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true };
            var btn_save = new Gtk.Button.with_label (tr ("保存", "Save")) { sensitive = false }; btn_save.add_css_class ("mz-btn-primary");
            bar.append (btn_cp); bar.append (btn_reset); bar.append (sp); bar.append (btn_save);
            root.append (rows_sc); root.append (tv_ov); root.append (bar);
            outer.append (root);
            ModalActionCallback? sync_actions = null;
            SourceOpFunc? run_op = null;
            SourcePreviewFunc? sync_edit = null;
            win.close_request.connect (() => {
                if (saving) return true;
                dlg_alive = false;
                run_op = null;
                sync_actions = null;
                sync_edit = null;
                return false;
            });
            win.child = wrap_dialog_with_toast (win, outer, controller, 10, false);
            var kc = new Gtk.EventControllerKey ();
            kc.key_pressed.connect ((k) => { if (k == Gdk.Key.Escape && !saving) { win.close (); return true; } return false; });
            ((Gtk.Widget) win).add_controller (kc);

            sync_actions = () => {
                bool ready = !loading && !busy && !saving && cur_sources != null;
                btn_cp.sensitive = ready;
                btn_reset.sensitive = ready;
                btn_tab_sw.sensitive = ready;
                btn_tab_ed.sensitive = ready;
                btn_save.sensitive = ready;
                rows_box.sensitive = ready;
                tv.sensitive = ready;
            };

            run_op = (toggle, del, move) => {
                if (loading || busy || saving || cur_sources == null) return;
                busy = true;
                if (sync_actions != null) sync_actions ();
                var raw = cur_sources.json.length > 0 ? cur_sources.json : "{}";
                new Thread<void> ("muziko-sources-op", () => {
                    try {
                        var res = new MuzikoClient ().manage_sources (raw, toggle, del, move, false, true);
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            cur_sources = res;
                            tv.buffer.text = res.json;
                            if (sync_actions != null) sync_actions ();
                            if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, edit_mode, run_op);
                            return Source.REMOVE;
                        });
                    } catch (Error e) {
                        var err = e.message;
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            if (sync_actions != null) sync_actions ();
                            if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, edit_mode, run_op);
                            controller.toast_requested (err.length > 0 ? err : tr ("操作失败", "Operation failed"), true);
                            return Source.REMOVE;
                        });
                    }
                });
            };

            sync_edit = (raw, exit_after, copy_after) => {
                var payload = raw.strip ().length == 0 ? "{}" : raw;
                busy = true;
                if (sync_actions != null) sync_actions ();
                new Thread<void> ("muziko-sources-sync", () => {
                    try {
                        var res = new MuzikoClient ().manage_sources (payload, null, null, null, false, true);
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            cur_sources = res;
                            tv.buffer.text = res.json;
                            if (exit_after) edit_mode = false;
                            if (sync_actions != null) sync_actions ();
                            if (exit_after && run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, false, run_op);
                            if (copy_after) {
                                get_clipboard ().set_text (res.tianshu.length > 0 ? res.tianshu : "{}");
                                controller.toast_requested (tr ("已复制", "Copied"), false);
                            }
                            return Source.REMOVE;
                        });
                    } catch (Error e) {
                        var err = e.message;
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            if (sync_actions != null) sync_actions ();
                            controller.toast_requested (err.length > 0 ? err : tr ("解析失败", "Parse failed"), true);
                            return Source.REMOVE;
                        });
                    }
                });
            };
            btn_tab_ed.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null || edit_mode) return;
                edit_mode = true;
                tv.buffer.text = cur_sources.json;
                if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, true, run_op);
            });
            btn_tab_sw.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null || !edit_mode) return;
                var raw = tv.buffer.text;
                if (raw == cur_sources.json) {
                    edit_mode = false;
                    if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, false, run_op);
                    return;
                }
                if (sync_edit != null) sync_edit (raw, true, false);
            });
            btn_cp.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null) return;
                if (edit_mode && tv.buffer.text != cur_sources.json) { if (sync_edit != null) sync_edit (tv.buffer.text, false, true); return; }
                get_clipboard ().set_text (cur_sources.tianshu.length > 0 ? cur_sources.tianshu : "{}");
                controller.toast_requested (tr ("已复制", "Copied"), false);
            });
            btn_reset.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null) return;
                busy = true;
                if (sync_actions != null) sync_actions ();
                new Thread<void> ("muziko-sources-default", () => {
                    try {
                        var res = new MuzikoClient ().manage_sources (null, null, null, null, true, true);
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            cur_sources = res;
                            tv.buffer.text = res.json;
                            if (sync_actions != null) sync_actions ();
                            if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, edit_mode, run_op);
                            return Source.REMOVE;
                        });
                    } catch (Error e) {
                        var err = e.message;
                        Idle.add (() => {
                            busy = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            if (sync_actions != null) sync_actions ();
                            controller.toast_requested (err.length > 0 ? err : tr ("加载默认失败", "Failed to load defaults"), true);
                            return Source.REMOVE;
                        });
                    }
                });
            });
            btn_save.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null) return;
                saving = true;
                if (sync_actions != null) sync_actions ();
                var raw = edit_mode ? tv.buffer.text : cur_sources.json;
                if (raw.strip ().length == 0) raw = "{}";
                new Thread<void> ("muziko-sources-save", () => {
                    try {
                        var res = new MuzikoClient ().manage_sources (raw);
                        Idle.add (() => {
                            saving = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            cur_sources = res;
                            win.close ();
                            if (res.health != null) apply_loaded_summary (res.health, false);
                            if (res.health == null || res.health.message.length == 0) controller.toast_requested (tr ("音源配置已更新", "Sources updated"), false);
                            return Source.REMOVE;
                        });
                    } catch (Error e) {
                        var err = e.message;
                        Idle.add (() => {
                            saving = false;
                            if (!dlg_alive || !alive) return Source.REMOVE;
                            if (sync_actions != null) sync_actions ();
                            controller.toast_requested (err.length > 0 ? err : tr ("保存失败", "Failed to save"), true);
                            return Source.REMOVE;
                        });
                    }
                });
            });
            win.present ();
            new Thread<void> ("muziko-sources-load", () => {
                try {
                    var res = new MuzikoClient ().manage_sources ();
                    Idle.add (() => {
                        loading = false;
                        if (!dlg_alive || !alive) return Source.REMOVE;
                        cur_sources = res;
                        tv.buffer.text = res.json;
                        if (sync_actions != null) sync_actions ();
                        if (run_op != null) render_sources_rows (rows_box, rows_sc, tv_ov, btn_tab_sw, btn_tab_ed, edit_mode, run_op);
                        if (edit_mode && tv.buffer.text.length > 0) win.set_focus (btn_save);
                        return Source.REMOVE;
                    });
                } catch (Error e) {
                    var err = e.message;
                    Idle.add (() => {
                        loading = false;
                        if (!dlg_alive || !alive) return Source.REMOVE;
                        win.close ();
                        controller.toast_requested (err.length > 0 ? err : tr ("加载失败", "Failed to load"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void apply_transfer_imported (string imp_kind, ServiceSummary? h, GenericArray<VIPStatus>? vips) {
            if (imp_kind == "user") {
                controller.stop ();
                controller.user_store.reload_from_core ();
                ThemeManager.shared ().apply (controller.user_store.theme);
                controller.reload_settings ();
                switch_tab (controller.user_store.active_tab);
                controller.personal_updated ();
                controller.queue_updated ();
                show_toast (tr ("已导入用户数据", "User data imported"), false);
            } else if (imp_kind == "vip") {
                if (vips != null) controller.update_vips (vips);
                refresh_vip_count ();
                mine_page.invalidate_cloud_cache ();
                if (active_tab == "online") discover_page.refresh ();
                show_toast (tr ("已导入平台账号", "Accounts imported"), false);
            } else if (imp_kind == "sources") {
                if (h != null) {
                    boot_gen++;
                    end_boot_connect ();
                    apply_loaded_summary (h, false);
                } else bootstrap_service ();
                if (h == null || h.message.length == 0) controller.toast_requested (tr ("已更新动态音源", "Sources updated"), false);
            }
        }

        public void handle_scheme_uri (string uri, bool probe = false) {
            new Thread<void> ("muziko-scheme-imp", () => {
                try {
                    var res = client.transfer_import ("", uri, probe);
                    Idle.add (() => {
                        if (alive && res.kind.length > 0) {
                            if (probe) mine_page.clear_filter ();
                            apply_transfer_imported (res.kind, res.health, res.vips);
                        }
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var msg = e.message;
                    Idle.add (() => { if (alive) show_toast (msg, true); return Source.REMOVE; });
                }
            });
        }

        private void open_transfer_dialog (string kind, Gtk.Window? host = null) {
            var dlg = new TransferDialog (host ?? this, controller, kind);
            dlg.imported.connect ((imp_kind, h, vips) => apply_transfer_imported (imp_kind, h, vips));
            dlg.present ();
        }

        private void start_batch_download (GenericArray<TrackItem> raw_list, string dir = "") {
            var targets = new GenericArray<TrackItem> ();
            for (int i = 0; i < raw_list.length; i++) {
                if (raw_list[i].is_downloadable ()) targets.add (raw_list[i].copy ());
            }
            if (targets.length == 0) {
                controller.toast_requested (tr ("没有可下载的在线曲目", "No downloadable tracks"), false);
                return;
            }
            if (dl_running) {
                controller.toast_requested (tr ("已有下载任务进行中，请稍候", "A download task is already running"), false);
                return;
            }
            if (dl_checking) return;
            dl_checking = true;
            new Thread<void> ("muziko-dl-check", () => {
                var exists = client.check_downloaded (targets, dir);
                var pending = new GenericArray<TrackItem> ();
                int skipped = 0;
                for (int i = 0; i < targets.length; i++) {
                    if (i < exists.length && exists[i]) skipped++; else pending.add (targets[i]);
                }
                Idle.add (() => {
                    dl_checking = false;
                    if (!alive || dl_running) return Source.REMOVE;
                    if (pending.length == 0) {
                        controller.toast_requested (skipped == 1 ? tr ("该曲目已存在", "Track already exists") : tr (@"全部 $skipped 首曲目已存在", @"All $skipped tracks already exist"), false);
                        return Source.REMOVE;
                    }
                    if (pending.length > 1) confirm_batch_download (pending, skipped, dir);
                    else run_batch_download (pending, dir);
                    return Source.REMOVE;
                });
            });
        }

        private void confirm_batch_download (GenericArray<TrackItem> targets, int skipped = 0, string dir = "") {
            var msg = skipped > 0
                ? tr (@"即将下载 $(targets.length) 首在线曲目（已跳过 $skipped 首已存在），是否继续？", @"Download $(targets.length) tracks ($skipped existing skipped)?")
                : tr (@"即将下载 $(targets.length) 首在线曲目到本地曲库，是否继续？", @"Download $(targets.length) tracks to your local library?");
            PlaylistDialog.show_confirm (this, tr ("确认批量下载", "Confirm Batch Download"), msg, tr ("开始下载", "Download"), () => run_batch_download (targets, dir));
        }

        private void run_batch_download (GenericArray<TrackItem> targets, string dir = "") {
            int seq = AtomicInt.add (ref dl_seq, 1) + 1;
            dl_running = true;
            sync_slow_bar ();
            var quality = controller.config.audio_quality;

            new Thread<void> ("muziko-download", () => {
                int ok_cnt = 0;
                int skip_cnt = 0;
                int fail_cnt = 0;
                int total = (int) targets.length;
                for (int i = 0; i < total; i++) {
                    if (AtomicInt.get (ref dl_seq) != seq) break;
                    var t = targets[i];
                    int idx = i + 1;
                    double pct = double.max (0.06, (double) i / total);
                    Idle.add (() => {
                        if (!alive || AtomicInt.get (ref dl_seq) != seq) return Source.REMOVE;
                        dl_lbl.label = tr (@"下载中 $idx/$total", @"Downloading $idx/$total");
                        dl_prog.fraction = pct;
                        dl_bar.tooltip_text = t.title;
                        return Source.REMOVE;
                    });
                    try {
                        if (client.download_track (t, quality, dir)) ok_cnt++; else skip_cnt++;
                    } catch (ServiceError e) {
                        if (AtomicInt.get (ref dl_seq) == seq) fail_cnt++;
                    }
                }
                Idle.add (() => {
                    if (!alive) return Source.REMOVE;
                    if (AtomicInt.get (ref dl_seq) == seq) {
                        dl_running = false;
                        dl_prog.fraction = 0.06;
                        dl_bar.tooltip_text = null;
                        sync_slow_bar ();
                        if (ok_cnt + skip_cnt + fail_cnt > 0) {
                            var sb = new StringBuilder ();
                            int count_parts = 0;
                            if (ok_cnt > 0) { sb.append (tr (@"成功 $ok_cnt 首", @"$ok_cnt succeeded")); count_parts++; }
                            if (skip_cnt > 0) { if (sb.len > 0) sb.append (tr ("，", ", ")); sb.append (tr (@"已存在 $skip_cnt 首", @"$skip_cnt skipped")); count_parts++; }
                            if (fail_cnt > 0) { if (sb.len > 0) sb.append (tr ("，", ", ")); sb.append (tr (@"失败 $fail_cnt 首", @"$fail_cnt failed")); count_parts++; }
                            string msg = (count_parts == 1 && skip_cnt == 1) ? tr ("该曲目已存在", "Track already exists") : tr (@"下载完成：$(sb.str)", @"Download finished: $(sb.str)");
                            controller.toast_requested (msg, fail_cnt > 0);
                        }
                    }
                    if (ok_cnt > 0) library_page.refresh (true);
                    return Source.REMOVE;
                });
            });
        }

        private void confirm_delete_local_track (TrackItem track) {
            if (!controller.library_enabled) return;
            var f = track.local_file ();
            if (f.length == 0) return;
            var title = track.title;
            var key = track.canonical_key ();
            PlaylistDialog.show_confirm (this, tr ("删除曲目", "Delete Track"), tr (@"确定永久删除「$title」？此操作不可撤销。", @"Permanently delete \"$title\"? This cannot be undone."), tr ("删除", "Delete"), () => {
                new Thread<void> ("muziko-del", () => {
                    try {
                        client.delete_local_track (f);
                        Idle.add (() => {
                            if (!alive) return Source.REMOVE;
                            var q = controller.user_store.queue;
                            for (int i = 0; i < q.length; i++) {
                                if (q[i].canonical_key () == key) { controller.remove_from_queue (i); break; }
                            }
                            show_toast (tr (@"已删除：$title", @"Deleted: $title"), false);
                            library_page.refresh (true);
                            return Source.REMOVE;
                        });
                    } catch (ServiceError e) {
                        var err = e.message;
                        Idle.add (() => { if (alive) show_toast (err.length > 0 ? err : tr ("删除失败", "Failed to delete"), true); return Source.REMOVE; });
                    }
                });
            }, true);
        }

        private void show_toast (string msg, bool is_error, bool persist = false) {
            if (msg.length == 0 || DialogToastHost.has_active_host ()) return;
            bool dismissible = persist && !exporting;
            toast_lbl.label = dismissible ? @"$msg  ×" : msg;
            if (is_error) toast_lbl.add_css_class ("error");
            else toast_lbl.remove_css_class ("error");
            toast_lbl.can_target = dismissible;
            toast_lbl.visible = true;
            sync_slow_bar ();

            if (toast_timer_id > 0) { Source.remove (toast_timer_id); toast_timer_id = 0; }
            if (persist) return;
            uint dur = (is_error || msg.char_count () >= 20) ? 3500 : 2000;
            toast_timer_id = Timeout.add (dur, () => {
                toast_timer_id = 0;
                if (!alive) return Source.REMOVE;
                toast_lbl.visible = false;
                sync_slow_bar ();
                return Source.REMOVE;
            });
        }
    }
}

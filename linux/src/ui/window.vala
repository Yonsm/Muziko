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
        private int64 launched_unix;

        private Gtk.Box header_box;
        private Gtk.Label lbl_slogan;
        private Gtk.Box header_actions;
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
        private bool alive = true;
        private GenericArray<string> visible_tabs = new GenericArray<string> ();

        public MainWindow (Gtk.Application app, PlaybackController ctrl, int64 launched_at) {
            Object (
                application: app,
                title: "众乐乐",
                default_width: 1080,
                default_height: 760
            );
            this.controller = ctrl;
            this.client = new MuzikoClient ();
            this.launched_unix = launched_at;
            add_css_class ("muziko-window");

            var overlay = new Gtk.Overlay ();
            var main_vbox = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            header_box = build_header ();


            page_stack = new Gtk.Stack ();
            page_stack.transition_type = Gtk.StackTransitionType.NONE;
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
            page_overlay.add_overlay (boot_progress);
            slow_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6) { halign = Gtk.Align.CENTER, valign = Gtk.Align.START, margin_top = 8, visible = false };
            slow_bar.add_css_class ("mz-dock");
            var slow_lbl = new Gtk.Label ("网络较慢"); slow_lbl.add_css_class ("mz-row-sub");
            var btn_slow_cancel = new Gtk.Button.with_label ("取消"); btn_slow_cancel.add_css_class ("mz-btn-soft");
            btn_slow_cancel.clicked.connect (() => { if (active_tab == "online") discover_page.cancel_loading (); else if (active_tab == "podcast") podcast_page.cancel_loading (); else if (active_tab == "radio") radio_page.cancel_loading (); });
            slow_bar.append (slow_lbl); slow_bar.append (btn_slow_cancel);
            page_overlay.add_overlay (slow_bar);
            dl_bar = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { halign = Gtk.Align.CENTER, valign = Gtk.Align.START, margin_top = 8, visible = false, overflow = Gtk.Overflow.HIDDEN };
            dl_bar.add_css_class ("mz-dock");
            var dl_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            dl_lbl = new Gtk.Label ("下载中…") { width_chars = 10, xalign = 0.0f };
            var btn_dl_cancel = new Gtk.Button.with_label ("取消");
            btn_dl_cancel.add_css_class ("mz-btn-danger");
            btn_dl_cancel.clicked.connect (() => {
                if (!dl_running) return;
                AtomicInt.add (ref dl_seq, 1);
                dl_running = false;
                dl_prog.fraction = 0.06;
                dl_bar.tooltip_text = null;
                sync_slow_bar ();
                show_toast ("已取消下载", false);
                client.cancel_downloads ();
            });
            dl_row.append (dl_lbl);
            dl_row.append (btn_dl_cancel);
            dl_prog = new Gtk.ProgressBar () { fraction = 0.06, hexpand = true };
            dl_prog.add_css_class ("mz-scan-bar");
            dl_bar.append (dl_row);
            dl_bar.append (dl_prog);
            page_overlay.add_overlay (dl_bar);
            main_vbox.append (page_overlay);

            dock = new FloatingDock (ctrl);
            dock.tab_selected.connect (switch_tab);
            dock.open_now_playing.connect ((q) => open_now_playing_dialog (q));
            dock.play_current_requested.connect (trigger_play_or_fallback);
            main_vbox.append (dock);

            overlay.child = main_vbox;

            now_playing_sheet = new NowPlayingDialog (ctrl);
            now_playing_sheet.add_to_playlist_requested.connect ((t) => {
                PlaylistDialog.show_add_track (this, controller, t);
            });
            now_playing_sheet.download_tracks_requested.connect (start_batch_download);
            now_playing_sheet.delete_local_requested.connect (confirm_delete_local_track);
            controller.download_tracks_requested.connect (start_batch_download);
            controller.delete_local_requested.connect (confirm_delete_local_track);
            overlay.add_overlay (now_playing_sheet);

            // 顶部居中 Toast
            toast_lbl = new Gtk.Label ("");
            toast_lbl.add_css_class ("mz-toast");
            toast_lbl.halign = Gtk.Align.CENTER;
            toast_lbl.valign = Gtk.Align.START;
            toast_lbl.margin_top = 14;
            toast_lbl.can_target = false;
            toast_lbl.visible = false;
            overlay.add_overlay (toast_lbl);



            child = overlay;

            wire_signals ();
            setup_shortcuts ();
            setup_responsive_layout ();

            var initial_tab = ctrl.user_store.active_tab.length > 0 ? ctrl.user_store.active_tab : "library";
            switch_tab (initial_tab);
            bootstrap_service ();
        }

        private Gtk.Box build_header () {
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            header.add_css_class ("mz-header");

            var brand_btn = new Gtk.Button ();
            brand_btn.add_css_class ("mz-brand-btn");
            brand_btn.tooltip_text = "关于与主题设置";

            var brand_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            var mark_wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            mark_wrap.add_css_class ("mz-brand-mark");
            mark_wrap.append (new BrandMark (24));

            var title = new Gtk.Label ("众乐乐");
            title.add_css_class ("mz-brand-title");

            lbl_slogan = new Gtk.Label ("独乐乐 · 不如众乐乐");
            lbl_slogan.add_css_class ("mz-brand-sub");
            lbl_slogan.ellipsize = Pango.EllipsizeMode.END;

            brand_box.append (mark_wrap);
            brand_box.append (title);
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

            header_actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            header_actions.valign = Gtk.Align.CENTER;
            header.append (header_actions);

            return header;
        }

        private Gtk.ScrolledWindow wrap_scroll (Gtk.Widget page) {
            page.margin_top = 8;
            page.margin_bottom = 16;
            page.margin_start = 24;
            page.margin_end = 24;
            var sw = new Gtk.ScrolledWindow ();
            sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
            sw.vexpand = true;
            sw.hexpand = true;
            sw.child = page;
            sw.vadjustment.value_changed.connect (() => {
                var adj = sw.vadjustment;
                if (adj.upper <= adj.page_size + 40.0 || adj.value + adj.page_size < adj.upper - 360.0) return;
                if (page == discover_page) discover_page.try_load_more ();
                else if (page == library_page) library_page.try_load_more ();
            });
            return sw;
        }

        private void wire_signals () {
            controller.toast_requested.connect (show_toast);
            controller.raise_requested.connect (() => present ());
            controller.quit_requested.connect (() => {
                if (application != null) application.quit ();
            });
            controller.open_now_playing_requested.connect (() => open_now_playing_dialog (false));

            discover_page.download_tracks_requested.connect (start_batch_download);
            discover_page.list_actions_changed.connect ((has_t, has_dl) => {
                if (active_tab == "online") rebuild_header_actions ();
            });

            library_page.library_count_changed.connect ((cnt) => {
                if (active_tab == "library") rebuild_header_actions ();
            });
            library_page.choose_directory_requested.connect (choose_library_directory);
            library_page.sources_reloaded.connect ((sum) => {
                var prev = summary;
                string target_tab = "";
                for (int i = 0; i < sum.sources.length && target_tab.length == 0; i++) {
                    var tab = sum.sources[i];
                    var added = tab == "online" ? first_new_id (sum.online_sources, prev.online_sources)
                        : tab == "podcast" ? first_new_id (sum.podcast_sources, prev.podcast_sources)
                        : tab == "radio" ? first_new_id (sum.radio_sources, prev.radio_sources) : "";
                    if (added.length == 0) continue;
                    if (tab == "online") controller.user_store.online_source = added;
                    else if (tab == "podcast") controller.user_store.podcast_source = added;
                    else controller.user_store.radio_source = added;
                    controller.user_store.save ();
                    target_tab = tab;
                }
                apply_loaded_summary (sum, false);
                show_toast ("音源配置已更新", false);
                if (target_tab.length > 0) switch_tab (target_tab);
            });

            library_page.loading_changed.connect ((on) => set_tab_loading ("library", on));
            discover_page.loading_changed.connect ((on) => set_tab_loading ("online", on));
            podcast_page.loading_changed.connect ((on) => set_tab_loading ("podcast", on));
            radio_page.loading_changed.connect ((on) => set_tab_loading ("radio", on));
            podcast_page.list_actions_changed.connect ((has_t) => {
                if (active_tab == "podcast") rebuild_header_actions ();
            });

            radio_page.list_actions_changed.connect ((has_t) => {
                if (active_tab == "radio") rebuild_header_actions ();
            });

            mine_page.download_tracks_requested.connect (start_batch_download);
            mine_page.open_podcast_requested.connect ((feed) => podcast_page.open_feed (feed, true));
            mine_page.playlist_context_requested.connect ((pl, anchor) => show_playlist_menu (anchor, pl));
            podcast_page.open_queue_requested.connect (() => open_now_playing (true));
            mine_page.list_actions_changed.connect ((has_t, has_dl) => {
                if (active_tab == "mine") rebuild_header_actions ();
            });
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
                    if (keyval == Gdk.Key.i || keyval == Gdk.Key.I) { var cur = controller.current_track (); if (cur != null) TrackRow.show_track_info_dialog (this, cur.copy (), controller); return true; }
                    if (keyval >= Gdk.Key.@1 && keyval <= Gdk.Key.@5) { uint idx = keyval - Gdk.Key.@1; if (idx < visible_tabs.length) { if (now_playing_sheet.is_open ()) now_playing_sheet.close_sheet (); switch_tab (visible_tabs[idx]); return true; } }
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
                        if (now_playing_sheet.is_open () && !now_playing_sheet.is_queue_open ()) now_playing_sheet.close_sheet ();
                        else open_now_playing_dialog (false, true);
                        return true;
                    case Gdk.Key.q: case Gdk.Key.Q:
                        if (now_playing_sheet.is_queue_open ()) now_playing_sheet.close_sheet ();
                        else open_now_playing_dialog (true);
                        return true;
                    case Gdk.Key.slash: return focus_active_search ();
                    default: return false;
                }
            });
            ((Gtk.Widget) this).add_controller (key_ctrl);
        }

        private int last_layout_width = -1;

        private void setup_responsive_layout () {
            notify["default-width"].connect (sync_responsive);
            notify["maximized"].connect (() => {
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
                alive = false;
                end_boot_connect ();
                if (toast_timer_id > 0) { Source.remove (toast_timer_id); toast_timer_id = 0; }
                if (boot_pulse_timer_id > 0) { Source.remove (boot_pulse_timer_id); boot_pulse_timer_id = 0; }
                if (tab_bar_timer_id > 0) { Source.remove (tab_bar_timer_id); tab_bar_timer_id = 0; }
                if (tab_slow_id > 0) { Source.remove (tab_slow_id); tab_slow_id = 0; }
                return false;
            });
        }

        private void sync_responsive () {
            int w = get_width ();
            if (w <= 0) {
                var surf = get_surface ();
                if (surf != null) w = surf.get_width ();
            }
            if (w <= 0) w = default_width;
            int h = get_height ();
            if (h <= 0) h = default_height;
            now_playing_sheet.set_layout_width (w, h);
            if (w == last_layout_width) return;
            last_layout_width = w;
            lbl_slogan.visible = w >= 800;
            dock.set_layout_width (w);

            int cols = w >= 1200 ? 3 : (w >= 720 ? 2 : 1);
            discover_page.set_column_count (cols);
            library_page.set_column_count (cols);
            podcast_page.set_column_count (cols);
            radio_page.set_column_count (cols);
            mine_page.set_column_count (cols);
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
                    if (logged_vip_count != cnt) {
                        logged_vip_count = cnt;
                        if (active_tab == "online") rebuild_header_actions ();
                    }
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
                            show_toast (@"无法连接远程服务：$(sum.remote_error)", true);
                            rebuild_header_actions ();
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
                        show_toast (summary.is_remote () ? @"无法连接远程服务：$err" : @"初始化失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private static string first_new_id (GenericArray<string> cur, GenericArray<string> old) {
            for (int i = 0; i < cur.length; i++) {
                bool found = false;
                for (int j = 0; j < old.length; j++) if (old[j] == cur[i]) { found = true; break; }
                if (!found) return cur[i];
            }
            return "";
        }

        private void apply_loaded_summary (ServiceSummary sum, bool refresh_lib) {
            summary = sum;
            controller.library_enabled = sum.can_write_library ();
            bool has_online = sum.has_source_tab ("online") && sum.online_sources.length > 0;
            bool has_pod = sum.has_source_tab ("podcast");
            bool has_rad = sum.has_source_tab ("radio");

            var ordered = new GenericArray<string> ();
            ordered.add ("library");
            for (int i = 0; i < sum.sources.length; i++) {
                var s = sum.sources[i];
                if ((s == "online" && has_online) || (s == "radio" && has_rad) || (s == "podcast" && has_pod)) {
                    bool dup = false;
                    for (int j = 0; j < ordered.length; j++) if (ordered[j] == s) { dup = true; break; }
                    if (!dup) ordered.add (s);
                }
            }
            ordered.add ("mine");
            visible_tabs = ordered;
            dock.set_visible_tabs (ordered);

            if (has_online) discover_page.load_summary (sum);
            podcast_page.set_summary (sum);
            radio_page.set_summary (sum);
            mine_page.set_enabled_modules (has_pod, has_rad);
            library_page.set_remote_mode (sum.is_remote ());
            if (refresh_lib) {
                if (sum.library_scanning) library_page.sync_scan_bar (true);
                library_page.refresh (true);
            }
            bool cur_visible = false;
            for (int i = 0; i < ordered.length; i++) if (ordered[i] == active_tab) { cur_visible = true; break; }
            if (!cur_visible) {
                switch_tab ("library");
            }
            refresh_vip_count ();
            rebuild_header_actions ();
        }

        private void switch_tab (string tab_id) {
            bool same_tab = active_tab == tab_id;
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
            var sw = page_stack.get_visible_child () as Gtk.ScrolledWindow;
            var page_box = sw != null ? sw.child as Gtk.Box : null;
            if (page_box != null && header_box.parent != page_box) {
                var prev_parent = header_box.parent as Gtk.Box;
                if (prev_parent != null) prev_parent.remove (header_box);
                page_box.prepend (header_box);
            }
            dock.set_active_tab (tab_id);

            if (tab_id == "online") discover_page.ensure_loaded ();
            else if (tab_id == "library" && dl_running) library_page.refresh (true);
            else if (tab_id == "podcast") podcast_page.ensure_loaded ();
            else if (tab_id == "radio") radio_page.ensure_loaded ();
            else if (tab_id == "mine") mine_page.activate ();

            sync_active_tab_loading ();
            rebuild_header_actions ();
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
                    mine_page.refresh ();
                    break;
            }
        }

        private void set_tab_loading (string tab, bool on) {
            tab_loading.insert (tab, on);
            if (tab == active_tab) sync_active_tab_loading ();
        }

        private void sync_slow_bar () {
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

        private void rebuild_header_actions () {
            Gtk.Widget? child = header_actions.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                header_actions.remove (child);
                child = next;
            }

            if (active_tab == "online") {
                if (controller.library_enabled && discover_page.has_downloadable ()) {
                    var btn_dl = new Gtk.Button.with_label ("下载");
                    btn_dl.add_css_class ("mz-btn-soft");
                    btn_dl.clicked.connect (() => start_batch_download (discover_page.get_current_tracks ()));
                    header_actions.append (btn_dl);
                }

                if (summary.has_vip_sources ()) {
                    var btn_vip = new Gtk.Button.with_label ("会员");
                    btn_vip.add_css_class ("mz-btn-soft");
                    if (logged_vip_count > 0) btn_vip.add_css_class ("has-vip");
                    btn_vip.tooltip_text = logged_vip_count > 0 ? @"会员已登录 $logged_vip_count" : "会员与音质";
                    btn_vip.clicked.connect (open_member_dialog);
                    header_actions.append (btn_vip);
                }
            } else if (active_tab == "mine") {
                if (controller.library_enabled && mine_page.supports_download () && mine_page.has_downloadable ()) {
                    var btn_dl = new Gtk.Button.with_label ("下载");
                    btn_dl.add_css_class ("mz-btn-soft");
                    btn_dl.clicked.connect (() => start_batch_download (mine_page.current_tracks ()));
                    header_actions.append (btn_dl);
                }

                var btn_pl = new Gtk.Button.with_label ("歌单");
                btn_pl.add_css_class ("mz-btn-soft");
                btn_pl.clicked.connect (() => {
                    var pl = mine_page.active_playlist ();
                    if (pl == null) PlaylistDialog.show_create (this, controller, (pl_id) => mine_page.select_playlist (pl_id));
                    else show_playlist_menu (btn_pl, pl);
                });
                header_actions.append (btn_pl);

                var btn_settings = new Gtk.Button.with_label ("设置");
                btn_settings.add_css_class ("mz-btn-soft");
                btn_settings.clicked.connect (open_about_dialog);
                header_actions.append (btn_settings);
            }
        }

        private void show_playlist_menu (Gtk.Widget anchor, PlaylistInfo pl) {
            var pop = new Gtk.Popover ();
            pop.set_parent (anchor);
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            box.margin_top = 6; box.margin_bottom = 6; box.margin_start = 6; box.margin_end = 6;
            var b_new = TrackRow.make_menu_btn ("新建歌单", false, "mz-playlist-add-symbolic");
            b_new.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_create (this, controller, (pl_id) => mine_page.select_playlist (pl_id)); });
            var b_ren = TrackRow.make_menu_btn ("重新命名", false, "document-edit-symbolic");
            b_ren.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_rename (this, controller, pl); });
            box.append (b_new); box.append (b_ren);
            var pls = controller.user_store.playlists;
            int idx = -1;
            for (int i = 0; i < pls.length; i++) if (pls[i].id == pl.id) { idx = i; break; }
            if (pls.length > 1 && idx >= 0) {
                box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                if (idx > 0) { var b = TrackRow.make_menu_btn ("向前移动", false, "go-previous-symbolic"); b.clicked.connect (() => { pop.popdown (); if (pop.get_parent () != null) pop.unparent (); if (controller.user_store.move_playlist (pl.id, idx - 1)) controller.personal_updated (); }); box.append (b); }
                if (idx < pls.length - 1) { var b = TrackRow.make_menu_btn ("向后移动", false, "go-next-symbolic"); b.clicked.connect (() => { pop.popdown (); if (pop.get_parent () != null) pop.unparent (); if (controller.user_store.move_playlist (pl.id, idx + 1)) controller.personal_updated (); }); box.append (b); }
                if (pls.length >= 5 && idx > 1) { var b = TrackRow.make_menu_btn ("移到最前", false, "go-first-symbolic"); b.clicked.connect (() => { pop.popdown (); if (pop.get_parent () != null) pop.unparent (); if (controller.user_store.move_playlist (pl.id, 0)) controller.personal_updated (); }); box.append (b); }
            }
            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var b_del = TrackRow.make_menu_btn ("删除歌单", true, "mz-trash-symbolic");
            b_del.clicked.connect (() => { pop.popdown (); PlaylistDialog.show_delete (this, controller, pl); });
            box.append (b_del);
            pop.child = box;
            pop.closed.connect (() => { if (pop.get_parent () != null) pop.unparent (); });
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
                show_toast ("暂无可播放内容", false);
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

        private void confirm_clear_data () {
            var dlg = new Gtk.Window ();
            dlg.transient_for = this;
            dlg.modal = true;
            dlg.title = "清除数据";
            clamp_dialog_size (dlg, this, 380);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var lbl = new Gtk.Label ("将清除本机的收藏、历史、歌单、进度、队列与设置，且无法恢复。继续？");
            lbl.wrap = true;
            lbl.xalign = 0.0f;
            box.append (lbl);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("清空");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.clicked.connect (() => {
                controller.clear_queue ();
                controller.user_store.clear_all ();
                ThemeManager.shared ().apply (controller.user_store.theme);
                controller.reload_settings ();
                controller.personal_updated ();
                show_toast ("已清除本机数据", false);
                dlg.close ();
            });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
        }

        private void choose_library_directory () {
            PortalDialogs.select_music_directory (this, (dir_path) => {
                controller.config.local_music_dir = dir_path;
                ConfigStore.save (controller.config);
                try {
                    EmbeddedService.shared ().open (dir_path);
                    show_toast (@"已切换音乐目录：$dir_path", false);
                    rebuild_header_actions ();
                    library_page.refresh (true);
                } catch (ServiceError e) {
                    show_toast (@"切换目录失败：$(e.message)", true);
                }
            });
        }

        private void open_now_playing_dialog (bool show_queue, bool show_lyrics = false) {
            int w = get_width (); if (w <= 0) w = default_width;
            int h = get_height (); if (h <= 0) h = default_height;
            now_playing_sheet.set_layout_width (w, h);
            now_playing_sheet.open_sheet (show_queue, show_lyrics);
        }

        private void open_member_dialog () {
            if (!summary.has_vip_sources ()) return;
            var dlg = new MemberDialog (this, controller, summary);
            dlg.vips_updated.connect ((list) => {
                if (list != null) {
                    int cnt = 0;
                    for (int i = 0; i < list.length; i++) {
                        if (list[i].logged_in && list[i].token_state != "invalid") cnt++;
                    }
                    logged_vip_count = cnt;
                    controller.update_vips (list);
                    if (active_tab == "online") {
                        rebuild_header_actions ();
                        discover_page.refresh ();
                    }
                } else {
                    refresh_vip_count ();
                }
            });
            dlg.present ();
        }

        private void open_about_dialog () {
            var dlg = new AboutDialog (
                this,
                controller,
                summary,
                library_page.total_tracks,
                podcast_page.feed_count,
                radio_page.radio_count,
                launched_unix
            );
            dlg.remote_changed.connect (() => bootstrap_service ());
            dlg.choose_directory_requested.connect (choose_library_directory);
            dlg.export_data_requested.connect (() => {
                PortalDialogs.choose_export_path (this, "muziko.json", (path) => {
                    try {
                        controller.user_store.export_to_file (path);
                        show_toast ("已导出数据", false);
                    } catch (Error e) {
                        show_toast (@"导出失败：$(e.message)", true);
                    }
                });
            });
            dlg.import_data_requested.connect (confirm_import_data);
            dlg.clear_data_requested.connect (confirm_clear_data);
            dlg.present ();
        }

        private void confirm_import_data () {
            var dlg = new Gtk.Window ();
            dlg.transient_for = this;
            dlg.modal = true;
            dlg.title = "导入数据";
            clamp_dialog_size (dlg, this, 380);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var lbl = new Gtk.Label ("导入将覆盖本机当前的收藏、历史、歌单、进度、订阅与播放设置（不影响会员凭据）。是否继续？");
            lbl.wrap = true;
            lbl.xalign = 0.0f;
            box.append (lbl);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("选择文件");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.clicked.connect (() => {
                dlg.close ();
                PortalDialogs.choose_import_path (this, (path) => {
                    controller.stop ();
                    try {
                        var msg = controller.user_store.import_from_file (path);
                        ThemeManager.shared ().apply (controller.user_store.theme);
                        controller.reload_settings ();
                        switch_tab (controller.user_store.active_tab);
                        controller.personal_updated ();
                        controller.queue_updated ();
                        show_toast (msg, false);
                    } catch (Error e) {
                        show_toast (@"导入失败：$(e.message)", true);
                    }
                });
            });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
        }

        private void start_batch_download (GenericArray<TrackItem> raw_list) {
            var targets = new GenericArray<TrackItem> ();
            for (int i = 0; i < raw_list.length; i++) {
                if (raw_list[i].is_downloadable ()) targets.add (raw_list[i].copy ());
            }
            if (targets.length == 0) {
                show_toast ("没有可下载的在线曲目", false);
                return;
            }
            if (dl_running) {
                show_toast ("已有下载任务进行中，请稍候", false);
                return;
            }
            if (dl_checking) return;
            dl_checking = true;
            new Thread<void> ("muziko-dl-check", () => {
                var exists = client.check_downloaded (targets);
                var pending = new GenericArray<TrackItem> ();
                int skipped = 0;
                for (int i = 0; i < targets.length; i++) {
                    if (i < exists.length && exists[i]) skipped++; else pending.add (targets[i]);
                }
                Idle.add (() => {
                    dl_checking = false;
                    if (!alive || dl_running) return Source.REMOVE;
                    if (pending.length == 0) {
                        show_toast (skipped == 1 ? "该曲目已存在" : @"全部 $skipped 首曲目已存在", false);
                        return Source.REMOVE;
                    }
                    if (pending.length > 1) confirm_batch_download (pending, skipped);
                    else run_batch_download (pending);
                    return Source.REMOVE;
                });
            });
        }

        private void confirm_batch_download (GenericArray<TrackItem> targets, int skipped = 0) {
            var dlg = new Gtk.Window ();
            dlg.transient_for = this;
            dlg.modal = true;
            dlg.title = "确认批量下载";
            clamp_dialog_size (dlg, this, 380);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var msg = skipped > 0
                ? @"即将下载 $(targets.length) 首在线曲目（已跳过 $skipped 首已存在），是否继续？"
                : @"即将下载 $(targets.length) 首在线曲目到本地曲库，是否继续？";
            var lbl = new Gtk.Label (msg);
            lbl.wrap = true;
            lbl.xalign = 0.0f;
            box.append (lbl);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("开始下载");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.clicked.connect (() => {
                dlg.close ();
                run_batch_download (targets);
            });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
        }

        private void run_batch_download (GenericArray<TrackItem> targets) {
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
                        dl_lbl.label = @"下载中 $idx/$total";
                        dl_prog.fraction = pct;
                        dl_bar.tooltip_text = t.title;
                        return Source.REMOVE;
                    });
                    try {
                        if (client.download_track (t, quality)) ok_cnt++; else skip_cnt++;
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
                            if (ok_cnt > 0) { sb.append (@"成功 $ok_cnt 首"); count_parts++; }
                            if (skip_cnt > 0) { if (sb.len > 0) sb.append ("，"); sb.append (@"已存在 $skip_cnt 首"); count_parts++; }
                            if (fail_cnt > 0) { if (sb.len > 0) sb.append ("，"); sb.append (@"失败 $fail_cnt 首"); count_parts++; }
                            string msg = (count_parts == 1 && skip_cnt == 1) ? "该曲目已存在" : @"下载完成：$(sb.str)";
                            show_toast (msg, fail_cnt > 0);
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
            var dlg = new Gtk.Window () {
                transient_for = this, modal = true, title = "删除曲目"
            };
            clamp_dialog_size (dlg, this, 360);
            dlg.add_css_class ("muziko-window");
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14) { margin_top = 20, margin_bottom = 20, margin_start = 22, margin_end = 22 };
            var lbl = new Gtk.Label (@"确定永久删除「$(track.title)」？此操作不可撤销。") { wrap = true, xalign = 0.0f };
            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { halign = Gtk.Align.END };
            var btn_c = new Gtk.Button.with_label ("取消"); btn_c.add_css_class ("mz-btn-soft"); btn_c.clicked.connect (() => dlg.close ());
            var btn_d = new Gtk.Button.with_label ("删除"); btn_d.add_css_class ("mz-btn-soft"); btn_d.add_css_class ("mz-btn-danger");
            btn_d.clicked.connect (() => {
                dlg.close ();
                var title = track.title;
                var key = track.canonical_key ();
                new Thread<void> ("muziko-del", () => {
                    try {
                        client.delete_local_track (f);
                        Idle.add (() => {
                            if (!alive) return Source.REMOVE;
                            var q = controller.user_store.queue;
                            for (int i = 0; i < q.length; i++) {
                                if (q[i].canonical_key () == key) { controller.remove_from_queue (i); break; }
                            }
                            show_toast (@"已删除：$title", false);
                            library_page.refresh (true);
                            return Source.REMOVE;
                        });
                    } catch (ServiceError e) {
                        var err = e.message;
                        Idle.add (() => { if (alive) show_toast (@"删除失败：$err", true); return Source.REMOVE; });
                    }
                });
            });
            btns.append (btn_c); btns.append (btn_d); box.append (lbl); box.append (btns);
            dlg.child = box; dlg.present ();
        }

        private void show_toast (string msg, bool is_error) {
            if (msg.length == 0 || DialogToastHost.has_active_host ()) return;
            toast_lbl.label = msg;
            if (is_error) toast_lbl.add_css_class ("error");
            else toast_lbl.remove_css_class ("error");
            toast_lbl.visible = true;
            sync_slow_bar ();

            if (toast_timer_id > 0) Source.remove (toast_timer_id);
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

namespace Muziko {

    public class AboutDialog : Gtk.Window {
        public signal void remote_changed ();
        public signal void choose_directory_requested ();
        public signal void transfer_requested (string kind);
        public signal void vip_requested ();
        public signal void clear_data_requested ();
        public signal void sources_requested (bool edit);
        public signal void update_state_changed (UpdateInfo? info);
        public signal void update_ignored (string version);

        private PlaybackController controller;
        private MuzikoClient client = new MuzikoClient ();
        private ServiceSummary cur_summary;
        private Gtk.Label info_sec_lbl;
        private Gtk.Box info_card;
        private Gtk.Box dots_box;
        private Gtk.Box qual_bar;
        private Gtk.Box remote_slot;
        private Gtk.Button? btn_check_update = null;
        private UpdateInfo? cached_update = null;
        private bool update_checking = false;
        public bool is_closed { get; private set; default = false; }
        private uint about_seq = 0;

        public AboutDialog (
            Gtk.Window parent,
            PlaybackController ctrl,
            ServiceSummary summary,
            UpdateInfo? initial_update = null
        ) {
            Object (
                transient_for: parent,
                modal: true,
                title: tr ("偏好设置", "Settings")
            );
            prepare_modal_window (this, parent, 600);
            this.controller = ctrl;
            this.cached_update = initial_update;

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (tr ("偏好设置", "Settings"), () => close ()));

            var inner = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            inner.margin_top = 8;
            inner.margin_bottom = 22;
            inner.margin_start = 22;
            inner.margin_end = 22;

            cur_summary = summary;
            bool ro = summary.read_only;

            var settings_sec_lbl = new Gtk.Label (tr ("应用设置", "Settings"));
            settings_sec_lbl.xalign = 0.0f;
            settings_sec_lbl.add_css_class ("mz-muted");
            inner.append (settings_sec_lbl);

            var settings_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            settings_card.add_css_class ("mz-card");
            settings_card.add_css_class ("mz-settings-card");

            var theme_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var theme_lbl = new Gtk.Label (tr ("界面主题", "Theme"));
            theme_lbl.xalign = 0.0f;
            theme_lbl.hexpand = true;
            theme_lbl.add_css_class ("mz-row-sub");
            dots_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            dots_box.valign = Gtk.Align.CENTER;
            dots_box.add_css_class ("mz-theme-dots");
            render_theme_dots ();
            theme_row.append (theme_lbl);
            theme_row.append (dots_box);
            settings_card.append (theme_row);

            var qual_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var qual_lbl = new Gtk.Label (tr ("播放音质", "Audio Quality")); qual_lbl.xalign = 0.0f; qual_lbl.hexpand = true; qual_lbl.add_css_class ("mz-row-sub");
            qual_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2); qual_bar.add_css_class ("mz-seg-box");
            render_quality_bar (); qual_row.append (qual_lbl); qual_row.append (qual_bar);
            settings_card.append (qual_row);

            var src_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var src_lbl = new Gtk.Label (tr ("动态音源", "Sources")); src_lbl.xalign = 0.0f; src_lbl.hexpand = true; src_lbl.add_css_class ("mz-row-sub");
            var btn_src_mgr = make_setting_btn (tr ("管理", "Manage"), "mz-sliders-symbolic"); btn_src_mgr.sensitive = !ro;
            btn_src_mgr.clicked.connect (() => { sources_requested (false); });
            var btn_src_tf = make_setting_btn (tr ("迁移", "Transfer"), "mz-qrcode-symbolic"); btn_src_tf.sensitive = !ro;
            btn_src_tf.clicked.connect (() => { transfer_requested ("sources"); });
            src_row.append (src_lbl); src_row.append (btn_src_mgr); src_row.append (btn_src_tf);
            settings_card.append (src_row);

            if (summary.has_vip_sources ()) {
                var vip_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                var vip_lbl = new Gtk.Label (tr ("平台账号", "Accounts")); vip_lbl.xalign = 0.0f; vip_lbl.hexpand = true; vip_lbl.add_css_class ("mz-row-sub");
                var btn_vip_mgr = make_setting_btn (ro ? tr ("查看", "View") : tr ("管理", "Manage"), "mz-user-symbolic");
                btn_vip_mgr.clicked.connect (() => { vip_requested (); });
                var btn_vip_tf = make_setting_btn (tr ("迁移", "Transfer"), "mz-qrcode-symbolic"); btn_vip_tf.sensitive = !ro;
                btn_vip_tf.clicked.connect (() => { transfer_requested ("vip"); });
                vip_row.append (vip_lbl); vip_row.append (btn_vip_mgr); vip_row.append (btn_vip_tf);
                settings_card.append (vip_row);
            }

            var data_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var data_lbl = new Gtk.Label (tr ("用户数据", "User Data"));
            data_lbl.xalign = 0.0f;
            data_lbl.hexpand = true;
            data_lbl.add_css_class ("mz-row-sub");
            var btn_clear = make_setting_btn (tr ("清除", "Clear"), "mz-trash-symbolic", true);
            btn_clear.clicked.connect (() => { clear_data_requested (); });
            var btn_data_tf = make_setting_btn (tr ("迁移", "Transfer"), "mz-qrcode-symbolic");
            btn_data_tf.clicked.connect (() => { transfer_requested ("user"); });
            data_row.append (data_lbl); data_row.append (btn_clear); data_row.append (btn_data_tf);
            settings_card.append (data_row);

            remote_slot = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            settings_card.append (remote_slot);
            render_remote_rows ();

            var auto_upd_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            auto_upd_row.valign = Gtk.Align.CENTER;
            var auto_upd_lbl = new Gtk.Label (tr ("启动时自动检查更新", "Check for Updates on Startup"));
            auto_upd_lbl.xalign = 0.0f;
            auto_upd_lbl.hexpand = true;
            auto_upd_lbl.add_css_class ("mz-row-sub");
            var auto_upd_sw = new Gtk.Switch ();
            auto_upd_sw.add_css_class ("mz-switch");
            auto_upd_sw.valign = Gtk.Align.CENTER;
            auto_upd_sw.active = controller.user_store.auto_check_update;
            auto_upd_sw.notify["active"].connect (() => {
                bool next = auto_upd_sw.active;
                if (controller.user_store.auto_check_update != next) {
                    controller.user_store.set_auto_check_update (next);
                }
            });
            auto_upd_row.append (auto_upd_lbl);
            auto_upd_row.append (auto_upd_sw);
            settings_card.append (auto_upd_row);

            inner.append (settings_card);

            info_sec_lbl = new Gtk.Label (tr ("应用信息", "App Info"));
            info_sec_lbl.xalign = 0.0f;
            info_sec_lbl.add_css_class ("mz-muted");
            info_sec_lbl.visible = false;
            inner.append (info_sec_lbl);

            info_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            info_card.add_css_class ("mz-card");
            info_card.visible = false;
            inner.append (info_card);

            var key_sec_lbl = new Gtk.Label (tr ("快捷按键", "Shortcuts"));
            key_sec_lbl.xalign = 0.0f;
            key_sec_lbl.add_css_class ("mz-muted");
            inner.append (key_sec_lbl);

            var key_card = new Gtk.Grid () { column_homogeneous = true, column_spacing = 18, row_spacing = 6 };
            key_card.add_css_class ("mz-card");
            string[,] keys = {
                { tr ("播放 / 暂停", "Play / Pause"), "Space" }, { tr ("上首 / 下首", "Prev / Next"), "← / →" },
                { tr ("快退 / 快进", "Seek"), "Shift+←/→" }, { tr ("音量 / 静音", "Volume / Mute"), "Ctrl+↑↓ / M" },
                { tr ("歌词 / 队列", "Lyrics / Queue"), "L / Q" }, { tr ("收藏 / 曲目信息", "Favorite / Info"), "F / I" },
                { tr ("切页 / 搜索", "Tabs / Search"), "Ctrl+1–5 / /" }, { tr ("设置 / 返回", "Settings / Back"), "Ctrl+, / Esc" }
            };
            for (int i = 0; i < keys.length[0]; i++) {
                var cell = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
                add_kv (cell, keys[i, 0], keys[i, 1]);
                key_card.attach (cell, i % 2, i / 2, 1, 1);
            }
            inner.append (key_card);

            int ph = (parent != null && parent.get_height () > 0) ? parent.get_height () : 780;
            var scroll = new Gtk.ScrolledWindow () {
                hscrollbar_policy = Gtk.PolicyType.NEVER,
                propagate_natural_height = true,
                max_content_height = int.max (360, ph - 64)
            };
            scroll.child = inner;
            outer.append (scroll);
            child = wrap_dialog_with_toast (this, outer, ctrl, 12);

            close_request.connect (() => {
                is_closed = true;
                return false;
            });
            load_about ();
        }

        private void render_theme_dots () {
            Gtk.Widget? c = dots_box.get_first_child ();
            while (c != null) {
                var next = c.get_next_sibling ();
                dots_box.remove (c);
                c = next;
            }
            var cur = UserStore.normalize_theme (controller.user_store.theme);
            string cur_fam = (cur == "mint" || cur == "forest" || cur == "mint-auto") ? "green" : (cur == "paper" ? "paper" : "red");
            string cur_mode = (cur == "porcelain" || cur == "mint") ? "light" : ((cur == "obsidian" || cur == "forest") ? "dark" : "auto");
            bool neutral = cur_fam == "paper";
            string[,] fam_dots = { { "red", tr ("绯红", "Crimson") }, { "green", tr ("翠微", "Mint") }, { "paper", tr ("素笺", "Paper") } };
            for (int i = 0; i < 3; i++) {
                string f = fam_dots[i, 0];
                var dot = new Gtk.Button ();
                dot.halign = Gtk.Align.CENTER;
                dot.valign = Gtk.Align.CENTER;
                dot.set_size_request (18, 18);
                dot.add_css_class ("mz-t-dot");
                dot.add_css_class (@"mz-t-dot-$f");
                if (cur_fam == f) dot.add_css_class ("active");
                dot.tooltip_text = fam_dots[i, 1];
                dot.clicked.connect (() => apply_theme_choice (f, neutral ? "auto" : cur_mode));
                dots_box.append (dot);
            }
            var sep = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            sep.add_css_class ("mz-t-sep");
            sep.valign = Gtk.Align.CENTER;
            dots_box.append (sep);
            string[,] mode_dots = { { "light", tr ("浅色", "Light") }, { "dark", tr ("暗色", "Dark") }, { "auto", tr ("自动", "Auto") } };
            for (int i = 0; i < 3; i++) {
                string m = mode_dots[i, 0];
                var dot = new Gtk.Button ();
                dot.halign = Gtk.Align.CENTER;
                dot.valign = Gtk.Align.CENTER;
                dot.set_size_request (18, 18);
                dot.add_css_class ("mz-t-dot");
                dot.add_css_class (@"mz-t-dot-$m");
                if (!neutral && cur_mode == m) dot.add_css_class ("active");
                dot.sensitive = !neutral;
                dot.tooltip_text = mode_dots[i, 1];
                dot.clicked.connect (() => apply_theme_choice (cur_fam, m));
                dots_box.append (dot);
            }
        }

        private static Gtk.Button make_setting_btn (string label, string icon_name, bool danger = false) {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            box.halign = Gtk.Align.CENTER;
            box.valign = Gtk.Align.CENTER;
            var ico = new Gtk.Image.from_icon_name (icon_name);
            ico.pixel_size = 13;
            var lbl = new Gtk.Label (label);
            box.append (ico);
            box.append (lbl);
            var btn = new Gtk.Button ();
            btn.child = box;
            btn.valign = Gtk.Align.CENTER;
            btn.add_css_class ("mz-btn-soft");
            if (danger) btn.add_css_class ("mz-btn-danger");
            return btn;
        }

        private void apply_theme_choice (string f, string m) {
            string target = f == "paper" ? "paper" : (f == "green" ? (m == "light" ? "mint" : (m == "dark" ? "forest" : "mint-auto")) : (m == "light" ? "porcelain" : (m == "dark" ? "obsidian" : "auto")));
            ThemeManager.shared ().apply (target);
            controller.user_store.theme = target;
            controller.user_store.save ();
            controller.toast_requested (tr (@"主题：$(ThemeManager.label_for (target))", @"Theme: $(ThemeManager.label_for (target))"), false);
            render_theme_dots ();
        }

        private Gtk.Label add_kv (Gtk.Box parent, string label, string val) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var k = new Gtk.Label (label);
            k.xalign = 0.0f;
            k.hexpand = true;
            k.add_css_class ("mz-row-sub");
            row.append (k);

            var v = new Gtk.Label (val);
            v.selectable = true;
            v.add_css_class ("mz-stat-val");
            row.append (v);
            parent.append (row);
            return v;
        }

        private void add_link_kv (Gtk.Box parent, string label, string uri, string text) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var k = new Gtk.Label (label);
            k.xalign = 0.0f;
            k.hexpand = true;
            k.add_css_class ("mz-row-sub");
            row.append (k);
            var btn = new Gtk.Button.with_label (text);
            btn.add_css_class ("mz-link-btn");
            btn.valign = Gtk.Align.CENTER;
            string target_uri = uri;
            btn.clicked.connect (() => open_external_uri (this, target_uri));
            row.append (btn);
            parent.append (row);
        }

        public void refresh_remote_rows () {
            if (!is_closed) render_remote_rows ();
        }

        private void render_remote_rows () {
            Gtk.Widget? c = remote_slot.get_first_child ();
            while (c != null) { var next = c.get_next_sibling (); remote_slot.remove (c); c = next; }
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            bool is_rem = cur_summary.is_remote ();
            bool has_url = is_rem && cur_summary.remote_url.length > 0;
            var k = new Gtk.Label (tr ("核心服务", "Core Service")); k.xalign = 0.0f; k.hexpand = !has_url; k.add_css_class ("mz-row-sub");
            row.append (k);
            if (is_rem) {
                if (has_url) {
                    var copy_btn = new Gtk.Button ();
                    copy_btn.add_css_class ("flat");
                    copy_btn.tooltip_text = tr ("点击复制", "Click to copy");
                    var lbl = new Gtk.Label (cur_summary.remote_url);
                    lbl.xalign = 1.0f; lbl.ellipsize = Pango.EllipsizeMode.MIDDLE; lbl.add_css_class ("mz-accent");
                    copy_btn.hexpand = true; copy_btn.child = lbl;
                    string addr = cur_summary.remote_url;
                    copy_btn.clicked.connect (() => {
                        var disp = Gdk.Display.get_default ();
                        if (disp != null) disp.get_clipboard ().set_text (addr);
                        controller.toast_requested (tr ("已复制", "Copied"), false);
                    });
                    row.append (copy_btn);
                } else {
                    var addr_lbl = new Gtk.Label (tr ("远程服务", "Remote"));
                    addr_lbl.add_css_class ("mz-stat-val");
                    row.append (addr_lbl);
                }
                if (cur_summary.remote_error.length > 0) {
                    var err_lbl = new Gtk.Label (tr ("未连接", "Disconnected"));
                    err_lbl.add_css_class ("mz-btn-danger");
                    row.append (err_lbl);
                } else if (cur_summary.read_only) {
                    var user_lbl = new Gtk.Label (tr ("只读", "Read-only"));
                    user_lbl.add_css_class ("mz-row-sub");
                    row.append (user_lbl);
                }
            } else {
                var mode_lbl = new Gtk.Label (tr ("内置核心", "Built-in"));
                mode_lbl.add_css_class ("mz-stat-val");
                row.append (mode_lbl);
            }
            var btn_switch = make_setting_btn (tr ("切换", "Switch"), "mz-switch-symbolic");
            btn_switch.clicked.connect (open_switch_core_dialog);
            row.append (btn_switch);
            remote_slot.append (row);
            if (!is_rem) {
                var dir_path = ConfigStore.resolve_music_dir (controller.config.local_music_dir);
                var drow = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                var dk = new Gtk.Label (tr ("曲库目录", "Music Folder")); dk.xalign = 0.0f; dk.add_css_class ("mz-row-sub");
                var dv = new Gtk.Label (dir_path); dv.xalign = 1.0f; dv.hexpand = true; dv.ellipsize = Pango.EllipsizeMode.MIDDLE; dv.add_css_class ("mz-stat-val");
                var btn_dir = make_setting_btn (tr ("切换", "Change"), "mz-folder-symbolic");
                btn_dir.clicked.connect (() => { choose_directory_requested (); });
                drow.append (dk); drow.append (dv); drow.append (btn_dir);
                remote_slot.append (drow);
            } else {
                var prow = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                var pk = new Gtk.Label (tr ("服务代理", "Server Proxy")); pk.xalign = 0.0f; pk.hexpand = true; pk.add_css_class ("mz-row-sub");
                bool proxy_on = controller.user_store.force_proxy;
                var btn_proxy = new Gtk.Button.with_label (proxy_on ? tr ("开启", "On") : tr ("关闭", "Off"));
                btn_proxy.add_css_class ("mz-btn-soft"); if (proxy_on) btn_proxy.add_css_class ("active");
                btn_proxy.clicked.connect (() => {
                    bool next = !controller.user_store.force_proxy;
                    controller.user_store.force_proxy = next;
                    controller.user_store.save ();
                    controller.toast_requested (next ? tr ("已开启服务端代理", "Service proxy enabled") : tr ("已关闭服务端代理，恢复直连", "Service proxy disabled"), false);
                    render_remote_rows ();
                });
                prow.append (pk); prow.append (btn_proxy);
                remote_slot.append (prow);
            }
        }

        private void open_switch_core_dialog () {
            var dlg = new Gtk.Window () { transient_for = this, modal = true, title = tr ("切换核心服务", "Switch Core Service") };
            prepare_modal_window (dlg, this.transient_for ?? this, 460);
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            bool connecting = false;
            var header = new ModalHeader (tr ("切换核心服务", "Switch Core Service"), () => { if (!connecting) dlg.close (); });
            outer.append (header);
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { margin_top = 6, margin_bottom = 20, margin_start = 22, margin_end = 22 };
            var hint = new Gtk.Label (tr ("输入远程服务地址；留空切回内置核心", "Enter remote service URL, or leave blank for built-in core")) { xalign = 0.0f, wrap = true };
            hint.add_css_class ("mz-row-sub");
            var entry_wrap = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            entry_wrap.add_css_class ("mz-search-entry");
            var entry = new Gtk.Entry ();
            entry.add_css_class ("mz-search-input");
            entry.hexpand = true;
            entry.placeholder_text = "[http://]host:port[/token]";
            entry.text = cur_summary.remote_url;
            var btn_clear = new Gtk.Button.from_icon_name ("mz-close-symbolic");
            btn_clear.add_css_class ("mz-search-clear");
            btn_clear.valign = Gtk.Align.CENTER;
            btn_clear.tooltip_text = tr ("清空地址", "Clear URL");
            btn_clear.visible = entry.text.length > 0;
            btn_clear.clicked.connect (() => {
                if (connecting) return;
                entry.text = "";
                entry.grab_focus ();
            });
            entry_wrap.append (entry);
            entry_wrap.append (btn_clear);
            var status_lbl = new Gtk.Label ("") { xalign = 0.0f, wrap = true, lines = 2, ellipsize = Pango.EllipsizeMode.END, hexpand = true };
            status_lbl.valign = Gtk.Align.CENTER;
            status_lbl.add_css_class ("mz-row-sub");
            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var btn_c = new Gtk.Button.with_label (tr ("取消", "Cancel")); btn_c.add_css_class ("mz-btn-soft"); btn_c.valign = Gtk.Align.CENTER;
            var btn_ok = new Gtk.Button.with_label (entry.text.strip ().length == 0 ? tr ("使用内置", "Use Built-in") : tr ("连接远程", "Connect"));
            btn_ok.add_css_class ("mz-btn-primary"); btn_ok.valign = Gtk.Align.CENTER;
            uint delay_src = 0;
            dlg.close_request.connect (() => {
                if (connecting) return true;
                if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                return false;
            });
            var esc_ctrl = new Gtk.EventControllerKey ();
            esc_ctrl.key_pressed.connect ((kv, kc, st) => {
                if (kv == Gdk.Key.Escape) { if (!connecting) dlg.close (); return true; }
                return false;
            });
            ((Gtk.Widget) dlg).add_controller (esc_ctrl);
            btn_c.clicked.connect (() => { if (!connecting) dlg.close (); });
            entry.changed.connect (() => {
                btn_clear.visible = !connecting && entry.text.length > 0;
                if (!connecting) {
                    status_lbl.remove_css_class ("mz-btn-danger");
                    status_lbl.label = "";
                    status_lbl.tooltip_text = "";
                    btn_ok.label = entry.text.strip ().length == 0 ? tr ("使用内置", "Use Built-in") : tr ("连接远程", "Connect");
                }
            });
            TrackRow.MenuCallback do_submit = () => {
                if (connecting) return;
                var u = entry.text.strip ();
                var norm_u = u.length == 0 ? "" : ((u.contains ("://") ? u : "http://" + u).down ());
                while (norm_u.has_suffix ("/")) norm_u = norm_u.substring (0, norm_u.length - 1);
                var cur_u = cur_summary.is_remote () ? cur_summary.remote_url.strip ().down () : "";
                while (cur_u.has_suffix ("/")) cur_u = cur_u.substring (0, cur_u.length - 1);
                if (norm_u == cur_u) { dlg.close (); return; }
                connecting = true;
                entry.editable = false;
                btn_clear.visible = false;
                btn_c.sensitive = false;
                btn_ok.sensitive = false;
                header.set_back_sensitive (false);
                bool is_built_in = u.length == 0;
                btn_ok.label = is_built_in ? tr ("切换中…", "Switching…") : tr ("连接中…", "Connecting…");
                if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                delay_src = Timeout.add (150, () => {
                    delay_src = 0;
                    if (!connecting) return Source.REMOVE;
                    status_lbl.remove_css_class ("mz-btn-danger");
                    status_lbl.label = is_built_in ? tr ("正在切回内置核心…", "Switching to built-in core…") : tr ("正在检查连接…", "Checking connection…");
                    return Source.REMOVE;
                });
                new Thread<void> ("muziko-remote", () => {
                    ServiceSummary? sum = null;
                    string err_msg = "";
                    try {
                        client.set_remote (u);
                        sum = client.fetch_summary ();
                    } catch (ServiceError e) {
                        err_msg = e.message;
                    }
                    Idle.add (() => {
                        if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                        connecting = false;
                        entry.editable = true;
                        btn_clear.visible = entry.text.length > 0;
                        btn_c.sensitive = true;
                        btn_ok.sensitive = true;
                        header.set_back_sensitive (true);
                        btn_ok.label = entry.text.strip ().length == 0 ? tr ("使用内置", "Use Built-in") : tr ("连接远程", "Connect");
                        if (sum == null) {
                            status_lbl.add_css_class ("mz-btn-danger");
                            status_lbl.label = err_msg;
                            status_lbl.tooltip_text = err_msg;
                            entry.grab_focus ();
                            return Source.REMOVE;
                        }
                        dlg.close ();
                        if (is_closed) { remote_changed (); return Source.REMOVE; }
                        cur_summary = sum;
                        load_about ();
                        render_remote_rows ();
                        controller.toast_requested (cur_summary.is_remote () ? tr (@"已连接远程服务：$(cur_summary.remote_url)", @"Connected to remote: $(cur_summary.remote_url)") : tr ("已切回内置核心", "Switched to built-in core"), false);
                        remote_changed ();
                        return Source.REMOVE;
                    });
                });
            };
            btn_ok.clicked.connect (() => do_submit ());
            entry.activate.connect (() => do_submit ());
            btns.append (status_lbl); btns.append (btn_c); btns.append (btn_ok);
            box.append (hint); box.append (entry_wrap); box.append (btns);
            outer.append (box);
            dlg.child = outer; dlg.present ();
            if (entry.text.length == 0) entry.grab_focus ();
        }

        private void render_quality_bar () {
            TrackRow.clear_box (qual_bar);
            AudioQuality[] quals = { AudioQuality.STANDARD, AudioQuality.HIGH, AudioQuality.LOSSLESS };
            foreach (var q in quals) {
                var btn = new Gtk.Button.with_label (q.label ());
                btn.add_css_class ("mz-chip");
                if (controller.config.audio_quality == q) btn.add_css_class ("active");
                var target = q;
                btn.clicked.connect (() => {
                    controller.set_quality (target);
                    render_quality_bar ();
                });
                qual_bar.append (btn);
            }
        }

        public void set_update_info (UpdateInfo? info) {
            cached_update = info;
            if (!is_closed) sync_update_button ();
        }

        private bool has_displayable_update () {
            if (cached_update == null || !cached_update.has_update) return false;
            var lat = cached_update.normalized_latest_version ();
            if (lat.length == 0) return false;
            return !controller.user_store.is_update_version_ignored (lat);
        }

        private void sync_update_button () {
            if (btn_check_update == null) return;
            btn_check_update.remove_css_class ("mz-btn-soft");
            btn_check_update.remove_css_class ("mz-btn-sm");
            btn_check_update.remove_css_class ("mz-btn-update-found");

            if (update_checking) {
                btn_check_update.label = tr ("检查中…", "Checking…");
                btn_check_update.sensitive = false;
                btn_check_update.add_css_class ("mz-btn-soft");
                btn_check_update.add_css_class ("mz-btn-sm");
                return;
            }

            btn_check_update.sensitive = true;
            if (has_displayable_update () && cached_update != null) {
                var ver = cached_update.normalized_latest_version ();
                btn_check_update.label = tr (@"发现新版本 v$ver", @"New v$ver");
                btn_check_update.add_css_class ("mz-btn-update-found");
            } else {
                btn_check_update.label = tr ("检查更新", "Check Updates");
                btn_check_update.add_css_class ("mz-btn-soft");
                btn_check_update.add_css_class ("mz-btn-sm");
            }
        }

        private void open_update_dialog (UpdateInfo info) {
            var dlg = new UpdateDialog (this, controller, info);
            dlg.version_ignored.connect ((ver) => {
                if (!is_closed) sync_update_button ();
                update_ignored (ver);
            });
            dlg.present ();
        }

        private void on_check_update_clicked () {
            if (update_checking) return;
            if (has_displayable_update () && cached_update != null) {
                open_update_dialog (cached_update);
                return;
            }
            update_checking = true;
            sync_update_button ();
            new Thread<void> ("muziko-check-update", () => {
                UpdateInfo? res = null;
                string err_msg = "";
                try {
                    res = client.check_update (true);
                } catch (ServiceError e) {
                    err_msg = e.message;
                }
                Idle.add (() => {
                    update_checking = false;
                    if (res != null) {
                        ConfigStore.set_last_update_check_at (GLib.get_real_time () / 1000000);
                        cached_update = res;
                        update_state_changed (res);
                    }
                    if (is_closed) return Source.REMOVE;
                    sync_update_button ();
                    if (res == null) {
                        controller.toast_requested (
                            err_msg.length > 0 ? err_msg : tr ("检查更新失败", "Failed to check for updates"),
                            true
                        );
                        return Source.REMOVE;
                    }
                    if (res.has_update && res.normalized_latest_version ().length > 0) {
                        open_update_dialog (res);
                    } else {
                        controller.toast_requested (tr ("已是最新版本", "You're up to date"), false);
                    }
                    return Source.REMOVE;
                });
            });
        }

        private void add_version_kv (Gtk.Box parent, string label, string val) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            row.valign = Gtk.Align.CENTER;
            var k = new Gtk.Label (label);
            k.xalign = 0.0f;
            k.hexpand = true;
            k.add_css_class ("mz-row-sub");
            row.append (k);

            var v = new Gtk.Label (val);
            v.selectable = true;
            v.valign = Gtk.Align.CENTER;
            v.add_css_class ("mz-stat-val");
            row.append (v);

            btn_check_update = new Gtk.Button ();
            btn_check_update.valign = Gtk.Align.CENTER;
            btn_check_update.clicked.connect (on_check_update_clicked);
            row.append (btn_check_update);
            sync_update_button ();

            parent.append (row);
        }

        private void render_about_rows (Json.Object? obj) {
            TrackRow.clear_box (info_card);
            btn_check_update = null;
            bool rendered_version = false;
            if (obj != null && obj.has_member ("rows") && obj.get_member ("rows").get_node_type () == Json.NodeType.ARRAY) {
                var rows = obj.get_array_member ("rows");
                for (uint i = 0; i < rows.get_length (); i++) {
                    if (rows.get_element (i).get_node_type () != Json.NodeType.ARRAY) continue;
                    var r = rows.get_array_element (i);
                    if (r.get_length () < 2) continue;
                    string k = r.get_string_element (0) ?? "";
                    string v = r.get_string_element (1) ?? "";
                    string u = r.get_length () > 2 ? (r.get_string_element (2) ?? "") : "";
                    if (k.length == 0) continue;
                    if (!rendered_version && (k == "程序版本" || k == "Version")) {
                        add_version_kv (info_card, k, v);
                        rendered_version = true;
                    } else if (u.length > 0) {
                        add_link_kv (info_card, k, u, @"$v ↗");
                    } else {
                        add_kv (info_card, k, v);
                    }
                }
            }
            if (!rendered_version) {
                var ver = BuildInfo.version ();
                add_version_kv (info_card, tr ("程序版本", "Version"), ver.length > 0 ? ver : "—");
            }
            bool show = info_card.get_first_child () != null;
            info_sec_lbl.visible = show;
            info_card.visible = show;
        }

        private void load_about () {
            uint seq = ++about_seq;
            var lang = MuzikoClient.default_lang ();
            if (!cur_summary.is_remote ()) {
                Json.Object? obj = null;
                try {
                    var args = new Json.Object ();
                    args.set_string_member ("lang", lang);
                    obj = EmbeddedService.shared ().invoke ("about", args);
                } catch (ServiceError e) {}
                render_about_rows (obj);
                return;
            }
            render_about_rows (null);
            if (cur_summary.remote_error.length > 0) return;
            new Thread<void> ("muziko-about", () => {
                Json.Object? obj = null;
                try {
                    var args = new Json.Object ();
                    args.set_string_member ("lang", lang);
                    obj = EmbeddedService.shared ().invoke ("about", args);
                } catch (ServiceError e) {}
                Idle.add (() => { if (!is_closed && seq == about_seq) render_about_rows (obj); return Source.REMOVE; });
            });
        }
    }
}

namespace Muziko {

    public class ThemeManager : Object {
        public const string[] THEME_IDS = { "auto", "porcelain", "obsidian", "mint-auto", "mint", "forest", "paper" };

        private static ThemeManager? instance;
        private Gtk.CssProvider? provider = null;
        private bool system_prefer_dark = false;
        private string raw_theme_id = "auto";
        private DBusConnection? session_bus = null;
        private uint portal_sub_id = 0;
        public string current_id { get; private set; default = "porcelain"; }

        public signal void theme_changed (string theme_id);

        private ThemeManager () {
            var settings = Gtk.Settings.get_default ();
            system_prefer_dark = settings != null && settings.gtk_application_prefer_dark_theme;
            init_portal_color_scheme ();
        }

        private void init_portal_color_scheme () {
            try {
                session_bus = Bus.get_sync (BusType.SESSION);
                if (session_bus == null) return;
                // 查询 XDG Desktop Portal 当前系统深浅色（1 = 偏爱暗色，2 = 偏爱浅色）
                try {
                    var res = session_bus.call_sync (
                        "org.freedesktop.portal.Desktop",
                        "/org/freedesktop/portal/desktop",
                        "org.freedesktop.portal.Settings",
                        "Read",
                        new Variant ("(ss)", "org.freedesktop.appearance", "color-scheme"),
                        null,
                        DBusCallFlags.NONE,
                        800
                    );
                    uint32 scheme = 0;
                    if (extract_color_scheme (res, out scheme) && (scheme == 1 || scheme == 2)) {
                        system_prefer_dark = (scheme == 1);
                    }
                } catch (Error e) {}

                portal_sub_id = session_bus.signal_subscribe (
                    "org.freedesktop.portal.Desktop",
                    "org.freedesktop.portal.Settings",
                    "SettingChanged",
                    "/org/freedesktop/portal/desktop",
                    "org.freedesktop.appearance",
                    DBusSignalFlags.NONE,
                    (conn, sender, path, iface, sig, parameters) => {
                        if (parameters.n_children () < 3) return;
                        var key = parameters.get_child_value (1).get_string ();
                        if (key != "color-scheme") return;
                        uint32 scheme = 0;
                        if (extract_color_scheme (parameters.get_child_value (2), out scheme)) {
                            bool next_dark = (scheme == 1);
                            if (next_dark != system_prefer_dark) {
                                system_prefer_dark = next_dark;
                                if (raw_theme_id == "" || raw_theme_id == "auto" || raw_theme_id == "mint-auto") {
                                    Idle.add (() => {
                                        apply (raw_theme_id);
                                        return Source.REMOVE;
                                    });
                                }
                            }
                        }
                    }
                );
            } catch (Error e) {}
        }

        private static bool extract_color_scheme (Variant? v, out uint32 scheme) {
            scheme = 0;
            if (v == null) return false;
            Variant cur = v;
            // 剥离 (v) 元组或嵌套 variant 包装
            for (int depth = 0; depth < 4; depth++) {
                if (cur.is_of_type (VariantType.UINT32)) {
                    scheme = cur.get_uint32 ();
                    return true;
                }
                if (cur.is_of_type (VariantType.VARIANT)) {
                    cur = cur.get_variant ();
                } else if (cur.is_container () && cur.n_children () > 0) {
                    cur = cur.get_child_value (0);
                } else {
                    break;
                }
            }
            return false;
        }

        public static ThemeManager shared () {
            if (instance == null) instance = new ThemeManager ();
            return instance;
        }

        public static string label_for (string id) {
            switch (id) {
                case "auto": return tr ("绯红 · 自动", "Crimson · Auto");
                case "mint-auto": return tr ("翠微 · 自动", "Mint · Auto");
                case "mint": return tr ("翠微", "Mint");
                case "paper": return tr ("素笺", "Paper");
                case "obsidian": return tr ("暗夜", "Obsidian");
                case "forest": return tr ("森夜", "Forest");
                default: return tr ("瓷白", "Porcelain");
            }
        }

        public static bool is_dark (string id) {
            return id == "obsidian" || id == "forest";
        }

        public void accent_rgb (out double r, out double g, out double b) {
            switch (current_id) {
                case "mint":
                    r = 24.0 / 255.0; g = 184.0 / 255.0; b = 106.0 / 255.0;
                    break;
                case "paper":
                    r = 154.0 / 255.0; g = 74.0 / 255.0; b = 26.0 / 255.0;
                    break;
                case "obsidian":
                    r = 250.0 / 255.0; g = 45.0 / 255.0; b = 72.0 / 255.0;
                    break;
                case "forest":
                    r = 29.0 / 255.0; g = 185.0 / 255.0; b = 84.0 / 255.0;
                    break;
                default:
                    r = 250.0 / 255.0; g = 35.0 / 255.0; b = 59.0 / 255.0;
                    break;
            }
        }

        public void apply (string raw_id) {
            raw_theme_id = raw_id;
            string id = "";
            if (raw_id == "" || raw_id == "auto") {
                id = system_prefer_dark ? "obsidian" : "porcelain";
            } else if (raw_id == "mint-auto") {
                id = system_prefer_dark ? "forest" : "mint";
            } else {
                id = "porcelain";
                foreach (var candidate in THEME_IDS) {
                    if (candidate == raw_id) {
                        id = candidate;
                        break;
                    }
                }
            }
            current_id = id;

            var settings = Gtk.Settings.get_default ();
            if (settings != null) {
                settings.gtk_application_prefer_dark_theme = is_dark (id);
            }

            try {
                var pal_bytes = resources_lookup_data (@"/me/muziko/linux/themes/$id.css", ResourceLookupFlags.NONE);
                var base_bytes = resources_lookup_data ("/me/muziko/linux/themes/base.css", ResourceLookupFlags.NONE);
                var combined = "%s\n%s".printf (bytes_to_string (pal_bytes), bytes_to_string (base_bytes));

                if (provider == null) {
                    provider = new Gtk.CssProvider ();
                    var display = Gdk.Display.get_default ();
                    if (display != null) {
                        Gtk.IconTheme.get_for_display (display).add_resource_path ("/me/muziko/linux/icons");
                        Gtk.StyleContext.add_provider_for_display (
                            display,
                            provider,
                            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
                        );
                    }
                }
                provider.load_from_data (combined.data);
            } catch (Error e) {
                warning ("加载主题 CSS 失败: %s", e.message);
            }
            theme_changed (id);
        }

        private static string bytes_to_string (Bytes data) {
            unowned uint8[] raw = data.get_data ();
            var sb = new StringBuilder.sized (raw.length);
            sb.append_len ((string) raw, raw.length);
            return sb.str;
        }
    }

    /// 统一桌面端弹窗尺寸：弹出时按主窗口宽高夹紧，避免窄/矮窗口下弹窗撑出主窗。
    public void clamp_dialog_size (Gtk.Window dlg, Gtk.Window? parent, int ideal_w, int ideal_h = -1) {
        int pw = (parent != null && parent.get_width () > 0) ? parent.get_width () : 1180;
        int ph = (parent != null && parent.get_height () > 0) ? parent.get_height () : 780;
        dlg.default_width = int.min (ideal_w, int.max (320, pw - 36));
        if (ideal_h > 0) {
            dlg.default_height = int.min (ideal_h, int.max (360, ph - 48));
        }
    }

    /// 统一收口弹窗 Toast 宿主栈：任意层弹窗打开时仅由最顶层宿主承接 Toast，主窗口自动避让。
    public class DialogToastHost : Object {
        private static GenericArray<DialogToastHost>? stack = null;

        private PlaybackController controller;
        private Gtk.Label toast_lbl;
        private ulong sig_id = 0;
        private uint timer_id = 0;
        private bool active = false;

        public Gtk.Overlay overlay { get; private set; }

        public static bool has_active_host () {
            return stack != null && stack.length > 0;
        }

        public DialogToastHost (Gtk.Widget content, PlaybackController ctrl, int top_margin) {
            this.controller = ctrl;
            overlay = new Gtk.Overlay ();
            overlay.child = content;

            toast_lbl = new Gtk.Label ("");
            toast_lbl.add_css_class ("mz-toast");
            toast_lbl.add_css_class ("mz-toast-dialog");
            toast_lbl.halign = Gtk.Align.CENTER;
            toast_lbl.valign = Gtk.Align.START;
            toast_lbl.margin_top = top_margin;
            toast_lbl.margin_start = 16;
            toast_lbl.margin_end = 16;
            toast_lbl.wrap = true;
            toast_lbl.justify = Gtk.Justification.CENTER;
            toast_lbl.can_target = false;
            toast_lbl.visible = false;
            overlay.add_overlay (toast_lbl);

            sig_id = ctrl.toast_requested.connect (on_toast);
        }

        public void set_active (bool on) {
            if (active == on) return;
            active = on;
            if (stack == null) stack = new GenericArray<DialogToastHost> ();
            if (on) {
                stack.add (this);
            } else {
                for (int i = (int) stack.length - 1; i >= 0; i--) {
                    if (stack[i] == this) { stack.remove_index (i); break; }
                }
                hide_now ();
            }
        }

        public void detach () {
            set_active (false);
            if (sig_id > 0) {
                controller.disconnect (sig_id);
                sig_id = 0;
            }
        }

        private void hide_now () {
            if (timer_id > 0) {
                Source.remove (timer_id);
                timer_id = 0;
            }
            toast_lbl.visible = false;
        }

        private void on_toast (string msg, bool is_error) {
            if (!active || msg.length == 0 || stack == null || stack.length == 0 || stack[stack.length - 1] != this) return;
            toast_lbl.label = msg;
            if (is_error) toast_lbl.add_css_class ("error");
            else toast_lbl.remove_css_class ("error");
            toast_lbl.visible = true;
            if (timer_id > 0) Source.remove (timer_id);
            uint dur = (is_error || msg.char_count () >= 20) ? 3500 : 2000;
            timer_id = Timeout.add (dur, () => {
                timer_id = 0;
                toast_lbl.visible = false;
                return Source.REMOVE;
            });
        }
    }

    /// 为独立 Gtk.Window 弹窗统一挂载顶栏 Toast 宿主与 Esc 关闭快捷键，随窗口销毁自动摘除。
    public Gtk.Overlay wrap_dialog_with_toast (Gtk.Window dlg, Gtk.Widget content, PlaybackController ctrl, int top_margin, bool handle_esc = true) {
        var host = new DialogToastHost (content, ctrl, top_margin);
        host.set_active (true);
        dlg.close_request.connect (() => { host.detach (); return false; });
        ((Gtk.Widget) dlg).unrealize.connect (() => { host.detach (); });
        if (handle_esc) {
            var kc = new Gtk.EventControllerKey ();
            kc.key_pressed.connect ((kv, kc2, st) => { if (kv == Gdk.Key.Escape) { dlg.close (); return true; } return false; });
            ((Gtk.Widget) dlg).add_controller (kc);
        }
        return host.overlay;
    }

    public delegate void ModalActionCallback ();

    /// 跨对话框统一顶栏（对标 macOS MuzikoModalHeader：左上 36×36 返回/关闭圆钮 + 居中标题或分段胶囊 + 可选右侧操作，支持窗口拖拽）。
    public class ModalHeader : Gtk.Box {
        private Gtk.CenterBox center_box;
        private Gtk.Button btn_back;
        private Gtk.Label title_lbl;
        private Gtk.Widget? current_center = null;
        private ModalActionCallback? back_cb = null;

        public ModalHeader (string title, owned ModalActionCallback? on_back = null) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.back_cb = (owned) on_back;
            add_css_class ("mz-modal-header");

            center_box = new Gtk.CenterBox ();
            center_box.hexpand = true;

            btn_back = new Gtk.Button.from_icon_name ("mz-chev-l-symbolic");
            btn_back.add_css_class ("mz-modal-back");
            btn_back.halign = Gtk.Align.START;
            btn_back.valign = Gtk.Align.CENTER;
            btn_back.tooltip_text = tr ("返回", "Back");
            btn_back.clicked.connect (() => {
                if (this.back_cb != null) this.back_cb ();
            });
            center_box.start_widget = btn_back;

            title_lbl = new Gtk.Label (title);
            title_lbl.add_css_class ("mz-modal-title");
            title_lbl.ellipsize = Pango.EllipsizeMode.END;
            title_lbl.halign = Gtk.Align.CENTER;
            title_lbl.valign = Gtk.Align.CENTER;
            current_center = title_lbl;
            center_box.center_widget = title_lbl;

            // 右侧等宽占位，确保居中标题严格水平居中
            var right_pad = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            right_pad.set_size_request (36, 36);
            center_box.end_widget = right_pad;

            var handle = new Gtk.WindowHandle ();
            handle.hexpand = true;
            handle.child = center_box;
            append (handle);
        }

        public void set_title_text (string text) {
            title_lbl.label = text;
        }

        public void set_center_widget (Gtk.Widget? w) {
            var target = w ?? (Gtk.Widget) title_lbl;
            if (current_center == target) return;
            current_center = target;
            center_box.center_widget = target;
        }

        public void set_end_widget (Gtk.Widget? w) {
            if (w != null) {
                center_box.end_widget = w;
            } else {
                var right_pad = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
                right_pad.set_size_request (36, 36);
                center_box.end_widget = right_pad;
            }
        }

        public void set_back_sensitive (bool on) {
            btn_back.sensitive = on;
        }
    }

    /// 统一配置无原生右上角关闭栏的模态弹窗（隐藏系统 HeaderBar，统一使用 ModalHeader）。
    public void prepare_modal_window (Gtk.Window dlg, Gtk.Window? parent, int ideal_w, int ideal_h = -1) {
        clamp_dialog_size (dlg, parent, ideal_w, ideal_h);
        dlg.add_css_class ("muziko-window");
        dlg.add_css_class ("mz-modal-window");
        var empty_tb = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
        empty_tb.visible = false;
        dlg.set_titlebar (empty_tb);
    }

    /// 在默认浏览器中打开外部链接（优先 GTK4 UriLauncher，回退 AppInfo 与 xdg-open）。
    public void open_external_uri (Gtk.Window? parent, string uri) {
        var trimmed = uri.strip ();
        var lower = trimmed.ascii_down ();
        if (!lower.has_prefix ("http://") && !lower.has_prefix ("https://")) return;
        try {
            var launcher = new Gtk.UriLauncher (trimmed);
            launcher.launch.begin (parent, null, (obj, res) => {
                try {
                    launcher.launch.end (res);
                } catch (Error e) {
                    try {
                        AppInfo.launch_default_for_uri (trimmed, null);
                    } catch (Error e2) {
                        try { Process.spawn_async (null, { "xdg-open", trimmed }, null, SpawnFlags.SEARCH_PATH, null, null); } catch (Error e3) {}
                    }
                }
            });
        } catch (Error e) {
            try { AppInfo.launch_default_for_uri (trimmed, null); } catch (Error e2) {}
        }
    }
}

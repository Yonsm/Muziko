namespace Muziko {

    public class ThemeManager : Object {
        public const string[] THEME_IDS = { "auto", "porcelain", "obsidian", "mint-auto", "mint", "forest", "paper" };

        private static ThemeManager? instance;
        private Gtk.CssProvider? provider = null;
        private bool initial_prefer_dark = false;
        public string current_id { get; private set; default = "porcelain"; }

        public signal void theme_changed (string theme_id);

        private ThemeManager () {
            var settings = Gtk.Settings.get_default ();
            initial_prefer_dark = settings != null && settings.gtk_application_prefer_dark_theme;
        }

        public static ThemeManager shared () {
            if (instance == null) instance = new ThemeManager ();
            return instance;
        }

        public static string label_for (string id) {
            switch (id) {
                case "auto": return "绯红 · 自动";
                case "mint-auto": return "翠微 · 自动";
                case "mint": return "翠微";
                case "paper": return "素笺";
                case "obsidian": return "暗夜";
                case "forest": return "森夜";
                default: return "瓷白";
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
            string id = "";
            if (raw_id == "" || raw_id == "auto") {
                id = initial_prefer_dark ? "obsidian" : "porcelain";
            } else if (raw_id == "mint-auto") {
                id = initial_prefer_dark ? "forest" : "mint";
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
    public Gtk.Overlay wrap_dialog_with_toast (Gtk.Window dlg, Gtk.Widget content, PlaybackController ctrl, int top_margin) {
        var host = new DialogToastHost (content, ctrl, top_margin);
        host.set_active (true);
        dlg.destroy.connect (() => { host.detach (); });
        var kc = new Gtk.EventControllerKey ();
        kc.key_pressed.connect ((kv, kc2, st) => { if (kv == Gdk.Key.Escape) { dlg.close (); return true; } return false; });
        ((Gtk.Widget) dlg).add_controller (kc);
        return host.overlay;
    }
}

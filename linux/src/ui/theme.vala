namespace Muziko {

    public class ThemeManager : Object {
        public const string[] THEME_IDS = { "auto", "porcelain", "glass", "paper", "obsidian", "slate" };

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
                case "auto": return "自动";
                case "glass": return "流光";
                case "paper": return "素笺";
                case "obsidian": return "暗夜";
                case "slate": return "暮蓝";
                default: return "瓷白";
            }
        }

        public static bool is_dark (string id) {
            return id == "obsidian" || id == "slate";
        }

        public void accent_rgb (out double r, out double g, out double b) {
            switch (current_id) {
                case "glass":
                    r = 0.0; g = 113.0 / 255.0; b = 227.0 / 255.0;
                    break;
                case "paper":
                    r = 154.0 / 255.0; g = 74.0 / 255.0; b = 26.0 / 255.0;
                    break;
                case "obsidian":
                    r = 250.0 / 255.0; g = 45.0 / 255.0; b = 72.0 / 255.0;
                    break;
                case "slate":
                    r = 91.0 / 255.0; g = 155.0 / 255.0; b = 1.0;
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
                var pal_bytes = resources_lookup_data (@"/io/github/yonsm/Muziko/themes/$id.css", ResourceLookupFlags.NONE);
                var base_bytes = resources_lookup_data ("/io/github/yonsm/Muziko/themes/base.css", ResourceLookupFlags.NONE);
                var combined = "%s\n%s".printf (bytes_to_string (pal_bytes), bytes_to_string (base_bytes));

                if (provider == null) {
                    provider = new Gtk.CssProvider ();
                    var display = Gdk.Display.get_default ();
                    if (display != null) {
                        Gtk.IconTheme.get_for_display (display).add_resource_path ("/io/github/yonsm/Muziko/icons");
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
}

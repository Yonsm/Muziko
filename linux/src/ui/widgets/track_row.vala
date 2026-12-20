namespace Muziko {

    /**
     * 统一曲目行组件：
     * - 右侧统一为单颗无状态 +（自建歌单保留 ✕），收藏收口到播放条与正在播放页
     */
    public class TrackRow : Gtk.Box {
        public string track_key { get; private set; }
        private CoverImage cover;
        private bool is_active_row = false;

        public signal void play_requested ();
        public signal void remove_playlist_requested (string track_key);

        public TrackRow (
            TrackItem track,
            bool is_playing,
            bool is_fav,
            string badge,
            PlaybackController controller,
            bool show_remove_playlist = false,
            bool allow_download = false,
            int display_index = -1
        ) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 12);
            this.track_key = track.canonical_key ();
            this.is_active_row = is_playing;
            add_css_class ("mz-row");
            if (is_playing) add_css_class ("playing");
            hexpand = true;

            cover = new CoverImage (track.pic, 46, false, track.kind);
            var cover_click = new Gtk.GestureClick ();
            cover_click.button = Gdk.BUTTON_PRIMARY;
            var track_for_cover = track.copy ();
            cover_click.released.connect ((n_press, x, y) => {
                cover_click.set_state (Gtk.EventSequenceState.CLAIMED);
                var cur = controller.current_track ();
                if (cur != null && cur.canonical_key () == track_for_cover.canonical_key ()) {
                    controller.toggle_play ();
                } else if (track_for_cover.kind == "radio") {
                    play_requested ();
                } else {
                    controller.play_insert_next (track_for_cover);
                }
            });
            cover.add_controller (cover_click);
            append (cover);

            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            info.hexpand = true;
            info.valign = Gtk.Align.CENTER;

            var title_lbl = new Gtk.Label (track.title);
            title_lbl.xalign = 0.0f;
            title_lbl.ellipsize = Pango.EllipsizeMode.END;
            title_lbl.add_css_class ("mz-row-title");

            var sub_lbl = new Gtk.Label (track.subtitle ());
            sub_lbl.xalign = 0.0f;
            sub_lbl.ellipsize = Pango.EllipsizeMode.END;
            sub_lbl.add_css_class ("mz-row-sub");

            info.append (title_lbl);
            info.append (sub_lbl);
            append (info);

            if (track.vip_tag.length > 0) {
                bool unlocked = controller.is_vip_playable (track);
                var vip = new Gtk.Label (track.vip_tag);
                vip.valign = Gtk.Align.CENTER;
                vip.add_css_class (unlocked ? "mz-vip-on" : "mz-vip-off");
                vip.tooltip_text = unlocked ? tr ("会员已解锁，可播放", "VIP unlocked") : tr ("需对应平台会员或数字专辑，当前可能无法播放", "Requires VIP or digital album");
                append (vip);
            }

            if (badge.length > 0) {
                var tag = new Gtk.Label (badge);
                tag.valign = Gtk.Align.CENTER;
                tag.add_css_class ("mz-tag");
                append (tag);
            }

            var track_for_menu = track.copy ();
            var more_btn = new Gtk.Button.from_icon_name ("mz-more-symbolic");
            more_btn.add_css_class ("mz-icon-btn");
            more_btn.valign = Gtk.Align.CENTER;
            more_btn.tooltip_text = tr ("更多操作", "More");
            more_btn.clicked.connect (() => {
                MenuCallback? on_rem = null;
                if (show_remove_playlist) on_rem = () => remove_playlist_requested (track_for_menu.canonical_key ());
                show_track_menu (more_btn, -1, -1, track_for_menu, controller, () => play_requested (), (owned) on_rem);
            });
            append (more_btn);

            // 左键点击曲目信息：正在播放时进入播放页，暂停态直接恢复播放，否则播放
            var row_key = track.canonical_key ();
            var left_click = new Gtk.GestureClick ();
            left_click.button = Gdk.BUTTON_PRIMARY;
            left_click.pressed.connect (() => set_state_flags (Gtk.StateFlags.ACTIVE, false));
            left_click.stopped.connect (() => unset_state_flags (Gtk.StateFlags.ACTIVE));
            left_click.released.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.canonical_key () == row_key) {
                    if (controller.is_playing || controller.is_buffering) {
                        controller.open_now_playing_requested ();
                    } else {
                        controller.play ();
                    }
                } else {
                    play_requested ();
                }
            });
            info.add_controller (left_click);

            var right_click = new Gtk.GestureClick ();
            right_click.button = Gdk.BUTTON_SECONDARY;
            right_click.pressed.connect ((n_press, x, y) => {
                MenuCallback? on_rem = null;
                if (show_remove_playlist) on_rem = () => remove_playlist_requested (track_for_menu.canonical_key ());
                show_track_menu (this, x, y, track_for_menu, controller, () => play_requested (), (owned) on_rem);
            });
            add_controller (right_click);
        }

        private static HashTable<string, string>? flag_cache = null;

        public static string? region_flag_if_renderable (string code, Gtk.Widget ref_widget) {
            var c = code.strip ().up ();
            if (c.length != 2) return null;
            unichar c0 = c[0], c1 = c[1];
            if (c0 < 'A' || c0 > 'Z' || c1 < 'A' || c1 > 'Z') return null;
            if (flag_cache == null) flag_cache = new HashTable<string, string> (str_hash, str_equal);
            if (flag_cache.contains (c)) {
                var cached = flag_cache.lookup (c);
                return cached.length > 0 ? cached : null;
            }
            var sb = new StringBuilder ();
            sb.append_unichar ((unichar) (0x1F1E6 + (c0 - 'A')));
            sb.append_unichar ((unichar) (0x1F1E6 + (c1 - 'A')));
            string flag = sb.str;
            bool ok = false;
            var surf = new Cairo.ImageSurface (Cairo.Format.ARGB32, 28, 28);
            var cr = new Cairo.Context (surf);
            var layout = ref_widget.create_pango_layout (flag);
            layout.set_font_description (Pango.FontDescription.from_string ("Noto Color Emoji, Twemoji, Apple Color Emoji, Segoe UI Emoji, Sans 11"));
            Pango.cairo_show_layout (cr, layout);
            surf.flush ();
            unowned uint8[] data = surf.get_data ();
            int colored = 0;
            for (int i = 0; i + 3 < data.length; i += 4) {
                uint8 b = data[i], g = data[i + 1], r = data[i + 2], a = data[i + 3];
                if (a > 20 && ((r > g ? r - g : g - r) > 15 || (g > b ? g - b : b - g) > 15)) {
                    if (++colored >= 4) { ok = true; break; }
                }
            }
            flag_cache.insert (c, ok ? flag : "");
            return ok ? flag : null;
        }

        private static void draw_flag_rect (Cairo.Context cr, double x, double y, double w, double h, double r) {
            cr.new_sub_path ();
            cr.arc (x + w - r, y + r, r, -Math.PI / 2, 0);
            cr.arc (x + w - r, y + h - r, r, 0, Math.PI / 2);
            cr.arc (x + r, y + h - r, r, Math.PI / 2, Math.PI);
            cr.arc (x + r, y + r, r, Math.PI, 3 * Math.PI / 2);
            cr.close_path ();
        }

        private static void draw_star (Cairo.Context cr, double cx, double cy, double r_out) {
            double r_in = r_out * 0.4;
            cr.new_path ();
            for (int i = 0; i < 10; i++) {
                double a = -Math.PI / 2.0 + i * Math.PI / 5.0;
                double r = (i % 2 == 0) ? r_out : r_in;
                double px = cx + Math.cos (a) * r;
                double py = cy + Math.sin (a) * r;
                if (i == 0) cr.move_to (px, py); else cr.line_to (px, py);
            }
            cr.close_path ();
            cr.fill ();
        }

        private static bool draw_vector_flag (Cairo.Context cr, string c, double w, double h) {
            switch (c) {
                case "CN":
                    cr.set_source_rgb (0.87, 0.16, 0.06); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 0.87, 0.0);
                    draw_star (cr, w * 0.20, h * 0.32, h * 0.19);
                    draw_star (cr, w * 0.37, h * 0.18, h * 0.07);
                    draw_star (cr, w * 0.42, h * 0.30, h * 0.07);
                    draw_star (cr, w * 0.42, h * 0.45, h * 0.07);
                    draw_star (cr, w * 0.37, h * 0.56, h * 0.07);
                    return true;
                case "US":
                    for (int i = 0; i < 7; i++) {
                        cr.set_source_rgb (i % 2 == 0 ? 0.75 : 1.0, i % 2 == 0 ? 0.11 : 1.0, i % 2 == 0 ? 0.18 : 1.0);
                        cr.rectangle (0, i * h / 7.0, w, h / 7.0 + 0.5); cr.fill ();
                    }
                    cr.set_source_rgb (0.14, 0.24, 0.48); cr.rectangle (0, 0, w * 0.46, h * 4.0 / 7.0); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    for (int ry = 0; ry < 3; ry++) for (int rx = 0; rx < 4; rx++) {
                        cr.arc (w * (0.08 + rx * 0.10), h * (0.11 + ry * 0.17), 0.7, 0, 2 * Math.PI); cr.fill ();
                    }
                    return true;
                case "GB":
                    cr.set_source_rgb (0.01, 0.13, 0.41); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    cr.set_line_width (2.6); cr.move_to (0, 0); cr.line_to (w, h); cr.move_to (w, 0); cr.line_to (0, h); cr.stroke ();
                    cr.set_source_rgb (0.81, 0.08, 0.17);
                    cr.set_line_width (1.2); cr.move_to (0, 0); cr.line_to (w, h); cr.move_to (w, 0); cr.line_to (0, h); cr.stroke ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    cr.rectangle (w * 0.39, 0, w * 0.22, h); cr.rectangle (0, h * 0.34, w, h * 0.32); cr.fill ();
                    cr.set_source_rgb (0.81, 0.08, 0.17);
                    cr.rectangle (w * 0.43, 0, w * 0.14, h); cr.rectangle (0, h * 0.40, w, h * 0.20); cr.fill ();
                    return true;
                case "JP":
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (0.74, 0.0, 0.18); cr.arc (w * 0.5, h * 0.5, h * 0.30, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "KR":
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (0.80, 0.18, 0.23); cr.arc (w * 0.5, h * 0.5, h * 0.27, Math.PI, 2 * Math.PI); cr.fill ();
                    cr.set_source_rgb (0.0, 0.28, 0.63); cr.arc (w * 0.5, h * 0.5, h * 0.27, 0, Math.PI); cr.fill ();
                    return true;
                case "DE":
                    cr.set_source_rgb (0.10, 0.10, 0.10); cr.rectangle (0, 0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.85, 0.12, 0.12); cr.rectangle (0, h / 3.0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.98, 0.80, 0.0); cr.rectangle (0, 2 * h / 3.0, w, h / 3.0 + 0.5); cr.fill ();
                    return true;
                case "FR":
                    cr.set_source_rgb (0.0, 0.15, 0.58); cr.rectangle (0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w / 3.0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (0.93, 0.16, 0.22); cr.rectangle (2 * w / 3.0, 0, w / 3.0 + 0.5, h); cr.fill ();
                    return true;
                case "IT":
                    cr.set_source_rgb (0.0, 0.57, 0.27); cr.rectangle (0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w / 3.0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (0.81, 0.17, 0.22); cr.rectangle (2 * w / 3.0, 0, w / 3.0 + 0.5, h); cr.fill ();
                    return true;
                case "RU":
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, 0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.0, 0.22, 0.65); cr.rectangle (0, h / 3.0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.84, 0.17, 0.12); cr.rectangle (0, 2 * h / 3.0, w, h / 3.0 + 0.5); cr.fill ();
                    return true;
                case "NL":
                    cr.set_source_rgb (0.68, 0.11, 0.16); cr.rectangle (0, 0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h / 3.0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.13, 0.28, 0.55); cr.rectangle (0, 2 * h / 3.0, w, h / 3.0 + 0.5); cr.fill ();
                    return true;
                case "ES":
                    cr.set_source_rgb (0.67, 0.08, 0.11); cr.rectangle (0, 0, w, h * 0.26); cr.rectangle (0, h * 0.74, w, h * 0.26); cr.fill ();
                    cr.set_source_rgb (0.95, 0.75, 0.0); cr.rectangle (0, h * 0.26, w, h * 0.48); cr.fill ();
                    return true;
                case "SG":
                    cr.set_source_rgb (0.93, 0.16, 0.22); cr.rectangle (0, 0, w, h * 0.5); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h * 0.5, w, h * 0.5); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.arc (w * 0.22, h * 0.25, h * 0.16, 0, 2 * Math.PI); cr.fill ();
                    cr.set_source_rgb (0.93, 0.16, 0.22); cr.arc (w * 0.26, h * 0.25, h * 0.14, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "CA":
                    cr.set_source_rgb (0.85, 0.05, 0.12); cr.rectangle (0, 0, w * 0.26, h); cr.rectangle (w * 0.74, 0, w * 0.26, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w * 0.26, 0, w * 0.48, h); cr.fill ();
                    cr.set_source_rgb (0.85, 0.05, 0.12); draw_star (cr, w * 0.5, h * 0.5, h * 0.26);
                    return true;
                case "AU":
                case "NZ":
                    cr.set_source_rgb (0.0, 0.13, 0.44); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    cr.rectangle (w * 0.18, 0, w * 0.10, h * 0.5); cr.rectangle (0, h * 0.19, w * 0.46, h * 0.12); cr.fill ();
                    cr.set_source_rgb (0.85, 0.10, 0.18);
                    cr.rectangle (w * 0.20, 0, w * 0.06, h * 0.5); cr.rectangle (0, h * 0.21, w * 0.46, h * 0.08); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    cr.arc (w * 0.74, h * 0.28, 1.1, 0, 2 * Math.PI); cr.arc (w * 0.84, h * 0.52, 1.0, 0, 2 * Math.PI); cr.arc (w * 0.72, h * 0.74, 1.1, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "HK":
                    cr.set_source_rgb (0.87, 0.16, 0.06); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); draw_star (cr, w * 0.5, h * 0.5, h * 0.30);
                    return true;
                case "MO":
                    cr.set_source_rgb (0.0, 0.47, 0.37); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.arc (w * 0.5, h * 0.58, h * 0.22, Math.PI, 2 * Math.PI); cr.fill ();
                    cr.set_source_rgb (1.0, 0.84, 0.0); draw_star (cr, w * 0.5, h * 0.24, h * 0.12);
                    return true;
                case "TW":
                    cr.set_source_rgb (0.90, 0.08, 0.12); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (0.0, 0.16, 0.54); cr.rectangle (0, 0, w * 0.5, h * 0.52); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.arc (w * 0.25, h * 0.26, h * 0.15, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "SE":
                    cr.set_source_rgb (0.0, 0.42, 0.65); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (0.99, 0.80, 0.0);
                    cr.rectangle (w * 0.28, 0, w * 0.15, h); cr.rectangle (0, h * 0.40, w, h * 0.20); cr.fill ();
                    return true;
                case "CH":
                    cr.set_source_rgb (0.84, 0.16, 0.16); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0);
                    cr.rectangle (w * 0.42, h * 0.20, w * 0.16, h * 0.60); cr.rectangle (w * 0.28, h * 0.40, w * 0.44, h * 0.20); cr.fill ();
                    return true;
                case "BR":
                    cr.set_source_rgb (0.0, 0.61, 0.23); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 0.87, 0.0);
                    cr.move_to (w * 0.5, h * 0.12); cr.line_to (w * 0.88, h * 0.5); cr.line_to (w * 0.5, h * 0.88); cr.line_to (w * 0.12, h * 0.5); cr.close_path (); cr.fill ();
                    cr.set_source_rgb (0.0, 0.15, 0.46); cr.arc (w * 0.5, h * 0.5, h * 0.22, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "IN":
                    cr.set_source_rgb (1.0, 0.60, 0.20); cr.rectangle (0, 0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h / 3.0, w, h / 3.0); cr.fill ();
                    cr.set_source_rgb (0.07, 0.53, 0.03); cr.rectangle (0, 2 * h / 3.0, w, h / 3.0 + 0.5); cr.fill ();
                    cr.set_source_rgb (0.0, 0.0, 0.50); cr.arc (w * 0.5, h * 0.5, h * 0.12, 0, 2 * Math.PI); cr.fill ();
                    return true;
                case "PL":
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, 0, w, h * 0.5); cr.fill ();
                    cr.set_source_rgb (0.86, 0.08, 0.24); cr.rectangle (0, h * 0.5, w, h * 0.5); cr.fill ();
                    return true;
                case "ID":
                    cr.set_source_rgb (0.81, 0.07, 0.15); cr.rectangle (0, 0, w, h * 0.5); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h * 0.5, w, h * 0.5); cr.fill ();
                    return true;
                case "UA":
                    cr.set_source_rgb (0.0, 0.36, 0.73); cr.rectangle (0, 0, w, h * 0.5); cr.fill ();
                    cr.set_source_rgb (1.0, 0.84, 0.0); cr.rectangle (0, h * 0.5, w, h * 0.5); cr.fill ();
                    return true;
                case "BE":
                    cr.set_source_rgb (0.10, 0.10, 0.10); cr.rectangle (0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (0.98, 0.85, 0.14); cr.rectangle (w / 3.0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (0.93, 0.16, 0.22); cr.rectangle (2 * w / 3.0, 0, w / 3.0 + 0.5, h); cr.fill ();
                    return true;
                case "AT":
                    cr.set_source_rgb (0.93, 0.16, 0.22); cr.rectangle (0, 0, w, h / 3.0); cr.rectangle (0, 2 * h / 3.0, w, h / 3.0 + 0.5); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h / 3.0, w, h / 3.0); cr.fill ();
                    return true;
                case "IE":
                    cr.set_source_rgb (0.09, 0.61, 0.38); cr.rectangle (0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w / 3.0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (1.0, 0.53, 0.24); cr.rectangle (2 * w / 3.0, 0, w / 3.0 + 0.5, h); cr.fill ();
                    return true;
                case "MX":
                    cr.set_source_rgb (0.0, 0.41, 0.28); cr.rectangle (0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w / 3.0, 0, w / 3.0, h); cr.fill ();
                    cr.set_source_rgb (0.81, 0.07, 0.15); cr.rectangle (2 * w / 3.0, 0, w / 3.0 + 0.5, h); cr.fill ();
                    return true;
                case "TH":
                    cr.set_source_rgb (0.65, 0.10, 0.19); cr.rectangle (0, 0, w, h * 0.17); cr.rectangle (0, h * 0.83, w, h * 0.17); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, h * 0.17, w, h * 0.16); cr.rectangle (0, h * 0.67, w, h * 0.16); cr.fill ();
                    cr.set_source_rgb (0.18, 0.16, 0.31); cr.rectangle (0, h * 0.33, w, h * 0.34); cr.fill ();
                    return true;
                case "VN":
                    cr.set_source_rgb (0.85, 0.15, 0.11); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 0.0); draw_star (cr, w * 0.5, h * 0.5, h * 0.28);
                    return true;
                case "TR":
                    cr.set_source_rgb (0.89, 0.04, 0.09); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.arc (w * 0.40, h * 0.5, h * 0.25, 0, 2 * Math.PI); cr.fill ();
                    cr.set_source_rgb (0.89, 0.04, 0.09); cr.arc (w * 0.45, h * 0.5, h * 0.20, 0, 2 * Math.PI); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); draw_star (cr, w * 0.62, h * 0.5, h * 0.12);
                    return true;
                case "FI":
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (0.0, 0.21, 0.50); cr.rectangle (w * 0.28, 0, w * 0.17, h); cr.rectangle (0, h * 0.38, w, h * 0.24); cr.fill ();
                    return true;
                case "DK":
                    cr.set_source_rgb (0.78, 0.06, 0.18); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w * 0.30, 0, w * 0.12, h); cr.rectangle (0, h * 0.42, w, h * 0.16); cr.fill ();
                    return true;
                case "NO":
                    cr.set_source_rgb (0.73, 0.05, 0.18); cr.rectangle (0, 0, w, h); cr.fill ();
                    cr.set_source_rgb (1.0, 1.0, 1.0); cr.rectangle (w * 0.26, 0, w * 0.20, h); cr.rectangle (0, h * 0.36, w, h * 0.28); cr.fill ();
                    cr.set_source_rgb (0.0, 0.13, 0.36); cr.rectangle (w * 0.31, 0, w * 0.10, h); cr.rectangle (0, h * 0.43, w, h * 0.14); cr.fill ();
                    return true;
                default:
                    return false;
            }
        }

        private static Gtk.Widget? make_vector_flag_widget (string code) {
            var c = code.strip ().up ();
            if (c.length != 2) return null;
            unichar c0 = c[0], c1 = c[1];
            if (c0 < 'A' || c0 > 'Z' || c1 < 'A' || c1 > 'Z') return null;
            var da = new Gtk.DrawingArea () {
                content_width = 18,
                content_height = 12,
                valign = Gtk.Align.CENTER,
                halign = Gtk.Align.CENTER
            };
            da.set_draw_func ((area, cr, width, height) => {
                double w = (double) width, h = (double) height;
                cr.save ();
                draw_flag_rect (cr, 0.5, 0.5, w - 1.0, h - 1.0, 2.0);
                cr.clip ();
                if (!draw_vector_flag (cr, c, w, h)) {
                    cr.set_source_rgba (0.5, 0.5, 0.55, 0.22);
                    cr.rectangle (0, 0, w, h);
                    cr.fill ();
                    var layout = area.create_pango_layout (c);
                    layout.set_font_description (Pango.FontDescription.from_string ("Sans Bold 6.5"));
                    int tw, th;
                    layout.get_pixel_size (out tw, out th);
                    cr.set_source_rgba (0.45, 0.45, 0.50, 0.95);
                    cr.move_to ((w - tw) / 2.0, (h - th) / 2.0);
                    Pango.cairo_show_layout (cr, layout);
                }
                cr.restore ();
                draw_flag_rect (cr, 0.5, 0.5, w - 1.0, h - 1.0, 2.0);
                cr.set_source_rgba (0.5, 0.5, 0.5, 0.30);
                cr.set_line_width (0.8);
                cr.stroke ();
            });
            return da;
        }

        public static Gtk.Button make_menu_btn (string label, bool danger = false, string? icon_name = null, string? flag_code = null) {
            var b = new Gtk.Button ();
            b.add_css_class ("flat");
            b.halign = Gtk.Align.FILL;
            if (danger) b.add_css_class ("destructive-action");
            if (icon_name != null || flag_code != null) {
                var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                if (flag_code != null) {
                    string? flag = region_flag_if_renderable (flag_code, b);
                    if (flag != null) {
                        var fl = new Gtk.Label (flag);
                        fl.add_css_class ("mz-flag-emoji");
                        var attrs = new Pango.AttrList ();
                        attrs.insert (new Pango.AttrFontDesc (Pango.FontDescription.from_string ("Noto Color Emoji, Twemoji, Apple Color Emoji, Segoe UI Emoji, Sans 11")));
                        fl.attributes = attrs;
                        fl.width_request = 18;
                        box.append (fl);
                    } else {
                        var vec = make_vector_flag_widget (flag_code);
                        if (vec != null) {
                            box.append (vec);
                        } else {
                            var img = new Gtk.Image.from_icon_name ("mz-globe-symbolic");
                            img.pixel_size = 14;
                            img.width_request = 18;
                            box.append (img);
                        }
                    }
                } else {
                    var img = new Gtk.Image.from_icon_name (icon_name);
                    img.pixel_size = 14;
                    img.width_request = 18;
                    box.append (img);
                }
                var lbl = new Gtk.Label (label);
                lbl.xalign = 0.0f;
                lbl.hexpand = true;
                lbl.single_line_mode = true;
                lbl.ellipsize = Pango.EllipsizeMode.END;
                box.append (lbl);
                var trail = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { width_request = 18 };
                box.append (trail);
                b.child = box;
            } else {
                var lbl = new Gtk.Label (label);
                lbl.xalign = 0.0f;
                lbl.single_line_mode = true;
                lbl.ellipsize = Pango.EllipsizeMode.END;
                b.child = lbl;
            }
            return b;
        }

        public static void clear_box (Gtk.Box box) {
            var child = box.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                box.remove (child);
                child = next;
            }
        }

        public static Gtk.Popover make_popover (Gtk.Widget anchor, out Gtk.Box box, double x = -1, double y = -1) {
            var pop = new Gtk.Popover ();
            pop.set_parent (anchor);
            if (x >= 0 && y >= 0) {
                pop.has_arrow = false;
                pop.pointing_to = { (int) x, (int) y, 1, 1 };
            }
            ulong unmap_id = 0;
            ulong unrealize_id = 0;
            unowned Gtk.Widget anchor_ref = anchor;
            unmap_id = anchor.unmap.connect (() => {
                if (unmap_id > 0) { SignalHandler.disconnect (anchor_ref, unmap_id); unmap_id = 0; }
                if (unrealize_id > 0) { SignalHandler.disconnect (anchor_ref, unrealize_id); unrealize_id = 0; }
                if (pop.get_parent () == anchor_ref) {
                    pop.popdown ();
                    if (pop.get_parent () == anchor_ref) pop.unparent ();
                }
            });
            unrealize_id = anchor.unrealize.connect (() => {
                if (unmap_id > 0) { SignalHandler.disconnect (anchor_ref, unmap_id); unmap_id = 0; }
                if (unrealize_id > 0) { SignalHandler.disconnect (anchor_ref, unrealize_id); unrealize_id = 0; }
                if (pop.get_parent () == anchor_ref) {
                    pop.popdown ();
                    if (pop.get_parent () == anchor_ref) pop.unparent ();
                }
            });
            pop.closed.connect (() => {
                if (unmap_id > 0) { SignalHandler.disconnect (anchor_ref, unmap_id); unmap_id = 0; }
                if (unrealize_id > 0) { SignalHandler.disconnect (anchor_ref, unrealize_id); unrealize_id = 0; }
                if (pop.get_parent () != null) pop.unparent ();
            });
            box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            pop.child = box;
            return pop;
        }

        public static int measure_menu_width (Gtk.Box box, Gtk.Widget anchor, int extra_pad = 0) {
            int longest = 0;
            bool has_icon = false;
            var child = box.get_first_child ();
            while (child != null) {
                var btn = child as Gtk.Button;
                if (btn != null) {
                    Gtk.Label? lbl = null;
                    if (btn.child is Gtk.Box) {
                        has_icon = true;
                        var c = ((Gtk.Box) btn.child).get_first_child ();
                        while (c != null) {
                            var cand = c as Gtk.Label;
                            if (cand != null && cand.hexpand) { lbl = cand; break; }
                            c = c.get_next_sibling ();
                        }
                    } else {
                        lbl = btn.child as Gtk.Label;
                    }
                    if (lbl != null) {
                        var lay = lbl.create_pango_layout (lbl.label);
                        int tw, th;
                        lay.get_pixel_size (out tw, out th);
                        if (tw > longest) longest = tw;
                    }
                }
                child = child.get_next_sibling ();
            }
            int win_w = (anchor.get_root () as Gtk.Window)?.get_width () ?? 0;
            if (win_w <= 0) win_w = 1140;
            int max_w = int.max (80, int.min (280, win_w - 20));
            int nat_w = longest + 2 + (has_icon ? 86 : 34) + extra_pad;
            return int.min (nat_w, max_w);
        }

        public static void present_popover (Gtk.Popover pop, Gtk.Box box, Gtk.Widget anchor, bool align_end = false) {
            pop.set_size_request (measure_menu_width (box, anchor), -1);
            if (align_end) {
                pop.has_arrow = false;
                pop.position = Gtk.PositionType.BOTTOM;
                pop.halign = Gtk.Align.END;
                int aw = anchor.get_width ();
                int ah = anchor.get_height ();
                if (aw > 0 && ah > 0) pop.pointing_to = { aw - 1, ah, 1, 1 };
                pop.set_offset (0, 6);
            }
            pop.popup ();
        }

        public delegate void MenuCallback ();
        public static void show_track_menu (
            Gtk.Widget anchor,
            double x,
            double y,
            TrackItem track,
            PlaybackController controller,
            owned MenuCallback on_play,
            owned MenuCallback? on_remove_pl = null,
            owned MenuCallback? on_remove_queue = null,
            owned MenuCallback? on_add_playlist = null
        ) {
            Gtk.Box box;
            var pop = make_popover (anchor, out box, x, y);
            var parent_win = anchor.get_root () as Gtk.Window;

            var b_play = make_menu_btn (tr ("立即播放", "Play"), false, "mz-play-symbolic");
            b_play.clicked.connect (() => { pop.popdown (); on_play (); });
            box.append (b_play);
            if (on_remove_queue == null && track.kind != "radio") {
                var b_next = make_menu_btn (tr ("下一首播", "Next"), false, "mz-plus-symbolic");
                b_next.clicked.connect (() => { pop.popdown (); controller.enqueue_next (track.copy ()); });
                box.append (b_next);
            }
            bool fav = controller.is_track_favorite (track);
            string fav_label = track.kind == "radio" ? tr ("收藏电台", "Like") : tr ("加入收藏", "Like");
            var b_fav = make_menu_btn (fav ? tr ("取消收藏", "Unlike") : fav_label, false, fav ? "mz-heart-fill-symbolic" : "mz-heart-symbolic");
            b_fav.clicked.connect (() => { pop.popdown (); controller.toggle_favorite (track.copy ()); });
            box.append (b_fav);
            if (track.kind != "radio" && (on_add_playlist != null || parent_win != null)) {
                var b_pl = make_menu_btn (tr ("加入歌单", "Playlist"), false, "mz-playlist-add-symbolic");
                b_pl.clicked.connect (() => {
                    pop.popdown ();
                    if (on_add_playlist != null) on_add_playlist ();
                    else PlaylistDialog.show_add_track (parent_win, controller, track.copy ());
                });
                box.append (b_pl);
            }
            if (controller.library_enabled && track.is_downloadable ()) {
                var b_dl = make_menu_btn (track.kind == "podcast" ? tr ("下载单集", "Download") : tr ("下载歌曲", "Download"), false, "mz-download-symbolic");
                b_dl.clicked.connect (() => {
                    pop.popdown ();
                    var dl_list = new GenericArray<TrackItem> ();
                    dl_list.add (track.copy ());
                    controller.download_tracks_requested (dl_list);
                });
                box.append (b_dl);
            }
            if (track.kind == "library" && track.url.length > 0 && FileUtils.test (track.url, FileTest.IS_REGULAR)) {
                var b_dir = make_menu_btn (tr ("打开目录", "Folder"), false, "mz-folder-symbolic");
                string dir_path = Path.get_dirname (track.url);
                b_dir.clicked.connect (() => {
                    pop.popdown ();
                    try { AppInfo.launch_default_for_uri (File.new_for_path (dir_path).get_uri (), null); } catch (Error e) {}
                });
                box.append (b_dir);
            }
            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var b_info = make_menu_btn (tr ("曲目详情", "Info"), false, "mz-info-symbolic");
            b_info.clicked.connect (() => { pop.popdown (); show_track_info_dialog (parent_win, track, controller); });
            box.append (b_info);
            if (on_remove_queue != null) {
                box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                var b_rm = make_menu_btn (tr ("移出队列", "Remove"), true, "mz-minus-circle-symbolic");
                b_rm.clicked.connect (() => { pop.popdown (); on_remove_queue (); });
                box.append (b_rm);
            } else if (on_remove_pl != null) {
                box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                var b_rm = make_menu_btn (tr ("移出歌单", "Remove"), true, "mz-minus-circle-symbolic");
                b_rm.clicked.connect (() => { pop.popdown (); on_remove_pl (); });
                box.append (b_rm);
            } else if (controller.library_enabled && track.kind == "library" && track.local_file ().length > 0) {
                box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
                var b_del = make_menu_btn (tr ("删除曲目", "Delete"), true, "mz-trash-symbolic");
                b_del.clicked.connect (() => { pop.popdown (); controller.delete_local_requested (track.copy ()); });
                box.append (b_del);
            }
            present_popover (pop, box, anchor);
        }

        public static void copy_text (Gtk.Widget anchor, string text, PlaybackController controller) {
            if (text.length == 0) return;
            anchor.get_clipboard ().set_text (text);
            controller.toast_requested (tr ("已复制", "Copied"), false);
        }

        private static void append_info_row (
            Gtk.Box list,
            Gtk.Window dlg,
            StringBuilder all_lines,
            PlaybackController controller,
            string label,
            string value,
            bool copyable = false
        ) {
            if (value.length == 0) return;
            if (all_lines.len > 0) {
                all_lines.append ("\n");
                list.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            }
            all_lines.append (@"$label: $value");

            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            row.margin_top = 4; row.margin_bottom = 4;

            var k = new Gtk.Label (label);
            k.add_css_class ("mz-muted");
            k.xalign = 0.0f;

            var v = new Gtk.Label (value);
            v.xalign = 1.0f;
            v.hexpand = true;
            v.ellipsize = Pango.EllipsizeMode.MIDDLE;
            v.tooltip_text = copyable ? tr (@"点击复制：$value", @"Click to copy: $value") : value;

            row.append (k);
            row.append (v);
            if (copyable) {
                v.cursor = new Gdk.Cursor.from_name ("pointer", null);
                var click = new Gtk.GestureClick ();
                string copy_val = value;
                click.released.connect (() => copy_text (dlg, copy_val, controller));
                v.add_controller (click);
            }
            list.append (row);
        }

        public static void show_track_info_dialog (Gtk.Window? parent, TrackItem track, PlaybackController controller) {
            var dlg = new ModalWindow (parent, tr ("曲目详情", "Track Details"), 500);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.vexpand = true;
            root.margin_top = 6; root.margin_bottom = 18; root.margin_start = 20; root.margin_end = 20;

            var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            list.add_css_class ("mz-card");
            list.valign = Gtk.Align.START;
            var all_lines = new StringBuilder ();

            append_info_row (list, dlg, all_lines, controller, tr ("曲目标题", "Title"), track.title, true);
            append_info_row (list, dlg, all_lines, controller, tr ("歌手频道", "Artist"), track.artist, true);
            append_info_row (list, dlg, all_lines, controller, tr ("所属专辑", "Album"), track.album, true);
            string kind_lbl = track.kind == "library" ? tr ("曲库", "Library") : (track.kind == "online" ? tr ("发现", "Discover") : (track.kind == "podcast" ? tr ("播客", "Podcast") : (track.kind == "radio" ? tr ("电台", "Radio") : track.kind)));
            string src_lbl = track.source.length > 0 ? @"$kind_lbl · $(track.source_badge ()) ($(track.source))" : kind_lbl;
            append_info_row (list, dlg, all_lines, controller, tr ("来源类型", "Source"), src_lbl);
            append_info_row (list, dlg, all_lines, controller, tr ("曲目编号", "Item ID"), track.rid, true);
            append_info_row (list, dlg, all_lines, controller, tr ("曲库目录", "Folder"), track.dir, true);
            append_info_row (list, dlg, all_lines, controller, tr ("会员标识", "Access"), track.vip_tag);
            var cur = controller.current_track ();
            bool is_cur = cur != null && cur.canonical_key () == track.canonical_key ();
            var tech_parts = new GenericArray<string> ();
            if (is_cur && track.kind == "online") tech_parts.add (controller.config.audio_quality.label ());
            if (track.codec.length > 0) tech_parts.add (track.codec.up ());
            if (track.bitrate > 0) tech_parts.add (@"$(track.bitrate) kbps");
            if (is_cur && controller.is_proxied) tech_parts.add (tr ("代理", "Proxy"));
            if (tech_parts.length > 0) {
                var sb = new StringBuilder ();
                for (int i = 0; i < tech_parts.length; i++) {
                    if (i > 0) sb.append (" · ");
                    sb.append (tech_parts[i]);
                }
                append_info_row (list, dlg, all_lines, controller, tr ("音频参数", "Audio"), sb.str);
            }
            append_info_row (list, dlg, all_lines, controller, tr ("曲目时长", "Length"), track.duration);
            append_info_row (list, dlg, all_lines, controller, tr ("发布时间", "Date"), track.pub_date);
            if (track.country.length > 0) {
                var cname = region_display_name (track.country, track.kind == "radio");
                var code = track.country.up ();
                append_info_row (list, dlg, all_lines, controller, tr ("国家地区", "Region"), (cname.length > 0 && cname != code) ? @"$cname ($code)" : code);
            }
            append_info_row (list, dlg, all_lines, controller, tr ("所属分类", "Genre"), track.category);
            append_info_row (list, dlg, all_lines, controller, tr ("曲目标签", "Tags"), track.tags);
            append_info_row (list, dlg, all_lines, controller, tr ("本地路径", "File"), track.local_file (), true);
            append_info_row (list, dlg, all_lines, controller, tr ("曲目地址", "Track"), track.url, true);
            if (track.direct_url != track.url) append_info_row (list, dlg, all_lines, controller, tr ("直链地址", "Direct"), track.direct_url, true);
            if (track.raw_url != track.url && track.raw_url != track.direct_url) append_info_row (list, dlg, all_lines, controller, tr ("来源地址", "Link"), track.raw_url, true);
            var play_uri = is_cur ? controller.active_playback_uri : "";
            if (play_uri.length > 0 && play_uri != track.url && play_uri != track.direct_url && play_uri != track.raw_url) {
                append_info_row (list, dlg, all_lines, controller, controller.is_proxied ? tr ("代理地址", "Proxy") : tr ("播放地址", "Stream"), play_uri, true);
            }
            append_info_row (list, dlg, all_lines, controller, tr ("封面链接", "Cover"), track.pic, true);

            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true;
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.propagate_natural_height = true;
            int ph = (parent != null && parent.get_height () > 0) ? parent.get_height () : 780;
            scroll.max_content_height = int.max (300, ph - 180);
            scroll.child = list;
            root.append (scroll);

            var foot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            foot.halign = Gtk.Align.END;
            var btn_copy_all = new Gtk.Button ();
            var cp_all_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            var cp_all_ico = new Gtk.Image.from_icon_name ("edit-copy-symbolic"); cp_all_ico.pixel_size = 14;
            cp_all_box.append (cp_all_ico); cp_all_box.append (new Gtk.Label (tr ("复制全部", "Copy All")));
            btn_copy_all.child = cp_all_box;
            btn_copy_all.add_css_class ("mz-btn-soft");
            btn_copy_all.clicked.connect (() => copy_text (dlg, all_lines.str, controller));
            foot.append (btn_copy_all);
            root.append (foot);

            outer.append (root);
            dlg.set_modal_body (outer, controller, 10);
            dlg.present ();

            if (is_cur && controller.is_proxied && track.kind == "online" && track.source.length > 0 && track.rid.length > 0) {
                string src = track.source, rid = track.rid, qual = controller.config.audio_quality.to_raw ();
                string u1 = track.url, u2 = track.direct_url, u3 = track.raw_url;
                new Thread<void> ("muziko-origin-url", () => {
                    string origin = "";
                    try {
                        var args = new Json.Object ();
                        args.set_string_member ("kind", "online");
                        args.set_string_member ("source", src);
                        args.set_string_member ("rid", rid);
                        args.set_string_member ("quality", qual);
                        var obj = EmbeddedService.shared ().invoke ("url", args);
                        if (obj != null) origin = json_str (obj, "url");
                    } catch (Error e) {}
                    if (origin.length > 0) Idle.add (() => {
                        if (dlg.visible && origin != u1 && origin != u2 && origin != u3) {
                            append_info_row (list, dlg, all_lines, controller, tr ("原始地址", "Origin"), origin, true);
                        }
                        return Source.REMOVE;
                    });
                });
            }
        }

        /** 原地更新播放高亮，避免切歌时整页重建 Gtk.Grid。 */
        public void update_playing_state (bool active) {
            if (active != is_active_row) {
                is_active_row = active;
                if (active) add_css_class ("playing");
                else remove_css_class ("playing");
            }
        }

        /** 批量原地同步当前页所有已渲染行的播放态（各页面复用）。 */
        public static void sync_rows (GenericArray<TrackRow> rows, PlaybackController controller) {
            if (rows.length == 0) return;
            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            for (int i = 0; i < rows.length; i++) {
                var r = rows[i];
                bool active = cur_key.length > 0 && r.track_key == cur_key;
                r.update_playing_state (active);
                if (active && controller.active_cover.length > 0) r.cover.set_cover_url (controller.active_cover);
            }
        }

        public delegate void RowAction ();
        public delegate void ContextAction (Gtk.Widget anchor, double x, double y);

        private static void apply_collection_state (Gtk.Box row, int flags) {
            row.set_data<int> ("mz-coll-flags", flags);
            bool active = (flags & 1) != 0, playing = (flags & 2) != 0, loading = (flags & 4) != 0, hovered = (flags & 8) != 0;
            if (active) row.add_css_class ("playing"); else row.remove_css_class ("playing");
            unowned Gtk.Widget? scrim = row.get_data<Gtk.Widget?> ("mz-coll-scrim");
            unowned Gtk.Image? ico = row.get_data<Gtk.Image?> ("mz-coll-ico");
            unowned Gtk.Spinner? sp = row.get_data<Gtk.Spinner?> ("mz-coll-spin");
            if (scrim == null || ico == null || sp == null) return;
            scrim.visible = loading || active || hovered;
            sp.visible = loading; sp.spinning = loading;
            ico.visible = !loading && (active || hovered);
            if (ico.visible) ico.icon_name = (active && playing) ? "mz-pause-symbolic" : "mz-play-symbolic";
        }

        /** 原地同步合集行的激活/播放/加载状态，避免重建列表。 */
        public static void sync_collection_row (Gtk.Box row, bool active, bool playing, bool loading) {
            int f = (row.get_data<int> ("mz-coll-flags") & 8) | (active ? 1 : 0) | (playing ? 2 : 0) | (loading ? 4 : 0);
            apply_collection_state (row, f);
        }

        /** 构建统一的合集卡片行（歌单 / 播客频道 / 本地目录：macOS 同款双层圆角叠卡封面 + 信息区展开 + 行尾 … 与右键菜单）。 */
        public static Gtk.Box make_collection_row (string pic, string fallback_kind, string title, string subtitle, owned RowAction on_cover, owned RowAction on_open, owned ContextAction? on_context = null, bool loading = false, string badge = "", bool active = false, bool playing = false) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            row.add_css_class ("mz-row"); row.hexpand = true;

            var art_overlay = new Gtk.Overlay ();
            art_overlay.set_size_request (46, 54);
            art_overlay.valign = Gtk.Align.CENTER;

            // Cairo 绘制对标 macOS 的双层圆角叠卡（透明缝隙自动适配任意行背景 / hover / playing）
            var stack_bg = new Gtk.DrawingArea () {
                content_width = 46,
                content_height = 54,
                halign = Gtk.Align.CENTER,
                valign = Gtk.Align.CENTER
            };
            stack_bg.set_draw_func ((area, cr, width, height) => {
                double w = (double) width;
                cr.save ();
                // 顶层远景叠卡
                draw_flag_rect (cr, 7.0, 0.5, w - 14.0, 14.0, 5.0);
                cr.set_source_rgba (0.50, 0.50, 0.54, 0.24);
                cr.fill ();
                // 顶卡与中卡之间的清晰透明间隙
                cr.set_operator (Cairo.Operator.CLEAR);
                draw_flag_rect (cr, 7.0, 2.3, w - 14.0, 14.0, 5.0);
                cr.fill ();
                // 中层近景叠卡
                cr.set_operator (Cairo.Operator.OVER);
                draw_flag_rect (cr, 3.5, 3.5, w - 7.0, 15.0, 6.5);
                cr.set_source_rgba (0.50, 0.50, 0.54, 0.42);
                cr.fill ();
                // 中卡与主封面之间的清晰透明间隙
                cr.set_operator (Cairo.Operator.CLEAR);
                draw_flag_rect (cr, 3.5, 5.8, w - 7.0, 15.0, 6.5);
                cr.fill ();
                cr.restore ();
            });
            art_overlay.child = stack_bg;

            var cov = new CoverImage (pic, 46, false, fallback_kind);
            cov.valign = Gtk.Align.END;
            art_overlay.add_overlay (cov);

            var scrim = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { halign = Gtk.Align.CENTER, valign = Gtk.Align.END };
            scrim.set_size_request (46, 46);
            scrim.add_css_class ("mz-coll-scrim");
            var ico = new Gtk.Image.from_icon_name ("mz-play-symbolic") { pixel_size = 18, halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER, hexpand = true, vexpand = true };
            var sp = new Gtk.Spinner () { halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER, hexpand = true, vexpand = true };
            sp.set_size_request (20, 20);
            sp.add_css_class ("mz-accent-spinner");
            scrim.append (ico);
            scrim.append (sp);
            art_overlay.add_overlay (scrim);
            row.set_data<Gtk.Widget?> ("mz-coll-scrim", scrim);
            row.set_data<Gtk.Image?> ("mz-coll-ico", ico);
            row.set_data<Gtk.Spinner?> ("mz-coll-spin", sp);
            var motion = new Gtk.EventControllerMotion ();
            motion.enter.connect (() => apply_collection_state (row, row.get_data<int> ("mz-coll-flags") | 8));
            motion.leave.connect (() => apply_collection_state (row, row.get_data<int> ("mz-coll-flags") & ~8));
            row.add_controller (motion);
            apply_collection_state (row, (active ? 1 : 0) | (playing ? 2 : 0) | (loading ? 4 : 0));

            var cclick = new Gtk.GestureClick (); cclick.button = Gdk.BUTTON_PRIMARY;
            cclick.released.connect (() => { cclick.set_state (Gtk.EventSequenceState.CLAIMED); on_cover (); });
            art_overlay.add_controller (cclick);
            row.append (art_overlay);

            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            info.hexpand = true; info.valign = Gtk.Align.CENTER;
            var t_lbl = new Gtk.Label (title); t_lbl.xalign = 0.0f; t_lbl.ellipsize = Pango.EllipsizeMode.END; t_lbl.add_css_class ("mz-row-title");
            var s_lbl = new Gtk.Label (subtitle); s_lbl.xalign = 0.0f; s_lbl.ellipsize = Pango.EllipsizeMode.END; s_lbl.add_css_class ("mz-row-sub");
            info.append (t_lbl); info.append (s_lbl);
            var iclick = new Gtk.GestureClick (); iclick.button = Gdk.BUTTON_PRIMARY;
            iclick.released.connect (() => on_open ());
            info.add_controller (iclick);
            row.append (info);
            if (badge.length > 0) {
                var tag = new Gtk.Label (badge) { valign = Gtk.Align.CENTER };
                tag.add_css_class ("mz-tag");
                row.append (tag);
            }
            if (on_context != null) {
                var more_btn = new Gtk.Button.from_icon_name ("mz-more-symbolic");
                more_btn.add_css_class ("mz-icon-btn");
                more_btn.valign = Gtk.Align.CENTER;
                more_btn.tooltip_text = tr ("更多操作", "More");
                more_btn.clicked.connect (() => on_context (more_btn, -1, -1));
                row.append (more_btn);
                var rclick = new Gtk.GestureClick (); rclick.button = Gdk.BUTTON_SECONDARY;
                rclick.pressed.connect ((n, x, y) => on_context (row, x, y));
                row.add_controller (rclick);
            }
            return row;
        }

        /** 构建统一的列表空态提示标签（默认单行自然高度，队列等全高容器可传 fill_height = true 垂直居中）。 */
        public static Gtk.Label make_empty_label (string msg, bool fill_height = false) {
            var lbl = new Gtk.Label (msg) {
                wrap = true,
                wrap_mode = Pango.WrapMode.WORD_CHAR,
                justify = Gtk.Justification.CENTER
            };
            lbl.add_css_class ("mz-muted");
            if (fill_height) {
                lbl.vexpand = true;
                lbl.valign = Gtk.Align.CENTER;
                lbl.margin_top = 48;
                lbl.margin_bottom = 48;
            } else {
                lbl.margin_top = 25;
                lbl.margin_bottom = 25;
            }
            return lbl;
        }

        /** 构建统一的列表错误占位视图（图标 + 文案 + 可选重试按钮），供发现/曲库/播客/电台四页复用。 */
        public static Gtk.Box make_error_box (string msg, owned RowAction? on_retry = null) {
            var wrap = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            wrap.halign = Gtk.Align.CENTER;
            wrap.margin_top = 48;
            wrap.margin_bottom = 48;

            var icon = new Gtk.Image.from_icon_name ("mz-alert-symbolic");
            icon.pixel_size = 32;
            icon.add_css_class ("mz-err-icon");
            wrap.append (icon);

            var lbl = new Gtk.Label (msg);
            lbl.add_css_class ("mz-muted");
            lbl.wrap = true;
            lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
            lbl.justify = Gtk.Justification.CENTER;
            wrap.append (lbl);

            if (on_retry != null) {
                var btn = new Gtk.Button.with_label (tr ("重试", "Retry"));
                btn.add_css_class ("mz-btn-primary");
                btn.add_css_class ("mz-err-retry");
                btn.halign = Gtk.Align.CENTER;
                btn.clicked.connect (() => on_retry ());
                wrap.append (btn);
            }
            return wrap;
        }
    }
}

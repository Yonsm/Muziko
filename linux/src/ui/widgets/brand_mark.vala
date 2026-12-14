namespace Muziko {

    /**
     * Cairo 原生绘制「众乐乐」三音符品牌标志，颜色随当前主题强调色实时联动。
     */
    public class BrandMark : Gtk.DrawingArea {
        public BrandMark (int size) {
            set_content_width (size);
            set_content_height (size);
            hexpand = false;
            vexpand = false;
            halign = Gtk.Align.CENTER;
            valign = Gtk.Align.CENTER;
            set_draw_func (draw_mark);
            ThemeManager.shared ().theme_changed.connect (() => {
                queue_draw ();
            });
        }

        private void draw_mark (Gtk.DrawingArea area, Cairo.Context cr, int w, int h) {
            double s = (double) int.min (w, h) / 64.0;
            double ox = ((double) w - 64.0 * s) * 0.5;
            double oy = ((double) h - 64.0 * s) * 0.5;
            double r, g, b;
            ThemeManager.shared ().accent_rgb (out r, out g, out b);
            cr.set_source_rgb (r, g, b);
            cr.translate (ox, oy);
            cr.scale (s, s);

            // 1. 上方单音符（符干与符头无缝相切 + 收尖弯旗，完全对标 macOS MuzikoBrandGlyph）
            cr.move_to (33.15, 23.1);
            cr.line_to (33.15, 10.0);
            cr.curve_to (33.15, 8.85, 34.1, 8.05, 35.2, 8.35);
            cr.curve_to (39.45, 9.5, 43.35, 12.4, 44.5, 16.5);
            cr.curve_to (44.72, 17.28, 43.98, 17.88, 43.28, 17.46);
            cr.curve_to (41.13, 16.14, 38.63, 15.14, 36.35, 14.8);
            cr.line_to (36.35, 23.1);
            cr.close_path ();
            cr.fill ();

            // 2. 下方双连音符（平行斜连梁 + 内角柔化 + 无缝相切符干）
            cr.move_to (22.55, 48.9);
            cr.line_to (22.55, 35.9);
            cr.curve_to (22.55, 34.85, 23.3, 33.95, 24.33, 33.78);
            cr.line_to (45.58, 30.63);
            cr.curve_to (46.76, 30.45, 47.75, 31.37, 47.75, 32.57);
            cr.line_to (47.75, 45.7);
            cr.line_to (44.55, 45.7);
            cr.line_to (44.55, 36.9);
            cr.curve_to (44.55, 36.44, 44.15, 36.08, 43.69, 36.15);
            cr.line_to (26.45, 38.7);
            cr.curve_to (26.05, 38.76, 25.75, 39.1, 25.75, 39.51);
            cr.line_to (25.75, 48.9);
            cr.close_path ();
            cr.fill ();

            // 3. 三个倾斜椭圆符头（rotate -19 deg，光学居中）
            draw_note_head (cr, 31.2, 23.6);
            draw_note_head (cr, 20.6, 49.4);
            draw_note_head (cr, 42.6, 46.2);
        }

        private static void draw_note_head (Cairo.Context cr, double cx, double cy) {
            cr.save ();
            cr.translate (cx, cy);
            cr.rotate (-19.0 * Math.PI / 180.0);
            cr.scale (5.3, 3.9);
            cr.arc (0.0, 0.0, 1.0, 0.0, 2.0 * Math.PI);
            cr.fill ();
            cr.restore ();
        }
    }
}

namespace Muziko {

    /**
     * Cairo 原生绘制「众乐乐」三音符品牌标志，颜色随当前主题强调色实时联动。
     */
    public class BrandMark : Gtk.DrawingArea {
        public BrandMark (int size) {
            set_content_width (size);
            set_content_height (size);
            halign = Gtk.Align.CENTER;
            valign = Gtk.Align.CENTER;
            set_draw_func (draw_mark);
            ThemeManager.shared ().theme_changed.connect (() => {
                queue_draw ();
            });
        }

        private void draw_mark (Gtk.DrawingArea area, Cairo.Context cr, int w, int h) {
            double s = (double) int.min (w, h) / 64.0;
            double r, g, b;
            ThemeManager.shared ().accent_rgb (out r, out g, out b);
            cr.set_source_rgb (r, g, b);
            cr.scale (s, s);
            cr.translate (2.4, 0.4);

            // 上方独立八分音符
            cr.rectangle (32.4, 9.5, 3.0, 14.5);
            cr.fill ();
            cr.move_to (34.5, 9.5);
            cr.curve_to (39.0, 10.8, 41.5, 13.0, 42.0, 16.5);
            cr.line_to (39.2, 16.0);
            cr.curve_to (38.0, 14.0, 36.2, 13.0, 34.5, 12.6);
            cr.close_path ();
            cr.fill ();
            draw_note_head (cr, 29.4, 23.8);

            // 下方双十六分连音符
            cr.move_to (21.4, 34.8);
            cr.line_to (44.5, 31.0);
            cr.line_to (44.5, 34.8);
            cr.line_to (24.4, 38.0);
            cr.close_path ();
            cr.fill ();
            cr.rectangle (21.4, 35.0, 3.0, 14.0);
            cr.rectangle (41.5, 31.8, 3.0, 14.6);
            cr.fill ();
            draw_note_head (cr, 18.6, 49.1);
            draw_note_head (cr, 39.8, 46.4);
        }

        private static void draw_note_head (Cairo.Context cr, double cx, double cy) {
            cr.save ();
            cr.translate (cx, cy);
            cr.rotate (-18.0 * Math.PI / 180.0);
            cr.scale (5.1, 3.8);
            cr.arc (0.0, 0.0, 1.0, 0.0, 2.0 * Math.PI);
            cr.fill ();
            cr.restore ();
        }
    }
}

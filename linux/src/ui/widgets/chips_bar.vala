namespace Muziko {

    public class ChipItem : Object {
        public string id { get; set; default = ""; }
        public string label { get; set; default = ""; }
        public bool active { get; set; default = false; }

        public ChipItem (string id, string label, bool active = false) {
            this.id = id;
            this.label = label;
            this.active = active;
        }
    }

    /**
     * 全局横向胶囊滚动条控件（对齐 macOS ShellHScrollChips）：
     * - 全宽滚动区域，左右箭头悬浮覆盖不挤压布局
     * - 两侧 28px 边缘羽化渐变（仅在对应方向可滚时显示）
     * - 仅在悬停且对应方向可滚时淡入左右翻页按钮，点击平滑滚动 ±220px
     */
    public class ChipsBar : Gtk.Box {
        private Gtk.Overlay overlay;
        private Gtk.Box inner;
        private Gtk.ScrolledWindow scroller;
        private Gtk.Box? fade_l = null;
        private Gtk.Box? fade_r = null;
        private Gtk.Button? btn_l = null;
        private Gtk.Button? btn_r = null;
        private Gtk.Widget? pending_active_btn = null;
        private uint scroll_tick_id = 0;
        private bool hovered = false;

        public signal void item_selected (string id);

        public ChipsBar (bool show_arrows = true) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 0);
            hexpand = true;

            overlay = new Gtk.Overlay () { hexpand = true };
            inner = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            scroller = new Gtk.ScrolledWindow ();
            scroller.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
            scroller.vscrollbar_policy = Gtk.PolicyType.NEVER;
            scroller.hexpand = true;
            scroller.child = inner;
            overlay.child = scroller;
            append (overlay);

            var wheel = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL | Gtk.EventControllerScrollFlags.HORIZONTAL);
            wheel.scroll.connect ((dx, dy) => {
                if (is_skeleton) return false;
                var adj = scroller.hadjustment;
                if (adj.upper <= adj.page_size + 2.0) return false;
                double delta = (dy != 0.0 && dx == 0.0) ? dy : dx;
                if (delta == 0.0) return false;
                cancel_scroll_anim ();
                adj.value = (adj.value + delta * 48.0).clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                return true;
            });
            scroller.add_controller (wheel);

            // 左右 28px 边缘羽化遮罩（穿透点击）
            fade_l = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) {
                width_request = 28,
                halign = Gtk.Align.START,
                vexpand = true,
                can_target = false,
                visible = false
            };
            fade_l.add_css_class ("mz-chip-fade-l");
            overlay.add_overlay (fade_l);

            fade_r = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) {
                width_request = 28,
                halign = Gtk.Align.END,
                vexpand = true,
                can_target = false,
                visible = false
            };
            fade_r.add_css_class ("mz-chip-fade-r");
            overlay.add_overlay (fade_r);

            if (show_arrows) {
                btn_l = new Gtk.Button.from_icon_name ("mz-chev-l-symbolic");
                btn_l.add_css_class ("mz-chip-arrow");
                btn_l.halign = Gtk.Align.START;
                btn_l.valign = Gtk.Align.CENTER;
                btn_l.margin_start = 2;
                btn_l.can_target = false;
                btn_l.tooltip_text = tr ("向左翻页", "Scroll Left");
                btn_l.clicked.connect (() => {
                    var adj = scroller.hadjustment;
                    animate_scroll_to (double.max (adj.lower, adj.value - 220.0));
                });
                overlay.add_overlay (btn_l);

                btn_r = new Gtk.Button.from_icon_name ("mz-chev-r-symbolic");
                btn_r.add_css_class ("mz-chip-arrow");
                btn_r.halign = Gtk.Align.END;
                btn_r.valign = Gtk.Align.CENTER;
                btn_r.margin_end = 2;
                btn_r.can_target = false;
                btn_r.tooltip_text = tr ("向右翻页", "Scroll Right");
                btn_r.clicked.connect (() => {
                    var adj = scroller.hadjustment;
                    double max_v = double.max (adj.lower, adj.upper - adj.page_size);
                    animate_scroll_to (double.min (max_v, adj.value + 220.0));
                });
                overlay.add_overlay (btn_r);

                var motion = new Gtk.EventControllerMotion ();
                motion.enter.connect (() => { hovered = true; sync_overlays (); });
                motion.leave.connect (() => { hovered = false; sync_overlays (); });
                add_controller (motion);
            }

            scroller.hadjustment.value_changed.connect (sync_overlays);
            scroller.hadjustment.changed.connect (() => {
                sync_overlays ();
                flush_pending_active ();
            });
            sync_overlays ();
        }

        // 依据滚动范围、当前位置与悬停状态同步两侧羽化与悬浮箭头。
        private void sync_overlays () {
            if (is_skeleton) return;
            var adj = scroller.hadjustment;
            double max_v = adj.upper - adj.page_size;
            bool can_l = max_v > 2.0 && adj.value > 2.0;
            bool can_r = max_v > 2.0 && adj.value < max_v - 2.0;
            if (fade_l != null) fade_l.visible = can_l;
            if (fade_r != null) fade_r.visible = can_r;
            if (btn_l != null) {
                bool show_l = hovered && can_l;
                if (show_l) btn_l.add_css_class ("visible");
                else btn_l.remove_css_class ("visible");
                btn_l.can_target = show_l;
            }
            if (btn_r != null) {
                bool show_r = hovered && can_r;
                if (show_r) btn_r.add_css_class ("visible");
                else btn_r.remove_css_class ("visible");
                btn_r.can_target = show_r;
            }
        }

        private void cancel_scroll_anim () {
            if (scroll_tick_id != 0) {
                scroller.remove_tick_callback (scroll_tick_id);
                scroll_tick_id = 0;
            }
        }

        private void animate_scroll_to (double target, bool animate = true) {
            var adj = scroller.hadjustment;
            double clamped = target.clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
            double from = adj.value;
            if ((clamped - from).abs () < 0.5) return;
            cancel_scroll_anim ();
            if (!animate || !scroller.get_mapped ()) {
                adj.value = clamped;
                return;
            }
            int64 start_us = 0;
            scroll_tick_id = scroller.add_tick_callback ((w, clock) => {
                int64 now = clock.get_frame_time ();
                if (start_us == 0) start_us = now;
                double t = ((double) (now - start_us) / 180000.0).clamp (0.0, 1.0);
                var a = scroller.hadjustment;
                double to = clamped.clamp (a.lower, double.max (a.lower, a.upper - a.page_size));
                a.value = from + (to - from) * (1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t));
                if (t < 1.0) return Source.CONTINUE;
                scroll_tick_id = 0;
                return Source.REMOVE;
            });
        }

        private bool ensure_visible (Gtk.Widget btn, bool animate = true) {
            Graphene.Rect bounds = Graphene.Rect.zero ();
            var adj = scroller.hadjustment;
            double page = adj.page_size;
            if (btn.parent != inner || page <= 0.0 || !btn.compute_bounds (inner, out bounds) || bounds.size.width <= 0.0f) return false;
            double max_v = double.max (adj.lower, adj.upper - page);
            if (max_v <= adj.lower + 1.0) return true;
            double cur = adj.value, l = bounds.origin.x - 16.0, r = bounds.origin.x + bounds.size.width + 16.0;
            double target = l < cur ? double.max (adj.lower, l) : (r > cur + page ? double.min (max_v, r - page) : cur);
            animate_scroll_to (target, animate);
            return true;
        }

        private void flush_pending_active () {
            if (pending_active_btn != null && (pending_active_btn.parent != inner || ensure_visible (pending_active_btn, true))) {
                pending_active_btn = null;
            }
        }

        public static void append_category_chips (GenericArray<ChipItem> items, GenericArray<string> raw_cats, int total, ref string active_cat, bool allow_active = true, int min_cats = 1) {
            var cats = new GenericArray<string> ();
            var counts = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < raw_cats.length; i++) {
                var c = raw_cats[i];
                if (c.length == 0) continue;
                if (!counts.contains (c)) cats.add (c);
                counts.insert (c, counts.lookup (c) + 1);
            }
            if (active_cat.length > 0 && (cats.length < min_cats || !counts.contains (active_cat))) active_cat = "";
            if (cats.length < min_cats) return;
            items.add (new ChipItem ("", tr (@"全部 ($total)", @"All ($total)"), allow_active && active_cat.length == 0));
            for (int i = 0; i < cats.length; i++) {
                var c = cats[i];
                int n = counts.lookup (c);
                if (n > 0) items.add (new ChipItem (c, @"$c ($n)", allow_active && active_cat == c));
            }
        }

        private bool is_skeleton = false;

        private void clear_chips () {
            cancel_scroll_anim ();
            pending_active_btn = null;
            Gtk.Widget? child = inner.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                inner.remove (child);
                child = next;
            }
        }

        public void show_skeleton () {
            is_skeleton = true;
            visible = true;
            clear_chips ();
            scroller.hadjustment.value = 0.0;
            int[] sw = { 64, 82, 68, 76, 60 };
            for (int i = 0; i < 24; i++) {
                var sk = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) {
                    width_request = sw[i % 5],
                    height_request = 36,
                    can_target = false,
                    focusable = false
                };
                sk.add_css_class ("mz-chip");
                sk.add_css_class ("skel");
                inner.append (sk);
            }
            if (fade_l != null) fade_l.visible = false;
            if (fade_r != null) fade_r.visible = true;
            if (btn_l != null) { btn_l.remove_css_class ("visible"); btn_l.can_target = false; }
            if (btn_r != null) { btn_r.remove_css_class ("visible"); btn_r.can_target = false; }
        }

        public void set_items (GenericArray<ChipItem> items) {
            is_skeleton = false;
            clear_chips ();
            Gtk.Widget? active_btn = null;
            for (int i = 0; i < items.length; i++) {
                var item = items[i];
                var btn = new Gtk.Button.with_label (item.label);
                btn.add_css_class ("mz-chip");
                if (item.active) {
                    btn.add_css_class ("active");
                    active_btn = btn;
                }
                string target_id = item.id;
                btn.clicked.connect (() => {
                    ensure_visible (btn, true);
                    item_selected (target_id);
                });
                inner.append (btn);
            }
            sync_overlays ();
            if (active_btn != null) {
                pending_active_btn = active_btn;
                Idle.add (() => {
                    flush_pending_active ();
                    return Source.REMOVE;
                });
            }
        }
    }
}

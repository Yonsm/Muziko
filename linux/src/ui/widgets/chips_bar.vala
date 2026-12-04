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
     * 横向胶囊条组件，支持左右翻页箭头，用于官方榜单与分类筛选。
     */
    public class ChipsBar : Gtk.Box {
        private Gtk.Box inner;
        private Gtk.ScrolledWindow scroller;
        private Gtk.Button? btn_l = null;
        private Gtk.Button? btn_r = null;
        private Gtk.Widget? pending_active_btn = null;
        private uint scroll_tick_id = 0;

        public signal void item_selected (string id);
        public signal void item_secondary_clicked (string id, Gtk.Widget anchor);

        public ChipsBar (bool show_arrows = true) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 6);
            hexpand = true;

            inner = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            scroller = new Gtk.ScrolledWindow ();
            scroller.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
            scroller.vscrollbar_policy = Gtk.PolicyType.NEVER;
            scroller.hexpand = true;
            scroller.child = inner;

            var wheel = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL | Gtk.EventControllerScrollFlags.HORIZONTAL);
            wheel.scroll.connect ((dx, dy) => {
                var adj = scroller.hadjustment;
                if (adj.upper <= adj.page_size + 2.0) return false;
                double delta = (dy != 0.0 && dx == 0.0) ? dy : dx;
                if (delta == 0.0) return false;
                cancel_scroll_anim ();
                adj.value = (adj.value + delta * 48.0).clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                return true;
            });
            scroller.add_controller (wheel);

            if (show_arrows) {
                btn_l = new Gtk.Button.from_icon_name ("mz-chev-l-symbolic");
                btn_l.add_css_class ("mz-chip-arrow");
                btn_l.tooltip_text = "向左翻页";
                btn_l.clicked.connect (() => {
                    cancel_scroll_anim ();
                    var adj = scroller.hadjustment;
                    adj.value = double.max (adj.lower, adj.value - 220.0);
                });
                append (btn_l);
            }

            append (scroller);

            if (show_arrows) {
                btn_r = new Gtk.Button.from_icon_name ("mz-chev-r-symbolic");
                btn_r.add_css_class ("mz-chip-arrow");
                btn_r.tooltip_text = "向右翻页";
                btn_r.clicked.connect (() => {
                    cancel_scroll_anim ();
                    var adj = scroller.hadjustment;
                    double max_v = double.max (adj.lower, adj.upper - adj.page_size);
                    adj.value = double.min (max_v, adj.value + 220.0);
                });
                append (btn_r);
                scroller.hadjustment.value_changed.connect (sync_arrows);
                sync_arrows ();
            }
            scroller.hadjustment.changed.connect (() => {
                sync_arrows ();
                flush_pending_active ();
            });
        }

        // 依据滚动范围与位置同步左右箭头可见性。
        private void sync_arrows () {
            var adj = scroller.hadjustment;
            double max_v = adj.upper - adj.page_size;
            if (btn_l != null) btn_l.visible = max_v > 2.0 && adj.value > 2.0;
            if (btn_r != null) btn_r.visible = max_v > 2.0 && adj.value < max_v - 2.0;
        }

        private void cancel_scroll_anim () {
            if (scroll_tick_id != 0) {
                scroller.remove_tick_callback (scroll_tick_id);
                scroll_tick_id = 0;
            }
        }

        private bool ensure_visible (Gtk.Widget btn, bool animate = true) {
            Graphene.Rect bounds;
            var adj = scroller.hadjustment;
            double page = adj.page_size;
            if (btn.parent != inner || page <= 0.0 || !btn.compute_bounds (inner, out bounds) || bounds.size.width <= 0.0f) return false;
            double max_v = double.max (adj.lower, adj.upper - page);
            if (max_v <= adj.lower + 1.0) return true;
            double cur = adj.value, l = bounds.origin.x - 12.0, r = bounds.origin.x + bounds.size.width + 12.0;
            double target = l < cur ? double.max (adj.lower, l) : (r > cur + page ? double.min (max_v, r - page) : cur);
            if ((target - cur).abs () < 0.5) return true;
            cancel_scroll_anim ();
            if (!animate || !scroller.get_mapped ()) { adj.value = target; return true; }
            double from = cur;
            int64 start_us = 0;
            scroll_tick_id = scroller.add_tick_callback ((w, clock) => {
                int64 now = clock.get_frame_time ();
                if (start_us == 0) start_us = now;
                double t = ((double) (now - start_us) / 160000.0).clamp (0.0, 1.0);
                var a = scroller.hadjustment;
                double to = target.clamp (a.lower, double.max (a.lower, a.upper - a.page_size));
                a.value = from + (to - from) * (1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t));
                if (t < 1.0) return Source.CONTINUE;
                scroll_tick_id = 0;
                return Source.REMOVE;
            });
            return true;
        }

        private void flush_pending_active () {
            if (pending_active_btn != null && (pending_active_btn.parent != inner || ensure_visible (pending_active_btn, true))) {
                pending_active_btn = null;
            }
        }

        public void set_items (GenericArray<ChipItem> items) {
            cancel_scroll_anim ();
            pending_active_btn = null;
            Gtk.Widget? child = inner.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                inner.remove (child);
                child = next;
            }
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
                var rclick = new Gtk.GestureClick ();
                rclick.button = Gdk.BUTTON_SECONDARY;
                rclick.pressed.connect (() => item_secondary_clicked (target_id, btn));
                btn.add_controller (rclick);
                inner.append (btn);
            }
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

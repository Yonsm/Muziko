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

        public signal void item_selected (string id);
        public signal void item_secondary_clicked (string id, Gtk.Widget anchor);

        public ChipsBar (bool show_arrows = true, bool segmented = false) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 6);
            hexpand = true;

            inner = new Gtk.Box (Gtk.Orientation.HORIZONTAL, segmented ? 4 : 8);
            if (segmented) inner.add_css_class ("mz-seg-box");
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
                adj.value = (adj.value + delta * 48.0).clamp (adj.lower, double.max (adj.lower, adj.upper - adj.page_size));
                return true;
            });
            scroller.add_controller (wheel);

            if (show_arrows) {
                btn_l = new Gtk.Button.from_icon_name ("mz-chev-l-symbolic");
                btn_l.add_css_class ("mz-chip-arrow");
                btn_l.tooltip_text = "向左翻页";
                btn_l.clicked.connect (() => {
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
                    var adj = scroller.hadjustment;
                    double max_v = double.max (adj.lower, adj.upper - adj.page_size);
                    adj.value = double.min (max_v, adj.value + 220.0);
                });
                append (btn_r);
                scroller.hadjustment.changed.connect (sync_arrows);
                scroller.hadjustment.value_changed.connect (sync_arrows);
                sync_arrows ();
            }
        }

        // 依据滚动范围与位置同步左右箭头可见性。
        private void sync_arrows () {
            var adj = scroller.hadjustment;
            double max_v = adj.upper - adj.page_size;
            if (btn_l != null) btn_l.visible = max_v > 2.0 && adj.value > 2.0;
            if (btn_r != null) btn_r.visible = max_v > 2.0 && adj.value < max_v - 2.0;
        }

        public void set_items (GenericArray<ChipItem> items) {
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
                    item_selected (target_id);
                });
                var rclick = new Gtk.GestureClick ();
                rclick.button = 3;
                rclick.pressed.connect (() => {
                    item_secondary_clicked (target_id, btn);
                });
                btn.add_controller (rclick);
                inner.append (btn);
            }
            if (active_btn != null) {
                Idle.add (() => {
                    Graphene.Rect bounds;
                    if (active_btn.compute_bounds (inner, out bounds)) {
                        var adj = scroller.hadjustment;
                        double l = bounds.origin.x - 12.0;
                        double r = bounds.origin.x + bounds.size.width + 12.0;
                        if (l < adj.value) adj.value = double.max (adj.lower, l);
                        else if (r > adj.value + adj.page_size) adj.value = double.min (adj.upper - adj.page_size, r - adj.page_size);
                    }
                    return Source.REMOVE;
                });
            }
        }
    }
}

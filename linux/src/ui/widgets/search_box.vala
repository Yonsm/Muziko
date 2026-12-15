namespace Muziko {

    /**
     * 对标 macOS / Web 的统一搜索框：
     * - 空内容时：右侧显示放大镜图标；聚焦/点击时弹出搜索历史下拉列表（对标 macOS ShellSearchFieldView）
     * - 有内容时：框内右侧显示「×」清除按钮 + 主题色回车提交按钮，并自动收起历史下拉
     */
    public class SearchBox : Gtk.Box {
        private Gtk.Entry entry;
        private Gtk.Image ico_search;
        private Gtk.Button btn_clear;
        private Gtk.Button btn_submit;

        private Gtk.Popover hist_pop;
        private Gtk.Box hist_list;
        private GenericArray<string> history_items = new GenericArray<string> ();
        private bool hist_pop_unparented = false;
        private uint blur_timer_id = 0;

        public string text {
            get { return entry.text; }
            set { entry.text = value; }
        }

        public string placeholder_text {
            get { return entry.placeholder_text ?? ""; }
            set { entry.placeholder_text = value; }
        }

        public signal void activate ();
        public signal void search_changed ();
        public signal void history_selected (string kw);
        public signal void clear_history_requested ();

        public override void size_allocate (int width, int height, int baseline) {
            base.size_allocate (width, height, baseline);
            if (hist_pop != null && !hist_pop_unparented && hist_pop.visible) {
                hist_pop.present ();
            }
        }

        public override void dispose () {
            if (blur_timer_id > 0) {
                Source.remove (blur_timer_id);
                blur_timer_id = 0;
            }
            if (!hist_pop_unparented) {
                hist_pop_unparented = true;
                hist_pop.unparent ();
            }
            base.dispose ();
        }

        public SearchBox (string placeholder = "") {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 4);
            add_css_class ("mz-search-entry");
            hexpand = true;

            entry = new Gtk.Entry ();
            entry.has_frame = false;
            entry.width_chars = 6;
            entry.hexpand = true;
            entry.valign = Gtk.Align.CENTER;
            entry.placeholder_text = placeholder;
            entry.add_css_class ("mz-search-input");
            entry.changed.connect (() => {
                if (entry.text.length > 0 && hist_pop.visible) hist_pop.popdown ();
                sync_actions ();
                search_changed ();
            });
            entry.activate.connect (() => {
                if (hist_pop.visible) hist_pop.popdown ();
                activate ();
            });

            var focus_ctrl = new Gtk.EventControllerFocus ();
            focus_ctrl.enter.connect (() => {
                if (blur_timer_id > 0) {
                    Source.remove (blur_timer_id);
                    blur_timer_id = 0;
                }
                maybe_popup_history ();
            });
            focus_ctrl.leave.connect (() => {
                if (blur_timer_id > 0) Source.remove (blur_timer_id);
                blur_timer_id = Timeout.add (140, () => {
                    blur_timer_id = 0;
                    if (!entry.has_focus && hist_pop.visible) {
                        hist_pop.popdown ();
                    }
                    return Source.REMOVE;
                });
            });
            entry.add_controller (focus_ctrl);

            var key_ctrl = new Gtk.EventControllerKey ();
            key_ctrl.key_pressed.connect ((keyval, keycode, state) => {
                if (keyval == Gdk.Key.Escape && hist_pop.visible) {
                    hist_pop.popdown ();
                    return true;
                }
                return false;
            });
            entry.add_controller (key_ctrl);

            var click_ctrl = new Gtk.GestureClick ();
            click_ctrl.button = Gdk.BUTTON_PRIMARY;
            click_ctrl.propagation_phase = Gtk.PropagationPhase.CAPTURE;
            click_ctrl.pressed.connect (() => {
                Idle.add (() => {
                    maybe_popup_history ();
                    return Source.REMOVE;
                });
            });
            entry.add_controller (click_ctrl);

            append (entry);

            ico_search = new Gtk.Image.from_icon_name ("mz-search-symbolic");
            ico_search.pixel_size = 15;
            ico_search.valign = Gtk.Align.CENTER;
            ico_search.add_css_class ("mz-search-icon");
            append (ico_search);

            btn_clear = new Gtk.Button.from_icon_name ("mz-close-symbolic");
            btn_clear.valign = Gtk.Align.CENTER;
            btn_clear.tooltip_text = tr ("清空", "Clear");
            btn_clear.add_css_class ("mz-search-clear");
            btn_clear.visible = false;
            btn_clear.clicked.connect (() => {
                entry.text = "";
                entry.grab_focus ();
                maybe_popup_history ();
            });
            append (btn_clear);

            btn_submit = new Gtk.Button.from_icon_name ("mz-return-symbolic");
            btn_submit.valign = Gtk.Align.CENTER;
            btn_submit.tooltip_text = tr ("搜索", "Search");
            btn_submit.add_css_class ("mz-search-submit");
            btn_submit.visible = false;
            btn_submit.clicked.connect (() => {
                if (hist_pop.visible) hist_pop.popdown ();
                activate ();
            });
            append (btn_submit);

            hist_pop = new Gtk.Popover ();
            hist_pop.set_parent (this);
            hist_pop.autohide = false;
            hist_pop.has_arrow = false;
            hist_pop.position = Gtk.PositionType.BOTTOM;
            hist_pop.add_css_class ("mz-search-hist-pop");
            hist_list = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            hist_list.margin_top = 4;
            hist_list.margin_bottom = 4;
            hist_list.margin_start = 4;
            hist_list.margin_end = 4;
            hist_pop.child = hist_list;

            sync_actions ();
        }

        public void set_history (GenericArray<string> items) {
            history_items = new GenericArray<string> ();
            for (int i = 0; i < items.length; i++) {
                history_items.add (items[i]);
            }
            rebuild_history_popover ();
            if (history_items.length == 0 && hist_pop.visible) {
                hist_pop.popdown ();
            }
        }

        private void rebuild_history_popover () {
            TrackRow.clear_box (hist_list);
            if (history_items.length == 0) return;
            for (int i = 0; i < history_items.length; i++) {
                string kw = history_items[i];
                var btn = TrackRow.make_menu_btn (kw, false, "document-open-recent-symbolic");
                btn.clicked.connect (() => {
                    hist_pop.popdown ();
                    entry.text = kw;
                    history_selected (kw);
                });
                hist_list.append (btn);
            }
            hist_list.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
            var btn_clr = TrackRow.make_menu_btn (tr ("清空历史", "Clear History"), true, "mz-trash-symbolic");
            btn_clr.clicked.connect (() => {
                hist_pop.popdown ();
                clear_history_requested ();
            });
            hist_list.append (btn_clr);
        }

        private void maybe_popup_history () {
            if (entry.text.length > 0 || history_items.length == 0 || !get_mapped ()) return;
            int w = get_width ();
            hist_list.width_request = int.max (220, w - 16);
            if (!hist_pop.visible) hist_pop.popup ();
            hist_pop.present ();
        }

        private void sync_actions () {
            bool has_text = entry.text.length > 0;
            ico_search.visible = !has_text;
            btn_clear.visible = has_text;
            btn_submit.visible = has_text;
        }

        public new bool grab_focus () {
            return entry.grab_focus ();
        }
    }
}

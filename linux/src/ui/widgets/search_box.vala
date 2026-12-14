namespace Muziko {

    /**
     * 对标 macOS / Web 的统一搜索框：
     * - 空内容时：右侧显示放大镜图标
     * - 有内容时：框内右侧显示「×」清除按钮 + 主题色回车提交按钮
     */
    public class SearchBox : Gtk.Box {
        private Gtk.Entry entry;
        private Gtk.Image ico_search;
        private Gtk.Button btn_clear;
        private Gtk.Button btn_submit;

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

        public SearchBox (string placeholder = "") {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 4);
            add_css_class ("mz-search-entry");
            hexpand = true;

            entry = new Gtk.Entry ();
            entry.has_frame = false;
            entry.hexpand = true;
            entry.valign = Gtk.Align.CENTER;
            entry.placeholder_text = placeholder;
            entry.add_css_class ("mz-search-input");
            entry.changed.connect (() => {
                sync_actions ();
                search_changed ();
            });
            entry.activate.connect (() => activate ());
            append (entry);

            ico_search = new Gtk.Image.from_icon_name ("mz-search-symbolic");
            ico_search.pixel_size = 15;
            ico_search.valign = Gtk.Align.CENTER;
            ico_search.add_css_class ("mz-search-icon");
            append (ico_search);

            btn_clear = new Gtk.Button.from_icon_name ("mz-close-symbolic");
            btn_clear.valign = Gtk.Align.CENTER;
            btn_clear.tooltip_text = "清空";
            btn_clear.add_css_class ("mz-search-clear");
            btn_clear.visible = false;
            btn_clear.clicked.connect (() => {
                entry.text = "";
                entry.grab_focus ();
            });
            append (btn_clear);

            btn_submit = new Gtk.Button.from_icon_name ("mz-return-symbolic");
            btn_submit.valign = Gtk.Align.CENTER;
            btn_submit.tooltip_text = "搜索";
            btn_submit.add_css_class ("mz-search-submit");
            btn_submit.visible = false;
            btn_submit.clicked.connect (() => activate ());
            append (btn_submit);

            sync_actions ();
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

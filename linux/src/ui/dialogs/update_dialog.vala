namespace Muziko {

    public class UpdateDialog : Gtk.Window {
        public signal void version_ignored (string version);

        private PlaybackController controller;
        private UpdateInfo info;

        public UpdateDialog (
            Gtk.Window parent,
            PlaybackController ctrl,
            UpdateInfo update_info
        ) {
            Object (
                transient_for: parent,
                modal: true,
                title: tr ("发现新版本", "Update Available")
            );
            prepare_modal_window (this, parent, 520);
            this.controller = ctrl;
            this.info = update_info;

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (tr ("发现新版本", "Update Available"), () => close ()));

            var inner = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            inner.margin_top = 8;
            inner.margin_bottom = 20;
            inner.margin_start = 22;
            inner.margin_end = 22;

            var ver_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            ver_card.add_css_class ("mz-card");

            var cur_ver = info.normalized_current_version ();
            var lat_ver = info.normalized_latest_version ();

            var ver_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            ver_row.valign = Gtk.Align.CENTER;

            var lbl_ver_title = new Gtk.Label (tr ("版本对比", "Version"));
            lbl_ver_title.xalign = 0.0f;
            lbl_ver_title.hexpand = true;
            lbl_ver_title.add_css_class ("mz-row-sub");
            ver_row.append (lbl_ver_title);

            var lbl_cur = new Gtk.Label (cur_ver.length > 0 ? @"v$cur_ver" : "—");
            lbl_cur.add_css_class ("mz-stat-val");
            lbl_cur.add_css_class ("mz-muted");
            ver_row.append (lbl_cur);

            var lbl_arrow = new Gtk.Label ("→");
            lbl_arrow.add_css_class ("mz-muted");
            ver_row.append (lbl_arrow);

            var lbl_lat = new Gtk.Label (lat_ver.length > 0 ? @"v$lat_ver" : "—");
            lbl_lat.add_css_class ("mz-update-ver-pill");
            ver_row.append (lbl_lat);

            ver_card.append (ver_row);

            var meta_parts = new GenericArray<string> ();
            var asset_name = info.asset_name.strip ();
            if (asset_name.length > 0) meta_parts.add (asset_name);
            var size_text = format_asset_size (info.asset_size);
            if (size_text.length > 0) meta_parts.add (size_text);
            var pub_date = format_pub_date (info.published_at);
            if (pub_date.length > 0) meta_parts.add (pub_date);

            if (meta_parts.length > 0) {
                var sb = new StringBuilder ();
                for (int i = 0; i < meta_parts.length; i++) {
                    if (i > 0) sb.append (" · ");
                    sb.append (meta_parts[i]);
                }
                var meta_lbl = new Gtk.Label (sb.str);
                meta_lbl.xalign = 0.0f;
                meta_lbl.ellipsize = Pango.EllipsizeMode.MIDDLE;
                meta_lbl.add_css_class ("mz-row-sub");
                meta_lbl.add_css_class ("mz-muted");
                ver_card.append (meta_lbl);
            }

            inner.append (ver_card);

            var notes_sec_lbl = new Gtk.Label (tr ("更新日志", "Release Notes"));
            notes_sec_lbl.xalign = 0.0f;
            notes_sec_lbl.add_css_class ("mz-muted");
            inner.append (notes_sec_lbl);

            var notes_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            notes_card.add_css_class ("mz-card");
            notes_card.add_css_class ("mz-update-notes-card");

            var notes_text = info.release_notes.strip ();
            var notes_lbl = new Gtk.Label (
                notes_text.length > 0 ? notes_text : tr ("暂无更新说明", "No release notes provided.")
            );
            notes_lbl.xalign = 0.0f;
            notes_lbl.yalign = 0.0f;
            notes_lbl.wrap = true;
            notes_lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
            notes_lbl.selectable = true;
            notes_lbl.hexpand = true;
            notes_lbl.add_css_class ("mz-update-notes");

            var notes_scroll = new Gtk.ScrolledWindow () {
                hscrollbar_policy = Gtk.PolicyType.NEVER,
                vscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
                min_content_height = 140,
                max_content_height = 280,
                vexpand = true
            };
            notes_scroll.child = notes_lbl;
            notes_card.append (notes_scroll);
            inner.append (notes_card);

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            actions.margin_top = 4;

            var btn_ignore = new Gtk.Button.with_label (tr ("忽略此版本", "Ignore This Version"));
            btn_ignore.add_css_class ("mz-btn-soft");
            btn_ignore.valign = Gtk.Align.CENTER;
            btn_ignore.sensitive = lat_ver.length > 0;
            btn_ignore.clicked.connect (() => {
                controller.user_store.set_ignored_update_version (info.latest_version);
                version_ignored (info.latest_version);
                controller.toast_requested (
                    tr (@"已忽略版本 v$lat_ver", @"Ignored version v$lat_ver"),
                    false
                );
                close ();
            });
            actions.append (btn_ignore);

            var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            spacer.hexpand = true;
            actions.append (spacer);

            var release_uri = info.release_url.strip ();
            var btn_release = new Gtk.Button.with_label (tr ("查看发布页", "Release Page"));
            btn_release.add_css_class ("mz-btn-soft");
            btn_release.valign = Gtk.Align.CENTER;
            btn_release.sensitive = release_uri.length > 0;
            btn_release.clicked.connect (() => {
                open_external_uri (this, release_uri);
            });
            actions.append (btn_release);

            var dl_uri = info.preferred_url ();
            var btn_download = new Gtk.Button.with_label (tr ("下载更新", "Download Update"));
            btn_download.add_css_class ("mz-btn-primary");
            btn_download.valign = Gtk.Align.CENTER;
            btn_download.sensitive = dl_uri.length > 0;
            btn_download.clicked.connect (() => {
                open_external_uri (this, dl_uri);
                controller.toast_requested (
                    tr ("已在浏览器中打开下载链接", "Opened download link in browser"),
                    false
                );
            });
            actions.append (btn_download);

            inner.append (actions);
            outer.append (inner);

            child = wrap_dialog_with_toast (this, outer, ctrl, 12);
        }

        private static string format_asset_size (int64 bytes) {
            if (bytes <= 0) return "";
            if (bytes >= 1024 * 1024) return "%.1f MB".printf ((double) bytes / (1024.0 * 1024.0));
            if (bytes >= 1024) return "%.1f KB".printf ((double) bytes / 1024.0);
            return @"$bytes B";
        }

        private static string format_pub_date (string raw) {
            var s = raw.strip ();
            if (s.length >= 10) return s.substring (0, 10);
            return s;
        }
    }
}

namespace Muziko {

    public class UpdateDialog : Gtk.Window {
        public signal void version_ignored ();

        public UpdateDialog (Gtk.Window parent, PlaybackController ctrl, UpdateInfo info) {
            Object (transient_for: parent, modal: true, title: tr ("发现新版本", "Update Available"));
            prepare_modal_window (this, parent, 520);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (tr ("发现新版本", "Update Available"), () => close ()));
            var inner = new Gtk.Box (Gtk.Orientation.VERTICAL, 14) { margin_top = 8, margin_bottom = 20, margin_start = 22, margin_end = 22 };

            string cur_ver = info.current_ver (), lat_ver = info.latest_ver ();
            var ver_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); ver_card.add_css_class ("mz-card");
            var ver_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10) { valign = Gtk.Align.CENTER };
            var lbl_title = new Gtk.Label (tr ("版本对比", "Version")) { xalign = 0.0f, hexpand = true }; lbl_title.add_css_class ("mz-row-sub");
            var lbl_cur = new Gtk.Label (cur_ver.length > 0 ? cur_ver : "—"); lbl_cur.add_css_class ("mz-stat-val"); lbl_cur.add_css_class ("mz-muted");
            var lbl_arrow = new Gtk.Label ("→"); lbl_arrow.add_css_class ("mz-muted");
            var lbl_lat = new Gtk.Label (lat_ver.length > 0 ? lat_ver : "—"); lbl_lat.add_css_class ("mz-update-ver-pill");
            ver_row.append (lbl_title); ver_row.append (lbl_cur); ver_row.append (lbl_arrow); ver_row.append (lbl_lat);
            ver_card.append (ver_row);

            var meta = build_meta (info);
            if (meta.length > 0) {
                var meta_lbl = new Gtk.Label (meta) { xalign = 0.0f, ellipsize = Pango.EllipsizeMode.MIDDLE };
                meta_lbl.add_css_class ("mz-row-sub"); meta_lbl.add_css_class ("mz-muted");
                ver_card.append (meta_lbl);
            }
            inner.append (ver_card);

            var notes_sec = new Gtk.Label (tr ("更新日志", "Release Notes")) { xalign = 0.0f }; notes_sec.add_css_class ("mz-muted");
            inner.append (notes_sec);
            var notes_text = info.release_notes.strip ();
            var notes_lbl = new Gtk.Label (null) {
                use_markup = true, xalign = 0.0f, yalign = 0.0f, wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, selectable = true, hexpand = true
            };
            notes_lbl.set_markup (notes_text.length > 0 ? markdown_to_pango (notes_text) : Markup.escape_text (tr ("暂无更新说明", "No release notes provided.")));
            notes_lbl.activate_link.connect ((uri) => {
                open_external_uri (this, uri);
                return true;
            });
            notes_lbl.add_css_class ("mz-update-notes");
            var notes_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            notes_card.add_css_class ("mz-card"); notes_card.add_css_class ("mz-update-notes-card");
            notes_card.append (new Gtk.ScrolledWindow () {
                hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
                min_content_height = 140, max_content_height = 280, vexpand = true, child = notes_lbl
            });
            inner.append (notes_card);

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { margin_top = 4 };
            var btn_ignore = make_btn (tr ("忽略此版本", "Ignore This Version"), "mz-btn-soft", lat_ver.length > 0);
            btn_ignore.clicked.connect (() => {
                ctrl.user_store.set_ignored_update_version (info.latest_version); version_ignored ();
                ctrl.toast_requested (tr (@"已忽略版本 $lat_ver", @"Ignored version $lat_ver"), false); close ();
            });
            string release_uri = info.release_url.strip (), dl_uri = info.preferred_url ();
            var btn_release = make_btn (tr ("查看发布页", "Release Page"), "mz-btn-soft", release_uri.length > 0);
            btn_release.clicked.connect (() => open_external_uri (this, release_uri));
            var btn_dl = make_btn (tr ("下载更新", "Download Update"), "mz-btn-primary", dl_uri.length > 0);
            btn_dl.clicked.connect (() => {
                open_external_uri (this, dl_uri);
                ctrl.toast_requested (tr ("已在浏览器中打开下载链接", "Opened download link in browser"), false);
            });
            actions.append (btn_ignore); actions.append (new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true });
            actions.append (btn_release); actions.append (btn_dl);
            inner.append (actions); outer.append (inner);
            child = wrap_dialog_with_toast (this, outer, ctrl, 12);
        }

        private static string markdown_to_pango (string md) {
            Regex? re_changelog = null, re_bold = null, re_code = null, re_head = null, re_link = null, re_url = null;
            try {
                re_changelog = new Regex ("(?i)\\bFull\\s+Changelog\\b");
                re_bold = new Regex ("\\*\\*([^*`\\n<>]+?)\\*\\*");
                re_code = new Regex ("`([^`\\n]+?)`");
                re_head = new Regex ("^#{1,6}\\s+(.+)$");
                re_link = new Regex ("\\[([^\\[\\]\\n<>]+?)\\]\\((https?://[^()\\s\\n<>]+)\\)");
                re_url = new Regex ("(?<![\">])(https?://[^\\s\\n<>\")]+)");
            } catch (RegexError e) {}
            string normalized = md.replace ("\r\n", "\n").replace ("\r", "\n");
            if (re_changelog != null) {
                try {
                    normalized = re_changelog.replace (normalized, -1, 0, tr ("完整变更记录", "Full Changelog"));
                } catch (RegexError e) {}
            }
            var sb = new StringBuilder ();
            var lines = normalized.split ("\n");
            for (int i = 0; i < lines.length; i++) {
                if (i > 0) sb.append_c ('\n');
                string raw = lines[i];
                string esc = Markup.escape_text (raw);
                string trim = esc.chug ();
                bool is_head = false;
                bool is_quote = false;
                if (re_head != null) {
                    MatchInfo mi;
                    if (re_head.match (trim, 0, out mi)) {
                        esc = mi.fetch (1) ?? trim;
                        is_head = true;
                    }
                }
                if (!is_head && (trim.has_prefix ("- ") || trim.has_prefix ("* "))) {
                    bool nested = raw.has_prefix ("  ") || raw.has_prefix ("\t");
                    esc = (nested ? "    ◦ " : "  • ") + trim.substring (2);
                } else if (!is_head && trim.has_prefix ("&gt; ")) {
                    esc = trim.substring (5);
                    is_quote = true;
                }
                try {
                    if (re_code != null) esc = re_code.replace (esc, -1, 0, "<tt>\\1</tt>");
                    if (re_bold != null) esc = re_bold.replace (esc, -1, 0, is_head ? "\\1" : "<b>\\1</b>");
                    if (re_link != null) esc = re_link.replace (esc, -1, 0, "<a href=\"\\2\">\\1</a>");
                    if (re_url != null) esc = re_url.replace (esc, -1, 0, "<a href=\"\\1\">\\1</a>");
                } catch (RegexError e) {}
                if (is_head) sb.append (@"<b>$esc</b>");
                else if (is_quote) sb.append (@"  <i>$esc</i>");
                else sb.append (esc);
            }
            return sb.str;
        }

        private static Gtk.Button make_btn (string label, string css, bool enabled) {
            var btn = new Gtk.Button.with_label (label) { valign = Gtk.Align.CENTER, sensitive = enabled };
            btn.add_css_class (css); return btn;
        }

        private static string build_meta (UpdateInfo info) {
            var sb = new StringBuilder ();
            string name = info.asset_name.strip (), pub = info.published_at.strip ();
            if (name.length > 0) sb.append (name);
            string sz = info.asset_size >= 1048576 ? "%.1f MB".printf ((double) info.asset_size / 1048576.0)
                : (info.asset_size >= 1024 ? "%.1f KB".printf ((double) info.asset_size / 1024.0)
                : (info.asset_size > 0 ? @"$(info.asset_size) B" : ""));
            if (sz.length > 0) sb.append (sb.len > 0 ? @" · $sz" : sz);
            if (pub.length > 0) { var d = pub.length >= 10 ? pub.substring (0, 10) : pub; sb.append (sb.len > 0 ? @" · $d" : d); }
            return sb.str;
        }
    }
}

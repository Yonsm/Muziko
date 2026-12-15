namespace Muziko {

    public class UpdateDialog : Gtk.Window {
        public signal void version_ignored ();

        public UpdateDialog (Gtk.Window parent, PlaybackController ctrl, UpdateInfo info) {
            Object (transient_for: parent, modal: true, title: tr ("发现新版本", "Update Available"));
            prepare_modal_window (this, parent, 520);
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (tr ("发现新版本", "Update Available"), () => close ()));
            var inner = new Gtk.Box (Gtk.Orientation.VERTICAL, 14) { margin_top = 8, margin_bottom = 20, margin_start = 22, margin_end = 22 };

            string cur_ver = info.current_ver (), lat_ver = info.latest_ver (), meta = build_meta (info);
            var ver_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8); ver_card.add_css_class ("mz-card");
            var ver_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10) { valign = Gtk.Align.CENTER };
            var lbl_title = styled_lbl (tr ("版本对比", "Version"), "mz-row-sub"); lbl_title.xalign = 0.0f; lbl_title.hexpand = true;
            ver_row.append (lbl_title); ver_row.append (styled_lbl (cur_ver.length > 0 ? cur_ver : "—", "mz-stat-val", "mz-muted"));
            ver_row.append (styled_lbl ("→", "mz-muted")); ver_row.append (styled_lbl (lat_ver.length > 0 ? lat_ver : "—", "mz-update-ver-pill"));
            ver_card.append (ver_row);
            if (meta.length > 0) { var m = styled_lbl (meta, "mz-row-sub", "mz-muted"); m.xalign = 0.0f; m.ellipsize = Pango.EllipsizeMode.MIDDLE; ver_card.append (m); }
            inner.append (ver_card);
            var notes_sec = styled_lbl (tr ("更新日志", "Release Notes"), "mz-muted"); notes_sec.xalign = 0.0f; inner.append (notes_sec);
            var notes_text = info.release_notes.strip ();
            var notes_lbl = new Gtk.Label (null) { use_markup = true, xalign = 0.0f, yalign = 0.0f, wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, selectable = true, hexpand = true };
            notes_lbl.set_markup (notes_text.length > 0 ? markdown_to_pango (notes_text) : Markup.escape_text (tr ("暂无更新说明", "No release notes provided.")));
            notes_lbl.activate_link.connect ((uri) => { open_external_uri (this, uri); return true; }); notes_lbl.add_css_class ("mz-update-notes");
            var notes_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); notes_card.add_css_class ("mz-card"); notes_card.add_css_class ("mz-update-notes-card");
            notes_card.append (new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC, min_content_height = 140, max_content_height = 280, vexpand = true, child = notes_lbl });
            inner.append (notes_card);
            string release_uri = info.release_url.strip (), dl_uri = info.preferred_url ();
            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { margin_top = 4 };
            actions.append (make_btn (tr ("忽略此版本", "Ignore This Version"), "mz-btn-soft", lat_ver.length > 0, () => {
                ctrl.user_store.ignored_update_version = lat_ver; ctrl.user_store.save (); version_ignored ();
                ctrl.toast_requested (tr (@"已忽略版本 $lat_ver", @"Ignored version $lat_ver"), false); close ();
            }));
            actions.append (new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true });
            actions.append (make_btn (tr ("查看发布页", "Release Page"), "mz-btn-soft", release_uri.length > 0, () => open_external_uri (this, release_uri)));
            actions.append (make_btn (tr ("下载更新", "Download Update"), "mz-btn-primary", dl_uri.length > 0, () => {
                open_external_uri (this, dl_uri); ctrl.toast_requested (tr ("已在浏览器中打开下载链接", "Opened download link in browser"), false);
            }));
            inner.append (actions); outer.append (inner);
            child = wrap_dialog_with_toast (this, outer, ctrl, 12);
        }

        private static string markdown_to_pango (string md) {
            try {
                Regex re_chg = new Regex ("(?i)\\bFull\\s+Changelog\\b"), re_head = new Regex ("^#{1,6}\\s+(.+)$"), re_code = new Regex ("`([^`\\n]+?)`"),
                    re_bold = new Regex ("\\*\\*([^*`\\n<>]+?)\\*\\*"), re_link = new Regex ("\\[([^\\[\\]\\n<>]+?)\\]\\((https?://[^()\\s\\n<>]+)\\)"), re_url = new Regex ("(?<![\">])(https?://[^\\s\\n<>\")]+)");
                var lines = re_chg.replace (md.replace ("\r\n", "\n").replace ("\r", "\n"), -1, 0, tr ("完整变更记录", "Full Changelog")).split ("\n");
                var sb = new StringBuilder ();
                for (int i = 0; i < lines.length; i++) {
                    if (i > 0) sb.append_c ('\n');
                    string raw = lines[i], esc = Markup.escape_text (raw), trim = esc.chug (); MatchInfo mi;
                    bool is_head = re_head.match (trim, 0, out mi), is_quote = false;
                    if (is_head) esc = mi.fetch (1) ?? trim;
                    else if (trim.has_prefix ("- ") || trim.has_prefix ("* ")) esc = ((raw.has_prefix ("  ") || raw.has_prefix ("\t")) ? "    ◦ " : "  • ") + trim.substring (2);
                    else if (trim.has_prefix ("&gt; ")) { esc = trim.substring (5); is_quote = true; }
                    try {
                        esc = re_code.replace (esc, -1, 0, "<tt>\\1</tt>"); esc = re_bold.replace (esc, -1, 0, is_head ? "\\1" : "<b>\\1</b>");
                        esc = re_link.replace (esc, -1, 0, "<a href=\"\\2\">\\1</a>"); esc = re_url.replace (esc, -1, 0, "<a href=\"\\1\">\\1</a>");
                    } catch (RegexError e) {}
                    sb.append (is_head ? @"<b>$esc</b>" : (is_quote ? @"  <i>$esc</i>" : esc));
                }
                return sb.str;
            } catch (RegexError e) { return Markup.escape_text (md); }
        }

        private static Gtk.Label styled_lbl (string? text, string c1, string? c2 = null) { var l = new Gtk.Label (text); l.add_css_class (c1); if (c2 != null) l.add_css_class (c2); return l; }
        private static Gtk.Button make_btn (string label, string css, bool enabled, owned ModalActionCallback on_click) {
            var btn = new Gtk.Button.with_label (label) { valign = Gtk.Align.CENTER, sensitive = enabled }; btn.add_css_class (css); btn.clicked.connect (() => on_click ()); return btn;
        }
        private static string build_meta (UpdateInfo info) {
            string[] p = {}; string name = info.asset_name.strip (), pub = info.published_at.strip ();
            if (name.length > 0) p += name;
            if (info.asset_size > 0) p += info.asset_size >= 1048576 ? "%.1f MB".printf ((double) info.asset_size / 1048576.0) : (info.asset_size >= 1024 ? "%.1f KB".printf ((double) info.asset_size / 1024.0) : @"$(info.asset_size) B");
            if (pub.length > 0) p += pub.length >= 10 ? pub.substring (0, 10) : pub;
            return string.joinv (" · ", p);
        }
    }
}

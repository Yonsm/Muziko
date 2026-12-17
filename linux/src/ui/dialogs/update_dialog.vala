namespace Muziko {

    public class UpdateDialog : Gtk.Window {
        public signal void version_ignored ();

        public UpdateDialog (Gtk.Window parent, PlaybackController ctrl, UpdateInfo info) {
            Object (transient_for: parent, modal: true, title: tr ("发现新版本", "Update Available"));
            prepare_modal_window (this, parent, 500);
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            set_titlebar (new ModalHeader (tr ("发现新版本", "Update Available")));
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
            if (notes_text.length > 0) {
                string markup = markdown_to_pango (notes_text);
                try {
                    Pango.AttrList attrs; string plain; unichar accel;
                    Pango.parse_markup (markup, -1, 0, out attrs, out plain, out accel);
                    notes_lbl.set_markup (markup);
                } catch (Error e) {
                    notes_lbl.use_markup = false;
                    notes_lbl.set_text (notes_text);
                }
            } else {
                notes_lbl.set_markup (Markup.escape_text (tr ("暂无更新说明", "No release notes provided.")));
            }
            notes_lbl.activate_link.connect ((uri) => { open_external_uri (this, uri); return true; }); notes_lbl.add_css_class ("mz-update-notes");
            var notes_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); notes_card.add_css_class ("mz-card"); notes_card.add_css_class ("mz-update-notes-card");
            int ph = parent.get_height (); if (ph <= 0) ph = parent.default_height;
            notes_card.append (new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC, min_content_height = 140, max_content_height = int.max (140, ph - 220), vexpand = true, child = notes_lbl });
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

        private static string inline_to_pango (string text, bool strip_bold) throws RegexError {
            var re = new Regex ("`([^`\\n]+?)`|\\*\\*([^*\\n]+?)\\*\\*|\\[([^\\[\\]\\n]+?)\\]\\((https?://[^()\\s\\n<>]+)\\)|(https?://[^\\s\\n<>\\\")]+)");
            var sb = new StringBuilder ();
            int pos = 0;
            MatchInfo mi;
            if (re.match (text, 0, out mi)) {
                do {
                    int s, e;
                    mi.fetch_pos (0, out s, out e);
                    if (s > pos) sb.append (Markup.escape_text (text.substring (pos, s - pos)));
                    string? g1 = mi.fetch (1), g2 = mi.fetch (2), g3 = mi.fetch (3), g4 = mi.fetch (4), g5 = mi.fetch (5);
                    if (g1 != null && g1.length > 0) {
                        sb.append (@"<tt>$(Markup.escape_text (g1))</tt>");
                    } else if (g2 != null && g2.length > 0) {
                        string inner = inline_to_pango (g2, true);
                        sb.append (strip_bold ? inner : @"<b>$inner</b>");
                    } else if (g3 != null && g4 != null && g4.length > 0) {
                        sb.append (@"<a href=\"$(Markup.escape_text (g4))\">$(Markup.escape_text (g3))</a>");
                    } else if (g5 != null && g5.length > 0) {
                        int clean_len = g5.length;
                        while (clean_len > 0 && ".,;:!?)".index_of_char (g5[clean_len - 1]) >= 0) clean_len--;
                        string u = g5.substring (0, clean_len), trail = g5.substring (clean_len);
                        if (u.length > 0) sb.append (@"<a href=\"$(Markup.escape_text (u))\">$(Markup.escape_text (u))</a>");
                        if (trail.length > 0) sb.append (Markup.escape_text (trail));
                    } else {
                        sb.append (Markup.escape_text (mi.fetch (0) ?? ""));
                    }
                    pos = e;
                } while (mi.next ());
            }
            if (pos < text.length) sb.append (Markup.escape_text (text.substring (pos)));
            return sb.str;
        }

        private static string markdown_to_pango (string md) {
            try {
                var re_chg = new Regex ("(?i)\\bFull\\s+Changelog\\b");
                var re_head = new Regex ("^#{1,6}\\s+(.+)$");
                var lines = re_chg.replace (md.replace ("\r\n", "\n").replace ("\r", "\n"), -1, 0, tr ("完整变更记录", "Full Changelog")).split ("\n");
                var sb = new StringBuilder ();
                for (int i = 0; i < lines.length; i++) {
                    if (i > 0) sb.append_c ('\n');
                    string raw = lines[i], trim = raw.chug ();
                    MatchInfo mi;
                    if (re_head.match (trim, 0, out mi)) {
                        sb.append (@"<b>$(inline_to_pango (mi.fetch (1) ?? trim, true))</b>");
                    } else if (trim.has_prefix ("- ") || trim.has_prefix ("* ")) {
                        string bullet = (raw.has_prefix ("  ") || raw.has_prefix ("\t")) ? "    ◦ " : "  • ";
                        sb.append (bullet + inline_to_pango (trim.substring (2), false));
                    } else if (trim.has_prefix ("> ")) {
                        sb.append (@"  <i>$(inline_to_pango (trim.substring (2), false))</i>");
                    } else {
                        sb.append (inline_to_pango (raw, false));
                    }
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

namespace Muziko {

    public class UpdateDialog : ModalWindow {
        public signal void version_ignored ();

        private PlaybackController ctrl;
        private UpdateInfo info;
        private string appimage_path = "";
        private bool can_in_place = false;
        private bool is_busy = false;
        private bool disposed = false;
        private Gtk.Box status_row;
        private Gtk.Spinner status_spin;
        private Gtk.Label status_lbl;
        private Gtk.Button ignore_btn;
        private Gtk.Button primary_btn;

        public UpdateDialog (Gtk.Window parent, PlaybackController ctrl, UpdateInfo info) {
            base (parent, tr ("发现新版本", "Update Available"), 500);
            this.ctrl = ctrl;
            this.info = info;
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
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
            var notes_sec = styled_lbl (tr ("更新说明", "Release Notes"), "mz-muted"); notes_sec.xalign = 0.0f; inner.append (notes_sec);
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
                notes_lbl.set_markup (Markup.escape_text (tr ("暂无更新说明", "No release notes")));
            }
            notes_lbl.activate_link.connect ((uri) => { open_external_uri (this, uri); return true; }); notes_lbl.add_css_class ("mz-update-notes");
            var notes_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0); notes_card.add_css_class ("mz-card"); notes_card.add_css_class ("mz-update-notes-card");
            notes_card.append (new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC, propagate_natural_height = true, min_content_height = 140, max_content_height = int.max (140, modal_parent_height (parent) - 240), vexpand = true, child = notes_lbl });
            inner.append (notes_card);

            status_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { valign = Gtk.Align.CENTER, visible = false };
            status_spin = new Gtk.Spinner () { visible = false };
            status_lbl = styled_lbl ("", "mz-row-sub", "mz-muted");
            status_lbl.xalign = 0.0f; status_lbl.wrap = true; status_lbl.wrap_mode = Pango.WrapMode.WORD_CHAR; status_lbl.hexpand = true;
            status_row.append (status_spin); status_row.append (status_lbl);
            inner.append (status_row);

            string release_uri = info.release_url.strip (), raw_dl = info.download_url.strip ();
            string dl_path = raw_dl.split ("?")[0].split ("#")[0].down ();
            appimage_path = writable_appimage_path ();
            can_in_place = appimage_path.length > 0 && raw_dl.length > 0 && (info.asset_name.down ().has_suffix (".appimage") || dl_path.has_suffix (".appimage"));

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { margin_top = 4 };
            ignore_btn = make_btn (tr ("忽略此版本", "Ignore"), "mz-btn-soft", lat_ver.length > 0, () => {
                ctrl.user_store.ignored_update_version = lat_ver; ctrl.user_store.save (); version_ignored ();
                ctrl.toast_requested (tr (@"已忽略版本 $lat_ver", @"Ignored version $lat_ver"), false); close ();
            });
            actions.append (ignore_btn);
            actions.append (new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true });
            actions.append (make_btn (tr ("查看发布页", "Release Page"), "mz-btn-soft", release_uri.length > 0, () => open_external_uri (this, release_uri)));
            primary_btn = make_btn (
                can_in_place ? tr ("立即更新", "Update Now") : tr ("前往下载", "Download"),
                "mz-btn-primary",
                true,
                () => {
                    if (is_busy) return;
                    if (can_in_place) {
                        start_in_place_update (raw_dl);
                    } else {
                        open_external_uri (this, "https://muziko.me/#download");
                        ctrl.toast_requested (tr ("已在浏览器中打开下载页", "Opened download page in browser"), false);
                    }
                }
            );
            actions.append (primary_btn);
            inner.append (actions); outer.append (inner);
            set_close_guard (() => !is_busy);
            set_modal_body (outer, ctrl, 12);
        }

        public override void dispose () {
            disposed = true;
            base.dispose ();
        }

        private static string writable_appimage_path () {
            var raw = Environment.get_variable ("APPIMAGE");
            if (raw == null) return "";
            var p = raw.strip ();
            if (p.length == 0) return "";
            var real_p = Posix.realpath (p) ?? p;
            if (!FileUtils.test (real_p, FileTest.IS_REGULAR)) return "";
            return (Posix.access (Path.get_dirname (real_p), Posix.W_OK | Posix.X_OK) == 0) ? real_p : "";
        }

        private void set_busy_state (bool busy) {
            is_busy = busy;
            ignore_btn.sensitive = !busy && info.latest_ver ().length > 0;
            primary_btn.sensitive = !busy;
            primary_btn.label = busy ? tr ("正在更新…", "Updating…") : (can_in_place ? tr ("立即更新", "Update Now") : tr ("前往下载", "Download"));
            status_row.visible = busy;
            status_spin.visible = busy; status_spin.spinning = busy;
            if (busy) status_lbl.remove_css_class ("mz-err-icon");
        }

        private void start_in_place_update (string dl_url) {
            if (is_busy) return;
            set_busy_state (true);
            status_lbl.label = tr ("正在下载并校验更新…", "Downloading and verifying update…");

            string target = appimage_path;
            string tmp_path = Path.build_filename (Path.get_dirname (target), ".muziko_upd_%d.tmp".printf ((int) Posix.getpid ()));
            string expected_sha = info.sha256.strip ();
            new Thread<void*> ("muziko-update-dl", () => {
                string? err_msg = null;
                try {
                    new MuzikoClient ().download_update (dl_url, tmp_path, expected_sha);
                    if (FileUtils.chmod (tmp_path, 0755) != 0) {
                        FileUtils.unlink (tmp_path);
                        err_msg = tr ("无法设置更新包可执行权限", "Failed to set executable permission");
                    } else if (FileUtils.rename (tmp_path, target) != 0) {
                        FileUtils.unlink (tmp_path);
                        err_msg = tr ("无法替换当前 AppImage 文件", "Failed to replace current AppImage");
                    }
                } catch (ServiceError e) {
                    FileUtils.unlink (tmp_path);
                    err_msg = e.message;
                }

                Idle.add (() => {
                    if (disposed) return Source.REMOVE;
                    if (err_msg != null) {
                        set_busy_state (false);
                        status_lbl.add_css_class ("mz-err-icon");
                        status_lbl.label = tr (@"更新失败：$err_msg", @"Update failed: $err_msg");
                        status_row.visible = true;
                        return Source.REMOVE;
                    }
                    status_lbl.label = tr ("正在重启应用…", "Restarting…");
                    try {
                        string[] argv = {
                            "/bin/sh", "-c",
                            "pid=\"$1\"; app=\"$2\"; unset APPDIR APPIMAGE ARGV0 LD_LIBRARY_PATH GST_PLUGIN_PATH; i=0; while kill -0 \"$pid\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; exec \"$app\" </dev/null >/dev/null 2>&1",
                            "--", "%d".printf ((int) Posix.getpid ()), target
                        };
                        Process.spawn_async (null, argv, null, (SpawnFlags) 0, null, null);
                        var app = (this.transient_for != null) ? this.transient_for.application : this.application;
                        is_busy = false;
                        if (app != null) app.quit (); else close ();
                    } catch (Error e) {
                        set_busy_state (false);
                        ctrl.toast_requested (tr ("已替换新版本，请手动重启应用", "Updated successfully, please restart manually"), false);
                    }
                    return Source.REMOVE;
                });
                return null;
            });
        }

        private static string inline_to_pango (string text, bool strip_bold) throws RegexError {
            var re = new Regex ("`([^`\\n]+?)`|\\*\\*([^*\\n]+?)\\*\\*|\\[([^\\[\\]\\n]+?)\\]\\((https?://[^()\\s\\n<>]+)\\)|(https?://[^\\s\\n<>\\\")。，、；！？】》）」』]+)");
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

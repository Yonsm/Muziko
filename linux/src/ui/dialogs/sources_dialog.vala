namespace Muziko {

    /**
     * 动态音源管理弹窗（开关 / 编辑 / 天书复制 / 恢复默认 / 保存）。
     */
    public class SourcesDialog : ModalWindow {
        public signal void sources_saved (ServiceSummary? health);

        private PlaybackController controller;
        private SourcesResult? cur_sources = null;
        private bool edit_mode;
        private bool loading = true;
        private bool busy = false;
        private bool saving = false;
        private bool dlg_alive = true;

        private Gtk.Button btn_tab_sw;
        private Gtk.Button btn_tab_ed;
        private Gtk.Box rows_box;
        private Gtk.ScrolledWindow rows_sc;
        private Gtk.TextView tv;
        private Gtk.Overlay tv_ov;
        private Gtk.Button btn_cp;
        private Gtk.Button btn_reset;
        private Gtk.Button btn_save;

        public SourcesDialog (Gtk.Window parent, PlaybackController ctrl, bool initial_edit) {
            base (parent, tr ("动态音源", "Sources"), 500, -1, true);
            this.controller = ctrl;
            this.edit_mode = initial_edit;

            var seg = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2) { halign = Gtk.Align.CENTER };
            seg.add_css_class ("mz-modal-seg");
            btn_tab_sw = new Gtk.Button.with_label (tr ("开关", "Switches")) { sensitive = false };
            btn_tab_sw.add_css_class ("mz-chip");
            btn_tab_ed = new Gtk.Button.with_label (tr ("编辑", "Edit")) { sensitive = false };
            btn_tab_ed.add_css_class ("mz-chip");
            if (edit_mode) btn_tab_ed.add_css_class ("active"); else btn_tab_sw.add_css_class ("active");
            seg.append (btn_tab_sw);
            seg.append (btn_tab_ed);
            modal_header.set_center_widget (seg);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 10) {
                vexpand = true,
                margin_top = 6,
                margin_bottom = 16,
                margin_start = 20,
                margin_end = 20
            };

            rows_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) { margin_end = 8 };
            var loading_lbl = new Gtk.Label (tr ("正在加载音源配置…", "Loading source config…")) { margin_top = 24 };
            loading_lbl.add_css_class ("mz-muted");
            rows_box.append (loading_lbl);
            rows_sc = new Gtk.ScrolledWindow () {
                vexpand = true,
                hscrollbar_policy = Gtk.PolicyType.NEVER,
                overlay_scrolling = false,
                child = rows_box,
                visible = !edit_mode
            };

            tv = new Gtk.TextView () { monospace = true, wrap_mode = Gtk.WrapMode.NONE, sensitive = false };
            var tv_sc = new Gtk.ScrolledWindow () { vexpand = true, child = tv };
            var tv_ph = new Gtk.Label (tr ("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / config URL")) {
                xalign = 0.0f,
                halign = Gtk.Align.START,
                valign = Gtk.Align.START,
                can_target = false
            };
            tv_ph.add_css_class ("mz-cookie-placeholder");
            tv_ov = new Gtk.Overlay () { vexpand = true, visible = edit_mode, child = tv_sc };
            tv_ov.add_overlay (tv_ph);
            tv.buffer.changed.connect (() => { tv_ph.visible = tv.buffer.text.length == 0; });

            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btn_cp = new Gtk.Button.with_label (tr ("天书", "Tianshu")) { sensitive = false };
            btn_cp.add_css_class ("mz-btn-soft");
            btn_reset = new Gtk.Button.with_label (tr ("默认", "Default")) { sensitive = false };
            btn_reset.add_css_class ("mz-btn-soft");
            var sp = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true };
            btn_save = new Gtk.Button.with_label (tr ("保存", "Save")) { sensitive = false };
            btn_save.add_css_class ("mz-btn-primary");
            bar.append (btn_cp);
            bar.append (btn_reset);
            bar.append (sp);
            bar.append (btn_save);

            root.append (rows_sc);
            root.append (tv_ov);
            root.append (bar);
            outer.append (root);
            set_modal_body (outer, controller, 10);

            btn_tab_ed.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null || edit_mode) return;
                edit_mode = true;
                tv.buffer.text = cur_sources.json;
                render_rows ();
            });
            btn_tab_sw.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null || !edit_mode) return;
                var raw = tv.buffer.text;
                if (raw == cur_sources.json) {
                    edit_mode = false;
                    render_rows ();
                    return;
                }
                sync_edit (raw, true, false);
            });
            btn_cp.clicked.connect (() => {
                if (loading || busy || saving || cur_sources == null) return;
                if (edit_mode && tv.buffer.text != cur_sources.json) {
                    sync_edit (tv.buffer.text, false, true);
                    return;
                }
                get_clipboard ().set_text (cur_sources.tianshu.length > 0 ? cur_sources.tianshu : "{}");
                controller.toast_requested (tr ("已复制", "Copied"), false);
            });
            btn_reset.clicked.connect (() => run_op (null, null, null, true));
            btn_save.clicked.connect (save_sources);

            close_request.connect (() => {
                dlg_alive = false;
                return false;
            });

            load_initial ();
        }

        protected override bool can_close_modal () {
            return !saving;
        }

        private static string source_row_group (string id) {
            if (id.contains (".")) return "";
            int idx = id.index_of (":");
            return idx < 0 ? "_tab" : id.substring (0, idx);
        }

        private void sync_actions () {
            bool ready = !loading && !busy && !saving && cur_sources != null;
            btn_cp.sensitive = ready;
            btn_reset.sensitive = ready;
            btn_tab_sw.sensitive = ready;
            btn_tab_ed.sensitive = ready;
            btn_save.sensitive = ready;
            rows_box.sensitive = ready;
            tv.sensitive = ready;
        }

        private void render_rows () {
            rows_sc.visible = !edit_mode;
            tv_ov.visible = edit_mode;
            if (edit_mode) { btn_tab_ed.add_css_class ("active"); btn_tab_sw.remove_css_class ("active"); }
            else { btn_tab_sw.add_css_class ("active"); btn_tab_ed.remove_css_class ("active"); }
            if (cur_sources == null || edit_mode) return;

            double prev_v = rows_sc.vadjustment.value;
            TrackRow.clear_box (rows_box);
            var rows = cur_sources.rows;
            var grp_first = new HashTable<string, int> (str_hash, str_equal);
            var grp_last = new HashTable<string, int> (str_hash, str_equal);
            for (int i = 0; i < rows.length; i++) {
                var g = source_row_group (rows[i].id);
                if (g.length > 0) {
                    if (!grp_first.contains (g)) grp_first.insert (g, i);
                    grp_last.insert (g, i);
                }
            }
            for (int i = 0; i < rows.length; i++) {
                var r = rows[i];
                var id = r.id;
                var g = source_row_group (id);
                int level = id.contains (".") ? 2 : (id.contains (":") ? 1 : 0);
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4) { valign = Gtk.Align.CENTER };
                var cb = new Gtk.CheckButton () { active = r.on, valign = Gtk.Align.CENTER };
                cb.toggled.connect (() => {
                    if (cb.active != r.on) run_op (id, null, null);
                });
                var lbl = new Gtk.Label (r.label) { hexpand = true, xalign = 0.0f, ellipsize = Pango.EllipsizeMode.END };
                if (level == 0) lbl.add_css_class ("mz-section-title");
                else if (level == 2) lbl.add_css_class ("mz-muted");
                var lbl_click = new Gtk.GestureClick ();
                lbl_click.released.connect (() => run_op (id, null, null));
                lbl.add_controller (lbl_click);
                row.append (cb);
                row.append (lbl);
                if (g.length > 0) {
                    var b_up = new Gtk.Button.with_label ("↑") { sensitive = i > grp_first.lookup (g), tooltip_text = tr ("上移", "Move Up"), valign = Gtk.Align.CENTER };
                    b_up.add_css_class ("mz-btn-soft");
                    b_up.add_css_class ("mz-btn-sm");
                    b_up.clicked.connect (() => run_op (null, null, id + ":up"));
                    var b_dn = new Gtk.Button.with_label ("↓") { sensitive = i < grp_last.lookup (g), tooltip_text = tr ("下移", "Move Down"), valign = Gtk.Align.CENTER };
                    b_dn.add_css_class ("mz-btn-soft");
                    b_dn.add_css_class ("mz-btn-sm");
                    b_dn.clicked.connect (() => run_op (null, null, id + ":down"));
                    row.append (b_up);
                    row.append (b_dn);
                }
                var b_del = new Gtk.Button.with_label ("✕") { sensitive = id != "library", tooltip_text = tr ("删除", "Delete"), valign = Gtk.Align.CENTER };
                b_del.add_css_class ("mz-btn-soft");
                b_del.add_css_class ("mz-btn-sm");
                b_del.clicked.connect (() => run_op (null, id, null));
                row.append (b_del);
                rows_box.append (row);
            }
            Idle.add (() => {
                if (dlg_alive) rows_sc.vadjustment.value = prev_v;
                return Source.REMOVE;
            });
        }

        private void run_op (string? toggle, string? del, string? move, bool use_default = false) {
            if (loading || busy || saving || cur_sources == null) return;
            busy = true;
            sync_actions ();
            string? raw = use_default ? null : (cur_sources.json.length > 0 ? cur_sources.json : "{}");
            new Thread<void> ("muziko-sources-op", () => {
                try {
                    var res = new MuzikoClient ().manage_sources (raw, toggle, del, move, use_default, true);
                    Idle.add (() => {
                        busy = false;
                        if (!dlg_alive) return Source.REMOVE;
                        cur_sources = res;
                        tv.buffer.text = res.json;
                        sync_actions ();
                        render_rows ();
                        return Source.REMOVE;
                    });
                } catch (Error e) {
                    var err = e.message;
                    Idle.add (() => {
                        busy = false;
                        if (!dlg_alive) return Source.REMOVE;
                        sync_actions ();
                        render_rows ();
                        controller.toast_requested (err.length > 0 ? err : (use_default ? tr ("加载默认失败", "Failed to load defaults") : tr ("操作失败", "Operation failed")), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void sync_edit (string raw, bool exit_after, bool copy_after) {
            var payload = raw.strip ().length == 0 ? "{}" : raw;
            busy = true;
            sync_actions ();
            new Thread<void> ("muziko-sources-sync", () => {
                try {
                    var res = new MuzikoClient ().manage_sources (payload, null, null, null, false, true);
                    Idle.add (() => {
                        busy = false;
                        if (!dlg_alive) return Source.REMOVE;
                        cur_sources = res;
                        tv.buffer.text = res.json;
                        if (exit_after) edit_mode = false;
                        sync_actions ();
                        if (exit_after) render_rows ();
                        if (copy_after) {
                            get_clipboard ().set_text (res.tianshu.length > 0 ? res.tianshu : "{}");
                            controller.toast_requested (tr ("已复制", "Copied"), false);
                        }
                        return Source.REMOVE;
                    });
                } catch (Error e) {
                    var err = e.message;
                    Idle.add (() => {
                        busy = false;
                        if (!dlg_alive) return Source.REMOVE;
                        sync_actions ();
                        controller.toast_requested (err.length > 0 ? err : tr ("解析失败", "Parse failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void save_sources () {
            if (loading || busy || saving || cur_sources == null) return;
            saving = true;
            sync_actions ();
            var raw = edit_mode ? tv.buffer.text : cur_sources.json;
            if (raw.strip ().length == 0) raw = "{}";
            new Thread<void> ("muziko-sources-save", () => {
                try {
                    var res = new MuzikoClient ().manage_sources (raw);
                    Idle.add (() => {
                        saving = false;
                        if (!dlg_alive) return Source.REMOVE;
                        cur_sources = res;
                        close ();
                        sources_saved (res.health);
                        return Source.REMOVE;
                    });
                } catch (Error e) {
                    var err = e.message;
                    Idle.add (() => {
                        saving = false;
                        if (!dlg_alive) return Source.REMOVE;
                        sync_actions ();
                        controller.toast_requested (err.length > 0 ? err : tr ("保存失败", "Failed to save"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void load_initial () {
            new Thread<void> ("muziko-sources-load", () => {
                try {
                    var res = new MuzikoClient ().manage_sources ();
                    Idle.add (() => {
                        loading = false;
                        if (!dlg_alive) return Source.REMOVE;
                        cur_sources = res;
                        tv.buffer.text = res.json;
                        sync_actions ();
                        render_rows ();
                        if (edit_mode && tv.buffer.text.length > 0) set_focus (btn_save);
                        return Source.REMOVE;
                    });
                } catch (Error e) {
                    var err = e.message;
                    Idle.add (() => {
                        loading = false;
                        if (!dlg_alive) return Source.REMOVE;
                        close ();
                        controller.toast_requested (err.length > 0 ? err : tr ("加载失败", "Failed to load"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        public override void dispose () {
            dlg_alive = false;
            base.dispose ();
        }
    }
}

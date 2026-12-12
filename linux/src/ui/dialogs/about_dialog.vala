namespace Muziko {

    public class AboutDialog : Gtk.Window {
        public signal void remote_changed ();
        public signal void choose_directory_requested ();
        public signal void export_data_requested ();
        public signal void import_data_requested ();
        public signal void clear_data_requested ();
        public signal void sources_requested (bool edit);

        private PlaybackController controller;
        private MuzikoClient client = new MuzikoClient ();
        private ServiceSummary cur_summary;
        private int64 launched_unix;
        private Gtk.Label lbl_uptime;
        private Gtk.Label lbl_counts;
        private Gtk.Box dots_box;
        private Gtk.Box qual_bar;
        private Gtk.Box remote_slot;
        private bool is_closed = false;

        public AboutDialog (
            Gtk.Window parent,
            PlaybackController ctrl,
            ServiceSummary summary,
            int library_count,
            int podcast_count,
            int radio_count,
            int64 launched_at_unix
        ) {
            Object (
                transient_for: parent,
                modal: true,
                decorated: false
            );
            clamp_dialog_size (this, parent, 540);
            this.controller = ctrl;
            this.launched_unix = launched_at_unix;
            add_css_class ("muziko-window");

            var sheet = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            sheet.add_css_class ("mz-sheet");
            sheet.margin_top = 8;
            sheet.margin_bottom = 8;
            sheet.margin_start = 8;
            sheet.margin_end = 8;

            var inner = new Gtk.Box (Gtk.Orientation.VERTICAL, 16);
            inner.margin_top = 18;
            inner.margin_bottom = 22;
            inner.margin_start = 22;
            inner.margin_end = 22;

            var header = new Gtk.CenterBox ();
            var title_lbl = new Gtk.Label ("偏好设置");
            title_lbl.add_css_class ("mz-brand-title");
            header.center_widget = title_lbl;

            var btn_close = new Gtk.Button.from_icon_name ("mz-chev-l-symbolic");
            btn_close.add_css_class ("mz-icon-btn");
            btn_close.add_css_class ("mz-modal-close");
            btn_close.tooltip_text = "返回";
            btn_close.clicked.connect (() => close ());
            header.start_widget = btn_close;
            inner.append (header);

            var info_sec_lbl = new Gtk.Label ("应用信息");
            info_sec_lbl.xalign = 0.0f;
            info_sec_lbl.add_css_class ("mz-muted");
            inner.append (info_sec_lbl);

            var info_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            info_card.add_css_class ("mz-card");

            var ver = summary.version.length > 0 ? summary.version : BuildInfo.version ();
            var bt = (summary.build_time.length > 0 && summary.build_time != "dev") ? summary.build_time : BuildInfo.build_time ();

            cur_summary = summary;
            add_kv (info_card, "程序版本", ver);
            add_kv (info_card, "构建时间", bt);
            add_link_kv (info_card, "产品主页", "https://muziko.me", "muziko.me ↗");
            add_link_kv (info_card, "代码仓库", "https://github.com/Yonsm/Muziko", "github.com/Yonsm/Muziko ↗");
            inner.append (info_card);

            var settings_sec_lbl = new Gtk.Label ("应用设置");
            settings_sec_lbl.xalign = 0.0f;
            settings_sec_lbl.add_css_class ("mz-muted");
            inner.append (settings_sec_lbl);

            var settings_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            settings_card.add_css_class ("mz-card");
            settings_card.add_css_class ("mz-settings-card");

            var theme_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var theme_lbl = new Gtk.Label ("界面主题");
            theme_lbl.xalign = 0.0f;
            theme_lbl.hexpand = true;
            theme_lbl.add_css_class ("mz-row-sub");
            dots_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            dots_box.add_css_class ("mz-theme-dots");
            render_theme_dots ();
            theme_row.append (theme_lbl);
            theme_row.append (dots_box);
            settings_card.append (theme_row);

            var data_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var data_lbl = new Gtk.Label ("用户数据");
            data_lbl.xalign = 0.0f;
            data_lbl.hexpand = true;
            data_lbl.add_css_class ("mz-row-sub");
            var btn_clear = new Gtk.Button.with_label ("清除");
            btn_clear.add_css_class ("mz-btn-soft"); btn_clear.add_css_class ("mz-btn-danger");
            btn_clear.clicked.connect (() => { close (); clear_data_requested (); });
            var btn_import = new Gtk.Button.with_label ("导入");
            btn_import.add_css_class ("mz-btn-soft");
            btn_import.clicked.connect (() => { close (); import_data_requested (); });
            var btn_export = new Gtk.Button.with_label ("导出");
            btn_export.add_css_class ("mz-btn-soft");
            btn_export.clicked.connect (() => { close (); export_data_requested (); });
            data_row.append (data_lbl); data_row.append (btn_clear); data_row.append (btn_import); data_row.append (btn_export);
            settings_card.append (data_row);

            var qual_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var qual_lbl = new Gtk.Label ("播放音质"); qual_lbl.xalign = 0.0f; qual_lbl.hexpand = true; qual_lbl.add_css_class ("mz-row-sub");
            qual_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2); qual_bar.add_css_class ("mz-seg-box");
            render_quality_bar (); qual_row.append (qual_lbl); qual_row.append (qual_bar);
            settings_card.append (qual_row);

            if (!summary.read_only) {
                var src_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                var src_lbl = new Gtk.Label ("动态音源"); src_lbl.xalign = 0.0f; src_lbl.hexpand = true; src_lbl.add_css_class ("mz-row-sub");
                var btn_sw = new Gtk.Button.with_label ("开关"); btn_sw.add_css_class ("mz-btn-soft");
                btn_sw.clicked.connect (() => { close (); sources_requested (false); });
                var btn_ed = new Gtk.Button.with_label ("编辑"); btn_ed.add_css_class ("mz-btn-soft");
                btn_ed.clicked.connect (() => { close (); sources_requested (true); });
                src_row.append (src_lbl); src_row.append (btn_sw); src_row.append (btn_ed);
                settings_card.append (src_row);
            }

            remote_slot = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            settings_card.append (remote_slot);
            render_remote_rows ();
            inner.append (settings_card);

            var stat_sec_lbl = new Gtk.Label ("服务信息");
            stat_sec_lbl.xalign = 0.0f;
            stat_sec_lbl.add_css_class ("mz-muted");
            inner.append (stat_sec_lbl);

            var stat_grid = new Gtk.Grid ();
            stat_grid.column_homogeneous = true;
            stat_grid.column_spacing = 8;

            int loc = library_count > 0 ? library_count : summary.library_count;
            int pod = int.max (podcast_count, summary.podcast_count);
            int rad = int.max (radio_count, summary.radio_count);
            Gtk.Label lbl2;
            var cell1 = build_stat_cell ("曲库 / 播客 / 电台", @"$loc / $pod / $rad", out lbl_counts);
            var cell2 = build_stat_cell (
                "收藏 / 歌单 / 历史",
                @"$(ctrl.user_store.favorites.length) / $(ctrl.user_store.playlists.length) / $(ctrl.user_store.history.length)",
                out lbl2
            );
            var cell3 = build_stat_cell ("运行时长", format_uptime (current_uptime_sec ()), out lbl_uptime);

            stat_grid.attach (cell1, 0, 0, 1, 1);
            stat_grid.attach (cell2, 1, 0, 1, 1);
            stat_grid.attach (cell3, 2, 0, 1, 1);
            inner.append (stat_grid);

            var key_sec_lbl = new Gtk.Label ("快捷按键");
            key_sec_lbl.xalign = 0.0f;
            key_sec_lbl.add_css_class ("mz-muted");
            inner.append (key_sec_lbl);

            var key_card = new Gtk.Grid () { column_homogeneous = true, column_spacing = 18, row_spacing = 6 };
            key_card.add_css_class ("mz-card");
            string[,] keys = {
                { "播放 / 暂停", "Space" }, { "上首 / 下首", "← / →" },
                { "快退 / 快进", "Shift+←/→" }, { "音量 / 静音", "Ctrl+↑↓ / M" },
                { "歌词 / 队列", "L / Q" }, { "收藏 / 曲目信息", "F / I" },
                { "切页 / 搜索", "Ctrl+1–5 / /" }, { "关闭 / 返回", "Esc" }
            };
            for (int i = 0; i < keys.length[0]; i++) {
                var cell = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
                add_kv (cell, keys[i, 0], keys[i, 1]);
                key_card.attach (cell, i % 2, i / 2, 1, 1);
            }
            inner.append (key_card);

            sheet.append (inner);
            child = wrap_dialog_with_toast (this, sheet, ctrl, 26);

            close_request.connect (() => {
                is_closed = true;
                return false;
            });

            var key_ctrl = new Gtk.EventControllerKey ();
            key_ctrl.key_pressed.connect ((keyval, keycode, state) => {
                if (keyval == Gdk.Key.Escape) {
                    close ();
                    return true;
                }
                return false;
            });
            ((Gtk.Widget) this).add_controller (key_ctrl);
        }

        private void render_theme_dots () {
            Gtk.Widget? c = dots_box.get_first_child ();
            while (c != null) {
                var next = c.get_next_sibling ();
                dots_box.remove (c);
                c = next;
            }
            var cur = UserStore.normalize_theme (controller.user_store.theme);
            string cur_fam = (cur == "mint" || cur == "forest" || cur == "mint-auto") ? "green" : (cur == "paper" ? "paper" : "red");
            string cur_mode = (cur == "porcelain" || cur == "mint") ? "light" : ((cur == "obsidian" || cur == "forest") ? "dark" : "auto");
            bool neutral = cur_fam == "paper";
            string[,] fam_dots = { { "red", "绯红" }, { "green", "翠微" }, { "paper", "素笺" } };
            for (int i = 0; i < 3; i++) {
                string f = fam_dots[i, 0];
                var dot = new Gtk.Button ();
                dot.add_css_class ("mz-t-dot");
                dot.add_css_class (@"mz-t-dot-$f");
                if (cur_fam == f) dot.add_css_class ("active");
                dot.tooltip_text = fam_dots[i, 1];
                dot.clicked.connect (() => apply_theme_choice (f, neutral ? "auto" : cur_mode));
                dots_box.append (dot);
            }
            var sep = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            sep.add_css_class ("mz-t-sep");
            sep.valign = Gtk.Align.CENTER;
            dots_box.append (sep);
            string[,] mode_dots = { { "light", "浅色" }, { "dark", "暗色" }, { "auto", "自动" } };
            for (int i = 0; i < 3; i++) {
                string m = mode_dots[i, 0];
                var dot = new Gtk.Button ();
                dot.add_css_class ("mz-t-dot");
                dot.add_css_class (@"mz-t-dot-$m");
                if (!neutral && cur_mode == m) dot.add_css_class ("active");
                dot.sensitive = !neutral;
                dot.tooltip_text = mode_dots[i, 1];
                dot.clicked.connect (() => apply_theme_choice (cur_fam, m));
                dots_box.append (dot);
            }
        }

        private void apply_theme_choice (string f, string m) {
            string target = f == "paper" ? "paper" : (f == "green" ? (m == "light" ? "mint" : (m == "dark" ? "forest" : "mint-auto")) : (m == "light" ? "porcelain" : (m == "dark" ? "obsidian" : "auto")));
            ThemeManager.shared ().apply (target);
            controller.user_store.theme = target;
            controller.user_store.save ();
            controller.toast_requested (@"主题：$(ThemeManager.label_for (target))", false);
            render_theme_dots ();
        }

        private Gtk.Label add_kv (Gtk.Box parent, string label, string val) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var k = new Gtk.Label (label);
            k.xalign = 0.0f;
            k.hexpand = true;
            k.add_css_class ("mz-row-sub");
            row.append (k);

            var v = new Gtk.Label (val);
            v.selectable = true;
            v.add_css_class ("mz-stat-val");
            row.append (v);
            parent.append (row);
            return v;
        }

        private void add_link_kv (Gtk.Box parent, string label, string uri, string text) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            var k = new Gtk.Label (label);
            k.xalign = 0.0f;
            k.hexpand = true;
            k.add_css_class ("mz-row-sub");
            row.append (k);
            row.append (new Gtk.LinkButton.with_label (uri, text));
            parent.append (row);
        }

        private void render_remote_rows () {
            Gtk.Widget? c = remote_slot.get_first_child ();
            while (c != null) { var next = c.get_next_sibling (); remote_slot.remove (c); c = next; }
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            bool is_rem = cur_summary.is_remote ();
            bool has_url = is_rem && cur_summary.remote_url.length > 0;
            var k = new Gtk.Label ("核心服务"); k.xalign = 0.0f; k.hexpand = !has_url; k.add_css_class ("mz-row-sub");
            row.append (k);
            if (is_rem) {
                if (has_url) {
                    var link = new Gtk.LinkButton (cur_summary.remote_url);
                    var lbl = new Gtk.Label (@"$(cur_summary.remote_url) ↗");
                    lbl.xalign = 1.0f; lbl.ellipsize = Pango.EllipsizeMode.MIDDLE;
                    link.hexpand = true; link.child = lbl;
                    row.append (link);
                } else {
                    var addr_lbl = new Gtk.Label ("远程服务");
                    addr_lbl.add_css_class ("mz-stat-val");
                    row.append (addr_lbl);
                }
                if (cur_summary.remote_error.length > 0) {
                    var err_lbl = new Gtk.Label ("未连接");
                    err_lbl.add_css_class ("mz-btn-danger");
                    row.append (err_lbl);
                } else if (cur_summary.read_only) {
                    var user_lbl = new Gtk.Label ("只读");
                    user_lbl.add_css_class ("mz-row-sub");
                    row.append (user_lbl);
                }
            } else {
                var mode_lbl = new Gtk.Label ("内置核心");
                mode_lbl.add_css_class ("mz-stat-val");
                row.append (mode_lbl);
            }
            var btn_switch = new Gtk.Button.with_label ("切换");
            btn_switch.add_css_class ("mz-btn-soft");
            btn_switch.clicked.connect (open_switch_core_dialog);
            row.append (btn_switch);
            remote_slot.append (row);
            if (!is_rem) {
                var dir_path = ConfigStore.resolve_music_dir (controller.config.local_music_dir);
                var drow = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                var dk = new Gtk.Label ("曲库目录"); dk.xalign = 0.0f; dk.add_css_class ("mz-row-sub");
                var dv = new Gtk.Label (dir_path); dv.xalign = 1.0f; dv.hexpand = true; dv.ellipsize = Pango.EllipsizeMode.MIDDLE; dv.add_css_class ("mz-stat-val");
                var btn_dir = new Gtk.Button.with_label ("切换"); btn_dir.add_css_class ("mz-btn-soft");
                btn_dir.clicked.connect (() => { close (); choose_directory_requested (); });
                drow.append (dk); drow.append (dv); drow.append (btn_dir);
                remote_slot.append (drow);
            } else {
                var prow = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                var pk = new Gtk.Label ("服务代理"); pk.xalign = 0.0f; pk.hexpand = true; pk.add_css_class ("mz-row-sub");
                bool proxy_on = controller.user_store.force_proxy;
                var btn_proxy = new Gtk.Button.with_label (proxy_on ? "开启" : "关闭");
                btn_proxy.add_css_class ("mz-btn-soft"); if (proxy_on) btn_proxy.add_css_class ("active");
                btn_proxy.clicked.connect (() => {
                    bool next = !controller.user_store.force_proxy;
                    controller.user_store.force_proxy = next;
                    controller.user_store.save ();
                    controller.toast_requested (next ? "已开启服务端代理" : "已关闭服务端代理，恢复直连", false);
                    render_remote_rows ();
                });
                prow.append (pk); prow.append (btn_proxy);
                remote_slot.append (prow);
            }
        }

        private void open_switch_core_dialog () {
            var dlg = new Gtk.Window () { transient_for = this, modal = true, title = "切换核心服务" };
            clamp_dialog_size (dlg, this.transient_for ?? this, 460);
            dlg.add_css_class ("muziko-window");
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { margin_top = 18, margin_bottom = 18, margin_start = 20, margin_end = 20 };
            var hint = new Gtk.Label ("输入远程服务地址；留空切回内置核心") { xalign = 0.0f, wrap = true };
            hint.add_css_class ("mz-row-sub");
            var entry = new Gtk.Entry ();
            entry.placeholder_text = "[http://]host:port[/token]";
            entry.text = cur_summary.remote_url;
            var status_lbl = new Gtk.Label ("") { xalign = 0.0f, wrap = true, lines = 2, ellipsize = Pango.EllipsizeMode.END, hexpand = true };
            status_lbl.valign = Gtk.Align.CENTER;
            status_lbl.add_css_class ("mz-row-sub");
            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var btn_c = new Gtk.Button.with_label ("取消"); btn_c.add_css_class ("mz-btn-soft"); btn_c.valign = Gtk.Align.CENTER;
            var btn_ok = new Gtk.Button.with_label (entry.text.strip ().length == 0 ? "使用内置" : "连接远程");
            btn_ok.add_css_class ("mz-btn-primary"); btn_ok.valign = Gtk.Align.CENTER;
            bool connecting = false;
            uint delay_src = 0;
            dlg.close_request.connect (() => {
                if (connecting) return true;
                if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                return false;
            });
            btn_c.clicked.connect (() => { if (!connecting) dlg.close (); });
            entry.changed.connect (() => {
                if (!connecting) {
                    status_lbl.remove_css_class ("mz-btn-danger");
                    status_lbl.label = "";
                    status_lbl.tooltip_text = "";
                    btn_ok.label = entry.text.strip ().length == 0 ? "使用内置" : "连接远程";
                }
            });
            var do_submit = () => {
                if (connecting) return;
                connecting = true;
                entry.editable = false;
                var u = entry.text;
                bool is_built_in = u.strip ().length == 0;
                if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                delay_src = Timeout.add (150, () => {
                    delay_src = 0;
                    if (!connecting) return Source.REMOVE;
                    status_lbl.remove_css_class ("mz-btn-danger");
                    status_lbl.label = is_built_in ? "正在切回内置核心…" : "正在检查连接…";
                    return Source.REMOVE;
                });
                new Thread<void> ("muziko-remote", () => {
                    ServiceSummary? sum = null;
                    string err_msg = "";
                    try {
                        client.set_remote (u);
                        sum = client.fetch_summary ();
                    } catch (ServiceError e) {
                        err_msg = e.message;
                    }
                    Idle.add (() => {
                        if (delay_src != 0) { Source.remove (delay_src); delay_src = 0; }
                        connecting = false;
                        entry.editable = true;
                        if (sum == null) {
                            status_lbl.add_css_class ("mz-btn-danger");
                            status_lbl.label = err_msg;
                            status_lbl.tooltip_text = err_msg;
                            entry.grab_focus ();
                            return Source.REMOVE;
                        }
                        dlg.close ();
                        if (is_closed) { remote_changed (); return Source.REMOVE; }
                        cur_summary = sum;
                        lbl_counts.label = @"$(sum.library_count) / $(sum.podcast_count) / $(sum.radio_count)";
                        lbl_uptime.label = format_uptime (current_uptime_sec ());
                        render_remote_rows ();
                        controller.toast_requested (cur_summary.is_remote () ? @"已连接远程服务：$(cur_summary.remote_url)" : "已切回内置核心", false);
                        remote_changed ();
                        return Source.REMOVE;
                    });
                });
            };
            btn_ok.clicked.connect (() => do_submit ());
            entry.activate.connect (() => do_submit ());
            btns.append (status_lbl); btns.append (btn_c); btns.append (btn_ok);
            box.append (hint); box.append (entry); box.append (btns);
            dlg.child = box; dlg.present ();
            if (entry.text.length == 0) entry.grab_focus ();
        }

        private void render_quality_bar () {
            TrackRow.clear_box (qual_bar);
            AudioQuality[] quals = { AudioQuality.STANDARD, AudioQuality.HIGH, AudioQuality.LOSSLESS };
            foreach (var q in quals) {
                var btn = new Gtk.Button.with_label (q.label ());
                btn.add_css_class ("mz-chip");
                if (controller.config.audio_quality == q) btn.add_css_class ("active");
                var target = q;
                btn.clicked.connect (() => {
                    controller.set_quality (target);
                    render_quality_bar ();
                });
                qual_bar.append (btn);
            }
        }

        private int64 current_uptime_sec () {
            return cur_summary.is_remote () ? cur_summary.uptime_sec : (new DateTime.now_utc ().to_unix () - launched_unix);
        }

        private Gtk.Box build_stat_cell (string key, string val, out Gtk.Label out_val) {
            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
            card.add_css_class ("mz-stat-card");

            var k = new Gtk.Label (key);
            k.xalign = 0.0f;
            k.add_css_class ("mz-stat-key");

            var v = new Gtk.Label (val);
            v.xalign = 0.0f;
            v.ellipsize = Pango.EllipsizeMode.END;
            v.add_css_class ("mz-stat-val");

            card.append (k);
            card.append (v);
            out_val = v;
            return card;
        }
    }
}

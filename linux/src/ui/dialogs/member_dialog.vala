namespace Muziko {

    private class QrStage : Gtk.Widget {
        private Gtk.Widget? card;

        public QrStage (Gtk.Widget card) {
            Object (hexpand: true, vexpand: true, overflow: Gtk.Overflow.HIDDEN);
            this.card = card;
            card.halign = Gtk.Align.FILL;
            card.valign = Gtk.Align.FILL;
            card.set_parent (this);
        }

        public override void dispose () {
            if (card != null) {
                card.unparent ();
                card = null;
            }
            base.dispose ();
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural, out int minimum_baseline, out int natural_baseline) {
            if (card != null && card.should_layout ()) {
                int cmin, cnat, mb, nb;
                card.measure (orientation, -1, out cmin, out cnat, out mb, out nb);
            }
            minimum = 0;
            natural = 264;
            minimum_baseline = -1;
            natural_baseline = -1;
        }

        public override void size_allocate (int width, int height, int baseline) {
            if (card == null || !card.should_layout ()) return;
            int side = int.max (0, int.min (264, int.min (width, height)));
            int cmin_w, cnat_w, cmin_h, cnat_h, mb, nb;
            card.measure (Gtk.Orientation.HORIZONTAL, -1, out cmin_w, out cnat_w, out mb, out nb);
            int aw = int.max (side, cmin_w);
            card.measure (Gtk.Orientation.VERTICAL, aw, out cmin_h, out cnat_h, out mb, out nb);
            int ah = int.max (side, cmin_h);
            var pt = Graphene.Point () { x = (float) ((width - aw) / 2), y = (float) ((height - ah) / 2) };
            var tr = new Gsk.Transform ().translate (pt);
            card.allocate (aw, ah, -1, (owned) tr);
        }
    }

    /**
     * 平台账号管理弹窗（对标 macOS 一级扁平弹窗 500×524；只读模式保留概览列表）。
     */
    public class MemberDialog : ModalWindow {
        private PlaybackController controller;
        private ServiceSummary summary;
        private MuzikoClient client;
        private bool alive = true;
        private GenericArray<VIPStatus> current_vips = new GenericArray<VIPStatus> ();
        private GenericArray<SourceMeta> vip_platforms = new GenericArray<SourceMeta> ();

        // 只读列表
        private Gtk.Box? list_box = null;

        // 一级扁平控件
        private Gtk.Box? plat_seg = null;
        private HashTable<string, Gtk.Button> plat_btns = new HashTable<string, Gtk.Button> (str_hash, str_equal);
        private HashTable<string, Gtk.Box> plat_dots = new HashTable<string, Gtk.Box> (str_hash, str_equal);
        private Gtk.Box? status_dot = null;
        private Gtk.Label? status_lbl = null;
        private Gtk.Button? btn_logout = null;
        private Gtk.Box? auth_seg = null;
        private Gtk.Button? btn_tab_qr = null;
        private Gtk.Button? btn_tab_manual = null;

        private Gtk.Box? manual_box = null;
        private Gtk.Label? manual_hint = null;
        private Gtk.TextView? cookie_view = null;
        private Gtk.Label? cookie_placeholder = null;
        private Gtk.Button? btn_open_login = null;
        private Gtk.Button? btn_save = null;

        private Gtk.Box? qr_box = null;
        private Gtk.Label? qr_top_hint = null;
        private Gtk.Picture? qr_picture = null;
        private Gtk.Spinner? qr_spinner = null;
        private Gtk.Label? qr_status = null;

        private string active_platform = "";
        private string active_login_url = "";
        private bool active_supports_qr = false;
        private bool qr_mode = false;
        private bool qr_loading = false;
        private string qr_session_id = "";
        private uint qr_poll_source = 0;
        private int qr_gen = 0;
        private bool qr_polling = false;
        private bool is_saving = false;
        private bool initial_selected = false;

        public signal void vips_updated (GenericArray<VIPStatus>? list);

        public MemberDialog (Gtk.Window parent, PlaybackController ctrl, ServiceSummary summary) {
            base (parent, tr ("平台账号", "Accounts"), 500, 500);
            this.controller = ctrl;
            this.summary = summary;
            this.client = new MuzikoClient ();

            for (int i = 0; i < summary.source_meta.length; i++) {
                if (summary.source_meta[i].supports_vip ()) vip_platforms.add (summary.source_meta[i]);
            }

            if (summary.read_only || vip_platforms.length == 0) {
                int rows_n = int.max (1, (int) vip_platforms.length);
                int dyn_h = 116 + rows_n * 66 + (rows_n - 1) * 10;
                clamp_dialog_size (this, parent, 500, dyn_h);
                build_readonly_ui ();
            } else {
                build_flat_ui ();
            }

            this.close_request.connect (() => { alive = false; stop_qr_poll (); return false; });

            load_vips ();
        }

        private void build_readonly_ui () {
            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.vexpand = true;
            root.margin_top = 4; root.margin_bottom = 18; root.margin_start = 22; root.margin_end = 22;

            var list_hint = new Gtk.Label (tr ("平台账号凭据由主用户统一管理，当前可查看登录状态", "Account cookies are managed by the primary user; view status here"));
            list_hint.xalign = 0.0f; list_hint.wrap = true; list_hint.add_css_class ("mz-row-sub");
            root.append (list_hint);

            var sc = new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vexpand = true };
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            sc.child = list_box;
            root.append (sc);
            outer.append (root);
            set_modal_body (outer, controller, 10);
        }

        private void build_flat_ui () {
            var header = modal_header;
            if (vip_platforms.length > 1) {
                plat_seg = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
                plat_seg.add_css_class ("mz-modal-seg");
                plat_seg.halign = Gtk.Align.CENTER;
                plat_seg.valign = Gtk.Align.CENTER;
                for (int i = 0; i < vip_platforms.length; i++) {
                    var sm = vip_platforms[i];
                    string pid = sm.id;
                    string label = sm.short_name.length > 0 ? sm.short_name : provider_short_name (pid);
                    var inner = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6) { valign = Gtk.Align.CENTER };
                    var dot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { valign = Gtk.Align.CENTER };
                    dot.add_css_class ("mz-plat-dot");
                    var lbl = new Gtk.Label (label);
                    inner.append (dot);
                    inner.append (lbl);
                    var btn = new Gtk.Button ();
                    btn.child = inner;
                    btn.add_css_class ("mz-chip");
                    btn.clicked.connect (() => select_platform (pid));
                    plat_btns.insert (pid, btn);
                    plat_dots.insert (pid, dot);
                    plat_seg.append (btn);
                }
                header.set_center_widget (plat_seg);
            } else {
                header.set_title_text (platform_display_name (vip_platforms[0].id));
            }

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.vexpand = true;
            root.margin_top = 6; root.margin_bottom = 18; root.margin_start = 22; root.margin_end = 22;

            // 固定 46px 单行状态/操作栏
            var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            bar.add_css_class ("mz-vip-bar");
            bar.valign = Gtk.Align.CENTER;
            status_dot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { valign = Gtk.Align.CENTER };
            status_dot.add_css_class ("mz-plat-dot");
            status_lbl = new Gtk.Label (tr ("加载中…", "Loading…")) { xalign = 0.0f, hexpand = true, ellipsize = Pango.EllipsizeMode.END, valign = Gtk.Align.CENTER };
            status_lbl.add_css_class ("mz-row-sub");

            btn_logout = new Gtk.Button.with_label (tr ("退出", "Sign out")) { valign = Gtk.Align.CENTER, visible = false };
            btn_logout.add_css_class ("mz-btn-soft"); btn_logout.add_css_class ("mz-btn-sm"); btn_logout.add_css_class ("mz-btn-danger");
            btn_logout.clicked.connect (on_logout_clicked);

            auth_seg = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2) { valign = Gtk.Align.CENTER, visible = false };
            auth_seg.add_css_class ("mz-modal-seg"); auth_seg.add_css_class ("mz-modal-seg-sm");
            btn_tab_qr = new Gtk.Button.with_label (tr ("扫码", "Scan")); btn_tab_qr.add_css_class ("mz-chip");
            btn_tab_qr.clicked.connect (() => { if (!qr_mode) show_qr_view (false); });
            btn_tab_manual = new Gtk.Button.with_label (tr ("凭据", "Cookie")); btn_tab_manual.add_css_class ("mz-chip");
            btn_tab_manual.clicked.connect (() => { if (qr_mode) show_manual_view (); });
            auth_seg.append (btn_tab_qr); auth_seg.append (btn_tab_manual);

            bar.append (status_dot); bar.append (status_lbl); bar.append (btn_logout); bar.append (auth_seg);
            root.append (bar);

            // 等高主内容区（扫码 / 凭据）
            qr_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { vexpand = true, hexpand = true, visible = false };
            qr_top_hint = new Gtk.Label ("") { halign = Gtk.Align.CENTER, justify = Gtk.Justification.CENTER, wrap = true };
            qr_top_hint.add_css_class ("mz-row-sub");
            qr_picture = new Gtk.Picture () { can_shrink = true, hexpand = true, vexpand = true };
            qr_spinner = new Gtk.Spinner () { spinning = false, visible = false, halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER };
            qr_spinner.set_size_request (28, 28); qr_spinner.add_css_class ("mz-accent-spinner");
            var qr_ov = new Gtk.Overlay () { hexpand = true, vexpand = true };
            qr_ov.child = qr_picture; qr_ov.add_overlay (qr_spinner);
            var qr_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            qr_card.add_css_class ("mz-qr-card");
            qr_card.tooltip_text = tr ("点击刷新二维码", "Click to refresh QR");
            qr_card.append (qr_ov);
            var qr_click = new Gtk.GestureClick ();
            qr_click.released.connect (() => { if (!qr_loading) show_qr_view (true); });
            qr_card.add_controller (qr_click);
            qr_status = new Gtk.Label ("") { halign = Gtk.Align.CENTER, wrap = true };
            qr_status.add_css_class ("mz-row-sub"); qr_status.add_css_class ("mz-qr-status");
            qr_box.append (qr_top_hint); qr_box.append (new QrStage (qr_card)); qr_box.append (qr_status);
            root.append (qr_box);

            manual_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10) { vexpand = true, hexpand = true, visible = false };
            manual_hint = new Gtk.Label ("") { xalign = 0.0f, wrap = true, visible = false };
            manual_hint.add_css_class ("mz-row-sub");
            manual_box.append (manual_hint);
            cookie_view = new Gtk.TextView () { wrap_mode = Gtk.WrapMode.WORD_CHAR };
            cookie_view.add_css_class ("mz-mono");
            cookie_view.buffer.changed.connect (sync_cookie_input_ui);
            var cookie_sc = new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC, vexpand = true, child = cookie_view };
            cookie_placeholder = new Gtk.Label (tr ("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL")) { xalign = 0.0f, halign = Gtk.Align.START, valign = Gtk.Align.START, can_target = false };
            cookie_placeholder.add_css_class ("mz-cookie-placeholder");
            var cookie_ov = new Gtk.Overlay () { vexpand = true, child = cookie_sc };
            cookie_ov.add_overlay (cookie_placeholder);
            var tv_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { vexpand = true };
            tv_card.add_css_class ("mz-cookie-box"); tv_card.append (cookie_ov);
            manual_box.append (tv_card);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { hexpand = true };
            btn_open_login = new Gtk.Button () { valign = Gtk.Align.CENTER, visible = false };
            var login_open_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            var login_open_ico = new Gtk.Image.from_icon_name ("mz-globe-symbolic"); login_open_ico.pixel_size = 14;
            login_open_box.append (login_open_ico);
            login_open_box.append (new Gtk.Label (tr ("打开官网", "Open Site")));
            btn_open_login.child = login_open_box;
            btn_open_login.add_css_class ("mz-btn-soft");
            btn_open_login.clicked.connect (() => { if (active_login_url.length > 0) open_external_uri (this, active_login_url); });
            var btn_sp = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true };
            btn_save = new Gtk.Button.with_label (tr ("保存", "Save")) { valign = Gtk.Align.CENTER };
            btn_save.add_css_class ("mz-btn-primary");
            btn_save.clicked.connect (save_cookie);
            btns.append (btn_open_login); btns.append (btn_sp); btns.append (btn_save);
            manual_box.append (btns);
            root.append (manual_box);

            outer.append (root);
            set_modal_body (outer, controller, 10);

            active_platform = vip_platforms[0].id;
        }

        private string platform_display_name (string code) {
            var m = summary.find_source_meta (code);
            return (m != null && m.name.length > 0) ? m.name : provider_full_name (code);
        }

        private VIPStatus? find_vip (string code) {
            for (int i = 0; i < current_vips.length; i++) {
                if (current_vips[i].platform == code) return current_vips[i];
            }
            return null;
        }

        private static string format_vip_summary (VIPStatus? found, bool read_only) {
            if (found == null || !found.logged_in) {
                return read_only ? tr ("未登录 · 由主用户管理", "Not signed in · Managed by primary user") : tr ("未登录", "Not signed in");
            }
            var parts = new GenericArray<string> ();
            if (found.nickname.length > 0) parts.add (found.nickname);
            if (found.vip_label.length > 0) parts.add (found.vip_label);
            if (found.token_state == "invalid") parts.add (tr ("已失效", "Expired"));
            else if (found.token_state != "valid") parts.add (tr ("待验证", "Unverified"));
            if (found.token_reason.length > 0) parts.add (found.token_reason);
            if (parts.length == 0) parts.add (tr ("已登录", "Signed in"));
            return string.joinv (" · ", parts.data);
        }

        private static void apply_dot_state (Gtk.Widget dot, string st_key) {
            dot.remove_css_class ("valid");
            dot.remove_css_class ("untested");
            dot.remove_css_class ("invalid");
            if (st_key != "none") dot.add_css_class (st_key);
        }

        private void load_vips () {
            if (list_box != null) {
                TrackRow.clear_box (list_box);
                var loading = new Gtk.Label (tr ("正在加载会员状态…", "Loading account status…"));
                loading.add_css_class ("mz-muted");
                list_box.append (loading);
            }
            new Thread<void> ("muziko-vips", () => {
                try {
                    var list = client.fetch_vips ();
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        apply_vips (list);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        if (list_box != null) {
                            TrackRow.clear_box (list_box);
                            var lbl = new Gtk.Label (err.length > 0 ? err : tr ("加载失败", "Load failed"));
                            lbl.add_css_class ("mz-muted");
                            list_box.append (lbl);
                        } else {
                            if (!initial_selected && vip_platforms.length > 0) {
                                select_platform (active_platform, true);
                            }
                            if (status_lbl != null) status_lbl.label = err.length > 0 ? err : tr ("加载失败", "Load failed");
                        }
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void apply_vips (GenericArray<VIPStatus> vips) {
            current_vips = vips;
            if (list_box != null) { render_readonly_vips (vips); return; }
            for (int i = 0; i < vip_platforms.length; i++) {
                var pid = vip_platforms[i].id;
                var dot = plat_dots.lookup (pid);
                if (dot == null) continue;
                var v = find_vip (pid);
                bool logged = v != null && v.logged_in;
                string st_key = logged ? (v.token_state == "valid" ? "valid" : (v.token_state == "invalid" ? "invalid" : "untested")) : "none";
                apply_dot_state (dot, st_key);
            }
            if (!initial_selected && vip_platforms.length > 0) {
                string target = vip_platforms[0].id;
                string? first_logged_out = null;
                for (int i = 0; i < vip_platforms.length; i++) {
                    var v = find_vip (vip_platforms[i].id);
                    if (v != null && v.logged_in && v.token_state == "invalid") { target = vip_platforms[i].id; first_logged_out = null; break; }
                    if (first_logged_out == null && (v == null || !v.logged_in)) first_logged_out = vip_platforms[i].id;
                }
                if (first_logged_out != null) target = first_logged_out;
                select_platform (target, true);
                return;
            }
            refresh_active_status_bar ();
            if (cookie_view != null && cookie_view.buffer.text.strip ().length == 0) {
                var v = find_vip (active_platform);
                if (v != null && v.cookie.length > 0) cookie_view.buffer.text = v.cookie;
            }
        }

        private void render_readonly_vips (GenericArray<VIPStatus> vips) {
            if (list_box == null) return;
            TrackRow.clear_box (list_box);
            for (int idx = 0; idx < vip_platforms.length; idx++) {
                var sm = vip_platforms[idx];
                var found = find_vip (sm.id);
                bool logged = found != null && found.logged_in;
                string st_key = logged ? (found.token_state == "valid" ? "valid" : (found.token_state == "invalid" ? "invalid" : "untested")) : "none";
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                row.add_css_class ("mz-vip-row");
                string raw_short = sm.short_name.length > 0 ? sm.short_name : provider_short_name (sm.id);
                bool is_stamp = (raw_short.length == 3 || raw_short.length == 4) && raw_short[0].isalnum () && raw_short[1].isalnum () && raw_short[2].isalnum () && (raw_short.length == 3 || raw_short[3].isalnum ());
                var badge = new Gtk.Label (is_stamp ? @"$(raw_short.substring (0, 2))\n$(raw_short.substring (2))" : raw_short) { justify = Gtk.Justification.CENTER, valign = Gtk.Align.CENTER };
                badge.add_css_class ("mz-vip-dot");
                if (is_stamp) badge.add_css_class ("stamp");
                if (logged) badge.add_css_class (st_key);
                row.append (badge);

                string status_text = format_vip_summary (found, true);
                var sub = new Gtk.Label (status_text) { xalign = 0.0f, hexpand = true, valign = Gtk.Align.CENTER, wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, lines = 2, ellipsize = Pango.EllipsizeMode.END, tooltip_text = status_text };
                if (logged) sub.add_css_class (@"mz-vip-status-$st_key");
                else sub.add_css_class ("mz-row-sub");
                row.append (sub);
                list_box.append (row);
            }
        }

        private void refresh_active_status_bar () {
            if (status_lbl == null || status_dot == null || btn_logout == null) return;
            var found = find_vip (active_platform);
            bool logged = found != null && found.logged_in;
            string st_key = logged ? (found.token_state == "valid" ? "valid" : (found.token_state == "invalid" ? "invalid" : "untested")) : "none";
            apply_dot_state (status_dot, st_key);
            string txt = format_vip_summary (found, false);
            status_lbl.label = txt;
            status_lbl.tooltip_text = txt;
            status_lbl.remove_css_class ("mz-vip-status-valid");
            status_lbl.remove_css_class ("mz-vip-status-untested");
            status_lbl.remove_css_class ("mz-vip-status-invalid");
            status_lbl.remove_css_class ("mz-row-sub");
            status_lbl.add_css_class (logged ? @"mz-vip-status-$st_key" : "mz-row-sub");
            btn_logout.visible = logged;
            btn_logout.sensitive = logged;
        }

        private void select_platform (string pid, bool force = false) {
            if (!force && active_platform == pid) return;
            initial_selected = true;
            stop_qr_poll ();
            active_platform = pid;
            plat_btns.foreach ((id, btn) => {
                if (id == pid) btn.add_css_class ("active");
                else btn.remove_css_class ("active");
            });
            var meta = summary.find_source_meta (pid);
            string disp = platform_display_name (pid);
            active_login_url = (meta != null) ? meta.login_url : "";
            active_supports_qr = (meta != null && meta.supports_qr);
            if (auth_seg != null) auth_seg.visible = active_supports_qr;
            if (qr_top_hint != null) qr_top_hint.visible = false;
            if (manual_hint != null) {
                string h = (meta != null) ? meta.manual_hint : "";
                manual_hint.label = h;
                manual_hint.visible = h.length > 0;
            }
            if (btn_open_login != null) {
                btn_open_login.visible = active_login_url.length > 0;
            }
            var found = find_vip (pid);
            if (cookie_view != null) cookie_view.buffer.text = (found != null) ? found.cookie : "";
            sync_cookie_input_ui ();
            refresh_active_status_bar ();

            if (active_supports_qr && qr_mode) show_qr_view (false);
            else show_manual_view ();
        }

        private void sync_cookie_input_ui () {
            if (cookie_view == null || cookie_placeholder == null || btn_save == null) return;
            string txt = cookie_view.buffer.text;
            cookie_placeholder.visible = txt.length == 0;
            btn_save.sensitive = !is_saving && txt.strip ().length > 0;
        }

        private void stop_qr_poll () {
            qr_gen++;
            qr_loading = false;
            if (qr_poll_source != 0) {
                Source.remove (qr_poll_source);
                qr_poll_source = 0;
            }
            qr_session_id = "";
            qr_polling = false;
        }

        private void set_auth_tab (bool is_qr) {
            qr_mode = is_qr;
            if (btn_tab_qr != null && btn_tab_manual != null) {
                if (is_qr) { btn_tab_qr.add_css_class ("active"); btn_tab_manual.remove_css_class ("active"); }
                else { btn_tab_manual.add_css_class ("active"); btn_tab_qr.remove_css_class ("active"); }
            }
            if (qr_box != null) qr_box.visible = is_qr;
            if (manual_box != null) manual_box.visible = !is_qr;
        }

        private void show_qr_view (bool is_refresh) {
            if (!active_supports_qr || qr_picture == null || qr_spinner == null || qr_status == null) { show_manual_view (); return; }
            stop_qr_poll ();
            int my_gen = ++qr_gen;
            qr_loading = true;
            set_auth_tab (true);
            bool has_prev = is_refresh && qr_picture.paintable != null;
            if (!has_prev) {
                qr_picture.set_paintable (null);
                qr_picture.opacity = 1.0;
                qr_status.label = tr ("正在获取二维码…", "Loading QR code…");
            } else {
                qr_picture.opacity = 0.25;
            }
            qr_spinner.visible = true;
            qr_spinner.spinning = true;
            qr_status.remove_css_class ("error");

            string pid = active_platform;
            string disp = platform_display_name (pid);
            new Thread<void> ("muziko-vip-qr-start", () => {
                try {
                    var res = client.start_vip_qr (pid);
                    Idle.add (() => {
                        if (!alive || qr_gen != my_gen || !qr_mode || active_platform != pid) return Source.REMOVE;
                        qr_loading = false;
                        qr_spinner.spinning = false;
                        qr_spinner.visible = false;
                        qr_session_id = res.id;
                        if (res.image_bytes.length > 0) {
                            try { qr_picture.set_paintable (Gdk.Texture.from_bytes (new Bytes (res.image_bytes))); } catch (Error e) {}
                        }
                        qr_picture.opacity = 1.0;
                        if (has_prev) controller.toast_requested (tr ("二维码已刷新", "QR refreshed"), false);
                        qr_status.label = tr (@"使用 $disp App 扫码并确认登录", @"Scan with the $disp app and confirm");
                        qr_poll_source = Timeout.add_seconds (2, () => {
                            if (!alive || qr_gen != my_gen || !qr_mode || qr_session_id.length == 0) {
                                qr_poll_source = 0;
                                return Source.REMOVE;
                            }
                            if (qr_polling) return Source.CONTINUE;
                            qr_polling = true;
                            string sid = qr_session_id;
                            new Thread<void> ("muziko-vip-qr-poll", () => {
                                try {
                                    var pr = client.poll_vip_qr (pid, sid);
                                    Idle.add (() => {
                                        qr_polling = false;
                                        if (!alive || qr_gen != my_gen || qr_session_id != sid) return Source.REMOVE;
                                        if (pr.status == "scanned") {
                                            qr_status.label = tr ("已扫码，请在其他设备上确认登录", "Scanned — confirm on your device");
                                        } else if (pr.status == "expired" || pr.status == "failed") {
                                            stop_qr_poll ();
                                            qr_picture.opacity = 0.2;
                                            if (pr.status == "failed") qr_status.add_css_class ("error");
                                            qr_status.label = (pr.status == "failed")
                                                ? (pr.message.length > 0 ? pr.message : tr ("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above"))
                                                : tr ("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh");
                                        } else if (pr.status == "ok") {
                                            stop_qr_poll ();
                                            if (pr.vips != null) apply_vips (pr.vips);
                                            else load_vips ();
                                            vips_updated (pr.vips);
                                            controller.toast_requested (tr (@"已登录：$disp", @"Signed in: $disp"), false);
                                            show_manual_view ();
                                        }
                                        return Source.REMOVE;
                                    });
                                } catch (ServiceError e) {
                                    Idle.add (() => { qr_polling = false; return Source.REMOVE; });
                                }
                            });
                            return Source.CONTINUE;
                        });
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive || qr_gen != my_gen) return Source.REMOVE;
                        qr_loading = false;
                        qr_spinner.spinning = false;
                        qr_spinner.visible = false;
                        if (qr_picture.paintable != null) qr_picture.opacity = 0.2;
                        qr_status.add_css_class ("error");
                        qr_status.label = err.length > 0 ? err : tr ("获取二维码失败", "Failed to load QR code");
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void show_manual_view () {
            stop_qr_poll ();
            set_auth_tab (false);
            sync_cookie_input_ui ();
            if (cookie_view != null && cookie_view.buffer.text.length == 0) cookie_view.grab_focus ();
        }

        private void save_cookie () {
            if (cookie_view == null || btn_save == null) return;
            var cookie = cookie_view.buffer.text;
            if (cookie.strip ().length == 0 || is_saving) {
                controller.toast_requested (tr ("请粘贴 Cookie 或 Copy as cURL", "Please paste Cookie or Copy as cURL"), true);
                return;
            }
            string pid = active_platform;
            string disp = platform_display_name (pid);
            is_saving = true;
            btn_save.label = tr ("保存中…", "Saving…");
            btn_save.sensitive = false;
            new Thread<void> ("muziko-vip-save", () => {
                try {
                    var list = client.save_vip (pid, cookie);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_saving = false;
                        btn_save.label = tr ("保存", "Save");
                        apply_vips (list);
                        sync_cookie_input_ui ();
                        vips_updated (list);
                        controller.toast_requested (tr (@"已保存：$disp", @"Saved: $disp"), false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_saving = false;
                        btn_save.label = tr ("保存", "Save");
                        sync_cookie_input_ui ();
                        controller.toast_requested (err.length > 0 ? err : tr ("保存失败", "Save failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void on_logout_clicked () {
            if (btn_logout == null || active_platform.length == 0) return;
            string pid = active_platform;
            string disp = platform_display_name (pid);
            btn_logout.sensitive = false;
            new Thread<void> ("muziko-vip-del", () => {
                try {
                    var list = client.delete_vip (pid);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        if (active_platform == pid && cookie_view != null) cookie_view.buffer.text = "";
                        apply_vips (list);
                        sync_cookie_input_ui ();
                        vips_updated (list);
                        controller.toast_requested (tr (@"已退出：$disp", @"Signed out: $disp"), false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        if (btn_logout != null) btn_logout.sensitive = true;
                        controller.toast_requested (err.length > 0 ? err : tr ("退出失败", "Sign out failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        public override void dispose () {
            alive = false;
            stop_qr_poll ();
            base.dispose ();
        }
    }

    public class TransferDialog : ModalWindow {
        public signal void imported (string kind, ServiceSummary? health, GenericArray<VIPStatus>? vips);

        private PlaybackController controller;
        private MuzikoClient client = new MuzikoClient ();
        private string kind;
        private string kind_label;
        private Gtk.Button btn_tab_qr;
        private Gtk.Button btn_tab_text;
        private Gtk.Box qr_box;
        private QrStage qr_stage;
        private Gtk.Picture qr_picture;
        private Gtk.Spinner qr_spinner;
        private Gtk.Label qr_status;
        private Gtk.Button btn_open;
        private Gtk.Box text_box;
        private Gtk.TextView text_view;
        private Gtk.Label text_placeholder;
        private Gtk.Label text_err;
        private Gtk.Button btn_copy;
        private Gtk.Button btn_imp;
        private string local_url = "";
        private string session_id = "";
        private uint poll_source = 0;
        private int gen = 0;
        private bool polling = false;
        private bool qr_loading = false;
        private bool is_copying = false;
        private bool is_importing = false;
        private bool alive = true;

        public TransferDialog (Gtk.Window parent, PlaybackController ctrl, string kind) {
            string kl = kind == "vip" ? tr ("平台账号", "Platform Accounts") : (kind == "sources" ? tr ("动态音源", "Dynamic Sources") : tr ("用户数据", "User Data"));
            base (parent, tr (@"$(kl)迁移", @"$kl Transfer"), 500, 500);
            this.controller = ctrl;
            this.kind = kind;
            this.kind_label = kl;
            close_request.connect (() => { alive = false; stop_session (); return false; });

            var header = modal_header;
            var seg = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            seg.add_css_class ("mz-modal-seg"); seg.halign = Gtk.Align.CENTER; seg.valign = Gtk.Align.CENTER;
            btn_tab_qr = new Gtk.Button.with_label (tr ("扫码", "Scan")); btn_tab_qr.add_css_class ("mz-chip");
            btn_tab_text = new Gtk.Button.with_label (tr ("天书", "Tianshu")); btn_tab_text.add_css_class ("mz-chip");
            btn_tab_qr.clicked.connect (() => switch_tab (true));
            btn_tab_text.clicked.connect (() => switch_tab (false));
            seg.append (btn_tab_qr); seg.append (btn_tab_text);
            header.set_center_widget (seg);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.vexpand = true;
            root.margin_top = 4; root.margin_bottom = 18; root.margin_start = 22; root.margin_end = 22;

            qr_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            qr_box.vexpand = true; qr_box.hexpand = true;
            qr_picture = new Gtk.Picture () { can_shrink = true, hexpand = true, vexpand = true };
            qr_spinner = new Gtk.Spinner () { spinning = false, visible = false, halign = Gtk.Align.CENTER, valign = Gtk.Align.CENTER };
            qr_spinner.set_size_request (28, 28);
            qr_spinner.add_css_class ("mz-accent-spinner");
            var qr_ov = new Gtk.Overlay () { hexpand = true, vexpand = true };
            qr_ov.child = qr_picture;
            qr_ov.add_overlay (qr_spinner);
            var qr_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            qr_card.add_css_class ("mz-qr-card"); qr_card.tooltip_text = tr ("点击刷新二维码", "Click to refresh QR");
            qr_card.append (qr_ov);
            var qr_click = new Gtk.GestureClick ();
            qr_click.released.connect (() => { if (!qr_loading) start_qr (); });
            qr_card.add_controller (qr_click);
            qr_stage = new QrStage (qr_card);
            qr_status = new Gtk.Label (""); qr_status.halign = Gtk.Align.CENTER; qr_status.wrap = true; qr_status.add_css_class ("mz-row-sub"); qr_status.add_css_class ("mz-qr-status");
            btn_open = new Gtk.Button ();
            var open_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            var open_ico = new Gtk.Image.from_icon_name ("mz-globe-symbolic"); open_ico.pixel_size = 14;
            open_box.append (open_ico); open_box.append (new Gtk.Label (tr ("打开迁移页", "Open Transfer Page")));
            btn_open.child = open_box;
            btn_open.add_css_class ("mz-btn-soft"); btn_open.halign = Gtk.Align.CENTER; btn_open.visible = false;
            btn_open.clicked.connect (() => { if (local_url.length > 0) open_external_uri (this, local_url); });
            qr_box.append (qr_stage); qr_box.append (qr_status); qr_box.append (btn_open);
            root.append (qr_box);

            text_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            text_box.vexpand = true; text_box.visible = false;
            var hint = new Gtk.Label (kind == "vip" ? tr ("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste Tianshu / JSON below (contains credentials)") : (kind == "sources" ? tr ("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON / 链接导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON / URL below") : tr ("复制用户数据天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy user data Tianshu to another device, or paste Tianshu / JSON below")));
            hint.xalign = 0.0f; hint.wrap = true; hint.add_css_class ("mz-row-sub");
            text_view = new Gtk.TextView ();
            text_view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            text_view.add_css_class ("mz-mono");
            text_view.buffer.changed.connect (() => sync_text_input_ui ());
            var sc = new Gtk.ScrolledWindow () { hscrollbar_policy = Gtk.PolicyType.NEVER, vscrollbar_policy = Gtk.PolicyType.AUTOMATIC, vexpand = true };
            sc.child = text_view;
            text_placeholder = new Gtk.Label (tr ("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import"));
            text_placeholder.xalign = 0.0f;
            text_placeholder.halign = Gtk.Align.START;
            text_placeholder.valign = Gtk.Align.START;
            text_placeholder.can_target = false;
            text_placeholder.add_css_class ("mz-cookie-placeholder");
            var text_ov = new Gtk.Overlay ();
            text_ov.vexpand = true;
            text_ov.child = sc;
            text_ov.add_overlay (text_placeholder);
            var tv_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { vexpand = true }; tv_card.add_css_class ("mz-cookie-box"); tv_card.append (text_ov);
            text_err = new Gtk.Label ("") { xalign = 0.0f, wrap = true, visible = false };
            text_err.add_css_class ("mz-qr-status"); text_err.add_css_class ("error");
            var foot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btn_copy = new Gtk.Button (); btn_copy.add_css_class ("mz-btn-soft");
            var cp_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            var cp_ico = new Gtk.Image.from_icon_name ("edit-copy-symbolic"); cp_ico.pixel_size = 14;
            cp_box.append (cp_ico); cp_box.append (new Gtk.Label (tr ("复制天书", "Copy Tianshu")));
            btn_copy.child = cp_box;
            btn_copy.clicked.connect (do_copy);
            var sp = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { hexpand = true };
            btn_imp = new Gtk.Button.with_label (tr ("导入", "Import")); btn_imp.add_css_class ("mz-btn-primary");
            btn_imp.clicked.connect (do_import);
            foot.append (btn_copy); foot.append (sp); foot.append (btn_imp);
            text_box.append (hint); text_box.append (tv_card); text_box.append (text_err); text_box.append (foot);
            root.append (text_box);

            outer.append (root);
            set_modal_body (outer, ctrl, 10);
            sync_text_input_ui ();
            switch_tab (true);
        }

        private void sync_text_input_ui (bool clear_err = true) {
            string txt = text_view.buffer.text;
            text_placeholder.visible = txt.length == 0;
            if (clear_err) text_err.visible = false;
            btn_imp.sensitive = !is_importing && txt.strip ().length > 0;
        }

        private void stop_session () {
            gen++;
            if (poll_source != 0) { Source.remove (poll_source); poll_source = 0; }
            polling = false;
            qr_loading = false;
            session_id = "";
        }

        private void switch_tab (bool is_qr) {
            if (is_qr) { btn_tab_qr.add_css_class ("active"); btn_tab_text.remove_css_class ("active"); }
            else { btn_tab_text.add_css_class ("active"); btn_tab_qr.remove_css_class ("active"); }
            qr_box.visible = is_qr; text_box.visible = !is_qr;
            if (is_qr) {
                start_qr ();
            } else {
                stop_session ();
                sync_text_input_ui ();
                if (text_view.buffer.text.length == 0) text_view.grab_focus ();
            }
        }

        private void start_qr () {
            bool is_refresh = qr_picture.paintable != null;
            stop_session ();
            int my_gen = ++gen;
            qr_loading = true;
            qr_status.remove_css_class ("error");
            if (!is_refresh) { qr_status.label = tr ("正在准备局域网传输…", "Starting local transfer…"); btn_open.visible = false; }
            else { qr_picture.opacity = 0.25; }
            qr_spinner.visible = true; qr_spinner.spinning = true;
            new Thread<void> ("muziko-tf-start", () => {
                try {
                    var res = client.transfer_start (kind);
                    if (!alive || gen != my_gen) return;
                    Idle.add (() => {
                        if (!alive || gen != my_gen || !qr_box.visible) return Source.REMOVE;
                        qr_loading = false;
                        qr_spinner.spinning = false; qr_spinner.visible = false; qr_picture.opacity = 1.0;
                        session_id = res.id; local_url = res.local_url;
                        qr_stage.visible = res.has_lan && res.qr_bytes.length > 0;
                        if (res.qr_bytes.length > 0) { try { qr_picture.set_paintable (Gdk.Texture.from_bytes (new Bytes (res.qr_bytes))); } catch (Error e) {} }
                        btn_open.visible = local_url.length > 0;
                        if (is_refresh) controller.toast_requested (tr ("二维码已刷新", "QR refreshed"), false);
                        qr_status.label = res.has_lan ? tr (@"其他设备扫码，可导出或导入「$kind_label」", @"Scan from another device to export or import $kind_label") : tr ("未检测到局域网，可点击下方打开迁移页", "No LAN detected — open transfer page below");
                        poll_source = Timeout.add (1500, () => {
                            if (!alive || gen != my_gen || !qr_box.visible || session_id.length == 0) { poll_source = 0; return Source.REMOVE; }
                            if (polling) return Source.CONTINUE;
                            polling = true; string sid = session_id;
                            new Thread<void> ("muziko-tf-poll", () => {
                                try {
                                    var pr = client.transfer_poll (sid);
                                    Idle.add (() => {
                                        polling = false;
                                        if (!alive || gen != my_gen || session_id != sid) return Source.REMOVE;
                                        if (pr.received) {
                                            qr_status.label = tr ("已接收数据，可继续传输或关闭窗口", "Data received — continue transferring or close");
                                            imported (pr.kind.length > 0 ? pr.kind : kind, pr.health, pr.vips);
                                        } else if (pr.status == "expired") {
                                            stop_session ();
                                            qr_picture.opacity = 0.2;
                                            qr_status.label = tr ("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh");
                                        }
                                        return Source.REMOVE;
                                    });
                                } catch (ServiceError e) { Idle.add (() => { polling = false; return Source.REMOVE; }); }
                            });
                            return Source.CONTINUE;
                        });
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => { if (alive && gen == my_gen) { qr_loading = false; qr_spinner.spinning = false; if (qr_picture.paintable != null) qr_picture.opacity = 0.2; qr_spinner.visible = false; qr_status.add_css_class ("error"); qr_status.label = err; } return Source.REMOVE; });
                }
            });
        }

        private void do_copy () {
            if (is_copying) return;
            is_copying = true;
            btn_copy.sensitive = false;
            new Thread<void> ("muziko-tf-exp", () => {
                try {
                    var exp = client.transfer_export (kind);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_copying = false;
                        btn_copy.sensitive = true;
                        if (exp.empty || exp.tianshu.length == 0) { controller.toast_requested (tr ("当前暂无可导出内容", "Nothing to export"), true); return Source.REMOVE; }
                        var disp = Gdk.Display.get_default ();
                        if (disp != null) disp.get_clipboard ().set_text (exp.tianshu);
                        controller.toast_requested (tr ("已复制", "Copied"), false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_copying = false;
                        btn_copy.sensitive = true;
                        controller.toast_requested (err.length > 0 ? err : tr ("导出失败", "Export failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void do_import () {
            var raw = text_view.buffer.text.strip ();
            if (raw.length == 0 || is_importing) return;
            is_importing = true;
            btn_imp.label = tr ("导入中…", "Importing…");
            sync_text_input_ui ();
            new Thread<void> ("muziko-tf-imp", () => {
                try {
                    var res = client.transfer_import (kind, raw);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_importing = false;
                        imported (res.kind.length > 0 ? res.kind : kind, res.health, res.vips);
                        close ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        is_importing = false;
                        btn_imp.label = tr ("导入", "Import");
                        sync_text_input_ui (false);
                        text_err.label = err.length > 0 ? err : tr ("导入失败", "Import failed");
                        text_err.visible = true;
                        return Source.REMOVE;
                    });
                }
            });
        }

        public override void dispose () { alive = false; stop_session (); base.dispose (); }
    }
}

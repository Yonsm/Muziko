namespace Muziko {

    /**
     * 会员登录与音质分段弹窗（标准 / 极高 / 无损 + 扫码登录与粘贴 Cookie 凭据管理）。
     */
    public class MemberDialog : Gtk.Window {
        private PlaybackController controller;
        private ServiceSummary summary;
        private MuzikoClient client;
        private Gtk.HeaderBar header_bar;
        private Gtk.Label title_lbl;
        private Gtk.Box q_row;
        private Gtk.Box qual_bar;
        private Gtk.ScrolledWindow list_scroller;
        private Gtk.Box list_box;
        private Gtk.Box manual_box;
        private Gtk.Label manual_hint;
        private Gtk.Box qr_box;
        private Gtk.Picture qr_picture;
        private Gtk.Label qr_status;
        private Gtk.Button btn_open_login;
        private Gtk.Button btn_qr_refresh;
        private Gtk.TextView cookie_view;
        private Gtk.Button btn_back;
        private Gtk.Box auth_tab_bar;
        private Gtk.Button btn_tab_qr;
        private Gtk.Button btn_tab_manual;
        private Gtk.Box btns_box;
        private Gtk.Button btn_save;
        private Gtk.Label list_hint;

        private string active_platform = "";
        private string active_login_url = "";
        private string qr_session_id = "";
        private uint qr_poll_source = 0;
        private int qr_gen = 0;
        private bool qr_polling = false;
        private bool alive = true;
        private GenericArray<VIPStatus> current_vips = new GenericArray<VIPStatus> ();

        public signal void vips_updated (GenericArray<VIPStatus>? list);

        public MemberDialog (Gtk.Window parent, PlaybackController ctrl, ServiceSummary summary) {
            Object (
                transient_for: parent,
                modal: true,
                title: "会员登录"
            );
            clamp_dialog_size (this, parent, 500, 480);
            this.controller = ctrl;
            this.summary = summary;
            this.client = new MuzikoClient ();
            add_css_class ("muziko-window");

            this.close_request.connect (() => {
                alive = false;
                return false;
            });

            // 原生 GTK4 HeaderBar：居中标题 + 左上返回（子视图显示）+ 系统右上关闭
            header_bar = new Gtk.HeaderBar ();
            header_bar.show_title_buttons = true;
            title_lbl = new Gtk.Label ("会员登录");
            title_lbl.add_css_class ("title");
            header_bar.title_widget = title_lbl;

            btn_back = new Gtk.Button.from_icon_name ("go-previous-symbolic");
            btn_back.tooltip_text = "返回";
            btn_back.visible = false;
            btn_back.clicked.connect (show_list_view);
            header_bar.pack_start (btn_back);
            set_titlebar (header_bar);

            auth_tab_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            auth_tab_bar.add_css_class ("mz-seg-box");
            auth_tab_bar.halign = Gtk.Align.CENTER;
            btn_tab_manual = new Gtk.Button.with_label ("凭据");
            btn_tab_manual.add_css_class ("mz-chip");
            btn_tab_manual.clicked.connect (() => { if (active_platform.length > 0 && !manual_box.visible) show_manual_view (active_platform); });
            btn_tab_qr = new Gtk.Button.with_label ("扫码");
            btn_tab_qr.add_css_class ("mz-chip");
            btn_tab_qr.clicked.connect (() => { if (active_platform.length > 0 && !qr_box.visible) show_qr_view (active_platform); });
            auth_tab_bar.append (btn_tab_manual);
            auth_tab_bar.append (btn_tab_qr);

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            root.margin_top = 16;
            root.margin_bottom = 20;
            root.margin_start = 22;
            root.margin_end = 22;

            list_hint = new Gtk.Label ("支持扫码或输入凭据登录各平台会员；凭据仅保存在本机");
            list_hint.xalign = 0.0f;
            list_hint.wrap = true;
            list_hint.add_css_class ("mz-row-sub");
            root.append (list_hint);

            // 音质分段：标准 / 极高 / 无损
            q_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            var q_lbl = new Gtk.Label ("音质");
            q_lbl.add_css_class ("mz-row-sub");
            qual_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            qual_bar.add_css_class ("mz-seg-box");
            q_row.append (q_lbl);
            q_row.append (qual_bar);
            root.append (q_row);
            render_quality_bar ();

            // 平台列表
            list_scroller = new Gtk.ScrolledWindow ();
            list_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            list_scroller.vexpand = true;
            list_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            list_scroller.child = list_box;
            root.append (list_scroller);

            // 手动粘贴 Cookie 面板（带垂直滚动条）
            manual_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            manual_box.vexpand = true;
            manual_box.visible = false;
            manual_hint = new Gtk.Label ("");
            manual_hint.xalign = 0.0f;
            manual_hint.wrap = true;
            manual_hint.add_css_class ("mz-row-sub");
            cookie_view = new Gtk.TextView ();
            cookie_view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            var cookie_scroller = new Gtk.ScrolledWindow ();
            cookie_scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            cookie_scroller.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;
            cookie_scroller.vexpand = true;
            cookie_scroller.set_size_request (-1, 120);
            cookie_scroller.child = cookie_view;
            var tv_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            tv_card.vexpand = true;
            tv_card.add_css_class ("mz-card");
            tv_card.append (cookie_scroller);
            manual_box.append (manual_hint);
            manual_box.append (tv_card);
            root.append (manual_box);

            // 扫码登录面板
            qr_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            qr_box.vexpand = true;
            qr_box.hexpand = true;
            qr_box.visible = false;
            qr_picture = new Gtk.Picture ();
            qr_picture.set_size_request (160, 160);
            qr_picture.can_shrink = true;
            var qr_frame = new Gtk.AspectFrame (0.5f, 0.5f, 1.0f, false);
            qr_frame.vexpand = true;
            qr_frame.hexpand = true;
            qr_frame.child = qr_picture;
            qr_status = new Gtk.Label ("");
            qr_status.halign = Gtk.Align.CENTER;
            qr_status.wrap = true;
            qr_status.add_css_class ("mz-row-sub");
            qr_box.append (qr_frame);
            qr_box.append (qr_status);
            root.append (qr_box);

            // 底部按钮（仅子视图显示）
            btns_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns_box.hexpand = true;
            btns_box.visible = false;

            btn_open_login = new Gtk.Button.with_label ("打开登录页 ↗");
            btn_open_login.add_css_class ("mz-btn-soft");
            btn_open_login.valign = Gtk.Align.CENTER;
            btn_open_login.visible = false;
            btn_open_login.clicked.connect (() => {
                if (active_login_url.length > 0) {
                    try { AppInfo.launch_default_for_uri (active_login_url, null); } catch (Error e) {}
                }
            });

            btn_qr_refresh = new Gtk.Button.with_label ("刷新二维码");
            btn_qr_refresh.add_css_class ("mz-btn-soft");
            btn_qr_refresh.valign = Gtk.Align.CENTER;
            btn_qr_refresh.visible = false;
            btn_qr_refresh.clicked.connect (() => {
                if (active_platform.length > 0) show_qr_view (active_platform);
            });

            var btn_spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            btn_spacer.hexpand = true;

            btn_save = new Gtk.Button.with_label ("保存");
            btn_save.add_css_class ("mz-btn-primary");
            btn_save.valign = Gtk.Align.CENTER;
            btn_save.visible = false;
            btn_save.clicked.connect (save_cookie);

            btns_box.append (btn_open_login);
            btns_box.append (btn_qr_refresh);
            btns_box.append (btn_spacer);
            btns_box.append (btn_save);
            root.append (btns_box);

            child = wrap_dialog_with_toast (this, root, ctrl, 10);
            load_vips ();
        }

        private string platform_display_name (string code) {
            var m = summary.find_source_meta (code);
            return (m != null && m.name.length > 0) ? m.name : provider_full_name (code);
        }

        private void render_quality_bar () {
            clear_box (qual_bar);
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

        private void load_vips () {
            clear_box (list_box);
            var loading = new Gtk.Label ("正在加载会员状态...");
            loading.add_css_class ("mz-muted");
            list_box.append (loading);

            new Thread<void> ("muziko-vips", () => {
                try {
                    var list = client.fetch_vips ();
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        render_vips (list);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        clear_box (list_box);
                        var lbl = new Gtk.Label (@"加载失败：$err");
                        lbl.add_css_class ("mz-muted");
                        list_box.append (lbl);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void render_vips (GenericArray<VIPStatus> vips) {
            current_vips = vips;
            clear_box (list_box);
            for (int idx = 0; idx < summary.source_meta.length; idx++) {
                var sm = summary.source_meta[idx];
                if (!sm.supports_vip ()) continue;
                var code = sm.id;
                VIPStatus? found = null;
                for (int i = 0; i < vips.length; i++) {
                    if (vips[i].platform == code) { found = vips[i]; break; }
                }
                bool logged = found != null && found.logged_in;
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                row.add_css_class ("mz-card");

                string raw_short = sm.short_name.length > 0 ? sm.short_name : provider_short_name (code);
                bool is_stamp = (raw_short.length == 3 || raw_short.length == 4) && raw_short[0].isalnum () && raw_short[1].isalnum () && raw_short[2].isalnum () && (raw_short.length == 3 || raw_short[3].isalnum ());
                var badge = new Gtk.Label (is_stamp ? @"$(raw_short.substring (0, 2))\n$(raw_short.substring (2))" : raw_short);
                badge.justify = Gtk.Justification.CENTER;
                badge.add_css_class ("mz-vip-dot");
                if (is_stamp) badge.add_css_class ("stamp");
                if (logged) badge.add_css_class ("active");
                badge.valign = Gtk.Align.CENTER;
                row.append (badge);

                bool can_edit = !summary.read_only;
                string status_text;
                if (logged) {
                    var sb = new StringBuilder ("● ");
                    if (found.vip_label.length > 0) sb.append (found.vip_label).append (" · ");
                    sb.append (found.token_state == "valid" ? "有效" : (found.token_state == "invalid" ? "已失效" : "待验证"));
                    if (found.nickname.length > 0) sb.append (" · ").append (found.nickname);
                    if (found.token_reason.length > 0) sb.append (" · ").append (found.token_reason);
                    status_text = sb.str;
                } else {
                    status_text = can_edit ? "未登录" : "会员凭据由主用户统一管理";
                }
                var sub = new Gtk.Label (status_text);
                sub.xalign = 0.0f;
                sub.hexpand = true;
                sub.valign = Gtk.Align.CENTER;
                sub.wrap = true;
                sub.wrap_mode = Pango.WrapMode.WORD_CHAR;
                sub.lines = 2;
                sub.ellipsize = Pango.EllipsizeMode.END;
                sub.tooltip_text = status_text;
                sub.add_css_class ("mz-row-sub");
                row.append (sub);

                if (can_edit) {
                    string target_p = code;
                    var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                    actions.valign = Gtk.Align.CENTER;

                    var btn_auth = new Gtk.Button.with_label (logged ? "管理" : "登录");
                    btn_auth.add_css_class ("mz-btn-soft");
                    btn_auth.clicked.connect (() => show_manual_view (target_p));
                    actions.append (btn_auth);

                    if (logged) {
                        var btn_out = new Gtk.Button.with_label ("退出");
                        btn_out.add_css_class ("mz-btn-soft");
                        btn_out.clicked.connect (() => logout_platform (target_p));
                        actions.append (btn_out);
                    }

                    row.append (actions);
                }

                list_box.append (row);
            }
        }

        private void stop_qr_poll () {
            qr_gen++;
            if (qr_poll_source != 0) {
                Source.remove (qr_poll_source);
                qr_poll_source = 0;
            }
            qr_session_id = "";
            qr_polling = false;
        }

        private void set_pane (string mode) {
            bool is_list = (mode == "list"), is_qr = (mode == "qr"), is_manual = (mode == "manual");
            var meta = active_platform.length > 0 ? summary.find_source_meta (active_platform) : null;
            bool show_tabs = !is_list && meta != null && meta.supports_qr;
            header_bar.title_widget = show_tabs ? (Gtk.Widget) auth_tab_bar : (Gtk.Widget) title_lbl;
            if (is_qr) { btn_tab_qr.add_css_class ("active"); btn_tab_manual.remove_css_class ("active"); }
            else { btn_tab_manual.add_css_class ("active"); btn_tab_qr.remove_css_class ("active"); }
            list_hint.visible = is_list;
            q_row.visible = is_list; list_scroller.visible = is_list;
            qr_box.visible = is_qr; manual_box.visible = is_manual;
            btn_back.visible = !is_list; btns_box.visible = !is_list;
            btn_qr_refresh.visible = is_qr;
            btn_save.visible = is_manual;
            if (!is_manual) btn_open_login.visible = false;
        }

        private void set_dialog_title (string text) {
            this.title = text;
            title_lbl.label = text;
        }

        private void show_list_view () {
            stop_qr_poll ();
            active_platform = "";
            active_login_url = "";
            set_dialog_title ("会员登录");
            set_pane ("list");
        }

        private void show_qr_view (string platform) {
            bool is_refresh = (active_platform == platform && qr_box.visible && qr_picture.paintable != null);
            stop_qr_poll ();
            int my_gen = ++qr_gen;
            active_platform = platform;
            active_login_url = "";
            set_dialog_title (platform_display_name (platform));
            set_pane ("qr");
            if (is_refresh) {
                qr_picture.opacity = 0.35;
            } else {
                qr_picture.set_paintable (null);
                qr_picture.opacity = 1.0;
            }
            qr_status.remove_css_class ("error");
            qr_status.label = "正在获取二维码...";

            new Thread<void> ("muziko-vip-qr-start", () => {
                try {
                    var res = client.start_vip_qr (platform);
                    Idle.add (() => {
                        if (!alive || qr_gen != my_gen || !qr_box.visible) return Source.REMOVE;
                        qr_session_id = res.id;
                        if (res.image_bytes.length > 0) {
                            try {
                                var tex = Gdk.Texture.from_bytes (new Bytes (res.image_bytes));
                                qr_picture.set_paintable (tex);
                            } catch (Error e) {}
                        }
                        qr_picture.opacity = 1.0;
                        qr_status.label = @"请使用 $(platform_display_name (platform)) 相关 App 扫描下方二维码并确认登录";
                        qr_poll_source = Timeout.add_seconds (2, () => {
                            if (!alive || qr_gen != my_gen || !qr_box.visible || qr_session_id.length == 0) {
                                qr_poll_source = 0;
                                return Source.REMOVE;
                            }
                            if (qr_polling) return Source.CONTINUE;
                            qr_polling = true;
                            string sid = qr_session_id;
                            new Thread<void> ("muziko-vip-qr-poll", () => {
                                try {
                                    var pr = client.poll_vip_qr (platform, sid);
                                    Idle.add (() => {
                                        qr_polling = false;
                                        if (!alive || qr_gen != my_gen || qr_session_id != sid) return Source.REMOVE;
                                        if (pr.status == "scanned") {
                                            qr_status.label = "已扫码，请在手机上确认登录";
                                        } else if (pr.status == "expired" || pr.status == "failed") {
                                            stop_qr_poll ();
                                            if (pr.status == "failed") qr_status.add_css_class ("error");
                                            qr_status.label = (pr.status == "failed")
                                                ? (pr.message.length > 0 ? pr.message : "扫码受限，请切换上方其他登录方式")
                                                : "二维码已过期，请点击刷新二维码";
                                        } else if (pr.status == "ok") {
                                            stop_qr_poll ();
                                            show_list_view ();
                                            if (pr.vips != null) {
                                                render_vips (pr.vips);
                                                vips_updated (pr.vips);
                                            } else {
                                                load_vips ();
                                            }
                                            controller.toast_requested (@"已登录：$(platform_display_name (platform))", false);
                                        }
                                        return Source.REMOVE;
                                    });
                                } catch (ServiceError e) {
                                    Idle.add (() => {
                                        qr_polling = false;
                                        return Source.REMOVE;
                                    });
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
                        qr_picture.opacity = 1.0;
                        qr_status.label = @"获取二维码失败：$err";
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void show_manual_view (string platform) {
            stop_qr_poll ();
            active_platform = platform;
            set_dialog_title (platform_display_name (platform));
            set_pane ("manual");
            string existing = "";
            for (int i = 0; i < current_vips.length; i++) {
                if (current_vips[i].platform == platform) { existing = current_vips[i].cookie; break; }
            }
            cookie_view.buffer.text = existing;
            if (existing.length == 0) cookie_view.grab_focus ();
            var m = summary.find_source_meta (platform);
            active_login_url = (m != null) ? m.login_url : "";
            btn_open_login.label = @"打开$(platform_display_name (platform)) ↗";
            btn_open_login.visible = active_login_url.length > 0;
            manual_hint.label = (m != null && m.manual_hint.length > 0)
                ? m.manual_hint
                : "粘贴整段 Cookie 或 Copy as cURL";
        }

        public override void dispose () {
            alive = false;
            stop_qr_poll ();
            base.dispose ();
        }

        private void save_cookie () {
            var cookie = cookie_view.buffer.text;
            if (cookie.length == 0) {
                controller.toast_requested ("请粘贴 Cookie 或 Copy as cURL", true);
                return;
            }
            string platform = active_platform;
            btn_save.sensitive = false;
            new Thread<void> ("muziko-vip-save", () => {
                try {
                    var list = client.save_vip (platform, cookie);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        btn_save.sensitive = true;
                        show_list_view ();
                        render_vips (list);
                        vips_updated (list);
                        controller.toast_requested (@"已保存：$(platform_display_name (platform))", false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        btn_save.sensitive = true;
                        controller.toast_requested (@"保存失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private void logout_platform (string platform) {
            new Thread<void> ("muziko-vip-del", () => {
                try {
                    var list = client.delete_vip (platform);
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        render_vips (list);
                        vips_updated (list);
                        controller.toast_requested (@"已退出：$(platform_display_name (platform))", false);
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        controller.toast_requested (@"退出失败：$err", true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        private static void clear_box (Gtk.Box box) {
            Gtk.Widget? child = box.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                box.remove (child);
                child = next;
            }
        }
    }
}

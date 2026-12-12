namespace Muziko {

    /**
     * 会员登录与音质分段弹窗（标准 / 极高 / 无损 + 扫码登录与粘贴 Cookie 凭据管理）。
     */
    public class MemberDialog : Gtk.Window {
        private PlaybackController controller;
        private ServiceSummary summary;
        private MuzikoClient client;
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
        private Gtk.Button btn_qr_manual;
        private Gtk.TextView cookie_view;
        private Gtk.Button btn_back;
        private Gtk.Button btn_close;
        private Gtk.Button btn_save;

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
                title: "会员登录与音质"
            );
            clamp_dialog_size (this, parent, 500, 520);
            this.controller = ctrl;
            this.summary = summary;
            this.client = new MuzikoClient ();
            add_css_class ("muziko-window");

            this.close_request.connect (() => {
                alive = false;
                return false;
            });

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            root.margin_top = 20;
            root.margin_bottom = 20;
            root.margin_start = 22;
            root.margin_end = 22;

            title_lbl = new Gtk.Label ("会员登录");
            title_lbl.xalign = 0.0f;
            title_lbl.add_css_class ("mz-brand-title");
            root.append (title_lbl);

            var hint = new Gtk.Label ("支持扫码或输入凭据登录各平台会员；凭据仅保存在本机");
            hint.xalign = 0.0f;
            hint.wrap = true;
            hint.add_css_class ("mz-row-sub");
            root.append (hint);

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

            // 手动粘贴 Cookie 面板
            manual_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            manual_box.visible = false;
            manual_hint = new Gtk.Label ("");
            manual_hint.xalign = 0.0f;
            manual_hint.wrap = true;
            manual_hint.add_css_class ("mz-row-sub");
            cookie_view = new Gtk.TextView ();
            cookie_view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            cookie_view.set_size_request (-1, 120);
            var tv_card = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            tv_card.add_css_class ("mz-card");
            tv_card.append (cookie_view);
            manual_box.append (manual_hint);
            manual_box.append (tv_card);
            root.append (manual_box);

            // 扫码登录面板
            qr_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            qr_box.visible = false;
            qr_box.halign = Gtk.Align.CENTER;
            qr_box.vexpand = true;
            qr_box.valign = Gtk.Align.CENTER;
            qr_picture = new Gtk.Picture ();
            qr_picture.set_size_request (200, 200);
            qr_picture.halign = Gtk.Align.CENTER;
            qr_picture.can_shrink = true;
            qr_status = new Gtk.Label ("");
            qr_status.halign = Gtk.Align.CENTER;
            qr_status.wrap = true;
            qr_status.add_css_class ("mz-row-sub");
            qr_box.append (qr_picture);
            qr_box.append (qr_status);
            root.append (qr_box);

            // 底部按钮
            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.hexpand = true;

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

            btn_qr_manual = new Gtk.Button.with_label ("输入凭据");
            btn_qr_manual.add_css_class ("mz-btn-soft");
            btn_qr_manual.valign = Gtk.Align.CENTER;
            btn_qr_manual.visible = false;
            btn_qr_manual.clicked.connect (() => {
                if (active_platform.length > 0) show_manual_view (active_platform);
            });

            var btn_spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            btn_spacer.hexpand = true;

            btn_back = new Gtk.Button.with_label ("返回");
            btn_back.add_css_class ("mz-btn-soft");
            btn_back.valign = Gtk.Align.CENTER;
            btn_back.visible = false;
            btn_back.clicked.connect (show_list_view);

            btn_close = new Gtk.Button.with_label ("关闭");
            btn_close.add_css_class ("mz-btn-soft");
            btn_close.valign = Gtk.Align.CENTER;
            btn_close.clicked.connect (() => {
                close ();
            });

            btn_save = new Gtk.Button.with_label ("保存并生效");
            btn_save.add_css_class ("mz-btn-primary");
            btn_save.valign = Gtk.Align.CENTER;
            btn_save.visible = false;
            btn_save.clicked.connect (save_cookie);

            btns.append (btn_open_login);
            btns.append (btn_qr_refresh);
            btns.append (btn_qr_manual);
            btns.append (btn_spacer);
            btns.append (btn_back);
            btns.append (btn_close);
            btns.append (btn_save);
            root.append (btns);

            child = root;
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

                    if (sm.supports_qr) {
                        var btn_qr = new Gtk.Button.with_label ("扫码");
                        btn_qr.add_css_class ("mz-btn-soft");
                        btn_qr.clicked.connect (() => show_qr_view (target_p));
                        actions.append (btn_qr);
                    } else {
                        var btn_auth = new Gtk.Button.with_label ("输入");
                        btn_auth.add_css_class ("mz-btn-soft");
                        btn_auth.clicked.connect (() => show_manual_view (target_p));
                        actions.append (btn_auth);
                    }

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
            q_row.visible = is_list; list_scroller.visible = is_list;
            qr_box.visible = is_qr; manual_box.visible = is_manual;
            btn_close.visible = is_list; btn_back.visible = !is_list;
            btn_qr_refresh.visible = is_qr; btn_qr_manual.visible = is_qr;
            btn_save.visible = is_manual;
            if (!is_manual) btn_open_login.visible = false;
        }

        private void show_list_view () {
            stop_qr_poll ();
            active_platform = "";
            active_login_url = "";
            title_lbl.label = "会员登录";
            set_pane ("list");
        }

        private void show_qr_view (string platform) {
            bool is_refresh = (active_platform == platform && qr_box.visible && qr_picture.paintable != null);
            stop_qr_poll ();
            int my_gen = ++qr_gen;
            active_platform = platform;
            active_login_url = "";
            title_lbl.label = @"扫码登录 · $(platform_display_name (platform))";
            set_pane ("qr");
            if (is_refresh) {
                qr_picture.opacity = 0.35;
            } else {
                qr_picture.set_paintable (null);
                qr_picture.opacity = 1.0;
            }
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
                        qr_status.label = "请使用对应的手机 App 扫描下方二维码并确认登录";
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
                                            qr_status.label = (pr.status == "failed")
                                                ? (pr.message.length > 0 ? pr.message : "扫码受限，请改用输入凭据")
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
            title_lbl.label = @"输入凭据 · $(platform_display_name (platform))";
            set_pane ("manual");
            string existing = "";
            for (int i = 0; i < current_vips.length; i++) {
                if (current_vips[i].platform == platform) { existing = current_vips[i].cookie; break; }
            }
            cookie_view.buffer.text = existing;
            var m = summary.find_source_meta (platform);
            active_login_url = (m != null) ? m.login_url : "";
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
                        controller.toast_requested (@"已保存并生效：$(platform_display_name (platform))", false);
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

namespace Muziko {

    /**
     * 底部悬浮 Dock：
     * - 宽屏（>= 760px）：单条合一（左侧 5 个主导航 Tab + 分割线 + 右侧迷你播放控制）
     * - 窄屏（< 760px）：自动拆分为上下双条（上方迷你播放条 + 下方导航栏），同时通知顶栏隐藏口号
     */
    public class FloatingDock : Gtk.Box {
        private PlaybackController controller;
        private Gtk.Box container;
        private Gtk.Box tabs_bar;
        private Gtk.Box player_bar;
        private Gtk.Box sep;

        private CoverImage mini_cover;
        private Gtk.Label lbl_title;
        private Gtk.Label lbl_sub;
        private Gtk.Label lbl_cur;
        private Gtk.Label lbl_tot;
        private Gtk.Label lbl_live;
        private Gtk.Scale seek_scale;
        private Gtk.Button btn_prev;
        private Gtk.Button btn_play;
        private Gtk.Button btn_loop;
        private Gtk.Button btn_speed;
        private Gtk.Button btn_sleep;
        private Gtk.Button btn_fav;
        private Gtk.Button btn_lyrics;
        private Gtk.Button btn_queue;
        private Gtk.Button btn_mute;
        private Gtk.Scale vol_scale;
        private Gtk.Box vol_box;

        private HashTable<string, Gtk.Button> tab_buttons;
        private bool is_dual = false;
        private int last_width = -1;
        private int last_opt = -1;
        private int visible_tab_count = 5;
        private bool updating_seek = false;
        private bool updating_vol = false;

        private bool can_play_current = false;

        public signal void tab_selected (string tab_id);
        public signal void open_now_playing (bool show_queue);
        public signal void play_current_requested ();

        public FloatingDock (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.controller = ctrl;
            this.tab_buttons = new HashTable<string, Gtk.Button> (str_hash, str_equal);
            margin_start = 16;
            margin_end = 16;
            margin_bottom = 12;
            margin_top = 4;

            container = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            container.add_css_class ("mz-dock");
            container.hexpand = true;

            tabs_bar = build_tabs_bar ();
            sep = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            sep.add_css_class ("mz-dock-sep");
            player_bar = build_player_bar ();

            container.append (tabs_bar);
            container.append (sep);
            container.append (player_bar);
            append (container);

            ctrl.track_changed.connect (sync_track);
            ctrl.playback_state_changed.connect (sync_state);
            ctrl.progress_updated.connect (sync_progress);
            ctrl.queue_updated.connect (sync_queue_badge);
            ctrl.personal_updated.connect (sync_fav);
            ctrl.volume_updated.connect (sync_volume);
            ctrl.sleep_updated.connect (sync_sleep);

            sync_track ();
            sync_state ();
            sync_queue_badge ();
            sync_volume ();
            sync_sleep ();
        }

        private Gtk.Box build_tabs_bar () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            box.valign = Gtk.Align.CENTER;

            string[,] tabs = {
                { "library", "曲库", "audio-x-generic-symbolic" },
                { "online", "发现", "globe-symbolic" },
                { "podcast", "播客", "audio-input-microphone-symbolic" },
                { "radio", "电台", "network-wireless-symbolic" },
                { "mine", "我的", "emblem-favorite-symbolic" }
            };

            for (int i = 0; i < tabs.length[0]; i++) {
                var id = tabs[i, 0];
                var label = tabs[i, 1];
                var icon_name = tabs[i, 2];

                var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
                content.halign = Gtk.Align.CENTER;
                var ico = new Gtk.Image.from_icon_name (icon_name);
                ico.pixel_size = 18;
                var lbl = new Gtk.Label (label);
                content.append (ico);
                content.append (lbl);

                var btn = new Gtk.Button ();
                btn.child = content;
                btn.add_css_class ("mz-tab-btn");
                btn.hexpand = true;
                string target = id;
                btn.clicked.connect (() => {
                    tab_selected (target);
                });
                tab_buttons.insert (id, btn);
                box.append (btn);
            }
            return box;
        }

        private Gtk.Box build_player_bar () {
            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            root.hexpand = true;
            root.valign = Gtk.Align.CENTER;

            // 顶部进度条行（电台直播时切换为 LIVE 实时直播 徽标）
            var prog_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            lbl_cur = new Gtk.Label ("00:00");
            lbl_cur.add_css_class ("mz-muted");
            lbl_tot = new Gtk.Label ("00:00");
            lbl_tot.add_css_class ("mz-muted");

            seek_scale = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0.0, 1000.0, 1.0);
            seek_scale.draw_value = false;
            seek_scale.hexpand = true;
            seek_scale.add_css_class ("mz-scale");
            seek_scale.change_value.connect ((scroll, val) => {
                if (!updating_seek && controller.duration > 0.0) {
                    controller.seek ((val.clamp (0.0, 1000.0) / 1000.0) * controller.duration);
                }
                return false;
            });

            lbl_live = new Gtk.Label ("LIVE 实时直播");
            lbl_live.add_css_class ("mz-live-pill");
            lbl_live.halign = Gtk.Align.START;
            lbl_live.visible = false;

            prog_row.append (lbl_cur);
            prog_row.append (seek_scale);
            prog_row.append (lbl_tot);
            prog_row.append (lbl_live);
            root.append (prog_row);

            // 主播控行
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);

            var now_btn = new Gtk.Button ();
            now_btn.add_css_class ("mz-brand-btn");
            now_btn.hexpand = true;
            now_btn.tooltip_text = "展开正在播放与歌词";

            var now_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            mini_cover = new CoverImage ("", 40, false);
            var meta = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            meta.hexpand = true;
            meta.valign = Gtk.Align.CENTER;

            lbl_title = new Gtk.Label ("未在播放");
            lbl_title.xalign = 0.0f;
            lbl_title.ellipsize = Pango.EllipsizeMode.END;
            lbl_title.add_css_class ("mz-row-title");

            lbl_sub = new Gtk.Label ("独乐乐 · 不如众乐乐");
            lbl_sub.xalign = 0.0f;
            lbl_sub.ellipsize = Pango.EllipsizeMode.END;
            lbl_sub.add_css_class ("mz-row-sub");

            meta.append (lbl_title);
            meta.append (lbl_sub);
            now_box.append (mini_cover);
            now_box.append (meta);
            now_btn.child = now_box;
            now_btn.clicked.connect (() => open_now_playing (false));
            row.append (now_btn);

            btn_fav = new Gtk.Button.from_icon_name ("starred-symbolic");
            btn_fav.add_css_class ("mz-icon-btn");
            btn_fav.valign = Gtk.Align.CENTER;
            btn_fav.tooltip_text = "收藏";
            btn_fav.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null) controller.toggle_favorite (cur);
            });
            row.append (btn_fav);

            var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            controls.valign = Gtk.Align.CENTER;

            btn_loop = new Gtk.Button.from_icon_name ("media-playlist-repeat-symbolic");
            btn_loop.add_css_class ("mz-icon-btn");
            btn_loop.clicked.connect (() => { controller.cycle_play_mode (); });
            controls.append (btn_loop);

            btn_prev = new Gtk.Button.from_icon_name ("media-skip-backward-symbolic");
            btn_prev.add_css_class ("mz-icon-btn");
            btn_prev.tooltip_text = "上一首";
            btn_prev.clicked.connect (() => controller.play_previous ());
            controls.append (btn_prev);

            btn_play = new Gtk.Button.from_icon_name ("media-playback-start-symbolic");
            btn_play.add_css_class ("mz-play-main");
            btn_play.tooltip_text = "播放 / 暂停";
            btn_play.clicked.connect (() => {
                if (controller.current_track () != null) controller.toggle_play ();
                else if (can_play_current) play_current_requested ();
            });
            controls.append (btn_play);

            var btn_next = new Gtk.Button.from_icon_name ("media-skip-forward-symbolic");
            btn_next.add_css_class ("mz-icon-btn");
            btn_next.tooltip_text = "下一首";
            btn_next.clicked.connect (() => controller.play_next (false));
            controls.append (btn_next);

            btn_speed = new Gtk.Button.with_label ("1.0x");
            btn_speed.add_css_class ("mz-btn-soft");
            btn_speed.tooltip_text = "播放倍速";
            btn_speed.clicked.connect (() => { controller.cycle_speed (); });
            controls.append (btn_speed);

            btn_sleep = new Gtk.Button.from_icon_name ("alarm-symbolic");
            btn_sleep.add_css_class ("mz-icon-btn");
            btn_sleep.tooltip_text = "睡眠定时";
            btn_sleep.clicked.connect (() => controller.cycle_sleep_timer ());
            controls.append (btn_sleep);

            btn_lyrics = new Gtk.Button.from_icon_name ("format-justify-left-symbolic");
            btn_lyrics.add_css_class ("mz-icon-btn");
            btn_lyrics.tooltip_text = "歌词与正在播放";
            btn_lyrics.clicked.connect (() => open_now_playing (false));
            controls.append (btn_lyrics);

            btn_queue = new Gtk.Button.from_icon_name ("view-list-symbolic");
            btn_queue.add_css_class ("mz-icon-btn");
            btn_queue.tooltip_text = "播放队列 (0)";
            btn_queue.clicked.connect (() => open_now_playing (true));
            controls.append (btn_queue);

            vol_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            btn_mute = new Gtk.Button.from_icon_name ("audio-volume-high-symbolic");
            btn_mute.add_css_class ("mz-icon-btn");
            btn_mute.tooltip_text = "静音 / 取消静音";
            btn_mute.clicked.connect (() => controller.toggle_mute ());

            vol_scale = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0.0, 1.0, 0.02);
            vol_scale.draw_value = false;
            vol_scale.set_size_request (76, -1);
            vol_scale.add_css_class ("mz-scale");
            vol_scale.value_changed.connect (() => {
                if (!updating_vol) controller.set_volume (vol_scale.get_value ());
            });
            vol_box.append (btn_mute);
            vol_box.append (vol_scale);
            controls.append (vol_box);

            row.append (controls);
            root.append (row);
            return root;
        }

        public void set_visible_tabs (GenericArray<string> ordered_tabs) {
            Gtk.Widget? child = tabs_bar.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                tabs_bar.remove (child);
                child = next;
            }
            visible_tab_count = 0;
            for (int i = 0; i < ordered_tabs.length; i++) {
                var btn = tab_buttons.lookup (ordered_tabs[i]);
                if (btn == null) continue;
                btn.visible = true;
                tabs_bar.append (btn);
                visible_tab_count++;
            }
            if (last_width > 0) sync_opt_controls (last_width);
        }

        public void set_active_tab (string tab_id) {
            tab_buttons.foreach ((id, btn) => {
                if (id == tab_id) btn.add_css_class ("active");
                else btn.remove_css_class ("active");
            });
        }

        /**
         * 播放条 4→10 通用自适应：
         * - < 720px：上下双条；>= 720px：单条合一
         * - 常驻 ♡ ▶ ⏭ 队列，其余 6 项按优先级与固有宽度顺次装入
         */
        public void set_layout_width (int width) {
            if (width == last_width) return;
            bool now_dual = width < 720;
            bool need_repack = last_width < 0 || is_dual != now_dual;
            is_dual = now_dual;
            last_width = width;

            if (need_repack) {
                container.remove (tabs_bar);
                container.remove (sep);
                container.remove (player_bar);
                if (now_dual) {
                    container.orientation = Gtk.Orientation.VERTICAL;
                    container.spacing = 8;
                    container.remove_css_class ("mz-dock");
                    player_bar.add_css_class ("mz-dock-bar");
                    tabs_bar.add_css_class ("mz-dock-bar");
                    tabs_bar.hexpand = true;
                    sep.visible = false;
                    container.append (player_bar);
                    container.append (tabs_bar);
                } else {
                    container.orientation = Gtk.Orientation.HORIZONTAL;
                    container.spacing = 0;
                    container.add_css_class ("mz-dock");
                    player_bar.remove_css_class ("mz-dock-bar");
                    tabs_bar.remove_css_class ("mz-dock-bar");
                    tabs_bar.hexpand = false;
                    sep.visible = true;
                    container.append (tabs_bar);
                    container.append (sep);
                    container.append (player_bar);
                }
            }

            sync_opt_controls (width);
        }

        private void sync_opt_controls (int width) {
            int player_w = is_dual ? (width - 60) : (width - visible_tab_count * 62 - 88);
            int[] opt_costs = { 38, 38, 38, 48, 38, 114 };
            int left = player_w - 385, opt = 0;
            for (int i = 0; i < opt_costs.length && left >= opt_costs[i]; i++) { left -= opt_costs[i]; opt++; }
            if (opt != last_opt) {
                last_opt = opt;
                Gtk.Widget[] opt_ctrls = { btn_lyrics, btn_prev, btn_loop, btn_speed, btn_sleep, vol_box };
                for (int i = 0; i < opt_ctrls.length; i++) opt_ctrls[i].visible = i < opt;
            }
        }

        private void sync_fav () {
            var cur = controller.current_track ();
            btn_fav.sensitive = cur != null;
            bool is_fav = cur != null && (cur.kind == "radio"
                ? controller.user_store.is_radio_subscribed (cur.canonical_key (), cur.url)
                : controller.is_favorite (cur));
            btn_fav.icon_name = is_fav ? "emblem-favorite-symbolic" : "starred-symbolic";
            if (is_fav) btn_fav.add_css_class ("fav-on");
            else btn_fav.remove_css_class ("fav-on");
            btn_fav.tooltip_text = is_fav ? "取消收藏" : "收藏";
        }

        private void sync_queue_badge () {
            btn_queue.tooltip_text = @"播放队列 ($(controller.user_store.queue.length))";
        }

        private void sync_track () {
            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            lbl_cur.visible = !is_radio;
            seek_scale.visible = !is_radio;
            lbl_tot.visible = !is_radio;
            lbl_live.visible = is_radio;
            seek_scale.sensitive = cur != null && !is_radio && controller.duration > 0.0;
            sync_fav ();

            if (cur == null) {
                lbl_title.label = "未在播放";
                lbl_sub.label = "独乐乐 · 不如众乐乐";
                mini_cover.set_cover_url ("", "");
            } else {
                lbl_title.label = cur.title;
                mini_cover.set_cover_url (controller.active_cover.length > 0 ? controller.active_cover : cur.pic, cur.kind);
            }
            sync_state ();
        }

        public void set_can_play_current (bool can) {
            if (can_play_current == can) return;
            can_play_current = can;
            sync_state ();
        }

        private void sync_state () {
            btn_play.icon_name = controller.is_playing
                ? "media-playback-pause-symbolic"
                : "media-playback-start-symbolic";

            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            btn_play.sensitive = cur != null || can_play_current;
            btn_play.tooltip_text = cur != null ? "播放 / 暂停" : "播放当前列表";
            if (cur != null) {
                lbl_sub.label = controller.is_buffering
                    ? "正在缓冲..."
                    : cur.display_subtitle ();
            }

            var mode = controller.config.play_mode;
            btn_loop.icon_name = mode.icon_name ();
            btn_loop.tooltip_text = @"播放模式：$(mode.label ())";
            if (mode != PlayMode.LIST) btn_loop.add_css_class ("active");
            else btn_loop.remove_css_class ("active");

            double spd = is_radio ? 1.0 : controller.current_speed ();
            btn_speed.label = PlaybackController.format_speed (spd);
            btn_speed.sensitive = !is_radio;
            btn_speed.tooltip_text = is_radio ? "直播流不支持倍速" : "播放倍速";
            if (!is_radio && Math.fabs (spd - 1.0) > 0.01) btn_speed.add_css_class ("active");
            else btn_speed.remove_css_class ("active");

            bool can_lyric = cur != null && cur.supports_lyrics ();
            btn_lyrics.sensitive = can_lyric;
            btn_lyrics.tooltip_text = (cur == null || can_lyric) ? "同步歌词" : "播客与电台不支持歌词";
        }

        private void sync_progress (double pos, double dur) {
            var cur = controller.current_track ();
            seek_scale.sensitive = cur != null && cur.kind != "radio" && dur > 0.0;
            lbl_cur.label = format_time (pos);
            lbl_tot.label = dur > 0.0 ? format_time (dur) : "00:00";
            updating_seek = true;
            seek_scale.set_value (dur > 0.0 ? (pos / dur).clamp (0.0, 1.0) * 1000.0 : 0.0);
            updating_seek = false;
        }

        private void sync_volume () {
            updating_vol = true;
            bool muted = controller.user_store.muted || controller.user_store.volume <= 0.001;
            vol_scale.set_value (muted ? 0.0 : controller.user_store.volume);
            btn_mute.icon_name = muted ? "audio-volume-muted-symbolic" : "audio-volume-high-symbolic";
            if (muted) btn_mute.add_css_class ("active");
            else btn_mute.remove_css_class ("active");
            updating_vol = false;
        }

        private void sync_sleep () {
            int left = controller.sleep_remaining_secs ();
            if (left > 0) {
                btn_sleep.add_css_class ("active");
                btn_sleep.tooltip_text = @"睡眠定时：剩余 $(format_time (left))";
            } else {
                btn_sleep.remove_css_class ("active");
                btn_sleep.tooltip_text = "睡眠定时";
            }
        }
    }
}

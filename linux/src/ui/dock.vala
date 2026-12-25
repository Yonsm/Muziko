namespace Muziko {

    /**
     * 底部悬浮 Dock：
     * - 宽屏（>= 720px）：单条合一（左侧 5 个主导航 Tab + 分割线 + 右侧迷你播放控制）
     * - 窄屏（< 720px）：自动拆分为上下双条（上方迷你播放条 + 下方导航栏）
     */
    public class FloatingDock : Gtk.Box {
        private PlaybackController controller;
        private Gtk.Box container;
        private Gtk.Box tabs_bar;
        private Gtk.Box player_bar;
        private Gtk.Box main_row;
        private Gtk.Button now_btn;
        private Gtk.Box now_box;
        private Gtk.Box controls_box;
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
        private Gtk.Button btn_next;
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
        private ulong[] sig_ids = {};
        private const int COMPACT_WIDE_BREAK = 1120;
        private bool is_dual = false;
        private bool is_compact_wide = false;
        private bool is_compact_narrow = false;
        private int last_width = -1;
        private int last_opt = -1;
        private bool fav_fits = true;
        public bool loop_hidden { get; private set; default = false; }
        public bool speed_hidden { get; private set; default = false; }
        public bool sleep_hidden { get; private set; default = false; }
        public bool vol_slider_hidden { get; private set; default = false; }
        private int visible_tab_count = 5;
        private bool updating_seek = false;
        private bool updating_vol = false;
        private string active_tab_id = "";
        private bool overlay_open = false;
        private string overlay_pane = "cover";
        private int overlay_cols = 2;

        public signal void tab_selected (string tab_id);
        public signal void open_now_playing (string target_pane);
        public signal void play_current_requested ();
        public signal void overflow_changed ();

        public FloatingDock (PlaybackController ctrl) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.controller = ctrl;
            this.tab_buttons = new HashTable<string, Gtk.Button> (str_hash, str_equal);
            vexpand = false;
            valign = Gtk.Align.END;
            margin_start = 16;
            margin_end = 16;
            margin_bottom = 12;
            margin_top = 0;

            container = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            container.add_css_class ("mz-dock");
            container.hexpand = true;

            tabs_bar = build_tabs_bar ();
            sep = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            sep.valign = Gtk.Align.CENTER;
            sep.add_css_class ("mz-dock-sep");
            player_bar = build_player_bar ();

            container.append (tabs_bar);
            container.append (sep);
            container.append (player_bar);
            append (container);

            sig_ids += ctrl.track_changed.connect (sync_track);
            sig_ids += ctrl.playback_state_changed.connect (sync_state);
            sig_ids += ctrl.progress_updated.connect (sync_progress);
            sig_ids += ctrl.lyrics_updated.connect (sync_lyrics_btn);
            sig_ids += ctrl.queue_updated.connect (sync_queue_badge);
            sig_ids += ctrl.personal_updated.connect (sync_fav);
            sig_ids += ctrl.volume_updated.connect (sync_volume);
            sig_ids += ctrl.sleep_updated.connect (sync_sleep);

            sync_track ();
            sync_state ();
            sync_queue_badge ();
            sync_volume ();
            sync_sleep ();
        }

        public override void dispose () {
            foreach (ulong hid in sig_ids) {
                if (hid > 0) controller.disconnect (hid);
            }
            sig_ids = {};
            base.dispose ();
        }

        private Gtk.Box build_tabs_bar () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            box.valign = Gtk.Align.CENTER;

            string[,] tabs = {
                { "library", tr ("曲库", "Library"), "mz-music-symbolic" },
                { "online", tr ("发现", "Discover"), "mz-globe-symbolic" },
                { "podcast", tr ("播客", "Podcast"), "mz-podcast-symbolic" },
                { "radio", tr ("电台", "Radio"), "mz-radio-symbolic" },
                { "mine", tr ("我的", "Mine"), "mz-heart-symbolic" }
            };

            for (int i = 0; i < tabs.length[0]; i++) {
                var id = tabs[i, 0];
                var label = tabs[i, 1];
                var icon_name = tabs[i, 2];

                var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
                content.halign = Gtk.Align.CENTER;
                content.valign = Gtk.Align.CENTER;
                var ico = new Gtk.Image.from_icon_name (icon_name);
                ico.pixel_size = 20;
                var lbl = new Gtk.Label (label);
                content.append (ico);
                content.append (lbl);

                var btn = new Gtk.Button ();
                btn.child = content;
                btn.add_css_class ("mz-tab-btn");
                btn.valign = Gtk.Align.CENTER;
                btn.hexpand = false;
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

            // 顶部进度条行（电台直播时切换为 LIVE 实时直播 徽标，对标 macOS 16px 高）
            var prog_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            prog_row.height_request = 16;
            lbl_cur = new Gtk.Label ("00:00");
            lbl_cur.add_css_class ("mz-muted");
            lbl_cur.add_css_class ("mz-dock-time");
            lbl_cur.xalign = 1.0f;
            lbl_cur.width_chars = 5;
            lbl_tot = new Gtk.Label ("00:00");
            lbl_tot.add_css_class ("mz-muted");
            lbl_tot.add_css_class ("mz-dock-time");
            lbl_tot.xalign = 0.0f;
            lbl_tot.width_chars = 5;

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

            lbl_live = new Gtk.Label (tr ("LIVE 实时直播", "LIVE"));
            lbl_live.add_css_class ("mz-live-pill");
            lbl_live.halign = Gtk.Align.START;
            lbl_live.valign = Gtk.Align.CENTER;
            lbl_live.visible = false;

            prog_row.append (lbl_cur);
            prog_row.append (seek_scale);
            prog_row.append (lbl_tot);
            prog_row.append (lbl_live);
            root.append (prog_row);

            // 主播控行（对标 macOS 44px 高）
            main_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            main_row.height_request = 44;

            now_btn = new Gtk.Button ();
            now_btn.add_css_class ("mz-brand-btn");
            now_btn.add_css_class ("mz-now-btn");
            now_btn.hexpand = true;
            now_btn.tooltip_text = tr ("展开正在播放与歌词", "Open Now Playing & Lyrics");

            now_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            mini_cover = new CoverImage ("", 38, false);
            var meta = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            meta.hexpand = true;
            meta.valign = Gtk.Align.CENTER;

            lbl_title = new Gtk.Label (tr ("未在播放", "Not Playing"));
            lbl_title.xalign = 0.0f;
            lbl_title.ellipsize = Pango.EllipsizeMode.END;
            lbl_title.add_css_class ("mz-row-title");

            lbl_sub = new Gtk.Label (tr ("独乐乐 · 不如众乐乐", "One World · One Rhythm"));
            lbl_sub.xalign = 0.0f;
            lbl_sub.ellipsize = Pango.EllipsizeMode.END;
            lbl_sub.add_css_class ("mz-row-sub");

            meta.append (lbl_title);
            meta.append (lbl_sub);
            now_box.append (mini_cover);
            now_box.append (meta);
            now_btn.child = now_box;
            now_btn.clicked.connect (() => open_now_playing ("cover"));
            main_row.append (now_btn);

            controls_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 3);
            controls_box.valign = Gtk.Align.CENTER;

            btn_lyrics = new Gtk.Button.from_icon_name ("mz-lyric-symbolic");
            btn_lyrics.add_css_class ("mz-icon-btn");
            btn_lyrics.valign = Gtk.Align.CENTER;
            btn_lyrics.tooltip_text = tr ("歌词与正在播放", "Lyrics & Now Playing");
            btn_lyrics.clicked.connect (() => open_now_playing ("lyric"));
            controls_box.append (btn_lyrics);

            btn_queue = new Gtk.Button.from_icon_name ("mz-queue-symbolic");
            btn_queue.add_css_class ("mz-icon-btn");
            btn_queue.valign = Gtk.Align.CENTER;
            btn_queue.tooltip_text = tr ("播放队列 (0)", "Queue (0)");
            btn_queue.clicked.connect (() => open_now_playing ("queue"));
            controls_box.append (btn_queue);

            btn_prev = new Gtk.Button.from_icon_name ("mz-prev-symbolic");
            btn_prev.add_css_class ("mz-icon-btn");
            btn_prev.valign = Gtk.Align.CENTER;
            btn_prev.tooltip_text = tr ("上一首 (←)", "Previous (←)");
            btn_prev.clicked.connect (() => controller.play_previous ());
            controls_box.append (btn_prev);

            btn_play = new Gtk.Button.from_icon_name ("mz-play-symbolic");
            btn_play.add_css_class ("mz-play-main");
            btn_play.valign = Gtk.Align.CENTER;
            btn_play.tooltip_text = tr ("播放 / 暂停 (Space)", "Play / Pause (Space)");
            btn_play.clicked.connect (() => {
                if (controller.current_track () != null) controller.toggle_play ();
                else play_current_requested ();
            });
            controls_box.append (btn_play);

            btn_next = new Gtk.Button.from_icon_name ("mz-next-symbolic");
            btn_next.add_css_class ("mz-icon-btn");
            btn_next.valign = Gtk.Align.CENTER;
            btn_next.tooltip_text = tr ("下一首 (→)", "Next (→)");
            btn_next.clicked.connect (() => controller.play_next (false));
            controls_box.append (btn_next);

            btn_fav = new Gtk.Button.from_icon_name ("mz-heart-symbolic");
            btn_fav.add_css_class ("mz-icon-btn");
            btn_fav.valign = Gtk.Align.CENTER;
            btn_fav.tooltip_text = tr ("收藏", "Favorite");
            btn_fav.clicked.connect (() => {
                var cur = controller.current_track ();
                if (cur != null) controller.toggle_favorite (cur);
            });
            controls_box.append (btn_fav);

            btn_loop = new Gtk.Button.from_icon_name ("mz-repeat-symbolic");
            btn_loop.add_css_class ("mz-icon-btn");
            btn_loop.valign = Gtk.Align.CENTER;
            btn_loop.clicked.connect (() => { controller.cycle_play_mode (); });
            controls_box.append (btn_loop);

            btn_speed = new Gtk.Button.with_label ("1.0x");
            btn_speed.add_css_class ("mz-icon-btn");
            btn_speed.add_css_class ("mz-speed-btn");
            btn_speed.valign = Gtk.Align.CENTER;
            btn_speed.tooltip_text = tr ("播放倍速", "Playback speed");
            btn_speed.clicked.connect (() => { controller.cycle_speed (); });
            controls_box.append (btn_speed);

            btn_sleep = new Gtk.Button.from_icon_name ("mz-sleep-symbolic");
            btn_sleep.add_css_class ("mz-icon-btn");
            btn_sleep.valign = Gtk.Align.CENTER;
            btn_sleep.tooltip_text = tr ("睡眠定时", "Sleep timer");
            btn_sleep.clicked.connect (() => controller.cycle_sleep_timer ());
            controls_box.append (btn_sleep);

            vol_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 5);
            vol_box.margin_start = 4;
            vol_box.valign = Gtk.Align.CENTER;
            btn_mute = new Gtk.Button.from_icon_name ("mz-vol-symbolic");
            btn_mute.add_css_class ("mz-icon-btn");
            btn_mute.add_css_class ("mz-mute-btn");
            btn_mute.valign = Gtk.Align.CENTER;
            btn_mute.tooltip_text = tr ("静音 / 取消静音", "Mute / Unmute");
            btn_mute.clicked.connect (() => controller.toggle_mute ());

            vol_scale = new Gtk.Scale.with_range (Gtk.Orientation.HORIZONTAL, 0.0, 1.0, 0.02);
            vol_scale.draw_value = false;
            vol_scale.set_size_request (68, -1);
            vol_scale.add_css_class ("mz-scale");
            vol_scale.value_changed.connect (() => {
                if (!updating_vol) controller.set_volume (vol_scale.get_value ());
            });
            vol_box.append (btn_mute);
            vol_box.append (vol_scale);
            controls_box.append (vol_box);

            main_row.append (controls_box);
            root.append (main_row);
            return root;
        }

        public void set_visible_tabs (GenericArray<string> ordered_tabs) {
            bool same = true;
            Gtk.Widget? cur = tabs_bar.get_first_child ();
            int matched = 0;
            for (int i = 0; i < ordered_tabs.length; i++) {
                var btn = tab_buttons.lookup (ordered_tabs[i]);
                if (btn == null) continue;
                if (cur != btn) { same = false; break; }
                cur = cur.get_next_sibling ();
                matched++;
            }
            if (same && cur == null && matched == visible_tab_count) return;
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
            active_tab_id = tab_id;
            sync_overlay_tabs ();
        }

        public void set_overlay_mode (bool open, string pane, int cols) {
            overlay_open = open;
            overlay_pane = pane;
            overlay_cols = cols;
            sync_overlay_tabs ();
        }

        private void sync_overlay_tabs () {
            tab_buttons.foreach ((id, btn) => {
                if (!overlay_open && id == active_tab_id) btn.add_css_class ("active");
                else btn.remove_css_class ("active");
            });
            if (overlay_open && (!is_dual || overlay_pane == "cover")) now_btn.add_css_class ("active");
            else now_btn.remove_css_class ("active");
            if (overlay_open && (overlay_cols == 3 || overlay_pane == "queue")) btn_queue.add_css_class ("active");
            else btn_queue.remove_css_class ("active");
            sync_lyrics_btn ();
        }

        /**
         * 播放条 4→10 通用自适应（与 macOS ShellDockView 四形态完全对齐）：
         * - >= 1120px：宽屏单条合一（66×64 Tab）
         * - 720–1119px：紧凑宽屏单条合一（58×64 Tab）
         * - 431–719px：窄屏上下双条（82px 播放条 + 68px 导航栏）
         * - <= 430px：超窄紧凑双条（34px 封面 / 36px 播放键 / 30px 图标）
         */
        public void set_layout_width (int width) {
            if (width == last_width) return;
            bool now_dual = width < 720;
            bool now_compact_narrow = width <= 430;
            bool need_repack = last_width < 0 || is_dual != now_dual;
            is_dual = now_dual;
            last_width = width;

            int hpad = now_compact_narrow ? 12 : 16;
            margin_start = hpad;
            margin_end = hpad;

            if (need_repack) {
                if (tabs_bar.get_parent () == container) container.remove (tabs_bar);
                if (sep.get_parent () == container) container.remove (sep);
                if (player_bar.get_parent () == container) container.remove (player_bar);
                if (now_dual) {
                    container.orientation = Gtk.Orientation.VERTICAL;
                    container.spacing = 10;
                    container.remove_css_class ("mz-dock");
                    container.remove_css_class ("mz-dock-compact");
                    player_bar.add_css_class ("mz-dock-bar");
                    player_bar.add_css_class ("mz-dock-player");
                    tabs_bar.add_css_class ("mz-dock-bar");
                    tabs_bar.add_css_class ("mz-dock-tabs");
                    tabs_bar.hexpand = true;
                    tab_buttons.foreach ((id, b) => { b.hexpand = true; });
                    sep.visible = false;
                    container.append (player_bar);
                    container.append (tabs_bar);
                } else {
                    container.orientation = Gtk.Orientation.HORIZONTAL;
                    container.spacing = 0;
                    container.add_css_class ("mz-dock");
                    container.remove_css_class ("mz-dock-narrow-compact");
                    player_bar.remove_css_class ("mz-dock-bar");
                    player_bar.remove_css_class ("mz-dock-player");
                    tabs_bar.remove_css_class ("mz-dock-bar");
                    tabs_bar.remove_css_class ("mz-dock-tabs");
                    tabs_bar.hexpand = false;
                    tab_buttons.foreach ((id, b) => { b.hexpand = false; });
                    sep.visible = true;
                    container.append (tabs_bar);
                    container.append (sep);
                    container.append (player_bar);
                }
            }

            bool now_compact_wide = !now_dual && width < COMPACT_WIDE_BREAK;
            if (now_compact_wide != is_compact_wide || need_repack) {
                is_compact_wide = now_compact_wide;
                if (now_compact_wide) container.add_css_class ("mz-dock-compact");
                else container.remove_css_class ("mz-dock-compact");
            }

            if (now_compact_narrow != is_compact_narrow || need_repack) {
                is_compact_narrow = now_compact_narrow;
                if (now_dual && now_compact_narrow) container.add_css_class ("mz-dock-narrow-compact");
                else container.remove_css_class ("mz-dock-narrow-compact");
                mini_cover.set_box_size (now_compact_narrow ? 34 : 38);
                main_row.spacing = now_compact_narrow ? 6 : 10;
                now_box.spacing = now_compact_narrow ? 8 : 10;
                controls_box.spacing = now_compact_narrow ? 1 : 3;
            }

            sync_opt_controls (width);
        }

        private void sync_opt_controls (int width) {
            int player_w;
            if (is_dual) {
                player_w = width - (is_compact_narrow ? 44 : 60);
            } else {
                int tab_w = is_compact_wide ? 58 : 66;
                int extra = is_compact_wide ? 45 : 65;
                int tabs_w = visible_tab_count * tab_w + int.max (0, visible_tab_count - 1) * 4 + extra;
                player_w = width - 32 - tabs_w;
            }
            btn_lyrics.visible = !is_compact_narrow;
            int[] opt_costs = { 36, 36, 44, 36, 32, 74 };
            int left = player_w - 410, opt = 0;
            for (int i = 0; i < opt_costs.length; i++) {
                if (left < opt_costs[i]) break;
                left -= opt_costs[i];
                opt++;
            }
            int state_key = opt * 2 + (is_compact_narrow ? 1 : 0);
            if (state_key != last_opt) {
                last_opt = state_key;
                fav_fits = opt >= 1;
                bool next_loop_hidden = opt < 2;
                bool next_speed_hidden = opt < 3;
                bool next_sleep_hidden = opt < 4;
                bool mute_shown = opt >= 5;
                bool next_vol_slider_hidden = opt < 6;
                btn_loop.visible = !next_loop_hidden;
                btn_speed.visible = !next_speed_hidden;
                btn_sleep.visible = !next_sleep_hidden;
                vol_box.visible = mute_shown;
                btn_mute.visible = mute_shown;
                vol_scale.visible = !next_vol_slider_hidden;
                sync_fav ();
                bool ov_changed = (loop_hidden != next_loop_hidden || speed_hidden != next_speed_hidden || sleep_hidden != next_sleep_hidden || vol_slider_hidden != next_vol_slider_hidden);
                loop_hidden = next_loop_hidden;
                speed_hidden = next_speed_hidden;
                sleep_hidden = next_sleep_hidden;
                vol_slider_hidden = next_vol_slider_hidden;
                if (ov_changed) overflow_changed ();
            }
        }

        private void sync_fav () {
            var cur = controller.current_track ();
            bool can_fav = cur != null && controller.can_favorite (cur);
            btn_fav.visible = fav_fits && (cur == null || can_fav);
            btn_fav.sensitive = can_fav;
            bool is_fav = can_fav && controller.is_track_favorite (cur);
            btn_fav.icon_name = is_fav ? "mz-heart-fill-symbolic" : "mz-heart-symbolic";
            if (is_fav) btn_fav.add_css_class ("fav-on");
            else btn_fav.remove_css_class ("fav-on");
            btn_fav.tooltip_text = is_fav ? tr ("取消收藏", "Unlike") : tr ("收藏", "Favorite");
        }

        private void sync_queue_badge () {
            bool has_q = controller.user_store.queue.length > 0;
            btn_queue.tooltip_text = tr (@"播放队列 ($(controller.user_store.queue.length))", @"Queue ($(controller.user_store.queue.length))");
            btn_prev.sensitive = has_q;
            btn_next.sensitive = has_q;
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
                lbl_title.label = tr ("未在播放", "Not Playing");
                lbl_sub.label = tr ("独乐乐 · 不如众乐乐", "One World · One Rhythm");
                mini_cover.set_cover_url ("", "");
            } else {
                lbl_title.label = cur.title;
                mini_cover.set_cover_url (controller.active_cover.length > 0 ? controller.active_cover : cur.pic, cur.kind);
            }
            sync_state ();
        }

        private void sync_lyrics_btn () {
            var cur = controller.current_track ();
            bool can_lyric = cur != null && cur.supports_lyrics ();
            btn_lyrics.sensitive = can_lyric;
            btn_lyrics.tooltip_text = (cur == null || can_lyric) ? tr ("同步歌词 (L)", "Lyrics (L)") : tr ("播客与电台不支持歌词", "Lyrics unavailable for podcasts & radio");
            if (overlay_open && (overlay_cols == 3 || overlay_pane == "lyric")) btn_lyrics.add_css_class ("active");
            else btn_lyrics.remove_css_class ("active");
        }

        private void sync_state () {
            btn_play.icon_name = (controller.is_playing || controller.is_buffering)
                ? "mz-pause-symbolic"
                : "mz-play-symbolic";
            if (controller.is_buffering) btn_play.add_css_class ("buffering");
            else btn_play.remove_css_class ("buffering");
            bool has_q = controller.user_store.queue.length > 0;
            btn_prev.sensitive = has_q;
            btn_next.sensitive = has_q;

            var cur = controller.current_track ();
            bool is_radio = cur != null && cur.kind == "radio";
            btn_play.tooltip_text = cur != null ? tr ("播放 / 暂停 (Space)", "Play / Pause (Space)") : tr ("播放当前列表 (Space)", "Play Current List (Space)");
            if (cur != null) {
                lbl_sub.label = cur.display_subtitle () + (controller.is_proxied ? tr (" · 代理", " · Proxy") : "");
            }

            var mode = controller.config.play_mode;
            btn_loop.icon_name = mode.icon_name ();
            btn_loop.tooltip_text = tr (@"播放模式：$(mode.label ())", @"Play Mode: $(mode.label ())");
            if (mode != PlayMode.LIST) btn_loop.add_css_class ("active");
            else btn_loop.remove_css_class ("active");

            double spd = is_radio ? 1.0 : controller.current_speed ();
            btn_speed.label = PlaybackController.format_speed (spd);
            btn_speed.sensitive = !is_radio;
            btn_speed.tooltip_text = is_radio ? tr ("直播流不支持倍速", "Speed unavailable for live stream") : tr ("播放倍速", "Playback speed");
            if (!is_radio && Math.fabs (spd - 1.0) > 0.01) btn_speed.add_css_class ("active");
            else btn_speed.remove_css_class ("active");

            sync_lyrics_btn ();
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
            btn_mute.icon_name = muted ? "mz-vol-mute-symbolic" : "mz-vol-symbolic";
            if (muted) btn_mute.add_css_class ("active");
            else btn_mute.remove_css_class ("active");
            updating_vol = false;
        }

        private void sync_sleep () {
            int left = controller.sleep_remaining_secs ();
            if (left > 0) {
                btn_sleep.add_css_class ("active");
                btn_sleep.tooltip_text = tr (@"睡眠定时：剩余 $(format_time (left))", @"Sleep timer: $(format_time (left)) left");
            } else {
                btn_sleep.remove_css_class ("active");
                btn_sleep.tooltip_text = tr ("睡眠定时", "Sleep timer");
            }
        }
    }
}

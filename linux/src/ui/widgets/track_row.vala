namespace Muziko {

    /**
     * 统一曲目行组件：
     * - 右侧统一为 ♡ + ▶（自建歌单保留 ✕），不放置多余 ⋯ 菜单
     * - 右键菜单保留：下一首播放 / 加入队列 / 加入歌单 / 下载
     */
    public class TrackRow : Gtk.Box {
        public string track_key { get; private set; }
        private CoverImage cover;
        private Gtk.Button play_btn;
        private bool is_active_row = false;
        private bool is_eq_shown = false;

        public signal void play_requested ();
        public signal void add_playlist_requested (TrackItem track);
        public signal void download_requested (TrackItem track);
        public signal void remove_playlist_requested (string track_key);

        public TrackRow (
            TrackItem track,
            bool is_playing,
            bool is_fav,
            string badge,
            PlaybackController controller,
            bool show_remove_playlist = false,
            bool allow_download = false,
            int display_index = -1
        ) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 12);
            this.track_key = track.canonical_key ();
            this.is_active_row = is_playing;
            add_css_class ("mz-row");
            if (is_playing) add_css_class ("playing");
            hexpand = true;

            cover = new CoverImage (track.pic, 46, false, track.kind);
            append (cover);

            var info = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            info.hexpand = true;
            info.valign = Gtk.Align.CENTER;

            var title_lbl = new Gtk.Label (track.title);
            title_lbl.xalign = 0.0f;
            title_lbl.ellipsize = Pango.EllipsizeMode.END;
            title_lbl.add_css_class ("mz-row-title");

            var sub_lbl = new Gtk.Label (track.subtitle ());
            sub_lbl.xalign = 0.0f;
            sub_lbl.ellipsize = Pango.EllipsizeMode.END;
            sub_lbl.add_css_class ("mz-row-sub");

            info.append (title_lbl);
            info.append (sub_lbl);
            append (info);

            if (track.vip_tag.length > 0) {
                var vip = new Gtk.Label (track.vip_playable ? "已解锁" : track.vip_tag);
                vip.valign = Gtk.Align.CENTER;
                vip.add_css_class (track.vip_playable ? "mz-vip-on" : "mz-vip-off");
                append (vip);
            }

            if (badge.length > 0) {
                var tag = new Gtk.Label (badge);
                tag.valign = Gtk.Align.CENTER;
                tag.add_css_class ("mz-tag");
                append (tag);
            }

            var actions = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            actions.valign = Gtk.Align.CENTER;

            var fav_btn = new Gtk.Button.from_icon_name (is_fav ? "emblem-favorite-symbolic" : "starred-symbolic");
            fav_btn.add_css_class ("mz-icon-btn");
            if (is_fav) fav_btn.add_css_class ("fav-on");
            fav_btn.tooltip_text = is_fav ? "取消收藏" : "收藏";
            var track_for_fav = track.copy ();
            fav_btn.clicked.connect (() => {
                if (track_for_fav.kind == "radio") {
                    bool added = controller.user_store.toggle_radio_sub (track_for_fav);
                    controller.personal_updated ();
                    controller.toast_requested (added ? @"已收藏电台：$(track_for_fav.title)" : @"已取消收藏：$(track_for_fav.title)", false);
                } else {
                    controller.toggle_favorite (track_for_fav);
                }
            });
            actions.append (fav_btn);

            bool active_playing = is_playing && (controller.is_playing || controller.is_buffering);
            is_eq_shown = active_playing;
            play_btn = new Gtk.Button ();
            play_btn.add_css_class ("mz-icon-btn");
            if (is_playing) play_btn.add_css_class ("active");
            if (active_playing) {
                play_btn.child = build_eq_bars ();
            } else {
                play_btn.icon_name = "media-playback-start-symbolic";
            }
            play_btn.tooltip_text = is_playing ? (active_playing ? "暂停" : "继续播放") : "置顶并立即播放";
            var track_for_play = track.copy ();
            play_btn.clicked.connect (() => {
                if (is_active_row) {
                    controller.toggle_play ();
                } else {
                    controller.play_now_top (track_for_play);
                }
            });
            actions.append (play_btn);

            if (show_remove_playlist) {
                var rm_btn = new Gtk.Button.from_icon_name ("window-close-symbolic");
                rm_btn.add_css_class ("mz-icon-btn");
                rm_btn.tooltip_text = "移出歌单";
                var rm_key = track.canonical_key ();
                rm_btn.clicked.connect (() => {
                    remove_playlist_requested (rm_key);
                });
                actions.append (rm_btn);
            }

            append (actions);

            // 左键点击曲目信息：正在播放时进入播放页，否则播放
            var row_key = track.canonical_key ();
            var left_click = new Gtk.GestureClick ();
            left_click.button = Gdk.BUTTON_PRIMARY;
            left_click.released.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.canonical_key () == row_key && (controller.is_playing || controller.is_buffering)) {
                    controller.open_now_playing_requested ();
                } else {
                    play_requested ();
                }
            });
            info.add_controller (left_click);
        }

        /** 原地更新播放高亮与频谱态，避免切歌时整页重建 Gtk.Grid。 */
        public void update_playing_state (bool active, bool playing) {
            bool want_eq = active && playing;
            if (active != is_active_row) {
                is_active_row = active;
                if (active) {
                    add_css_class ("playing");
                    play_btn.add_css_class ("active");
                } else {
                    remove_css_class ("playing");
                    play_btn.remove_css_class ("active");
                }
            }
            if (want_eq != is_eq_shown) {
                is_eq_shown = want_eq;
                if (want_eq) play_btn.child = build_eq_bars ();
                else play_btn.icon_name = "media-playback-start-symbolic";
            }
            play_btn.tooltip_text = active ? (want_eq ? "暂停" : "继续播放") : "置顶并立即播放";
        }

        /** 批量原地同步当前页所有已渲染行的播放态（各页面复用）。 */
        public static void sync_rows (GenericArray<TrackRow> rows, PlaybackController controller) {
            if (rows.length == 0) return;
            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            bool playing = controller.is_playing || controller.is_buffering;
            for (int i = 0; i < rows.length; i++) {
                var r = rows[i];
                bool active = cur_key.length > 0 && r.track_key == cur_key;
                r.update_playing_state (active, playing);
                if (active && controller.active_cover.length > 0) r.cover.set_cover_url (controller.active_cover);
            }
        }

        private static Gtk.Widget build_eq_bars () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2) { halign = Gtk.Align.CENTER, valign = Gtk.Align.END };
            box.add_css_class ("mz-eq");
            foreach (var c in new string[] { "b1", "b2", "b3" }) {
                var bar = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) { valign = Gtk.Align.END };
                bar.add_css_class ("mz-eq-bar"); bar.add_css_class (c);
                box.append (bar);
            }
            return box;
        }
    }
}

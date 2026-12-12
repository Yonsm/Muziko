namespace Muziko {

    /**
     * 统一曲目行组件：
     * - 右侧统一为单颗无状态 +（自建歌单保留 ✕），收藏收口到播放条与正在播放页
     */
    public class TrackRow : Gtk.Box {
        public string track_key { get; private set; }
        private CoverImage cover;
        private bool is_active_row = false;

        public signal void play_requested ();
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
                bool unlocked = controller.is_vip_playable (track);
                var vip = new Gtk.Label (track.vip_tag);
                vip.valign = Gtk.Align.CENTER;
                vip.add_css_class (unlocked ? "mz-vip-on" : "mz-vip-off");
                vip.tooltip_text = unlocked ? "会员已解锁，可播放" : "需对应平台会员或数字专辑，当前可能无法播放";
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

            var queue_btn = new Gtk.Button.from_icon_name ("mz-plus-symbolic");
            queue_btn.add_css_class ("mz-icon-btn");
            queue_btn.tooltip_text = "下一首播放";
            var track_for_queue = track.copy ();
            queue_btn.clicked.connect (() => controller.enqueue_next (track_for_queue));
            actions.append (queue_btn);

            if (show_remove_playlist) {
                var rm_btn = new Gtk.Button.from_icon_name ("mz-close-symbolic");
                rm_btn.add_css_class ("mz-icon-btn");
                rm_btn.tooltip_text = "移出歌单";
                var rm_key = track.canonical_key ();
                rm_btn.clicked.connect (() => {
                    remove_playlist_requested (rm_key);
                });
                actions.append (rm_btn);
            }

            append (actions);

            // 左键点击曲目信息：正在播放时进入播放页，暂停态直接恢复播放，否则播放
            var row_key = track.canonical_key ();
            var left_click = new Gtk.GestureClick ();
            left_click.button = Gdk.BUTTON_PRIMARY;
            left_click.released.connect (() => {
                var cur = controller.current_track ();
                if (cur != null && cur.canonical_key () == row_key) {
                    if (controller.is_playing || controller.is_buffering) {
                        controller.open_now_playing_requested ();
                    } else {
                        controller.play ();
                    }
                } else {
                    play_requested ();
                }
            });
            info.add_controller (left_click);
        }

        /** 原地更新播放高亮，避免切歌时整页重建 Gtk.Grid。 */
        public void update_playing_state (bool active) {
            if (active != is_active_row) {
                is_active_row = active;
                if (active) add_css_class ("playing");
                else remove_css_class ("playing");
            }
        }

        /** 批量原地同步当前页所有已渲染行的播放态（各页面复用）。 */
        public static void sync_rows (GenericArray<TrackRow> rows, PlaybackController controller) {
            if (rows.length == 0) return;
            var cur = controller.current_track ();
            var cur_key = cur != null ? cur.canonical_key () : "";
            for (int i = 0; i < rows.length; i++) {
                var r = rows[i];
                bool active = cur_key.length > 0 && r.track_key == cur_key;
                r.update_playing_state (active);
                if (active && controller.active_cover.length > 0) r.cover.set_cover_url (controller.active_cover);
            }
        }
    }
}

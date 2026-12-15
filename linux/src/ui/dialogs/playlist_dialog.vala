namespace Muziko {

    public delegate void PlaylistCreatedCallback (string playlist_id);
    public delegate void DialogConfirmCallback ();
    public delegate bool DialogPromptCallback (string text);

    /**
     * 歌单管理与通用确认/输入弹窗（统一窗口样式，消除重复骨架代码）。
     */
    public class PlaylistDialog : Gtk.Window {
        public static void show_confirm (Gtk.Window parent, string title, string message, string ok_label, owned DialogConfirmCallback on_confirm, bool danger = false) {
            var dlg = new Gtk.AlertDialog ("%s", title) { detail = message, buttons = { tr ("取消", "Cancel"), ok_label }, cancel_button = 0, default_button = danger ? 0 : 1, modal = true };
            dlg.choose.begin (parent, null, (obj, res) => {
                try { if (dlg.choose.end (res) == 1) on_confirm (); } catch (Error e) {}
            });
        }

        public static void show_prompt (Gtk.Window parent, string title, string placeholder, string initial, string ok_label, owned DialogPromptCallback on_submit, PlaybackController? ctrl = null) {
            var dlg = new Gtk.Window () { transient_for = parent, modal = true, title = title };
            prepare_modal_window (dlg, parent, 380);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (title, () => dlg.close ()));

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { margin_top = 6, margin_bottom = 20, margin_start = 22, margin_end = 22 };

            var entry = new Gtk.Entry () { placeholder_text = placeholder };
            if (initial.length > 0) entry.text = initial;
            box.append (entry);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { halign = Gtk.Align.END };
            var btn_cancel = new Gtk.Button.with_label (tr ("取消", "Cancel"));
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label (ok_label);
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.sensitive = entry.text.strip ().length > 0;
            entry.changed.connect (() => { btn_ok.sensitive = entry.text.strip ().length > 0; });
            btn_ok.clicked.connect (() => { if (on_submit (entry.text.strip ())) dlg.close (); });
            entry.activate.connect (() => { if (btn_ok.sensitive) btn_ok.clicked (); });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            outer.append (box);
            if (ctrl != null) {
                dlg.child = wrap_dialog_with_toast (dlg, outer, ctrl, 10);
            } else {
                var esc_ctrl = new Gtk.EventControllerKey ();
                esc_ctrl.key_pressed.connect ((kv, kc, st) => { if (kv == Gdk.Key.Escape) { dlg.close (); return true; } return false; });
                ((Gtk.Widget) dlg).add_controller (esc_ctrl);
                dlg.child = outer;
            }
            dlg.present ();
            if (entry.text.length == 0) entry.grab_focus ();
        }

        public static void show_create (Gtk.Window parent, PlaybackController ctrl, owned PlaylistCreatedCallback? on_created = null, GenericArray<TrackItem>? initial_tracks = null, string default_name = "") {
            show_prompt (parent, initial_tracks != null ? tr ("存为歌单", "Save as Playlist") : tr ("新建歌单", "New Playlist"), tr ("歌单名称", "Playlist Name"), default_name, initial_tracks != null ? tr ("保存", "Save") : tr ("创建", "Create"), (text) => {
                var pl = ctrl.user_store.create_playlist (text);
                if (pl == null) { ctrl.toast_requested (tr ("已存在同名歌单", "A playlist with this name already exists"), true); return false; }
                string msg;
                if (initial_tracks != null) {
                    ctrl.user_store.add_tracks_to_playlist (pl.id, initial_tracks);
                    ctrl.personal_updated ();
                    msg = tr (@"已存为歌单「$(pl.name)」（$(initial_tracks.length) 首）", @"Saved as \"$(pl.name)\" ($(initial_tracks.length) tracks)");
                } else {
                    ctrl.personal_updated ();
                    msg = tr (@"已创建歌单：$(pl.name)", @"Created playlist: $(pl.name)");
                }
                Idle.add (() => { ctrl.toast_requested (msg, false); return Source.REMOVE; });
                if (on_created != null) on_created (pl.id);
                return true;
            }, ctrl);
        }

        public static void show_add_track (Gtk.Window parent, PlaybackController ctrl, TrackItem track) {
            var dlg = new Gtk.Window () { transient_for = parent, modal = true, title = tr ("加入歌单", "Add to Playlist") };
            prepare_modal_window (dlg, parent, 400);

            var outer = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            outer.append (new ModalHeader (tr ("加入歌单", "Add to Playlist"), () => dlg.close ()));

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { margin_top = 6, margin_bottom = 20, margin_start = 22, margin_end = 22 };
            var pls = ctrl.user_store.playlists;
            bool has_pls = pls.length > 0;

            var lbl = new Gtk.Label (has_pls
                ? tr (@"选择已有歌单，或输入新名称创建并将「$(track.title)」加入", @"Choose a playlist or enter a new name to add \"$(track.title)\"")
                : tr (@"输入新歌单名称，创建并将「$(track.title)」加入", @"Enter a new playlist name to add \"$(track.title)\"")) { xalign = 0.0f, wrap = true };
            lbl.add_css_class ("mz-row-sub");
            box.append (lbl);

            if (has_pls) {
                var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
                for (int i = 0; i < pls.length; i++) {
                    var pl = pls[i];
                    var row_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
                    var text_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 2) { hexpand = true, valign = Gtk.Align.CENTER };
                    var name_lbl = new Gtk.Label (pl.name) { xalign = 0.0f, ellipsize = Pango.EllipsizeMode.END };
                    name_lbl.add_css_class ("mz-row-title");
                    var cnt_lbl = new Gtk.Label (tr (@"$(pl.items.length) 首曲目", @"$(pl.items.length) tracks")) { xalign = 0.0f };
                    cnt_lbl.add_css_class ("mz-row-sub");
                    text_box.append (name_lbl);
                    text_box.append (cnt_lbl);
                    var act_lbl = new Gtk.Label (tr ("加入", "Add")) { valign = Gtk.Align.CENTER };
                    act_lbl.add_css_class ("mz-pl-pick-action");
                    row_box.append (text_box);
                    row_box.append (act_lbl);
                    var btn = new Gtk.Button ();
                    btn.child = row_box;
                    btn.add_css_class ("mz-pl-pick-row");
                    string target_id = pl.id, target_name = pl.name;
                    btn.clicked.connect (() => {
                        bool ok = ctrl.user_store.add_to_playlist (target_id, track);
                        dlg.close ();
                        if (ok) {
                            ctrl.personal_updated ();
                            ctrl.toast_requested (tr (@"已加入歌单：$target_name", @"Added to playlist: $target_name"), false);
                        } else {
                            ctrl.toast_requested (tr ("歌单曲目已达上限", "Playlist track limit reached"), true);
                        }
                    });
                    list.append (btn);
                }
                var sc = new Gtk.ScrolledWindow () {
                    hscrollbar_policy = Gtk.PolicyType.NEVER,
                    propagate_natural_height = true,
                    max_content_height = 220
                };
                sc.child = list;
                box.append (sc);
            }

            var entry = new Gtk.Entry () { placeholder_text = tr ("新歌单名称", "New playlist name") };
            box.append (entry);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8) { halign = Gtk.Align.END };
            var btn_cancel = new Gtk.Button.with_label (tr ("取消", "Cancel"));
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label (tr ("新建并加入", "Create & Add"));
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.sensitive = false;
            entry.changed.connect (() => { btn_ok.sensitive = entry.text.strip ().length > 0; });
            btn_ok.clicked.connect (() => {
                var pl = ctrl.user_store.create_playlist (entry.text.strip (), track);
                if (pl == null) { ctrl.toast_requested (tr ("已存在同名歌单", "A playlist with this name already exists"), true); return; }
                dlg.close ();
                ctrl.personal_updated ();
                ctrl.toast_requested (tr (@"已加入歌单：$(pl.name)", @"Added to playlist: $(pl.name)"), false);
            });
            entry.activate.connect (() => { if (btn_ok.sensitive) btn_ok.clicked (); });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            outer.append (box);
            dlg.child = wrap_dialog_with_toast (dlg, outer, ctrl, 10);
            dlg.present ();
            entry.grab_focus ();
        }

        public static void show_delete (Gtk.Window parent, PlaybackController ctrl, PlaylistInfo pl) {
            string target_id = pl.id;
            show_confirm (parent, tr ("删除歌单", "Delete Playlist"), tr (@"确定删除歌单「$(pl.name)」？此操作不可撤销。", @"Delete playlist \"$(pl.name)\"? This cannot be undone."), tr ("确认删除", "Delete"), () => {
                ctrl.user_store.delete_playlist (target_id);
                ctrl.personal_updated ();
                ctrl.toast_requested (tr ("已删除歌单", "Playlist deleted"), false);
            }, true);
        }

        public static void show_rename (Gtk.Window parent, PlaybackController ctrl, PlaylistInfo pl) {
            string target_id = pl.id;
            show_prompt (parent, tr ("重命名歌单", "Rename Playlist"), tr ("新歌单名称", "New playlist name"), pl.name, tr ("保存", "Save"), (text) => {
                if (!ctrl.user_store.rename_playlist (target_id, text)) { ctrl.toast_requested (tr ("已存在同名歌单", "A playlist with this name already exists"), true); return false; }
                ctrl.personal_updated ();
                Idle.add (() => { ctrl.toast_requested (tr ("歌单已重命名", "Playlist renamed"), false); return Source.REMOVE; });
                return true;
            }, ctrl);
        }
    }
}

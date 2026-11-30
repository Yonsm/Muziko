namespace Muziko {

    /**
     * 歌单管理弹窗：支持「新建歌单」「加入歌单」「删除歌单」。
     */
    public class PlaylistDialog : Gtk.Window {
        public signal void playlist_created (string playlist_id);

        public static void show_create (Gtk.Window parent, PlaybackController ctrl, owned PlaylistCreatedCallback? on_created = null) {
            var dlg = new Gtk.Window ();
            dlg.transient_for = parent;
            dlg.modal = true;
            dlg.title = "新建歌单";
            clamp_dialog_size (dlg, parent, 380);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var lbl = new Gtk.Label ("新建歌单");
            lbl.xalign = 0.0f;
            lbl.add_css_class ("mz-brand-title");
            box.append (lbl);

            var entry = new Gtk.Entry ();
            entry.placeholder_text = "歌单名称";
            box.append (entry);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("创建");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.sensitive = false;
            entry.changed.connect (() => { btn_ok.sensitive = entry.text.length > 0; });
            btn_ok.clicked.connect (() => {
                var pl = ctrl.user_store.create_playlist (entry.text);
                if (pl == null) return;
                ctrl.personal_updated ();
                ctrl.toast_requested (@"已创建歌单：$(pl.name)", false);
                if (on_created != null) on_created (pl.id);
                dlg.close ();
            });
            entry.activate.connect (() => { if (btn_ok.sensitive) btn_ok.clicked (); });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
            entry.grab_focus ();
        }

        public static void show_add_track (Gtk.Window parent, PlaybackController ctrl, TrackItem track) {
            var dlg = new Gtk.Window ();
            dlg.transient_for = parent;
            dlg.modal = true;
            dlg.title = "加入歌单";
            clamp_dialog_size (dlg, parent, 400);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var pls = ctrl.user_store.playlists;
            bool has_pls = pls.length > 0;

            var lbl = new Gtk.Label (has_pls
                ? @"选择已有歌单，或输入新名称创建并将「$(track.title)」加入"
                : @"输入新歌单名称，创建并将「$(track.title)」加入");
            lbl.xalign = 0.0f;
            lbl.wrap = true;
            lbl.add_css_class ("mz-row-sub");
            box.append (lbl);

            if (has_pls) {
                var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
                for (int i = 0; i < pls.length; i++) {
                    var pl = pls[i];
                    var btn = new Gtk.Button.with_label (@"$(pl.name)  ($(pl.items.length) 首)");
                    btn.add_css_class ("mz-btn-soft");
                    string target_id = pl.id;
                    string target_name = pl.name;
                    btn.clicked.connect (() => {
                        if (ctrl.user_store.add_to_playlist (target_id, track)) {
                            ctrl.personal_updated ();
                            ctrl.toast_requested (@"已加入歌单：$target_name", false);
                        } else {
                            ctrl.toast_requested ("歌单曲目已达上限", true);
                        }
                        dlg.close ();
                    });
                    list.append (btn);
                }
                box.append (list);
            }

            var entry = new Gtk.Entry ();
            entry.placeholder_text = "新歌单名称";
            box.append (entry);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("新建并加入");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.sensitive = false;
            entry.changed.connect (() => { btn_ok.sensitive = entry.text.length > 0; });
            btn_ok.clicked.connect (() => {
                var pl = ctrl.user_store.create_playlist (entry.text, track);
                if (pl == null) return;
                ctrl.personal_updated ();
                ctrl.toast_requested (@"已加入歌单：$(pl.name)", false);
                dlg.close ();
            });
            entry.activate.connect (() => { if (btn_ok.sensitive) btn_ok.clicked (); });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
            entry.grab_focus ();
        }

        public static void show_delete (Gtk.Window parent, PlaybackController ctrl, PlaylistInfo pl) {
            var dlg = new Gtk.Window ();
            dlg.transient_for = parent;
            dlg.modal = true;
            dlg.title = "删除歌单";
            clamp_dialog_size (dlg, parent, 360);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var lbl = new Gtk.Label (@"确定删除歌单「$(pl.name)」？此操作不可撤销。");
            lbl.wrap = true;
            lbl.xalign = 0.0f;
            box.append (lbl);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_del = new Gtk.Button.with_label ("确认删除");
            btn_del.add_css_class ("mz-btn-primary");
            string target_id = pl.id;
            btn_del.clicked.connect (() => {
                ctrl.user_store.delete_playlist (target_id);
                ctrl.personal_updated ();
                ctrl.toast_requested ("已删除歌单", false);
                dlg.close ();
            });

            btns.append (btn_cancel);
            btns.append (btn_del);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
        }

        public static void show_rename (Gtk.Window parent, PlaybackController ctrl, PlaylistInfo pl) {
            var dlg = new Gtk.Window ();
            dlg.transient_for = parent;
            dlg.modal = true;
            dlg.title = "重命名歌单";
            clamp_dialog_size (dlg, parent, 380);
            dlg.add_css_class ("muziko-window");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.margin_top = 20;
            box.margin_bottom = 20;
            box.margin_start = 22;
            box.margin_end = 22;

            var lbl = new Gtk.Label ("重命名歌单");
            lbl.xalign = 0.0f;
            lbl.add_css_class ("mz-brand-title");
            box.append (lbl);

            var entry = new Gtk.Entry ();
            entry.text = pl.name;
            entry.placeholder_text = "新歌单名称";
            box.append (entry);

            var btns = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            btns.halign = Gtk.Align.END;
            var btn_cancel = new Gtk.Button.with_label ("取消");
            btn_cancel.add_css_class ("mz-btn-soft");
            btn_cancel.clicked.connect (() => dlg.close ());

            var btn_ok = new Gtk.Button.with_label ("保存");
            btn_ok.add_css_class ("mz-btn-primary");
            btn_ok.sensitive = entry.text.length > 0;
            entry.changed.connect (() => { btn_ok.sensitive = entry.text.length > 0; });
            string target_id = pl.id;
            btn_ok.clicked.connect (() => {
                if (!ctrl.user_store.rename_playlist (target_id, entry.text)) return;
                ctrl.personal_updated ();
                ctrl.toast_requested ("歌单已重命名", false);
                dlg.close ();
            });
            entry.activate.connect (() => { if (btn_ok.sensitive) btn_ok.clicked (); });

            btns.append (btn_cancel);
            btns.append (btn_ok);
            box.append (btns);
            dlg.child = box;
            dlg.present ();
            entry.grab_focus ();
            entry.select_region (0, -1);
        }
    }

    public delegate void PlaylistCreatedCallback (string playlist_id);
}

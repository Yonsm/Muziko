namespace Muziko {

    public delegate void PathSelectedCallback (string path);

    /**
     * 基于 GTK4 FileDialog 的目录与文件选择（在 Wayland / X11 上原生通过 XDG Desktop Portal 运行）。
     */
    public class PortalDialogs : Object {

        public static void select_music_directory (Gtk.Window parent, owned PathSelectedCallback cb) {
            var dialog = new Gtk.FileDialog ();
            dialog.title = tr ("选择目录", "Choose Directory");
            dialog.modal = true;
            dialog.select_folder.begin (parent, null, (obj, res) => {
                try {
                    var file = dialog.select_folder.end (res);
                    var path = file != null ? file.get_path () : null;
                    if (path != null && path.length > 0) cb (path);
                } catch (Error e) {}
            });
        }

        public static void choose_export_path (Gtk.Window parent, string suggested_name, owned PathSelectedCallback cb) {
            var dialog = new Gtk.FileDialog ();
            dialog.title = tr ("导出数据", "Export Data");
            dialog.initial_name = suggested_name;
            dialog.modal = true;
            var filter = new Gtk.FileFilter ();
            filter.name = tr ("备份文件", "Backup Files");
            filter.add_pattern ("*.json");
            var filters = new ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            dialog.filters = filters;

            dialog.save.begin (parent, null, (obj, res) => {
                try {
                    var file = dialog.save.end (res);
                    var path = file != null ? file.get_path () : null;
                    if (path != null && path.length > 0) cb (path);
                } catch (Error e) {}
            });
        }

        public static void choose_import_path (Gtk.Window parent, owned PathSelectedCallback cb) {
            var dialog = new Gtk.FileDialog ();
            dialog.title = tr ("导入数据", "Import Data");
            dialog.modal = true;
            var filter = new Gtk.FileFilter ();
            filter.name = tr ("备份文件", "Backup Files");
            filter.add_pattern ("*.json");
            var filters = new ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            dialog.filters = filters;

            dialog.open.begin (parent, null, (obj, res) => {
                try {
                    var file = dialog.open.end (res);
                    var path = file != null ? file.get_path () : null;
                    if (path != null && path.length > 0) cb (path);
                } catch (Error e) {}
            });
        }
    }
}

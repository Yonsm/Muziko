namespace Muziko {

    public class MuzikoApp : Gtk.Application {
        private PlaybackController? controller = null;
        private MprisService? mpris = null;
        private MainWindow? main_win = null;
        private int64 launched_unix = 0;

        public MuzikoApp () {
            Object (
                application_id: BuildInfo.app_id (),
                flags: ApplicationFlags.HANDLES_OPEN
            );
            launched_unix = new DateTime.now_utc ().to_unix ();
        }

        private void ensure_initialized () {
            if (main_win != null) return;

            var cfg = ConfigStore.load ();
            var resolved_music_dir = ConfigStore.resolve_music_dir (cfg.local_music_dir);

            try {
                EmbeddedService.shared ().open (resolved_music_dir);
            } catch (ServiceError e) {
                warning ("本地服务初始化失败: %s", e.message);
            }

            var user_store = UserStore.load ();
            if (!FileUtils.test (ConfigStore.data_file_path (), FileTest.IS_REGULAR)) {
                user_store.save ();
                ConfigStore.save (cfg);
            }

            ThemeManager.shared ().apply (user_store.theme);

            controller = new PlaybackController (cfg, user_store);
            mpris = new MprisService (controller);

            main_win = new MainWindow (this, controller, launched_unix);
        }

        protected override void activate () {
            ensure_initialized ();
            main_win.present ();
        }

        protected override void open (File[] files, string hint) {
            ensure_initialized ();
            main_win.present ();
            if (controller != null && files.length > 0) {
                controller.open_files (files);
            }
        }

        protected override void shutdown () {
            if (mpris != null) {
                mpris.shutdown ();
                mpris = null;
            }
            if (controller != null) {
                controller.save_current_progress (true);
                controller.user_store.flush_save ();
                controller.shutdown ();
            }
            EmbeddedService.shared ().close ();
            base.shutdown ();
        }

        public static int main (string[] args) {
            Gst.init (ref args);
            var app = new MuzikoApp ();
            return app.run (args);
        }
    }
}

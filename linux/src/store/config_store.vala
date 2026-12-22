namespace Muziko {

    /**
     * 客户端配置：跨端偏好通过 Go store 写入 muziko.json，设备本地配置写入 muziko.cfg。
     */
    public class AppConfig : Object {
        public const double[] SPEED_STEPS = { 1.0, 1.25, 1.5, 2.0 };

        public string local_music_dir { get; set; default = ""; }
        public AudioQuality audio_quality { get; set; default = AudioQuality.HIGH; }
        public PlayMode play_mode { get; set; default = PlayMode.LIST; }
        public double playback_rate { get; set; default = 1.0; }
        public int window_w = 1140;
        public int window_h = 740;
        public bool window_max = false;
        public int64 last_update_check_at = 0;
        public string tab_order = "";

        public static int speed_index (double rate) {
            int best = 0;
            double best_diff = Math.fabs (SPEED_STEPS[0] - rate);
            for (int i = 1; i < SPEED_STEPS.length; i++) {
                double diff = Math.fabs (SPEED_STEPS[i] - rate);
                if (diff < best_diff) {
                    best = i;
                    best_diff = diff;
                }
            }
            return best;
        }

        public static double speed_at (int index) {
            return SPEED_STEPS[index.clamp (0, SPEED_STEPS.length - 1)];
        }
    }

    public class ConfigStore : Object {
        private static string config_base () {
            var b = Environment.get_user_config_dir ();
            return b.length > 0 ? b : Environment.get_current_dir ();
        }

        public static string data_file_path () { return Path.build_filename (config_base (), "Muziko", "muziko.json"); }
        public static string local_config_path () { return Path.build_filename (config_base (), "Muziko", "muziko.cfg"); }

        public static string default_music_dir () {
            var xdg = Environment.get_user_special_dir (UserDirectory.MUSIC);
            if (xdg != null && xdg.length > 0 && FileUtils.test (xdg, FileTest.IS_DIR)) return xdg;
            string home = Environment.get_home_dir ();
            var fallback = Path.build_filename (home != null && home.length > 0 ? home : Environment.get_current_dir (), "Music");
            DirUtils.create_with_parents (fallback, 0755);
            return fallback;
        }

        public static string resolve_music_dir (string configured) {
            var raw = configured.strip ();
            if (raw.length > 0) {
                string home = Environment.get_home_dir () ?? Environment.get_current_dir ();
                var expanded = raw == "~" ? home : (raw.has_prefix ("~/") ? Path.build_filename (home, raw.substring (2)) : raw);
                if (FileUtils.test (expanded, FileTest.IS_DIR)) return expanded;
            }
            return default_music_dir ();
        }

        public static AppConfig load () {
            var cfg = new AppConfig ();
            var root = read_json_file (data_file_path ());
            if (root != null) {
                cfg.audio_quality = AudioQuality.from_raw (json_str (root, "quality", "320k"));
                cfg.play_mode = PlayMode.from_raw (json_str (root, "play_mode", "list"));
                cfg.playback_rate = AppConfig.speed_at ((int) json_int (root, "speed_idx", 0));
            }
            var local = read_json_file (local_config_path ());
            if (local != null) {
                cfg.local_music_dir = json_str (local, "localMusicDir");
                cfg.window_w = ((int) json_int (local, "windowW", 1140)).clamp (360, 7680);
                cfg.window_h = ((int) json_int (local, "windowH", 740)).clamp (480, 4320);
                cfg.window_max = json_bool (local, "windowMax", false);
                cfg.last_update_check_at = json_int (local, "lastUpdateCheckAt");
                cfg.tab_order = json_str (local, "tabOrder");
            }
            return cfg;
        }

        private delegate void LocalJsonMutator (Json.Object local);

        private static void update_local_json (LocalJsonMutator mutate) {
            var local = read_json_file (local_config_path ()) ?? new Json.Object ();
            mutate (local);
            write_local_json (local);
        }

        public static void save (AppConfig cfg) {
            var kv = new Json.Object ();
            kv.set_string_member ("quality", cfg.audio_quality.to_raw ());
            kv.set_string_member ("play_mode", cfg.play_mode.to_raw ());
            kv.set_int_member ("speed_idx", AppConfig.speed_index (cfg.playback_rate));
            try { EmbeddedService.shared ().invoke ("store_set", kv); } catch (ServiceError e) {}

            update_local_json ((local) => {
                if (cfg.local_music_dir.length == 0) local.remove_member ("localMusicDir");
                else local.set_string_member ("localMusicDir", cfg.local_music_dir);
            });
        }

        public static void save_window (AppConfig cfg) {
            update_local_json ((local) => {
                local.set_int_member ("windowW", cfg.window_w); local.set_int_member ("windowH", cfg.window_h);
                if (cfg.window_max) local.set_boolean_member ("windowMax", true); else local.remove_member ("windowMax");
            });
        }

        public static void set_last_update_check_at (AppConfig cfg, int64 ts_sec) {
            int64 norm = ts_sec > 0 ? ts_sec : 0;
            if (cfg.last_update_check_at == norm) return;
            cfg.last_update_check_at = norm;
            update_local_json ((l) => {
                if (norm > 0) l.set_int_member ("lastUpdateCheckAt", norm); else l.remove_member ("lastUpdateCheckAt");
            });
        }

        public static void set_cached_tab_order (AppConfig cfg, string order) {
            if (cfg.tab_order == order) return;
            cfg.tab_order = order;
            update_local_json ((l) => {
                if (order.length > 0) l.set_string_member ("tabOrder", order); else l.remove_member ("tabOrder");
            });
        }

        private static void write_local_json (Json.Object local) {
            var gen = new Json.Generator ();
            gen.pretty = true;
            var node = new Json.Node (Json.NodeType.OBJECT);
            node.set_object (local);
            gen.set_root (node);
            var path = local_config_path ();
            DirUtils.create_with_parents (Path.get_dirname (path), 0755);
            try { FileUtils.set_contents (path, gen.to_data (null)); } catch (Error e) { warning ("保存 %s 失败: %s", path, e.message); }
        }

        private static Json.Object? read_json_file (string path) {
            if (!FileUtils.test (path, FileTest.IS_REGULAR)) return new Json.Object ();
            try {
                var parser = new Json.Parser ();
                parser.load_from_file (path);
                var node = parser.get_root ();
                return (node != null && node.get_node_type () == Json.NodeType.OBJECT) ? node.get_object () : null;
            } catch (Error e) { return null; }
        }
    }
}

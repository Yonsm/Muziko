namespace Muziko {

    public errordomain ServiceError {
        FAILED
    }

    /**
     * 进程内 Go 服务封装（复用 cmd/muziko-capi，与 Apple 端 EmbeddedCore.swift 对称）。
     */
    public class EmbeddedService : Object {
        private static EmbeddedService? instance;
        // 静态 GMutex 零值即有效；显式 = Mutex () 会让 valac 在 class_init 重新 init，
        // 与首次 new 发生在持锁期间相撞，导致 unlock 失败。
        private static Mutex shared_mu;
        private Mutex mu = Mutex ();
        private string handle = "";
        private string active_music_dir = "";

        public static EmbeddedService shared () {
            shared_mu.lock ();
            if (instance == null) {
                instance = new EmbeddedService ();
            }
            var inst = instance;
            shared_mu.unlock ();
            return inst;
        }

        public void open (string music_dir) throws ServiceError {
            var trimmed = music_dir;
            mu.lock ();
            if (handle.length > 0 && active_music_dir == trimmed) {
                mu.unlock ();
                return;
            }
            var old_handle = handle;
            handle = "";
            mu.unlock ();

            if (old_handle.length > 0) {
                MuzikoC.close_service (old_handle);
            }

            var data_dir = Path.get_dirname (ConfigStore.data_file_path ());
            DirUtils.create_with_parents (data_dir, 0755);
            var b = new Json.Builder ();
            b.begin_object ();
            b.set_member_name ("musicDir"); b.add_string_value (trimmed);
            b.set_member_name ("dataDir"); b.add_string_value (data_dir);
            b.end_object ();
            var gen = new Json.Generator ();
            gen.set_root (b.get_root ());
            var init_payload = gen.to_data (null);

            void* raw = MuzikoC.open_service (init_payload);
            string? result = take_c_string (raw);
            if (result == null) {
                throw new ServiceError.FAILED (tr ("本地服务初始化失败", "Failed to initialize local service"));
            }
            if (result.has_prefix ("ERR:")) {
                throw new ServiceError.FAILED (result.substring (4));
            }

            mu.lock ();
            var replaced = handle;
            handle = result;
            active_music_dir = trimmed;
            mu.unlock ();
            if (replaced.length > 0 && replaced != result) {
                MuzikoC.close_service (replaced);
            }
        }

        public Json.Object invoke (string op, Json.Object? args = null) throws ServiceError {
            mu.lock ();
            var current = handle;
            mu.unlock ();

            if (current.length == 0) {
                throw new ServiceError.FAILED (tr ("本地服务尚未就绪", "Local service is not ready"));
            }

            string payload = "{}";
            if (args != null) {
                var gen = new Json.Generator ();
                var root = new Json.Node (Json.NodeType.OBJECT);
                root.set_object (args);
                gen.set_root (root);
                payload = gen.to_data (null);
            }

            void* raw = MuzikoC.invoke (current, op, payload);
            string? text = take_c_string (raw);
            if (text == null || text.length == 0) {
                throw new ServiceError.FAILED (tr ("本地服务无响应", "Local service did not respond"));
            }

            try {
                var parser = new Json.Parser ();
                parser.load_from_data (text);
                var root_node = parser.get_root ();
                if (root_node == null || root_node.get_node_type () != Json.NodeType.OBJECT) {
                    throw new ServiceError.FAILED (tr ("返回了无效数据", "Invalid response data"));
                }
                var obj = root_node.get_object ();
                var err_msg = json_str (obj, "error");
                if (err_msg.length > 0) {
                    throw new ServiceError.FAILED (err_msg);
                }
                return obj;
            } catch (ServiceError e) {
                throw e;
            } catch (Error e) {
                throw new ServiceError.FAILED (tr (@"数据解析失败: $(e.message)", @"Failed to parse data: $(e.message)"));
            }
        }

        public uint8[]? read_library_pic (string rel_file) {
            mu.lock ();
            var current = handle;
            mu.unlock ();
            if (current.length == 0 || rel_file.length == 0) return null;
            int out_len = 0;
            void* raw = MuzikoC.read_library_pic (current, rel_file, out out_len);
            if (raw == null || out_len <= 0) {
                if (raw != null) MuzikoC.free_string (raw);
                return null;
            }
            uint8[] copy = new uint8[out_len];
            Memory.copy (copy, raw, (size_t) out_len);
            MuzikoC.free_string (raw);
            return copy;
        }

        public void close () {
            mu.lock ();
            var old_handle = handle;
            handle = "";
            mu.unlock ();
            if (old_handle.length > 0) {
                MuzikoC.close_service (old_handle);
            }
        }

        private static string? take_c_string (void* ptr) {
            if (ptr == null) return null;
            unowned string raw = (string) ptr;
            string copy = raw;
            MuzikoC.free_string (ptr);
            return copy;
        }
    }
}

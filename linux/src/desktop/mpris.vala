namespace Muziko {

    [DBus (name = "org.mpris.MediaPlayer2")]
    public class MprisRoot : Object {
        private PlaybackController controller;

        public MprisRoot (PlaybackController ctrl) {
            this.controller = ctrl;
        }

        public void raise () throws Error {
            controller.raise_requested ();
        }

        public void quit () throws Error {
            controller.quit_requested ();
        }

        public bool can_quit { get { return true; } }
        public bool can_raise { get { return true; } }
        public bool has_track_list { get { return false; } }
        public string identity { owned get { return tr ("众乐乐", "Muziko"); } }
        public string desktop_entry { owned get { return BuildInfo.app_id (); } }
        public string[] supported_uri_schemes {
            owned get { return { "file", "http", "https" }; }
        }
        public string[] supported_mime_types {
            owned get {
                return {
                    "audio/mpeg", "audio/flac", "audio/mp4", "audio/aac",
                    "audio/ogg", "audio/opus", "audio/wav", "audio/x-ape"
                };
            }
        }
    }

    [DBus (name = "org.mpris.MediaPlayer2.Player")]
    public class MprisPlayer : Object {
        private PlaybackController controller;

        public MprisPlayer (PlaybackController ctrl) {
            this.controller = ctrl;
        }

        private ObjectPath current_track_object_path () {
            if (controller.current_track () == null || controller.play_generation == 0) {
                return new ObjectPath ("/org/mpris/MediaPlayer2/TrackList/NoTrack");
            }
            return new ObjectPath (@"/org/muziko/track/$(controller.play_generation)");
        }

        public void next () throws Error {
            controller.play_next (false);
        }

        public void previous () throws Error {
            controller.play_previous ();
        }

        public void pause () throws Error {
            controller.pause ();
        }

        public void play_pause () throws Error {
            controller.toggle_play ();
        }

        public void stop () throws Error {
            controller.stop ();
        }

        public void play () throws Error {
            controller.play ();
        }

        public void seek (int64 offset_us) throws Error {
            if (!can_seek) return;
            double target = controller.position + ((double) offset_us / 1000000.0);
            controller.seek (target);
        }

        public void set_position (ObjectPath track_id, int64 position_us) throws Error {
            if (!can_seek || position_us < 0) return;
            if ((string) track_id != (string) current_track_object_path ()) return;
            double target = (double) position_us / 1000000.0;
            if (controller.duration > 0.0 && target > controller.duration) return;
            controller.seek (target);
        }

        public void open_uri (string uri) throws Error {
            controller.open_uri (uri);
        }

        public string playback_status {
            owned get {
                if (controller.current_track () == null) return "Stopped";
                return (controller.is_playing || controller.is_buffering) ? "Playing" : "Paused";
            }
        }

        public string loop_status {
            owned get {
                switch (controller.config.play_mode) {
                    case PlayMode.SINGLE: return "Track";
                    case PlayMode.LIST: return "Playlist";
                    default: return "None";
                }
            }
            set {
                if (value == "Track") controller.set_play_mode (PlayMode.SINGLE);
                else if (value == "Playlist") controller.set_play_mode (PlayMode.LIST);
                else controller.set_play_mode (PlayMode.ORDER);
            }
        }

        public double rate {
            get {
                var cur = controller.current_track ();
                if (cur != null && cur.kind == "radio") return 1.0;
                return controller.current_speed ();
            }
            set {
                var cur = controller.current_track ();
                if (cur != null && cur.kind == "radio") return;
                controller.set_speed (value.clamp (1.0, 2.0));
            }
        }

        public bool shuffle {
            get { return controller.config.play_mode == PlayMode.SHUFFLE; }
            set { controller.set_play_mode (value ? PlayMode.SHUFFLE : PlayMode.LIST); }
        }

        [DBus (visible = false)]
        public signal void art_ready ();
        [DBus (visible = false)]
        public bool alive = true;

        private string last_local_art_key = "";
        private string last_local_art_uri = "";
        private string last_local_art_path = "";
        private string pending_local_art_key = "";

        [DBus (visible = false)]
        public void cleanup_art () {
            if (last_local_art_path.length > 0) {
                FileUtils.unlink (last_local_art_path);
                last_local_art_path = "";
            }
        }

        private string resolve_art_url (string art) {
            if (art.has_prefix ("http://") || art.has_prefix ("https://") || art.has_prefix ("file://")) {
                return art;
            }
            if (!CoverImage.is_local_cover_uri (art)) return "";
            if (art == last_local_art_key) return last_local_art_uri;
            if (art != pending_local_art_key) {
                pending_local_art_key = art;
                string target_art = art;
                new Thread<void> ("muziko-mpris-art", () => {
                    string? uri = null;
                    string? path = null;
                    try {
                        var raw = new MuzikoClient ().fetch_local_pic (target_art);
                        if (raw != null && raw.length > 0) {
                            var dir = Path.build_filename (Environment.get_user_cache_dir (), "muziko");
                            DirUtils.create_with_parents (dir, 0755);
                            path = Path.build_filename (dir, "mpris-cover-%08x.img".printf (str_hash (target_art)));
                            FileUtils.set_data (path, raw);
                            uri = Filename.to_uri (path);
                        }
                    } catch (Error e) {}
                    Idle.add (() => {
                        if (!alive) return Source.REMOVE;
                        if (pending_local_art_key == target_art) {
                            pending_local_art_key = "";
                            if (last_local_art_path.length > 0 && last_local_art_path != (path ?? "")) {
                                FileUtils.unlink (last_local_art_path);
                            }
                            last_local_art_key = target_art;
                            last_local_art_uri = uri ?? "";
                            last_local_art_path = path ?? "";
                            if (last_local_art_uri.length > 0) art_ready ();
                        }
                        return Source.REMOVE;
                    });
                });
            }
            return "";
        }

        public HashTable<string, Variant> metadata {
            owned get {
                var map = new HashTable<string, Variant> (str_hash, str_equal);
                var track = controller.current_track ();
                if (track == null) return map;

                map.insert ("mpris:trackid", new Variant.object_path (current_track_object_path ()));
                map.insert ("xesam:title", new Variant.string (track.title));
                string[] artists = { track.artist.length > 0 ? track.artist : tr ("众乐乐", "Muziko") };
                map.insert ("xesam:artist", new Variant.strv (artists));
                if (track.album.length > 0) {
                    map.insert ("xesam:album", new Variant.string (track.album));
                }
                if (controller.duration > 0.0) {
                    map.insert ("mpris:length", new Variant.int64 ((int64) (controller.duration * 1000000.0)));
                }
                var art = controller.active_cover.length > 0 ? controller.active_cover : track.pic;
                var art_uri = resolve_art_url (art);
                if (art_uri.length > 0) {
                    map.insert ("mpris:artUrl", new Variant.string (art_uri));
                }
                return map;
            }
        }

        public double volume {
            get { return controller.user_store.muted ? 0.0 : controller.user_store.volume; }
            set { controller.set_volume (value); }
        }

        public int64 position {
            get { return (int64) (controller.position * 1000000.0); }
        }

        public double minimum_rate { get { return 1.0; } }
        public double maximum_rate { get { return 2.0; } }
        public bool can_go_next { get { return controller.user_store.queue.length > 0; } }
        public bool can_go_previous { get { return controller.user_store.queue.length > 0; } }
        public bool can_play { get { return controller.user_store.queue.length > 0; } }
        public bool can_pause { get { return controller.current_track () != null; } }
        public bool can_seek {
            get {
                var cur = controller.current_track ();
                return cur != null && cur.kind != "radio";
            }
        }
        public bool can_control { get { return true; } }
    }

    public class MprisService : Object {
        private const string BUS_NAME = "org.mpris.MediaPlayer2.muziko";
        private const string OBJ_PATH = "/org/mpris/MediaPlayer2";

        private PlaybackController controller;
        private DBusConnection? conn = null;
        private MprisRoot? root_iface = null;
        private MprisPlayer? player_iface = null;
        private uint root_reg_id = 0;
        private uint player_reg_id = 0;
        private uint owner_id = 0;
        private uint emitted_dur_gen = 0;
        private ulong[] ctrl_handlers = {};
        private ulong art_handler = 0;

        public MprisService (PlaybackController ctrl) {
            this.controller = ctrl;
            owner_id = Bus.own_name (
                BusType.SESSION,
                BUS_NAME,
                BusNameOwnerFlags.NONE,
                on_bus_acquired,
                () => {},
                () => {}
            );

            ctrl_handlers += ctrl.track_changed.connect (() => {
                emitted_dur_gen = 0;
                emit_properties_changed ();
            });
            ctrl_handlers += ctrl.playback_state_changed.connect (emit_properties_changed);
            ctrl_handlers += ctrl.queue_updated.connect (emit_properties_changed);
            ctrl_handlers += ctrl.volume_updated.connect (emit_properties_changed);
            ctrl_handlers += ctrl.progress_updated.connect ((pos, dur) => {
                if (dur > 0.0 && emitted_dur_gen != controller.play_generation) {
                    emitted_dur_gen = controller.play_generation;
                    emit_properties_changed ();
                }
            });
            ctrl_handlers += ctrl.seeked.connect (emit_seeked);
        }

        public void shutdown () {
            foreach (ulong hid in ctrl_handlers) {
                if (hid > 0) controller.disconnect (hid);
            }
            ctrl_handlers = {};
            if (player_iface != null) {
                player_iface.alive = false;
                player_iface.cleanup_art ();
                if (art_handler > 0) {
                    player_iface.disconnect (art_handler);
                    art_handler = 0;
                }
            }
            if (conn != null) {
                if (player_reg_id > 0) { conn.unregister_object (player_reg_id); player_reg_id = 0; }
                if (root_reg_id > 0) { conn.unregister_object (root_reg_id); root_reg_id = 0; }
                conn = null;
            }
            if (owner_id > 0) {
                Bus.unown_name (owner_id);
                owner_id = 0;
            }
        }

        private void emit_seeked (double pos_sec) {
            if (conn == null) return;
            try {
                var payload = new Variant.tuple ({
                    new Variant.int64 ((int64) (pos_sec * 1000000.0))
                });
                conn.emit_signal (
                    null,
                    OBJ_PATH,
                    "org.mpris.MediaPlayer2.Player",
                    "Seeked",
                    payload
                );
            } catch (Error e) {}
        }

        ~MprisService () {
            shutdown ();
        }

        private void on_bus_acquired (DBusConnection connection) {
            this.conn = connection;
            try {
                root_iface = new MprisRoot (controller);
                player_iface = new MprisPlayer (controller);
                art_handler = player_iface.art_ready.connect (emit_properties_changed);
                root_reg_id = connection.register_object (OBJ_PATH, root_iface);
                player_reg_id = connection.register_object (OBJ_PATH, player_iface);
            } catch (IOError e) {
                warning ("注册 MPRIS2 服务失败: %s", e.message);
            }
        }

        private void emit_properties_changed () {
            if (conn == null || player_iface == null) return;
            var changed = new VariantBuilder (VariantType.VARDICT);
            changed.add ("{sv}", "PlaybackStatus", new Variant.string (player_iface.playback_status));
            changed.add ("{sv}", "LoopStatus", new Variant.string (player_iface.loop_status));
            changed.add ("{sv}", "Rate", new Variant.double (player_iface.rate));
            changed.add ("{sv}", "Shuffle", new Variant.boolean (player_iface.shuffle));
            changed.add ("{sv}", "Volume", new Variant.double (player_iface.volume));
            changed.add ("{sv}", "CanGoNext", new Variant.boolean (player_iface.can_go_next));
            changed.add ("{sv}", "CanGoPrevious", new Variant.boolean (player_iface.can_go_previous));
            changed.add ("{sv}", "CanPlay", new Variant.boolean (player_iface.can_play));
            changed.add ("{sv}", "CanPause", new Variant.boolean (player_iface.can_pause));
            changed.add ("{sv}", "CanSeek", new Variant.boolean (player_iface.can_seek));

            var meta_builder = new VariantBuilder (VariantType.VARDICT);
            player_iface.metadata.foreach ((k, v) => {
                meta_builder.add ("{sv}", k, v);
            });
            changed.add ("{sv}", "Metadata", meta_builder.end ());

            var invalidated = new VariantBuilder (VariantType.STRING_ARRAY);
            try {
                var payload = new Variant.tuple ({
                    new Variant.string ("org.mpris.MediaPlayer2.Player"),
                    changed.end (),
                    invalidated.end ()
                });
                conn.emit_signal (
                    null,
                    OBJ_PATH,
                    "org.freedesktop.DBus.Properties",
                    "PropertiesChanged",
                    payload
                );
            } catch (Error e) {}
        }
    }
}

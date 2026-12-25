namespace Muziko {

    public class PlaybackController : Object {
        public bool library_enabled { get; set; default = true; }
        public const int[] SLEEP_STEPS = { 0, 15, 30, 60 };

        public AppConfig config { get; private set; }
        public UserStore user_store { get; private set; }
        public MuzikoClient client { get; private set; }

        public bool is_playing { get; private set; default = false; }
        public bool is_buffering { get; private set; default = false; }
        public bool is_proxied { get; private set; default = false; }
        private bool waiting_network_resume = false;
        public double position { get; private set; default = 0.0; }
        public double duration { get; private set; default = 0.0; }
        public int speed_idx { get; private set; default = 0; }
        public int sleep_minutes { get; private set; default = 0; }
        public int64 sleep_end_unix { get; private set; default = 0; }
        public string active_cover { get; private set; default = ""; }
        public string active_playback_uri { get { return active_uri; } }
        public GenericArray<LyricLine> lyrics { get; private set; default = new GenericArray<LyricLine> (); }
        public int active_lyric_idx { get; private set; default = -1; }
        public uint play_generation { get { return play_seq; } }
        public double volume { get { return user_store.volume; } }
        public GenericArray<VIPStatus> vips { get; private set; default = new GenericArray<VIPStatus> (); }
        public bool vips_loaded { get; private set; default = false; }
        public string active_playlist_key { get; set; default = ""; }
        public string loading_playlist_key { get; set; default = ""; }
        public string queue_sort_mode = "";

        private Gst.Element? playbin = null;
        private bool is_shutdown = false;
        private uint play_seq = 0;
        private uint active_bus_gen = 0;
        private uint recorded_history_gen = 0;
        private string active_uri = "";
        private Mutex headers_mu = Mutex ();
        private HashTable<string, string>? active_headers = null;
        private string active_track_key = "";
        private bool wants_play = false;
        private bool has_started_playback = false;
        private bool paused_for_buffering = false;
        private int retry_stage = 0;
        private bool used_quality_fallback = false;
        private double pending_resume = 0.0;
        private int consec_errors = 0;
        private int64 last_progress_save = 0;
        private double last_non_zero_vol = 0.85;
        private uint progress_timer_id = 0;
        private uint sleep_timer_id = 0;
        private uint gst_init_timer_id = 0;
        private ulong bus_msg_handler_id = 0;
        private ulong source_setup_handler_id = 0;
        private uint stall_timer_id = 0;
        private uint volume_save_timer_id = 0;
        private ulong net_handler_id = 0;

        public signal void track_changed ();
        public signal void playback_state_changed ();
        public signal void playlist_loading_changed ();
        public signal void progress_updated (double pos, double dur);
        public signal void seeked (double pos);
        public signal void lyrics_updated ();
        public signal void queue_updated ();
        public signal void personal_updated ();
        public signal void vips_changed ();
        public signal void volume_updated ();
        public signal void sleep_updated ();
        public signal void toast_requested (string message, bool is_error);
        public signal void raise_requested ();
        public signal void quit_requested ();
        public signal void open_now_playing_requested ();
        public signal void open_queue_requested ();
        public signal void download_tracks_requested (GenericArray<TrackItem> tracks, string dir = "");
        public signal void delete_local_requested (TrackItem track);

        public string active_queue_title { get; set; default = ""; }

        public void open_playlist_async (string source, string id, bool open_queue, int limit = 500) {
            var pl_key = @"$source:$id";
            if (active_playlist_key == pl_key && user_store.queue.length > 0) {
                if (open_queue) open_queue_requested (); else toggle_play ();
                return;
            }
            var sort = user_store.sort;
            uint seq = ++play_seq;
            loading_playlist_key = pl_key;
            playlist_loading_changed ();
            new Thread<void> ("muziko-pl-open", () => {
                try {
                    TrackItem? meta;
                    var tracks = new MuzikoClient ().fetch_online_playlist_detail (source, id, "", limit, 0, out meta);
                    string pl_title = meta != null ? meta.title : "";
                    Idle.add (() => {
                        if (loading_playlist_key == pl_key) { loading_playlist_key = ""; playlist_loading_changed (); }
                        if (is_shutdown || seq != play_seq) return Source.REMOVE;
                        if (tracks.length == 0) { toast_requested (source == "_libdir" ? tr ("该目录暂无曲目", "No tracks in this folder") : tr ("该歌单暂无曲目", "Playlist is empty"), false); return Source.REMOVE; }
                        tracks = UserStore.sort_tracks (tracks, sort);
                        play_list (tracks, 0);
                        active_playlist_key = pl_key;
                        active_queue_title = pl_title;
                        playback_state_changed ();
                        if (open_queue) open_queue_requested ();
                        return Source.REMOVE;
                    });
                } catch (ServiceError e) {
                    var err = e.message;
                    Idle.add (() => {
                        if (loading_playlist_key == pl_key) { loading_playlist_key = ""; playlist_loading_changed (); }
                        if (is_shutdown || seq != play_seq) return Source.REMOVE;
                        toast_requested (err.length > 0 ? err : tr ("加载失败", "Load failed"), true);
                        return Source.REMOVE;
                    });
                }
            });
        }

        public void update_vips (GenericArray<VIPStatus> list) {
            vips = list;
            vips_loaded = true;
            vips_changed ();
        }

        public bool is_vip_playable (TrackItem track) {
            if (track.source.length > 0 && track.vip_tag.length > 0) {
                for (int i = 0; i < vips.length; i++) {
                    var st = vips[i];
                    if (st.platform == track.source) {
                        return st.logged_in && st.token_state != "invalid" &&
                            (track.vip_playable || track.vip_tag.ascii_casecmp ("VIP") == 0);
                    }
                }
            }
            return track.vip_playable;
        }

        public PlaybackController (AppConfig cfg, UserStore store) {
            this.config = cfg;
            this.user_store = store;
            this.client = new MuzikoClient ();
            this.speed_idx = AppConfig.speed_index (cfg.playback_rate);
            this.last_non_zero_vol = store.volume > 0.01 ? store.volume : 0.85;

            gst_init_timer_id = Timeout.add (300, () => {
                gst_init_timer_id = 0;
                if (!is_shutdown) ensure_gstreamer ();
                return Source.REMOVE;
            });
            progress_timer_id = Timeout.add (250, on_progress_tick);
            net_handler_id = NetworkMonitor.get_default ().network_changed.connect ((avail) => {
                if (avail && waiting_network_resume && wants_play && user_store.queue_index >= 0) {
                    waiting_network_resume = false;
                    play_index (user_store.queue_index);
                }
            });
        }

        private void clear_stall_timer () {
            if (stall_timer_id > 0) { Source.remove (stall_timer_id); stall_timer_id = 0; }
        }

        private void arm_stall_timer (uint seq) {
            clear_stall_timer ();
            var cur = current_track ();
            uint timeout = (cur != null && (cur.kind == "podcast" || cur.kind == "radio")) ? 30 : 12;
            stall_timer_id = Timeout.add_seconds (timeout, () => {
                stall_timer_id = 0;
                if (seq == play_seq && wants_play && is_buffering) handle_playback_failure (seq, tr ("缓冲超时", "Buffering timed out"));
                return Source.REMOVE;
            });
        }

        private void flush_volume_save () {
            if (volume_save_timer_id > 0) {
                Source.remove (volume_save_timer_id);
                volume_save_timer_id = 0;
                user_store.save ();
            }
        }


        public void shutdown () {
            is_shutdown = true;
            save_current_progress (true);
            wants_play = false;
            play_seq++;
            clear_stall_timer ();
            flush_volume_save ();
            if (net_handler_id > 0) {
                NetworkMonitor.get_default ().disconnect (net_handler_id);
                net_handler_id = 0;
            }
            if (progress_timer_id > 0) { Source.remove (progress_timer_id); progress_timer_id = 0; }
            if (sleep_timer_id > 0) { Source.remove (sleep_timer_id); sleep_timer_id = 0; }
            if (gst_init_timer_id > 0) { Source.remove (gst_init_timer_id); gst_init_timer_id = 0; }
            if (playbin != null) {
                if (source_setup_handler_id > 0) {
                    SignalHandler.disconnect (playbin, source_setup_handler_id);
                    source_setup_handler_id = 0;
                }
                var bus = playbin.get_bus ();
                if (bus != null) {
                    if (bus_msg_handler_id > 0) {
                        bus.disconnect (bus_msg_handler_id);
                        bus_msg_handler_id = 0;
                    }
                    bus.remove_signal_watch ();
                }
            }
            reset_pipeline ();
        }

        ~PlaybackController () {
            shutdown ();
        }

        private void ensure_gstreamer () {
            if (gst_init_timer_id > 0) { Source.remove (gst_init_timer_id); gst_init_timer_id = 0; }
            if (playbin != null || is_shutdown) return;
            unowned string[]? argv = null;
            Gst.init (ref argv);
            playbin = Gst.ElementFactory.make ("playbin", "muziko-playbin");
            if (playbin == null) {
                warning ("无法创建 GStreamer playbin");
                return;
            }
            // 仅音频输出，挂载 scaletempo 保持倍速不变调
            var flags = 0x00000002 | 0x00000010 | 0x00000100; // audio | soft-volume | buffering
            playbin.set ("flags", flags);

            var tempo = Gst.ElementFactory.make ("scaletempo", "muziko-scaletempo");
            if (tempo != null) {
                playbin.set ("audio-filter", tempo);
            }

            playbin.set ("volume", user_store.muted ? 0.0 : user_store.volume);
            playbin.set ("mute", user_store.muted);

            // 为网络电台 / 在线曲目 / 播客流统一设置 User-Agent 与服务层返回的防盗链请求头
            source_setup_handler_id = Signal.connect (playbin, "source-setup", (Callback) on_playbin_source_setup, this);

            var bus = playbin.get_bus ();
            bus.add_signal_watch ();
            bus_msg_handler_id = bus.message.connect ((b, msg) => {
                on_bus_message (b, msg);
            });
        }

        private static void on_playbin_source_setup (Gst.Element pb, Gst.Element? src, PlaybackController? self) {
            if (src == null || self == null) return;
            string ua = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
            Gst.Structure? extra = null;
            self.headers_mu.lock ();
            if (self.active_headers != null) {
                self.active_headers.foreach ((k, v) => {
                    if (k.ascii_casecmp ("User-Agent") == 0) {
                        ua = v;
                    } else {
                        if (extra == null) extra = new Gst.Structure.empty ("headers");
                        extra.set_value (k, v);
                    }
                });
            }
            self.headers_mu.unlock ();
            if (src.get_class ().find_property ("user-agent") != null) {
                src.set ("user-agent", ua);
            }
            if (extra != null && src.get_class ().find_property ("extra-headers") != null) {
                src.set ("extra-headers", extra);
            }
        }

        private void reset_pipeline () {
            clear_stall_timer ();
            active_bus_gen = 0;
            active_uri = "";
            has_started_playback = false;
            paused_for_buffering = false;
            if (playbin == null) return;
            playbin.set_state (Gst.State.NULL);
            var bus = playbin.get_bus ();
            if (bus != null) {
                bus.set_flushing (true);
                bus.set_flushing (false);
            }
        }

        public TrackItem? current_track () {
            if (user_store.queue_index >= 0 && user_store.queue_index < user_store.queue.length) {
                return user_store.queue[user_store.queue_index];
            }
            return null;
        }

        public double current_speed () {
            return AppConfig.speed_at (speed_idx);
        }

        public int sleep_remaining_secs () {
            if (sleep_minutes <= 0 || sleep_end_unix <= 0) return 0;
            var now = new DateTime.now_utc ().to_unix ();
            var diff = sleep_end_unix - now;
            return diff > 0 ? (int) diff : 0;
        }

        public void play_list (GenericArray<TrackItem> tracks, int start_index) {
            active_queue_title = "";
            var playable = new GenericArray<TrackItem> ();
            int target_idx = 0;
            for (int i = 0; i < tracks.length && playable.length < UserStore.MAX_QUEUE; i++) {
                var t = tracks[i];
                if (t.kind == "playlist" || t.kind == "podcast_feed") continue;
                if (i == start_index) target_idx = (int) playable.length;
                playable.add (t.copy ());
            }
            if (playable.length == 0) {
                toast_requested (tr ("当前列表为空", "List is empty"), false);
                return;
            }
            active_playlist_key = "";
            queue_sort_mode = "";
            save_current_progress (true);
            user_store.queue = playable;
            user_store.queue_index = target_idx.clamp (0, (int) user_store.queue.length - 1);
            user_store.queue_time = 0.0;
            queue_updated ();
            play_index (user_store.queue_index);
        }

        public void play_now_top (TrackItem track) {
            save_current_progress (true);
            var key = track.canonical_key ();
            for (int i = (int) user_store.queue.length - 1; i >= 0; i--) {
                if (user_store.queue[i].canonical_key () == key) {
                    user_store.queue.remove_index (i);
                    if (i < user_store.queue_index) user_store.queue_index--;
                }
            }
            user_store.queue.insert (0, track.copy ());
            user_store.queue_index = 0;
            user_store.queue_time = 0.0;
            active_playlist_key = "";
            active_queue_title = "";
            queue_updated ();
            play_index (0);
        }

        public bool open_uri (string raw_uri) {
            var track = track_from_uri (raw_uri);
            if (track == null) return false;
            play_now_top (track);
            return true;
        }

        public bool open_files (File[] files) {
            var tracks = new GenericArray<TrackItem> ();
            foreach (var f in files) {
                var uri = f.get_uri ();
                var track = track_from_uri (uri);
                if (track != null) tracks.add (track);
            }
            if (tracks.length == 0) return false;
            if (tracks.length == 1) {
                play_now_top (tracks[0]);
            } else {
                play_list (tracks, 0);
            }
            return true;
        }

        private static TrackItem? track_from_uri (string raw_uri) {
            var trimmed = raw_uri.strip ();
            if (trimmed.length == 0) return null;

            if (trimmed.has_prefix ("http://") || trimmed.has_prefix ("https://")) {
                var item = new TrackItem ();
                item.kind = "radio";
                item.key = @"uri:$trimmed";
                var base_name = Path.get_basename (trimmed);
                int q = base_name.index_of_char ('?');
                if (q > 0) base_name = base_name.substring (0, q);
                item.title = base_name.length > 0 ? base_name : trimmed;
                item.artist = tr ("外部音频流", "External Stream");
                item.category = tr ("外部流", "External");
                item.url = trimmed;
                item.direct_url = trimmed;
                item.vip_playable = true;
                return item;
            }

            string path = trimmed;
            if (trimmed.has_prefix ("file://")) {
                try {
                    path = Filename.from_uri (trimmed);
                } catch (Error e) {
                    return null;
                }
            }
            if (!FileUtils.test (path, FileTest.IS_REGULAR)) return null;

            var base_name = Filename.display_name (Path.get_basename (path)).make_valid ();
            var name = base_name;
            int dot = name.last_index_of_char ('.');
            if (dot > 0) name = name.substring (0, dot);

            var item = new TrackItem ();
            item.kind = "library";
            item.key = @"local-uri:$path";
            item.title = name.length > 0 ? name : base_name;
            item.artist = Filename.display_name (Path.get_basename (Path.get_dirname (path))).make_valid ();
            item.dir = item.artist;
            item.url = path;
            item.vip_playable = true;
            return item;
        }

        public void play_insert_next (TrackItem track) {
            if (user_store.queue.length == 0) {
                var single = new GenericArray<TrackItem> ();
                single.add (track.copy ());
                play_list (single, 0);
                return;
            }
            save_current_progress (true);
            var key = track.canonical_key ();
            var cur = current_track ();
            if (cur != null && cur.canonical_key () == key) {
                if (!is_playing && !is_buffering) play ();
                return;
            }
            for (int i = (int) user_store.queue.length - 1; i >= 0; i--) {
                if (user_store.queue[i].canonical_key () == key) {
                    user_store.queue.remove_index (i);
                    if (i < user_store.queue_index) user_store.queue_index--;
                }
            }
            int insert_at = (user_store.queue_index + 1).clamp (0, (int) user_store.queue.length);
            active_queue_title = "";
            user_store.queue.insert (insert_at, track.copy ());
            user_store.queue_index = insert_at;
            user_store.queue_time = 0.0;
            queue_updated ();
            play_index (insert_at);
        }

        public void enqueue_next (TrackItem track) {
            var key = track.canonical_key ();
            if (user_store.queue.length == 0) {
                active_queue_title = "";
                user_store.queue.add (track.copy ());
                user_store.queue_index = 0;
                user_store.save_queue ();
                queue_updated ();
                track_changed ();
                toast_requested (tr (@"已加入队列：$(track.title)", @"Added to queue: $(track.title)"), false);
                return;
            }
            var cur = current_track ();
            if (cur != null && cur.canonical_key () == key) {
                toast_requested (tr (@"当前正在播放：$(track.title)", @"Now playing: $(track.title)"), false);
                return;
            }
            active_queue_title = "";
            for (int i = (int) user_store.queue.length - 1; i >= 0; i--) {
                if (user_store.queue[i].canonical_key () == key) {
                    user_store.queue.remove_index (i);
                    if (i < user_store.queue_index) user_store.queue_index--;
                }
            }
            int insert_at = (user_store.queue_index + 1).clamp (0, (int) user_store.queue.length);
            user_store.queue.insert (insert_at, track.copy ());
            user_store.save_queue ();
            queue_updated ();
            toast_requested (tr (@"下一首播放：$(track.title)", @"Playing next: $(track.title)"), false);
        }


        public void remove_from_queue (int idx) {
            if (idx < 0 || idx >= user_store.queue.length) return;
            active_queue_title = "";
            var removed = user_store.queue[idx];
            if (active_playlist_key.has_prefix ("local:") && removed != null) {
                user_store.remove_from_playlist (active_playlist_key.substring (6), removed.canonical_key ());
                personal_updated ();
            }
            user_store.queue.remove_index (idx);
            if (user_store.queue.length == 0) {
                clear_queue ();
                return;
            }
            if (idx < user_store.queue_index) {
                user_store.queue_index--;
                user_store.save_queue ();
                queue_updated ();
            } else if (idx == user_store.queue_index) {
                int target = idx.clamp (0, (int) user_store.queue.length - 1);
                user_store.queue_index = target;
                user_store.queue_time = 0.0;
                user_store.save_queue ();
                queue_updated ();
                play_index (target);
            } else {
                user_store.save_queue ();
                queue_updated ();
            }
        }

        public void move_queue_item (int from_idx, int to_idx) {
            if (from_idx == to_idx || from_idx < 0 || to_idx < 0) return;
            if (from_idx >= user_store.queue.length || to_idx >= user_store.queue.length) return;
            var moved = user_store.queue[from_idx];
            user_store.queue.remove_index (from_idx);
            user_store.queue.insert (to_idx, moved);
            if (user_store.queue_index == from_idx) {
                user_store.queue_index = to_idx;
            } else if (from_idx < user_store.queue_index && to_idx >= user_store.queue_index) {
                user_store.queue_index--;
            } else if (from_idx > user_store.queue_index && to_idx <= user_store.queue_index) {
                user_store.queue_index++;
            }
            user_store.save_queue ();
            queue_updated ();
        }

        public void shuffle_queue () {
            if (user_store.queue.length < 2) return;
            TrackItem? cur = null;
            if (user_store.queue_index >= 0 && user_store.queue_index < user_store.queue.length) {
                cur = user_store.queue[user_store.queue_index];
                user_store.queue.remove_index (user_store.queue_index);
            }
            for (int i = (int) user_store.queue.length - 1; i > 0; i--) {
                int j = Random.int_range (0, i + 1);
                var tmp = user_store.queue[i];
                user_store.queue[i] = user_store.queue[j];
                user_store.queue[j] = tmp;
            }
            if (cur != null) {
                user_store.queue.insert (0, cur);
                user_store.queue_index = 0;
            }
            queue_sort_mode = "";
            user_store.save_queue ();
            queue_updated ();
            toast_requested (tr ("已随机打乱待播队列", "Queue shuffled"), false);
        }

        public void sort_queue (string mode) {
            var m = UserStore.normalize_sort (mode);
            if (m == "" || user_store.queue.length < 2) return;
            TrackItem? cur = (user_store.queue_index >= 0 && user_store.queue_index < user_store.queue.length) ? user_store.queue[user_store.queue_index] : null;
            user_store.queue = UserStore.sort_tracks (user_store.queue, m);
            if (cur != null) {
                for (int i = 0; i < user_store.queue.length; i++) {
                    if (user_store.queue[i] == cur) { user_store.queue_index = i; break; }
                }
            }
            queue_sort_mode = m;
            active_playlist_key = "";
            active_queue_title = "";
            user_store.save_queue ();
            queue_updated ();
        }

        public void clear_queue () {
            save_current_progress (true);
            play_seq++;
            wants_play = false;
            reset_pipeline ();

            user_store.queue = new GenericArray<TrackItem> ();
            user_store.queue_index = -1;
            user_store.queue_time = 0.0;
            user_store.save_queue ();

            active_track_key = "";
            active_playlist_key = "";
            active_queue_title = "";
            queue_sort_mode = "";
            is_playing = false;
            is_buffering = false;
            position = 0.0;
            duration = 0.0;
            pending_resume = 0.0;
            active_cover = "";
            lyrics = new GenericArray<LyricLine> ();
            active_lyric_idx = -1;

            queue_updated ();
            track_changed ();
            lyrics_updated ();
            progress_updated (0.0, 0.0);
            playback_state_changed ();
        }

        public void play_index (int idx) {
            ensure_gstreamer ();
            waiting_network_resume = false;
            if (idx < 0 || idx >= user_store.queue.length) return;
            save_current_progress (true);
            double resume_from_queue = user_store.queue_index == idx ? user_store.queue_time : 0.0;

            user_store.queue_index = idx;
            user_store.queue_time = 0.0;
            user_store.save_queue ();
            var track = user_store.queue[idx].copy ();

            play_seq++;
            uint seq = play_seq;
            wants_play = true;
            is_playing = false;
            is_buffering = true;
            position = 0.0;
            duration = 0.0;
            active_track_key = track.canonical_key ();
            retry_stage = 0;
            used_quality_fallback = false;
            lyrics = new GenericArray<LyricLine> ();
            active_lyric_idx = -1;
            active_cover = track.pic;

            // 播客/长音频断点续播（已播完曲目归零不续播）
            pending_resume = 0.0;
            if (track.kind != "radio") {
                var saved = user_store.progress.lookup (active_track_key);
                bool finished = saved != null && saved.played;
                if (saved != null && !finished && saved.position > 3.0) {
                    pending_resume = saved.position;
                } else if (!finished && resume_from_queue > 3.0) {
                    pending_resume = resume_from_queue;
                }
            }

            reset_pipeline ();

            track_changed ();
            lyrics_updated ();
            progress_updated (0.0, 0.0);
            playback_state_changed ();

            arm_stall_timer (seq);
            var quality = config.audio_quality;
            var use_proxy = user_store.force_proxy;
            var next_track = peek_next_online_track (idx);
            new Thread<void> ("muziko-resolve", () => {
                string? uri = null;
                HashTable<string, string>? headers = null;
                string? err_msg = null;
                try {
                    uri = client.resolve_playback_uri (track, quality, out headers, false, use_proxy, next_track);
                } catch (ServiceError e) {
                    err_msg = e.message;
                }
                Idle.add (() => {
                    if (seq != play_seq || !wants_play) return Source.REMOVE;
                    if (uri != null && uri.length > 0) {
                        start_playbin_uri (seq, uri, headers);
                    } else {
                        handle_playback_failure (seq, err_msg ?? tr ("未获取到播放地址", "Failed to resolve playback URL"));
                    }
                    return Source.REMOVE;
                });

                // 后台并发补全封面（独立线程，不阻塞歌词加载）
                if (track.pic.length == 0 && track.kind != "radio" && track.kind != "podcast") {
                    new Thread<void> ("muziko-pic", () => {
                        try {
                            var pic = client.fetch_pic (track);
                            if (pic.length > 0) {
                                Idle.add (() => {
                                    if (seq == play_seq) {
                                        active_cover = pic;
                                        var cur = current_track ();
                                        if (cur != null && cur.pic != pic) {
                                            cur.pic = pic;
                                            user_store.save_queue ();
                                            queue_updated ();
                                        }
                                        track_changed ();
                                    }
                                    return Source.REMOVE;
                                });
                            }
                        } catch (ServiceError e) {}
                    });
                }

                // 后台加载同步歌词
                if (track.kind != "radio" && track.kind != "podcast") {
                    try {
                        var parsed = client.fetch_lyric_lines (track);
                        Idle.add (() => {
                            if (seq == play_seq) {
                                lyrics = parsed;
                                active_lyric_idx = -1;
                                lyrics_updated ();
                            }
                            return Source.REMOVE;
                        });
                    } catch (ServiceError e) {}
                }
            });
        }

        private TrackItem? peek_next_online_track (int idx) {
            int qlen = (int) user_store.queue.length;
            if (qlen < 2 || config.play_mode == PlayMode.SINGLE || config.play_mode == PlayMode.SHUFFLE) return null;
            int nidx = idx + 1 < qlen ? idx + 1 : (config.play_mode == PlayMode.LIST ? 0 : -1);
            if (nidx < 0 || nidx >= qlen) return null;
            var nt = user_store.queue[nidx];
            return (nt.kind == "online" && nt.source.length > 0 && nt.rid.length > 0) ? nt.copy () : null;
        }

        private void start_playbin_uri (uint seq, string uri, HashTable<string, string>? headers = null) {
            ensure_gstreamer ();
            if (playbin == null || seq != play_seq || !wants_play || current_track () == null) return;

            reset_pipeline ();
            active_bus_gen = seq;
            active_uri = uri;
            is_proxied = uri.contains ("/net/");
            headers_mu.lock ();
            active_headers = headers;
            headers_mu.unlock ();
            is_playing = false;
            is_buffering = true;

            playbin.set ("uri", uri);
            playbin.set ("volume", user_store.muted ? 0.0 : user_store.volume);
            playbin.set ("mute", user_store.muted);

            var ret = playbin.set_state (Gst.State.PLAYING);
            if (ret == Gst.StateChangeReturn.FAILURE) {
                handle_playback_failure (seq, tr ("媒体管线启动失败", "Failed to start media pipeline"));
                return;
            }
            arm_stall_timer (seq);
            playback_state_changed ();
        }

        public void play () {
            if (current_track () == null) {
                if (user_store.queue.length > 0) play_index (0);
                return;
            }
            ensure_gstreamer ();
            if (playbin == null) return;
            wants_play = true;
            if (active_uri.length == 0 || active_bus_gen != play_seq) {
                play_index (user_store.queue_index);
                return;
            }
            var ret = playbin.set_state (Gst.State.PLAYING);
            if (ret == Gst.StateChangeReturn.FAILURE) {
                handle_playback_failure (active_bus_gen, tr ("恢复播放失败", "Failed to resume playback"));
                return;
            }
            playback_state_changed ();
        }

        public void pause () {
            waiting_network_resume = false;
            wants_play = false;
            is_playing = false;
            is_buffering = false;
            paused_for_buffering = false;
            clear_stall_timer ();

            if (!has_started_playback) {
                // 尚未真正起播时暂停：递增代际以废止在途取链与回退
                play_seq++;
                reset_pipeline ();
            } else {
                save_current_progress (true);
                if (playbin != null) {
                    playbin.set_state (Gst.State.PAUSED);
                }
            }
            playback_state_changed ();
        }

        public void toggle_play () {
            if (is_playing || (wants_play && is_buffering)) pause ();
            else play ();
        }

        public void stop () {
            save_current_progress (true);
            play_seq++;
            wants_play = false;
            reset_pipeline ();
            is_playing = false;
            is_buffering = false;
            position = 0.0;
            duration = 0.0;
            if (user_store.queue_time != 0.0) {
                user_store.queue_time = 0.0;
                user_store.save_queue ();
            }
            progress_updated (0.0, 0.0);
            playback_state_changed ();
        }

        public void play_previous () {
            if (user_store.queue.length == 0) return;
            var ct = current_track ();
            if (ct != null && ct.kind != "radio" && position > 5.0) { seek (0.0); return; }
            int len = (int) user_store.queue.length;
            int cur = user_store.queue_index.clamp (0, len - 1);
            if (config.play_mode == PlayMode.SHUFFLE && len > 1) {
                int r = cur;
                while (r == cur) r = Random.int_range (0, len);
                play_index (r);
                return;
            }
            play_index ((cur + len - 1) % len);
        }

        public void play_next (bool auto_ended = false) {
            if (user_store.queue.length == 0) return;
            int len = (int) user_store.queue.length;
            int cur = user_store.queue_index.clamp (0, len - 1);
            if (auto_ended && config.play_mode == PlayMode.SINGLE) {
                seek (0.0);
                play ();
                return;
            }
            if (config.play_mode == PlayMode.SHUFFLE && len > 1) {
                int r = cur;
                while (r == cur) r = Random.int_range (0, len);
                play_index (r);
                return;
            }
            if (auto_ended && config.play_mode == PlayMode.ORDER) {
                if (cur + 1 < len) play_index (cur + 1);
                else stop ();
                return;
            }
            play_index ((cur + 1) % len);
        }

        public void seek (double sec) {
            if (playbin == null || active_bus_gen == 0 || active_bus_gen != play_seq) return;
            var cur = current_track ();
            if (cur == null || cur.kind == "radio") return;
            double clamped = sec < 0.0 ? 0.0 : sec;
            if (duration > 0.0 && clamped > duration) clamped = duration;
            int64 ns = (int64) (clamped * Gst.SECOND);
            if (!playbin.seek (
                current_speed (),
                Gst.Format.TIME,
                Gst.SeekFlags.FLUSH | Gst.SeekFlags.ACCURATE,
                Gst.SeekType.SET, ns,
                Gst.SeekType.NONE, -1
            )) return;
            pending_resume = 0.0;
            position = clamped;
            progress_updated (position, duration);
            seeked (position);
        }

        public void set_play_mode (PlayMode mode) {
            if (config.play_mode == mode) return;
            config.play_mode = mode;
            ConfigStore.save (config);
            playback_state_changed ();
        }

        public PlayMode cycle_play_mode () {
            config.play_mode = config.play_mode.next ();
            ConfigStore.save (config);
            playback_state_changed ();
            toast_requested (config.play_mode.label (), false);
            return config.play_mode;
        }

        public void set_speed (double spd) {
            var cur = current_track ();
            if (cur != null && cur.kind == "radio") return;
            speed_idx = AppConfig.speed_index (spd);
            double resolved = current_speed ();
            config.playback_rate = resolved;
            ConfigStore.save (config);
            apply_speed_now ();
            playback_state_changed ();
        }

        public double cycle_speed () {
            var cur = current_track ();
            if (cur != null && cur.kind == "radio") return 1.0;
            speed_idx = (speed_idx + 1) % AppConfig.SPEED_STEPS.length;
            double spd = current_speed ();
            config.playback_rate = spd;
            ConfigStore.save (config);
            apply_speed_now ();
            playback_state_changed ();
            toast_requested (tr (@"倍速 $(format_speed (spd))", @"Speed $(format_speed (spd))"), false);
            return spd;
        }

        public static string format_speed (double spd) {
            if (Math.fabs (spd - Math.round (spd)) < 0.01) return "%.1fx".printf (spd);
            if (Math.fabs (spd * 10.0 - Math.round (spd * 10.0)) < 0.01) return "%.1fx".printf (spd);
            return "%.2fx".printf (spd);
        }

        private void apply_speed_now () {
            if (playbin == null || !has_started_playback) return;
            var cur = current_track ();
            if (cur == null || cur.kind == "radio") return;
            int64 cur_ns = 0;
            if (playbin.query_position (Gst.Format.TIME, out cur_ns)) {
                playbin.seek (
                    current_speed (),
                    Gst.Format.TIME,
                    Gst.SeekFlags.FLUSH | Gst.SeekFlags.ACCURATE,
                    Gst.SeekType.SET, cur_ns,
                    Gst.SeekType.NONE, -1
                );
            }
        }

        public void set_quality (AudioQuality q) {
            config.audio_quality = q;
            ConfigStore.save (config);
            track_changed ();
            toast_requested (tr (@"音质已切换：$(q.label ())", @"Quality: $(q.label ())"), false);
        }

        public void reload_settings () {
            speed_idx = AppConfig.speed_index (config.playback_rate);
            last_non_zero_vol = user_store.volume > 0.01 ? user_store.volume : 0.85;
            if (playbin != null) {
                playbin.set ("volume", user_store.muted ? 0.0 : user_store.volume);
                playbin.set ("mute", user_store.muted);
            }
            apply_speed_now ();
            volume_updated ();
            playback_state_changed ();
        }

        public void set_volume (double vol) {
            double clamped = vol.clamp (0.0, 1.0);
            user_store.volume = clamped;
            user_store.muted = clamped <= 0.001;
            if (clamped > 0.001) last_non_zero_vol = clamped;
            if (volume_save_timer_id > 0) Source.remove (volume_save_timer_id);
            volume_save_timer_id = Timeout.add (350, () => {
                volume_save_timer_id = 0;
                user_store.save ();
                return Source.REMOVE;
            });
            if (playbin != null) {
                playbin.set ("volume", clamped);
                playbin.set ("mute", user_store.muted);
            }
            volume_updated ();
        }

        public void toggle_mute () {
            if (user_store.muted || user_store.volume <= 0.001) {
                user_store.muted = false;
                user_store.volume = last_non_zero_vol > 0.05 ? last_non_zero_vol : 0.85;
            } else {
                last_non_zero_vol = user_store.volume;
                user_store.muted = true;
            }
            if (volume_save_timer_id > 0) { Source.remove (volume_save_timer_id); volume_save_timer_id = 0; }
            user_store.save ();
            if (playbin != null) {
                playbin.set ("volume", user_store.muted ? 0.0 : user_store.volume);
                playbin.set ("mute", user_store.muted);
            }
            volume_updated ();
        }

        public void cycle_sleep_timer () {
            int cur_idx = 0;
            for (int i = 0; i < SLEEP_STEPS.length; i++) {
                if (SLEEP_STEPS[i] == sleep_minutes) {
                    cur_idx = i;
                    break;
                }
            }
            sleep_minutes = SLEEP_STEPS[(cur_idx + 1) % SLEEP_STEPS.length];
            if (sleep_timer_id > 0) {
                Source.remove (sleep_timer_id);
                sleep_timer_id = 0;
            }
            if (sleep_minutes > 0) {
                sleep_end_unix = new DateTime.now_utc ().to_unix () + sleep_minutes * 60;
                toast_requested (tr (@"$sleep_minutes 分钟后自动暂停", @"Pause in $sleep_minutes min"), false);
                sleep_timer_id = Timeout.add_seconds (1, () => {
                    if (sleep_remaining_secs () <= 0) {
                        sleep_minutes = 0;
                        sleep_end_unix = 0;
                        sleep_timer_id = 0;
                        pause ();
                        toast_requested (tr ("睡眠定时已到，已自动暂停", "Sleep timer ended, playback paused"), false);
                        sleep_updated ();
                        return Source.REMOVE;
                    }
                    sleep_updated ();
                    return Source.CONTINUE;
                });
            } else {
                sleep_end_unix = 0;
                toast_requested (tr ("已关闭睡眠定时", "Sleep timer off"), false);
            }
            sleep_updated ();
        }

        public bool can_favorite (TrackItem track) {
            return true;
        }

        public bool is_track_favorite (TrackItem track) {
            if (track.kind == "radio") return user_store.is_radio_subscribed (track.canonical_key (), track.url);
            return user_store.is_favorite (track.canonical_key ());
        }

        public bool toggle_favorite (TrackItem track) {
            bool added = track.kind == "radio"
                ? user_store.toggle_radio_sub (track)
                : user_store.toggle_favorite (track);
            personal_updated ();
            string label = track.kind == "radio" ? tr ("电台", " station") : "";
            toast_requested (added ? tr (@"已收藏$label：$(track.title)", @"Favorited$label: $(track.title)") : tr (@"已取消收藏$label", @"Removed$label from favorites"), false);
            return added;
        }

        public void save_current_progress (bool force) {
            if (!has_started_playback) return;
            var cur = current_track ();
            if (cur == null || cur.kind == "radio" || position < 0.0) return;
            if (active_track_key.length == 0 || cur.canonical_key () != active_track_key) return;
            var now = new DateTime.now_utc ().to_unix ();
            if (!force && now - last_progress_save < 8) return;
            last_progress_save = now;
            user_store.queue_time = position;
            if (position >= 3.0 && (cur.kind == "podcast" || duration >= 600.0)) {
                user_store.save_progress (active_track_key, position, duration);
            }
            if (force) user_store.save_queue ();
        }

        private void mark_playback_started (uint gen) {
            if (!wants_play) {
                if (playbin != null) playbin.set_state (Gst.State.PAUSED);
                is_playing = false;
                is_buffering = false;
                playback_state_changed ();
                return;
            }
            clear_stall_timer ();
            bool first_start = !has_started_playback;
            is_playing = true;
            is_buffering = false;
            has_started_playback = true;
            consec_errors = 0;
            if (first_start && Math.fabs (current_speed () - 1.0) > 0.01) {
                apply_speed_now ();
            }
            if (recorded_history_gen != gen) {
                recorded_history_gen = gen;
                var cur = current_track ();
                if (cur != null) {
                    user_store.record_history (cur);
                    personal_updated ();
                }
            }
            playback_state_changed ();
        }

        private bool on_progress_tick () {
            if (playbin == null || active_bus_gen == 0 || active_bus_gen != play_seq) {
                return Source.CONTINUE;
            }
            if (wants_play && !has_started_playback && !paused_for_buffering) {
                Gst.State cur_s, pend_s;
                var sret = playbin.get_state (out cur_s, out pend_s, 0);
                if (sret != Gst.StateChangeReturn.FAILURE && cur_s == Gst.State.PLAYING) {
                    mark_playback_started (active_bus_gen);
                }
            }
            if (!is_playing || !has_started_playback) {
                return Source.CONTINUE;
            }
            int64 pos_ns = 0;
            int64 dur_ns = 0;
            if (playbin.query_position (Gst.Format.TIME, out pos_ns)) {
                position = (double) pos_ns / (double) Gst.SECOND;
            }
            if (playbin.query_duration (Gst.Format.TIME, out dur_ns) && dur_ns > 0) {
                duration = (double) dur_ns / (double) Gst.SECOND;
            }

            // 播客断点续播触发
            if (pending_resume > 3.0 && position > 3.0) pending_resume = 0.0;
            if (pending_resume > 3.0 && duration > 0.0) {
                if (pending_resume < duration - 2.0) seek (pending_resume);
                else pending_resume = 0.0;
            }

            // 同步歌词高亮索引
            if (lyrics.length > 0) {
                int new_idx = -1;
                for (int i = 0; i < lyrics.length; i++) {
                    if (lyrics[i].time_sec <= position + 0.25) new_idx = i;
                    else break;
                }
                if (new_idx != active_lyric_idx) {
                    active_lyric_idx = new_idx;
                    lyrics_updated ();
                }
            }

            save_current_progress (false);
            progress_updated (position, duration);
            return Source.CONTINUE;
        }

        private bool on_bus_message (Gst.Bus bus, Gst.Message msg) {
            if (playbin == null || active_bus_gen == 0 || active_bus_gen != play_seq || current_track () == null) {
                return true;
            }

            uint gen = active_bus_gen;
            switch (msg.type) {
                case Gst.MessageType.BUFFERING:
                    var cur_t = current_track ();
                    if (cur_t != null && cur_t.kind == "library") break;
                    int percent = 100;
                    msg.parse_buffering (out percent);
                    bool now_buf = percent < 100;
                    bool is_live_stream = cur_t != null && cur_t.kind == "radio";
                    if (!is_live_stream && playbin != null) {
                        if (now_buf && wants_play && !paused_for_buffering) {
                            paused_for_buffering = true;
                            playbin.set_state (Gst.State.PAUSED);
                        } else if (!now_buf && paused_for_buffering) {
                            paused_for_buffering = false;
                            if (wants_play) playbin.set_state (Gst.State.PLAYING);
                        }
                    }
                    if (now_buf && wants_play) {
                        arm_stall_timer (gen);
                    } else {
                        clear_stall_timer ();
                    }
                    if (now_buf != is_buffering) {
                        is_buffering = now_buf;
                        playback_state_changed ();
                    }
                    break;
                case Gst.MessageType.STATE_CHANGED:
                    if (msg.src == playbin) {
                        Gst.State old_s, new_s, pending_s;
                        msg.parse_state_changed (out old_s, out new_s, out pending_s);
                        if (new_s == Gst.State.PLAYING) {
                            mark_playback_started (gen);
                        } else if (new_s == Gst.State.PAUSED || new_s == Gst.State.READY || new_s == Gst.State.NULL) {
                            if (is_playing) {
                                is_playing = false;
                                playback_state_changed ();
                            }
                        }
                    }
                    break;
                case Gst.MessageType.EOS:
                    if (!wants_play || !has_started_playback) break;
                    clear_stall_timer ();
                    var eos_t = current_track ();
                    if (eos_t != null && (eos_t.kind == "radio" || (duration > 20.0 && position > 1.0 && position < duration - 10.0 && position < duration * 0.95))) {
                        handle_playback_failure (gen, eos_t.kind == "radio" ? tr ("直播流中断", "Live stream interrupted") : tr ("音频流提前中断", "Stream ended prematurely"));
                        break;
                    }
                    save_current_progress (true);
                    position = 0.0;
                    user_store.queue_time = 0.0;
                    play_next (true);
                    break;
                case Gst.MessageType.ERROR:
                    Error err;
                    string dbg;
                    msg.parse_error (out err, out dbg);
                    handle_playback_failure (gen, err.message);
                    break;
                default:
                    break;
            }
            return true;
        }

        private void handle_playback_failure (uint seq, string err_msg) {
            if (seq != play_seq || !wants_play) return;
            var track = current_track ();
            if (track == null) return;
            if (track.kind != "radio" && position > 3.0 && pending_resume <= 0.0) {
                pending_resume = position;
            }

            // 断网时先保存进度再重置管线（reset_pipeline 会清零 has_started_playback）
            if (track.kind != "library" && !NetworkMonitor.get_default ().network_available) {
                save_current_progress (true);
                reset_pipeline ();
                is_playing = false;
                waiting_network_resume = true;
                is_buffering = false;
                playback_state_changed ();
                toast_requested (tr ("网络已断开，恢复后自动续播", "Network offline — will resume when back online"), true);
                return;
            }

            reset_pipeline ();
            is_playing = false;

            // 两级回退：在线曲目先刷新直链（stage 1），非本地曲目再切代理重试（stage 2）
            if (track.kind != "library") {
                if (retry_stage == 0 && track.kind == "online") {
                    retry_stage = 1;
                    toast_requested (tr ("直连失败，正在刷新播放地址…", "Direct stream failed, refreshing URL…"), false);
                    dispatch_retry (track, config.audio_quality, true, user_store.force_proxy, tr ("刷新直链失败", "Failed to refresh URL"));
                    return;
                }
                if (retry_stage < 2 && !user_store.force_proxy) {
                    retry_stage = 2;
                    var q = (track.kind == "online" && config.audio_quality == AudioQuality.LOSSLESS) ? AudioQuality.HIGH : config.audio_quality;
                    toast_requested (q != config.audio_quality ? tr ("直连失败，正在切换代理并临时降为高品…", "Direct failed, falling back to proxy (High)…") : tr ("直连失败，正在切换代理回退…", "Direct stream failed, falling back to proxy…"), false);
                    dispatch_retry (track, q, true, true, tr ("代理回退失败", "Proxy fallback failed"));
                    return;
                }
            }

            if (!used_quality_fallback && track.kind == "online" && config.audio_quality != AudioQuality.STANDARD) {
                used_quality_fallback = true;
                toast_requested (tr ("当前音质暂不可播，正在降为标准音质重试…", "Current quality unavailable, retrying in Standard…"), false);
                dispatch_retry (track, AudioQuality.STANDARD, true, true, tr ("标准音质回退失败", "Standard quality fallback failed"));
                return;
            }

            finalize_error (seq, err_msg);
        }

        private void dispatch_retry (TrackItem track, AudioQuality q, bool fresh, bool proxy, string fail_msg) {
            uint seq = ++play_seq;
            is_buffering = true;
            playback_state_changed ();
            arm_stall_timer (seq);
            var cp = track.copy ();
            new Thread<void> ("muziko-retry", () => {
                string? uri = null;
                HashTable<string, string>? headers = null;
                try { uri = client.resolve_playback_uri (cp, q, out headers, fresh, proxy); } catch (ServiceError e) {}
                Idle.add (() => {
                    if (seq != play_seq || !wants_play) return Source.REMOVE;
                    if (uri != null && uri.length > 0) start_playbin_uri (seq, uri, headers);
                    else handle_playback_failure (seq, fail_msg);
                    return Source.REMOVE;
                });
            });
        }

        private void finalize_error (uint seq, string err_msg) {
            if (seq != play_seq) return;
            reset_pipeline ();
            wants_play = false;
            is_playing = false;
            is_buffering = false;
            consec_errors++;
            playback_state_changed ();

            var cur = current_track ();
            int len = (int) user_store.queue.length;
            int index = user_store.queue_index;
            int target = -1;
            if (cur != null && cur.kind != "radio" && len > 1 && consec_errors < 3 && config.play_mode != PlayMode.SINGLE) {
                if (config.play_mode == PlayMode.SHUFFLE && cur.kind != "podcast") {
                    target = (index + Random.int_range (1, len)) % len;
                } else if (config.play_mode == PlayMode.SHUFFLE) {
                    int count = 0;
                    for (int i = 0; i < len; i++) {
                        if (i == index || user_store.queue[i].kind != "podcast") continue;
                        if (Random.int_range (0, ++count) == 0) target = i;
                    }
                } else {
                    int next = (index + 1) % len;
                    if ((next != 0 || config.play_mode != PlayMode.ORDER) &&
                        (cur.kind != "podcast" || user_store.queue[next].kind == "podcast")) target = next;
                }
            }
            if (target >= 0) {
                toast_requested (tr (@"播放失败（$err_msg），已自动切换下一首", @"Playback failed ($err_msg), skipped to next"), true);
                play_index (target);
            } else {
                consec_errors = 0;
                toast_requested (tr (@"当前音频暂时无法播放：$err_msg", @"Unable to play: $err_msg"), true);
            }
        }
    }
}

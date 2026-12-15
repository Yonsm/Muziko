namespace Muziko {

    /**
     * Linux 个人数据薄内存镜像：
     * 读走内存镜像（0 FFI），写与导入导出统一委派 Go store（store_*）。
     */
    public class UserStore : Object {
        public const int MAX_FAVORITES = 500;
        public const int MAX_HISTORY = 100;
        public const int MAX_PLAYLISTS = 50;
        public const int MAX_PLAYLIST_ITEMS = 500;
        public const int MAX_PROGRESS = 200;
        public const int MAX_SEARCH_HIST = 8;
        public const int MAX_QUEUE = 500;

        public GenericArray<TrackItem> favorites { get; set; default = new GenericArray<TrackItem> (); }
        public GenericArray<TrackItem> history { get; set; default = new GenericArray<TrackItem> (); }
        public GenericArray<PlaylistInfo> playlists { get; set; default = new GenericArray<PlaylistInfo> (); }
        public HashTable<string, ProgressEntry> progress { get; set; default = new HashTable<string, ProgressEntry> (str_hash, str_equal); }
        public GenericArray<string> search_hist { get; set; default = new GenericArray<string> (); }
        public GenericArray<string> podcast_hist { get; set; default = new GenericArray<string> (); }
        public GenericArray<string> radio_hist { get; set; default = new GenericArray<string> (); }
        public string online_source { get; set; default = ""; }
        public string podcast_source { get; set; default = ""; }
        public string radio_source { get; set; default = ""; }
        public string podcast_country { get; set; default = "cn"; }
        public string radio_country { get; set; default = ""; }
        public GenericArray<PodcastFeed> podcast_subs { get; set; default = new GenericArray<PodcastFeed> (); }
        public GenericArray<TrackItem> podcast_fav_episodes { get; set; default = new GenericArray<TrackItem> (); }

        public GenericArray<TrackItem> radio_subs { get; set; default = new GenericArray<TrackItem> (); }
        public GenericArray<TrackItem> queue { get; set; default = new GenericArray<TrackItem> (); }
        public int queue_index { get; set; default = -1; }
        public double queue_time { get; set; default = 0.0; }
        public string theme { get; set; default = "auto"; }
        public double volume { get; set; default = 0.85; }
        public bool muted { get; set; default = false; }
        public string active_tab { get; set; default = "online"; }
        public string mine_tab { get; set; default = "fav"; }
        public string sort { get; set; default = ""; }
        public bool force_proxy { get; set; default = false; }
        public string ignored_update_version { get; set; default = ""; }
        public bool auto_check_update { get; set; default = true; }

        ~UserStore () {
            flush_save ();
        }

        public static UserStore load () {
            var store = new UserStore ();
            store.reload_from_core ();
            return store;
        }

        public void reload_from_core () {
            try {
                var res = EmbeddedService.shared ().invoke ("store_get");
                if (res != null) apply_root (res);
            } catch (ServiceError e) {}
        }

        public void save () {
            var kv = new Json.Object ();
            kv.set_string_member ("theme", normalize_theme (theme));
            kv.set_double_member ("volume", volume.clamp (0.0, 1.0));
            kv.set_boolean_member ("muted", muted);
            kv.set_string_member ("tab", normalize_tab (active_tab));
            kv.set_string_member ("mine_tab", normalize_mine_tab (mine_tab));
            kv.set_string_member ("sort", normalize_sort (sort));
            kv.set_string_member ("online_source", online_source);
            kv.set_string_member ("podcast_source", podcast_source);
            kv.set_string_member ("radio_source", radio_source);
            kv.set_string_member ("podcast_country", podcast_country.down () == "" ? "cn" : podcast_country.down ());
            kv.set_string_member ("radio_country", radio_country.up ());
            if (force_proxy) kv.set_string_member ("proxy", "1");
            else kv.set_null_member ("proxy");
            kv.set_boolean_member ("autoCheckUpdate", auto_check_update);
            var ignored_ver = ignored_update_version.strip ();
            if (ignored_ver.length > 0) kv.set_string_member ("ignoredUpdateVersion", ignored_ver);
            else kv.set_null_member ("ignoredUpdateVersion");
            try { EmbeddedService.shared ().invoke ("store_set", kv); } catch (ServiceError e) {}
        }

        public bool is_update_version_ignored (string version) {
            var target = UpdateInfo.normalize_version (version);
            var ignored = UpdateInfo.normalize_version (ignored_update_version);
            return target.length > 0 && ignored.length > 0 && target == ignored;
        }

        public void set_ignored_update_version (string version) {
            ignored_update_version = UpdateInfo.normalize_version (version);
            save ();
        }

        public void set_auto_check_update (bool enabled) {
            auto_check_update = enabled;
            save ();
        }

        public void save_queue () {
            var qargs = new Json.Object ();
            qargs.set_string_member ("action", "save_queue");
            qargs.set_array_member ("queue", write_track_array (queue, MAX_QUEUE, true));
            qargs.set_int_member ("index", queue_index);
            qargs.set_double_member ("time", queue_time);
            try { EmbeddedService.shared ().invoke ("store_mutate", qargs); } catch (ServiceError e) {}
        }

        public void flush_save () {
            try { EmbeddedService.shared ().invoke ("store_flush"); } catch (ServiceError e) {}
        }

        public bool is_favorite (string key) {
            for (int i = 0; i < favorites.length; i++) if (favorites[i].canonical_key () == key) return true;
            for (int i = 0; i < podcast_fav_episodes.length; i++) if (podcast_fav_episodes[i].canonical_key () == key) return true;
            return false;
        }

        public bool toggle_favorite (TrackItem track) {
            var args = new Json.Object ();
            args.set_string_member ("action", "toggle_fav");
            args.set_object_member ("item", track.to_json_object (true));
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                apply_playlists_from (res);
                return json_bool (res, "added");
            } catch (ServiceError e) {
                return false;
            }
        }

        public void record_history (TrackItem track) {
            var args = new Json.Object ();
            args.set_string_member ("action", "record_hist");
            args.set_object_member ("item", track.to_json_object (true));
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                history = read_track_array (res, "history", MAX_HISTORY);
            } catch (ServiceError e) {}
        }

        public void clear_history () {
            var args = new Json.Object ();
            args.set_null_member ("history");
            try { EmbeddedService.shared ().invoke ("store_set", args); } catch (ServiceError e) {}
            history = new GenericArray<TrackItem> ();
        }

        public void push_search_history (string kw) { search_hist = mutate_search ("search_hist", kw); }
        public void clear_search_history () { search_hist = clear_search ("search_hist"); }
        public void push_podcast_history (string kw) { podcast_hist = mutate_search ("podcast_hist", kw); }
        public void clear_podcast_history () { podcast_hist = clear_search ("podcast_hist"); }
        public void push_radio_history (string kw) { radio_hist = mutate_search ("radio_hist", kw); }
        public void clear_radio_history () { radio_hist = clear_search ("radio_hist"); }

        private GenericArray<string> mutate_search (string key, string kw) {
            var args = new Json.Object ();
            args.set_string_member ("action", "record_search");
            args.set_string_member ("key", key);
            args.set_string_member ("query", kw);
            try {
                return read_string_array (EmbeddedService.shared ().invoke ("store_mutate", args), "list", MAX_SEARCH_HIST);
            } catch (ServiceError e) { return new GenericArray<string> (); }
        }

        private GenericArray<string> clear_search (string key) {
            var args = new Json.Object ();
            args.set_string_member ("action", "clear_search");
            args.set_string_member ("key", key);
            try { EmbeddedService.shared ().invoke ("store_mutate", args); } catch (ServiceError e) {}
            return new GenericArray<string> ();
        }

        public void save_progress (string key, double position, double duration) {
            var args = new Json.Object ();
            args.set_string_member ("action", "save_progress");
            args.set_string_member ("key", key);
            args.set_double_member ("position", position);
            args.set_double_member ("duration", duration);
            try {
                progress = read_progress (EmbeddedService.shared ().invoke ("store_mutate", args), MAX_PROGRESS);
            } catch (ServiceError e) {}
        }

        public PlaylistInfo? create_playlist (string name, TrackItem? initial_track = null) {
            var trimmed = name;
            if (trimmed.length == 0) return null;
            var args = new Json.Object ();
            args.set_string_member ("action", "create_playlist");
            args.set_string_member ("name", trimmed);
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                apply_playlists_from (res);
                var po = res.get_object_member ("playlist");
                var id = json_str (po, "id");
                if (initial_track != null && id.length > 0) add_to_playlist (id, initial_track);
                for (int i = 0; i < playlists.length; i++) {
                    if (playlists[i].id == id) return playlists[i];
                }
            } catch (ServiceError e) {}
            return null;
        }

        public void delete_playlist (string id) {
            var args = new Json.Object ();
            args.set_string_member ("action", "delete_playlist");
            args.set_string_member ("id", id);
            try { apply_playlists_from (EmbeddedService.shared ().invoke ("store_mutate", args)); } catch (ServiceError e) {}
        }

        public bool rename_playlist (string id, string new_name) {
            var args = new Json.Object ();
            args.set_string_member ("action", "rename_playlist");
            args.set_string_member ("id", id);
            args.set_string_member ("name", new_name);
            try { apply_playlists_from (EmbeddedService.shared ().invoke ("store_mutate", args)); return true; } catch (ServiceError e) { return false; }
        }

        public bool move_playlist (string id, int index) {
            var args = new Json.Object ();
            args.set_string_member ("action", "move_playlist");
            args.set_string_member ("id", id);
            args.set_int_member ("index", index);
            try { apply_playlists_from (EmbeddedService.shared ().invoke ("store_mutate", args)); return true; } catch (ServiceError e) { return false; }
        }

        public bool add_to_playlist (string playlist_id, TrackItem track) {
            var arr = new GenericArray<TrackItem> ();
            arr.add (track);
            return add_tracks_to_playlist (playlist_id, arr);
        }

        public bool add_tracks_to_playlist (string playlist_id, GenericArray<TrackItem> tracks) {
            if (tracks.length == 0) return false;
            var args = new Json.Object ();
            args.set_string_member ("action", "add_to_playlist");
            args.set_string_member ("id", playlist_id);
            var arr = new Json.Array ();
            for (int i = 0; i < tracks.length; i++) arr.add_object_element (tracks[i].to_json_object (true));
            args.set_array_member ("items", arr);
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                apply_playlists_from (res);
                return json_bool (res, "added");
            } catch (ServiceError e) { return false; }
        }

        public void remove_from_playlist (string playlist_id, string track_key) {
            var args = new Json.Object ();
            args.set_string_member ("action", "remove_from_playlist");
            args.set_string_member ("id", playlist_id);
            args.set_string_member ("key", track_key);
            try { apply_playlists_from (EmbeddedService.shared ().invoke ("store_mutate", args)); } catch (ServiceError e) {}
        }

        public bool is_podcast_subscribed (string url) {
            var target = url;
            for (int i = 0; i < podcast_subs.length; i++) {
                if (podcast_subs[i].url == target) return true;
            }
            return false;
        }

        public bool toggle_podcast_sub (PodcastFeed feed) {
            var item = new Json.Object ();
            item.set_string_member ("url", feed.url);
            item.set_string_member ("title", feed.name);
            item.set_string_member ("rid", feed.id);
            item.set_string_member ("pic", feed.pic);
            item.set_string_member ("category", feed.category);
            var args = new Json.Object ();
            args.set_string_member ("action", "toggle_podcast_sub");
            args.set_object_member ("item", item);
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                apply_playlists_from (res);
                return json_bool (res, "subscribed");
            } catch (ServiceError e) { return false; }
        }

        public void add_podcast_sub (PodcastFeed feed) {
            if (!is_podcast_subscribed (feed.url)) toggle_podcast_sub (feed);
        }

        public bool is_radio_subscribed (string key, string url = "") {
            for (int i = 0; i < radio_subs.length; i++) {
                var r = radio_subs[i];
                if (r.canonical_key () == key || (url.length > 0 && r.url == url)) return true;
            }
            return false;
        }

        public bool toggle_radio_sub (TrackItem track) {
            var args = new Json.Object ();
            args.set_string_member ("action", "toggle_radio_sub");
            args.set_object_member ("item", track.to_json_object (true));
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                apply_playlists_from (res);
                return json_bool (res, "subscribed");
            } catch (ServiceError e) { return false; }
        }

        public void clear_all () {
            var args = new Json.Object ();
            args.set_string_member ("action", "clear_all");
            try {
                var res = EmbeddedService.shared ().invoke ("store_mutate", args);
                if (res.has_member ("root") && res.get_member ("root").get_node_type () == Json.NodeType.OBJECT) {
                    apply_root (res.get_object_member ("root"));
                }
            } catch (ServiceError e) {}
        }

        public static string normalize_theme (string raw) {
            var v = raw.down ();
            if (v == "porcelain" || v == "mint" || v == "mint-auto" || v == "paper" || v == "obsidian" || v == "forest") return v;
            return "auto";
        }

        public static string normalize_tab (string raw) {
            var v = raw.down ();
            if (v == "online" || v == "library" || v == "podcast" || v == "radio" || v == "mine") return v;
            return "online";
        }

        public static string normalize_mine_tab (string raw) {
            var v = raw.down ();
            if (v == "fav" || v == "localpls" || v == "podcast" || v == "radio" || v == "hist" || v.has_prefix ("cloud:")) return v;
            return "fav";
        }

        public static string normalize_sort (string raw) {
            var v = raw.down ();
            return (v == "title" || v == "title_desc" || v == "artist" || v == "artist_desc") ? v : "";
        }

        public static string sort_label (string mode) {
            if (mode == "title") return tr ("标题升序", "Title ↑");
            if (mode == "title_desc") return tr ("标题降序", "Title ↓");
            if (mode == "artist") return tr ("歌手升序", "Artist ↑");
            if (mode == "artist_desc") return tr ("歌手降序", "Artist ↓");
            return tr ("默认排序", "Default");
        }

        public static string next_sort (string cur, bool allow_default = true) {
            if (cur == "title") return "title_desc";
            if (cur == "title_desc") return "artist";
            if (cur == "artist") return "artist_desc";
            if (cur == "artist_desc") return allow_default ? "" : "title";
            return "title";
        }

        public static GenericArray<TrackItem> sort_tracks (GenericArray<TrackItem> list, string sort) {
            var s = normalize_sort (sort);
            if (s == "") return list;
            bool desc = s.has_suffix ("_desc"), by_artist = s.has_prefix ("artist");
            var res = new GenericArray<TrackItem> ();
            for (int i = 0; i < list.length; i++) res.add (list[i]);
            res.sort_with_data ((a, b) => {
                string at = a.title ?? "", bt = b.title ?? "";
                string aa = a.artist ?? "", ba = b.artist ?? "";
                var ka = (by_artist && aa.length > 0) ? aa : at;
                var kb = (by_artist && ba.length > 0) ? ba : bt;
                var c = ka.collate (kb);
                int r = c != 0 ? c : at.collate (bt);
                return desc ? -r : r;
            });
            return res;
        }

        private void apply_root (Json.Object root) {
            apply_playlists_from (root);
            history = read_track_array (root, "history", MAX_HISTORY);
            progress = read_progress (root, MAX_PROGRESS);
            search_hist = read_string_array (root, "search_hist", MAX_SEARCH_HIST);
            podcast_hist = read_string_array (root, "podcast_hist", MAX_SEARCH_HIST);
            radio_hist = read_string_array (root, "radio_hist", MAX_SEARCH_HIST);
            theme = normalize_theme (json_str (root, "theme", "auto"));
            volume = json_double (root, "volume", 0.85).clamp (0.0, 1.0);
            muted = json_bool (root, "muted", false);
            active_tab = normalize_tab (json_str (root, "tab", "online"));
            mine_tab = normalize_mine_tab (json_str (root, "mine_tab", "fav"));
            sort = normalize_sort (json_str (root, "sort", ""));
            online_source = json_str (root, "online_source", "");
            podcast_source = json_str (root, "podcast_source", "");
            radio_source = json_str (root, "radio_source", "");
            podcast_country = json_str (root, "podcast_country", "cn").down ();
            if (podcast_country == "") podcast_country = "cn";
            radio_country = json_str (root, "radio_country", "").up ();
            force_proxy = json_str (root, "proxy", "") == "1";
            ignored_update_version = UpdateInfo.normalize_version (json_str (root, "ignoredUpdateVersion", ""));
            auto_check_update = json_bool (root, "autoCheckUpdate", true);
            if (root.has_member ("queue") && root.get_member ("queue").get_node_type () == Json.NodeType.OBJECT) {
                var q = root.get_object_member ("queue");
                queue = read_track_array (q, "queue", MAX_QUEUE);
                queue_index = (int) json_int (q, "index", -1);
                queue_time = json_double (q, "time", 0.0);
            } else {
                queue = new GenericArray<TrackItem> ();
                queue_index = -1;
                queue_time = 0.0;
            }
        }

        private void apply_playlists_from (Json.Object obj) {
            var all = read_playlists (obj, MAX_PLAYLISTS);
            favorites = new GenericArray<TrackItem> ();
            podcast_subs = new GenericArray<PodcastFeed> ();
            podcast_fav_episodes = new GenericArray<TrackItem> ();
            radio_subs = new GenericArray<TrackItem> ();
            var custom = new GenericArray<PlaylistInfo> ();
            for (int i = 0; i < all.length; i++) {
                var pl = all[i];
                if (pl.id == "fav") {
                    favorites = pl.items;
                } else if (pl.id == "podcast") {
                    for (int j = 0; j < pl.items.length; j++) {
                        var it = pl.items[j];
                        if (it.url.length == 0) continue;
                        if (it.kind == "podcast") { podcast_fav_episodes.add (it); continue; }
                        var f = new PodcastFeed ();
                        f.id = it.rid.length > 0 ? it.rid : it.url;
                        f.name = it.title;
                        f.url = it.url;
                        f.pic = it.pic;
                        f.category = it.category.length > 0 ? it.category : tr ("播客", "Podcast");
                        podcast_subs.add (f);
                    }
                } else if (pl.id == "radio") {
                    radio_subs = pl.items;
                } else {
                    custom.add (pl);
                }
            }
            playlists = custom;
        }

        public static GenericArray<PlaylistInfo> read_playlists (Json.Object parent, int limit) {
            var out = new GenericArray<PlaylistInfo> ();
            if (!parent.has_member ("playlists") || parent.get_member ("playlists").get_node_type () != Json.NodeType.ARRAY) return out;
            var arr = parent.get_array_member ("playlists");
            for (uint i = 0; i < arr.get_length () && out.length < limit; i++) {
                if (arr.get_element (i).get_node_type () != Json.NodeType.OBJECT) continue;
                var o = arr.get_object_element (i);
                var pl = new PlaylistInfo ();
                pl.id = json_str (o, "id");
                pl.name = json_str (o, "name");
                pl.updated_at = json_int (o, "updatedAt");
                pl.items = read_track_array (o, "items", MAX_PLAYLIST_ITEMS);
                if (pl.id.length > 0 && pl.name.length > 0) out.add (pl);
            }
            return out;
        }

        public static HashTable<string, ProgressEntry> read_progress (Json.Object parent, int limit) {
            var out = new HashTable<string, ProgressEntry> (str_hash, str_equal);
            if (!parent.has_member ("progress") || parent.get_member ("progress").get_node_type () != Json.NodeType.OBJECT) return out;
            var obj = parent.get_object_member ("progress");
            int n = 0;
            foreach (unowned string k in obj.get_members ()) {
                if (n >= limit) break;
                if (obj.get_member (k).get_node_type () != Json.NodeType.OBJECT) continue;
                var o = obj.get_object_member (k);
                var e = new ProgressEntry ();
                e.position = json_double (o, "position", 0.0);
                e.duration = json_double (o, "duration", 0.0);
                e.played = json_bool (o, "played", false);
                e.updated_at = json_int (o, "updatedAt", 0);
                out.insert (k, e);
                n++;
            }
            return out;
        }

        public static GenericArray<string> read_string_array (Json.Object parent, string member, int limit) {
            var out = new GenericArray<string> ();
            if (!parent.has_member (member) || parent.get_member (member).get_node_type () != Json.NodeType.ARRAY) return out;
            var arr = parent.get_array_member (member);
            for (uint i = 0; i < arr.get_length () && out.length < limit; i++) {
                var s = arr.get_string_element (i);
                if (s != null && s.length > 0) out.add (s);
            }
            return out;
        }

        public static GenericArray<TrackItem> read_track_array (Json.Object parent, string member, int limit) {
            var out = new GenericArray<TrackItem> ();
            if (!parent.has_member (member) || parent.get_member (member).get_node_type () != Json.NodeType.ARRAY) return out;
            var arr = parent.get_array_member (member);
            for (uint i = 0; i < arr.get_length () && out.length < limit; i++) {
                if (arr.get_element (i).get_node_type () != Json.NodeType.OBJECT) continue;
                var item = TrackItem.from_json_object (arr.get_object_element (i));
                if (item != null) out.add (item);
            }
            return out;
        }

        public static Json.Array write_track_array (GenericArray<TrackItem> tracks, int limit, bool sanitize) {
            var arr = new Json.Array ();
            for (int i = 0; i < tracks.length && i < limit; i++) {
                arr.add_object_element (tracks[i].to_json_object (sanitize));
            }
            return arr;
        }
    }
}

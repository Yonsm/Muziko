namespace Muziko {

    private static int cached_is_zh = -1;

    private static string resolve_env_lang () {
        var muziko = Environment.get_variable ("MUZIKO_LANG");
        if (muziko != null) {
            muziko = muziko.strip ();
            if (muziko.length > 0) return muziko;
        }
        string posix = "";
        foreach (unowned string k in new string[] { "LC_ALL", "LC_MESSAGES", "LANG" }) {
            var v = Environment.get_variable (k);
            if (v == null) continue;
            v = v.strip ();
            if (v.length > 0) { posix = v; break; }
        }
        if (posix == "C" || posix == "POSIX") return posix;
        var language = Environment.get_variable ("LANGUAGE");
        if (language != null) {
            foreach (unowned string part in language.split (":")) {
                var s = part.strip ();
                if (s.length > 0) return s;
            }
        }
        return posix;
    }

    public static bool is_zh () {
        int v = AtomicInt.get (ref cached_is_zh);
        if (v < 0) {
            var lang = resolve_env_lang ().down ();
            v = (lang.length == 0 || lang.has_prefix ("zh")) ? 1 : 0;
            AtomicInt.set (ref cached_is_zh, v);
        }
        return v == 1;
    }

    public static string tr (string zh, string en) {
        return is_zh () ? zh : en;
    }

    public class MuzikoClient : Object {

        public static string default_lang () {
            return is_zh () ? "zh" : "en";
        }

        private static Json.Object invoke (string op, Json.Object? args = null) throws ServiceError {
            Json.Object? payload = args;
            if (op != "userdata_put") {
                if (payload == null) payload = new Json.Object ();
                if (!payload.has_member ("lang")) payload.set_string_member ("lang", default_lang ());
            }
            return EmbeddedService.shared ().invoke (op, payload);
        }

        public void set_remote (string url) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("url", url);
            invoke ("set_remote", args);
        }

        public ServiceSummary fetch_summary () throws ServiceError {
            return parse_summary (invoke ("health"));
        }

        public UpdateInfo check_update (bool force = false) throws ServiceError {
            var args = new Json.Object (); unowned string arch = BuildInfo.arch (), ver = BuildInfo.version ();
            var appimage = Environment.get_variable ("APPIMAGE");
            args.set_string_member ("platform", "linux"); args.set_string_member ("packageType", (appimage != null && appimage.strip ().length > 0) ? "appimage" : "deb");
            if (arch.length > 0) args.set_string_member ("arch", arch); if (ver.length > 0) args.set_string_member ("clientVersion", ver);
            if (force) args.set_boolean_member ("force", true);
            var obj = invoke ("check_update", args); var info = new UpdateInfo ();
            info.current_version = json_str (obj, "currentVersion", ver); info.has_update = json_bool (obj, "hasUpdate"); info.latest_version = json_str (obj, "latestVersion");
            info.published_at = json_str (obj, "publishedAt"); info.release_notes = json_str (obj, "releaseNotes"); info.release_url = json_str (obj, "releaseUrl");
            info.download_url = json_str (obj, "downloadUrl"); info.asset_name = json_str (obj, "assetName"); info.asset_size = json_int (obj, "assetSize");
            info.sha256 = json_str (obj, "sha256");
            return info;
        }

        public void download_update (string url, string dest_path, string sha256 = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("url", url);
            args.set_string_member ("destPath", dest_path);
            if (sha256.length > 0) args.set_string_member ("sha256", sha256);
            invoke ("update_download", args);
        }

        private ServiceSummary parse_summary (Json.Object obj) {
            var summary = new ServiceSummary ();
            summary.root_dir = json_str (obj, "root");
            if (obj.has_member ("health") && obj.get_member ("health").get_node_type () == Json.NodeType.OBJECT) {
                var h = obj.get_object_member ("health");
                summary.library_scanning = json_bool (h, "libraryScanning");
                summary.library_status = json_str (h, "libraryStatus", "ready");
                summary.library = true;
                summary.remote_url = json_str (h, "remoteUrl");
                summary.read_only = json_bool (h, "readOnly");
                summary.remote_error = json_str (h, "remoteError");
                summary.message = json_str (h, "message");
                summary.focus = json_str (h, "focus");
                if (h.has_member ("sources") && h.get_member ("sources").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = h.get_array_member ("sources");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var s = arr.get_string_element (i);
                        if (s != null && s.length > 0) summary.sources.add (s);
                    }
                } else {
                    summary.sources.add ("library");
                }
                bool feat_online = summary.has_source_tab ("online");
                bool feat_podcast = summary.has_source_tab ("podcast");
                bool feat_radio = summary.has_source_tab ("radio");
                if (feat_online && h.has_member ("onlineSources") && h.get_member ("onlineSources").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = h.get_array_member ("onlineSources");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var s = arr.get_string_element (i);
                        if (s != null && s.length > 0) summary.online_sources.add (s);
                    }
                }
                if (h.has_member ("sourceMeta") && h.get_member ("sourceMeta").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = h.get_array_member ("sourceMeta");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var m = arr.get_object_element (i);
                        var id = json_str (m, "id");
                        if (id.length == 0) continue;
                        var sm = new SourceMeta ();
                        sm.id = id;
                        sm.kind = json_str (m, "kind");
                        sm.name = json_str (m, "name", provider_full_name (id));
                        sm.short_name = json_str (m, "short", provider_short_name (id));
                        sm.region = json_bool (m, "region");
                        if (m.has_member ("regions") && m.get_member ("regions").get_node_type () == Json.NodeType.ARRAY) {
                            var rarr = m.get_array_member ("regions");
                            for (uint j = 0; j < rarr.get_length (); j++) {
                                var rs = rarr.get_string_element (j);
                                if (rs != null && rs.length > 0) sm.regions.add (rs);
                            }
                        }
                        sm.remote = json_bool (m, "remote");
                        sm.login_mode = json_str (m, "loginMode", "none");
                        sm.login_url = json_str (m, "loginUrl");
                        sm.supports_qr = json_bool (m, "supportsQr");
                        sm.manual_hint = json_str (m, "manualHint");
                        sm.has_playlists = json_bool (m, "hasPlaylists");
                        sm.has_user_playlists = json_bool (m, "hasUserPlaylists");
                        sm.can_export_playlist = json_bool (m, "canExportPlaylist");
                        sm.playlist_name = json_str (m, "playlistName");
                        summary.source_meta.add (sm);
                    }
                    update_source_names (summary.source_meta);
                }
                if (feat_podcast && h.has_member ("podcastSources") && h.get_member ("podcastSources").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = h.get_array_member ("podcastSources");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var s = arr.get_string_element (i);
                        if (s != null && s.length > 0) summary.podcast_sources.add (s);
                    }
                }
                if (feat_radio && h.has_member ("radioSources") && h.get_member ("radioSources").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = h.get_array_member ("radioSources");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var s = arr.get_string_element (i);
                        if (s != null && s.length > 0) summary.radio_sources.add (s);
                    }
                }
            }
            return summary;
        }

        public LocalLibraryPage fetch_local (string dir = "", string query = "", int offset = 0, int limit = 200, bool include_dirs = false) throws ServiceError {
            var args = new Json.Object ();
            args.set_int_member ("offset", offset < 0 ? 0 : offset);
            args.set_int_member ("limit", limit.clamp (1, 500));
            args.set_boolean_member ("dirs", include_dirs);
            if (dir.length > 0) args.set_string_member ("dir", dir);
            if (query.length > 0) args.set_string_member ("q", query);

            var obj = invoke ("library", args);
            var page = new LocalLibraryPage ();
            if (obj.has_member ("transfer") && obj.get_member ("transfer").get_node_type () == Json.NodeType.OBJECT) {
                page.transfer = parse_transfer_import (obj.get_object_member ("transfer"));
                return page;
            }
            page.root = json_str (obj, "root");
            page.total = (int) json_int (obj, "total");
            page.scanning = json_bool (obj, "scanning");

            if (obj.has_member ("tracks") && obj.get_member ("tracks").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("tracks");
                for (uint i = 0; i < arr.get_length (); i++) {
                    var t = parse_local_track (arr.get_object_element (i), page.root);
                    if (t != null) page.tracks.add (t);
                }
            }
            if (page.total < page.tracks.length) page.total = (int) page.tracks.length;

            if (obj.has_member ("dirs") && obj.get_member ("dirs").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("dirs");
                for (uint i = 0; i < arr.get_length (); i++) {
                    var d = arr.get_string_element (i);
                    if (d != null && d.length > 0) page.dirs.add (d);
                }
            }
            if (obj.has_member ("dirCounts") && obj.get_member ("dirCounts").get_node_type () == Json.NodeType.OBJECT) {
                var counts = obj.get_object_member ("dirCounts");
                counts.foreach_member ((o, name, node) => {
                    if (node != null && node.get_node_type () == Json.NodeType.VALUE) {
                        page.dir_counts.insert (name, (int) node.get_int ());
                    }
                });
            }
            return page;
        }

        public bool rescan_local () throws ServiceError {
            var obj = invoke ("rescan");
            return json_bool (obj, "started");
        }

        public void delete_local_track (string file) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("file", file);
            invoke ("library_delete", args);
        }

        public uint8[]? fetch_local_pic (string rel_file) throws ServiceError {
            return EmbeddedService.shared ().read_library_pic (rel_file);
        }

        public BoardsResult fetch_boards_with_first (string source = "", bool include_first = true, int limit = 30) throws ServiceError {
            var args = new Json.Object ();
            if (source.length > 0) args.set_string_member ("source", source);
            if (include_first) {
                args.set_boolean_member ("first", true);
                args.set_int_member ("limit", limit);
            }
            var obj = invoke ("boards", args);
            var res = new BoardsResult ();
            if (obj.has_member ("boards") && obj.get_member ("boards").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("boards");
                for (uint i = 0; i < arr.get_length (); i++) {
                    var b_obj = arr.get_object_element (i);
                    var id = json_str (b_obj, "id");
                    var name = json_str (b_obj, "name");
                    var src = json_str (b_obj, "source");
                    if (id.length == 0 || name.length == 0) continue;
                    var info = new BoardInfo ();
                    var kind = json_str (b_obj, "kind");
                    info.id = id;
                    info.name = name;
                    info.source = src;
                    info.kind = kind;
                    res.boards.add (info);
                }
            }
            if (obj.has_member ("board") && obj.get_member ("board").get_node_type () == Json.NodeType.OBJECT) {
                res.first_board_id = json_str (obj.get_object_member ("board"), "id");
            }
            res.tracks = parse_online_tracks (obj);
            res.has_more = json_bool (obj, "hasMore", false);
            res.first_error = json_str (obj, "firstError");
            return res;
        }

        public BoardTracksPage fetch_board_tracks_page (string board_id, int limit = 30, int offset = 0, string query = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("id", board_id);
            args.set_int_member ("limit", limit);
            args.set_int_member ("offset", offset);
            if (query.length > 0) args.set_string_member ("q", query);
            var obj = invoke ("board", args);
            var res = new BoardTracksPage ();
            res.tracks = parse_online_tracks (obj);
            res.has_more = json_bool (obj, "hasMore", false);
            return res;
        }

        public BoardTracksPage fetch_online_playlists (string source = "", string query = "", bool mine = false, int limit = 30, int offset = 0, bool refresh = false) throws ServiceError {
            var args = new Json.Object ();
            args.set_int_member ("limit", limit);
            args.set_int_member ("offset", offset < 0 ? 0 : offset);
            args.set_boolean_member ("mine", mine);
            if (refresh) args.set_boolean_member ("refresh", true);
            if (source.length > 0) args.set_string_member ("source", source);
            if (query.length > 0) args.set_string_member ("q", query);
            var obj = invoke ("playlists", args);
            var res = new BoardTracksPage ();
            res.tracks = parse_online_tracks (obj);
            res.has_more = json_bool (obj, "hasMore", false);
            return res;
        }

        public GenericArray<TrackItem> fetch_online_playlist_detail (string source = "", string id = "", string input = "", int limit = 50, int offset = 0, out TrackItem? playlist = null) throws ServiceError {
            var args = new Json.Object ();
            args.set_int_member ("limit", limit);
            args.set_int_member ("offset", offset < 0 ? 0 : offset);
            if (source.length > 0) args.set_string_member ("source", source);
            if (id.length > 0) args.set_string_member ("id", id);
            if (input.length > 0) args.set_string_member ("input", input);
            var obj = invoke ("playlist", args);
            playlist = (obj.has_member ("playlist") && obj.get_member ("playlist").get_node_type () == Json.NodeType.OBJECT) ? parse_online_track (obj.get_object_member ("playlist")) : null;
            if (obj.has_member ("tracks") && obj.get_member ("tracks").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("tracks");
                if (arr.get_length () > 0 && json_str (arr.get_object_element (0), "file").length > 0) {
                    var local = new GenericArray<TrackItem> ();
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var t = parse_local_track (arr.get_object_element (i), "");
                        if (t != null) local.add (t);
                    }
                    return local;
                }
            }
            return parse_online_tracks (obj);
        }

        public string export_playlist (string target_source, string name = "", GenericArray<TrackItem>? tracks = null, string dir = "", string from_source = "", string from_id = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("source", target_source);
            if (dir.length > 0) {
                args.set_string_member ("dir", dir);
            } else if (from_source.length > 0 && from_id.length > 0) {
                args.set_string_member ("fromSource", from_source);
                args.set_string_member ("fromId", from_id);
                args.set_string_member ("name", name);
            } else {
                var arr = new Json.Array ();
                if (tracks != null) {
                    for (int i = 0; i < tracks.length; i++) {
                        var t = tracks[i];
                        if (t.kind == "podcast" || t.kind == "radio" || t.title.length == 0) continue;
                        var o = new Json.Object ();
                        o.set_string_member ("source", t.source);
                        o.set_string_member ("rid", t.rid);
                        o.set_string_member ("title", t.title);
                        o.set_string_member ("artist", t.artist);
                        arr.add_object_element (o);
                    }
                }
                args.set_string_member ("name", name);
                args.set_array_member ("tracks", arr);
            }
            var obj = invoke ("playlist_export", args);
            return json_str (obj, "message");
        }

        public string fetch_export_progress (string target_source) {
            try {
                var args = new Json.Object ();
                args.set_string_member ("source", target_source);
                var obj = invoke ("playlist_export_status", args);
                return json_bool (obj, "active") ? json_str (obj, "message") : "";
            } catch (ServiceError e) { return ""; }
        }

        public BoardTracksPage search_online (string query, string source = "", int limit = 30, int offset = 0) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("q", query);
            args.set_string_member ("source", source);
            args.set_int_member ("limit", limit);
            if (offset > 0) args.set_int_member ("offset", offset);
            var obj = invoke ("search", args);
            var res = new BoardTracksPage ();
            res.tracks = parse_online_tracks (obj);
            res.has_more = json_bool (obj, "hasMore", false);
            if (obj.has_member ("incomplete") && obj.get_member ("incomplete").get_node_type () == Json.NodeType.ARRAY) {
                var inc = obj.get_array_member ("incomplete");
                for (uint i = 0; i < inc.get_length (); i++) {
                    var s = inc.get_string_element (i);
                    if (s != null && s.length > 0) res.incomplete.add (s);
                }
            }
            var top_err = json_str (obj, "error");
            if (top_err.length == 0 && res.tracks.length == 0 && obj.has_member ("errors") && obj.get_member ("errors").get_node_type () == Json.NodeType.OBJECT) {
                var errs = obj.get_object_member ("errors");
                foreach (var k in errs.get_members ()) {
                    var v = json_str (errs, k);
                    if (v.length > 0) { top_err = v; break; }
                }
            }
            res.error = top_err;
            return res;
        }

        public string resolve_playback_uri (TrackItem track, AudioQuality quality, out HashTable<string, string>? headers_out = null, bool fresh = false, bool proxy = false, TrackItem? next = null) throws ServiceError {
            headers_out = null;
            var args = new Json.Object ();
            args.set_string_member ("kind", track.kind);
            args.set_string_member ("source", track.source);
            args.set_string_member ("rid", track.rid);
            args.set_string_member ("quality", quality.to_raw ());
            args.set_string_member ("title", track.title);
            args.set_string_member ("artist", track.artist);
            args.set_string_member ("url", track.url);
            args.set_string_member ("directUrl", track.direct_url);
            args.set_boolean_member ("proxyHeaders", true);
            if (fresh) args.set_boolean_member ("fresh", true);
            if (proxy) args.set_boolean_member ("proxy", true);
            if (next != null) {
                var n = new Json.Object ();
                n.set_string_member ("kind", next.kind);
                n.set_string_member ("source", next.source);
                n.set_string_member ("rid", next.rid);
                n.set_string_member ("quality", quality.to_raw ());
                n.set_string_member ("title", next.title);
                n.set_string_member ("artist", next.artist);
                args.set_object_member ("next", n);
            }
            var obj = invoke ("url", args);
            var u = json_str (obj, "url");
            if (u.length == 0) throw new ServiceError.FAILED (tr ("未获取到播放地址", "Playback URL not available"));
            if (obj.has_member ("headers") && obj.get_member ("headers").get_node_type () == Json.NodeType.OBJECT) {
                var h_obj = obj.get_object_member ("headers");
                var tbl = new HashTable<string, string> (str_hash, str_equal);
                foreach (var k in h_obj.get_members ()) {
                    var v = json_str (h_obj, k);
                    if (v.length > 0) tbl.insert (k, v);
                }
                if (tbl.size () > 0) headers_out = tbl;
            }
            return u;
        }

        public GenericArray<LyricLine> fetch_lyric_lines (TrackItem track) throws ServiceError {
            var args = new Json.Object ();
            if (track.kind == "library" && track.key.has_prefix ("library:")) {
                args.set_string_member ("file", track.key.substring (8));
            } else if (track.source.length > 0 && track.rid.length > 0) {
                args.set_string_member ("source", track.source);
                args.set_string_member ("rid", track.rid);
            }
            var q = (track.artist.length > 0 ? @"$(track.artist) $(track.title)" : track.title);
            if (q.length > 0) args.set_string_member ("q", q);
            var obj = invoke ("lyric", args);
            var lines = new GenericArray<LyricLine> ();
            if (obj.has_member ("lines") && obj.get_member ("lines").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("lines");
                for (uint i = 0; i < arr.get_length (); i++) {
                    var lo = arr.get_object_element (i);
                    var txt = json_str (lo, "text");
                    if (txt.length == 0) continue;
                    var item = new LyricLine ();
                    item.time_sec = json_double (lo, "t", 0.0);
                    item.text = txt;
                    lines.add (item);
                }
            }
            return lines;
        }

        public string fetch_pic (TrackItem track) throws ServiceError {
            if (track.pic.length > 0) return track.pic;
            var args = new Json.Object ();
            if (track.source.length > 0 && track.rid.length > 0) {
                args.set_string_member ("source", track.source);
                args.set_string_member ("rid", track.rid);
            } else {
                var q = (track.artist.length > 0 ? @"$(track.artist) $(track.title)" : track.title);
                if (q.length == 0) return "";
                args.set_string_member ("q", q);
            }
            var obj = invoke ("pic", args);
            return json_str (obj, "pic");
        }

        private delegate void BoardItemHandler (string id, string name);

        private static void parse_feed_boards (Json.Object obj, BoardItemHandler add) {
            if (!obj.has_member ("boards") || obj.get_member ("boards").get_node_type () != Json.NodeType.ARRAY) return;
            var arr = obj.get_array_member ("boards");
            for (uint i = 0; i < arr.get_length (); i++) {
                var b = arr.get_object_element (i);
                var bid = json_str (b, "id");
                var name = json_str (b, "name");
                if (bid.length == 0 && name.length == 0) name = tr ("全部", "All");
                else if (name.length == 0) continue;
                add (bid, name);
            }
        }

        public GenericArray<PodcastFeed> fetch_podcasts () throws ServiceError {
            return parse_podcast_feeds (invoke ("podcasts"));
        }

        public PodcastBoardsResult fetch_podcast_boards (string genre = "", int limit = 20, string country = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_int_member ("limit", limit);
            if (genre.length > 0) args.set_string_member ("genre", genre);
            if (country.length > 0) args.set_string_member ("country", country);
            var obj = invoke ("podcasts_boards", args);
            var res = new PodcastBoardsResult ();
            parse_feed_boards (obj, (bid, name) => {
                var pb = new PodcastBoard ();
                pb.id = bid;
                pb.name = name;
                res.boards.add (pb);
            });
            res.feeds = parse_podcast_feeds (obj);
            return res;
        }

        public GenericArray<TrackItem> fetch_podcast_episodes (PodcastFeed feed, string source = "", string country = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("id", feed.id);
            args.set_string_member ("url", feed.url);
            if (feed.name.length > 0) args.set_string_member ("name", feed.name);
            var obj = invoke ("podcast", args);
            return parse_podcast_episodes (obj, feed, feed.category, source, country);
        }

        public GenericArray<TrackItem> fetch_radios () throws ServiceError {
            return parse_radios (invoke ("radios"));
        }

        public RadioBoardsResult fetch_radio_boards (string id = "", int limit = 0, string country = "") throws ServiceError {
            var args = new Json.Object ();
            if (id.length > 0) args.set_string_member ("id", id);
            if (limit > 0) args.set_int_member ("limit", limit);
            if (country.length > 0) args.set_string_member ("country", country);
            var obj = invoke ("radios_boards", args);
            var res = new RadioBoardsResult ();
            parse_feed_boards (obj, (bid, name) => {
                var rb = new RadioBoard ();
                rb.id = bid;
                rb.name = name;
                res.boards.add (rb);
            });
            if (obj.has_member ("countries") && obj.get_member ("countries").get_node_type () == Json.NodeType.ARRAY) {
                var carr = obj.get_array_member ("countries");
                for (uint i = 0; i < carr.get_length (); i++) {
                    var c = carr.get_object_element (i);
                    var cname = json_str (c, "name");
                    if (cname.length == 0) continue;
                    var cid = json_str (c, "code");
                    if (cid.length == 0) cid = json_str (c, "id");
                    res.countries.add (new CountryOption (cid, cname));
                }
            }
            res.stations = parse_radios (obj);
            return res;
        }

        public PodcastResolveResult resolve_podcast_input (string input, string country = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("input", input);
            args.set_int_member ("limit", 20);
            if (country.length > 0) args.set_string_member ("country", country);
            var obj = invoke ("podcast_resolve", args);
            var res = new PodcastResolveResult ();
            res.mode = json_str (obj, "mode", "search");
            res.list = parse_podcast_feeds (obj);
            if (obj.has_member ("feed") && obj.get_member ("feed").get_node_type () == Json.NodeType.OBJECT) {
                res.feed = PodcastFeed.from_json_object (obj.get_object_member ("feed"));
            }
            res.episodes = parse_podcast_episodes (obj, res.feed, "", "", country);
            return res;
        }

        private GenericArray<TrackItem> parse_podcast_episodes (Json.Object obj, PodcastFeed? feed, string default_category, string source = "", string country = "") {
            var list = new GenericArray<TrackItem> ();
            if (!obj.has_member ("episodes") || obj.get_member ("episodes").get_node_type () != Json.NodeType.ARRAY) {
                return list;
            }
            var arr = obj.get_array_member ("episodes");
            var feed_name = feed != null ? feed.name : "";
            var feed_pic = feed != null ? feed.pic : "";
            var feed_cat = feed != null && feed.category.length > 0 ? feed.category : default_category;
            for (uint i = 0; i < arr.get_length (); i++) {
                var ep = arr.get_object_element (i);
                var title = json_str (ep, "title");
                var audio = json_str (ep, "audioUrl");
                if (title.length == 0 || audio.length == 0) continue;
                var item = new TrackItem ();
                var ep_key = json_str (ep, "key");
                item.key = ep_key.length > 0 ? ep_key : @"podcast:$audio";
                item.kind = "podcast";
                item.title = title;
                item.artist = json_str (ep, "artist", feed_name);
                item.album = feed_name;
                item.duration = json_str (ep, "duration");
                item.pub_date = json_str (ep, "pubDate");
                item.pic = json_str (ep, "pic", feed_pic);
                item.url = audio;
                item.direct_url = audio;
                var ep_src = json_str (ep, "source");
                item.source = ep_src.length > 0 ? ep_src : source;
                var ep_country = json_str (ep, "country");
                item.country = ep_country.length > 0 ? ep_country : country;
                if (feed != null) {
                    item.feed_url = feed.url;
                    item.feed_name = feed.name;
                }
                item.category = feed_cat;
                item.vip_playable = true;
                list.add (item);
            }
            return list;
        }

        public RadioResolveResult resolve_radio_input (string input, string country = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("input", input);
            args.set_int_member ("limit", 20);
            if (country.length > 0) args.set_string_member ("country", country);
            var obj = invoke ("radio_resolve", args);
            var res = new RadioResolveResult ();
            res.mode = json_str (obj, "mode", "search");
            res.list = parse_radios (obj);
            return res;
        }

        private GenericArray<VIPStatus> parse_vips (Json.Object obj) {
            var list = new GenericArray<VIPStatus> ();
            if (obj.has_member ("vips") && obj.get_member ("vips").get_node_type () == Json.NodeType.ARRAY) {
                var arr = obj.get_array_member ("vips");
                for (uint i = 0; i < arr.get_length (); i++) {
                    var a = arr.get_object_element (i);
                    var platform = json_str (a, "platform");
                    if (platform.length == 0) continue;
                    var st = new VIPStatus ();
                    st.platform = platform;
                    st.name = provider_full_name (platform);
                    st.logged_in = json_bool (a, "loggedIn");
                    st.nickname = json_str (a, "nickname");
                    st.vip_label = json_str (a, "vipLabel");
                    var raw_state = json_str (a, "tokenState");
                    st.token_state = raw_state.length > 0 ? raw_state : (st.logged_in ? "untested" : "none");
                    st.token_reason = json_str (a, "tokenReason");
                    st.cookie = json_str (a, "cookie");
                    list.add (st);
                }
            }
            return list;
        }

        public GenericArray<VIPStatus> fetch_vips () throws ServiceError {
            return parse_vips (invoke ("vip"));
        }

        public GenericArray<VIPStatus> save_vip (string platform, string cookie, string nickname = "") throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("platform", platform);
            args.set_string_member ("cookie", cookie);
            args.set_string_member ("nickname", nickname);
            return parse_vips (invoke ("vip_save", args));
        }

        public GenericArray<VIPStatus> delete_vip (string platform) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("platform", platform);
            return parse_vips (invoke ("vip_delete", args));
        }

        public VIPQRStart start_vip_qr (string platform) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("platform", platform);
            var obj = invoke ("vip_qr_start", args);
            var res = new VIPQRStart ();
            if (obj != null) {
                res.id = json_str (obj, "id");
                var raw = json_str (obj, "image");
                int comma = raw.index_of (",");
                var b64 = (comma >= 0) ? raw.substring (comma + 1) : raw;
                if (b64.length > 0) {
                    res.image_bytes = Base64.decode (b64);
                }
            }
            return res;
        }

        public VIPQRPoll poll_vip_qr (string platform, string id) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("platform", platform);
            args.set_string_member ("id", id);
            var obj = invoke ("vip_qr_poll", args);
            var res = new VIPQRPoll ();
            if (obj != null) {
                res.status = json_str (obj, "status", "wait");
                res.message = json_str (obj, "message");
                if (obj.has_member ("vips")) {
                    res.vips = parse_vips (obj);
                }
            }
            return res;
        }

        public TransferExportResult transfer_export (string kind) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("kind", kind);
            var obj = invoke ("transfer_export", args);
            var res = new TransferExportResult ();
            if (obj != null) {
                res.kind = json_str (obj, "kind", kind);
                res.json = json_str (obj, "json", "{}");
                res.tianshu = json_str (obj, "tianshu");
                res.filename = json_str (obj, "filename");
                res.empty = json_bool (obj, "empty");
            }
            return res;
        }

        private TransferImportResult parse_transfer_import (Json.Object? obj, string fallback_kind = "") {
            var res = new TransferImportResult ();
            if (obj != null) {
                res.kind = json_str (obj, "kind", fallback_kind);
                if (obj.has_member ("health") && obj.get_member ("health").get_node_type () == Json.NodeType.OBJECT) {
                    res.health = parse_summary (obj);
                }
                if (obj.has_member ("vips")) res.vips = parse_vips (obj);
            }
            return res;
        }

        public TransferImportResult transfer_import (string kind, string text, bool probe = false) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("kind", kind);
            args.set_string_member ("text", text);
            if (probe) args.set_boolean_member ("probe", true);
            return parse_transfer_import (invoke ("transfer_import", args), kind);
        }

        public TransferStartResult transfer_start (string kind) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("kind", kind);
            var obj = invoke ("transfer_start", args);
            var res = new TransferStartResult ();
            if (obj != null) {
                res.id = json_str (obj, "id");
                res.url = json_str (obj, "url");
                res.local_url = json_str (obj, "localUrl");
                res.has_lan = json_bool (obj, "hasLan");
                var raw = json_str (obj, "qrPng");
                int comma = raw.index_of (",");
                var b64 = (comma >= 0) ? raw.substring (comma + 1) : raw;
                if (b64.length > 0) res.qr_bytes = Base64.decode (b64);
            }
            return res;
        }

        public TransferPollResult transfer_poll (string id) throws ServiceError {
            var args = new Json.Object ();
            args.set_string_member ("id", id);
            var obj = invoke ("transfer_poll", args);
            var res = new TransferPollResult ();
            if (obj != null) {
                var imp = parse_transfer_import (obj);
                res.status = json_str (obj, "status", "waiting");
                res.kind = imp.kind;
                res.received = json_bool (obj, "received");
                res.health = imp.health;
                res.vips = imp.vips;
            }
            return res;
        }


        public bool[] check_downloaded (GenericArray<TrackItem> tracks, string dir = "") {
            bool[] out_arr = new bool[tracks.length];
            if (tracks.length == 0) return out_arr;
            try {
                var arr = new Json.Array ();
                for (int i = 0; i < tracks.length; i++) {
                    var t = tracks[i];
                    var item = new Json.Object ();
                    item.set_string_member ("kind", t.kind);
                    item.set_string_member ("source", t.source);
                    item.set_string_member ("rid", t.rid);
                    item.set_string_member ("url", t.direct_url.length > 0 ? t.direct_url : t.url);
                    if (dir.length > 0) item.set_string_member ("dir", dir);
                    item.set_string_member ("title", t.title);
                    item.set_string_member ("artist", t.artist.length > 0 ? t.artist : t.feed_name);
                    arr.add_object_element (item);
                }
                var args = new Json.Object ();
                args.set_array_member ("items", arr);
                var obj = invoke ("download_check", args);
                if (obj != null && obj.has_member ("exists") && obj.get_member ("exists").get_node_type () == Json.NodeType.ARRAY) {
                    var ex = obj.get_array_member ("exists");
                    if (ex.get_length () == tracks.length) {
                        for (int i = 0; i < tracks.length; i++) out_arr[i] = ex.get_boolean_element (i);
                    }
                }
            } catch (ServiceError e) {}
            return out_arr;
        }

        public bool download_track (TrackItem track, AudioQuality quality, string dir = "") throws ServiceError {
            if (!track.is_downloadable ()) {
                throw new ServiceError.FAILED (tr ("该曲目不支持下载入库", "This track does not support downloading"));
            }
            var args = new Json.Object ();
            args.set_string_member ("kind", track.kind);
            args.set_string_member ("source", track.source);
            args.set_string_member ("rid", track.rid);
            args.set_string_member ("url", track.direct_url.length > 0 ? track.direct_url : track.url);
            if (dir.length > 0) args.set_string_member ("dir", dir);
            args.set_string_member ("quality", quality.to_raw ());
            args.set_string_member ("title", track.title);
            args.set_string_member ("artist", track.artist.length > 0 ? track.artist : track.feed_name);
            var obj = invoke ("download", args);
            return !json_bool (obj, "skipped");
        }

        public void cancel_downloads () {
            try {
                invoke ("cancel_downloads");
            } catch (ServiceError e) {}
        }

        private TrackItem? parse_online_track (Json.Object v) {
            var title = json_str (v, "title");
            var source = json_str (v, "source");
            var rid = json_str (v, "rid");
            if (title.length == 0 || rid.length == 0) return null;
            var item = new TrackItem ();
            var tk = json_str (v, "key");
            item.key = tk.length > 0 ? tk : @"$source:$rid";
            var kind = json_str (v, "kind");
            item.kind = kind.length > 0 ? kind : "online";
            item.title = title;
            item.artist = json_str (v, "artist");
            item.album = json_str (v, "album");
            item.duration = json_str (v, "duration");
            item.source = source;
            item.rid = rid;
            item.pic = json_str (v, "pic");
            item.vip_tag = json_str (v, "vipTag");
            item.vip_playable = json_bool (v, "vipPlayable", false);
            return item;
        }

        private GenericArray<TrackItem> parse_online_tracks (Json.Object obj) {
            var list = new GenericArray<TrackItem> ();
            if (!obj.has_member ("tracks") || obj.get_member ("tracks").get_node_type () != Json.NodeType.ARRAY) {
                return list;
            }
            var arr = obj.get_array_member ("tracks");
            for (uint i = 0; i < arr.get_length (); i++) {
                var item = parse_online_track (arr.get_object_element (i));
                if (item != null) list.add (item);
            }
            return list;
        }

        private TrackItem? parse_local_track (Json.Object v, string root) {
            if (json_str (v, "kind") == "playlist") return parse_online_track (v);
            var title = json_str (v, "title");
            var raw_file = json_str (v, "file");
            if (title.length == 0 || raw_file.length == 0) return null;
            var full_path = Path.build_filename (root, raw_file);
            var dir = Path.get_dirname (raw_file);
            if (dir == ".") dir = "";

            var item = new TrackItem ();
            var tk = json_str (v, "key");
            item.key = tk.length > 0 ? tk : @"library:$raw_file";
            item.kind = "library";
            item.title = title;
            item.artist = json_str (v, "artist");
            item.album = json_str (v, "album");
            item.dir = dir;
            var raw_pic = json_str (v, "pic");
            item.pic = raw_pic.length > 0 ? raw_pic : (json_bool (v, "hasCover") ? "/pic?file=" + Uri.escape_string (raw_file, null, true) : "");
            item.url = full_path;
            item.vip_playable = true;
            return item;
        }

        private GenericArray<PodcastFeed> parse_podcast_feeds (Json.Object obj) {
            var list = new GenericArray<PodcastFeed> ();
            string key = obj.has_member ("list") ? "list" : "feeds";
            if (!obj.has_member (key) || obj.get_member (key).get_node_type () != Json.NodeType.ARRAY) {
                return list;
            }
            var arr = obj.get_array_member (key);
            for (uint i = 0; i < arr.get_length (); i++) {
                var f = PodcastFeed.from_json_object (arr.get_object_element (i));
                if (f != null) list.add (f);
            }
            return list;
        }

        private GenericArray<TrackItem> parse_radios (Json.Object obj) {
            var list = new GenericArray<TrackItem> ();
            string key = obj.has_member ("list") ? "list" : "stations";
            if (!obj.has_member (key) || obj.get_member (key).get_node_type () != Json.NodeType.ARRAY) {
                return list;
            }
            var arr = obj.get_array_member (key);
            for (uint i = 0; i < arr.get_length (); i++) {
                var r = arr.get_object_element (i);
                var name = json_str (r, "name");
                if (name.length == 0) name = json_str (r, "title");
                var url = json_str (r, "url");
                var direct = json_str (r, "directUrl");
                if (url.length == 0) url = direct;
                if (name.length == 0 || url.length == 0) continue;
                var cat = json_str (r, "category", tr ("综合", "General"));
                var item = new TrackItem ();
                var rk = json_str (r, "key");
                item.key = rk.length > 0 ? rk : @"radio:$url";
                item.kind = "radio";
                item.title = name;
                item.artist = cat;
                item.category = cat;
                item.source = json_str (r, "source");
                item.pic = json_str (r, "pic");
                item.url = url;
                item.direct_url = direct.length > 0 ? direct : url;
                item.raw_url = json_str (r, "rawUrl");
                item.codec = json_str (r, "codec");
                item.bitrate = (int) json_int (r, "bitrate", 0);
                item.country = json_str (r, "country");
                item.tags = json_str (r, "tags");
                item.vip_playable = true;
                list.add (item);
            }
            return list;
        }

        public SourcesResult manage_sources (string? raw = null, string? toggle = null, string? del = null, string? move = null, bool use_default = false, bool preview = false) throws ServiceError {
            var args = new Json.Object ();
            if (raw != null && raw.length > 0) args.set_string_member ("raw", raw);
            if (toggle != null && toggle.length > 0) args.set_string_member ("toggle", toggle);
            if (del != null && del.length > 0) args.set_string_member ("del", del);
            if (move != null && move.length > 0) args.set_string_member ("move", move);
            if (use_default) args.set_boolean_member ("default", true);
            if (preview) args.set_boolean_member ("preview", true);
            var obj = invoke ("sources", args);
            var res = new SourcesResult ();
            if (obj != null) {
                if (obj.has_member ("rows") && obj.get_member ("rows").get_node_type () == Json.NodeType.ARRAY) {
                    var arr = obj.get_array_member ("rows");
                    for (uint i = 0; i < arr.get_length (); i++) {
                        var o = arr.get_object_element (i);
                        res.rows.add (new SourceRow (json_str (o, "id"), json_str (o, "label"), json_bool (o, "on")));
                    }
                }
                res.json = json_str (obj, "json");
                if (res.json.length == 0) res.json = "{}";
                res.tianshu = json_str (obj, "tianshu");
                if (obj.has_member ("health") && obj.get_member ("health").get_node_type () == Json.NodeType.OBJECT) {
                    res.health = parse_summary (obj);
                }
            }
            return res;
        }
    }

    public class SourceRow : Object {
        public string id;
        public string label;
        public bool on;
        public SourceRow (string id, string label, bool on) { this.id = id; this.label = label; this.on = on; }
    }

    public class SourcesResult : Object {
        public GenericArray<SourceRow> rows = new GenericArray<SourceRow> ();
        public string json = "{}";
        public string tianshu = "";
        public ServiceSummary? health = null;
    }
}

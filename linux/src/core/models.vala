namespace Muziko {

    public enum AudioQuality {
        STANDARD,
        HIGH,
        LOSSLESS;

        public string to_raw () {
            switch (this) {
                case STANDARD: return "128k";
                case LOSSLESS: return "lossless";
                default: return "320k";
            }
        }

        public string label () {
            switch (this) {
                case STANDARD: return tr ("标准", "Standard");
                case LOSSLESS: return tr ("无损", "Lossless");
                default: return tr ("极高", "High");
            }
        }

        public static AudioQuality from_raw (string? raw) {
            if (raw == null) return HIGH;
            switch (raw) {
                case "128k": return STANDARD;
                case "lossless": return LOSSLESS;
                default: return HIGH;
            }
        }
    }

    public enum PlayMode {
        LIST,
        SINGLE,
        SHUFFLE,
        ORDER;

        public string to_raw () {
            switch (this) {
                case SINGLE: return "single";
                case SHUFFLE: return "shuffle";
                case ORDER: return "order";
                default: return "list";
            }
        }

        public string label () {
            switch (this) {
                case SINGLE: return tr ("单曲循环", "Repeat One");
                case SHUFFLE: return tr ("随机播放", "Shuffle");
                case ORDER: return tr ("顺序播放", "Sequential");
                default: return tr ("列表循环", "Repeat All");
            }
        }

        public string icon_name () {
            switch (this) {
                case SINGLE: return "mz-repeat-1-symbolic";
                case SHUFFLE: return "mz-shuffle-symbolic";
                case ORDER: return "mz-order-symbolic";
                default: return "mz-repeat-symbolic";
            }
        }

        public PlayMode next () {
            switch (this) {
                case LIST: return SINGLE;
                case SINGLE: return SHUFFLE;
                case SHUFFLE: return ORDER;
                default: return LIST;
            }
        }

        public static PlayMode from_raw (string? raw) {
            if (raw == null) return LIST;
            switch (raw) {
                case "single": return SINGLE;
                case "shuffle": return SHUFFLE;
                case "order": return ORDER;
                default: return LIST;
            }
        }
    }

    public class TrackItem : Object {
        public string key { get; set; default = ""; }
        public string kind { get; set; default = "online"; } // local | online | podcast | radio
        public string title { get; set; default = ""; }
        public string artist { get; set; default = ""; }
        public string album { get; set; default = ""; }
        public string dir { get; set; default = ""; }
        public string duration { get; set; default = ""; }
        public string source { get; set; default = ""; }
        public string rid { get; set; default = ""; }
        public string pic { get; set; default = ""; }
        public string url { get; set; default = ""; }
        public string direct_url { get; set; default = ""; }
        public string category { get; set; default = ""; }
        public string vip_tag { get; set; default = ""; }
        public bool vip_playable { get; set; default = false; }
        public string pub_date { get; set; default = ""; }
        public int64 saved_at { get; set; default = 0; }
        public string raw_url { get; set; default = ""; }
        public string codec { get; set; default = ""; }
        public int bitrate { get; set; default = 0; }
        public string country { get; set; default = ""; }
        public string tags { get; set; default = ""; }
        public string feed_url { get; set; default = ""; }
        public string feed_name { get; set; default = ""; }

        public string canonical_key () {
            if (key.length > 0) return key;
            if (source.length > 0 && rid.length > 0) return @"$source:$rid";
            return @"$kind:$url";
        }

        public bool is_downloadable () {
            return (kind == "online" && source.length > 0 && rid.length > 0) || (kind == "podcast" && (direct_url.length > 0 || url.length > 0));
        }

        public bool supports_lyrics () {
            return kind != "radio" && kind != "podcast";
        }

        public string display_subtitle () {
            if (kind == "radio") {
                var codec_str = codec.up ();
                if (bitrate > 0) codec_str = codec_str.length > 0 ? @"$codec_str $(bitrate)k" : @"$(bitrate)k";
                if (category.length > 0 && codec_str.length > 0) return @"$category · $codec_str";
                if (category.length > 0) return category;
                if (codec_str.length > 0) return codec_str;
                return tr ("网络电台", "Internet Radio");
            }
            if (kind == "podcast") {
                if (artist.length > 0 && pub_date.length > 0) return @"$artist · $pub_date";
                if (artist.length > 0) return artist;
                if (pub_date.length > 0) return pub_date;
                return tr ("精选播客", "Podcast");
            }
            if (artist.length > 0 && album.length > 0) return @"$artist · $album";
            if (artist.length > 0) return artist;
            if (album.length > 0) return album;
            return kind == "library" ? tr ("本地曲库", "Local Library") : source_badge ();
        }

        public string local_file () {
            return kind == "library" && key.has_prefix ("library:") ? key.substring (8) : "";
        }

        public string source_badge () {
            if (kind == "radio") return source.length > 0 ? lookup_source_name (source, "radio") : tr ("电台", "Radio");
            if (kind == "podcast") return source.length > 0 ? lookup_source_name (source, "podcast") : tr ("播客", "Podcast");
            return kind == "library" ? tr ("曲库", "Library") : provider_short_name (source);
        }

        public string subtitle () {
            var parts = new GenericArray<string> ();
            if (kind == "radio") {
                var cat = category.length > 0 ? category : tr ("综合", "General");
                parts.add (cat);
                if (codec.length > 0 || bitrate > 0) {
                    var fmt = codec.length > 0 && bitrate > 0 ? @"$codec $(bitrate)k" : (codec.length > 0 ? codec : @"$(bitrate)k");
                    parts.add (fmt);
                }
                if (country.length > 0) parts.add (country);
                if (tags.length > 0) parts.add (tags);
                return join_parts (parts, tr ("网络电台", "Internet Radio"));
            }
            if (kind == "podcast") {
                if (artist.length > 0) parts.add (artist);
                if (pub_date.length > 0) parts.add (pub_date);
                if (duration.length > 0) parts.add (duration);
                return join_parts (parts, tr ("播客节目", "Podcast Episode"));
            }
            if (kind == "library") {
                if (artist.length > 0) parts.add (artist);
                if (album.length > 0) parts.add (album);
                else if (parts.length == 0 && dir.length > 0) parts.add (dir);
                return join_parts (parts, tr ("曲库", "Library"));
            }
            if (artist.length > 0) parts.add (artist);
            if (album.length > 0) parts.add (album);
            if (duration.length > 0) parts.add (duration);
            return join_parts (parts, tr ("音乐", "Music"));
        }

        public TrackItem copy () {
            var t = new TrackItem ();
            t.key = key;
            t.kind = kind;
            t.title = title;
            t.artist = artist;
            t.album = album;
            t.dir = dir;
            t.duration = duration;
            t.source = source;
            t.rid = rid;
            t.pic = pic;
            t.url = url;
            t.direct_url = direct_url;
            t.category = category;
            t.vip_tag = vip_tag;
            t.vip_playable = vip_playable;
            t.pub_date = pub_date;
            t.saved_at = saved_at;
            t.raw_url = raw_url;
            t.codec = codec;
            t.bitrate = bitrate;
            t.country = country;
            t.tags = tags;
            t.feed_url = feed_url;
            t.feed_name = feed_name;
            return t;
        }

        public Json.Object to_json_object (bool sanitize_urls = false) {
            var obj = new Json.Object ();
            obj.set_string_member ("key", canonical_key ());
            obj.set_string_member ("kind", kind);
            obj.set_string_member ("title", title);
            obj.set_string_member ("artist", artist);
            obj.set_string_member ("album", album);
            obj.set_string_member ("dir", dir);
            obj.set_string_member ("duration", duration);
            obj.set_string_member ("source", source);
            obj.set_string_member ("rid", rid);
            obj.set_string_member ("pic", stored_url (pic, sanitize_urls));
            obj.set_string_member ("url", stored_url (url, sanitize_urls));
            obj.set_string_member ("directUrl", stored_url (direct_url, sanitize_urls));
            obj.set_string_member ("category", category);
            obj.set_string_member ("vipTag", vip_tag);
            obj.set_boolean_member ("vipPlayable", vip_playable);
            obj.set_string_member ("pubDate", pub_date);
            if (saved_at > 0) obj.set_int_member ("savedAt", saved_at);
            if (raw_url.length > 0) obj.set_string_member ("rawUrl", stored_url (raw_url, sanitize_urls));
            if (codec.length > 0) obj.set_string_member ("codec", codec);
            if (bitrate > 0) obj.set_int_member ("bitrate", bitrate);
            if (country.length > 0) obj.set_string_member ("country", country);
            if (tags.length > 0) obj.set_string_member ("tags", tags);
            if (feed_url.length > 0) obj.set_string_member ("feedUrl", feed_url);
            if (feed_name.length > 0) obj.set_string_member ("feedName", feed_name);
            return obj;
        }

        public static TrackItem? from_json_object (Json.Object obj) {
            var title = json_str (obj, "title");
            if (title.length == 0) title = json_str (obj, "name");
            if (title.length == 0) return null;

            var t = new TrackItem ();
            t.kind = json_str (obj, "kind", "online");
            t.title = title;
            t.artist = json_str (obj, "artist");
            t.album = json_str (obj, "album");
            t.dir = json_str (obj, "dir");
            t.duration = json_str (obj, "duration");
            t.source = json_str (obj, "source");
            t.rid = json_str (obj, "rid");
            t.pic = json_str (obj, "pic");
            t.url = json_str (obj, "url");
            t.direct_url = json_str (obj, "directUrl");
            t.category = json_str (obj, "category");
            t.vip_tag = json_str (obj, "vipTag");
            t.vip_playable = json_bool (obj, "vipPlayable", false);
            t.pub_date = json_str (obj, "pubDate");
            t.saved_at = json_int (obj, "savedAt", 0);
            t.raw_url = json_str (obj, "rawUrl");
            t.codec = json_str (obj, "codec");
            t.bitrate = (int) json_int (obj, "bitrate", 0);
            t.country = json_str (obj, "country");
            t.tags = json_str (obj, "tags");
            t.feed_url = json_str (obj, "feedUrl");
            t.feed_name = json_str (obj, "feedName");
            var raw_key = json_str (obj, "key");
            t.key = raw_key.length > 0 ? raw_key : t.canonical_key ();
            return t;
        }
    }

    public class CountryOption : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public CountryOption (string id = "", string name = "") {
            this.id = id;
            this.name = name;
        }
    }

    public class PodcastBoard : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
    }

    public class PodcastBoardsResult : Object {
        public GenericArray<PodcastBoard> boards { get; set; default = new GenericArray<PodcastBoard> (); }
        public GenericArray<PodcastFeed> feeds { get; set; default = new GenericArray<PodcastFeed> (); }
    }

    public class RadioBoard : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
    }

    public class BoardTracksPage : Object {
        public GenericArray<TrackItem> tracks { get; set; default = new GenericArray<TrackItem> (); }
        public bool has_more { get; set; default = false; }
        public string error { get; set; default = ""; }
        public GenericArray<string> incomplete { get; set; default = new GenericArray<string> (); }
    }

    public class BoardsResult : Object {
        public GenericArray<BoardInfo> boards { get; set; default = new GenericArray<BoardInfo> (); }
        public string first_board_id { get; set; default = ""; }
        public GenericArray<TrackItem> tracks { get; set; default = new GenericArray<TrackItem> (); }
        public bool has_more { get; set; default = false; }
        public string first_error { get; set; default = ""; }
    }

    public class RadioBoardsResult : Object {
        public GenericArray<RadioBoard> boards { get; set; default = new GenericArray<RadioBoard> (); }
        public GenericArray<TrackItem> stations { get; set; default = new GenericArray<TrackItem> (); }
        public GenericArray<CountryOption> countries { get; set; default = new GenericArray<CountryOption> (); }
    }

    public class PodcastResolveResult : Object {
        public string mode { get; set; default = "search"; }
        public GenericArray<PodcastFeed> list { get; set; default = new GenericArray<PodcastFeed> (); }
        public PodcastFeed? feed { get; set; default = null; }
        public GenericArray<TrackItem> episodes { get; set; default = new GenericArray<TrackItem> (); }
    }

    public class RadioResolveResult : Object {
        public string mode { get; set; default = "search"; }
        public GenericArray<TrackItem> list { get; set; default = new GenericArray<TrackItem> (); }
    }


    public class BoardInfo : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string source { get; set; default = ""; }
        public string kind { get; set; default = ""; }
        public bool is_playlists () { return kind == "playlists"; }
    }

    public class PodcastFeed : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string category { get; set; default = ""; }
        public string url { get; set; default = ""; }
        public string pic { get; set; default = ""; }
        public string source { get; set; default = ""; }

        public Json.Object to_json_object () {
            var obj = new Json.Object ();
            obj.set_string_member ("name", name);
            obj.set_string_member ("category", category);
            obj.set_string_member ("url", stored_url (url));
            obj.set_string_member ("pic", stored_url (pic));
            if (source.length > 0) obj.set_string_member ("source", source);
            return obj;
        }

        public static PodcastFeed? from_json_object (Json.Object obj) {
            var name = json_str (obj, "name");
            var url = json_str (obj, "url");
            var id = json_str (obj, "id");
            if (id.length == 0) id = url;
            if (name.length == 0 || id.length == 0) return null;
            var f = new PodcastFeed ();
            f.id = id;
            f.name = name;
            f.category = json_str (obj, "category", tr ("播客", "Podcast"));
            f.url = url;
            f.pic = json_str (obj, "pic");
            f.source = json_str (obj, "source");
            return f;
        }
    }

    public class PlaylistInfo : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public int64 updated_at { get; set; default = 0; }
        public GenericArray<TrackItem> items { get; set; default = new GenericArray<TrackItem> (); }
    }

    public class VIPStatus : Object {
        public string platform { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public bool logged_in { get; set; default = false; }
        public string nickname { get; set; default = ""; }
        public string vip_label { get; set; default = ""; }
        public string token_state { get; set; default = "none"; }
        public string token_reason { get; set; default = ""; }
        public string cookie { get; set; default = ""; }
    }

    public class SourceMeta : Object {
        public string id { get; set; default = ""; }
        public string kind { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string short_name { get; set; default = ""; }
        public bool region { get; set; default = false; }
        public GenericArray<string> regions { get; set; default = new GenericArray<string> (); }
        public bool remote { get; set; default = false; }
        public string login_mode { get; set; default = "none"; }
        public string login_url { get; set; default = ""; }
        public bool supports_qr { get; set; default = false; }
        public string manual_hint { get; set; default = ""; }
        public bool has_playlists { get; set; default = false; }
        public bool has_user_playlists { get; set; default = false; }
        public bool can_export_playlist { get; set; default = false; }
        public string playlist_name { get; set; default = ""; }

        public bool supports_vip () {
            return kind.length == 0 && login_mode.length > 0 && login_mode != "none";
        }
    }

    public class VIPQRStart : Object {
        public string id { get; set; default = ""; }
        public uint8[] image_bytes { get; set; default = {}; }
    }

    public class VIPQRPoll : Object {
        public string status { get; set; default = "wait"; }
        public string message { get; set; default = ""; }
        public GenericArray<VIPStatus>? vips { get; set; default = null; }
    }

    public class TransferExportResult : Object {
        public string kind { get; set; default = ""; }
        public string json { get; set; default = "{}"; }
        public string tianshu { get; set; default = ""; }
        public string filename { get; set; default = ""; }
        public bool empty { get; set; default = false; }
    }

    public class TransferImportResult : Object {
        public string kind { get; set; default = ""; }
        public ServiceSummary? health { get; set; default = null; }
        public GenericArray<VIPStatus>? vips { get; set; default = null; }
    }

    public class TransferStartResult : Object {
        public string id { get; set; default = ""; }
        public string url { get; set; default = ""; }
        public string local_url { get; set; default = ""; }
        public uint8[] qr_bytes { get; set; default = {}; }
        public bool has_lan { get; set; default = false; }
    }

    public class TransferPollResult : Object {
        public string status { get; set; default = "waiting"; }
        public string kind { get; set; default = ""; }
        public bool received { get; set; default = false; }
        public ServiceSummary? health { get; set; default = null; }
        public GenericArray<VIPStatus>? vips { get; set; default = null; }
    }

    public class UpdateInfo : Object {
        public string current_version { get; set; default = ""; }
        public bool has_update { get; set; default = false; }
        public string server_current_version { get; set; default = ""; }
        public bool server_has_update { get; set; default = false; }
        public string latest_version { get; set; default = ""; }
        public string published_at { get; set; default = ""; }
        public string release_notes { get; set; default = ""; }
        public string release_url { get; set; default = ""; }
        public string download_url { get; set; default = ""; }
        public string asset_name { get; set; default = ""; }
        public int64 asset_size { get; set; default = 0; }
        public string sha256 { get; set; default = ""; }
        public string checked_at { get; set; default = ""; }

        public static string normalize_version (string raw) {
            var s = raw.strip ();
            if (s.has_prefix ("v") || s.has_prefix ("V")) s = s.substring (1).strip ();
            return s;
        }

        public string normalized_current_version () {
            var v = normalize_version (current_version);
            if (v.length == 0) v = normalize_version (BuildInfo.version ());
            return v;
        }

        public string normalized_latest_version () {
            return normalize_version (latest_version);
        }

        public string preferred_url () {
            var dl = download_url.strip ();
            if (dl.length > 0) return dl;
            return release_url.strip ();
        }
    }

    public class ServiceSummary : Object {
        public bool library_scanning { get; set; default = false; }
        public string library_status { get; set; default = "ready"; }
        public bool library { get; set; default = true; }
        public string root_dir { get; set; default = ""; }
        public string remote_url { get; set; default = ""; }
        public bool read_only { get; set; default = false; }
        public string remote_error { get; set; default = ""; }
        public string message { get; set; default = ""; }
        public string focus { get; set; default = ""; }
        public bool is_remote () { return remote_url.length > 0; }
        public bool can_write_library () { return library_status != "disabled" && !read_only; }
        public GenericArray<string> sources { get; set; default = new GenericArray<string> (); }
        public GenericArray<string> online_sources { get; set; default = new GenericArray<string> (); }
        public GenericArray<SourceMeta> source_meta { get; set; default = new GenericArray<SourceMeta> (); }
        public GenericArray<string> podcast_sources { get; set; default = new GenericArray<string> (); }
        public GenericArray<string> radio_sources { get; set; default = new GenericArray<string> (); }

        public bool has_source_tab (string tab) {
            for (int i = 0; i < sources.length; i++) {
                if (sources[i] == tab) return true;
            }
            return false;
        }

        public SourceMeta? find_source_meta (string id, string kind = "") {
            for (int i = 0; i < source_meta.length; i++) {
                if (source_meta[i].kind == kind && source_meta[i].id == id) return source_meta[i];
            }
            return null;
        }

        public bool feed_is_remote (string kind, string id) {
            var m = find_source_meta (id, kind);
            if (m != null) return m.remote;
            return false;
        }

        public string feed_region_id (string kind) {
            for (int i = 0; i < source_meta.length; i++) {
                if (source_meta[i].kind == kind && source_meta[i].region) return source_meta[i].id;
            }
            return "";
        }

        public GenericArray<string> feed_regions (string kind, string id = "") {
            var target = id.length > 0 ? id : feed_region_id (kind);
            if (target.length > 0) {
                var m = find_source_meta (target, kind);
                if (m != null) return m.regions;
            }
            return new GenericArray<string> ();
        }

        public bool has_vip_sources () {
            for (int i = 0; i < source_meta.length; i++) {
                if (source_meta[i].supports_vip ()) return true;
            }
            return false;
        }

        public string source_short_name (string id) {
            var m = find_source_meta (id);
            if (m != null && m.short_name.length > 0) return m.short_name;
            return provider_short_name (id);
        }

        public string podcast_source_label (string id) {
            var m = find_source_meta (id, "podcast");
            return (m != null && m.short_name.length > 0) ? m.short_name : id;
        }

        public string radio_source_label (string id) {
            var m = find_source_meta (id, "radio");
            return (m != null && m.short_name.length > 0) ? m.short_name : id;
        }
    }

    public class LocalLibraryPage : Object {
        public GenericArray<TrackItem> tracks { get; set; default = new GenericArray<TrackItem> (); }
        public int total { get; set; default = 0; }
        public bool scanning { get; set; default = false; }
        public GenericArray<string> dirs { get; set; default = new GenericArray<string> (); }
        public HashTable<string, int> dir_counts { get; set; default = new HashTable<string, int> (str_hash, str_equal); }
        public string root { get; set; default = ""; }
        public TransferImportResult? transfer { get; set; default = null; }
    }

    public class LyricLine : Object {
        public double time_sec { get; set; default = 0.0; }
        public string text { get; set; default = ""; }
    }

    public class ProgressEntry : Object {
        public double position { get; set; default = 0.0; }
        public double duration { get; set; default = 0.0; }
        public bool played { get; set; default = false; }
        public int64 updated_at { get; set; default = 0; }
    }

    private static HashTable<string, string>? iso_region_cache = null;

    private static string? lookup_iso_region_name (string up) {
        if (iso_region_cache == null) {
            iso_region_cache = new HashTable<string, string> (str_hash, str_equal);
            const string path = "/usr/share/iso-codes/json/iso_3166-1.json";
            if (FileUtils.test (path, FileTest.IS_REGULAR)) {
                try {
                    var parser = new Json.Parser ();
                    parser.load_from_file (path);
                    var root = parser.get_root ();
                    var obj = (root != null && root.get_node_type () == Json.NodeType.OBJECT) ? root.get_object () : null;
                    if (obj != null && obj.has_member ("3166-1")) {
                        var arr = obj.get_array_member ("3166-1");
                        for (uint i = 0; i < arr.get_length (); i++) {
                            var item = arr.get_object_element (i);
                            var code = json_str (item, "alpha_2").up ();
                            if (code.length != 2) continue;
                            var raw = json_str (item, "common_name");
                            if (raw.length == 0) raw = json_str (item, "name");
                            if (raw.length > 0) iso_region_cache.insert (code, GLib.dgettext ("iso_3166-1", raw));
                        }
                    }
                } catch (Error e) {}
            }
        }
        return iso_region_cache.lookup (up);
    }

    public string region_display_name (string code, bool is_radio = false) {
        var up = code.up ();
        if (is_radio && up.length == 0) return tr ("全球", "Global");
        switch (up) {
            case "CN": return tr ("中国", "China");
            case "HK": return tr ("中国香港", "Hong Kong");
            case "MO": return tr ("中国澳门", "Macao");
            case "TW": return tr ("中国台湾", "Taiwan");
            case "US": return tr ("美国", "United States");
            case "GB": return tr ("英国", "United Kingdom");
            case "JP": return tr ("日本", "Japan");
            case "KR": return tr ("韩国", "South Korea");
            case "DE": return tr ("德国", "Germany");
            case "FR": return tr ("法国", "France");
            case "SG": return tr ("新加坡", "Singapore");
            case "CA": return tr ("加拿大", "Canada");
            case "AU": return tr ("澳大利亚", "Australia");
            default:
                if (up.length == 2) {
                    var iso = lookup_iso_region_name (up);
                    if (iso != null && iso.length > 0) return iso;
                }
                return up.length > 0 ? up : "CN";
        }
    }

    /** 音源中文名映射表（由内核下发，全局共享）。 */
    public class SourceNames : Object {
        private static Mutex mu;
        private static HashTable<string, string>? name_map = null;

        public static void update (GenericArray<SourceMeta> metas) {
            var map = new HashTable<string, string> (str_hash, str_equal);
            for (int i = 0; i < metas.length; i++) {
                var m = metas[i];
                var label = m.short_name.length > 0 ? m.short_name : (m.name.length > 0 ? m.name : m.id);
                map.insert (m.kind.length == 0 ? m.id : @"$(m.kind):$(m.id)", label);
            }
            mu.lock ();
            name_map = map;
            mu.unlock ();
        }

        public static string lookup (string code, string kind = "") {
            if (code.length == 0) return "";
            mu.lock ();
            string? v = null;
            if (name_map != null) {
                if (kind.length > 0) v = name_map.lookup (@"$kind:$code");
                if (v == null || v.length == 0) v = name_map.lookup (code);
            }
            mu.unlock ();
            return (v != null && v.length > 0) ? v : code;
        }
    }

    public void update_source_names (GenericArray<SourceMeta> metas) {
        SourceNames.update (metas);
    }

    public string lookup_source_name (string code, string kind = "") {
        return SourceNames.lookup (code, kind);
    }

    public string provider_short_name (string code) {
        return code.length > 0 ? lookup_source_name (code) : tr ("在线", "Online");
    }

    public string provider_full_name (string code) {
        return code.length > 0 ? lookup_source_name (code) : tr ("在线音乐", "Online Music");
    }

    public string format_time (double sec) {
        if (!sec.is_finite () || sec < 0.0) return "00:00";
        int total = (int) Math.floor (sec);
        int m = total / 60;
        int s = total % 60;
        return "%02d:%02d".printf (m, s);
    }


    private string join_parts (GenericArray<string> parts, string fallback) {
        if (parts.length == 0) return fallback;
        var sb = new StringBuilder ();
        for (int i = 0; i < parts.length; i++) {
            if (i > 0) sb.append (" · ");
            sb.append (parts[i]);
        }
        return sb.str;
    }

    public string json_str (Json.Object obj, string member, string fallback = "") {
        if (!obj.has_member (member)) return fallback;
        var node = obj.get_member (member);
        if (node == null || node.get_node_type () != Json.NodeType.VALUE) return fallback;
        var val = node.get_string ();
        return val != null ? val : fallback;
    }

    public bool json_bool (Json.Object obj, string member, bool fallback = false) {
        if (!obj.has_member (member)) return fallback;
        var node = obj.get_member (member);
        if (node == null || node.get_node_type () != Json.NodeType.VALUE) return fallback;
        return node.get_boolean ();
    }

    public int64 json_int (Json.Object obj, string member, int64 fallback = 0) {
        if (!obj.has_member (member)) return fallback;
        var node = obj.get_member (member);
        if (node == null || node.get_node_type () != Json.NodeType.VALUE) return fallback;
        return node.get_int ();
    }

    public double json_double (Json.Object obj, string member, double fallback = 0.0) {
        if (!obj.has_member (member)) return fallback;
        var node = obj.get_member (member);
        if (node == null || node.get_node_type () != Json.NodeType.VALUE) return fallback;
        return node.get_double ();
    }

    public string stored_url (string raw, bool sanitize = false) {
        return sanitize ? strip_sensitive_query (raw) : raw;
    }

    public string strip_sensitive_query (string raw) {
        if (raw.length == 0) return "";
        int q = raw.index_of_char ('?');
        if (q < 0) return raw;
        var base_part = raw.substring (0, q);
        var query_part = raw.substring (q + 1);
        var kept = new GenericArray<string> ();
        foreach (var pair in query_part.split ("&")) {
            if (pair.length == 0) continue;
            int eq = pair.index_of_char ('=');
            var k = (eq >= 0 ? pair.substring (0, eq) : pair).down ();
            if (k == "token" || k == "access_token" || k == "authorization" || k == "cookie" || k == "password") {
                continue;
            }
            kept.add (pair);
        }
        if (kept.length == 0) return base_part;
        var sb = new StringBuilder (base_part);
        sb.append_c ('?');
        for (int i = 0; i < kept.length; i++) {
            if (i > 0) sb.append_c ('&');
            sb.append (kept[i]);
        }
        return sb.str;
    }
}

namespace Muziko {

    public class CoverImage : Gtk.Box {
        private const int MAX_CACHE_ITEMS = 180;
        private const int MAX_DECODE_DIM = 160;
        private const int MAX_DECODE_DIM_HD = 512;
        private const int64 FAIL_COOLDOWN_US = 60 * 1000 * 1000;

        private static Soup.Session? http_session = null;
        private static HashTable<string, Gdk.Texture>? tex_cache = null;
        private static GenericArray<string>? tex_order = null;
        private static HashTable<string, int64?>? failed_at = null;
        private static HashTable<string, GenericArray<CoverImage>>? local_inflight = null;
        private static GenericArray<string>? local_pending = null;
        private static int local_active = 0;
        private static HashTable<string, GenericArray<CoverImage>>? http_inflight = null;
        private static int http_decode_active = 0;
        private static GenericArray<HttpDecodeJob>? http_decode_pending = null;

        private class HttpDecodeJob {
            public string key;
            public Bytes bytes;
            public HttpDecodeJob (string k, Bytes b) { key = k; bytes = b; }
        }
        private int box_size;
        private bool is_large = false;
        private string loaded_url = "";
        private string fallback_kind = "";

        public CoverImage (string pic_url, int size, bool large = false, string fallback_kind = "") {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.box_size = size;
            this.is_large = large;
            this.fallback_kind = fallback_kind;
            set_size_request (size, size);
            hexpand = false;
            vexpand = false;
            halign = Gtk.Align.CENTER;
            valign = Gtk.Align.CENTER;
            overflow = Gtk.Overflow.HIDDEN;
            add_css_class (large ? "mz-cover-lg" : "mz-cover");

            show_placeholder ();
            if (pic_url.length > 0) {
                set_cover_url (pic_url);
            }
        }

        public void set_box_size (int size) {
            if (size == box_size) return;
            box_size = size;
            set_size_request (size, size);
            var cached = loaded_url.length > 0 ? get_cache ().lookup (loaded_url) : null;
            if (cached != null) apply_texture (cached);
            else show_placeholder ();
        }

        public static bool is_local_cover_uri (string raw_url) {
            return raw_url.has_prefix ("/") && !raw_url.has_prefix ("//");
        }

        private static HashTable<string, Gdk.Texture> get_cache () {
            if (tex_cache == null) {
                tex_cache = new HashTable<string, Gdk.Texture> (str_hash, str_equal);
                tex_order = new GenericArray<string> ();
            }
            return tex_cache;
        }

        private static void cache_insert (string key, Gdk.Texture tex) {
            var c = get_cache ();
            if (!c.contains (key)) {
                if (tex_order.length >= MAX_CACHE_ITEMS) {
                    int drop = 40;
                    for (int i = 0; i < drop && tex_order.length > 0; i++) {
                        var oldest = tex_order[0];
                        tex_order.remove_index (0);
                        c.remove (oldest);
                    }
                }
                tex_order.add (key);
            }
            c.insert (key, tex);
        }

        private static Gdk.Pixbuf? decode_pixbuf_offthread (uint8[] data, int max_dim) {
            if (data.length == 0) return null;
            try {
                var loader = new Gdk.PixbufLoader ();
                loader.size_prepared.connect ((w, h) => {
                    if (w > max_dim || h > max_dim) {
                        double scale = (double) max_dim / (double) int.max (w, h);
                        loader.set_size (int.max (1, (int) Math.round (w * scale)), int.max (1, (int) Math.round (h * scale)));
                    }
                });
                loader.write (data);
                loader.close ();
                return loader.get_pixbuf ();
            } catch (Error e) {
                return null;
            }
        }

        private static void deliver_decoded_texture (HashTable<string, GenericArray<CoverImage>>? map, string target, Gdk.Pixbuf? pb) {
            GenericArray<CoverImage>? waiters = map != null ? map.lookup (target) : null;
            if (map != null) map.remove (target);
            if (pb == null) {
                if (map == http_inflight) {
                    record_failure (target.has_prefix ("hd:") ? target.substring (3) : target);
                }
                return;
            }
            var tex = Gdk.Texture.for_pixbuf (pb);
            cache_insert (target, tex);
            if (waiters != null) {
                for (uint i = 0; i < waiters.length; i++) {
                    if (waiters[i].loaded_url == target && waiters[i].get_parent () != null) {
                        waiters[i].apply_texture (tex);
                    }
                }
            }
        }

        private static void pump_local_pic_queue () {
            while (local_active < 4 && local_pending != null && local_pending.length > 0) {
                string target = local_pending[local_pending.length - 1];
                local_pending.remove_index (local_pending.length - 1);
                var pending = local_inflight != null ? local_inflight.lookup (target) : null;
                uint wi = 0;
                while (pending != null && wi < pending.length && pending[wi].loaded_url != target) wi++;
                if (pending == null || wi >= pending.length) {
                    if (local_inflight != null) local_inflight.remove (target);
                    continue;
                }
                local_active++;
                new Thread<void> ("muziko-local-pic", () => {
                    Gdk.Pixbuf? pb = null;
                    bool hd = target.has_prefix ("hd:");
                    string fetch_url = hd ? target.substring (3) : target;
                    try {
                        var raw = new MuzikoClient ().fetch_local_pic (fetch_url);
                        if (raw != null && raw.length > 0) pb = decode_pixbuf_offthread (raw, hd ? MAX_DECODE_DIM_HD : MAX_DECODE_DIM);
                    } catch (ServiceError e) {}
                    Idle.add (() => {
                        local_active--;
                        deliver_decoded_texture (local_inflight, target, pb);
                        pump_local_pic_queue ();
                        return Source.REMOVE;
                    });
                });
            }
        }

        private static void record_failure (string raw_url) {
            if (failed_at == null) failed_at = new HashTable<string, int64?> (str_hash, str_equal);
            if (failed_at.size () > 200) failed_at.remove_all ();
            failed_at.insert (raw_url, get_monotonic_time ());
        }

        private static bool is_in_cooldown (string raw_url) {
            var ts = failed_at != null ? failed_at.lookup (raw_url) : null;
            if (ts == null) return false;
            if (get_monotonic_time () - ts < FAIL_COOLDOWN_US) return true;
            failed_at.remove (raw_url);
            return false;
        }

        private static void pump_http_decode_queue () {
            while (http_decode_active < 4 && http_decode_pending != null && http_decode_pending.length > 0) {
                var job = http_decode_pending[http_decode_pending.length - 1];
                http_decode_pending.remove_index (http_decode_pending.length - 1);
                string target = job.key;
                var pending = http_inflight != null ? http_inflight.lookup (target) : null;
                uint wi = 0;
                while (pending != null && wi < pending.length && (pending[wi].loaded_url != target || pending[wi].get_parent () == null)) wi++;
                if (pending == null || wi >= pending.length) {
                    if (http_inflight != null) http_inflight.remove (target);
                    continue;
                }
                http_decode_active++;
                Bytes raw_bytes = job.bytes;
                new Thread<void> ("muziko-img-decode", () => {
                    var pb = decode_pixbuf_offthread (raw_bytes.get_data (), target.has_prefix ("hd:") ? MAX_DECODE_DIM_HD : MAX_DECODE_DIM);
                    Idle.add (() => {
                        http_decode_active--;
                        deliver_decoded_texture (http_inflight, target, pb);
                        pump_http_decode_queue ();
                        return Source.REMOVE;
                    });
                });
            }
        }

        private static Soup.Session get_session () {
            if (http_session == null) {
                http_session = new Soup.Session ();
                http_session.timeout = 8;
                http_session.user_agent = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
            }
            return http_session;
        }

        private void show_placeholder () {
            clear_children ();
            string icon_name = fallback_kind == "podcast"
                ? "mz-podcast-symbolic"
                : (fallback_kind == "radio" ? "mz-radio-symbolic" : "mz-music-symbolic");
            var slot = new Gtk.Overlay ();
            slot.set_size_request (box_size, box_size);
            slot.hexpand = false;
            slot.vexpand = false;
            var bg = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            bg.set_size_request (box_size, box_size);
            slot.child = bg;
            var icon = new Gtk.Image.from_icon_name (icon_name);
            icon.pixel_size = (box_size / 2).clamp (18, 56);
            icon.halign = Gtk.Align.CENTER;
            icon.valign = Gtk.Align.CENTER;
            icon.add_css_class ("mz-muted");
            slot.add_overlay (icon);
            append (slot);
        }

        private void clear_children () {
            Gtk.Widget? child = get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                remove (child);
                child = next;
            }
        }

        public void set_cover_url (string pic_url, string? kind = null) {
            bool kind_changed = kind != null && kind != fallback_kind;
            if (kind != null) fallback_kind = kind;
            var trimmed = pic_url.strip ();
            var cache_key = (trimmed.length > 0 && is_large) ? ("hd:" + trimmed) : trimmed;
            if (cache_key == loaded_url) {
                if (kind_changed && trimmed.length == 0) show_placeholder ();
                return;
            }
            loaded_url = cache_key;
            if (trimmed.length == 0) {
                show_placeholder ();
                return;
            }

            var cached = get_cache ().lookup (cache_key);
            if (cached != null) {
                apply_texture (cached);
                return;
            }

            show_placeholder ();
            if (is_local_cover_uri (trimmed)) {
                if (local_inflight == null) local_inflight = new HashTable<string, GenericArray<CoverImage>> (str_hash, str_equal);
                if (local_pending == null) local_pending = new GenericArray<string> ();
                var waiters = local_inflight.lookup (cache_key);
                if (waiters != null) { if (!waiters.find (this, null)) waiters.add (this); return; }
                var list = new GenericArray<CoverImage> ();
                list.add (this);
                local_inflight.insert (cache_key, list);
                local_pending.add (cache_key);
                pump_local_pic_queue ();
                return;
            }

            if (trimmed.has_prefix ("http://") || trimmed.has_prefix ("https://")) {
                if (is_in_cooldown (trimmed)) return;
                if (http_inflight == null) http_inflight = new HashTable<string, GenericArray<CoverImage>> (str_hash, str_equal);
                var existing = http_inflight.lookup (cache_key);
                if (existing != null) { if (!existing.find (this, null)) existing.add (this); return; }
                var waiters = new GenericArray<CoverImage> ();
                waiters.add (this);
                http_inflight.insert (cache_key, waiters);
                start_http_cover_fetch (cache_key);
            }
        }

        private static void start_http_cover_fetch (string target) {
            var raw_url = target.has_prefix ("hd:") ? target.substring (3) : target;
            var msg = new Soup.Message ("GET", raw_url);
            if (msg == null) {
                if (http_inflight != null) http_inflight.remove (target);
                record_failure (raw_url);
                return;
            }
            get_session ().send_and_read_async.begin (msg, Priority.LOW, null, (obj, res) => {
                Bytes? b = null;
                uint status = 0;
                try {
                    b = get_session ().send_and_read_async.end (res);
                    status = (uint) msg.get_status ();
                } catch (Error e) {}
                if (status < 200 || status >= 300 || b == null || b.get_size () == 0) {
                    if (http_inflight != null) http_inflight.remove (target);
                    record_failure (raw_url);
                    return;
                }
                if (failed_at != null) failed_at.remove (raw_url);
                if (http_decode_pending == null) http_decode_pending = new GenericArray<HttpDecodeJob> ();
                http_decode_pending.add (new HttpDecodeJob (target, b));
                pump_http_decode_queue ();
            });
        }

        private class CoverPaint : Gtk.Widget {
            private Gdk.Texture tex;
            private int target_size;

            public CoverPaint (Gdk.Texture tex, int size) {
                this.tex = tex;
                this.target_size = size;
                this.overflow = Gtk.Overflow.HIDDEN;
                this.hexpand = false;
                this.vexpand = false;
            }

            public override void measure (
                Gtk.Orientation orientation,
                int for_size,
                out int minimum,
                out int natural,
                out int minimum_baseline,
                out int natural_baseline
            ) {
                minimum = target_size;
                natural = target_size;
                minimum_baseline = -1;
                natural_baseline = -1;
            }

            public override void snapshot (Gtk.Snapshot snapshot) {
                float w = (float) get_width ();
                float h = (float) get_height ();
                if (w <= 0 || h <= 0) return;
                float tw = (float) tex.get_width ();
                float th = (float) tex.get_height ();
                if (tw <= 0 || th <= 0) return;
                float scale = float.max (w / tw, h / th);
                float dw = tw * scale;
                float dh = th * scale;
                float dx = (w - dw) * 0.5f;
                float dy = (h - dh) * 0.5f;
                var rect = Graphene.Rect () {
                    origin = Graphene.Point () { x = dx, y = dy },
                    size = Graphene.Size () { width = dw, height = dh }
                };
                snapshot.append_texture (tex, rect);
            }
        }

        private void apply_texture (Gdk.Texture tex) {
            clear_children ();
            if (!is_large) {
                append (new CoverPaint (tex, box_size));
                return;
            }
            var pic = new Gtk.Picture.for_paintable (tex);
            pic.can_shrink = true;
            pic.content_fit = Gtk.ContentFit.COVER;
            pic.set_size_request (box_size, box_size);
            append (pic);
        }
    }
}

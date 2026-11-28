package org.muziko.player

import org.json.JSONObject

enum class AudioQuality(val value: String, private val zhLabel: String, private val enLabel: String) {
    STANDARD("128k", "标准", "Standard"),
    HIGH("320k", "极高", "High"),
    LOSSLESS("lossless", "无损", "Lossless");

    val label: String get() = tr(zhLabel, enLabel)

    companion object {
        fun fromValue(v: String?): AudioQuality =
            entries.firstOrNull { it.value.equals(v, ignoreCase = true) } ?: HIGH
    }
}

enum class PlayMode(val value: String, private val zhLabel: String, private val enLabel: String, val symbol: String) {
    LIST("list", "列表循环", "Repeat All", "↻"),
    SINGLE("single", "单曲循环", "Repeat One", "↻1"),
    SHUFFLE("shuffle", "随机播放", "Shuffle", "⇄"),
    ORDER("order", "顺序播放", "Sequential", "→");

    val label: String get() = tr(zhLabel, enLabel)

    fun next(): PlayMode = entries[(ordinal + 1) % entries.size]

    companion object {
        fun fromValue(v: String?): PlayMode =
            entries.firstOrNull { it.value.equals(v, ignoreCase = true) } ?: LIST
    }
}

data class TrackItem(
    val key: String,
    val kind: String,
    val title: String,
    val artist: String = "",
    val album: String = "",
    val dir: String = "",
    val duration: String = "",
    val source: String = "",
    val rid: String = "",
    val pic: String = "",
    val url: String,
    val directUrl: String = "",
    val category: String = "",
    val vipTag: String = "",
    val vipPlayable: Boolean = false,
    val pubDate: String = "",
    val savedAt: Long = 0L,
    val rawUrl: String = "",
    val codec: String = "",
    val bitrate: Int = 0,
    val country: String = "",
    val tags: String = ""
) {
    val isLive: Boolean get() = kind == "radio"
    val supportsLyrics: Boolean get() = kind != "radio" && kind != "podcast"
    val isDownloadable: Boolean get() = kind == "online" && source.isNotEmpty() && rid.isNotEmpty()
    val localFile: String get() = rid.ifEmpty { if (key.startsWith("library:")) key.removePrefix("library:") else "" }
    val displayCategory: String get() = category.ifEmpty { tr("电台", "Radio") }

    val sourceLabel: String
        get() = when (kind) {
            "radio" -> if (source.isEmpty()) tr("电台", "Radio") else sourceName(source, "radio") ?: source
            "podcast" -> if (source.isEmpty()) tr("播客", "Podcast") else sourceName(source, "podcast") ?: source
            "library" -> tr("曲库", "Lib")
            else -> providerName(source)
        }

    val subtitle: String
        get() = when (kind) {
            "radio" -> {
                val codecInfo = listOf(
                    codec.uppercase(),
                    if (bitrate > 0) "${bitrate}k" else ""
                ).filter { it.isNotEmpty() }.joinToString(" ")
                val streamKind = if (directUrl.startsWith("https://")) tr("HTTPS 直连", "HTTPS Direct") else tr("实时直播流", "Live Stream")
                listOf(displayCategory, codecInfo, tags, streamKind).filter { it.isNotEmpty() }.joinToString(" · ")
            }
            "library" -> listOf(artist, album, dir).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { tr("本地曲库", "Local Library") }
            "podcast" -> listOf(artist, pubDate, duration).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { tr("精选播客", "Featured Podcast") }
            else -> listOf(artist, album, duration).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { sourceLabel }
        }

    val playerSubtitle: String
        get() = when (kind) {
            "radio" -> {
                val codecInfo = listOf(codec.uppercase(), if (bitrate > 0) "${bitrate}k" else "").filter { it.isNotEmpty() }.joinToString(" ")
                listOf(category, codecInfo).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { tr("网络电台", "Radio") }
            }
            "podcast" -> listOf(artist, pubDate).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { tr("精选播客", "Featured Podcast") }
            else -> listOf(artist, album).filter { it.isNotEmpty() }.joinToString(" · ").ifEmpty { if (kind == "library") tr("本地曲库", "Local Library") else sourceLabel }
        }

    fun toJson(): JSONObject = JSONObject().apply {
        put("key", key)
        put("kind", kind)
        put("title", title)
        put("artist", artist)
        put("album", album)
        put("dir", dir)
        put("duration", duration)
        put("source", source)
        put("rid", rid)
        put("pic", pic)
        put("url", url)
        put("directUrl", directUrl)
        put("category", category)
        put("vipTag", vipTag)
        put("vipPlayable", vipPlayable)
        put("pubDate", pubDate)
        if (savedAt > 0L) put("savedAt", savedAt)
        if (rawUrl.isNotEmpty()) put("rawUrl", rawUrl)
        if (codec.isNotEmpty()) put("codec", codec)
        if (bitrate > 0) put("bitrate", bitrate)
        if (country.isNotEmpty()) put("country", country)
        if (tags.isNotEmpty()) put("tags", tags)
    }

    fun forPersistence(): TrackItem {
        val normKey = canonicalKey(key, kind, source, rid, url)
        return copy(
            key = normKey,
            url = stripLoopbackOrigin(url),
            pic = stripLoopbackOrigin(pic),
            directUrl = stripLoopbackOrigin(directUrl),
            rawUrl = stripLoopbackOrigin(rawUrl)
        )
    }


    companion object {
        private val LOOPBACK_PREFIX = Regex("""^https?://(?:127\.0\.0\.1|localhost)(?::\d+)?(?=/|$)""", RegexOption.IGNORE_CASE)

        fun stripLoopbackOrigin(raw: String): String {
            val s = raw
            if (s.isEmpty()) return ""
            return if (LOOPBACK_PREFIX.containsMatchIn(s)) LOOPBACK_PREFIX.replace(s, "") else s
        }

        fun normalizeKey(rawKey: String): String {
            val s = rawKey
            if (s.isEmpty()) return ""
            val stripped = stripLoopbackOrigin(s)
            return when {
                stripped.startsWith("/m/") -> {
                    val path = stripped.removePrefix("/m/").substringBefore("?")
                    val decoded = try { java.net.URLDecoder.decode(path.replace("+", "%2B"), "UTF-8") } catch (_: Throwable) { path }
                    "library:$decoded"
                }
                stripped.startsWith("/radio/") -> "radio:" + stripped.removePrefix("/radio/").substringBefore("?")
                stripped.startsWith("/podcast/") -> "podcast:" + stripped.removePrefix("/podcast/").substringBefore("?")
                stripped.startsWith("/r/") -> {
                    val parts = stripped.removePrefix("/r/").substringBefore("?").split("/", limit = 2)
                    if (parts.size == 2 && parts[0].isNotEmpty() && parts[1].isNotEmpty()) "${parts[0]}:${parts[1]}" else stripped
                }
                else -> stripped
            }
        }

        fun canonicalKey(rawKey: String, kind: String, source: String, rid: String, url: String): String {
            if (source.isNotEmpty() && rid.isNotEmpty()) return "$source:$rid"
            val nk = normalizeKey(rawKey)
            if (nk.isNotEmpty()) return nk
            val fromUrl = normalizeKey(url)
            if (fromUrl.isNotEmpty()) return fromUrl
            return "$kind:$url"
        }

        @Volatile private var sourceNames: Map<String, String> = emptyMap()

        fun updateSourceNames(metas: List<SourceMeta>) {
            sourceNames = metas.associate { (if (it.kind.isEmpty()) it.id else "${it.kind}:${it.id}") to it.short.ifEmpty { it.name.ifEmpty { it.id } } }
        }

        fun sourceName(id: String, kind: String = ""): String? = if (id.isEmpty()) null else sourceNames.let { (if (kind.isNotEmpty()) it["$kind:$id"] else null) ?: it[id] }

        fun providerName(src: String): String = if (src.isEmpty()) tr("曲库", "Lib") else sourceName(src) ?: src

        private val REGION_ZH_OVERRIDES = mapOf("CN" to "中国", "HK" to "中国香港", "MO" to "中国澳门", "TW" to "中国台湾")

        fun regionDisplayName(code: String, isRadio: Boolean = false): String {
            val c = code.uppercase()
            if (c.isEmpty()) return if (isRadio) tr("全球", "Global") else tr("中国", "China")
            if (MuzikoL10n.isZh) {
                REGION_ZH_OVERRIDES[c]?.let { return it }
                if (c.length == 2) {
                    val n = java.util.Locale("", c).getDisplayCountry(java.util.Locale.SIMPLIFIED_CHINESE)
                    if (n.isNotEmpty() && !n.equals(c, ignoreCase = true)) return n
                }
            } else if (c.length == 2) {
                val n = java.util.Locale("", c).getDisplayCountry(java.util.Locale.US)
                if (n.isNotEmpty() && !n.equals(c, ignoreCase = true)) return n
            }
            return c
        }

        fun fromJson(o: JSONObject): TrackItem? {
            val title = o.optString("title").ifEmpty { o.optString("name") }
            val url = o.optString("url").ifEmpty { o.optString("streamUrl") }
            val source = o.optString("source")
            val rid = o.optString("rid")
            val kind = o.optString("kind", "online").ifEmpty { "online" }
            if (title.isEmpty()) return null
            if (kind == "online") {
                if (source.isEmpty() || rid.isEmpty()) return null
            } else if (url.isEmpty()) {
                return null
            }
            val key = canonicalKey(o.optString("key"), kind, source, rid, url)
            return TrackItem(
                key = key,
                kind = kind,
                title = title,
                artist = o.optString("artist"),
                album = o.optString("album"),
                dir = o.optString("dir"),
                duration = o.optString("duration"),
                source = source,
                rid = rid,
                pic = o.optString("pic"),
                url = url,
                directUrl = o.optString("directUrl"),
                category = o.optString("category"),
                vipTag = o.optString("vipTag"),
                vipPlayable = o.optBoolean("vipPlayable", false),
                pubDate = o.optString("pubDate"),
                savedAt = o.optLong("savedAt", 0L),
                rawUrl = o.optString("rawUrl"),
                codec = o.optString("codec"),
                bitrate = o.optInt("bitrate", 0),
                country = o.optString("country"),
                tags = o.optString("tags")
            )
        }
    }
}

data class BoardInfo(val id: String, val name: String, val source: String)

data class PodcastBoard(val id: String, val name: String)

data class PodcastFeed(val id: String, val name: String, val category: String, val url: String, val pic: String = "", val source: String = "")

data class PodcastBoardsResult(val boards: List<PodcastBoard>, val feeds: List<PodcastFeed>)

data class CountryOption(val id: String, val name: String)

data class RadioBoard(val id: String, val name: String)

data class BoardTracksPage(
    val tracks: List<TrackItem>,
    val hasMore: Boolean = false
)

data class BoardsResult(
    val boards: List<BoardInfo>,
    val firstBoardId: String = "",
    val tracks: List<TrackItem> = emptyList(),
    val hasMore: Boolean = false
)

data class RadioBoardsResult(
    val boards: List<RadioBoard>,
    val stations: List<TrackItem>,
    val countries: List<CountryOption> = emptyList()
)

data class PodcastResolveResult(
    val mode: String,
    val list: List<PodcastFeed> = emptyList(),
    val feed: PodcastFeed? = null,
    val episodes: List<TrackItem> = emptyList()
)

data class RadioResolveResult(
    val mode: String,
    val list: List<TrackItem> = emptyList()
)

data class PlaylistInfo(val id: String, val name: String, val items: List<TrackItem>, val updatedAt: Long = 0)

data class SourceMeta(
    val id: String,
    val kind: String = "",
    val name: String = "",
    val short: String = "",
    val region: Boolean = false,
    val regions: List<String> = emptyList(),
    val remote: Boolean = false,
    val loginMode: String = "none",
    val loginUrl: String = "",
    val mobileUrl: String = "",
    val supportsQr: Boolean = false,
    val loginKeys: List<String> = emptyList(),
    val loginNeed: List<String> = emptyList(),
    val manualHint: String = ""
) {
    val supportsVip: Boolean get() = kind.isEmpty() && loginMode.isNotEmpty() && loginMode != "none"
    val supportsWebLogin: Boolean get() = supportsVip && loginUrl.isNotEmpty()
}

data class VIPQRStart(val id: String, val imageBytes: ByteArray)
data class VIPQRPoll(val status: String, val message: String = "", val vips: List<VIPStatus>? = null)

data class ServerFeatures(
    val sources: List<String> = listOf("library"),
    val libraryStatus: String = "ready",
    val library: Boolean = true,
    val online: Boolean = false,
    val podcast: Boolean = false,
    val radio: Boolean = false,
    val onlineSources: List<String> = emptyList(),
    val podcastSources: List<String> = emptyList(),
    val radioSources: List<String> = emptyList(),
    val sourceMeta: List<SourceMeta> = emptyList(),
    val libraryCount: Int = 0,
    val radioCount: Int = 0,
    val podcastCount: Int = 0,
    val version: String = "",
    val buildTime: String = "",
    val profile: String = "standard",
    val goVersion: String = "",
    val uptimeSec: Int = 0,
    val libraryScanning: Boolean = false,
    val remoteUrl: String = "",
    val remoteWebUrl: String = "",
    val remoteUser: String = "",
    val remoteError: String = ""
) {
    val isRemote: Boolean get() = remoteUrl.isNotEmpty()
    val canWriteLibrary: Boolean get() = libraryStatus != "disabled" && remoteUser.isEmpty()

    fun sourceMetaFor(id: String, kind: String = ""): SourceMeta? =
        sourceMeta.firstOrNull { it.kind == kind && it.id == id }

    fun feedIsRemote(kind: String, id: String): Boolean =
        sourceMetaFor(id, kind)?.remote ?: false

    fun feedRegionId(kind: String): String =
        sourceMeta.firstOrNull { it.kind == kind && it.region }?.id.orEmpty()

    fun feedRegions(kind: String, id: String = ""): List<String> {
        val target = id.ifEmpty { feedRegionId(kind) }
        return if (target.isEmpty()) emptyList() else sourceMetaFor(target, kind)?.regions.orEmpty()
    }

    fun sourceShortName(id: String): String =
        sourceMetaFor(id)?.short?.ifEmpty { null } ?: TrackItem.providerName(id)

    fun podcastSourceLabel(id: String): String = sourceMetaFor(id, "podcast")?.short?.ifEmpty { null } ?: id
    fun radioSourceLabel(id: String): String = sourceMetaFor(id, "radio")?.short?.ifEmpty { null } ?: id
}

data class LocalLibraryResult(
    val tracks: List<TrackItem>,
    val total: Int,
    val scanning: Boolean,
    val dirs: List<String> = emptyList(),
    val dirCounts: Map<String, Int> = emptyMap(),
    val health: ServerFeatures? = null
)

data class OnlineSearchResult(val tracks: List<TrackItem>, val incompleteSources: List<String>)

data class DownloadResult(val file: String, val size: Long, val skipped: Boolean)

data class VIPStatus(
    val platform: String,
    val name: String,
    val loggedIn: Boolean,
    val nickname: String = "",
    val vipLabel: String = "",
    val tokenState: String = "none",
    val tokenReason: String = ""
) {
    val statusBadge: String
        get() = when {
            !loggedIn -> tr("未登录", "Unlinked")
            tokenState == "invalid" -> tr("已失效", "Expired")
            vipLabel.isNotEmpty() -> vipLabel
            else -> tr("已登录", "Linked")
        }
}

data class LrcLine(val timeMs: Long, val text: String)

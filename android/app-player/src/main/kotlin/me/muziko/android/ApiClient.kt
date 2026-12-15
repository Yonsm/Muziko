package me.muziko.android

import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.Locale

data class ResolvedPlayback(
    val url: String,
    val headers: Map<String, String> = emptyMap()
)

/**
 * 进程内 FFI 客户端：直接调用 Go 服务层，不经过 HTTP。
 * 播放由客户端直连上游 CDN（本地曲目用 file://），无需本机代理。
 */
class MuzikoClient {

    private fun call(op: String, args: JSONObject = JSONObject()): JSONObject = try {
        if (op != "userdata_put" && !args.has("lang")) args.put("lang", MuzikoL10n.langCode)
        EmbeddedCore.invoke(op, args)
    } catch (e: Throwable) {
        throw IOException(e.message ?: tr("核心调用失败", "Core call failed"))
    }

    fun setRemote(url: String) {
        call("set_remote", JSONObject().put("url", url))
    }

    fun checkUpdate(
        force: Boolean = false,
        clientVersion: String = BuildConfig.VERSION_NAME,
        arch: String = detectPrimaryArch()
    ): UpdateInfo {
        val args = JSONObject().apply {
            put("platform", "android")
            put("arch", arch)
            put("packageType", "apk")
            put("clientVersion", clientVersion)
            put("force", force)
        }
        val obj = call("check_update", args)
        return UpdateInfo(
            currentVersion = obj.optString("currentVersion").ifEmpty { clientVersion },
            hasUpdate = obj.optBoolean("hasUpdate", false),
            serverCurrentVersion = obj.optString("serverCurrentVersion"),
            serverHasUpdate = obj.optBoolean("serverHasUpdate", false),
            latestVersion = obj.optString("latestVersion"),
            publishedAt = obj.optString("publishedAt"),
            releaseNotes = obj.optString("releaseNotes"),
            releaseUrl = obj.optString("releaseUrl"),
            downloadUrl = obj.optString("downloadUrl"),
            assetName = obj.optString("assetName"),
            assetSize = obj.optLong("assetSize", 0L),
            sha256 = obj.optString("sha256"),
            checkedAt = obj.optString("checkedAt")
        )
    }

    companion object {
        fun detectPrimaryArch(): String {
            val abi = Build.SUPPORTED_ABIS.firstOrNull().orEmpty().lowercase(Locale.ROOT)
            return when {
                abi.contains("arm64") || abi.contains("aarch64") -> "arm64"
                abi.contains("armeabi") || abi.startsWith("arm") -> "armv7"
                abi.contains("x86_64") || abi.contains("amd64") -> "amd64"
                else -> "universal"
            }
        }
    }

    fun fetchFeatures(): ServerFeatures =
        parseFeatures(call("health"))

    private fun parseFeatures(obj: JSONObject): ServerFeatures {
        val h = obj.optJSONObject("health") ?: JSONObject()
        val activeSources = h.optJSONArray("sources")?.let(::jsonStringList) ?: listOf("library")
        val onlineSources = jsonStringList(h.optJSONArray("onlineSources"))
        val podcastSources = jsonStringList(h.optJSONArray("podcastSources"))
        val radioSources = jsonStringList(h.optJSONArray("radioSources"))
        val sourceMeta = parseSourceMeta(h.optJSONArray("sourceMeta"))
        TrackItem.updateSourceNames(sourceMeta)
        val onlineEnabled = activeSources.contains("online") && onlineSources.isNotEmpty()
        val podcastEnabled = activeSources.contains("podcast")
        val radioEnabled = activeSources.contains("radio")
        return ServerFeatures(
            sources = activeSources,
            libraryStatus = h.optString("libraryStatus", "ready").ifEmpty { "ready" },
            library = true,
            online = onlineEnabled,
            podcast = podcastEnabled,
            radio = radioEnabled,
            onlineSources = onlineSources,
            podcastSources = podcastSources,
            radioSources = radioSources,
            sourceMeta = sourceMeta,
            libraryScanning = h.optBoolean("libraryScanning", false),
            remoteUrl = h.optString("remoteUrl"),
            readOnly = h.optBoolean("readOnly", false),
            remoteError = h.optString("remoteError"),
            message = h.optString("message"),
            focus = h.optString("focus")
        )
    }

    private fun parseSourceMeta(arr: JSONArray?): List<SourceMeta> {
        if (arr == null) return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val m = arr.optJSONObject(i) ?: continue
                val id = m.optString("id")
                if (id.isNotEmpty()) {
                    add(
                        SourceMeta(
                            id = id,
                            kind = m.optString("kind"),
                            name = m.optString("name"),
                            short = m.optString("short"),
                            region = m.optBoolean("region", false),
                            regions = jsonStringList(m.optJSONArray("regions")),
                            remote = m.optBoolean("remote", false),
                            loginMode = m.optString("loginMode").ifEmpty { "none" },
                            loginUrl = m.optString("loginUrl"),
                            mobileUrl = m.optString("mobileUrl"),
                            supportsQr = m.optBoolean("supportsQr", false),
                            loginKeys = jsonStringList(m.optJSONArray("loginKeys")),
                            loginNeed = jsonStringList(m.optJSONArray("loginNeed")),
                            manualHint = m.optString("manualHint"),
                            hasPlaylists = m.optBoolean("hasPlaylists", false),
                            hasUserPlaylists = m.optBoolean("hasUserPlaylists", false),
                            canExportPlaylist = m.optBoolean("canExportPlaylist", false),
                            playlistName = m.optString("playlistName", "")
                        )
                    )
                }
            }
        }
    }


    fun fetchLocalDetailed(
        dir: String = "",
        query: String = "",
        offset: Int = 0,
        limit: Int = 200,
        includeDirs: Boolean = false
    ): LocalLibraryResult {
        val args = JSONObject().apply {
            if (dir.isNotEmpty()) put("dir", dir)
            if (query.isNotEmpty()) put("q", query)
            put("offset", offset)
            put("limit", limit.coerceIn(1, 500))
            if (includeDirs) put("dirs", true)
        }
        val obj = call("library", args)
        obj.optJSONObject("transfer")?.let {
            return LocalLibraryResult(emptyList(), 0, false, transfer = parseTransferImport(it))
        }
        val tracks = parseTracks(obj.optJSONArray("tracks") ?: obj.optJSONArray("list"), "library")
        val dirCountsObj = obj.optJSONObject("dirCounts")
        val dirCounts = if (dirCountsObj != null) {
            buildMap {
                val keys = dirCountsObj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    put(k, dirCountsObj.optInt(k, 0))
                }
            }
        } else emptyMap()
        return LocalLibraryResult(
            tracks,
            obj.optInt("total", tracks.size),
            obj.optBoolean("scanning", false),
            jsonStringList(obj.optJSONArray("dirs")),
            dirCounts
        )
    }

    fun rescanLocal() {
        call("rescan")
    }

    fun deleteLocalTrack(file: String) {
        call("library_delete", JSONObject().put("file", file))
    }

    fun fetchBoards(source: String = ""): List<BoardInfo> = fetchBoardsWithFirst(source, includeFirst = false).boards

    fun fetchBoardsWithFirst(source: String = "", includeFirst: Boolean = true, limit: Int = 30): BoardsResult {
        val args = JSONObject().apply {
            if (source.isNotEmpty()) put("source", source)
            if (includeFirst) { put("first", true); put("limit", limit) }
        }
        val obj = call("boards", args)
        val arr = obj.optJSONArray("boards") ?: obj.optJSONArray("list")
        val boards = buildList {
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val b = arr.optJSONObject(i) ?: continue
                    val id = b.optString("id")
                    val name = b.optString("name")
                    val kind = b.optString("kind")
                    if (id.isNotEmpty() && name.isNotEmpty()) add(BoardInfo(id, name, b.optString("source"), kind))
                }
            }
        }
        val firstBoardId = obj.optJSONObject("board")?.optString("id").orEmpty()
        val tracks = parseTracks(obj.optJSONArray("tracks"), "online")
        return BoardsResult(boards, firstBoardId, tracks, obj.optBoolean("hasMore", false), obj.optString("firstError"))
    }

    fun fetchBoardTracksPage(boardId: String, limit: Int = 30, offset: Int = 0, query: String = ""): BoardTracksPage {
        val args = JSONObject().apply {
            put("id", boardId)
            put("limit", limit)
            if (offset > 0) put("offset", offset)
            if (query.isNotEmpty()) put("q", query)
        }
        val obj = call("board", args)
        val tracks = parseTracks(obj.optJSONArray("tracks") ?: obj.optJSONArray("list"), "online")
        return BoardTracksPage(tracks, obj.optBoolean("hasMore", false))
    }

    fun fetchOnlinePlaylists(source: String = "", query: String = "", mine: Boolean = false, limit: Int = 30, offset: Int = 0, refresh: Boolean = false): BoardTracksPage {
        val args = JSONObject().apply {
            put("limit", limit); put("offset", offset.coerceAtLeast(0)); put("mine", mine)
            if (refresh) put("refresh", true)
            if (source.isNotEmpty()) put("source", source)
            if (query.isNotEmpty()) put("q", query)
        }
        val obj = call("playlists", args)
        return BoardTracksPage(parseTracks(obj.optJSONArray("tracks"), "playlist"), obj.optBoolean("hasMore", false))
    }

    fun fetchOnlinePlaylistDetail(source: String = "", id: String = "", input: String = "", limit: Int = 50, offset: Int = 0): Pair<TrackItem, List<TrackItem>> {
        val args = JSONObject().apply {
            put("limit", limit); put("offset", offset.coerceAtLeast(0))
            if (source.isNotEmpty()) put("source", source)
            if (id.isNotEmpty()) put("id", id)
            if (input.isNotEmpty()) put("input", input)
        }
        val obj = call("playlist", args)
        val plObj = obj.optJSONObject("playlist")
        val pl = (if (plObj != null) parseTracks(JSONArray().put(plObj), "playlist").firstOrNull() else null)
            ?: TrackItem(key = "$source:$id", kind = "playlist", title = id, source = source, rid = id, url = "")
        val arr = obj.optJSONArray("tracks")
        val defKind = if (arr != null && arr.length() > 0 && arr.optJSONObject(0)?.optString("file").orEmpty().isNotEmpty()) "library" else "online"
        return pl to parseTracks(arr, defKind)
    }

    fun exportPlaylist(
        targetSource: String,
        name: String = "",
        tracks: List<TrackItem> = emptyList(),
        dir: String = "",
        fromSource: String = "",
        fromId: String = ""
    ): String {
        val args = JSONObject().put("source", targetSource)
        if (dir.isNotEmpty()) {
            args.put("dir", dir)
        } else if (fromSource.isNotEmpty() && fromId.isNotEmpty()) {
            args.put("fromSource", fromSource).put("fromId", fromId).put("name", name)
        } else {
            val arr = JSONArray()
            for (t in tracks) {
                if (t.kind == "podcast" || t.kind == "radio" || t.title.isEmpty()) continue
                arr.put(JSONObject().put("source", t.source).put("rid", t.rid).put("title", t.title).put("artist", t.artist))
            }
            args.put("name", name).put("tracks", arr)
        }
        val obj = call("playlist_export", args)
        return obj.optString("message")
    }

    fun fetchExportProgress(targetSource: String): String =
        runCatching {
            val obj = call("playlist_export_status", JSONObject().put("source", targetSource))
            if (obj.optBoolean("active")) obj.optString("message") else ""
        }.getOrDefault("")

    fun searchOnlineDetailed(query: String, source: String = "", limit: Int = 30, offset: Int = 0): OnlineSearchResult {
        val args = JSONObject().apply {
            put("q", query)
            put("limit", limit)
            if (offset > 0) put("offset", offset)
            if (source.isNotEmpty()) put("source", source)
        }
        val obj = call("search", args)
        val tracks = parseTracks(obj.optJSONArray("tracks") ?: obj.optJSONArray("list"), "online")
        var errMsg = obj.optString("error")
        if (errMsg.isEmpty() && tracks.isEmpty()) {
            val errs = obj.optJSONObject("errors")
            if (errs != null) {
                val keys = errs.keys()
                while (keys.hasNext() && errMsg.isEmpty()) {
                    errMsg = errs.optString(keys.next())
                }
            }
        }
        return OnlineSearchResult(
            tracks,
            jsonStringList(obj.optJSONArray("incomplete") ?: obj.optJSONArray("incompleteSources")),
            obj.optBoolean("hasMore", false),
            errMsg
        )
    }

    fun fetchLyricLines(track: TrackItem): List<LrcLine> {
        val args = JSONObject().apply {
            if (track.kind == "library") {
                val norm = TrackItem.normalizeKey(track.url)
                val rel = track.rid.ifEmpty { if (norm.startsWith("library:")) norm.removePrefix("library:") else "" }
                if (rel.isNotEmpty()) put("file", rel)
            } else if (track.source.isNotEmpty() && track.rid.isNotEmpty()) {
                put("source", track.source)
                put("rid", track.rid)
            }
            val kw = listOf(track.artist, track.title).filter { it.isNotEmpty() }.joinToString(" ")
            if (kw.isNotEmpty()) put("q", kw)
        }
        val arr = call("lyric", args).optJSONArray("lines") ?: return emptyList()
        return buildList(arr.length()) {
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val text = item.optString("text")
                if (text.isNotEmpty()) add(LrcLine((item.optDouble("t", 0.0) * 1000.0).toLong(), text))
            }
        }
    }

    fun fetchPic(track: TrackItem): String {
        val args = JSONObject().apply {
            if (track.source.isNotEmpty() && track.rid.isNotEmpty()) {
                put("source", track.source)
                put("rid", track.rid)
            }
            val kw = listOf(track.artist, track.title).filter { it.isNotEmpty() }.joinToString(" ")
            if (kw.isNotEmpty()) put("q", kw)
        }
        return call("pic", args).optString("pic")
    }

    fun fetchPodcastFeeds(): List<PodcastFeed> =
        parsePodcastFeeds(call("podcasts").optJSONArray("list"))

    fun fetchPodcastBoards(genre: String = "", limit: Int = 20, country: String = ""): PodcastBoardsResult {
        val args = JSONObject().apply {
            put("limit", limit)
            if (genre.isNotEmpty()) put("genre", genre)
            if (country.isNotEmpty()) put("country", country)
        }
        val obj = call("podcasts_boards", args)
        val boards = parseFeedBoards(obj.optJSONArray("boards"))
        return PodcastBoardsResult(boards, parsePodcastFeeds(obj.optJSONArray("list")))
    }

    fun fetchPodcastEpisodes(feed: PodcastFeed): List<TrackItem> {
        val args = JSONObject().apply {
            if (feed.url.isNotEmpty()) {
                put("url", feed.url)
                put("name", feed.name)
            } else {
                put("id", feed.id)
            }
        }
        val obj = call("podcast", args)
        return parseTracks(obj.optJSONArray("episodes") ?: obj.optJSONArray("list"), "podcast")
    }

    fun fetchRadios(): List<TrackItem> = parseTracks(call("radios").optJSONArray("list"), "radio")

    fun fetchRadioBoards(id: String = "", limit: Int = 0, country: String = ""): RadioBoardsResult {
        val args = JSONObject().apply {
            if (id.isNotEmpty()) put("id", id)
            if (limit > 0) put("limit", limit)
            if (country.isNotEmpty()) put("country", country)
        }
        val obj = call("radios_boards", args)
        val boards = parseFeedBoards(obj.optJSONArray("boards"))
        val cArr = obj.optJSONArray("countries")
        val countries = buildList {
            if (cArr != null) {
                for (i in 0 until cArr.length()) {
                    val c = cArr.optJSONObject(i) ?: continue
                    val cid = c.optString("code").ifEmpty { c.optString("id") }.uppercase()
                    val cname = c.optString("name").ifEmpty { cid }
                    if (cid.isNotEmpty() || cname.isNotEmpty()) add(CountryOption(cid, cname))
                }
            }
        }
        val stations = parseTracks(obj.optJSONArray("list"), "radio")
        return RadioBoardsResult(boards, stations, countries)
    }

    private fun parseFeedBoards(arr: JSONArray?): List<FeedBoard> = buildList {
        if (arr == null) return@buildList
        for (i in 0 until arr.length()) {
            val b = arr.optJSONObject(i) ?: continue
            val bid = b.optString("id")
            val name = b.optString("name").ifEmpty { if (bid.isEmpty()) tr("全部", "All") else "" }
            if (name.isNotEmpty()) add(FeedBoard(bid, name))
        }
    }

    fun resolvePodcastInput(input: String, country: String = ""): PodcastResolveResult {
        val args = JSONObject().apply {
            put("input", input)
            if (country.isNotEmpty()) put("country", country)
        }
        val obj = call("podcast_resolve", args)
        val feedObj = obj.optJSONObject("feed")
        val feed = feedObj?.let { parsePodcastFeeds(JSONArray().put(it)).firstOrNull() }
        return PodcastResolveResult(
            mode = obj.optString("mode", "search"),
            list = parsePodcastFeeds(obj.optJSONArray("list")),
            feed = feed,
            episodes = parseTracks(obj.optJSONArray("episodes"), "podcast").map { ep ->
                if (feed != null) ep.copy(feedUrl = feed.url, feedName = feed.name.ifEmpty { ep.artist }) else ep
            }
        )
    }

    fun resolveRadioInput(input: String, country: String = ""): RadioResolveResult {
        val args = JSONObject().apply {
            put("input", input)
            if (country.isNotEmpty()) put("country", country)
        }
        val obj = call("radio_resolve", args)
        return RadioResolveResult(
            mode = obj.optString("mode", "search"),
            list = parseTracks(obj.optJSONArray("list"), "radio")
        )
    }

    /** 统一由 Go 核心解析各类曲目最终播放地址与所需请求头。 */
    fun resolvePlayUrl(
        track: TrackItem,
        quality: AudioQuality,
        fresh: Boolean = false,
        proxy: Boolean = false,
        next: TrackItem? = null
    ): ResolvedPlayback {
        val obj = call("url", JSONObject().apply {
            put("kind", track.kind)
            put("source", track.source)
            put("rid", track.rid)
            put("quality", quality.value)
            put("title", track.title)
            put("artist", track.artist)
            put("url", track.url)
            put("directUrl", track.directUrl)
            put("proxyHeaders", true)
            if (fresh) put("fresh", true)
            if (proxy) put("proxy", true)
            if (next != null) put("next", JSONObject().apply {
                put("kind", next.kind); put("source", next.source); put("rid", next.rid)
                put("quality", quality.value); put("title", next.title); put("artist", next.artist)
            })
        })
        val headersObj = obj.optJSONObject("headers")
        val headers = if (headersObj != null) {
            buildMap {
                val keys = headersObj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = headersObj.optString(k)
                    if (v.isNotEmpty()) put(k, v)
                }
            }
        } else emptyMap()
        return ResolvedPlayback(obj.optString("url"), headers)
    }

    fun checkDownloaded(tracks: List<TrackItem>, dir: String = ""): BooleanArray {
        val out = BooleanArray(tracks.size)
        if (tracks.isEmpty()) return out
        return try {
            val arr = org.json.JSONArray()
            for (t in tracks) {
                arr.put(JSONObject().apply {
                    put("kind", t.kind)
                    put("source", t.source)
                    put("rid", t.rid)
                    put("url", t.directUrl.ifEmpty { t.url })
                    put("dir", dir)
                    put("lang", MuzikoL10n.langCode)
                    put("title", t.title)
                    put("artist", t.artist.ifEmpty { t.feedName })
                })
            }
            val obj = call("download_check", JSONObject().put("items", arr))
            val exists = obj.optJSONArray("exists") ?: return out
            if (exists.length() == tracks.size) {
                for (i in 0 until tracks.size) out[i] = exists.optBoolean(i, false)
            }
            out
        } catch (_: Throwable) {
            out
        }
    }

    fun downloadTrack(track: TrackItem, quality: AudioQuality, dir: String = ""): DownloadResult {
        val args = JSONObject().apply {
            put("kind", track.kind)
            put("source", track.source)
            put("rid", track.rid)
            put("url", track.directUrl.ifEmpty { track.url })
            put("dir", dir)
            put("quality", quality.value)
            put("title", track.title)
            put("artist", track.artist.ifEmpty { track.feedName })
        }
        val obj = call("download", args)
        return DownloadResult(
            file = obj.optString("file"),
            size = obj.optLong("size", 0L),
            skipped = obj.optBoolean("skipped", false)
        )
    }

    fun cancelDownloads() {
        runCatching { call("cancel_downloads") }
    }

    private fun parseVips(obj: JSONObject): List<VIPStatus> {
        val arr = obj.optJSONArray("vips")
        return buildList {
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val item = arr.optJSONObject(i) ?: continue
                    val platform = item.optString("platform")
                    if (platform.isEmpty()) continue
                    val loggedIn = item.optBoolean("loggedIn", false)
                    add(
                        VIPStatus(
                            platform = platform,
                            name = item.optString("name").ifEmpty { TrackItem.providerName(platform) },
                            loggedIn = loggedIn,
                            nickname = item.optString("nickname"),
                            vipLabel = item.optString("vipLabel"),
                            tokenState = item.optString("tokenState", if (loggedIn) "untested" else "none"),
                            tokenReason = item.optString("tokenReason"),
                            cookie = item.optString("cookie")
                        )
                    )
                }
            }
        }
    }

    fun fetchVips(): List<VIPStatus> = parseVips(call("vip"))

    fun saveVip(platform: String, cookie: String): List<VIPStatus> =
        parseVips(call("vip_save", JSONObject().apply {
            put("platform", platform)
            put("cookie", cookie)
        }))

    fun deleteVip(platform: String): List<VIPStatus> =
        parseVips(call("vip_delete", JSONObject().put("platform", platform)))

    fun startVipQr(platform: String): VIPQRStart {
        val d = call("vip_qr_start", JSONObject().put("platform", platform))
        val raw = d.optString("image")
        val b64 = raw.substringAfter(',', raw)
        val bytes = if (b64.isNotEmpty()) android.util.Base64.decode(b64, android.util.Base64.DEFAULT) else ByteArray(0)
        return VIPQRStart(d.optString("id"), bytes)
    }

    fun pollVipQr(platform: String, id: String): VIPQRPoll {
        val d = call("vip_qr_poll", JSONObject().put("platform", platform).put("id", id))
        val vips = if (d.has("vips")) parseVips(d) else null
        return VIPQRPoll(d.optString("status", "wait"), d.optString("message"), vips)
    }

    data class SourceRow(val id: String, val label: String, val on: Boolean)
    data class SourcesResult(val rows: List<SourceRow>, val json: String, val tianshu: String, val health: ServerFeatures?)

    fun manageSources(
        raw: String = "",
        toggle: String = "",
        del: String = "",
        move: String = "",
        useDefault: Boolean = false,
        preview: Boolean = false
    ): SourcesResult {
        val args = JSONObject()
        if (raw.isNotEmpty()) args.put("raw", raw)
        if (toggle.isNotEmpty()) args.put("toggle", toggle)
        if (del.isNotEmpty()) args.put("del", del)
        if (move.isNotEmpty()) args.put("move", move)
        if (useDefault) args.put("default", true)
        if (preview) args.put("preview", true)
        val d = call("sources", args)
        val arr = d.optJSONArray("rows")
        val rows = buildList {
            if (arr != null) for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                add(SourceRow(o.optString("id"), o.optString("label"), o.optBoolean("on")))
            }
        }
        val h = d.optJSONObject("health")?.let { parseFeatures(JSONObject().put("health", it)) }
        return SourcesResult(rows, d.optString("json", "{}"), d.optString("tianshu", ""), h)
    }

    data class TransferExportResult(val kind: String, val json: String, val tianshu: String, val filename: String, val empty: Boolean)
    data class TransferImportResult(val kind: String, val health: ServerFeatures?, val vips: List<VIPStatus>?)
    data class TransferStartResult(val id: String, val url: String, val localUrl: String, val qrBytes: ByteArray, val hasLan: Boolean)
    data class TransferPollResult(val status: String, val kind: String, val received: Boolean, val health: ServerFeatures?, val vips: List<VIPStatus>?)

    fun transferExport(kind: String): TransferExportResult {
        val d = call("transfer_export", JSONObject().put("kind", kind))
        return TransferExportResult(d.optString("kind", kind), d.optString("json", "{}"), d.optString("tianshu", ""), d.optString("filename", ""), d.optBoolean("empty", false))
    }

    private fun parseTransferImport(d: JSONObject, fallbackKind: String = ""): TransferImportResult {
        val h = d.optJSONObject("health")?.let { parseFeatures(JSONObject().put("health", it)) }
        val v = if (d.has("vips")) parseVips(d) else null
        return TransferImportResult(d.optString("kind", fallbackKind), h, v)
    }

    fun transferImport(kind: String, text: String, probe: Boolean = false): TransferImportResult =
        parseTransferImport(call("transfer_import", JSONObject().put("kind", kind).put("text", text).apply { if (probe) put("probe", true) }), kind)

    fun transferStart(kind: String): TransferStartResult {
        val d = call("transfer_start", JSONObject().put("kind", kind))
        val raw = d.optString("qrPng")
        val b64 = raw.substringAfter(',', raw)
        val bytes = if (b64.isNotEmpty()) android.util.Base64.decode(b64, android.util.Base64.DEFAULT) else ByteArray(0)
        return TransferStartResult(d.optString("id"), d.optString("url"), d.optString("localUrl"), bytes, d.optBoolean("hasLan", false))
    }

    fun transferPoll(id: String): TransferPollResult {
        val d = call("transfer_poll", JSONObject().put("id", id))
        val imp = parseTransferImport(d)
        return TransferPollResult(d.optString("status", "waiting"), imp.kind, d.optBoolean("received", false), imp.health, imp.vips)
    }

    // MARK: - 解析

    private fun parseTracks(arr: JSONArray?, defaultKind: String): List<TrackItem> {
        if (arr == null) return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val d = arr.optJSONObject(i) ?: continue
                val title = d.optString("title").ifEmpty { d.optString("name") }
                val relPath = d.optString("file").ifEmpty { d.optString("url") }.ifEmpty { d.optString("audioUrl") }
                if (title.isEmpty()) continue
                val kind = d.optString("kind").ifEmpty { defaultKind }
                val cleanRel = if (kind == "library" && relPath.isNotEmpty() && !relPath.contains("://")) relPath.removePrefix("/lib/") else ""
                val url = if (cleanRel.isNotEmpty()) {
                    "/lib/" + cleanRel.split('/').joinToString("/") { seg ->
                        java.net.URLEncoder.encode(seg, "UTF-8").replace("+", "%20")
                    }
                } else relPath
                val source = d.optString("source")
                val rid = d.optString("rid").ifEmpty { cleanRel }
                if (kind == "online" || kind == "playlist") {
                    if (source.isEmpty() || rid.isEmpty()) continue
                } else if (url.isEmpty()) {
                    continue
                }
                add(
                    TrackItem(
                        key = TrackItem.canonicalKey(d.optString("key").ifEmpty { if (cleanRel.isNotEmpty()) "library:$cleanRel" else "" }, kind, source, rid, url),
                        kind = kind,
                        title = title,
                        artist = d.optString("artist"),
                        album = d.optString("album"),
                        dir = d.optString("dir").ifEmpty { cleanRel.substringBeforeLast('/', "") },
                        duration = d.optString("duration"),
                        source = source,
                        rid = rid,
                        pic = d.optString("pic").ifEmpty {
                            if (cleanRel.isNotEmpty() && d.optBoolean("hasCover", false)) "/pic?file=" + java.net.URLEncoder.encode(cleanRel, "UTF-8") else ""
                        },
                        url = url,
                        directUrl = d.optString("directUrl"),
                        category = d.optString("category"),
                        vipTag = d.optString("vipTag"),
                        vipPlayable = d.optBoolean("vipPlayable", false),
                        pubDate = d.optString("pubDate"),
                        rawUrl = d.optString("rawUrl"),
                        codec = d.optString("codec"),
                        bitrate = d.optInt("bitrate", 0),
                        country = d.optString("country"),
                        tags = d.optString("tags")
                    )
                )
            }
        }
    }

    private fun parsePodcastFeeds(arr: JSONArray?): List<PodcastFeed> {
        if (arr == null) return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val f = arr.optJSONObject(i) ?: continue
                val name = f.optString("name")
                val url = f.optString("url")
                val id = f.optString("id").ifEmpty { url }
                if (name.isNotEmpty() && id.isNotEmpty()) {
                    add(PodcastFeed(id, name, f.optString("category").ifEmpty { tr("播客", "Podcast") }, url, f.optString("pic"), f.optString("source")))
                }
            }
        }
    }

    private fun jsonStringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val s = arr.optString(i)
                if (s.isNotEmpty()) add(s)
            }
        }
    }
}

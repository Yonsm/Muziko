package me.muziko.android

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

data class ProgressEntry(
    val position: Double = 0.0,
    val duration: Double = 0.0,
    val played: Boolean = false,
    val updatedAt: Long = 0L
)

data class QueueSnapshot(
    val tracks: List<TrackItem> = emptyList(),
    val index: Int = -1,
    val timeSec: Double = 0.0
)

/**
 * 薄内存镜像个人存储：
 * - 启动时一次性从 Go 核心 `store_get` 拉取快照建立内存镜像（高频 UI 渲染 0 FFI 开销）
 * - 写入统一委派 Go 核心 `store_set` / `store_mutate` / `store_import` / `store_export` / `store_flush`
 * - 核心尚未启动时优雅回退本地只读读取，核心启动后首次访问自动同步
 */
class UserStore private constructor(private val appContext: Context) {

    interface Listener {
        fun onPersonalDataChanged()
    }

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArrayList<Listener>()

    @Volatile
    var lastLoadWarning: String? = null

    private var syncedFromCore = false
    @Volatile
    var playlistVersion: Int = 0
        private set
    private var playlists: List<PlaylistInfo> = defaultBuiltins()
    private var favKeySet: Set<String> = emptySet()

    private var podSubUrlSet: Set<String> = emptySet()
    private var radioSubKeySet: Set<String> = emptySet()
    private var radioSubUrlSet: Set<String> = emptySet()
    private var history: List<TrackItem> = emptyList()
    private var progress: Map<String, ProgressEntry> = emptyMap()
    private var searchHistory: List<String> = emptyList()
    private var podcastHistory: List<String> = emptyList()
    private var radioHistory: List<String> = emptyList()
    private var queue: List<TrackItem> = emptyList()
    private var queueIndex: Int = -1
    private var queueTimeSec: Double = 0.0
    private var theme: String = "auto"
    private var tab: String = "online"
    private var mineTab: String = PL_FAV
    private var playMode: PlayMode = PlayMode.LIST
    private var speedIdx: Int = 0
    private var quality: AudioQuality = AudioQuality.HIGH
    private var onlineSource: String = ""
    private var volume: Double = 1.0
    private var podcastSource: String = ""
    private var radioSource: String = ""
    private var podcastCountry: String = "cn"
    private var radioCountry: String = ""
    private var forceProxy: Boolean = false
    private var sort: String = ""
    private var ignoredUpdateVersion: String = ""
    private var autoCheckUpdate: Boolean = true

    init {
        loadFromDiskFallback()
    }

    fun addListener(l: Listener) { listeners.addIfAbsent(l) }
    fun removeListener(l: Listener) { listeners.remove(l) }

    private fun ensureSyncedLocked() {
        if (syncedFromCore || !EmbeddedCore.isRunning) return
        try {
            applyRootLocked(EmbeddedCore.invoke("store_get"))
            syncedFromCore = true
        } catch (_: Throwable) {}
    }

    private fun loadFromDiskFallback() {
        try {
            val f = File(File(appContext.filesDir, "Muziko"), "muziko.json")
            if (f.isFile) applyRootLocked(JSONObject(f.readText()))
        } catch (_: Throwable) {}
    }

    private fun notifyListeners() {
        mainHandler.post { for (l in listeners) runCatching { l.onPersonalDataChanged() } }
    }

    // ---- 读接口（0 FFI 内存镜像） ----

    private fun builtinItemsLocked(id: String): List<TrackItem> =
        playlists.firstOrNull { it.id == id }?.items ?: emptyList()

    private fun updatePlaylistsLocked(next: List<PlaylistInfo>) {
        playlists = next
        favKeySet = HashSet<String>().apply {
            for (it in builtinItemsLocked(PL_FAV)) add(it.key)
            for (it in builtinItemsLocked(PL_PODCAST)) if (it.kind == "podcast") add(it.key)
        }
        podSubUrlSet = builtinItemsLocked(PL_PODCAST).mapNotNullTo(HashSet()) { it.takeIf { x -> x.kind != "podcast" && x.url.isNotEmpty() }?.url }
        val rKey = HashSet<String>(); val rUrl = HashSet<String>()
        for (it in builtinItemsLocked(PL_RADIO)) {
            rKey.add(it.key)
            if (it.url.isNotEmpty()) rUrl.add(it.url)
        }
        radioSubKeySet = rKey; radioSubUrlSet = rUrl
        playlistVersion++
    }

    fun getFavorites(): List<TrackItem> = synchronized(lock) { ensureSyncedLocked(); builtinItemsLocked(PL_FAV) }
    fun isFavorite(key: String): Boolean = synchronized(lock) {
        ensureSyncedLocked()
        favKeySet.contains(TrackItem.normalizeKey(key))
    }
    fun getHistory(): List<TrackItem> = synchronized(lock) { ensureSyncedLocked(); history }
    fun getPlaylists(): List<PlaylistInfo> = synchronized(lock) { ensureSyncedLocked(); playlists }
    fun getCustomPlaylists(): List<PlaylistInfo> = synchronized(lock) {
        ensureSyncedLocked()
        playlists.filterNot { isBuiltinPlaylist(it.id) }
    }
    fun getProgressSec(key: String): Double = synchronized(lock) {
        ensureSyncedLocked()
        val e = progress[TrackItem.normalizeKey(key)] ?: return@synchronized 0.0
        if (e.played) 0.0 else e.position
    }
    fun getAllProgressSec(): Map<String, Double> = synchronized(lock) {
        ensureSyncedLocked()
        progress.filterValues { !it.played }.mapValues { it.value.position }
    }
    fun getPlayedKeys(): Set<String> = synchronized(lock) {
        ensureSyncedLocked()
        progress.filterValues { it.played }.keys.toSet()
    }
    fun getSearchHistory(): List<String> = synchronized(lock) { ensureSyncedLocked(); searchHistory }
    fun getPodcastHistory(): List<String> = synchronized(lock) { ensureSyncedLocked(); podcastHistory }
    fun getRadioHistory(): List<String> = synchronized(lock) { ensureSyncedLocked(); radioHistory }
    fun getPodcastSubs(): List<PodcastFeed> = synchronized(lock) {
        ensureSyncedLocked()
        builtinItemsLocked(PL_PODCAST).mapNotNull { it ->
            if (it.kind == "podcast") return@mapNotNull null
            val u = it.url
            if (u.isEmpty() || it.title.isBlank()) null
            else PodcastFeed(it.rid.ifEmpty { u }, it.title, it.category.ifEmpty { tr("播客", "Podcast") }, u, it.pic, it.source)
        }
    }
    fun getPodcastFavEpisodes(): List<TrackItem> = synchronized(lock) {
        ensureSyncedLocked()
        builtinItemsLocked(PL_PODCAST).filter { it.kind == "podcast" && it.url.isNotEmpty() }
    }

    fun isPodcastSubscribed(url: String): Boolean = synchronized(lock) {
        ensureSyncedLocked()
        url.isNotEmpty() && podSubUrlSet.contains(url)
    }
    fun getRadioSubs(): List<TrackItem> = synchronized(lock) { ensureSyncedLocked(); builtinItemsLocked(PL_RADIO) }
    fun isRadioSubscribed(track: TrackItem): Boolean = synchronized(lock) {
        ensureSyncedLocked()
        radioSubKeySet.contains(track.key) || (track.url.isNotEmpty() && radioSubUrlSet.contains(track.url))
    }

    fun getQueue(): QueueSnapshot = synchronized(lock) { ensureSyncedLocked(); QueueSnapshot(queue, queueIndex, queueTimeSec) }
    fun getTheme(): String = synchronized(lock) { ensureSyncedLocked(); theme }
    fun getTab(): String = synchronized(lock) { ensureSyncedLocked(); tab }
    fun getMineTab(): String = synchronized(lock) { ensureSyncedLocked(); mineTab }
    fun getPlayMode(): PlayMode = synchronized(lock) { ensureSyncedLocked(); playMode }
    fun getSpeedIndex(): Int = synchronized(lock) { ensureSyncedLocked(); speedIdx }
    fun getQuality(): AudioQuality = synchronized(lock) { ensureSyncedLocked(); quality }
    fun getOnlineSource(): String = synchronized(lock) { ensureSyncedLocked(); onlineSource }
    fun getVolume(): Double = synchronized(lock) { ensureSyncedLocked(); volume }
    fun getPodcastSource(): String = synchronized(lock) { ensureSyncedLocked(); podcastSource }
    fun getRadioSource(): String = synchronized(lock) { ensureSyncedLocked(); radioSource }
    fun getPodcastCountry(): String = synchronized(lock) { ensureSyncedLocked(); podcastCountry }
    fun getRadioCountry(): String = synchronized(lock) { ensureSyncedLocked(); radioCountry }
    fun getForceProxy(): Boolean = synchronized(lock) { ensureSyncedLocked(); forceProxy }
    fun getSort(): String = synchronized(lock) { ensureSyncedLocked(); sort }
    fun getIgnoredUpdateVersion(): String = synchronized(lock) { ensureSyncedLocked(); ignoredUpdateVersion }
    fun getAutoCheckUpdate(): Boolean = synchronized(lock) { ensureSyncedLocked(); autoCheckUpdate }

    // ---- 写接口（委派 Go store `store_*`） ----

    private fun setPref(key: String, value: Any, applyLocal: () -> Unit): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            applyLocal()
            if (EmbeddedCore.isRunning) EmbeddedCore.invoke("store_set", JSONObject().put(key, value))
        }
        notifyListeners()
    }

    private fun mutate(action: String, args: JSONObject = JSONObject()): JSONObject {
        if (!EmbeddedCore.isRunning) return JSONObject()
        val payload = JSONObject(args.toString()).put("action", action)
        return EmbeddedCore.invoke("store_mutate", payload)
    }

    fun toggleFavorite(track: TrackItem): Result<Boolean> = runCatching {
        val added = synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("toggle_fav", JSONObject().put("item", trackToJson(track)))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
            res.optBoolean("added", false)
        }
        notifyListeners()
        added
    }

    fun recordHistory(track: TrackItem): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("record_hist", JSONObject().put("item", trackToJson(track)))
            res.optJSONArray("history")?.let { history = parseTracks(it) }
        }
        notifyListeners()
    }

    fun clearHistory(): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            EmbeddedCore.invoke("store_set", JSONObject().put("history", JSONObject.NULL))
            history = emptyList()
        }
        notifyListeners()
    }

    fun saveProgress(key: String, position: Double, duration: Double): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val norm = TrackItem.normalizeKey(key)
            val res = mutate("save_progress", JSONObject().put("key", norm).put("position", position).put("duration", duration))
            res.optJSONObject("progress")?.let { progress = parseProgress(it) }
        }
    }

    fun createPlaylist(rawName: String): Result<PlaylistInfo> = runCatching {
        val pl = synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("create_playlist", JSONObject().put("name", rawName))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
            val po = res.optJSONObject("playlist")
            PlaylistInfo(po?.optString("id").orEmpty(), po?.optString("name").orEmpty(), emptyList(), po?.optLong("updatedAt") ?: 0L)
        }
        notifyListeners()
        pl
    }

    fun renamePlaylist(playlistId: String, rawName: String): Result<String> = runCatching {
        val name = rawName
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("rename_playlist", JSONObject().put("id", playlistId).put("name", name))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
        }
        notifyListeners()
        name
    }

    fun movePlaylist(playlistId: String, index: Int): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("move_playlist", JSONObject().put("id", playlistId).put("index", index))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
        }
        notifyListeners()
    }

    fun deletePlaylist(id: String): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("delete_playlist", JSONObject().put("id", id))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
        }
        notifyListeners()
    }

    fun addToPlaylist(playlistId: String, track: TrackItem): Result<Boolean> = addTracksToPlaylist(playlistId, listOf(track))

    fun addTracksToPlaylist(playlistId: String, tracks: List<TrackItem>): Result<Boolean> = runCatching {
        if (tracks.isEmpty()) return@runCatching false
        val added = synchronized(lock) {
            ensureSyncedLocked()
            val arr = org.json.JSONArray()
            for (t in tracks) arr.put(trackToJson(t))
            val res = mutate("add_to_playlist", JSONObject().put("id", playlistId).put("items", arr))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
            res.optBoolean("added", false)
        }
        notifyListeners()
        added
    }

    fun removeFromPlaylist(playlistId: String, trackKey: String): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("remove_from_playlist", JSONObject().put("id", playlistId).put("key", TrackItem.normalizeKey(trackKey)))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
        }
        notifyListeners()
    }

    fun recordSearch(raw: String): Result<Unit> = recordSearchKey("search_hist", raw) { searchHistory = it }
    fun clearSearchHistory(): Result<Unit> = clearSearchKey("search_hist") { searchHistory = emptyList() }
    fun recordPodcastSearch(raw: String): Result<Unit> = recordSearchKey("podcast_hist", raw) { podcastHistory = it }
    fun clearPodcastHistory(): Result<Unit> = clearSearchKey("podcast_hist") { podcastHistory = emptyList() }
    fun recordRadioSearch(raw: String): Result<Unit> = recordSearchKey("radio_hist", raw) { radioHistory = it }
    fun clearRadioHistory(): Result<Unit> = clearSearchKey("radio_hist") { radioHistory = emptyList() }

    private fun recordSearchKey(key: String, raw: String, apply: (List<String>) -> Unit): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("record_search", JSONObject().put("key", key).put("query", raw))
            apply(parseStrings(res.optJSONArray("list")))
        }
        notifyListeners()
    }

    private fun clearSearchKey(key: String, apply: () -> Unit): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            mutate("clear_search", JSONObject().put("key", key))
            apply()
        }
        notifyListeners()
    }

    fun togglePodcastSub(feed: PodcastFeed): Result<Boolean> = runCatching {
        val sub = synchronized(lock) {
            ensureSyncedLocked()
            val item = JSONObject().put("url", feed.url).put("title", feed.name).put("rid", feed.id)
                .put("pic", feed.pic).put("category", feed.category)
            val res = mutate("toggle_podcast_sub", JSONObject().put("item", item))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
            res.optBoolean("subscribed", false)
        }
        notifyListeners()
        sub
    }

    fun addRadioSub(track: TrackItem): Result<Unit> = runCatching {
        if (!isRadioSubscribed(track)) toggleRadioSub(track).getOrThrow()
    }

    fun removeRadioSub(track: TrackItem): Result<Unit> = runCatching {
        if (isRadioSubscribed(track)) toggleRadioSub(track).getOrThrow()
    }

    fun toggleRadioSub(track: TrackItem): Result<Boolean> = runCatching {
        val sub = synchronized(lock) {
            ensureSyncedLocked()
            val res = mutate("toggle_radio_sub", JSONObject().put("item", trackToJson(track)))
            res.optJSONArray("playlists")?.let { updatePlaylistsLocked(parsePlaylists(it)) }
            res.optBoolean("subscribed", false)
        }
        notifyListeners()
        sub
    }

    fun saveQueue(tracks: List<TrackItem>, index: Int, timeSec: Double = 0.0): Result<Unit> = runCatching {
        synchronized(lock) {
            ensureSyncedLocked()
            val arr = JSONArray().apply { tracks.forEach { put(trackToJson(it)) } }
            val payload = JSONObject().put("queue", arr).put("index", index)
            if (timeSec > 0.0) payload.put("time", timeSec)
            val res = mutate("save_queue", payload)
            res.optJSONObject("queue")?.let {
                queue = parseTracks(it.optJSONArray("queue"))
                queueIndex = it.optInt("index", -1)
                queueTimeSec = it.optDouble("time", 0.0).takeIf { v -> !v.isNaN() && v >= 0.0 } ?: 0.0
            }
        }
    }

    fun setTheme(id: String): Result<Unit> = setPref("theme", if (THEMES.contains(id)) id else "auto") { theme = if (THEMES.contains(id)) id else "auto" }
    fun setTab(id: String): Result<Unit> = setPref("tab", if (TABS.contains(id)) id else "online") { tab = if (TABS.contains(id)) id else "online" }
    fun setMineTab(id: String): Result<Unit> {
        val v = if (MINE_TABS.contains(id) || id.startsWith("cloud:")) id else PL_FAV
        return setPref("mine_tab", v) { mineTab = v }
    }
    fun setPlayMode(mode: PlayMode): Result<Unit> = setPref("play_mode", mode.value) { playMode = mode }
    fun setSpeedIndex(index: Int): Result<Unit> = setPref("speed_idx", index.coerceIn(0, SPEED_STEPS.lastIndex)) { speedIdx = index.coerceIn(0, SPEED_STEPS.lastIndex) }
    fun setQuality(value: AudioQuality): Result<Unit> = setPref("quality", value.value) { quality = value }
    fun setOnlineSource(raw: String): Result<Unit> = setPref("online_source", raw) { onlineSource = raw }
    fun setVolume(raw: Double): Result<Unit> {
        val v = raw.coerceIn(0.0, 1.0)
        return setPref("volume", v) { volume = v }
    }
    fun setPodcastSource(raw: String): Result<Unit> = setPref("podcast_source", raw) { podcastSource = raw }
    fun setRadioSource(raw: String): Result<Unit> = setPref("radio_source", raw) { radioSource = raw }
    fun setPodcastCountry(raw: String): Result<Unit> {
        val v = raw.lowercase().ifEmpty { "cn" }
        return setPref("podcast_country", v) { podcastCountry = v }
    }
    fun setRadioCountry(raw: String): Result<Unit> {
        val v = raw.uppercase()
        return setPref("radio_country", v) { radioCountry = v }
    }
    fun setForceProxy(enabled: Boolean): Result<Unit> =
        setPref("proxy", if (enabled) "1" else JSONObject.NULL) { forceProxy = enabled }
    fun setSort(raw: String): Result<Unit> {
        val v = if (SORTS.contains(raw)) raw else ""
        return setPref("sort", v) { sort = v }
    }
    fun setIgnoredUpdateVersion(version: String?): Result<Unit> {
        val trimmed = version?.trim().orEmpty()
        return setPref("ignoredUpdateVersion", if (trimmed.isEmpty()) JSONObject.NULL else trimmed) {
            ignoredUpdateVersion = trimmed
        }
    }
    fun setAutoCheckUpdate(enabled: Boolean): Result<Unit> =
        setPref("autoCheckUpdate", enabled) { autoCheckUpdate = enabled }

    fun reloadFromCore() {
        synchronized(lock) {
            if (EmbeddedCore.isRunning) {
                runCatching { applyRootLocked(EmbeddedCore.invoke("store_get")); syncedFromCore = true }
            }
        }
        notifyListeners()
    }

    fun clearAllData(): Result<Unit> = runCatching {
        synchronized(lock) {
            val res = mutate("clear_all")
            res.optJSONObject("root")?.let { applyRootLocked(it); syncedFromCore = true }
        }
        notifyListeners()
    }

    fun flushSync() {
        runCatching { if (EmbeddedCore.isRunning) EmbeddedCore.invoke("store_flush") }
    }

    // ---- JSON 编解码 ----

    private fun applyRootLocked(root: JSONObject) {
        updatePlaylistsLocked(parsePlaylists(root.optJSONArray("playlists")))
        history = parseTracks(root.optJSONArray("history"))
        progress = parseProgress(root.optJSONObject("progress"))
        searchHistory = parseStrings(root.optJSONArray("search_hist"))
        podcastHistory = parseStrings(root.optJSONArray("podcast_hist"))
        radioHistory = parseStrings(root.optJSONArray("radio_hist"))
        val qObj = root.optJSONObject("queue")
        queue = parseTracks(qObj?.optJSONArray("queue"))
        queueIndex = qObj?.optInt("index", -1) ?: -1
        queueTimeSec = qObj?.optDouble("time", 0.0)?.takeIf { !it.isNaN() && it >= 0.0 } ?: 0.0
        theme = root.optString("theme").takeIf { THEMES.contains(it) } ?: "auto"
        tab = root.optString("tab").takeIf { TABS.contains(it) } ?: "online"
        mineTab = root.optString("mine_tab").takeIf { MINE_TABS.contains(it) || it.startsWith("cloud:") } ?: PL_FAV
        playMode = PlayMode.fromValue(root.optString("play_mode"))
        speedIdx = root.optInt("speed_idx", 0).coerceIn(0, SPEED_STEPS.lastIndex)
        quality = AudioQuality.fromValue(root.optString("quality"))
        onlineSource = root.optString("online_source")
        volume = root.optDouble("volume", 1.0).takeIf { !it.isNaN() }?.coerceIn(0.0, 1.0) ?: 1.0
        podcastSource = root.optString("podcast_source")
        radioSource = root.optString("radio_source")
        podcastCountry = root.optString("podcast_country").lowercase().ifEmpty { "cn" }
        radioCountry = root.optString("radio_country").uppercase()
        forceProxy = root.optString("proxy") == "1"
        sort = root.optString("sort").takeIf { SORTS.contains(it) } ?: ""
        ignoredUpdateVersion = root.optString("ignoredUpdateVersion").trim()
        autoCheckUpdate = if (root.has("autoCheckUpdate") && !root.isNull("autoCheckUpdate")) {
            root.optBoolean("autoCheckUpdate", true)
        } else true
    }

    private fun trackToJson(t: TrackItem): JSONObject {
        val p = t.forPersistence()
        return JSONObject().apply {
            put("key", p.key); put("kind", p.kind); put("title", p.title); put("url", p.url)
            if (p.artist.isNotEmpty()) put("artist", p.artist)
            if (p.album.isNotEmpty()) put("album", p.album)
            if (p.dir.isNotEmpty()) put("dir", p.dir)
            if (p.duration.isNotEmpty()) put("duration", p.duration)
            if (p.source.isNotEmpty()) put("source", p.source)
            if (p.rid.isNotEmpty()) put("rid", p.rid)
            if (p.pic.isNotEmpty()) put("pic", p.pic)
            if (p.directUrl.isNotEmpty()) put("directUrl", p.directUrl)
            if (p.category.isNotEmpty()) put("category", p.category)
            if (p.vipTag.isNotEmpty()) put("vipTag", p.vipTag)
            if (p.vipPlayable) put("vipPlayable", true)
            if (p.pubDate.isNotEmpty()) put("pubDate", p.pubDate)
            if (p.rawUrl.isNotEmpty()) put("rawUrl", p.rawUrl)
            if (p.codec.isNotEmpty()) put("codec", p.codec)
            if (p.bitrate > 0) put("bitrate", p.bitrate)
            if (p.country.isNotEmpty()) put("country", p.country)
            if (p.tags.isNotEmpty()) put("tags", p.tags)
            if (p.feedUrl.isNotEmpty()) put("feedUrl", p.feedUrl)
            if (p.feedName.isNotEmpty()) put("feedName", p.feedName)
            if (p.savedAt > 0) put("savedAt", p.savedAt)
        }
    }

    private fun parseTracks(arr: JSONArray?): List<TrackItem> {
        if (arr == null) return emptyList()
        return buildList(arr.length()) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val title = o.optString("title").ifEmpty { o.optString("name") }
                val key = TrackItem.normalizeKey(o.optString("key"))
                if (title.isEmpty() && key.isEmpty()) continue
                add(TrackItem(
                    key = key.ifEmpty { o.optString("url") },
                    kind = o.optString("kind").ifEmpty { "online" },
                    title = title,
                    artist = o.optString("artist"),
                    album = o.optString("album"),
                    dir = o.optString("dir"),
                    duration = o.optString("duration"),
                    source = o.optString("source"),
                    rid = o.optString("rid"),
                    pic = o.optString("pic"),
                    url = o.optString("url"),
                    directUrl = o.optString("directUrl"),
                    category = o.optString("category"),
                    vipTag = o.optString("vipTag"),
                    vipPlayable = o.optBoolean("vipPlayable", false),
                    pubDate = o.optString("pubDate"),
                    rawUrl = o.optString("rawUrl"),
                    codec = o.optString("codec"),
                    bitrate = o.optInt("bitrate", 0),
                    country = o.optString("country"),
                    tags = o.optString("tags"),
                    feedUrl = o.optString("feedUrl"),
                    feedName = o.optString("feedName"),
                    savedAt = o.optLong("savedAt", 0L)
                ))
            }
        }
    }

    private fun parsePlaylists(arr: JSONArray?): List<PlaylistInfo> {
        val list = mutableListOf<PlaylistInfo>()
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val id = o.optString("id")
                val name = o.optString("name")
                if (id.isNotEmpty() && name.isNotEmpty()) {
                    list.add(PlaylistInfo(id, name, parseTracks(o.optJSONArray("items")), o.optLong("updatedAt", 0L)))
                }
            }
        }
        return ensureBuiltinPlaylists(list)
    }

    private fun parseProgress(obj: JSONObject?): Map<String, ProgressEntry> {
        if (obj == null) return emptyMap()
        return buildMap {
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val e = obj.optJSONObject(k) ?: continue
                put(TrackItem.normalizeKey(k), ProgressEntry(e.optDouble("position", 0.0), e.optDouble("duration", 0.0), e.optBoolean("played", false), e.optLong("updatedAt", 0L)))
            }
        }
    }

    private fun parseStrings(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        return buildList(arr.length()) {
            for (i in 0 until arr.length()) {
                val s = arr.optString(i)
                if (s.isNotEmpty()) add(s)
            }
        }
    }

    companion object {
        const val PL_FAV = "fav"
        const val PL_PODCAST = "podcast"
        const val PL_RADIO = "radio"
        const val PL_LOCAL = "localpls"
        private val BUILTIN_PL_IDS = listOf(PL_FAV, PL_PODCAST, PL_RADIO)
        private val THEMES = setOf("auto", "porcelain", "obsidian", "mint-auto", "mint", "forest", "paper")
        private val TABS = setOf("online", "library", "podcast", "radio", "mine")
        private val MINE_TABS = setOf(PL_FAV, PL_PODCAST, PL_RADIO, PL_LOCAL, "hist")
        private val SORTS = setOf("title", "title_desc", "artist", "artist_desc")
        private val SPEED_STEPS = listOf(1.0f, 1.25f, 1.5f, 2.0f)

        @Volatile
        private var instance: UserStore? = null

        fun isBuiltinPlaylist(id: String): Boolean = BUILTIN_PL_IDS.contains(id)

        private fun defaultBuiltins(): List<PlaylistInfo> = listOf(
            PlaylistInfo(PL_FAV, "音乐收藏", emptyList(), 0L),
            PlaylistInfo(PL_PODCAST, "播客收藏", emptyList(), 0L),
            PlaylistInfo(PL_RADIO, "电台收藏", emptyList(), 0L)
        )

        fun ensureBuiltinPlaylists(list: MutableList<PlaylistInfo>): MutableList<PlaylistInfo> {
            val out = list.toMutableList()
            for (b in defaultBuiltins()) {
                if (out.none { it.id == b.id }) out.add(b)
            }
            return out
        }

        fun get(context: Context): UserStore = instance ?: synchronized(this) {
            instance ?: UserStore(context.applicationContext).also { instance = it }
        }

        fun speedSteps(): List<Float> = SPEED_STEPS
    }
}

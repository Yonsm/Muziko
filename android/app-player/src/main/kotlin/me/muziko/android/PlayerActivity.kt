package me.muziko.android

import android.animation.ValueAnimator
import android.app.Activity
import android.app.Dialog
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.SystemClock
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.animation.AccelerateDecelerateInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.PopupWindow
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import me.muziko.core.MuzikoConfig
import me.muziko.core.PermissionHelper
import java.text.Collator
import java.util.Locale
import java.util.concurrent.Executors

/**
 * 众乐乐 Android 纯原生 Kotlin 播放器主界面（全面对标 Web Player 与 Apple 端）：
 * - 5 套 Web 主题（瓷白 / 翠微 / 素笺 / 暗夜 / 森夜）全域实时切换
 * - 顶栏品牌点击打开「关于」弹窗（含 5 色主题切换与「使用概览」实时运行时长）；按当前页展示「会员 / 重扫 / 数据」入口
 * - 完整功能：发现（音源与榜单胶囊 + 失败重试 + 批量下载）、曲库（全部合集筛选 + 重扫）、播客、电台、我的（胶囊切换 + 内联曲目列表）
 * - 保留 Android TV 遥控器 D-pad 焦点框、菜单键与媒体快捷键
 */
internal fun sortLabel(mode: String): String = when (mode) {
    "title" -> tr("标题升序", "Title ↑"); "title_desc" -> tr("标题降序", "Title ↓")
    "artist" -> tr("歌手升序", "Artist ↑"); "artist_desc" -> tr("歌手降序", "Artist ↓")
    else -> tr("默认排序", "Default")
}

internal fun nextSortMode(mode: String, allowDefault: Boolean = true): String = when (mode) {
    "title" -> "title_desc"; "title_desc" -> "artist"; "artist" -> "artist_desc"
    "artist_desc" -> if (allowDefault) "" else "title"; else -> "title"
}

class PlayerActivity : Activity() {
    private val io = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())
    private fun runIo(block: () -> Unit) {
        if (!io.isShutdown && isUiAlive()) try { io.execute(block) } catch (_: java.util.concurrent.RejectedExecutionException) {}
    }
    private val client = MuzikoClient()
    private lateinit var userStore: UserStore

    private var currentThemePref: MuzikoThemePref = MuzikoThemePref.AUTO
    private var currentTheme: MuzikoTheme = MuzikoTheme.PORCELAIN

    private var playerService: PlayerService? = null
    private var serviceBound = false
    private var nowPlayingDialog: NowPlayingDialog? = null
    private var aboutDialog: MuzikoCardDialog? = null
    private var vipDialog: MuzikoCardDialog? = null
    private var vipSubDialog: MuzikoCardDialog? = null
    private var vipSubCleanup: (() -> Unit)? = null

    private var features = ServerFeatures()
    private var connected = false
    private var bootGen = 0
    private var pendingIncomingAudioUris: List<Uri> = emptyList()

    private var activeTab = "online"
    private var mineMode = "fav" // "fav" | "podcast" | "radio" | "hist" | "playlist:<id>"
    private data class RequestIdentity(
        val tab: String,
        val mode: String,
        val query: String,
        val source: String,
        val targetId: String,
        val revision: Int
    )

    private var selectedSource = ""
    private var activeBoardId = ""
    private var boardRawOffset = 0
    private var boardHasMore = false
    private var boardLoadingMore = false
    private var boardLoading = false
    private var boardError: String? = null
    private var onlineReqRev = 0
    private var activeOnlineReq: RequestIdentity? = null
    private var onlineSearchMode = false
    private var selectedLocalDir = ""
    private var localQueryText = ""
    private var localScanning = false
    private var sweepBarActive = false
    private var sweepPending: Runnable? = null
    private var sweepShownAt = 0L
    private var localScanAnim: ValueAnimator? = null
    private var localTotal = 0
    private var localRawOffset = 0
    private var localDirs: List<String> = emptyList()
    private var localDirCounts: Map<String, Int> = emptyMap()
    private var localDirsLoaded = false
    private var lastHasLocalDirs = false
    private var localScanPollRunnable: Runnable? = null
    private var localLoadingMore = false
    private var localReqRev = 0
    private var activeLocalReq: RequestIdentity? = null
    private var podcastSourceMode = ""
    private var podcastCountry = "cn"
    private var podcastBoards: List<PodcastBoard> = emptyList()
    private var activePodcastBoardId = ""
    private var podcastListFeeds: List<PodcastFeed> = emptyList()
    private var podcastSearchResults: List<PodcastFeed> = emptyList()
    private var loadingPodcastUrl: String? = null
    private var backInvokedCallback: Any? = null
    private var podcastSearchMode = false
    private var podcastLoading = false
    private var podcastError: String? = null
    private var podcastReqRev = 0
    private var activePodcastReq: RequestIdentity? = null
    private var radioSourceMode = ""
    private var radioCountry = ""
    private var radioCountries: List<CountryOption> = emptyList()
    private var radioBoards: List<RadioBoard> = emptyList()
    private var activeRadioBoardId = "hot"
    private var radioPublicStations: List<TrackItem> = emptyList()
    private var radioSearchResults: List<TrackItem> = emptyList()
    private var radioSearchMode = false
    private var radioLoading = false
    private var radioError: String? = null
    private var radioReqRev = 0
    private var activeRadioReq: RequestIdentity? = null
    private var selectedRadioCat = ""
    private var onlineQueryText = ""
    private var podcastQueryText = ""
    private var radioQueryText = ""
    private var mineQueryText = ""
    private var suppressSearchWatcher = false
    private var lastFocusedListPos = -1
    private var restoreListFocusPending = false

    private var boards: List<BoardInfo> = emptyList()
    private var onlineTracks: List<TrackItem> = emptyList()
    private var rawLocalTracks: MutableList<TrackItem> = mutableListOf()
    private var localTracks: MutableList<TrackItem> = mutableListOf()
    private var podcastFeeds: List<PodcastFeed> = emptyList()
    private var askedNotifPerm = false
    private var askedAudioPerm = false

    private var radios: List<TrackItem> = emptyList()
    private var favorites: List<TrackItem> = emptyList()

    private var history: List<TrackItem> = emptyList()
    private var playlists: List<PlaylistInfo> = emptyList()
    private var progressMap: Map<String, Double> = emptyMap()
    private var playedKeys: Set<String> = emptySet()
    private var vips: List<VIPStatus> = emptyList()

    private val downloadQueue = ArrayDeque<TrackItem>()
    private var activeDownloadKey: String? = null
    private var downloadDone = 0
    private var downloadTotal = 0
    private var checkingDownload = false
    private var downloadRunning = false
    private var downloadSeq = 0
    private var downloadOk = 0
    private var downloadSkipped = 0
    private var downloadFail = 0
    private var downloadLastErr = ""

    private val loadedTabs = HashSet<String>()
    private val tabScrollPos = HashMap<String, Pair<Int, Int>>()

    private data class TabButtonViews(
        val container: LinearLayout,
        val icon: ImageView,
        val label: TextView,
        val kind: MuzikoIcons.Kind
    )

    private lateinit var rootLayout: FrameLayout
    private lateinit var headerWrap: LinearLayout
    private lateinit var headerBar: LinearLayout
    private lateinit var brandBox: LinearLayout
    private lateinit var logoBadge: ImageView
    private lateinit var headerTitleTv: TextView
    private lateinit var headerSubTv: TextView
    private lateinit var headerActionsBox: LinearLayout

    private lateinit var searchBarBox: LinearLayout
    private lateinit var searchLeftSlot: LinearLayout
    private lateinit var searchFieldBox: LinearLayout
    private lateinit var searchEt: EditText
    private lateinit var searchHintIconView: ImageView
    private lateinit var searchClearBtn: TextView
    private lateinit var searchActionBtn: ImageView
    private var hasSearchLeftCapsule: Boolean = false
    private var activeDropdown: PopupWindow? = null
    private var searchHistoryPopupOpen = false
    private var pendingMusicDirPick = false
    private lateinit var chipsScroll: HorizontalScrollView
    private lateinit var chipsContainer: LinearLayout
    private lateinit var cardsScroll: HorizontalScrollView
    private lateinit var cardsContainer: LinearLayout
    private lateinit var slowNoticeOverlay: LinearLayout
    private lateinit var slowNoticeTv: TextView
    private lateinit var slowCancelBtn: TextView
    private lateinit var toastTv: TextView
    private var toastIsError = false
    private val toastHide = Runnable { if (::toastTv.isInitialized) { toastTv.visibility = View.GONE; toastTv.isClickable = false; syncTopStatusBars() } }

    private lateinit var listCardWrap: FrameLayout
    private lateinit var listScanBar: View
    private lateinit var trackListView: ListView
    private lateinit var emptyHintBox: LinearLayout
    private lateinit var emptyHintTv: TextView
    private lateinit var emptyActionBtn: TextView
    private lateinit var loadMoreFooterWrap: FrameLayout
    private lateinit var loadMoreFooterBtn: TextView
    private lateinit var dockWrap: LinearLayout
    private lateinit var dockMainRow: LinearLayout
    private lateinit var dockDivider: View
    private lateinit var downloadBar: FrameLayout
    private lateinit var downloadSpin: ProgressBar
    private lateinit var downloadStatusTv: TextView
    private lateinit var downloadCancelBtn: TextView
    private lateinit var downloadProgressView: View
    private lateinit var miniBar: LinearLayout
    private lateinit var miniTopRow: FrameLayout
    private lateinit var miniLiveBadge: LinearLayout
    private lateinit var miniLiveIcon: ImageView
    private lateinit var miniLiveTv: TextView
    private lateinit var miniProgressRow: LinearLayout
    private lateinit var miniElapsedTv: TextView
    private val isTv: Boolean by lazy { isTelevision() }
    private lateinit var miniDurationTv: TextView
    private lateinit var miniInfoBox: LinearLayout
    private lateinit var miniCover: ImageView
    private lateinit var miniTitle: TextView
    private lateinit var miniSub: TextView
    private lateinit var miniFavBtn: ImageView
    private lateinit var miniLoopBtn: ImageView
    private lateinit var miniPrevBtn: ImageView
    private lateinit var miniPlayBtn: ImageView
    private lateinit var miniNextBtn: ImageView
    private lateinit var miniSpeedBtn: TextView
    private lateinit var miniSleepBtn: ImageView
    private lateinit var miniLyricBtn: ImageView
    private lateinit var miniQueueBtn: ImageView
    private lateinit var miniProgress: ProgressBar
    private lateinit var bottomNav: LinearLayout
    private val tabButtons = LinkedHashMap<String, TabButtonViews>()

    private var displayedTracks: List<TrackItem> = emptyList()
    private var displayedPodcastFeeds: List<PodcastFeed> = emptyList()
    private var showingPodcastChannelList = false
    private var boardQuery = ""
    private var loadingPlaylistKey: String? = null
    private var activePlaylistQueueKey: String? = null
    private var activeQueueTitle: String = ""
    private var queueSortMode: String = ""
    private var activeLocalPlaylistId: String = ""
    private val cloudPlaylists: HashMap<String, List<TrackItem>> = HashMap()
    private val cloudPlLoading: HashSet<String> = HashSet()
    private var libPushing = false
    private var listCols = 1

    private fun activeListCols(): Int = listCols

    private fun currentListAdapter(): android.widget.ListAdapter? =
        (trackListView.adapter as? android.widget.HeaderViewListAdapter)?.wrappedAdapter ?: trackListView.adapter

    private fun attachCellInteraction(cell: LinearLayout) {
        cell.isFocusable = true
        cell.setOnClickListener { v -> (v.getTag(R_GRID_IDX_TAG) as? Int)?.let(::onDataItemClick) }
        cell.setOnLongClickListener { v ->
            val idx = v.getTag(R_GRID_IDX_TAG) as? Int ?: return@setOnLongClickListener false
            showTrackContextMenu(v, idx)
            true
        }
    }

    private fun wrapGridRow(
        convertView: View?,
        rowPos: Int,
        totalCount: Int,
        createCell: () -> LinearLayout,
        rowOffset: Int = 0,
        idxOffset: Int = 0,
        bindCell: (LinearLayout, Int) -> Unit
    ): View {
        if (listCols == 1) {
            val cell = (convertView as? LinearLayout)?.takeIf { it.getTag(R_GRID_TAG) == null }
                ?: createCell().also(::attachCellInteraction)
            cell.setTag(R_GRID_IDX_TAG, idxOffset + rowPos)
            cell.setTag(R_GRID_ROW_TAG, rowOffset + rowPos)
            cell.setTag(R_GRID_COL_TAG, 0)
            cell.isFocusable = true
            bindCell(cell, rowPos)
            return cell
        }
        val cols = listCols
        val container = (convertView as? LinearLayout)?.takeIf { it.getTag(R_GRID_TAG) == cols } ?: LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setTag(R_GRID_TAG, cols)
            for (c in 0 until cols) {
                val cell = createCell().also(::attachCellInteraction)
                addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { if (c + 1 < cols) rightMargin = dp(8) })
            }
        }
        for (c in 0 until cols) {
            val cell = container.getChildAt(c) as LinearLayout
            val idx = rowPos * cols + c
            if (idx < totalCount) {
                cell.setTag(R_GRID_IDX_TAG, idxOffset + idx)
                cell.setTag(R_GRID_ROW_TAG, rowOffset + rowPos)
                cell.setTag(R_GRID_COL_TAG, c)
                cell.isFocusable = true
                cell.visibility = View.VISIBLE
                bindCell(cell, idx)
            } else {
                cell.setTag(R_GRID_IDX_TAG, null)
                cell.setTag(R_GRID_ROW_TAG, null)
                cell.setTag(R_GRID_COL_TAG, null)
                cell.isFocusable = false
                cell.visibility = View.INVISIBLE
            }
        }
        return container
    }

    private val trackAdapter = object : BaseAdapter() {
        override fun getCount(): Int = (displayedTracks.size + listCols - 1) / listCols
        override fun getItem(p: Int): Any = displayedTracks[minOf(p * listCols, displayedTracks.lastIndex)]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View =
            wrapGridRow(convertView, position, displayedTracks.size, ::createTrackRowView) { cell, idx ->
                bindTrackRow(cell, displayedTracks[idx], idx)
            }
    }

    private val podcastFeedAdapter = object : BaseAdapter() {
        private fun feedRows(): Int = (displayedPodcastFeeds.size + listCols - 1) / listCols
        private fun favEpisodes(): List<TrackItem> = if (activeTab == "mine" && mineMode == "podcast") displayedTracks else emptyList()
        override fun getCount(): Int = feedRows() + (favEpisodes().size + listCols - 1) / listCols
        override fun getItem(p: Int): Any = if (p < feedRows()) displayedPodcastFeeds[minOf(p * listCols, displayedPodcastFeeds.lastIndex)] else favEpisodes()[minOf((p - feedRows()) * listCols, favEpisodes().lastIndex)]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val fRows = feedRows()
            return if (position < fRows) {
                wrapGridRow(convertView, position, displayedPodcastFeeds.size, ::createTrackRowView) { cell, idx ->
                    val f = displayedPodcastFeeds[idx]
                    bindTrackRow(cell, TrackItem(key = "feed:${f.url}", title = f.name, artist = f.category.ifEmpty { tr("播客频道", "Podcast channel") }, pic = f.pic, url = f.url, kind = "podcast_feed", source = f.source, rid = f.id), idx, feed = f)
                }
            } else {
                val eps = favEpisodes()
                wrapGridRow(convertView, position - fRows, eps.size, ::createTrackRowView, rowOffset = fRows, idxOffset = displayedPodcastFeeds.size) { cell, idx ->
                    bindTrackRow(cell, eps[idx], displayedPodcastFeeds.size + idx)
                }
            }
        }
    }


    private fun activeBoardIsPlaylists(): Boolean =
        boards.firstOrNull { it.id == activeBoardId }?.isPlaylists == true

    private fun loggedInUserPlaylistSources(): List<String> =
        if (features.readOnly) emptyList() else features.sourceMeta.filter { m -> m.hasUserPlaylists && vips.any { it.platform == m.id && it.loggedIn && it.tokenState != "invalid" } }.map { it.id }

    private fun exportablePlaylistSources(): List<String> =
        if (features.readOnly) emptyList() else features.sourceMeta.filter { m -> m.canExportPlaylist && vips.any { it.platform == m.id && it.loggedIn && it.tokenState != "invalid" } }.map { it.id }

    private fun syncableTracks(items: List<TrackItem>): List<TrackItem> =
        items.filter { it.kind != "radio" && it.kind != "podcast" && it.title.isNotEmpty() }



    private val userStoreListener = object : UserStore.Listener {
        override fun onPersonalDataChanged() {
            refreshPersonalStateFromStore()
        }
    }

    private var lastListEngineSig: String = ""
    private var lastMiniVisualSig: String = ""
    private var lastMiniPosSec: Int = -1
    private var lastMiniDurSec: Int = -2

    private val engineListener = object : PlaybackEngine.Listener {
        override fun onStateChanged() {
            updateMiniPlayer()
            val eng = playerService?.engine
            val listSig = eng?.currentTrack?.key.orEmpty()
            if (listSig != lastListEngineSig) {
                lastListEngineSig = listSig
                notifyAdapterPreservingFocus(trackAdapter)

            }
            nowPlayingDialog?.takeIf { it.isShowing }?.refresh()
        }

        override fun onTrackStarted(track: TrackItem, sessionSeq: Int) {
            if (!track.supportsLyrics) return
            runIo {
                val parsed = try { client.fetchLyricLines(track) } catch (_: Throwable) { emptyList() }
                main.post {
                    playerService?.engine?.setLyrics(parsed, sessionSeq)
                }
            }
            if (track.pic.isNotBlank()) {
                main.post { backfillListPic(track.key, track.pic) }
            } else {
                runIo {
                    val pic = try { client.fetchPic(track) } catch (_: Throwable) { "" }
                    if (pic.isNotEmpty()) main.post {
                        if (playerService?.engine?.updateCurrentTrackPic(pic, sessionSeq) == true) {
                            backfillListPic(track.key, pic)
                            runIo { userStore.recordHistory(track.copy(pic = pic)) }
                        }
                    }
                }
            }
        }

        override fun onToast(message: String) = toast(message)
    }

    private fun backfillListPic(key: String, pic: String) {
        if (key.startsWith("library:")) {
            val ri = rawLocalTracks.indexOfFirst { it.key == key && it.pic.isBlank() }
            if (ri >= 0) rawLocalTracks[ri] = rawLocalTracks[ri].copy(pic = pic)
            val li = localTracks.indexOfFirst { it.key == key && it.pic.isBlank() }
            if (li >= 0) localTracks = localTracks.toMutableList().apply { this[li] = this[li].copy(pic = pic) }
        } else {
            val oi = onlineTracks.indexOfFirst { it.key == key && it.pic.isBlank() }
            if (oi >= 0) onlineTracks = onlineTracks.toMutableList().apply { this[oi] = this[oi].copy(pic = pic) }
        }
        val di = displayedTracks.indexOfFirst { it.key == key && it.pic.isBlank() }
        if (di >= 0) {
            displayedTracks = displayedTracks.toMutableList().apply { this[di] = this[di].copy(pic = pic) }
            notifyAdapterPreservingFocus(trackAdapter)
        }
    }

    private val serviceConn = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            val svc = (binder as PlayerService.LocalBinder).service
            playerService = svc
            serviceBound = true
            svc.engine.addListener(engineListener)
            engineListener.onStateChanged()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            playerService?.engine?.removeListener(engineListener)
            playerService = null
            serviceBound = false
            lastListEngineSig = ""
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        userStore = UserStore.get(this)
        userStore.addListener(userStoreListener)
        currentThemePref = MuzikoTheme.loadPref(this)
        currentTheme = MuzikoTheme.resolve(this, currentThemePref)
        activeTab = userStore.getTab()
        lastHasLocalDirs = getSharedPreferences("muziko_ui", MODE_PRIVATE).getBoolean("has_local_dirs", false)
        mineMode = userStore.getMineTab()
        selectedSource = userStore.getOnlineSource()
        podcastSourceMode = userStore.getPodcastSource()
        radioSourceMode = userStore.getRadioSource()
        podcastCountry = userStore.getPodcastCountry()
        radioCountry = userStore.getRadioCountry()
        savedInstanceState?.let { b ->
            activeTab = b.getString("active_tab", activeTab)
            mineMode = b.getString("mine_mode", mineMode)
            selectedSource = b.getString("selected_source", selectedSource)
            activeBoardId = b.getString("active_board", activeBoardId)
            selectedLocalDir = b.getString("selected_local_dir", selectedLocalDir)
            localQueryText = b.getString("local_query", localQueryText)
            podcastSourceMode = b.getString("podcast_source_mode", podcastSourceMode)
            activePodcastBoardId = b.getString("active_podcast_board", activePodcastBoardId)
            radioSourceMode = b.getString("radio_source_mode", radioSourceMode)
            activeRadioBoardId = b.getString("active_radio_board", activeRadioBoardId)
            selectedRadioCat = b.getString("selected_radio_cat", selectedRadioCat)
            lastFocusedListPos = b.getInt("last_focused_pos", -1)
        }
        setContentView(buildMainLayout())
        if (!rootLayout.isInTouchMode || isTv) {
            rootLayout.post { if (isUiAlive() && currentFocus == null) focusFirstContentItemOrDock() }
        }
        applyTheme()
        applyCompactLayoutForOrientation()
        refreshPersonalStateFromStore()
        userStore.lastLoadWarning?.let { toast(it, isError = true) }

        val svcIntent = Intent(this, PlayerService::class.java)
        try { startService(svcIntent) } catch (_: Throwable) {}
        bindService(svcIntent, serviceConn, Context.BIND_AUTO_CREATE)

        extractAudioUrisFromIntent(intent).takeIf { it.isNotEmpty() }?.let { pendingIncomingAudioUris = it }
        bootstrapCoreAndConnect()
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        if (intent != null) setIntent(intent)
        val uris = extractAudioUrisFromIntent(intent)
        if (uris.isNotEmpty()) {
            if (connected) importAudioUris(uris) else pendingIncomingAudioUris = uris
        }
    }

    override fun onStop() {
        super.onStop()
        playerService?.flushProgressAsync()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("active_tab", activeTab)
        outState.putString("mine_mode", mineMode)
        outState.putString("selected_source", selectedSource)
        outState.putString("active_board", activeBoardId)
        outState.putString("selected_local_dir", selectedLocalDir)
        outState.putString("local_query", localQueryText)
        outState.putString("podcast_source_mode", podcastSourceMode)
        outState.putString("active_podcast_board", activePodcastBoardId)
        outState.putString("radio_source_mode", radioSourceMode)
        outState.putString("active_radio_board", activeRadioBoardId)
        outState.putString("selected_radio_cat", selectedRadioCat)
        outState.putInt("last_focused_pos", lastFocusedListPos)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val resolved = MuzikoTheme.resolve(this, currentThemePref)
        val themeChanged = resolved != currentTheme
        if (themeChanged) {
            currentTheme = resolved
            applyTheme()
        }
        if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
        if (themeChanged && vipDialog?.isShowing == true) showVipDialog()
        nowPlayingDialog?.takeIf { it.isShowing }?.onConfigChanged(themeChanged)
        applyCompactLayoutForOrientation()
        renderActiveTab()
        updateMiniPlayer()
    }

    private fun seekByStep(sign: Int) {
        val eng = playerService?.engine ?: return
        if (eng.durationMs <= 0) return
        val step = if (eng.currentTrack?.kind == "podcast") 15_000 else 5_000
        eng.seekTo((eng.currentPositionMs + sign * step).coerceIn(0, eng.durationMs))
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        val eng = playerService?.engine
        when (keyCode) {
            KeyEvent.KEYCODE_MENU -> {
                val focused = currentFocus
                val cellIdx = focused?.getTag(R_GRID_IDX_TAG) as? Int
                if (focused != null && cellIdx != null && isDescendantOf(focused, trackListView)) {
                    showTrackContextMenu(focused, cellIdx)
                    return true
                }
                if (eng?.currentTrack != null) openNowPlaying(0) else showAboutDialog()
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> { triggerPlayOrFallback(); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY -> { if (eng?.currentTrack != null) eng.resume() else triggerPlayOrFallback(); return true }
            KeyEvent.KEYCODE_MEDIA_PAUSE -> { eng?.pause(); return true }
            KeyEvent.KEYCODE_MEDIA_STOP -> { eng?.pause(); return true }
            KeyEvent.KEYCODE_MEDIA_NEXT -> { eng?.next(userInitiated = true); return true }
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> { eng?.previous(); return true }
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { seekByStep(1); return true }
            KeyEvent.KEYCODE_MEDIA_REWIND -> { seekByStep(-1); return true }
            KeyEvent.KEYCODE_ESCAPE -> { @Suppress("DEPRECATION") onBackPressed(); return true }
        }
        val meta = event?.metaState ?: 0
        val ctrl = (meta and KeyEvent.META_CTRL_MASK) != 0
        val altOrMeta = (meta and (KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)) != 0
        val shift = (meta and KeyEvent.META_SHIFT_MASK) != 0
        if (ctrl && !shift && !altOrMeta && (event?.repeatCount ?: 0) == 0 && keyCode == KeyEvent.KEYCODE_R) {
            refreshCurrentTab(); return true
        }
        if (!ctrl && !altOrMeta && currentFocus !is EditText) {
            if (shift && (keyCode == KeyEvent.KEYCODE_DPAD_LEFT || keyCode == KeyEvent.KEYCODE_DPAD_RIGHT)) {
                seekByStep(if (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT) 1 else -1); return true
            }
            if (!shift && (event?.repeatCount ?: 0) == 0) when (keyCode) {
                KeyEvent.KEYCODE_F5 -> { refreshCurrentTab(); return true }
                KeyEvent.KEYCODE_SPACE -> { triggerPlayOrFallback(); return true }
                KeyEvent.KEYCODE_F -> { eng?.currentTrack?.let { toggleFavorite(it) }; return true }
                KeyEvent.KEYCODE_L -> { openNowPlaying(2); return true }
                KeyEvent.KEYCODE_Q -> { openNowPlaying(1); return true }
                KeyEvent.KEYCODE_SLASH -> { if (searchBarBox.visibility == View.VISIBLE) { searchEt.requestFocus(); searchEt.post { showSearchHistoryDropdown(allowNonTouch = true) }; return true } }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun isInSearchMode(): Boolean = when (activeTab) {
        "online" -> onlineSearchMode
        "podcast" -> podcastSearchMode
        "radio" -> radioSearchMode
        "library" -> localQueryText.isNotEmpty()
        "mine" -> mineQueryText.isNotEmpty()
        else -> false
    }

    private fun syncBackCallback(unregister: Boolean = false) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val need = !unregister && (isTv || activeDropdown != null || isInSearchMode())
        if (need && backInvokedCallback == null) {
            val cb = android.window.OnBackInvokedCallback { if (!handleBackAction()) finish() }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb)
            backInvokedCallback = cb
        } else if (!need && backInvokedCallback != null) {
            runCatching { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(backInvokedCallback as android.window.OnBackInvokedCallback) }
            backInvokedCallback = null
        }
    }

    private fun handleBackAction(): Boolean {
        if (activeDropdown != null) { activeDropdown?.dismiss(); activeDropdown = null; syncBackCallback(); return true }
        if (isInSearchMode()) {
            onlineSearchMode = false; podcastSearchMode = false; podcastSearchResults = emptyList(); radioSearchMode = false
            when (activeTab) {
                "online" -> onlineQueryText = ""
                "library" -> { localQueryText = ""; loadLocalPage(reset = true) }
                "podcast" -> podcastQueryText = ""
                "radio" -> radioQueryText = ""
                "mine" -> mineQueryText = ""
            }
            setSearchTextSilently("")
            renderActiveTab()
            if (!rootLayout.isInTouchMode || isTv) focusFirstContentItemOrDock()
            return true
        }
        if ((!rootLayout.isInTouchMode || isTv) && !isInBottomNav()) {
            if (focusActiveTabButton()) return true
        }
        return false
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (!handleBackAction()) {
            @Suppress("DEPRECATION")
            super.onBackPressed()
        }
    }

    /**
     * D-pad 焦点导航路由（手机外接键盘、平板、Android TV 共用）：
     * 1) 修复 ListView 单/多列跨行滚屏与悬浮顶栏/底栏遮挡；
     * 2) 明确 L1 顶栏 ↔ L2 搜索/胶囊 ↔ L3 列表/空态 ↔ L4 统一底部 Dock 的跨区出口。
     */
    private val searchBarRect = android.graphics.Rect()

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (ev.action == MotionEvent.ACTION_DOWN && searchEt.hasFocus()) {
            searchBarBox.getGlobalVisibleRect(searchBarRect)
            if (!searchBarRect.contains(ev.rawX.toInt(), ev.rawY.toInt())) hideKeyboard()
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action != KeyEvent.ACTION_DOWN) return super.dispatchKeyEvent(event)
        val code = event.keyCode
        val isDpad = code == KeyEvent.KEYCODE_DPAD_UP || code == KeyEvent.KEYCODE_DPAD_DOWN ||
            code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT
        if (!isDpad || activeDropdown?.isShowing == true) return super.dispatchKeyEvent(event)
        if ((event.metaState and (KeyEvent.META_SHIFT_MASK or KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)) != 0) {
            return super.dispatchKeyEvent(event)
        }
        if (!::rootLayout.isInitialized) return super.dispatchKeyEvent(event)

        val focused = rootLayout.findFocus()
        if (focused == null) {
            if (focusActiveTabButton() || focusFirstContentItemOrDock()) return true
            return super.dispatchKeyEvent(event)
        }

        // L3a: 焦点在列表数据单元格内（单列/多列统一按真实行号与列号导航）
        val cellIdx = focused.getTag(R_GRID_IDX_TAG) as? Int
        if (cellIdx != null && isDescendantOf(focused, trackListView)) {
            val cols = activeListCols().coerceAtLeast(1)
            val rowCount = currentListAdapter()?.count ?: 0
            val rowPos = (focused.getTag(R_GRID_ROW_TAG) as? Int) ?: (cellIdx / cols)
            val colIdx = (focused.getTag(R_GRID_COL_TAG) as? Int) ?: (cellIdx % cols)
            lastFocusedListPos = cellIdx
            when (code) {
                KeyEvent.KEYCODE_DPAD_LEFT -> {
                    if (colIdx > 0) focusListCell(rowPos, colIdx - 1, movingDown = false)
                    else focusHeaderFromListTop()
                    return true
                }
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    if (colIdx + 1 < cols && findVisibleCellView(rowPos, colIdx + 1, fallback = false) != null) {
                        focusListCell(rowPos, colIdx + 1, movingDown = true)
                    } else {
                        focusActiveTabButton()
                    }
                    return true
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (rowPos + 1 < rowCount) {
                        focusListCell(rowPos + 1, colIdx, movingDown = true)
                    } else if (loadMoreFooterWrap.visibility == View.VISIBLE && loadMoreFooterBtn.isShown) {
                        trackListView.setSelection(trackListView.count - 1)
                        trackListView.post { loadMoreFooterBtn.requestFocus() }
                    } else {
                        focusActiveTabButton()
                    }
                    return true
                }
                KeyEvent.KEYCODE_DPAD_UP -> {
                    if (rowPos > 0) {
                        focusListCell(rowPos - 1, colIdx, movingDown = false)
                    } else {
                        focusHeaderFromListTop()
                    }
                    return true
                }
            }
        }

        if (focused === trackListView) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) focusHeaderFromListTop()
            else focusFirstContentItemOrDock()
            return true
        }

        if (focused === loadMoreFooterBtn) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) {
                val rowCount = currentListAdapter()?.count ?: 0
                if (rowCount > 0) focusListCell(rowCount - 1, 0, movingDown = false) else focusHeaderFromListTop()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) { focusActiveTabButton(); return true }
        }

        if (focused === emptyActionBtn) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) { focusHeaderFromListTop(); return true }
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) { focusActiveTabButton(); return true }
        }

        if (isDescendantOf(focused, searchBarBox)) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) { focusTopBar(); return true }
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) {
                if (!focusChipRow(chipsContainer) && !focusChipRow(cardsContainer)) focusFirstContentItemOrDock()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT) {
                val forward = code == KeyEvent.KEYCODE_DPAD_RIGHT
                val allowMove = focused !== searchEt ||
                    (!forward && searchEt.selectionStart <= 0) ||
                    (forward && searchEt.selectionEnd >= searchEt.length())
                if (allowMove) {
                    moveFocusInGroup(searchBarBox.collectFocusables(), focused, forward)
                    return true
                }
            }
            return super.dispatchKeyEvent(event)
        }

        if (isDescendantOf(focused, chipsScroll)) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) {
                if (!focusSearchBar()) focusTopBar()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) {
                if (!focusChipRow(cardsContainer)) focusFirstContentItemOrDock()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT) {
                moveFocusInGroup(chipsContainer.collectFocusables(), focused, code == KeyEvent.KEYCODE_DPAD_RIGHT)
                return true
            }
            return super.dispatchKeyEvent(event)
        }

        if (isDescendantOf(focused, cardsScroll)) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) {
                if (!focusChipRow(chipsContainer) && !focusSearchBar()) focusTopBar()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) {
                focusFirstContentItemOrDock()
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT) {
                moveFocusInGroup(cardsContainer.collectFocusables(), focused, code == KeyEvent.KEYCODE_DPAD_RIGHT)
                return true
            }
            return super.dispatchKeyEvent(event)
        }

        if (isDescendantOf(focused, headerWrap)) {
            if (code == KeyEvent.KEYCODE_DPAD_UP) return true
            if (code == KeyEvent.KEYCODE_DPAD_DOWN) {
                if (trackListView.firstVisiblePosition > 0 && (currentListAdapter()?.count ?: 0) > 0) {
                    focusNearestVisibleListCell(fromBottom = false)
                } else if (!focusSearchBar() && !focusChipRow(chipsContainer) && !focusChipRow(cardsContainer)) {
                    focusFirstContentItemOrDock()
                }
                return true
            }
            if (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT) {
                val loc = IntArray(2)
                val sorted = headerWrap.collectFocusables().sortedBy { v -> v.getLocationOnScreen(loc); loc[0] }
                moveFocusInGroup(sorted, focused, code == KeyEvent.KEYCODE_DPAD_RIGHT)
                return true
            }
            return super.dispatchKeyEvent(event)
        }

        if (isDescendantOf(focused, dockWrap)) {
            val unified = dockMainRow.orientation == LinearLayout.HORIZONTAL
            if (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT) {
                val group = if (unified) collectDockUnifiedItems()
                    else if (isDescendantOf(focused, bottomNav)) bottomNav.collectFocusables()
                    else miniBar.collectFocusables()
                moveFocusInGroup(group, focused, code == KeyEvent.KEYCODE_DPAD_RIGHT)
                return true
            }
            if (unified) {
                if (code == KeyEvent.KEYCODE_DPAD_DOWN) return true
                if (code == KeyEvent.KEYCODE_DPAD_UP) { focusContentFromDock(); return true }
            } else {
                val inNav = isDescendantOf(focused, bottomNav)
                if (inNav) {
                    if (code == KeyEvent.KEYCODE_DPAD_DOWN) return true
                    if (code == KeyEvent.KEYCODE_DPAD_UP) {
                        if (miniBar.visibility == View.VISIBLE && miniInfoBox.requestFocus()) return true
                        focusContentFromDock()
                        return true
                    }
                } else {
                    if (code == KeyEvent.KEYCODE_DPAD_DOWN) { focusActiveTabButton(); return true }
                    if (code == KeyEvent.KEYCODE_DPAD_UP) { focusContentFromDock(); return true }
                }
            }
        }

        return super.dispatchKeyEvent(event)
    }

    private fun isDescendantOf(view: View, ancestor: View): Boolean {
        if (view === ancestor) return true
        var p: android.view.ViewParent? = view.parent
        while (p != null) {
            if (p === ancestor) return true
            p = p.parent
        }
        return false
    }

    private fun isInBottomNav(): Boolean {
        val f = rootLayout.findFocus() ?: return false
        return isDescendantOf(f, bottomNav)
    }

    private fun collectDockUnifiedItems(): List<View> = bottomNav.collectFocusables() +
        if (miniBar.visibility == View.VISIBLE) miniBar.collectFocusables() else emptyList()

    private fun focusActiveTabButton(): Boolean = (tabButtons[activeTab]?.container?.takeIf { it.isShown && it.isFocusable }
        ?: bottomNav.collectFocusables().firstOrNull())?.requestFocus() == true

    private fun focusTopBar(): Boolean = headerWrap.collectFocusables().firstOrNull()?.requestFocus() == true

    private fun moveFocusInGroup(items: List<View>, focused: View, forward: Boolean) {
        val idx = items.indexOfFirst { isDescendantOf(focused, it) }
        if (idx >= 0) {
            val next = idx + (if (forward) 1 else -1)
            if (next in items.indices) items[next].requestFocus()
        }
    }

    private fun ensureHeaderFullyVisible(after: () -> Unit) {
        val needScroll = trackListView.firstVisiblePosition > 0 ||
            (trackListView.childCount > 0 && trackListView.getChildAt(0).top < trackListView.paddingTop)
        if (needScroll) trackListView.setSelectionFromTop(0, 0)
        trackListView.post {
            if (!isUiAlive()) return@post
            after()
            trackListView.post {
                if (!isUiAlive() || trackListView.firstVisiblePosition != 0 || trackListView.childCount == 0) return@post
                val dy = trackListView.getChildAt(0).top - trackListView.paddingTop
                if (dy < 0) trackListView.scrollListBy(dy)
            }
        }
    }

    private fun focusSearchBar(): Boolean {
        if (searchBarBox.visibility != View.VISIBLE) return false
        val target = searchEt.takeIf { it.isShown && it.isFocusable }
            ?: searchBarBox.collectFocusables().firstOrNull() ?: return false
        ensureHeaderFullyVisible { target.requestFocus() }
        return true
    }

    private fun focusChipRow(container: LinearLayout): Boolean {
        val scroll = container.parent as? View ?: return false
        if (scroll.visibility != View.VISIBLE || container.childCount == 0) return false
        val items = container.collectFocusables()
        if (items.isEmpty()) return false
        val active = items.firstOrNull { it.isSelected || (it as? TextView)?.typeface?.isBold == true } ?: items.first()
        ensureHeaderFullyVisible { active.requestFocus() }
        return true
    }

    private fun focusHeaderFromListTop() {
        ensureHeaderFullyVisible {
            if (!focusChipRow(cardsContainer) && !focusChipRow(chipsContainer) && !focusSearchBar()) {
                focusTopBar()
            }
        }
    }

    private fun focusFirstContentItemOrDock(): Boolean {
        val rowCount = currentListAdapter()?.count ?: 0
        if (rowCount > 0) {
            focusListCell(0, 0, movingDown = true)
            return true
        }
        if (emptyHintBox.visibility == View.VISIBLE && emptyActionBtn.visibility == View.VISIBLE && emptyActionBtn.requestFocus()) {
            return true
        }
        return focusActiveTabButton()
    }

    private fun focusContentFromDock() {
        if (loadMoreFooterWrap.visibility == View.VISIBLE && loadMoreFooterBtn.isShown && loadMoreFooterBtn.requestFocus()) {
            return
        }
        val rowCount = currentListAdapter()?.count ?: 0
        if (rowCount > 0) {
            focusNearestVisibleListCell(fromBottom = true)
            return
        }
        if (emptyHintBox.visibility == View.VISIBLE && emptyActionBtn.visibility == View.VISIBLE && emptyActionBtn.requestFocus()) {
            return
        }
        if (!focusChipRow(cardsContainer) && !focusChipRow(chipsContainer) && !focusSearchBar()) {
            focusTopBar()
        }
    }

    private fun findVisibleCellView(rowPos: Int, colIdx: Int, fallback: Boolean = true): View? {
        val listPos = rowPos + trackListView.headerViewsCount
        val childIdx = listPos - trackListView.firstVisiblePosition
        if (childIdx !in 0 until trackListView.childCount) return null
        val rowView = trackListView.getChildAt(childIdx) ?: return null
        val cols = activeListCols().coerceAtLeast(1)
        if (cols == 1) return rowView.takeIf { it.visibility == View.VISIBLE && it.isFocusable }
        val vg = rowView as? ViewGroup ?: return null
        val direct = vg.getChildAt(colIdx)?.takeIf { it.visibility == View.VISIBLE && it.isFocusable }
        if (direct != null || !fallback) return direct
        for (c in (vg.childCount - 1) downTo 0) {
            vg.getChildAt(c)?.takeIf { it.visibility == View.VISIBLE && it.isFocusable }?.let { return it }
        }
        return null
    }

    private fun focusListCell(targetRow: Int, targetCol: Int, movingDown: Boolean = true) {
        val rowCount = currentListAdapter()?.count ?: 0
        if (rowCount <= 0) return
        val row = targetRow.coerceIn(0, rowCount - 1)
        val cols = activeListCols().coerceAtLeast(1)
        val col = targetCol.coerceIn(0, cols - 1)
        val listPos = row + trackListView.headerViewsCount
        val safeTop = trackListView.paddingTop
        val safeBottom = (trackListView.height - trackListView.paddingBottom).coerceAtLeast(safeTop + dp(64))
        val childIdx = listPos - trackListView.firstVisiblePosition
        val rowView = if (childIdx in 0 until trackListView.childCount) trackListView.getChildAt(childIdx) else null
        val cell = findVisibleCellView(row, col)
        if (rowView != null && cell != null && rowView.top >= safeTop && rowView.bottom <= safeBottom) {
            cell.requestFocus()
            return
        }
        val estRowH = rowView?.height?.takeIf { it > 0 } ?: dp(68)
        val targetY = if (movingDown) (safeBottom - estRowH - dp(8)).coerceAtLeast(safeTop) else (safeTop + dp(6))
        trackListView.setSelectionFromTop(listPos, targetY)
        trackListView.post {
            if (!isUiAlive()) return@post
            findVisibleCellView(row, col)?.requestFocus()
        }
    }

    private fun focusNearestVisibleListCell(fromBottom: Boolean) {
        val rowCount = currentListAdapter()?.count ?: 0
        if (rowCount <= 0) return
        val safeTop = trackListView.paddingTop
        val safeBottom = (trackListView.height - trackListView.paddingBottom).coerceAtLeast(safeTop + dp(64))
        val headerCount = trackListView.headerViewsCount
        val range = if (fromBottom) (trackListView.childCount - 1) downTo 0 else 0 until trackListView.childCount
        for (i in range) {
            val listPos = trackListView.firstVisiblePosition + i
            val dataRow = listPos - headerCount
            if (dataRow !in 0 until rowCount) continue
            val v = trackListView.getChildAt(i) ?: continue
            if (v.bottom > safeTop + dp(8) && v.top < safeBottom - dp(8)) {
                focusListCell(dataRow, 0, movingDown = !fromBottom)
                return
            }
        }
        focusListCell(if (fromBottom) rowCount - 1 else 0, 0, movingDown = !fromBottom)
    }

    private var preservingBarFocus = false

    private fun preserveBarFocus(rebuild: () -> Unit) {
        if (preservingBarFocus) { rebuild(); return }
        val host: ViewGroup? = when {
            chipsContainer.hasFocus() -> chipsContainer
            cardsContainer.hasFocus() -> cardsContainer
            searchLeftSlot.hasFocus() -> searchLeftSlot
            else -> null
        }
        if (host == null) { rebuild(); return }
        preservingBarFocus = true
        try {
            preserveFocusInContainer(host, rebuild)
        } finally {
            preservingBarFocus = false
        }
    }

    private fun preserveFocusInContainer(container: ViewGroup, rebuild: () -> Unit) {
        val hadFocus = container.hasFocus()
        var savedKey: String? = null
        var savedIdx = -1
        if (hadFocus) {
            val cur = container.findFocus()
            if (cur != null) {
                savedKey = cur.focusKey()
                savedIdx = container.collectFocusables().indexOf(cur)
            }
        }
        rebuild()
        if (hadFocus && (!rootLayout.isInTouchMode || isTv)) {
            val items = container.collectFocusables()
            if (items.isNotEmpty()) {
                val target = savedKey?.let { k -> items.firstOrNull { it.focusKey() == k } }
                    ?: items[savedIdx.coerceIn(0, items.lastIndex)]
                target.requestFocus()
            }
        }
    }

    private fun notifyAdapterPreservingFocus(adapter: BaseAdapter) {
        val focused = rootLayout.findFocus()
        val wasCell = focused != null && focused.getTag(R_GRID_IDX_TAG) != null && isDescendantOf(focused, trackListView)
        val savedRow = focused?.getTag(R_GRID_ROW_TAG) as? Int ?: 0
        val savedCol = focused?.getTag(R_GRID_COL_TAG) as? Int ?: 0
        adapter.notifyDataSetChanged()
        if (wasCell && (!rootLayout.isInTouchMode || isTv)) {
            trackListView.post {
                if (!isUiAlive()) return@post
                if (rootLayout.findFocus() == null) {
                    val count = currentListAdapter()?.count ?: 0
                    if (count > 0) focusListCell(savedRow.coerceAtMost(count - 1), savedCol)
                }
            }
        }
    }

    private fun requestNotificationPermOnce() {
        if (askedNotifPerm || Build.VERSION.SDK_INT < 33) return
        askedNotifPerm = true
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQ_PERM_NOTIF)
        }
    }

    private fun requestAudioPermOnce() {
        if (askedAudioPerm || Build.VERSION.SDK_INT < 23) return
        askedAudioPerm = true
        val perm = if (Build.VERSION.SDK_INT >= 33) android.Manifest.permission.READ_MEDIA_AUDIO else android.Manifest.permission.READ_EXTERNAL_STORAGE
        if (checkSelfPermission(perm) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(perm), REQ_PERM_AUDIO)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (requestCode == REQ_PERM_AUDIO && connected) {
            if (granted) rescanLocalLibrary(silent = true)
            else {
                localScanning = false
                syncLocalScanBar(false)
                if (activeTab == "library") renderLibraryTab()
            }
        }
        if (requestCode == REQ_PERM_AUDIO && pendingMusicDirPick) {
            pendingMusicDirPick = false
            if (granted) launchMusicDirPicker() else openMusicDirPickerFallback()
        }
    }

    /** 权限被拒时退化为手输路径，保证入口始终可用。 */
    private fun openMusicDirPickerFallback() {
        showInputDialog(tr("选择目录", "Choose Folder"), message = tr("输入本机音乐目录路径", "Enter local music folder path"), hint = "/storage/emulated/0/Music", initial = MuzikoConfig.getMusicDir(this), singleLine = true) { applyMusicDir(it) }
    }

    override fun onDestroy() {
        if (::miniPlayBtn.isInitialized) syncBreathing(miniPlayBtn, false)
        localScanAnim?.cancel()
        localScanAnim = null
        sweepPending = null
        localScanPollRunnable = null
        slowLoadRunnable = null
        main.removeCallbacksAndMessages(null)
        invalidateAllRequests()
        io.shutdownNow()
        userStore.removeListener(userStoreListener)
        if (serviceBound) {
            playerService?.engine?.removeListener(engineListener)
            unbindService(serviceConn)
            serviceBound = false
        }
        syncBackCallback(unregister = true)
        activeDropdown?.dismiss()
        aboutDialog?.dismissImmediate()
        vipSubDialog?.dismissImmediate()
        vipDialog?.dismissImmediate()
        nowPlayingDialog?.dismissImmediate()
        super.onDestroy()
    }

    private fun isUiAlive(): Boolean = !isFinishing && !isDestroyed

    private fun beginOnlineRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("online", mode, query, source, targetId, ++onlineReqRev)
        activeOnlineReq = req
        return req
    }

    private fun isOnlineRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeOnlineReq == req

    private fun invalidateOnlineRequests() {
        onlineReqRev++
        activeOnlineReq = null
        boardLoading = false
        boardLoadingMore = false
    }

    private fun beginLocalRequest(mode: String, query: String, dir: String): RequestIdentity {
        val req = RequestIdentity("library", mode, query, dir, "", ++localReqRev)
        activeLocalReq = req
        return req
    }

    private fun isLocalRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeLocalReq == req

    private fun beginPodcastRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("podcast", mode, query, source, targetId, ++podcastReqRev)
        activePodcastReq = req
        return req
    }

    private fun isPodcastRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activePodcastReq == req

    private fun invalidatePodcastRequests() {
        podcastReqRev++
        activePodcastReq = null
        podcastLoading = false
    }

    private fun beginRadioRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("radio", mode, query, source, targetId, ++radioReqRev)
        activeRadioReq = req
        return req
    }

    private fun isRadioRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeRadioReq == req

    private fun invalidateRadioRequests() {
        radioReqRev++
        activeRadioReq = null
        radioLoading = false
    }

    private fun invalidateAllRequests() {
        invalidateOnlineRequests()
        localReqRev++
        activeLocalReq = null
        localLoadingMore = false
        invalidatePodcastRequests()
        invalidateRadioRequests()
    }

    private fun refreshPersonalStateFromStore() {
        favorites = userStore.getFavorites()

        history = userStore.getHistory()
        playlists = userStore.getPlaylists()
        progressMap = userStore.getAllProgressSec()
        playedKeys = userStore.getPlayedKeys()
        if (activeTab == "mine") {
            renderMineTab()
        } else {
            trackAdapter.notifyDataSetChanged()
        }
        updateMiniPlayer()
        nowPlayingDialog?.takeIf { it.isShowing }?.refresh()
    }

    private fun applyImportedState(keepTab: Boolean = false) {
        currentThemePref = MuzikoTheme.loadPref(this)
        currentTheme = MuzikoTheme.resolve(this, currentThemePref)
        if (!keepTab) activeTab = userStore.getTab()
        mineMode = userStore.getMineTab()
        selectedSource = userStore.getOnlineSource()
        podcastSourceMode = userStore.getPodcastSource()
        radioSourceMode = userStore.getRadioSource()
        podcastCountry = userStore.getPodcastCountry()
        radioCountry = userStore.getRadioCountry()
        loadedTabs.clear()
        refreshPersonalStateFromStore()
        applyTheme()
        ensureTabLoaded(activeTab)
        playerService?.engine?.reloadFromStore()
        nowPlayingDialog?.takeIf { it.isShowing }?.refreshTheme()
        cloudPlaylists.clear(); refreshVipsAsync()
    }

    private fun bootstrapCoreAndConnect() {
        runIo {
            try {
                EmbeddedCore.open(this, EmbeddedCore.musicDir(this))
                main.post { connectAndLoad() }
            } catch (e: Throwable) {
                main.post { toast(tr("音频服务启动失败：${e.message}", "Core start failed: ${e.message}"), isError = true) }
            }
        }
    }

    private fun applyRemoteServer(url: String, onDone: ((String?) -> Unit)? = null) {
        val trimmed = url.trim()
        fun norm(s: String): String {
            val t = s.trim().trimEnd('/')
            return if (t.isEmpty()) "" else (if (t.contains("://")) t else "http://$t").lowercase()
        }
        val cur = if (features.isRemote) norm(features.remoteUrl) else ""
        if (norm(trimmed) == cur) { onDone?.invoke(null); return }
        beginBootConnect()
        runIo {
            try {
                client.setRemote(trimmed)
                main.post {
                    rawLocalTracks.clear(); localTracks.clear(); localDirs = emptyList(); localDirCounts = emptyMap(); localTotal = 0; selectedLocalDir = ""
                    boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); onlineSearchMode = false; boardError = null
                    podcastFeeds = emptyList(); podcastListFeeds = emptyList(); podcastSearchResults = emptyList(); loadingPodcastUrl = null; podcastSearchMode = false; podcastError = null
                    radios = emptyList(); radioPublicStations = emptyList(); radioSearchMode = false; radioSearchResults = emptyList(); vips = emptyList()
                    connectAndLoad()
                    toast(if (trimmed.isNotEmpty()) tr("已连接远程服务", "Connected to remote server") else tr("已切回内置核心", "Switched to built-in core"))
                    onDone?.invoke(null)
                }
            } catch (e: Throwable) {
                main.post {
                    endBootConnect()
                    onDone?.invoke(e.message ?: tr("连接失败", "Connection failed"))
                }
            }
        }
    }

    private fun showRemoteServerDialog() {
        showInputDialog(
            title = tr("切换核心服务", "Switch Core Service"),
            message = tr("输入远程服务地址；留空切回内置核心", "Enter remote server URL; leave blank for built-in core"),
            hint = "[http://]host:port[/token]",
            initial = features.remoteUrl,
            confirmText = tr("连接远程", "Connect Remote"),
            confirmTextForInput = { raw ->
                if (raw.trim().isEmpty()) tr("使用内置", "Use Built-in") else tr("连接远程", "Connect Remote")
            },
            singleLine = true,
            allowEmpty = true,
            onAsyncSubmit = { input, done ->
                applyRemoteServer(input) { err -> done(err) }
            }
        )
    }

    private fun isTabEnabled(tab: String, feat: ServerFeatures): Boolean = when (tab) {
        "online" -> feat.online && feat.onlineSources.isNotEmpty()
        "library" -> true
        "podcast" -> feat.podcast
        "radio" -> feat.radio
        else -> true
    }

    private fun orderedTabs(feat: ServerFeatures): List<String> {
        val out = ArrayList<String>(5)
        out.add("library")
        for (src in feat.sources) {
            if ((src == "online" || src == "radio" || src == "podcast") && isTabEnabled(src, feat) && !out.contains(src)) {
                out.add(src)
            }
        }
        out.add("mine")
        return out
    }

    private fun applyFeatureVisibility() {
        val visible = orderedTabs(features)
        bottomNav.removeAllViews()
        visible.forEachIndexed { idx, k ->
            val holder = tabButtons[k] ?: return@forEachIndexed
            holder.container.visibility = View.VISIBLE
            val lp = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
                if (idx > 0) leftMargin = dp(4)
            }
            bottomNav.addView(holder.container, lp)
        }
        if (!visible.contains(activeTab)) {
            val fallback = visible.firstOrNull() ?: "library"
            activeTab = fallback
            userStore.setTab(fallback)
            updateTabStyles()
        }
        syncDockLayout()
    }

    private fun applySourcesReload(feat: ServerFeatures, fetchedVips: List<VIPStatus>): Boolean {
        val prev = features
        setSearchTextSilently("")
        localQueryText = ""
        features = feat
        vips = fetchedVips
        boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); boardHasMore = false; onlineSearchMode = false; boardError = null
        podcastFeeds = emptyList(); podcastBoards = emptyList(); podcastListFeeds = emptyList(); activePodcastBoardId = ""; podcastSearchMode = false; podcastSearchResults = emptyList(); loadingPodcastUrl = null; podcastError = null
        radios = emptyList(); radioBoards = emptyList(); radioPublicStations = emptyList(); activeRadioBoardId = "hot"; radioCountries = emptyList(); radioSearchMode = false; radioSearchResults = emptyList()
        loadedTabs.remove("online"); loadedTabs.remove("podcast"); loadedTabs.remove("radio")
        if (feat.onlineSources.size <= 1) {
            selectedSource = feat.onlineSources.firstOrNull().orEmpty()
        } else if (selectedSource.isNotEmpty() && !feat.onlineSources.contains(selectedSource)) {
            selectedSource = ""
            userStore.setOnlineSource("")
        }
        if (feat.podcastSources.isNotEmpty() && !feat.podcastSources.contains(podcastSourceMode)) {
            podcastSourceMode = feat.podcastSources.first()
            userStore.setPodcastSource(podcastSourceMode)
        }
        if (feat.radioSources.isNotEmpty() && !feat.radioSources.contains(radioSourceMode)) {
            radioSourceMode = feat.radioSources.first()
            userStore.setRadioSource(radioSourceMode)
        }
        applyFeatureVisibility()
        toast(tr("音源配置已更新", "Sources updated"))
        var switched = false
        for (tab in feat.sources) {
            val id = when (tab) {
                "online" -> feat.onlineSources.firstOrNull { it !in prev.onlineSources }
                "podcast" -> feat.podcastSources.firstOrNull { it !in prev.podcastSources }
                "radio" -> feat.radioSources.firstOrNull { it !in prev.radioSources }
                else -> null
            } ?: continue
            when (tab) {
                "online" -> { selectedSource = id; userStore.setOnlineSource(id) }
                "podcast" -> { podcastSourceMode = id; userStore.setPodcastSource(id) }
                "radio" -> { radioSourceMode = id; userStore.setRadioSource(id) }
            }
            if (activeTab == tab) ensureTabLoaded(tab, force = true) else switchTab(tab)
            switched = true; break
        }
        if (!switched && activeTab != "library") ensureTabLoaded(activeTab, force = true)
        return switched
    }

    private fun beginBootConnect() { syncSweepBar(true) }
    private fun endBootConnect() { syncSweepBar(false) }

    private fun connectAndLoad() {
        val gen = ++bootGen
        loadedTabs.clear()
        beginBootConnect()
        runIo {
            try {
                val feat = client.fetchFeatures()
                main.post {
                    if (gen != bootGen) return@post
                    endBootConnect()
                    features = feat
                    if (feat.remoteError.isNotEmpty()) {
                        connected = false
                        applyFeatureVisibility()
                        updateHeaderActions()
                        refreshPersonalStateFromStore()
                        renderActiveTab()
                        if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
                        return@post
                    }
                    localScanning = feat.libraryScanning
                    if (localScanning) syncLocalScanBar(true)
                    connected = true
                    if (feat.onlineSources.size <= 1) {
                        selectedSource = feat.onlineSources.firstOrNull() ?: ""
                    } else if (selectedSource.isNotEmpty() && !feat.onlineSources.contains(selectedSource)) {
                        selectedSource = ""
                    }
                    if (feat.podcastSources.isNotEmpty() && !feat.podcastSources.contains(podcastSourceMode)) {
                        podcastSourceMode = feat.podcastSources.first()
                        userStore.setPodcastSource(podcastSourceMode)
                    }
                    if (feat.radioSources.isNotEmpty() && !feat.radioSources.contains(radioSourceMode)) {
                        radioSourceMode = feat.radioSources.first()
                        userStore.setRadioSource(radioSourceMode)
                    }
                    applyFeatureVisibility()
                    updateHeaderActions()
                    refreshPersonalStateFromStore()
                    refreshVipsAsync()
                    ensureTabLoaded(activeTab, force = true)
                    if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
                    if (pendingIncomingAudioUris.isNotEmpty()) {
                        val uris = pendingIncomingAudioUris
                        pendingIncomingAudioUris = emptyList()
                        importAudioUris(uris)
                    }
                }
            } catch (e: Throwable) {
                main.post {
                    if (gen != bootGen) return@post
                    endBootConnect()
                    connected = false
                    toast(tr("音频服务连接异常：${e.message}", "Core connection error: ${e.message}"), isError = true)
                }
            }
        }
    }

    private fun ensureTabLoaded(tab: String, force: Boolean = false) {
        if (!connected && tab != "mine") {
            renderActiveTab()
            return
        }
        if (!force && loadedTabs.contains(tab) && !(tab == "library" && downloadRunning)) {
            renderActiveTab()
            return
        }
        when (tab) {
            "online" -> {
                val req = beginOnlineRequest("board_init", "", selectedSource, activeBoardId)
                boardLoading = true
                boardLoadingMore = false
                boardError = null
                if (activeTab == "online") renderActiveTab()
                runIo {
                    try {
                        val boot = client.fetchBoardsWithFirst(includeFirst = req.targetId.isEmpty(), limit = BOARD_PAGE_SIZE)
                        val b = boot.boards
                        val visible = if (req.source.isEmpty()) b else b.filter { it.source == req.source }
                        val target = visible.firstOrNull { it.id == req.targetId } ?: visible.firstOrNull() ?: b.firstOrNull()
                        val res = when {
                            target == null -> BoardTracksPage(emptyList(), false)
                            boot.firstBoardId == target.id -> BoardTracksPage(boot.tracks, boot.hasMore)
                            else -> client.fetchBoardTracksPage(target.id, BOARD_PAGE_SIZE, 0)
                        }
                        val rawTracks = res.tracks
                        main.post {
                            if (!isOnlineRequestActive(req)) return@post
                            boards = b
                            boardLoading = false
                            boardError = null
                            if (target != null) activeBoardId = target.id
                            if (!onlineSearchMode) {
                                activeOnlineReq = req.copy(mode = "board", targetId = activeBoardId)
                                onlineTracks = rawTracks.distinctBy { it.key }
                                boardRawOffset = rawTracks.size
                                boardHasMore = res.hasMore && boardRawOffset < 500
                            }
                            loadedTabs.add("online")
                            if (activeTab == "online") renderActiveTab()
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isOnlineRequestActive(req)) return@post
                            boardLoading = false
                            boardError = e.message ?: tr("网络请求失败", "Network request failed")
                            if (activeTab == "online") renderActiveTab()
                        }
                    }
                }
            }
            "library" -> {
                if (!features.isRemote) requestAudioPermOnce()
                loadLocalPage(reset = true)
                if (activeTab == "library") renderActiveTab()
            }
            "podcast" -> {
                val req = beginPodcastRequest("init", "", podcastSourceMode, activePodcastBoardId)
                podcastLoading = true
                if (activeTab == "podcast") renderActiveTab()
                runIo {
                    try {
                        val feeds = client.fetchPodcastFeeds()
                        main.post {
                            if (!isPodcastRequestActive(req)) return@post
                            podcastFeeds = feeds
                            podcastLoading = false

                            podcastSearchMode = false
                            loadedTabs.add("podcast")
                            if (features.feedIsRemote("podcast", podcastSourceMode) && (force || podcastListFeeds.isEmpty())) {
                                loadPodcastBoard(activePodcastBoardId)
                            } else if (activeTab == "podcast") {
                                renderActiveTab()
                            }
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isPodcastRequestActive(req)) return@post
                            podcastLoading = false
                            podcastError = e.message ?: tr("网络请求失败", "Network request failed")
                            if (activeTab == "podcast") renderActiveTab()
                        }
                    }
                }
            }
            "radio" -> {
                val req = beginRadioRequest("init", "", radioSourceMode, activeRadioBoardId)
                radioLoading = true
                radioError = null
                if (activeTab == "radio") renderActiveTab()
                runIo {
                    try {
                        val list = client.fetchRadios()
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
                            radioLoading = false
                            radios = list
                            loadedTabs.add("radio")
                            if (features.feedIsRemote("radio", radioSourceMode) && (force || radioPublicStations.isEmpty())) {
                                val regionId = features.feedRegionId("radio")
                                loadRadioBoard(if (regionId.isNotEmpty() && radioSourceMode == regionId) activeRadioBoardId else "")
                            } else if (activeTab == "radio") {
                                renderActiveTab()
                            }
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
                            radioLoading = false
                            radioError = e.message ?: tr("网络请求失败", "Network request failed")
                            if (activeTab == "radio") renderActiveTab()
                        }
                    }
                }
            }
            "mine" -> {
                loadedTabs.add("mine")
                renderActiveTab()
            }
        }
    }

    private fun buildMainLayout(): View {
        rootLayout = FrameLayout(this).apply {
            fitsSystemWindows = true
            isFocusable = false
            isFocusableInTouchMode = false
        }
        val listHeaderBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }

        // 顶栏：左侧品牌（播客单集页切换为返回+频道名）+ 右侧动态操作按钮
        headerWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        headerBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(4), dp(2), dp(6))
            setOnClickListener { hideKeyboard() }
            isFocusable = false
            isFocusableInTouchMode = false
        }
        brandBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(4), dp(10), dp(4))
            isFocusable = true
            contentDescription = tr("众乐乐 设置与关于", "Muziko Settings & About")
            setOnClickListener { showAboutDialog() }
        }
        logoBadge = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER
            elevation = dp(2).toFloat()
        }
        brandBox.addView(logoBadge, LinearLayout.LayoutParams(dp(40), dp(40)).apply { rightMargin = dp(10) })
        headerTitleTv = TextView(this).apply {
            text = tr("众乐乐", "Muziko")
            textSize = 18.5f
            setTypeface(null, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        brandBox.addView(headerTitleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        headerSubTv = TextView(this).apply {
            text = tr("独乐乐 · 不如众乐乐", "One World · One Rhythm")
            textSize = 12f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val headerLeftWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(brandBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(headerSubTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(10) })
        }
        headerBar.addView(headerLeftWrap, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })

        headerActionsBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        headerBar.addView(headerActionsBox)
        headerWrap.addView(headerBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        listHeaderBox.addView(headerWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        // 搜索栏（左侧支持自适应源/目录胶囊，三段统一高度 44dp）
        val searchBarH = dp(44)
        searchBarBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(4), dp(2), dp(8))
            addOnLayoutChangeListener { _, left, _, right, _, _, _, _, _ ->
                val w = right - left
                if (w > 0 && w != lastSearchBarW) {
                    lastSearchBarW = w
                    if (activeTab == "online" || activeTab == "podcast" || activeTab == "radio") post { if (isUiAlive()) renderActiveTab() }
                }
            }
        }
        searchLeftSlot = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
        }
        searchFieldBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        searchHintIconView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER
            isClickable = false
            isFocusable = false
        }
        searchClearBtn = TextView(this).apply {
            text = "×"
            textSize = 15f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
            isFocusable = true
            visibility = View.GONE
            setOnClickListener { clearCurrentSearch(collapse = false) }
        }
        searchEt = EditText(this).apply {
            textSize = 14.5f
            setSingleLine(true)
            gravity = Gravity.CENTER_VERTICAL
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            background = null
            setPadding(dp(14), 0, dp(6), 0)
            setOnFocusChangeListener { _, hasFocus ->
                syncSearchFieldBorder(hasFocus)
                if (hasFocus) post { if (isUiAlive() && hasFocus()) showSearchHistoryDropdown() }
                else if (activeDropdown?.isFocusable != true) activeDropdown?.dismiss()
            }
            setOnClickListener {
                if (text.toString().isEmpty()) {
                    showSearchHistoryDropdown(allowNonTouch = !isInTouchMode || isTv)
                }
            }
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) { performSearch(); true } else false
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    val raw = s?.toString().orEmpty()
                    if (raw.isNotEmpty()) activeDropdown?.dismiss()
                    syncSearchBarChrome()
                    if (suppressSearchWatcher) return
                    when (activeTab) {
                        "online" -> onlineQueryText = raw
                        "library" -> {
                            if (raw.isEmpty() && localQueryText.isNotEmpty()) {
                                localQueryText = ""
                                loadLocalPage(reset = true)
                            }
                        }
                        "podcast" -> podcastQueryText = raw
                        "radio" -> {
                            radioQueryText = raw
                            if (!radioSearchMode) renderRadioTab()
                        }
                        "mine" -> {
                            mineQueryText = raw
                            renderMineTab(rebuildChips = false)
                        }
                    }
                }
            })
        }
        searchActionBtn = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("搜索", "Search")
            isFocusable = true
            visibility = View.GONE
            setOnClickListener { performSearch() }
        }
        searchFieldBox.addView(searchEt, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
        searchFieldBox.addView(searchHintIconView, LinearLayout.LayoutParams(dp(16), dp(16)).apply { rightMargin = dp(14) })
        searchFieldBox.addView(searchClearBtn, LinearLayout.LayoutParams(dp(26), dp(26)).apply { rightMargin = dp(4) })
        searchFieldBox.addView(searchActionBtn, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(8) })
        searchBarBox.addView(searchLeftSlot, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, searchBarH).apply { rightMargin = dp(8) })
        searchBarBox.addView(searchFieldBox, LinearLayout.LayoutParams(0, searchBarH, 1f))
        listHeaderBox.addView(searchBarBox)

        fun makeChipBar(visible: Boolean): Pair<HorizontalScrollView, LinearLayout> {
            val container = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
            val scroll = HorizontalScrollView(this).apply {
                isHorizontalScrollBarEnabled = false; isHorizontalFadingEdgeEnabled = true
                setFadingEdgeLength(dp(24)); setPadding(dp(2), 0, dp(2), dp(8))
                if (!visible) visibility = View.GONE
                addView(container)
            }
            listHeaderBox.addView(scroll)
            return scroll to container
        }
        makeChipBar(true).let { (s, c) -> chipsScroll = s; chipsContainer = c }
        makeChipBar(false).let { (s, c) -> cardsScroll = s; cardsContainer = c }





        // 全屏滚动容器：搜索栏与胶囊随内容一起滚动，内容可渗过顶栏与底部 Dock（对齐 macOS/Web）
        listCardWrap = FrameLayout(this)
        listScanBar = View(this).apply { visibility = View.INVISIBLE }
        loadMoreFooterBtn = TextView(this).apply {
            textSize = 13.5f
            gravity = Gravity.CENTER
            minHeight = dp(38)
            isFocusable = true
            setPadding(dp(20), 0, dp(20), 0)
            setOnClickListener {
                if (activeTab == "library") loadLocalPage(reset = false)
                else if (activeTab == "online" && !onlineSearchMode) loadMoreBoard()
            }
        }
        loadMoreFooterWrap = FrameLayout(this).apply {
            setPadding(0, dp(10), 0, dp(12))
            visibility = View.GONE
            addView(loadMoreFooterBtn, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), Gravity.CENTER))
        }
        val pullIndicatorTv = TextView(this).apply {
            textSize = 12f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        trackListView = object : ListView(this) {
            private var pullStartX = 0f
            private var pullStartY = -1f
            private var pullReady = false
            private var pullDragging = false
            private var pullRejected = false
            private var pullReboundAnim: android.animation.ObjectAnimator? = null
            private val pullStartSlop = (android.view.ViewConfiguration.get(this@PlayerActivity).scaledTouchSlop * 0.6f).coerceAtLeast(dp(4).toFloat())
            private val pullThreshold = dp(64).toFloat()
            private val maxPullShift = dp(44).toFloat()

            private fun isAtTop(): Boolean = firstVisiblePosition == 0 && (childCount == 0 || getChildAt(0).top >= paddingTop - 2)

            private fun updatePullOffset(dy: Float) {
                val shift = ((dy - pullStartSlop).coerceAtLeast(0f) * 0.42f).coerceAtMost(maxPullShift)
                translationY = shift
                val nowReady = dy >= pullThreshold
                val vis = if (shift > 1f) View.VISIBLE else View.GONE
                val stateChanged = nowReady != pullReady || pullIndicatorTv.visibility != vis
                if (nowReady && !pullReady) performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                pullReady = nowReady
                if (pullIndicatorTv.visibility != vis) pullIndicatorTv.visibility = vis
                pullIndicatorTv.alpha = (shift / maxPullShift).coerceIn(0f, 1f)
                if (stateChanged && vis == View.VISIBLE) {
                    pullIndicatorTv.text = if (nowReady) tr("↑ 松开刷新", "↑ Release to refresh") else tr("↓ 下拉刷新", "↓ Pull to refresh")
                    pullIndicatorTv.setTextColor(if (nowReady) currentTheme.accent else currentTheme.text3)
                }
            }

            private fun resetPull(rebound: Boolean, reject: Boolean = false) {
                pullStartY = -1f; pullReady = false; pullDragging = false; pullRejected = reject
                pullReboundAnim?.cancel()
                if (!rebound || translationY == 0f) {
                    if (translationY != 0f) translationY = 0f
                    pullIndicatorTv.visibility = View.GONE
                    pullIndicatorTv.alpha = 0f
                } else {
                    pullReboundAnim = android.animation.ObjectAnimator.ofFloat(this, View.TRANSLATION_Y, translationY, 0f).apply {
                        duration = 180L
                        interpolator = android.view.animation.DecelerateInterpolator()
                        addUpdateListener {
                            val ratio = (translationY / maxPullShift).coerceIn(0f, 1f)
                            pullIndicatorTv.alpha = ratio
                            if (ratio <= 0.02f) pullIndicatorTv.visibility = View.GONE
                        }
                        start()
                    }
                }
            }

            override fun onDetachedFromWindow() {
                pullReboundAnim?.cancel()
                super.onDetachedFromWindow()
            }

            override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
                when (ev.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        val top = isAtTop()
                        resetPull(rebound = false, reject = !top)
                        pullStartX = ev.rawX
                        pullStartY = if (top) ev.rawY else -1f
                    }
                    MotionEvent.ACTION_POINTER_DOWN -> {
                        if (pullDragging) { resetPull(rebound = true, reject = true); return true }
                        pullRejected = true; pullStartY = -1f
                    }
                    MotionEvent.ACTION_MOVE -> {
                        if (pullDragging) { updatePullOffset(ev.rawY - pullStartY); return true }
                        if (!pullRejected && pullStartY >= 0f) {
                            val dy = ev.rawY - pullStartY
                            val dx = kotlin.math.abs(ev.rawX - pullStartX)
                            if ((dx > pullStartSlop && dx >= dy) || dy < -pullStartSlop) {
                                pullRejected = true
                            } else if (dy > pullStartSlop && dy > dx * 1.2f && isAtTop()) {
                                pullDragging = true
                                val cancelEv = MotionEvent.obtain(ev).apply { action = MotionEvent.ACTION_CANCEL }
                                super.dispatchTouchEvent(cancelEv)
                                cancelEv.recycle()
                                updatePullOffset(dy)
                                return true
                            }
                        }
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        val consumed = pullDragging
                        val fire = consumed && ev.actionMasked == MotionEvent.ACTION_UP && pullReady
                        resetPull(rebound = consumed)
                        if (fire) {
                            performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                            refreshCurrentTab()
                        }
                        if (consumed) return true
                    }
                }
                return super.dispatchTouchEvent(ev)
            }
        }.apply {
            divider = null
            dividerHeight = dp(4)
            setPadding(dp(12), dp(4), dp(12), dp(148))
            clipToPadding = false
            itemsCanFocus = true
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            addHeaderView(listHeaderBox, null, false)
            addFooterView(loadMoreFooterWrap, null, false)
            adapter = trackAdapter
            setOnItemClickListener { _, view, pos, _ ->
                if (activeListCols() > 1 || view?.isFocusable == true) return@setOnItemClickListener
                val idx = pos - headerViewsCount
                if (idx >= 0) onDataItemClick(idx)
            }
            setOnScrollListener(object : AbsListView.OnScrollListener {
                override fun onScrollStateChanged(view: AbsListView?, scrollState: Int) {
                    if (scrollState == AbsListView.OnScrollListener.SCROLL_STATE_TOUCH_SCROLL) hideKeyboard()
                }
                override fun onScroll(view: AbsListView?, firstVisibleItem: Int, visibleItemCount: Int, totalItemCount: Int) {
                    val dataTotal = (totalItemCount - headerViewsCount - footerViewsCount) * listCols
                    val dataEnd = (firstVisibleItem + visibleItemCount - headerViewsCount) * listCols
                    if (activeTab == "library" && !localLoadingMore && localRawOffset < localTotal &&
                        dataEnd >= dataTotal - 15) {
                        loadLocalPage(reset = false)
                    } else if (activeTab == "online" && !onlineSearchMode && boardHasMore && !boardLoadingMore &&
                        dataTotal > 0 && dataEnd >= dataTotal - 5) {
                        loadMoreBoard()
                    }
                }
            })
        }
        emptyHintTv = TextView(this).apply {
            textSize = 14f
            gravity = Gravity.CENTER
        }
        emptyActionBtn = TextView(this).apply {
            textSize = 13.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            minHeight = dp(36)
            isFocusable = true
            setPadding(dp(18), 0, dp(18), 0)
            visibility = View.GONE
        }
        emptyHintBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(44), dp(20), dp(44))
            visibility = View.GONE
            addView(emptyHintTv)
            addView(emptyActionBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(12) })
        }
        listCardWrap.addView(pullIndicatorTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44), Gravity.TOP))
        listCardWrap.addView(trackListView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        listCardWrap.addView(emptyHintBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        rootLayout.addView(listCardWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        // 顶部流光扫描条（固定于安全区最顶边）
        rootLayout.addView(listScanBar, FrameLayout.LayoutParams(dp(120), dp(2), Gravity.TOP))

        // 覆盖式慢加载浮条（零视觉跳动）
        slowNoticeTv = TextView(this).apply { textSize = 12.5f; text = tr("网络较慢", "Slow") }
        slowCancelBtn = TextView(this).apply {
            text = tr("取消", "Cancel"); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
            minHeight = dp(28); setPadding(dp(10), 0, dp(10), 0); isFocusable = true; setOnClickListener { cancelActiveTabLoading() }
        }
        slowNoticeOverlay = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(6), dp(8), dp(6)); elevation = dp(6).toFloat(); visibility = View.GONE
            addView(slowNoticeTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
            addView(slowCancelBtn)
        }
        rootLayout.addView(slowNoticeOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = dp(8) })
        downloadBar = buildDownloadStatusBar()
        rootLayout.addView(downloadBar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = dp(8) })
        toastTv = TextView(this).apply {
            textSize = 13f; typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER; minHeight = dp(38); setPadding(dp(18), dp(9), dp(18), dp(9)); elevation = dp(8).toFloat()
            visibility = View.GONE; setOnClickListener { if (!libPushing) toastHide.run() }
        }
        rootLayout.addView(toastTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = dp(8); leftMargin = dp(16); rightMargin = dp(16) })

        // 底部悬浮 Dock（叠加在滚动区上方）
        dockWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(10))
        }

        dockMainRow = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            clipToOutline = true
        }
        dockDivider = View(this).apply { visibility = View.GONE }
        miniBar = buildMiniPlayerBar()
        bottomNav = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), dp(6), dp(6), dp(6))
            elevation = dp(8).toFloat()
        }
        val tabs = listOf(
            Triple("library", tr("曲库", "Library"), MuzikoIcons.Kind.LIBRARY),
            Triple("online", tr("发现", "Discover"), MuzikoIcons.Kind.DISCOVER),
            Triple("podcast", tr("播客", "Podcast"), MuzikoIcons.Kind.PODCAST),
            Triple("radio", tr("电台", "Radio"), MuzikoIcons.Kind.RADIO),
            Triple("mine", tr("我的", "Mine"), MuzikoIcons.Kind.MINE)
        )
        tabs.forEachIndexed { idx, (key, label, iconKind) ->
            val iconIv = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER }
            val labelTv = TextView(this).apply {
                text = label
                textSize = 11.5f
                typeface = MUZIKO_MEDIUM_TYPEFACE
                gravity = Gravity.CENTER
                maxLines = 1
            }
            val itemBox = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                isFocusable = true
                contentDescription = label
                setPadding(dp(4), dp(4), dp(4), dp(4))
                addView(iconIv, LinearLayout.LayoutParams(dp(20), dp(20)))
                addView(labelTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(3) })
                setOnClickListener { switchTab(key) }
            }
            tabButtons[key] = TabButtonViews(itemBox, iconIv, labelTv, iconKind)
            bottomNav.addView(itemBox, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
                if (idx > 0) leftMargin = dp(4)
            })
        }
        dockMainRow.addView(miniBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(68)).apply { bottomMargin = dp(10) })
        dockMainRow.addView(bottomNav, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(68)))
        dockWrap.addView(dockMainRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        rootLayout.addView(dockWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))

        val syncListInsets = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            val topPad = dp(4)
            val botPad = (dockWrap.height + dp(6)).coerceAtLeast(dp(84))
            if (trackListView.paddingTop != topPad || trackListView.paddingBottom != botPad) {
                trackListView.setPadding(dp(12), topPad, dp(12), botPad)
            }
        }
        dockWrap.addOnLayoutChangeListener(syncListInsets)

        return rootLayout
    }

    private fun buildMiniPlayerBar(): LinearLayout {
        val wrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            clipToOutline = true
            elevation = dp(6).toFloat()
            visibility = View.VISIBLE
            isFocusable = false
            isFocusableInTouchMode = false
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
        }

        // 顶行对齐 macOS DockProgressRow：直播电台展示 LIVE 实时直播，普通曲目展示 已播/进度条/总时长
        miniTopRow = FrameLayout(this).apply {
            setPadding(dp(14), dp(4), dp(14), dp(1))
        }
        miniLiveBadge = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
        }
        miniLiveIcon = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER }
        miniLiveTv = TextView(this).apply {
            text = tr("LIVE 实时直播", "LIVE")
            textSize = 10f
            setTypeface(null, Typeface.BOLD)
            includeFontPadding = false
            maxLines = 1
        }
        miniLiveBadge.addView(miniLiveIcon, LinearLayout.LayoutParams(dp(12), dp(12)).apply { rightMargin = dp(4) })
        miniLiveBadge.addView(miniLiveTv)
        miniTopRow.addView(miniLiveBadge, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.START or Gravity.CENTER_VERTICAL))

        miniProgressRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        miniElapsedTv = TextView(this).apply {
            text = "00:00"
            textSize = 9.5f
            typeface = Typeface.MONOSPACE
            includeFontPadding = false
            maxLines = 1
        }
        miniProgress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 1000
            progress = 0
        }
        miniDurationTv = TextView(this).apply {
            text = "00:00"
            textSize = 9.5f
            typeface = Typeface.MONOSPACE
            includeFontPadding = false
            maxLines = 1
        }
        miniProgressRow.addView(miniElapsedTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
        miniProgressRow.addView(miniProgress, LinearLayout.LayoutParams(0, dp(2), 1f))
        miniProgressRow.addView(miniDurationTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        miniTopRow.addView(miniProgressRow, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_VERTICAL))
        wrap.addView(miniTopRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val openCurrentNowPlaying = {
            val track = playerService?.engine?.currentTrack
            val hasCover = !track?.pic.isNullOrBlank()
            openNowPlaying(initialPanel = if (hasCover || track?.supportsLyrics != true) 0 else 2)
        }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isFocusable = false
            isFocusableInTouchMode = false
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            setPadding(dp(12), dp(2), dp(10), dp(4))
        }
        miniInfoBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isFocusable = true
            contentDescription = tr("打开正在播放", "Open Now Playing")
            setPadding(dp(2), dp(2), dp(6), dp(2))
            setOnClickListener { openCurrentNowPlaying() }
        }
        miniCover = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            clipToOutline = true
        }
        miniInfoBox.addView(miniCover, LinearLayout.LayoutParams(dp(38), dp(38)).apply { rightMargin = dp(10) })

        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        miniTitle = TextView(this).apply {
            textSize = 14f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            includeFontPadding = false
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        miniSub = TextView(this).apply {
            textSize = 11f
            includeFontPadding = false
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        col.addView(miniTitle)
        col.addView(miniSub, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
        miniInfoBox.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        bar.addView(miniInfoBox, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(4) })

        fun dockIcon(cd: String? = null, opt: Boolean = false, onClick: (ImageView) -> Unit) = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER; isFocusable = true
            if (cd != null) contentDescription = cd
            if (opt) visibility = View.GONE
            setOnClickListener { onClick(this) }
        }
        miniFavBtn = dockIcon(tr("收藏", "Favorite")) { animatePop(it); playerService?.engine?.currentTrack?.let(::toggleFavorite) }
        miniLoopBtn = dockIcon(tr("播放模式", "Play mode"), opt = true) { playerService?.engine?.cyclePlayMode()?.let { m -> toast(m.label); updateMiniPlayer() } }
        miniPrevBtn = dockIcon(tr("上一首", "Previous"), opt = true) { playerService?.engine?.previous() }
        miniPlayBtn = dockIcon(tr("播放 / 暂停", "Play / Pause")) { triggerPlayOrFallback() }
        miniNextBtn = dockIcon(tr("下一首", "Next")) { playerService?.engine?.next(userInitiated = true) }
        miniSpeedBtn = TextView(this).apply {
            text = "1.0x"; textSize = 11f; setTypeface(null, Typeface.BOLD); gravity = Gravity.CENTER
            contentDescription = tr("播放倍速", "Playback speed")
            isFocusable = true; visibility = View.GONE
            setOnClickListener {
                val eng = playerService?.engine ?: return@setOnClickListener
                if (eng.currentTrack?.isLive == true) return@setOnClickListener
                val r = eng.cycleSpeed(); toast(tr("倍速 ${formatSpeed(r)}", "Speed ${formatSpeed(r)}")); updateMiniPlayer()
            }
        }
        miniSleepBtn = dockIcon(tr("睡眠定时", "Sleep timer"), opt = true) {
            val mins = playerService?.engine?.cycleSleepTimer() ?: return@dockIcon
            toast(if (mins == 0) tr("已关闭睡眠定时", "Sleep timer off") else tr("${mins} 分钟后自动暂停", "Pause in ${mins}m"))
            updateMiniPlayer()
        }
        miniLyricBtn = dockIcon(tr("同步歌词", "Lyrics"), opt = true) {
            if (playerService?.engine?.currentTrack?.supportsLyrics == true) openNowPlaying(initialPanel = 2)
        }
        miniQueueBtn = dockIcon(tr("播放队列", "Queue")) { openNowPlaying(initialPanel = 1) }
        bar.addView(miniFavBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniLoopBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniPrevBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniPlayBtn, LinearLayout.LayoutParams(dp(36), dp(36)).apply { rightMargin = dp(4) })
        bar.addView(miniNextBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniSpeedBtn, LinearLayout.LayoutParams(dp(42), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniSleepBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniLyricBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { rightMargin = dp(4) })
        bar.addView(miniQueueBtn, LinearLayout.LayoutParams(dp(32), dp(32)))
        wrap.addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        return wrap
    }

    private fun applyTheme() {
        val th = currentTheme
        window.applySystemBars(th.bg, th.bg, th.isDark)

        rootLayout.setBackgroundColor(th.bg)
        headerBar.setBackgroundColor(Color.TRANSPARENT)
        brandBox.background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
        logoBadge.background = cardBorderBg(th.card, th.line, dp(11))
        headerTitleTv.setTextColor(th.text)
        headerSubTv.setTextColor(th.text3)
        updateHeaderBrand()

        searchBarBox.setBackgroundColor(Color.TRANSPARENT)
        searchEt.setTextColor(th.text)
        searchEt.setHintTextColor(th.text3)
        searchEt.background = null
        syncSearchFieldBorder()
        searchHintIconView.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.SEARCH, th.text3, dp(15)))
        searchClearBtn.setTextColor(th.text3)
        searchClearBtn.background = focusableBg(Color.TRANSPARENT, dp(13), th.accent)
        searchActionBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.RETURN, th.accentFg, dp(14)))
        searchActionBtn.background = focusableBg(th.accent, dp(9), th.text)

        chipsScroll.setBackgroundColor(Color.TRANSPARENT)
        cardsScroll.setBackgroundColor(Color.TRANSPARENT)

        slowNoticeOverlay.background = cardBorderBg(th.card, th.lineStrong, dp(999))
        slowNoticeTv.setTextColor(th.text2)
        slowCancelBtn.background = focusableBorderBg(th.card, th.line, dp(999), th.accent); slowCancelBtn.setTextColor(th.text)
        downloadBar.background = cardBorderBg(th.card, th.lineStrong, dp(999))
        downloadSpin.indeterminateTintList = android.content.res.ColorStateList.valueOf(th.accent)
        downloadProgressView.setBackgroundColor(th.accent)
        downloadStatusTv.setTextColor(th.text)
        downloadCancelBtn.background = focusableBorderBg(th.card, th.line, dp(999), th.accent); downloadCancelBtn.setTextColor(th.danger)
        if (::toastTv.isInitialized) styleToast()

        listCardWrap.setBackgroundColor(Color.TRANSPARENT)
        listScanBar.background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(Color.TRANSPARENT, th.accent, Color.TRANSPARENT))
        trackListView.selector = focusableBg(Color.TRANSPARENT, dp(12), th.accent)
        emptyHintTv.setTextColor(th.text3)
        emptyActionBtn.setTextColor(th.accentFg)
        emptyActionBtn.background = focusableBg(th.accent, dp(18), th.text)
        loadMoreFooterBtn.setTextColor(th.text)
        loadMoreFooterBtn.background = focusableBg(th.card, dp(18), th.accent)

        dockWrap.setBackgroundColor(Color.TRANSPARENT)
        miniLiveIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.RADIO, th.accent, dp(11)))
        miniLiveTv.setTextColor(th.accent)
        miniElapsedTv.setTextColor(th.text3)
        miniDurationTv.setTextColor(th.text3)
        miniInfoBox.background = focusableBg(Color.TRANSPARENT, dp(12), th.accent)
        miniCover.background = roundRect(th.cardHover, dp(9))
        miniTitle.setTextColor(th.text)
        miniSub.setTextColor(th.text2)
        for (v in listOf(miniFavBtn, miniLoopBtn, miniPrevBtn, miniNextBtn, miniSpeedBtn, miniSleepBtn, miniLyricBtn, miniQueueBtn)) {
            v.background = focusableBg(Color.TRANSPARENT, dp(16), th.accent)
        }
        val miniPlayDp = 36
        miniPlayBtn.background = focusableBg(th.accent, dp(miniPlayDp / 2), th.text)
        miniPrevBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PREV, th.text2, dp(18)))
        miniNextBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.NEXT, th.text2, dp(18)))
        miniQueueBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.QUEUE, th.text2, dp(18)))
        miniProgress.progressTintList = android.content.res.ColorStateList.valueOf(th.accent)
        miniProgress.progressBackgroundTintList = android.content.res.ColorStateList.valueOf(th.line)

        syncDockLayout()
        updateTabStyles()
        updateMiniPlayer()
        renderActiveTab()
    }

    private fun alphaColor(color: Int, alpha: Float): Int =
        Color.argb((alpha * 255).toInt().coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))


    private fun shouldShowHeaderSub(): Boolean =
        resources.configuration.screenHeightDp !in 1..480 && resources.configuration.screenWidthDp >= 720

    private fun updateHeaderBrand() {
        val th = currentTheme
        logoBadge.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BRAND, th.accent, dp(26)))
        headerTitleTv.text = tr("众乐乐", "Muziko")
        headerSubTv.visibility = if (shouldShowHeaderSub()) View.VISIBLE else View.GONE
        brandBox.setOnClickListener { showAboutDialog() }
    }

    private fun syncTopStatusBars() {
        val hasToast = ::toastTv.isInitialized && toastTv.visibility == View.VISIBLE
        if (::downloadBar.isInitialized) downloadBar.visibility = if (downloadRunning && !hasToast) View.VISIBLE else View.GONE
        if (::slowNoticeOverlay.isInitialized && (hasToast || downloadRunning)) slowNoticeOverlay.visibility = View.GONE
    }

    private fun applyCompactLayoutForOrientation() {
        val compact = resources.configuration.screenHeightDp in 1..480
        headerBar.setPadding(dp(2), dp(if (compact) 4 else 12), dp(2), dp(if (compact) 2 else 8))
        val barTop = dp(if (compact) 10 else 18)
        for (v in listOf(slowNoticeOverlay, downloadBar, toastTv)) {
            (v.layoutParams as? FrameLayout.LayoutParams)?.let { lp ->
                if (lp.topMargin != barTop) { lp.topMargin = barTop; v.layoutParams = lp }
            }
        }
        updateHeaderBrand()
        searchBarBox.setPadding(dp(2), dp(if (compact) 2 else 4), dp(2), dp(if (compact) 4 else 8))
        chipsScroll.setPadding(dp(2), dp(2), dp(2), dp(if (compact) 4 else 8))
        cardsScroll.setPadding(dp(2), 0, dp(2), dp(if (compact) 4 else 8))
        val sw = resources.configuration.screenWidthDp
        val wantCols = when { sw >= 1200 -> 3; sw >= 720 -> 2; else -> 1 }
        if (wantCols != listCols) {
            listCols = wantCols
            trackListView.adapter = currentListAdapter()
        }
        syncDockLayout()
    }

    private fun syncDockLayout() {
        val th = currentTheme
        val dockCardBg = alphaColor(th.card, 0.92f)
        val screenW = resources.configuration.screenWidthDp
        val compactH = resources.configuration.screenHeightDp in 1..480
        val unified = isWideScreen() || resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val hasMini = miniBar.visibility == View.VISIBLE
        val hPad = dp(if (screenW <= 430) 12 else 16)
        dockWrap.setPadding(hPad, dp(if (compactH) 4 else 8), hPad, dp(if (compactH) 6 else 12))

        val wantOrient = if (unified) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
        val wantFirst: View = if (unified) bottomNav else miniBar
        if (dockMainRow.orientation != wantOrient || dockMainRow.getChildAt(0) !== wantFirst) {
            dockMainRow.orientation = wantOrient
            dockMainRow.removeAllViews()
            if (unified) {
                dockMainRow.addView(bottomNav)
                dockMainRow.addView(dockDivider)
                dockMainRow.addView(miniBar)
            } else {
                dockMainRow.addView(miniBar)
                dockMainRow.addView(bottomNav)
            }
        }
        val miniBtnPx = dp(if (screenW >= 430) 34 else 32)
        val miniPlayPx = dp(36)
        for (v in listOf(miniFavBtn, miniLoopBtn, miniPrevBtn, miniNextBtn, miniSleepBtn, miniLyricBtn, miniQueueBtn)) {
            val lp = v.layoutParams
            if (lp.width != miniBtnPx) { lp.width = miniBtnPx; lp.height = miniBtnPx; v.layoutParams = lp }
        }
        // 4→9 通用优先级预算（无软件音量条）：1=歌词 2=上一首 3=循环 4=倍速 5=定时
        val compactWide = screenW < 960
        val tabDp = if (compactWide) 54 else 66
        val visTabs = bottomNav.childCount.coerceAtLeast(1)
        val playerW = if (unified) (screenW - 32 - visTabs * tabDp - (visTabs - 1) * 4 - (if (compactWide) 43 else 63)) else (screenW - (if (screenW <= 430) 46 else 54))
        var leftDp = playerW - 385
        for ((v, cost) in listOf(miniLyricBtn to 38, miniPrevBtn to 38, miniLoopBtn to 38, miniSpeedBtn to 48, miniSleepBtn to 38)) {
            val ok = leftDp >= cost
            val vis = if (ok) View.VISIBLE else View.GONE
            if (v.visibility != vis) v.visibility = vis
            leftDp = if (ok) leftDp - cost else -1
        }
        val plp = miniPlayBtn.layoutParams
        if (plp.width != miniPlayPx) {
            plp.width = miniPlayPx; plp.height = miniPlayPx; miniPlayBtn.layoutParams = plp
            miniPlayBtn.background = focusableBg(th.accent, miniPlayPx / 2, th.text)
        }
        val tabBarH = dp(68)
        miniTopRow.setPadding(dp(if (unified) 6 else 14), dp(if (unified) 0 else 4), dp(if (unified) 6 else 14), dp(1))
        miniBar.getChildAt(1)?.setPadding(dp(if (unified) 4 else 12), dp(2), dp(if (unified) 2 else 10), dp(if (unified) 0 else 4))
        dockMainRow.clipToOutline = unified
        miniBar.clipToOutline = !unified
        val fixedTabW = if (unified && hasMini) dp(if (screenW < 960) 54 else 66) else 0
        if (unified) {
            val compactWide = screenW < 960
            val padX = dp(if (compactWide) 10 else 14)
            dockMainRow.background = cardBorderBg(dockCardBg, th.lineStrong, dp(22))
            dockMainRow.elevation = dp(8).toFloat()
            dockMainRow.setPadding(padX, dp(4), padX, dp(4))
            dockMainRow.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, tabBarH)
            bottomNav.background = null
            bottomNav.elevation = 0f
            bottomNav.setPadding(0, 0, 0, 0)
            bottomNav.layoutParams = LinearLayout.LayoutParams(if (hasMini) ViewGroup.LayoutParams.WRAP_CONTENT else ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            dockDivider.setBackgroundColor(th.lineStrong)
            dockDivider.visibility = if (hasMini) View.VISIBLE else View.GONE
            dockDivider.layoutParams = LinearLayout.LayoutParams(dp(1), dp(32)).apply {
                val m = dp(if (compactWide) 8 else 14)
                leftMargin = m; rightMargin = m
            }
            miniBar.background = null
            miniBar.elevation = 0f
            miniBar.gravity = Gravity.CENTER_VERTICAL
            miniBar.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f)
        } else {
            dockMainRow.background = null
            dockMainRow.elevation = 0f
            dockMainRow.setPadding(0, 0, 0, 0)
            dockMainRow.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            miniBar.background = cardBorderBg(dockCardBg, th.lineStrong, dp(22))
            miniBar.elevation = dp(8).toFloat()
            miniBar.gravity = Gravity.CENTER_VERTICAL
            miniBar.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, tabBarH).apply {
                bottomMargin = dp(10)
            }
            bottomNav.background = cardBorderBg(dockCardBg, th.lineStrong, dp(22))
            bottomNav.elevation = dp(8).toFloat()
            bottomNav.setPadding(dp(6), dp(6), dp(6), dp(6))
            bottomNav.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, tabBarH)
        }
        for (i in 0 until bottomNav.childCount) {
            bottomNav.getChildAt(i).layoutParams = LinearLayout.LayoutParams(
                fixedTabW, ViewGroup.LayoutParams.MATCH_PARENT, if (fixedTabW == 0) 1f else 0f
            ).apply { if (i > 0) leftMargin = dp(4) }
        }
    }

    private fun isWideScreen(): Boolean = resources.configuration.screenWidthDp >= 720

    private fun openHeaderMenu(anchor: View) {
        val entries = ArrayList<DropEntry>()
        val curDir = selectedLocalDir.ifEmpty { "*" }
        val isCloud = activeTab == "mine" && mineMode.startsWith("cloud:")
        val hasAllLib = activeTab == "library" && curDir == "*" && localTotal > 0
        val playable = currentTabPlayableTracks().filter { it.kind != "playlist" && it.kind != "podcast_feed" && it.kind != "radio" }
        val shufCount = if (activeTab == "podcast") displayedPodcastFeeds.size else if (activeTab == "radio") displayedTracks.size else 0
        if (playable.isNotEmpty() || hasAllLib) {
            entries.add(DropEntry(tr("播放全部", "Play"), icon = MuzikoIcons.Kind.PLAYLIST_PLAY) {
                if (playable.isEmpty() && hasAllLib) {
                    enterPlaylist(TrackItem(key = "_libdir:*", kind = "playlist", title = tr("曲库", "Library"), source = "_libdir", rid = "*", url = ""), openQueue = false)
                } else if (activeTab == "mine" && mineMode == "hist") {
                    val h0 = playable[0]
                    playTracks(if (h0.kind == "podcast") listOf(h0) else playable.filter { it.kind != "podcast" }, 0)
                } else {
                    playTracks(playable, 0)
                }
            })
        } else if (shufCount > 1) {
            entries.add(DropEntry(tr("随机播放", "Shuffle"), icon = MuzikoIcons.Kind.MODE_SHUFFLE) {
                if (activeTab == "podcast") enterPodcastChannel(displayedPodcastFeeds.random(), openQueue = false)
                else playTracks(listOf(displayedTracks.random()), 0)
            })
        }
        val dlTracks = when {
            activeTab == "online" -> displayedTracks
            activeTab == "mine" && mineMode != "radio" && mineMode != UserStore.PL_LOCAL && !isCloud ->
                if (mineMode == "podcast") userStore.getPodcastFavEpisodes() else displayedTracks
            else -> emptyList()
        }
        if (features.canWriteLibrary && dlTracks.any { it.isDownloadable }) {
            entries.add(DropEntry(tr("下载全部", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                val dir = if (activeTab == "online") {
                    val bName = if (!onlineSearchMode) boards.firstOrNull { it.id == activeBoardId }?.name.orEmpty() else ""
                    if (bName.isNotEmpty()) tr("榜单", "Charts") + "/" + bName else ""
                } else {
                    if (mineMode == "fav") tr("歌单", "Playlists") + "/" + tr("音乐收藏", "Favorites") else ""
                }
                enqueueDownloads(dlTracks, dir)
            })
        }
        if (activeTab != "mine" || isCloud) {
            entries.add(DropEntry(tr("刷新列表", "Refresh"), icon = MuzikoIcons.Kind.MODE_LIST) { refreshCurrentTab() })
        }
        if (activeTab == "mine" && mineMode == UserStore.PL_LOCAL) {
            entries.add(DropEntry(tr("新建歌单", "Create"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) { showCreatePlaylistDialog() })
        }
        if (activeTab == "library" || activeTab == "mine") {
            val curSort = userStore.getSort()
            entries.add(DropEntry(sortLabel(curSort), icon = MuzikoIcons.Kind.FILTER) {
                userStore.setSort(nextSortMode(curSort))
                activePlaylistQueueKey = null
                applyLocalSort()
                if (activeTab == "library") renderLibraryTab()
            })
        }
        if (activeTab == "mine" && mineMode == "hist" && userStore.getHistory().isNotEmpty()) {
            if (entries.isNotEmpty()) entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("清空历史", "Clear"), destructive = true, icon = MuzikoIcons.Kind.TRASH) {
                showConfirmDialog(tr("清空最近播放", "Clear History"), tr("确定清空最近播放记录？此操作不可撤销。", "Clear play history? This cannot be undone."), tr("清空", "Clear")) {
                    userStore.clearHistory(); toast(tr("已清空最近播放", "Play history cleared"))
                }
            })
        }
        val favItems = userStore.getFavorites()
        val canPushLib = activeTab == "library" && (playable.isNotEmpty() || hasAllLib) && !isPodcastDir(curDir)
        val canPushFav = activeTab == "mine" && mineMode == "fav" && syncableTracks(favItems).isNotEmpty()
        val expSrcs = if ((canPushLib || canPushFav) && !libPushing) exportablePlaylistSources() else emptyList()
        if (expSrcs.isNotEmpty()) {
            if (entries.isNotEmpty()) entries.add(DropEntry("", isDivider = true))
            expSrcs.forEach { s ->
                val sl = features.sourceShortName(s)
                entries.add(DropEntry(tr("推至$sl", "Push $sl"), icon = MuzikoIcons.Kind.EXT) {
                    if (canPushLib) pushPlaylist(s, dir = curDir) else pushPlaylist(s, name = tr("音乐收藏", "Favorites"), rawItems = favItems)
                })
            }
        }
        entries.add(DropEntry("", isDivider = true))
        if (features.sourceMeta.any { it.supportsVip }) {
            entries.add(DropEntry(tr("平台账号", "Accounts"), icon = MuzikoIcons.Kind.USER) { refreshVipsAsync(); showVipDialog() })
        }
        entries.add(DropEntry(tr("偏好设置", "Settings"), icon = MuzikoIcons.Kind.SETTINGS) { showAboutDialog() })
        showDropdownPopup(anchor, entries, alignRight = true)
    }

    private fun updateHeaderActions() {
        updateHeaderBrand()
        preserveFocusInContainer(headerActionsBox) {
            headerActionsBox.removeAllViews()
            val th = currentTheme
            val btn = ImageView(this).apply {
                scaleType = ImageView.ScaleType.CENTER
                contentDescription = tr("菜单", "Menu")
                isFocusable = true
                setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MENU, th.text2, dp(18)))
                background = focusableBg(th.subtleCircleColor(), dp(20), th.accent)
                setOnClickListener { openHeaderMenu(it) }
            }
            headerActionsBox.addView(btn, LinearLayout.LayoutParams(dp(40), dp(40)))
        }
        if (::miniPlayBtn.isInitialized) updateMiniPlayer()
    }

    private fun triggerPlayOrFallback() {
        val eng = playerService?.engine
        if (eng?.currentTrack != null) {
            eng.togglePlayPause()
            return
        }
        val list = currentTabPlayableTracks()
        if (list.isNotEmpty()) {
            playTracks(if (list[0].kind == "radio") listOf(list[0]) else list, 0)
        } else {
            firstVisiblePodcastFeed()?.let { enterPodcastChannel(it, openQueue = false) }
                ?: toast(tr("暂无可播放内容", "Nothing to play"))
        }
    }

    private fun currentTabPlayableTracks(): List<TrackItem> = when (activeTab) {
        "library" -> localTracks.filter { it.kind != "playlist" }
        "podcast" -> emptyList()
        "online" -> if (!onlineSearchMode && activeBoardIsPlaylists()) emptyList() else displayedTracks
        "mine" -> if (showingPodcastChannelList || mineMode == UserStore.PL_LOCAL || mineMode.startsWith("cloud:")) emptyList() else displayedTracks
        else -> displayedTracks
    }

    private fun firstVisiblePodcastFeed(): PodcastFeed? = when {
        activeTab == "podcast" -> displayedPodcastFeeds.firstOrNull()
        activeTab == "mine" && showingPodcastChannelList -> displayedPodcastFeeds.firstOrNull()
        else -> null
    }

    private fun pickPodcastResumeIndex(eps: List<TrackItem>): Int {
        if (eps.isEmpty()) return 0
        val idxByKey = HashMap<String, Int>(eps.size)
        eps.forEachIndexed { i, ep -> idxByKey.putIfAbsent(ep.key, i) }
        for (h in history) {
            val idx = idxByKey[h.key]
            if (idx != null && !isPodcastEpisodeFinished(eps[idx])) return idx
        }
        val firstUnplayed = eps.indexOfFirst { !isPodcastEpisodeFinished(it) }
        return if (firstUnplayed >= 0) firstUnplayed else 0
    }

    private var slowLoadRunnable: Runnable? = null

    private fun cancelActiveTabLoading() {
        slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null
        slowNoticeOverlay.visibility = View.GONE
        when (activeTab) {
            "online" -> { invalidateOnlineRequests(); renderOnlineTab() }
            "podcast" -> { invalidatePodcastRequests(); renderPodcastTab() }
            "radio" -> { invalidateRadioRequests(); renderRadioTab() }
        }
    }

    private fun syncListLoadingVisual(loading: Boolean, hasContent: Boolean, hasError: Boolean) {
        slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null
        slowNoticeOverlay.visibility = View.GONE
        val networkTab = activeTab == "online" || activeTab == "podcast" || activeTab == "radio"
        syncSweepBar(networkTab && loading && !hasError)
        trackListView.animate().alpha(if (networkTab && loading && hasContent) 0.48f else 1f).setDuration(160).start()
        if (networkTab && loading && !hasError) {
            val scheduledTab = activeTab
            slowLoadRunnable = Runnable { if (isUiAlive() && activeTab == scheduledTab && !downloadRunning && toastTv.visibility != View.VISIBLE) slowNoticeOverlay.visibility = View.VISIBLE }.also { main.postDelayed(it, 5000) }
        }
    }

    private fun resolveMineTab(): String {
        val has: (String) -> Boolean = { when (it) { "hist" -> history.isNotEmpty(); "fav" -> favorites.isNotEmpty(); "podcast" -> features.podcast && (userStore.getPodcastSubs().isNotEmpty() || userStore.getPodcastFavEpisodes().isNotEmpty()); "radio" -> features.radio && userStore.getRadioSubs().isNotEmpty(); else -> false } }
        val saved = userStore.getMineTab()
        return if (has(saved)) saved else listOf("hist", "fav", "podcast", "radio").firstOrNull(has) ?: "hist"
    }

    private fun setSearchTextSilently(text: String) {
        suppressSearchWatcher = true
        try {
            searchEt.setText(text)
            searchEt.setSelection(text.length)
            syncSearchBarChrome()
        } finally {
            suppressSearchWatcher = false
        }
    }

    private fun clearCurrentSearch(collapse: Boolean) {
        setSearchTextSilently("")
        when (activeTab) {
            "online" -> { onlineQueryText = ""; if (onlineSearchMode) performSearch() }
            "library" -> { if (localQueryText.isNotEmpty()) { localQueryText = ""; loadLocalPage(reset = true) } }
            "podcast" -> { podcastQueryText = ""; if (podcastSearchMode) performSearch() }
            "radio" -> { radioQueryText = ""; if (radioSearchMode) performSearch() else renderRadioTab() }
            "mine" -> { mineQueryText = ""; renderMineTab(rebuildChips = false) }
        }
        if (collapse) {
            searchEt.clearFocus()
            (getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(searchEt.windowToken, 0)
            syncSearchBarChrome()
        }
    }

    private fun syncSearchFieldBorder(focused: Boolean = ::searchEt.isInitialized && searchEt.hasFocus()) {
        if (!::searchFieldBox.isInitialized) return
        val th = currentTheme
        val showTvRing = focused && (isTv || !searchFieldBox.isInTouchMode)
        searchFieldBox.background = if (showTvRing) {
            android.graphics.drawable.GradientDrawable().apply {
                setColor(th.card)
                cornerRadius = dp(14).toFloat()
                setStroke(dp(if (isTv) 3 else 2), th.accent)
            }
        } else {
            cardBorderBg(th.card, th.line, dp(14))
        }
    }

    private fun syncSearchBarChrome() {
        if (!::searchEt.isInitialized) return
        val hasText = searchEt.text?.isNotEmpty() == true
        val showSubmit = hasText && activeTab != "mine"
        searchLeftSlot.visibility = if (hasSearchLeftCapsule) View.VISIBLE else View.GONE
        searchEt.visibility = View.VISIBLE
        searchHintIconView.visibility = if (hasText) View.GONE else View.VISIBLE
        searchClearBtn.visibility = if (hasText) View.VISIBLE else View.GONE
        (searchClearBtn.layoutParams as? LinearLayout.LayoutParams)?.let { lp ->
            val wantRight = dp(if (showSubmit) 4 else 10)
            if (lp.rightMargin != wantRight) { lp.rightMargin = wantRight; searchClearBtn.layoutParams = lp }
        }
        searchActionBtn.visibility = if (showSubmit) View.VISIBLE else View.GONE
    }

    private fun syncSearchInputForTab(tab: String) {
        val q = when (tab) {
            "online" -> onlineQueryText
            "library" -> localQueryText
            "podcast" -> podcastQueryText
            "radio" -> radioQueryText
            "mine" -> mineQueryText
            else -> ""
        }
        if (searchEt.text.toString() != q) setSearchTextSilently(q)
    }

    private fun syncSweepBar(on: Boolean) {
        sweepPending?.let(main::removeCallbacks); sweepPending = null
        if (on) {
            if (sweepShownAt > 0L) { sweepBarActive = true; updateScanBarVisibility(); return }
            sweepPending = Runnable { sweepPending = null; sweepShownAt = SystemClock.uptimeMillis(); sweepBarActive = true; updateScanBarVisibility() }.also { main.postDelayed(it, 2000L) }
        } else if (sweepShownAt == 0L) {
            sweepBarActive = false; updateScanBarVisibility()
        } else {
            val wait = (1000L - (SystemClock.uptimeMillis() - sweepShownAt)).coerceAtLeast(0L)
            sweepShownAt = 0L
            if (wait <= 0L) { sweepBarActive = false; updateScanBarVisibility() }
            else sweepPending = Runnable { sweepPending = null; sweepBarActive = false; updateScanBarVisibility() }.also { main.postDelayed(it, wait) }
        }
    }
    private fun syncLocalScanBar(on: Boolean) { if (activeTab == "library") syncSweepBar(on) }

    private fun updateScanBarVisibility() {
        val show = sweepBarActive
        listScanBar.visibility = if (show) View.VISIBLE else View.INVISIBLE
        if (!show) { localScanAnim?.cancel(); return }
        val anim = localScanAnim ?: ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1150L; repeatCount = ValueAnimator.INFINITE; interpolator = AccelerateDecelerateInterpolator()
            addUpdateListener {
                val cw = listCardWrap.width; if (cw <= 0) return@addUpdateListener
                val w = (cw * 0.38f).toInt().coerceAtLeast(dp(80))
                if (listScanBar.layoutParams.width != w) { listScanBar.layoutParams.width = w; listScanBar.requestLayout() }
                listScanBar.translationX = -w + (cw + w) * (it.animatedValue as Float)
            }
        }.also { localScanAnim = it }
        if (!anim.isStarted) anim.start()
    }

    private fun hideKeyboard() {
        activeDropdown?.dismiss()
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        imm?.hideSoftInputFromWindow((currentFocus ?: searchEt).windowToken, 0)
        if (searchEt.hasFocus()) {
            searchEt.clearFocus()
            rootLayout.requestFocus()
        }
    }

    private fun refreshCurrentTab() {
        when (activeTab) {
            "library" -> if (connected) {
                if (features.canWriteLibrary) rescanLocalLibrary() else loadLocalPage(reset = true)
            }
            "online" -> when {
                onlineSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                activeBoardId.isNotEmpty() -> loadBoard(activeBoardId)
                else -> ensureTabLoaded("online", force = true)
            }
            "podcast" -> when {
                podcastSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                else -> ensureTabLoaded("podcast", force = true)
            }
            "radio" -> when {
                radioSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                else -> ensureTabLoaded("radio", force = true)
            }
            "mine" -> if (mineMode.startsWith("cloud:")) {
                val src = mineMode.removePrefix("cloud:"); cloudPlaylists.remove(src); loadCloudPlaylists(src, refresh = true)
            } else {
                refreshPersonalStateFromStore(); renderMineTab()
            }
        }
    }

    private fun switchTab(tab: String) {
        hideKeyboard()
        activeDropdown?.dismiss()
        val sameTab = activeTab == tab
        if (sameTab) {
            if (trackListView.firstVisiblePosition > 20) {
                trackListView.setSelection(15)
                trackListView.post { trackListView.smoothScrollToPosition(0) }
            } else {
                trackListView.smoothScrollToPosition(0)
            }
            tabScrollPos.remove(tab)
            return
        }
        val curPos = trackListView.firstVisiblePosition
        val curTop = trackListView.getChildAt(0)?.let { it.top - trackListView.paddingTop } ?: 0
        tabScrollPos[activeTab] = curPos to curTop
        activeTab = tab
        slowLoadRunnable?.let(main::removeCallbacks); slowLoadRunnable = null; slowNoticeOverlay.visibility = View.GONE
        sweepPending?.let(main::removeCallbacks); sweepPending = null; sweepShownAt = 0L; sweepBarActive = false
        updateScanBarVisibility()
        if (tab == "library" && localScanning) syncSweepBar(true)
        if (tab == "mine") {
            val keepCustom = mineMode.startsWith("playlist:") &&
                playlists.any { it.id == mineMode.removePrefix("playlist:") }
            if (!keepCustom) mineMode = resolveMineTab()
        }
        userStore.setTab(tab)
        syncSearchInputForTab(tab)
        updateTabStyles()
        if (tab == "library") requestAudioPermOnce()
        if (tab != "mine" && !loadedTabs.contains(tab)) tabScrollPos.remove(tab)
        ensureTabLoaded(tab)
        val saved = tabScrollPos[tab]
        if (saved != null) {
            trackListView.setSelectionFromTop(saved.first, saved.second)
        } else {
            trackListView.setSelection(0)
        }
        listCardWrap.animate().cancel()
        listCardWrap.alpha = 0.35f
        listCardWrap.animate().alpha(1f).setDuration(120).start()
    }

    private fun updateTabStyles() {
        val th = currentTheme
        for ((k, holder) in tabButtons) {
            val active = k == activeTab
            val fg = if (active) th.accent else th.text3
            holder.icon.setImageDrawable(MuzikoIcons.drawable(holder.kind, fg, dp(20)))
            holder.label.setTextColor(fg)
            holder.container.background = focusableBg(if (active) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
        }
    }

    private fun renderActiveTab() = preserveBarFocus {
        slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null; slowNoticeOverlay.visibility = View.GONE
        if (!(activeTab == "library" && localScanning)) sweepBarActive = false
        trackListView.animate().cancel()
        trackListView.alpha = 1f
        searchBarBox.visibility = View.VISIBLE
        hasSearchLeftCapsule = false
        searchLeftSlot.removeAllViews()
        searchLeftSlot.visibility = View.GONE
        chipsScroll.visibility = View.VISIBLE

        when (activeTab) {
            "online" -> renderOnlineTab()
            "library" -> renderLibraryTab()
            "podcast" -> renderPodcastTab()
            "radio" -> renderRadioTab()
            "mine" -> renderMineTab()
        }
        syncSearchBarChrome()
        syncLoadMoreFooter()
        updateScanBarVisibility()
        updateHeaderActions()
        syncBackCallback()
    }

    private fun syncLoadMoreFooter() {
        if (!::loadMoreFooterWrap.isInitialized) return
        val (show, loading, label) = when {
            activeTab == "online" && !onlineSearchMode && boardHasMore && onlineTracks.isNotEmpty() ->
                Triple(true, boardLoadingMore, if (boardLoadingMore) tr("加载中...", "Loading...") else tr("加载更多", "Load more"))
            activeTab == "library" && localRawOffset < localTotal && localTracks.isNotEmpty() -> {
                val rem = (localTotal - localRawOffset).coerceAtLeast(1)
                Triple(true, localLoadingMore, if (localLoadingMore) tr("加载中...", "Loading...") else tr("加载更多（剩余 $rem 首）", "Load more ($rem left)"))
            }
            else -> Triple(false, false, "")
        }
        loadMoreFooterWrap.setPadding(0, if (show) dp(10) else 0, 0, if (show) dp(12) else 0)
        loadMoreFooterBtn.visibility = if (show) View.VISIBLE else View.GONE
        loadMoreFooterWrap.visibility = if (show) View.VISIBLE else View.GONE
        if (show) {
            loadMoreFooterBtn.text = label
            loadMoreFooterBtn.isEnabled = !loading
            loadMoreFooterBtn.alpha = if (loading) 0.38f else 1f
        }
    }

    private fun shortSourceLabel(src: String): String = features.sourceShortName(src)

    private fun renderOnlineTab() = preserveBarFocus { renderOnlineTabImpl() }
    private fun renderOnlineTabImpl() {
        ensureTrackAdapter()
        searchEt.hint = tr("歌曲、歌手或链接", "Song, artist, or link")
        chipsContainer.removeAllViews()
        chipsScroll.visibility = View.GONE
        if (features.onlineSources.size > 1) {
            val entries = listOf("" to tr("全部", "All")) + features.onlineSources.map { it to shortSourceLabel(it) }
            val collapse = shouldCollapsePlainSources(entries.map { it.second }, emptyList())
            val applyOnline: (String) -> Unit = { id ->
                selectedSource = id
                runIo { userStore.setOnlineSource(id) }
                if (onlineSearchMode) performSearch() else keepOrLoadFirstBoardForSource()
            }
            renderSearchLeftCapsule { host ->
                if (collapse) {
                    val curLabel = entries.firstOrNull { it.first == selectedSource }?.second ?: entries.first().second
                    addSourceBtn(host, curLabel, active = false, hasChevron = true) { anchor ->
                        showSelectPopupMenu(anchor, entries, selectedSource, onPick = applyOnline)
                    }
                } else {
                    for ((id, label) in entries) {
                        addSourceBtn(host, label, selectedSource == id) { applyOnline(id) }
                    }
                }
            }
        } else {
            searchLeftSlot.removeAllViews()
            searchLeftSlot.visibility = View.GONE
        }

        val visibleBoards = if (selectedSource.isEmpty()) boards else boards.filter { it.source == selectedSource }
        cardsContainer.removeAllViews()
        if (onlineSearchMode) {
            addBarChip(cardsScroll, cardsContainer, tr("搜索结果 · ${onlineTracks.size}", "Results · ${onlineTracks.size}"), true) {}
        }
        for (b in visibleBoards) {
            addBarChip(cardsScroll, cardsContainer, b.name, !onlineSearchMode && b.id == activeBoardId) { loadBoard(b.id) }
        }
        cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE

        syncListLoadingVisual(boardLoading, onlineTracks.isNotEmpty(), boardError != null && onlineTracks.isEmpty())
        displayedTracks = onlineTracks
        updateHeaderActions()
        val emptyMsg = when {
            boardLoading && activeBoardIsPlaylists() -> tr("正在加载歌单...", "Loading playlists...")
            boardLoading -> tr("正在加载曲目...", "Loading tracks...")
            activeBoardIsPlaylists() -> tr("暂无歌单，可输入关键词搜索或粘贴歌单链接", "No playlists — search or paste a playlist URL")
            else -> tr("暂无曲目，可输入歌名或歌手搜索", "No tracks — search by title or artist")
        }
        updateEmptyHint(emptyMsg)
        trackAdapter.notifyDataSetChanged()
        syncLoadMoreFooter()
    }

    private fun scheduleLocalScanPoll() {
        localScanPollRunnable?.let { main.removeCallbacks(it) }
        if (!localScanning || !isUiAlive()) return
        val r = Runnable {
            if (!localScanning || !isUiAlive()) return@Runnable
            if (activeTab == "library") {
                loadLocalPage(reset = true)
            } else {
                scheduleLocalScanPoll()
            }
        }
        localScanPollRunnable = r
        main.postDelayed(r, 800L)
    }

    private fun loadLocalPage(reset: Boolean) {
        if (!reset && (localLoadingMore || localRawOffset >= localTotal)) return
        val offset = if (reset) 0 else localRawOffset
        val dir = selectedLocalDir
        val query = localQueryText
        val req = beginLocalRequest(if (reset) "reset" else "more", query, dir)
        localLoadingMore = true
        if (!reset) syncLoadMoreFooter()
        val wantDirs = reset && (localDirs.isEmpty() || localScanning)
        runIo {
            try {
                val res = client.fetchLocalDetailed(dir = dir, query = query, offset = offset, limit = LOCAL_PAGE_SIZE, includeDirs = wantDirs)
                val reloadedVips = if (res.transfer?.health != null) runCatching { client.fetchVips() }.getOrDefault(emptyList()) else null
                main.post {
                    if (!isLocalRequestActive(req)) return@post
                    localLoadingMore = false
                    res.transfer?.let { tr ->
                        setSearchTextSilently("")
                        localQueryText = ""
                        if (!applyTransferImported(tr.kind, tr.health, tr.vips ?: reloadedVips)) loadLocalPage(reset = true)
                        return@post
                    }
                    localScanning = res.scanning
                    syncLocalScanBar(localScanning)
                    localTotal = res.total
                    if (res.dirs.isNotEmpty() || (wantDirs && !res.scanning)) localDirs = res.dirs
                    if (res.dirCounts.isNotEmpty() || (wantDirs && !res.scanning)) localDirCounts = res.dirCounts
                    if (reset && (!res.scanning || res.dirs.isNotEmpty())) {
                        localDirsLoaded = true
                        val hasDirs = localDirs.isNotEmpty()
                        if (lastHasLocalDirs != hasDirs) {
                            lastHasLocalDirs = hasDirs
                            getSharedPreferences("muziko_ui", MODE_PRIVATE).edit().putBoolean("has_local_dirs", hasDirs).apply()
                        }
                    }
                    if (reset) {
                        rawLocalTracks.clear()
                        localTracks.clear()
                        localRawOffset = 0
                    }
                    val existing = rawLocalTracks.mapTo(HashSet()) { it.key }
                    val fresh = res.tracks.filter { existing.add(it.key) }
                    rawLocalTracks.addAll(fresh)
                    localTracks.addAll(sortLocalItems(fresh))
                    // 服务端翻页偏移严格按原始返回数推进，不按去重后条数
                    localRawOffset += res.tracks.size
                    if (res.tracks.isEmpty()) localTotal = localRawOffset
                    loadedTabs.add("library")
                    if (activeTab == "library") {
                        if (reset) renderLibraryTab() else {
                            displayedTracks = localTracks.toList()
                            trackAdapter.notifyDataSetChanged()
                            syncLoadMoreFooter()
                        }
                    }
                    if (localScanning) scheduleLocalScanPoll()
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isLocalRequestActive(req)) return@post
                    localLoadingMore = false
                    localScanning = false
                    syncLocalScanBar(false)
                    syncLoadMoreFooter()
                    toast(tr("加载曲库失败：${e.message}", "Failed to load library: ${e.message}"), isError = true)
                    if (activeTab == "library") renderLibraryTab()
                }
            }
        }
    }

    private fun rescanLocalLibrary(silent: Boolean = false) {
        if (!silent) { localScanning = true; syncLocalScanBar(true); renderLibraryTab() }
        runIo {
            try {
                client.rescanLocal()
                main.post {
                    if (!isUiAlive()) return@post
                    localDirs = emptyList()
                    localDirCounts = emptyMap()
                    loadLocalPage(reset = true)
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isUiAlive()) return@post
                    localScanning = false
                    syncLocalScanBar(false)
                    toast(tr("重扫失败：${e.message}", "Rescan failed: ${e.message}"), isError = true)
                    renderLibraryTab()
                }
            }
        }
    }

    private fun renderLibraryTab() = preserveBarFocus { renderLibraryTabImpl() }
    private fun renderLibraryTabImpl() {
        cardsScroll.visibility = View.GONE
        hasSearchLeftCapsule = false
        searchLeftSlot.removeAllViews()
        searchLeftSlot.visibility = View.GONE
        searchEt.hint = tr("歌曲、歌手或音源", "Song, artist, or source")
        val allTotal = localDirCounts[""] ?: if (localTotal > 0) localTotal else localTracks.size
        chipsContainer.removeAllViews()
        if (localDirs.isNotEmpty()) {
            chipsScroll.visibility = View.VISIBLE
            addBarChip(chipsScroll, chipsContainer, tr("全部 ($allTotal)", "All ($allTotal)"), selectedLocalDir.isEmpty()) {
                if (selectedLocalDir.isNotEmpty()) { selectedLocalDir = ""; loadLocalPage(reset = true) }
            }
            for (d in localDirs) {
                val name = if (d == ".") tr("曲库", "Library") else d
                val cnt = localDirCounts[d]
                val lbl = if (cnt != null && cnt > 0) "$name ($cnt)" else name
                addBarChip(chipsScroll, chipsContainer, lbl, selectedLocalDir == d) {
                    if (selectedLocalDir != d) { selectedLocalDir = d; loadLocalPage(reset = true) }
                }
            }
        } else {
            chipsScroll.visibility = View.GONE
        }
        displayedTracks = localTracks.toList()
        ensureTrackAdapter()
        trackAdapter.notifyDataSetChanged()
        updateHeaderActions()
        val showPickDir = !localScanning && !features.isRemote && localTracks.isEmpty() && localQueryText.isEmpty() && selectedLocalDir.isEmpty()
        updateEmptyHint(
            when {
                localScanning -> tr("正在扫描曲库...", "Scanning library...")
                features.isRemote -> tr("远程曲库暂无音频", "No tracks in remote library")
                showPickDir -> tr("暂无本地音频", "No local audio")
                else -> tr("没有匹配的曲目", "No matching tracks")
            },
            actionLabel = if (showPickDir) tr("选择目录", "Choose Folder") else null,
            onAction = if (showPickDir) ({ openMusicDirPicker() }) else null
        )
        syncLoadMoreFooter()
        restoreFocusAfterRefresh()
    }

    private fun ensureTrackAdapter() {
        if (showingPodcastChannelList || currentListAdapter() !== trackAdapter) {
            showingPodcastChannelList = false
            trackListView.adapter = trackAdapter
        }
    }

    private fun renderPodcastTab() = preserveBarFocus { renderPodcastTabImpl() }
    private fun renderPodcastTabImpl() {
        chipsScroll.visibility = View.VISIBLE
        chipsContainer.removeAllViews()
        cardsContainer.removeAllViews()


        // 播客频道列表模式（搜索框左侧固定 [精选 | 地区 ▾]，去重地区芯片与添加按钮）
        searchBarBox.visibility = View.VISIBLE
        chipsScroll.visibility = View.GONE
        searchEt.hint = tr("播客或链接", "Podcast or link")
        val enabledPod = features.podcastSources
        val isPodRemote = features.feedIsRemote("podcast", podcastSourceMode)
        if (enabledPod.isNotEmpty() && !enabledPod.contains(podcastSourceMode)) podcastSourceMode = enabledPod.first()
        val plainPods = enabledPod.filter { features.sourceMetaFor(it, "podcast")?.region != true }
        val regionPods = enabledPod.filter { features.sourceMetaFor(it, "podcast")?.region == true }
        val applyPodPlain: (String) -> Unit = { src ->
            invalidatePodcastRequests()
            podcastSourceMode = src
            userStore.setPodcastSource(src)
            exitSearchMode("podcast")
            podcastSearchResults = emptyList()
            if (features.feedIsRemote("podcast", src)) loadPodcastBoard(activePodcastBoardId) else renderPodcastTab()
        }
        if (enabledPod.size > 1 || regionPods.isNotEmpty()) {
            val regionLabels = regionPods.map { id ->
                val r = podcastCountryLabel(podcastCountry)
                if (regionPods.size > 1) "${features.podcastSourceLabel(id)}·$r" else r
            }
            val collapse = shouldCollapsePlainSources(plainPods.map { features.podcastSourceLabel(it) }, regionLabels)
            val multi = (if (collapse) 1 else plainPods.size) + regionPods.size > 1
            renderSearchLeftCapsule { host ->
                if (collapse) {
                    val activePlain = plainPods.firstOrNull { !podcastSearchMode && podcastSourceMode == it }
                    val label = features.podcastSourceLabel(activePlain ?: plainPods.first())
                    addSourceBtn(host, label, multi && activePlain != null, hasChevron = true) { anchor ->
                        if (activePlain != null) showSelectPopupMenu(anchor, plainPods.map { it to features.podcastSourceLabel(it) }, podcastSourceMode, onPick = applyPodPlain)
                        else applyPodPlain(plainPods.first())
                    }
                } else {
                    for (src in plainPods) {
                        addSourceBtn(host, features.podcastSourceLabel(src), multi && !podcastSearchMode && podcastSourceMode == src) { applyPodPlain(src) }
                    }
                }
                regionPods.forEachIndexed { idx, rid ->
                    val active = multi && !podcastSearchMode && podcastSourceMode == rid
                    addSourceBtn(host, regionLabels[idx], active, hasChevron = true) { anchor ->
                        if (podcastSourceMode == rid && !podcastSearchMode) {
                            showPodcastCountryMenu(anchor, rid)
                        } else {
                            invalidatePodcastRequests()
                            podcastSourceMode = rid
                            userStore.setPodcastSource(rid)
                            exitSearchMode("podcast")
                            podcastSearchResults = emptyList()
                            if (podcastListFeeds.isEmpty()) loadPodcastBoard(activePodcastBoardId) else renderPodcastTab()
                        }
                    }
                }
            }
        } else {
            searchLeftSlot.removeAllViews()
            searchLeftSlot.visibility = View.GONE
        }

        if (podcastSearchMode) {
            addBarChip(cardsScroll, cardsContainer, tr("搜索结果 · ${podcastSearchResults.size}", "Results · ${podcastSearchResults.size}"), true) {}
        }
        if (isPodRemote) {
            val boardsToShow = if (podcastBoards.isNotEmpty()) podcastBoards else listOf(PodcastBoard("", tr("总榜", "Top")))
            for (b in boardsToShow) {
                addBarChip(cardsScroll, cardsContainer, b.name, !podcastSearchMode && activePodcastBoardId == b.id) { loadPodcastBoard(b.id) }
            }
        }
        cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE


        showingPodcastChannelList = true
        if (currentListAdapter() !== podcastFeedAdapter) {
            trackListView.adapter = podcastFeedAdapter
        }
        displayedPodcastFeeds = when {
            podcastSearchMode -> podcastSearchResults
            !isPodRemote -> podcastFeeds
            else -> podcastListFeeds
        }
        updateHeaderActions()
        val empty = displayedPodcastFeeds.isEmpty()
        syncListLoadingVisual(podcastLoading, !empty, podcastError != null && empty)
        emptyHintTv.text = if (podcastLoading) tr("正在加载播客榜单...", "Loading podcasts...") else tr("暂无播客频道，可输入关键词搜索", "No podcasts — search by keyword")
        emptyActionBtn.visibility = View.GONE
        emptyHintBox.visibility = if (empty) View.VISIBLE else View.GONE
        podcastFeedAdapter.notifyDataSetChanged()
    }

    private fun renderRadioTab() = preserveBarFocus { renderRadioTabImpl() }
    private fun renderRadioTabImpl() {
        ensureTrackAdapter()
        searchEt.hint = tr("电台或链接", "Radio or link")
        chipsContainer.removeAllViews()
        chipsScroll.visibility = View.GONE
        cardsContainer.removeAllViews()
        val enabledRadio = features.radioSources
        val radioRegionId = features.feedRegionId("radio")
        if (enabledRadio.isNotEmpty() && !enabledRadio.contains(radioSourceMode)) radioSourceMode = enabledRadio.first()
        val plainRadios = enabledRadio.filter { features.sourceMetaFor(it, "radio")?.region != true }
        val regionRadios = enabledRadio.filter { features.sourceMetaFor(it, "radio")?.region == true }
        val applyRadioPlain: (String) -> Unit = { src ->
            invalidateRadioRequests()
            radioSourceMode = src
            userStore.setRadioSource(src)
            exitSearchMode("radio")
            if (!features.feedIsRemote("radio", src)) {
                renderRadioTab()
            } else {
                activeRadioBoardId = ""
                radioBoards = emptyList()
                radioPublicStations = emptyList()
                loadRadioBoard(activeRadioBoardId)
            }
        }
        if (enabledRadio.size > 1 || regionRadios.isNotEmpty()) {
            val regionLabels = regionRadios.map { id ->
                val r = radioCountryLabel(radioCountry)
                if (regionRadios.size > 1) "${features.radioSourceLabel(id)}·$r" else r
            }
            val collapse = shouldCollapsePlainSources(plainRadios.map { features.radioSourceLabel(it) }, regionLabels)
            val multi = (if (collapse) 1 else plainRadios.size) + regionRadios.size > 1
            renderSearchLeftCapsule { host ->
                if (collapse) {
                    val activePlain = plainRadios.firstOrNull { !radioSearchMode && radioSourceMode == it }
                    val label = features.radioSourceLabel(activePlain ?: plainRadios.first())
                    addSourceBtn(host, label, multi && activePlain != null, hasChevron = true) { anchor ->
                        if (activePlain != null) showSelectPopupMenu(anchor, plainRadios.map { it to features.radioSourceLabel(it) }, radioSourceMode, onPick = applyRadioPlain)
                        else applyRadioPlain(plainRadios.first())
                    }
                } else {
                    for (src in plainRadios) {
                        addSourceBtn(host, features.radioSourceLabel(src), multi && !radioSearchMode && radioSourceMode == src) { applyRadioPlain(src) }
                    }
                }
                regionRadios.forEachIndexed { idx, rid ->
                    val active = multi && !radioSearchMode && radioSourceMode == rid
                    addSourceBtn(host, regionLabels[idx], active, hasChevron = true) { anchor ->
                        if (radioSourceMode == rid && !radioSearchMode) {
                            showRadioCountryMenu(anchor, rid)
                        } else {
                            invalidateRadioRequests()
                            radioSourceMode = rid
                            userStore.setRadioSource(rid)
                            exitSearchMode("radio")
                            activeRadioBoardId = "hot"
                            radioBoards = emptyList()
                            radioPublicStations = emptyList()
                            loadRadioBoard(activeRadioBoardId)
                        }
                    }
                }
            }
        } else {
            searchLeftSlot.removeAllViews()
            searchLeftSlot.visibility = View.GONE
        }

        val q = searchEt.text.toString().lowercase()
        val isRemote = features.feedIsRemote("radio", radioSourceMode)
        displayedTracks = when {
            isRemote || radioSearchMode -> {
                if (radioSearchMode) {
                    addBarChip(cardsScroll, cardsContainer, tr("搜索结果 · ${radioSearchResults.size}", "Results · ${radioSearchResults.size}"), true) {}
                }
                val isRegion = isRemote && features.sourceMetaFor(radioSourceMode, "radio")?.region == true
                if (isRemote) {
                    val boardsToShow = when {
                        radioBoards.isNotEmpty() -> radioBoards
                        isRegion -> listOf(RadioBoard("hot", tr("全部", "All")))
                        else -> emptyList()
                    }
                    for (b in boardsToShow) {
                        addBarChip(cardsScroll, cardsContainer, b.name, !radioSearchMode && activeRadioBoardId == b.id) { loadRadioBoard(b.id) }
                    }
                }
                cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE
                if (radioSearchMode) radioSearchResults else if (q.isEmpty() || isRegion) radioPublicStations else radioPublicStations.filter { r ->
                    r.title.lowercase().contains(q) || r.displayCategory.lowercase().contains(q) || r.tags.lowercase().contains(q)
                }
            }

            else -> {
                cardsScroll.visibility = View.VISIBLE
                val cats = radios.map { it.displayCategory }.distinct().sorted()
                addBarChip(cardsScroll, cardsContainer, tr("全部 (${radios.size})", "All (${radios.size})"), selectedRadioCat.isEmpty()) {
                    selectedRadioCat = ""
                    renderRadioTab()
                }
                for (c in cats) {
                    addBarChip(cardsScroll, cardsContainer, c, selectedRadioCat == c) {
                        selectedRadioCat = c
                        renderRadioTab()
                    }
                }
                radios.filter { r ->
                    val cat = r.displayCategory
                    (selectedRadioCat.isEmpty() || cat == selectedRadioCat) &&
                        (q.isEmpty() || r.title.lowercase().contains(q) || cat.lowercase().contains(q))
                }
            }
        }
        updateHeaderActions()
        syncListLoadingVisual(radioLoading, displayedTracks.isNotEmpty(), radioError != null && displayedTracks.isEmpty())
        updateEmptyHint(if (radioLoading) tr("正在加载电台榜单...", "Loading radio stations...") else tr("暂无匹配电台，输入关键词点击「搜索」可在线发现", "No matching stations — search to discover online"))
        trackAdapter.notifyDataSetChanged()
    }

    private val zhCollator by lazy { Collator.getInstance(Locale.CHINA) }

    private fun <T> sortByPref(list: List<T>, titleFn: (T) -> String, artistFn: (T) -> String = { "" }, mode: String = userStore.getSort()): List<T> {
        if (mode.isEmpty() || list.size <= 1) return list
        val byArtist = mode.startsWith("artist")
        val sign = if (mode.endsWith("_desc")) -1 else 1
        return list.sortedWith { a, b ->
            val cmp = if (byArtist) zhCollator.compare(artistFn(a).ifBlank { titleFn(a) }, artistFn(b).ifBlank { titleFn(b) }) else zhCollator.compare(titleFn(a), titleFn(b))
            sign * (if (cmp == 0 && byArtist) zhCollator.compare(titleFn(a), titleFn(b)) else cmp)
        }
    }

    private fun sortLocalItems(list: List<TrackItem>, mode: String = userStore.getSort()): List<TrackItem> {
        if (mode.isEmpty() || list.size <= 1) return list
        val (dirs, tracks) = list.partition { it.kind == "playlist" }
        val dirMode = if (mode.endsWith("_desc")) "title_desc" else "title"
        return sortByPref(dirs, { it.title }, { it.artist }, dirMode) + sortByPref(tracks, { it.title }, { it.artist }, mode)
    }

    private fun applyLocalSort() {
        localTracks = sortLocalItems(rawLocalTracks).toMutableList()
    }

    private fun renderMineTab(rebuildChips: Boolean = true) = preserveBarFocus { renderMineTabImpl(rebuildChips) }
    private fun renderMineTabImpl(rebuildChips: Boolean = true) {
        searchEt.hint = tr("筛选当前列表", "Filter current list")
        cardsScroll.visibility = View.GONE

        val podSubs = userStore.getPodcastSubs()
        val podFavEps = userStore.getPodcastFavEpisodes()
        val podCount = podSubs.size + podFavEps.size
        val radSubs = userStore.getRadioSubs()
        val cloudSrcs = loggedInUserPlaylistSources()
        val customPls = playlists.filterNot { UserStore.isBuiltinPlaylist(it.id) }

        if ((mineMode == "podcast" && (!features.podcast || podCount == 0)) ||
            (mineMode == "radio" && (!features.radio || radSubs.isEmpty())) ||
            (mineMode.startsWith("cloud:") && !cloudSrcs.contains(mineMode.removePrefix("cloud:"))) ||
            mineMode.startsWith("playlist:")) {
            mineMode = "hist"; userStore.setMineTab("hist")
        }

        if (rebuildChips) {
            chipsContainer.removeAllViews()
            addBarChip(chipsScroll, chipsContainer, tr("最近播放", "Recent"), mineMode == "hist") {
                mineMode = "hist"; userStore.setMineTab("hist"); renderMineTab()
            }
            addBarChip(chipsScroll, chipsContainer, if (favorites.isEmpty()) tr("音乐收藏", "Music") else tr("音乐收藏 (${favorites.size})", "Music (${favorites.size})"), mineMode == "fav") {
                mineMode = "fav"; userStore.setMineTab("fav"); renderMineTab()
            }
            if (features.podcast && podCount > 0) {
                addBarChip(chipsScroll, chipsContainer, tr("播客收藏 ($podCount)", "Podcast ($podCount)"), mineMode == "podcast") {
                    mineMode = "podcast"; userStore.setMineTab("podcast"); renderMineTab()
                }
            }
            if (features.radio && radSubs.isNotEmpty()) {
                addBarChip(chipsScroll, chipsContainer, tr("电台收藏 (${radSubs.size})", "Radio (${radSubs.size})"), mineMode == "radio") {
                    mineMode = "radio"; userStore.setMineTab("radio"); renderMineTab()
                }
            }
            val localLbl = if (customPls.isEmpty()) tr("自建歌单", "Playlists") else tr("自建歌单 (${customPls.size})", "Playlists (${customPls.size})")
            addBarChip(chipsScroll, chipsContainer, localLbl, mineMode == UserStore.PL_LOCAL) {
                mineMode = UserStore.PL_LOCAL; userStore.setMineTab(UserStore.PL_LOCAL); renderMineTab()
            }
            for (s in cloudSrcs) {
                val base = features.sourceMeta.firstOrNull { it.id == s }?.playlistName.orEmpty().ifEmpty { features.sourceShortName(s) }
                val cnt = cloudPlaylists[s]?.size ?: 0
                val lbl = if (cnt > 0) "$base ($cnt)" else base
                val key = "cloud:$s"
                addBarChip(chipsScroll, chipsContainer, lbl, mineMode == key) {
                    mineMode = key; userStore.setMineTab(key)
                    if (!cloudPlaylists.containsKey(s)) loadCloudPlaylists(s)
                    renderMineTab()
                }
            }
        }

        val q = mineQueryText.trim().lowercase()
        fun filterTracks(src: List<TrackItem>): List<TrackItem> = if (q.isEmpty()) src else src.filter {
            it.title.lowercase().contains(q) || it.artist.lowercase().contains(q) || it.album.lowercase().contains(q)
        }
        if (mineMode == UserStore.PL_LOCAL) {
            val filtered = (if (q.isEmpty()) customPls else customPls.filter { it.name.lowercase().contains(q) }).map { pl ->
                TrackItem(key = "_local:${pl.id}", kind = "playlist", title = pl.name, artist = if (pl.items.isNotEmpty()) tr("${pl.items.size} 首", "${pl.items.size} tracks") else tr("空歌单", "Empty"), source = "_local", rid = pl.id, pic = pl.items.firstOrNull { it.pic.isNotEmpty() }?.pic.orEmpty(), url = "")
            }
            ensureTrackAdapter()
            displayedTracks = sortByPref(filtered, { it.title })
            updateHeaderActions()
            emptyActionBtn.visibility = View.GONE
            if (filtered.isEmpty()) {
                emptyHintTv.text = if (q.isNotEmpty()) tr("没有匹配的歌单", "No matching playlists") else tr("暂无自建歌单，点击右上角菜单「新建歌单」即可创建", "No playlists yet — create one from the top-right menu")
                emptyHintBox.visibility = View.VISIBLE
            } else {
                emptyHintBox.visibility = View.GONE
            }
            trackAdapter.notifyDataSetChanged()
            return
        }
        if (mineMode.startsWith("cloud:")) {
            val src = mineMode.removePrefix("cloud:")
            if (!cloudPlaylists.containsKey(src) && !cloudPlLoading.contains(src)) loadCloudPlaylists(src)
            val allPls = cloudPlaylists[src].orEmpty()
            val filtered = if (q.isEmpty()) allPls else allPls.filter { it.title.lowercase().contains(q) || it.artist.lowercase().contains(q) }
            ensureTrackAdapter()
            displayedTracks = sortByPref(filtered, { it.title }, { it.artist })
            updateHeaderActions()
            emptyActionBtn.visibility = View.GONE
            if (filtered.isEmpty()) {
                emptyHintTv.text = when {
                    cloudPlLoading.contains(src) -> tr("正在加载云端歌单...", "Loading cloud playlists...")
                    q.isNotEmpty() -> tr("没有匹配的歌单", "No matching playlists")
                    else -> tr("暂无云端歌单", "No cloud playlists")
                }
                emptyHintBox.visibility = View.VISIBLE
            } else {
                emptyHintBox.visibility = View.GONE
            }
            trackAdapter.notifyDataSetChanged()
            return
        }
        if (mineMode == "podcast") {
            val fSubs = sortByPref(if (q.isEmpty()) podSubs else podSubs.filter { it.name.lowercase().contains(q) || it.category.lowercase().contains(q) }, { it.name })
            val fEps = sortByPref(filterTracks(podFavEps), { it.title }, { it.artist })
            if (fSubs.isNotEmpty()) {
                showingPodcastChannelList = true
                if (currentListAdapter() !== podcastFeedAdapter) {
                    trackListView.adapter = podcastFeedAdapter
                }
                displayedPodcastFeeds = fSubs
                displayedTracks = fEps
                updateHeaderActions()
                emptyActionBtn.visibility = View.GONE
                emptyHintBox.visibility = View.GONE
                podcastFeedAdapter.notifyDataSetChanged()
                return
            }
            ensureTrackAdapter()
            displayedTracks = fEps
            updateHeaderActions()
            updateEmptyHint(if (q.isNotEmpty()) tr("没有匹配的曲目", "No matching tracks") else tr("暂无播客收藏，订阅频道或收藏单集后会显示在这里", "No podcasts yet — follow a show or favorite an episode"))
            trackAdapter.notifyDataSetChanged()
            return
        }

        ensureTrackAdapter()
        val (rawList, emptyMsg) = when {
            mineMode == "radio" -> radSubs to tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet")
            mineMode == "hist" -> history to tr("暂无最近播放记录", "No recent plays")
            else -> favorites to tr("暂无音乐收藏，在播放条或播放页点击爱心即可收藏", "No favorite music yet")
        }
        displayedTracks = sortByPref(filterTracks(rawList), { it.title }, { it.artist })
        updateHeaderActions()
        updateEmptyHint(if (q.isNotEmpty()) tr("没有匹配的曲目", "No matching tracks") else emptyMsg)
        trackAdapter.notifyDataSetChanged()
    }

    private fun updateEmptyHint(msg: String, actionLabel: String? = null, onAction: (() -> Unit)? = null) {
        val empty = displayedTracks.isEmpty()
        emptyHintTv.text = msg
        if (empty && actionLabel != null && onAction != null) {
            emptyActionBtn.text = actionLabel
            emptyActionBtn.setOnClickListener { onAction() }
            emptyActionBtn.visibility = View.VISIBLE
        } else {
            emptyActionBtn.visibility = View.GONE
        }
        emptyHintBox.visibility = if (empty) View.VISIBLE else View.GONE
    }

    // MARK: - 独立弹窗：关于（全面对标 macOS / Web #coreModal：自动+5色主题、应用信息、服务信息 1 分钟刷新运行时长）

    private fun showAboutDialog(animate: Boolean = true) {
        val th = currentTheme
        var dialogRef: MuzikoCardDialog? = aboutDialog?.takeIf { it.isShowing }
        val isCompactDialog = resources.configuration.screenWidthDp < 480

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }

        card.addView(dialogHeader(
            tr("偏好设置", "Settings"),
            th,
            bottomPadDp = 10
        ) { dialogRef?.dismiss() })

        fun settingPill(label: String, destructive: Boolean = false, active: Boolean = false, dot: Boolean = false, icon: MuzikoIcons.Kind? = null, enabled: Boolean = true, onClick: () -> Unit): TextView = TextView(this).apply {
            text = label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; minHeight = dp(34); isFocusable = enabled; isEnabled = enabled; alpha = if (enabled) 1f else 0.38f
            val fg = if (destructive) th.danger else if (active) th.accent else if (dot) th.text2 else th.text
            setTextColor(fg)
            background = if (active) focusableBorderBg(th.accentSoft, alphaColor(th.accent, 0.32f), dp(999), th.accent) else focusableBorderBg(th.card, th.line, dp(999), th.accent)
            if (dot) {
                compoundDrawablePadding = dp(5)
                setCompoundDrawables(roundRect(if (active) th.accent else alphaColor(th.text3, 0.55f), dp(3)).apply { setBounds(0, 0, dp(6), dp(6)) }, null, null, null)
            } else if (icon != null) {
                compoundDrawablePadding = dp(5)
                val sz = dp(13)
                setCompoundDrawables(MuzikoIcons.drawable(icon, fg, sz).apply { setBounds(0, 0, sz, sz) }, null, null, null)
            }
            setPadding(dp(12), 0, dp(12), 0)
            if (enabled) setOnClickListener { onClick() }
        }
        fun settingBtnRow(vararg views: View) = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            views.forEachIndexed { i, v -> addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { if (i > 0) leftMargin = dp(6) }) }
        }

        // Section 1: 应用设置（顺序与命名统一对标 Web / Apple）
        card.addView(TextView(this).apply {
            text = tr("应用设置", "Settings")
            textSize = 12.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            setTextColor(th.text3)
            setPadding(0, 0, 0, dp(6))
        })
        val settingsCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(3), dp(14), dp(3))
        }
        settingsCard.addView(aboutCustomRow(tr("界面主题", "Theme"), th, first = true) {
            val curFam = currentThemePref.family
            val curMode = currentThemePref.mode
            val isNeutral = curFam == "paper"
            fun pick(next: MuzikoThemePref) {
                currentThemePref = next
                MuzikoTheme.savePref(this@PlayerActivity, next)
                currentTheme = MuzikoTheme.resolve(this@PlayerActivity, next)
                applyTheme()
                toast(tr("已切换主题：${next.label}", "Theme: ${next.label}"))
                showAboutDialog(animate = false)
            }
            fun makeDot(top: Int, bot: Int, selected: Boolean, desc: String, enabled: Boolean = true, onClick: () -> Unit) = FrameLayout(this@PlayerActivity).apply {
                contentDescription = desc
                isFocusable = enabled
                isEnabled = enabled
                alpha = if (enabled) 1f else 0.3f
                background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
                addView(View(this@PlayerActivity).apply {
                    background = MuzikoTheme.dotDrawable(top, bot, selected, th.accent, th.lineStrong, dp(1).toFloat())
                }, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
                if (enabled) setOnClickListener { onClick() }
            }
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(34)
                background = cardBorderBg(th.card, th.line, dp(999))
                setPadding(dp(10), 0, dp(10), 0)
                val famDots = listOf(
                    Triple("red", Color.parseColor("#FA233B") to Color.parseColor("#FA233B"), tr("绯红", "Crimson")),
                    Triple("green", Color.parseColor("#18B86A") to Color.parseColor("#18B86A"), tr("翠微", "Mint")),
                    Triple("paper", Color.parseColor("#F1EBE0") to Color.parseColor("#9A4A1A"), tr("素笺", "Paper"))
                )
                for ((fam, cols, name) in famDots) {
                    addView(makeDot(cols.first, cols.second, curFam == fam, tr("配色：$name", "Palette: $name")) {
                        pick(MuzikoThemePref.compose(fam, if (isNeutral) "auto" else curMode))
                    }, LinearLayout.LayoutParams(dp(28), dp(28)))
                }
                addView(View(this@PlayerActivity).apply { setBackgroundColor(th.lineStrong) }, LinearLayout.LayoutParams(dp(1), dp(14)).apply { leftMargin = dp(5); rightMargin = dp(5) })
                val modeDots = listOf(
                    Triple("light", Color.WHITE to Color.WHITE, tr("浅色", "Light")),
                    Triple("dark", Color.parseColor("#18181D") to Color.parseColor("#18181D"), tr("暗色", "Dark")),
                    Triple("auto", Color.parseColor("#F5F5F7") to Color.parseColor("#18181D"), tr("自动", "Auto"))
                )
                for ((m, cols, name) in modeDots) {
                    addView(makeDot(cols.first, cols.second, !isNeutral && curMode == m, tr("外观：$name", "Mode: $name"), enabled = !isNeutral) {
                        pick(MuzikoThemePref.compose(curFam, m))
                    }, LinearLayout.LayoutParams(dp(28), dp(28)))
                }
            }
        })
        settingsCard.addView(aboutCustomRow(tr("播放音质", "Quality"), th) {
            val qSeg = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                background = cardBorderBg(th.card, th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
            }
            val qBtns = ArrayList<Pair<AudioQuality, TextView>>()
            fun refreshQ(sel: AudioQuality) {
                for ((itemQ, tv) in qBtns) {
                    val on = itemQ == sel
                    tv.setTextColor(if (on) th.chipActiveFg else th.text2)
                    tv.background = focusableBg(if (on) th.chipActiveBg else Color.TRANSPARENT, dp(999), th.accent)
                }
            }
            for (q in AudioQuality.entries) {
                val tv = TextView(this).apply {
                    text = q.label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; isFocusable = true
                    setPadding(dp(11), 0, dp(11), 0)
                    setOnClickListener { playerService?.engine?.audioQuality = q; refreshQ(q); toast(tr("音质已切换：${q.label}", "Quality: ${q.label}")) }
                }
                qBtns.add(q to tv); qSeg.addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)))
            }
            refreshQ(playerService?.engine?.audioQuality ?: AudioQuality.HIGH)
            qSeg
        })
        val ro = features.readOnly
        settingsCard.addView(aboutCustomRow(tr("动态音源", "Sources"), th) {
            settingBtnRow(
                settingPill(tr("管理", "Manage"), icon = MuzikoIcons.Kind.SETTINGS, enabled = !ro) { showSourcesDialog(false) },
                settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("sources") }
            )
        })
        if (features.sourceMeta.any { it.supportsVip }) {
            settingsCard.addView(aboutCustomRow(tr("平台账号", "Accounts"), th) {
                settingBtnRow(
                    settingPill(if (ro) tr("查看", "View") else tr("管理", "Manage"), icon = MuzikoIcons.Kind.USER) { refreshVipsAsync(); showVipDialog() },
                    settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("vip") }
                )
            })
        }
        settingsCard.addView(aboutCustomRow(tr("用户数据", "User Data"), th) {
            settingBtnRow(
                settingPill(tr("清除", "Clear"), destructive = true, icon = MuzikoIcons.Kind.TRASH) { confirmAndClearPersonalData() },
                settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR) { showTransferDialog("user") }
            )
        })
        fun miniBadge(text: String, fg: Int, bg: android.graphics.drawable.Drawable) = TextView(this).apply {
            this.text = text; textSize = 11f; setTypeface(null, Typeface.BOLD); setTextColor(fg)
            gravity = Gravity.CENTER; minHeight = dp(22); maxLines = 1; ellipsize = TextUtils.TruncateAt.END
            background = bg; setPadding(dp(7), 0, dp(7), 0)
        }
        val gap = { LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) } }
        settingsCard.addView(aboutCustomRow(tr("核心服务", "Core Service"), th, flexibleValue = true) {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
                if (!features.isRemote) {
                    addView(TextView(this@PlayerActivity).apply {
                        text = tr("内置核心", "Built-in"); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text)
                    }, gap())
                } else {
                    val webUrl = features.remoteUrl
                    addView(TextView(this@PlayerActivity).apply {
                        text = webUrl.ifEmpty { tr("远程服务", "Remote") }
                        textSize = 12f; typeface = Typeface.MONOSPACE
                        setTextColor(if (webUrl.isNotEmpty()) th.accent else th.text); gravity = Gravity.END or Gravity.CENTER_VERTICAL
                        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE
                        if (webUrl.isNotEmpty()) { isFocusable = true; background = focusableBg(Color.TRANSPARENT, dp(6), th.accent); setOnClickListener { copyToClipboard(webUrl) } }
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                    if (features.remoteError.isNotEmpty()) {
                        addView(miniBadge(tr("未连接", "Offline"), th.danger, roundRect(alphaColor(th.danger, 0.12f), dp(11))), gap())
                    } else if (ro) {
                        addView(miniBadge(tr("只读", "Read-only"), th.text2, cardBorderBg(th.card, th.line, dp(11))), gap())
                    }
                }
                addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.SETTINGS) { showRemoteServerDialog() })
            }
        })
        if (!features.isRemote) {
            val curPath = MuzikoConfig.getMusicDir(this)
            settingsCard.addView(aboutCustomRow(tr("曲库目录", "Music Folder"), th, flexibleValue = true) {
                LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL or Gravity.END
                    addView(TextView(this@PlayerActivity).apply {
                        text = curPath
                        textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text)
                        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; gravity = Gravity.END
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                    addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.FOLDER) {
                        openMusicDirPicker()
                    })
                }
            })
        } else {
            val proxyOn = playerService?.engine?.forceProxy ?: userStore.getForceProxy()
            settingsCard.addView(aboutCustomRow(tr("服务代理", "Server Proxy"), th) {
                settingPill(if (proxyOn) tr("开启", "On") else tr("关闭", "Off"), active = proxyOn, dot = true) {
                    val next = !proxyOn
                    playerService?.engine?.forceProxy = next
                    if (playerService == null) userStore.setForceProxy(next)
                    toast(if (next) tr("已开启服务端代理", "Server proxy enabled") else tr("已关闭服务端代理，恢复直连", "Server proxy disabled"))
                    showAboutDialog(animate = false)
                }
            })
        }
        card.addView(settingsCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

        // Section 2: 应用信息（本机同步零闪烁，远程异步避免阻塞主线程）
        fun appendAboutInfo(arr: org.json.JSONArray?) {
            if (arr == null || arr.length() == 0) return
            card.addView(TextView(this).apply {
                text = tr("应用信息", "App Info")
                textSize = 12.5f
                typeface = MUZIKO_MEDIUM_TYPEFACE
                setTextColor(th.text3)
                setPadding(0, 0, 0, dp(6))
            })
            val infoCard = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = cardBorderBg(th.bg, th.line, dp(16))
                setPadding(dp(14), dp(3), dp(14), dp(3))
            }
            for (i in 0 until arr.length()) {
                val r = arr.optJSONArray(i) ?: continue
                val k = r.optString(0); val v = r.optString(1); val url = r.optString(2)
                if (k.isNotEmpty()) infoCard.addView(aboutInfoRow(k, if (url.isNotEmpty()) "$v ↗" else v, th, first = i == 0, mono = true, linkUrl = url.ifEmpty { null }))
            }
            card.addView(infoCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        val lang = MuzikoL10n.langCode
        if (!features.isRemote) {
            appendAboutInfo(runCatching { EmbeddedCore.invoke("about", org.json.JSONObject().put("lang", lang)).optJSONArray("rows") }.getOrNull())
        } else if (features.remoteError.isEmpty()) {
            runIo {
                val arr = runCatching { EmbeddedCore.invoke("about", org.json.JSONObject().put("lang", lang)).optJSONArray("rows") }.getOrNull()
                main.post { if (isUiAlive() && dialogRef?.isShowing == true) appendAboutInfo(arr) }
            }
        }

        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            isFillViewport = true
            addView(card)
        }

        val reuse = dialogRef
        if (reuse != null) {
            val prevScrollY = (reuse.currentContent as? ScrollView)?.scrollY ?: 0
            reuse.replaceContent(scroll, sheetBgColor = th.card)
            if (prevScrollY > 0) scroll.post { scroll.scrollTo(0, prevScrollY) }
        } else {
            val dlg = showCardDialog(scroll, animate = animate, fullScreen = true, sheetBgColor = th.card) {
                if (aboutDialog === dialogRef) aboutDialog = null
            }
            dialogRef = dlg
            aboutDialog = dlg
        }
    }

    private fun showSourcesDialog(initialEdit: Boolean) {
        val th = currentTheme
        var editMode = initialEdit
        var cur: MuzikoClient.SourcesResult? = null
        var states = BooleanArray(0)
        var dlgRef: MuzikoCardDialog? = null
        val rowsBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(4), dp(14), dp(4))
        }
        val rowsScroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false; addView(rowsBox) }
        val et = EditText(this).apply {
            typeface = Typeface.MONOSPACE; textSize = 12.5f; setTextColor(th.text); setHintTextColor(th.text3)
            gravity = Gravity.TOP or Gravity.START; background = cardBorderBg(th.bg, th.line, dp(14))
            setPadding(dp(14), dp(12), dp(14), dp(12))
        }
        lateinit var btnSw: TextView
        fun render() {
            rowsScroll.visibility = if (editMode) View.GONE else View.VISIBLE
            et.visibility = if (editMode) View.VISIBLE else View.GONE
            btnSw.text = if (editMode) tr("开关", "Switches") else tr("编辑", "Edit")
            val c = cur ?: return
            if (editMode) { if (et.text.isNullOrEmpty()) et.setText(c.json); return }
            rowsBox.removeAllViews()
            val offs = c.rows.indices.filter { !states[it] }.map { c.rows[it].id + "." }
            var first = true
            c.rows.forEachIndexed { idx, r ->
                if (offs.any { r.id.startsWith(it) }) return@forEachIndexed
                if (!first) rowsBox.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))
                first = false
                val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(8), 0, dp(8)) }
                val tv = TextView(this).apply { text = r.label; textSize = 13.5f; setTextColor(th.text); maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
                val sw = android.widget.Switch(this).apply { isChecked = states[idx]; setOnCheckedChangeListener { _, on -> states[idx] = on; render() } }
                row.setOnClickListener { sw.toggle() }
                row.addView(tv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                row.addView(sw)
                rowsBox.addView(row)
            }
        }
        btnSw = dialogPill("", th) { editMode = !editMode; render() }
        val btnBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(12), 0, 0)
            addView(dialogPill(tr("复制天书", "Copy Tianshu"), th) { cur?.let { copyToClipboard(it.tianshu.ifEmpty { "{}" }) } }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
            addView(View(this@PlayerActivity), LinearLayout.LayoutParams(0, 0, 1f))
            addView(btnSw, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(8) })
            lateinit var btnSave: TextView
            btnSave = dialogPill(tr("保存", "Save"), th, primary = true) {
                val c = cur ?: return@dialogPill
                btnSave.isEnabled = false
                val off = if (editMode) null else c.rows.indices.filter { !states[it] }.joinToString(",") { c.rows[it].id }
                val raw = if (editMode) et.text.toString().ifBlank { "{}" } else ""
                runIo {
                    runCatching {
                        val r = client.manageSources(off = off, raw = raw)
                        val v = if (r.health != null) runCatching { client.fetchVips() }.getOrElse { vips } else vips
                        r to v
                    }.onSuccess { (r, v) -> main.post { if (r.health != null) applySourcesReload(r.health, v); dlgRef?.dismiss() } }
                        .onFailure { e -> main.post { btnSave.isEnabled = true; toast(e.message ?: tr("操作失败", "Failed"), isError = true) } }
                }
            }
            addView(btnSave, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; background = sheetCardBg(th); setPadding(dp(18), dp(16), dp(18), dp(16))
            addView(dialogHeader(tr("动态音源", "Sources"), th, bottomPadDp = 10) { dlgRef?.dismiss() })
            addView(FrameLayout(this@PlayerActivity).apply {
                minimumHeight = dp(420)
                addView(rowsScroll, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                addView(et, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(btnBar)
        }
        render()
        dlgRef = showCardDialog(root, maxWidthDp = 560, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false)
        runIo {
            runCatching { client.manageSources() }.onSuccess { res ->
                main.post { cur = res; states = res.rows.map { it.on }.toBooleanArray(); et.setText(res.json); render() }
            }.onFailure { e -> main.post { toast(e.message ?: tr("加载失败", "Load failed")); dlgRef?.dismiss() } }
        }
    }

    private fun aboutCustomRow(label: String, th: MuzikoTheme, first: Boolean = false, flexibleValue: Boolean = false, buildValue: () -> View): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        if (!first) addView(View(this@PlayerActivity).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))
        addView(LinearLayout(this@PlayerActivity).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(7), 0, dp(7))
            addView(TextView(this@PlayerActivity).apply {
                text = label; textSize = 12.5f; setTextColor(th.text2); maxLines = 1
            }, if (flexibleValue) LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) } else LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            if (flexibleValue) addView(buildValue(), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)) else addView(buildValue())
        })
    }

    private fun aboutInfoRow(
        label: String,
        value: String,
        th: MuzikoTheme,
        first: Boolean = false,
        mono: Boolean = false,
        linkUrl: String? = null
    ): LinearLayout = aboutCustomRow(label, th, first) {
        TextView(this@PlayerActivity).apply {
            text = value
            textSize = 12.5f
            typeface = if (mono) Typeface.MONOSPACE else MUZIKO_MEDIUM_TYPEFACE
            setTextColor(if (linkUrl != null) th.accent else th.text)
            if (linkUrl != null) {
                isFocusable = true
                background = focusableBg(Color.TRANSPARENT, dp(6), th.accent)
                setOnClickListener { openExternalUrl(linkUrl) }
            }
        }
    }

    private fun isPhoneSheet(): Boolean = !isTv && resources.configuration.screenWidthDp < 600

    private fun sheetCardBg(th: MuzikoTheme): android.graphics.drawable.Drawable =
        if (isPhoneSheet()) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))

    private fun showVipSubDialog(
        content: View,
        maxWidthDp: Int = 580,
        widthRatio: Float = 0.92f,
        autoFocusEmptyInput: Boolean = true,
        onCleanup: (() -> Unit)? = null
    ): MuzikoCardDialog {
        val th = currentTheme
        vipSubCleanup?.invoke()
        vipSubCleanup = onCleanup
        if (!isPhoneSheet()) {
            val maxH = (resources.displayMetrics.heightPixels - dp(48)).coerceAtLeast(dp(260))
            val lockH = (resources.displayMetrics.heightPixels * 0.78f).toInt().coerceIn(minOf(dp(500), maxH), maxH)
            content.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, lockH)
        }
        val existing = vipSubDialog?.takeIf { it.isShowing }
        if (existing != null) {
            existing.replaceContent(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false, autoFocusEmptyInput = autoFocusEmptyInput, sheetBgColor = th.card)
            return existing
        }
        var dlgRef: MuzikoCardDialog? = null
        val dlg = showCardDialog(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = autoFocusEmptyInput) {
            vipSubCleanup?.invoke(); vipSubCleanup = null
            if (vipSubDialog === dlgRef) vipSubDialog = null
        }
        dlgRef = dlg
        vipSubDialog = dlg
        return dlg
    }

    private fun vipAuthTabs(meta: SourceMeta?, name: String, active: String): View? {
        val m = meta ?: return null
        val tabs = ArrayList<Triple<String, String, () -> Unit>>(3)
        if (m.supportsQr) tabs.add(Triple("qr", tr("扫码", "Scan")) { if (active != "qr") showQrLoginDialog(m, name) })
        if (m.supportsWebLogin) tabs.add(Triple("web", tr("登录", "Web")) { if (active != "web") showWebLoginDialog(m, name) })
        tabs.add(Triple("manual", tr("凭据", "Cookie")) { if (active != "manual") showVipEditorDialog(m.id, name) })
        if (tabs.size <= 1) return null
        val th = currentTheme
        return LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = roundRect(th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
            for ((key, label, onClick) in tabs) {
                val on = key == active
                addView(TextView(this@PlayerActivity).apply {
                    text = label; textSize = 14f; gravity = Gravity.CENTER; isFocusable = true
                    typeface = MUZIKO_MEDIUM_TYPEFACE
                    setTextColor(if (on) th.text else th.text2)
                    background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
                    setPadding(dp(16), 0, dp(16), 0); setOnClickListener { onClick() }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)))
            }
        }
    }

    private fun showVipDialog() {
        if (features.sourceMeta.none { it.supportsVip }) return
        val th = currentTheme
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            setPadding(dp(20), dp(18), dp(20), dp(18))
        }
        val phoneSheet = isPhoneSheet()
        val maxH = (resources.displayMetrics.heightPixels - dp(48)).coerceAtLeast(dp(260))
        if (!phoneSheet) {
            card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, minOf(dp(500), maxH))
        }

        card.addView(dialogHeader(tr("平台账号", "Accounts"), th, bottomPadDp = 6) { vipDialog?.dismiss() })
        card.addView(TextView(this).apply {
            text = if (features.readOnly) {
                tr("平台账号凭据由主用户统一管理，当前可查看登录状态", "Account cookies are managed by the primary user; view status here")
            } else {
                tr("支持扫码、网页登录或输入凭据，解锁高音质、云歌单与推送", "Sign in with QR, web, or Cookie to unlock higher quality, cloud playlists, and push")
            }
            textSize = 12.5f
            setTextColor(th.text2)
            setPadding(0, 0, 0, dp(12))
        })
        val rowsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        val canEditVip = !features.readOnly
        val vipMap = vips.associateBy { it.platform }
        val vipMetas = features.sourceMeta.filter { it.supportsVip }
        for (meta in vipMetas) {
            val pf = meta.id
            val defaultName = meta.name.ifEmpty { TrackItem.providerName(pf) }
            val vip = vipMap[pf]
            val logged = vip?.loggedIn == true
            val pfName = vip?.name ?: defaultName
            val tint = when {
                !logged -> th.text3
                vip?.tokenState == "valid" -> Color.parseColor(if (th.isDark) "#4ADE80" else "#15803D")
                vip?.tokenState == "invalid" -> th.danger
                else -> Color.parseColor(if (th.isDark) "#60A5FA" else "#1D4ED8")
            }

            // 单行排布：左 42×42 平台简称徽章 + 中单行状态（自动省略）+ 右侧操作按钮（≤ 3 个，输入凭据收口至扫码/网页子界面底部）
            val rawShort = meta.short.ifEmpty { pfName.take(2) }
            val isStamp = rawShort.length in 3..4 && rawShort.all { it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' }
            val badge = TextView(this).apply {
                text = if (isStamp) "${rawShort.take(2)}\n${rawShort.drop(2)}" else rawShort
                textSize = if (isStamp) 11f else 13f
                if (isStamp) { setLineSpacing(0f, 1.1f); letterSpacing = 0.05f }
                setTypeface(null, Typeface.BOLD)
                setTextColor(if (logged) tint else th.text3)
                gravity = Gravity.CENTER
                includeFontPadding = false
                background = if (logged) roundRect(alphaColor(tint, 0.14f), dp(12)) else cardBorderBg(th.card, th.line, dp(12))
            }
            val statusView: View = if (logged) {
                val stTxt = when (vip?.tokenState) {
                    "valid" -> tr("有效", "Valid")
                    "invalid" -> tr("已失效", "Expired")
                    else -> tr("待验证", "Unverified")
                }
                val summary = listOfNotNull(
                    vip?.vipLabel?.ifEmpty { null },
                    stTxt,
                    vip?.nickname?.ifEmpty { null },
                    vip?.tokenReason?.ifEmpty { null }
                ).joinToString(" · ")
                LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    addView(View(this@PlayerActivity).apply { background = roundRect(tint, dp(3)) },
                        LinearLayout.LayoutParams(dp(6), dp(6)).apply { rightMargin = dp(6) })
                    addView(TextView(this@PlayerActivity).apply {
                        text = summary
                        textSize = 12.5f
                        typeface = MUZIKO_MEDIUM_TYPEFACE
                        setTextColor(tint)
                        includeFontPadding = false
                        maxLines = 2
                        ellipsize = TextUtils.TruncateAt.END
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
            } else {
                TextView(this).apply {
                    text = if (!canEditVip) tr("未登录 · 由主用户管理", "Not signed in · Managed by primary user") else tr("未登录", "Not signed in")
                    textSize = 12.5f
                    setTextColor(th.text3)
                    includeFontPadding = false
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.END
                }
            }
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = cardBorderBg(th.bg, th.line, dp(14))
                setPadding(dp(12), dp(10), dp(12), dp(10))
                addView(badge, LinearLayout.LayoutParams(dp(42), dp(42)).apply { rightMargin = dp(10) })
                addView(statusView, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
            }
            if (canEditVip) {
                val actions = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.END or Gravity.CENTER_VERTICAL
                }
                val pillPadX = dp(12)
                val pillGap = dp(6)
                fun addVipPill(label: String, destructive: Boolean = false, onClick: () -> Unit) {
                    val btn = TextView(this).apply {
                        text = label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
                        setTextColor(if (destructive) th.danger else th.text); setSingleLine(true); isFocusable = true
                        background = focusableBorderBg(th.card, th.line, dp(999), th.accent)
                        setPadding(pillPadX, 0, pillPadX, 0); setOnClickListener { onClick() }
                    }
                    actions.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)).apply {
                        if (actions.childCount > 0) leftMargin = pillGap
                    })
                }
                addVipPill(if (logged) tr("更新", "Update") else tr("登录", "Sign in")) {
                    if (!logged && meta?.supportsQr == true) showQrLoginDialog(meta, pfName) else showVipEditorDialog(pf, pfName)
                }
                if (logged) {
                    addVipPill(tr("退出", "Sign out"), destructive = true) {
                        runIo {
                            try {
                                val updated = client.deleteVip(pf)
                                main.post {
                                    applyVips(updated, refreshOnline = true)
                                    toast(tr("已退出：$pfName", "Signed out: $pfName"))
                                    if (vipDialog?.isShowing == true) showVipDialog()
                                }
                            } catch (e: Throwable) {
                                main.post { toast(e.message ?: tr("退出失败", "Sign out failed"), isError = true) }
                            }
                        }
                    }
                }
                row.addView(actions, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            }
            rowsBox.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        }
        if (!phoneSheet && maxH >= dp(500) && vipMetas.size < 5) {
            val fill = Color.argb(if (th.isDark) 10 else 6, Color.red(th.text), Color.green(th.text), Color.blue(th.text))
            repeat(5 - vipMetas.size) {
                rowsBox.addView(View(this).apply {
                    background = GradientDrawable().apply {
                        cornerRadius = dp(14).toFloat()
                        setColor(fill)
                        setStroke(dp(1), th.line, dp(5).toFloat(), dp(4).toFloat())
                    }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(62)).apply { bottomMargin = dp(10) })
            }
        }

        card.addView(ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(rowsBox)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        val existing = vipDialog?.takeIf { it.isShowing }
        if (existing != null) existing.replaceContent(card, maxWidthDp = 500, sheetBgColor = th.card)
        else vipDialog = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card) { vipDialog = null }
    }

    private fun showQrLoginDialog(meta: SourceMeta, name: String) {
        val th = currentTheme
        val pollHandler = Handler(Looper.getMainLooper())
        var alive = true
        var gen = 0
        var sessionId = ""
        var polling = false

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "qr"), onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        card.addView(TextView(this).apply {
            text = tr("请使用其他设备的 $name 相关 App 扫码登录", "Scan with the $name app on another device")
            textSize = 12.5f
            setTextColor(th.text2)
            gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

        var startQrRef: (() -> Unit)? = null
        val (qrStage, qrIv) = makeQrStage(th) { startQrRef?.invoke() }
        card.addView(qrStage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })

        val statusTv = TextView(this).apply {
            text = tr("正在获取二维码...", "Loading QR code...")
            textSize = 12.5f
            setTextColor(th.text2)
            gravity = Gravity.CENTER
        }
        card.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(14) })

        fun startQr() {
            pollHandler.removeCallbacksAndMessages(null)
            val myGen = ++gen
            sessionId = ""
            polling = false
            val isRefresh = qrIv.drawable != null
            statusTv.setTextColor(th.text2); statusTv.setTypeface(null, Typeface.NORMAL); statusTv.background = null; statusTv.setPadding(0, 0, 0, 0)
            if (!isRefresh) statusTv.text = tr("正在获取二维码...", "Loading QR code...")
            runIo {
                try {
                    val res = client.startVipQr(meta.id)
                    val bmp = if (res.imageBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.imageBytes, 0, res.imageBytes.size) else null
                    main.post {
                        if (!alive || gen != myGen || !isUiAlive()) return@post
                        sessionId = res.id
                        if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                        if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                        statusTv.text = tr("等待扫码…", "Waiting for scan…")
                        val task = object : Runnable {
                            override fun run() {
                                if (!alive || gen != myGen || sessionId.isEmpty() || !isUiAlive()) return
                                if (!polling) {
                                    polling = true
                                    val sid = sessionId
                                    runIo {
                                        try {
                                            val pr = client.pollVipQr(meta.id, sid)
                                            main.post {
                                                polling = false
                                                if (!alive || gen != myGen || sessionId != sid) return@post
                                                when (pr.status) {
                                                    "scanned" -> statusTv.text = tr("已扫码，请在其他设备上确认登录", "Scanned — confirm on your device")
                                                    "expired" -> { sessionId = ""; statusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh") }
                                                    "failed" -> {
                                                        sessionId = ""
                                                        statusTv.setTextColor(th.danger); statusTv.setTypeface(null, Typeface.BOLD)
                                                        statusTv.background = roundRect(alphaColor(th.danger, 0.12f), dp(10)); statusTv.setPadding(dp(12), dp(8), dp(12), dp(8))
                                                        statusTv.text = pr.message.ifEmpty { tr("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") }
                                                    }
                                                    "ok" -> {
                                                        sessionId = ""
                                                        applyVips(pr.vips ?: vips, refreshOnline = true)
                                                        toast(tr("已登录：$name", "Signed in: $name"))
                                                        vipSubDialog?.dismiss()
                                                        if (vipDialog?.isShowing == true) showVipDialog()
                                                    }
                                                }
                                            }
                                        } catch (_: Throwable) {
                                            main.post { polling = false }
                                        }
                                    }
                                }
                                if (alive && gen == myGen && sessionId.isNotEmpty()) pollHandler.postDelayed(this, 2000L)
                            }
                        }
                        pollHandler.postDelayed(task, 2000L)
                    }
                } catch (e: Throwable) {
                    main.post {
                        if (!alive || gen != myGen) return@post
                        qrIv.alpha = 1f
                        statusTv.text = e.message ?: tr("获取二维码失败", "Failed to load QR code")
                    }
                }
            }
        }
        startQrRef = ::startQr

        showVipSubDialog(card) {
            alive = false
            gen++
            sessionId = ""
            pollHandler.removeCallbacksAndMessages(null)
        }
        startQr()
    }

    @android.annotation.SuppressLint("SetJavaScriptEnabled")
    private fun showWebLoginDialog(meta: SourceMeta, name: String) {
        val th = currentTheme
        val pollHandler = Handler(Looper.getMainLooper())
        var captured = false
        var webViewRef: WebView? = null
        val visitedOrigins = LinkedHashSet<String>()

        fun recordOrigin(rawUrl: String?) {
            val u = rawUrl?.let { runCatching { Uri.parse(it) }.getOrNull() } ?: return
            val scheme = u.scheme?.lowercase() ?: return
            val host = u.host?.lowercase() ?: return
            if ((scheme == "http" || scheme == "https") && host.isNotEmpty()) {
                visitedOrigins.add("$scheme://$host/")
                val parts = host.split('.')
                if (parts.size >= 2) {
                    visitedOrigins.add("https://${parts.takeLast(2).joinToString(".")}/")
                }
            }
        }
        val useMobile = meta.mobileUrl.isNotEmpty()
        val entryUrl = if (useMobile) meta.mobileUrl else meta.loginUrl
        recordOrigin(meta.loginUrl)
        recordOrigin(entryUrl)

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            clipToOutline = !isPhoneSheet()
            setPadding(0, dp(16), 0, 0)
        }
        card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "web"), bottomPadDp = 8, onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() }.apply {
            setPadding(dp(18), 0, dp(18), dp(8))
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        card.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

        val cm = CookieManager.getInstance()
        cm.setAcceptCookie(true)

        fun extractCapturedCookie(url: String?): String? {
            recordOrigin(url)
            val origins = (listOfNotNull(url, meta.loginUrl) + visitedOrigins).distinct()
            val raw = origins.mapNotNull { cm.getCookie(it) }.joinToString("; ")
            if (raw.isBlank()) return null
            val map = LinkedHashMap<String, String>()
            for (part in raw.split(";")) {
                val idx = part.indexOf('=')
                if (idx <= 0) continue
                val k = part.substring(0, idx).trim()
                val v = part.substring(idx + 1).trim()
                if (k.isNotEmpty() && v.isNotEmpty()) map[k] = v
            }
            // 兼容酷狗复合 Cookie KuGoo=KugooID=...&t=...
            val kg = map["KuGoo"]
            if (!kg.isNullOrEmpty() && (map["userid"].isNullOrEmpty() || map["token"].isNullOrEmpty())) {
                for (part in kg.split("&")) {
                    val eq = part.indexOf('=')
                    if (eq <= 0) continue
                    val k = part.substring(0, eq).trim().lowercase()
                    val v = part.substring(eq + 1).trim()
                    if (v.isEmpty()) continue
                    if ((k == "kugooid" || k == "userid") && map["userid"].isNullOrEmpty()) map["userid"] = v
                    if ((k == "t" || k == "token") && map["token"].isNullOrEmpty()) map["token"] = v
                }
            }
            val ready = when {
                meta.loginNeed.isNotEmpty() -> meta.loginNeed.all { expr ->
                    expr.split("|").any { part -> !map[part.trim()].isNullOrEmpty() }
                }
                meta.loginKeys.isNotEmpty() -> meta.loginKeys.any { !map[it].isNullOrEmpty() }
                else -> false
            }
            if (!ready) return null
            val pairs = if (meta.loginKeys.isNotEmpty()) {
                meta.loginKeys.mapNotNull { k -> map[k]?.takeIf { it.isNotEmpty() }?.let { "$k=$it" } }
            } else {
                map.entries.map { "${it.key}=${it.value}" }
            }
            return pairs.takeIf { it.isNotEmpty() }?.joinToString("; ")
        }

        var pollTask: Runnable? = null
        fun tryCapture(url: String?, manual: Boolean = false) {
            if (captured) return
            val cookie = extractCapturedCookie(url)
            if (cookie == null) {
                if (manual) toast(tr("尚未检测到登录凭据，请先完成登录或改用输入凭据", "No Cookie detected yet — finish signing in or input Cookie"))
                return
            }
            captured = true
            pollHandler.removeCallbacksAndMessages(null)
            runIo {
                try {
                    val updated = client.saveVip(meta.id, cookie)
                    main.post {
                        if (webViewRef == null) return@post
                        applyVips(updated, refreshOnline = true)
                        toast(tr("已登录：$name", "Signed in: $name"))
                        vipSubDialog?.dismiss()
                        if (vipDialog?.isShowing == true) showVipDialog()
                    }
                } catch (e: Throwable) {
                    main.post {
                        if (webViewRef == null) return@post
                        captured = false
                        toast(tr("保存凭据失败：${e.message}", "Failed to save Cookie: ${e.message}"), isError = true)
                        pollTask?.let { pollHandler.postDelayed(it, 1500L) }
                    }
                }
            }
        }

        fun shouldBlockScheme(rawUrl: String?): Boolean {
            val scheme = rawUrl?.let { runCatching { Uri.parse(it).scheme?.lowercase() }.getOrNull() } ?: return false
            return scheme !in setOf("http", "https", "about", "blob", "data")
        }

        val webWrap = FrameLayout(this)
        val webSweepBar = View(this).apply {
            visibility = View.INVISIBLE
            background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(Color.TRANSPARENT, th.accent, Color.TRANSPARENT))
        }
        var webSweepAnim: ValueAnimator? = null
        fun setWebLoading(on: Boolean) {
            webSweepBar.visibility = if (on) View.VISIBLE else View.INVISIBLE
            if (!on) { webSweepAnim?.cancel(); return }
            val anim = webSweepAnim ?: ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 1150L; repeatCount = ValueAnimator.INFINITE; interpolator = AccelerateDecelerateInterpolator()
                addUpdateListener {
                    val cw = webWrap.width; if (cw <= 0) return@addUpdateListener
                    val w = (cw * 0.38f).toInt().coerceAtLeast(dp(80))
                    if (webSweepBar.layoutParams.width != w) { webSweepBar.layoutParams.width = w; webSweepBar.requestLayout() }
                    webSweepBar.translationX = -w + (cw + w) * (it.animatedValue as Float)
                }
            }.also { webSweepAnim = it }
            if (!anim.isStarted) anim.start()
        }
        val webErrTv = TextView(this).apply {
            textSize = 13f; setTextColor(th.text2); gravity = Gravity.CENTER
            setPadding(dp(24), 0, dp(24), dp(12))
        }
        val webErrOverlay = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; visibility = View.GONE
            isClickable = true
            setBackgroundColor(th.card)
            addView(webErrTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(dialogActionPill(tr("重试", "Retry"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 18) {
                visibility = View.GONE
                setWebLoading(true)
                webViewRef?.let { wv -> wv.loadUrl(wv.url?.takeIf { it.startsWith("http") } ?: entryUrl) }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        }
        val webView = WebView(this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            settings.setSupportZoom(true)
            settings.builtInZoomControls = true
            settings.displayZoomControls = false
            settings.setSupportMultipleWindows(true)
            settings.javaScriptCanOpenWindowsAutomatically = true
            if (!useMobile) {
                settings.userAgentString = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
            }
            cm.setAcceptThirdPartyCookies(this, true)
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                    val url = request?.url?.toString()
                    return shouldBlockScheme(url)
                }
                @Deprecated("Deprecated in Java")
                override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean {
                    return shouldBlockScheme(url)
                }
                override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                    super.onPageStarted(view, url, favicon)
                    webErrOverlay.visibility = View.GONE
                    setWebLoading(true)
                    recordOrigin(url)
                }
                override fun onPageFinished(view: WebView?, url: String?) {
                    super.onPageFinished(view, url)
                    setWebLoading(false)
                    tryCapture(url)
                }
                override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: android.webkit.WebResourceError?) {
                    super.onReceivedError(view, request, error)
                    if (request?.isForMainFrame != true) return
                    setWebLoading(false)
                    webErrTv.text = error?.description?.toString()?.takeIf { it.isNotBlank() } ?: tr("页面加载失败", "Failed to load page")
                    webErrOverlay.visibility = View.VISIBLE
                }
            }
            webChromeClient = object : WebChromeClient() {
                override fun onCreateWindow(view: WebView?, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?): Boolean {
                    val transport = resultMsg?.obj as? WebView.WebViewTransport ?: return false
                    val popup = WebView(this@PlayerActivity).apply {
                        webViewClient = object : WebViewClient() {
                            private fun forward(targetUrl: String?): Boolean {
                                if (!targetUrl.isNullOrEmpty() && !shouldBlockScheme(targetUrl)) {
                                    webViewRef?.loadUrl(targetUrl)
                                }
                                post { destroy() }
                                return true
                            }
                            override fun shouldOverrideUrlLoading(v: WebView?, request: WebResourceRequest?): Boolean =
                                forward(request?.url?.toString())
                            @Deprecated("Deprecated in Java")
                            override fun shouldOverrideUrlLoading(v: WebView?, url: String?): Boolean =
                                forward(url)
                        }
                    }
                    transport.webView = popup
                    resultMsg.sendToTarget()
                    return true
                }
            }
        }
        webViewRef = webView
        cm.removeAllCookies {
            cm.flush()
            if (isUiAlive() && webViewRef === webView) {
                setWebLoading(true)
                webView.loadUrl(entryUrl)
            }
        }
        webWrap.addView(webView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webWrap.addView(webErrOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webWrap.addView(webSweepBar, FrameLayout.LayoutParams(dp(80), dp(2), Gravity.TOP or Gravity.START))
        card.addView(webWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        card.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

        val foot = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(10))
        }
        foot.addView(dialogActionPill(tr("我已登录", "Read Cookie"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
            tryCapture(webViewRef?.url, manual = true)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(foot)

        val task = object : Runnable {
            override fun run() {
                if (captured || !isUiAlive()) return
                tryCapture(webViewRef?.url)
                if (!captured) pollHandler.postDelayed(this, 1500L)
            }
        }
        pollTask = task
        pollHandler.postDelayed(task, 1500L)

        showVipSubDialog(card) {
            captured = true
            webSweepAnim?.cancel(); webSweepAnim = null
            pollHandler.removeCallbacksAndMessages(null)
            webViewRef?.destroy()
            webViewRef = null
        }
    }





    // MARK: - Search & Data Loading

    private fun performSearch() {
        hideKeyboard()
        val q = searchEt.text.toString().trim()
        when (activeTab) {
            "online" -> {
                onlineQueryText = q
                if (q.isEmpty()) {
                    onlineSearchMode = false
                    boardQuery = ""
                    invalidateOnlineRequests()
                    keepOrLoadFirstBoardForSource()
                    return
                }
                if (q.startsWith("http://") || q.startsWith("https://")) {
                    openOnlinePlaylistFromPaste(q)
                    return
                }
                if (activeBoardIsPlaylists()) {
                    recordSearchHistory(q)
                    loadBoard(activeBoardId, q)
                    return
                }
                boardQuery = ""
                recordSearchHistory(q)
                val req = beginOnlineRequest("search", q, selectedSource, "")
                boardLoading = true
                boardLoadingMore = false
                boardHasMore = false
                boardError = null
                onlineSearchMode = true
                renderOnlineTab()
                runIo {
                    try {
                        val res = client.searchOnlineDetailed(q, req.source, 25)
                        main.post {
                            if (!isOnlineRequestActive(req)) return@post
                            boardLoading = false
                            boardError = null
                            onlineSearchMode = true
                            onlineTracks = res.tracks
                            boardRawOffset = res.tracks.size
                            if (activeTab == "online") renderOnlineTab()
                            if (res.incompleteSources.isNotEmpty()) {
                                val names = res.incompleteSources.joinToString(tr("、", ", ")) { features.sourceShortName(it) }
                                toast(tr("部分音源超时，已展示其余结果（$names）", "Some sources timed out ($names)"))
                            }
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isOnlineRequestActive(req)) return@post
                            boardLoading = false
                            boardError = e.message ?: tr("搜索失败", "Search failed")
                            if (activeTab == "online") {
                                if (onlineTracks.isNotEmpty()) toast(boardError!!, isError = true)
                                renderOnlineTab()
                            }
                        }
                    }
                }
            }
            "library" -> {
                localQueryText = q
                loadLocalPage(reset = true)
            }
            "podcast" -> {
                podcastQueryText = q
                if (q.isEmpty()) {
                    podcastSearchMode = false
                    podcastSearchResults = emptyList()
                    invalidatePodcastRequests()
                    if (features.feedIsRemote("podcast", podcastSourceMode) && podcastListFeeds.isEmpty()) loadPodcastBoard(activePodcastBoardId) else renderPodcastTab()
                    return
                }
                val req = beginPodcastRequest("search", q, podcastSourceMode, "")
                podcastSearchMode = true
                podcastLoading = true
                podcastSearchResults = emptyList()
                renderPodcastTab()
                runIo {
                    try {
                        val res = client.resolvePodcastInput(q, podcastCountry)
                        main.post {
                            if (!isPodcastRequestActive(req)) return@post
                            podcastLoading = false
                            when (res.mode) {
                                "list" -> {
                                    var added = 0
                                    for (f in res.list) if (!isPodcastSubscribed(f.url)) { userStore.togglePodcastSub(f); added++ }
                                    podcastQueryText = ""
                                    setSearchTextSilently("")
                                    podcastSearchResults = res.list
                                    toast(tr("已导入 ${res.list.size} 个播客（新增 $added 个收藏）", "Imported ${res.list.size} podcasts ($added saved)"))
                                }
                                "single" -> {
                                    val feed = res.feed ?: return@post
                                    if (!isPodcastSubscribed(feed.url)) togglePodcastSub(feed)
                                    podcastQueryText = ""
                                    setSearchTextSilently("")
                                    podcastSearchMode = false
                                    podcastSearchResults = emptyList()
                                    if (res.episodes.isNotEmpty()) {
                                        playTracks(res.episodes, pickPodcastResumeIndex(res.episodes))
                                        openNowPlaying(initialPanel = 1)
                                    }
                                }
                                else -> {
                                    userStore.recordPodcastSearch(q)
                                    podcastSearchResults = res.list
                                    if (res.list.isEmpty()) toast(tr("未发现相关播客", "No matching podcasts found"))
                                }
                            }
                            if (activeTab == "podcast") renderPodcastTab()
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isPodcastRequestActive(req)) return@post
                            podcastLoading = false
                            podcastError = e.message ?: tr("加载失败", "Load failed")
                            if (activeTab == "podcast") renderPodcastTab()
                        }
                    }
                }
            }
            "radio" -> {
                radioQueryText = q
                if (q.isEmpty()) {
                    radioSearchMode = false
                    invalidateRadioRequests()
                    renderRadioTab()
                    return
                }
                val req = beginRadioRequest("search", q, radioSourceMode, "")
                radioSearchMode = true
                radioLoading = true
                radioSearchResults = emptyList()
                renderRadioTab()
                runIo {
                    try {
                        val res = client.resolveRadioInput(q, radioCountry)
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
                            radioLoading = false
                            when (res.mode) {
                                "list" -> {
                                    res.list.forEach { userStore.addRadioSub(it) }
                                    radioQueryText = ""
                                    setSearchTextSilently("")
                                    radioSearchResults = res.list
                                    toast(tr("已导入并收藏 ${res.list.size} 个电台", "Imported & saved ${res.list.size} stations"))
                                }
                                "single" -> {
                                    val item = res.list.firstOrNull() ?: return@post
                                    userStore.addRadioSub(item)
                                    radioQueryText = ""
                                    setSearchTextSilently("")
                                    radioSearchMode = false
                                    switchTab("mine")
                                    mineMode = "radio"
                                    userStore.setMineTab("radio")
                                    renderMineTab()
                                    toast(tr("已添加电台：${item.title}", "Added radio: ${item.title}"))
                                    return@post
                                }
                                else -> {
                                    userStore.recordRadioSearch(q)
                                    radioSearchResults = res.list
                                    if (res.list.isEmpty()) toast(tr("未发现相关电台", "No matching stations found"))
                                }
                            }
                            if (activeTab == "radio") renderRadioTab()
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
                            radioLoading = false
                            radioError = e.message ?: tr("加载失败", "Load failed")
                            if (activeTab == "radio") {
                                if (displayedTracks.isNotEmpty()) toast(radioError!!, isError = true)
                                renderRadioTab()
                            }
                        }
                    }
                }
            }
        }
    }

    private fun keepOrLoadFirstBoardForSource() {
        val visible = if (selectedSource.isEmpty()) boards else boards.filter { it.source == selectedSource }
        if (visible.any { it.id == activeBoardId }) {
            loadBoard(activeBoardId)
        } else {
            visible.firstOrNull()?.let { loadBoard(it.id) } ?: renderOnlineTab()
        }
    }

    private fun exitSearchMode(tab: String) {
        val was = when (tab) {
            "online" -> onlineSearchMode.also { onlineSearchMode = false; if (it) onlineQueryText = "" }
            "podcast" -> podcastSearchMode.also { podcastSearchMode = false; if (it) podcastQueryText = "" }
            "radio" -> radioSearchMode.also { radioSearchMode = false; if (it) radioQueryText = "" }
            else -> false
        }
        if (was && activeTab == tab) setSearchTextSilently("")
    }

    private fun loadBoard(boardId: String, query: String = "") {
        activeBoardId = boardId
        if (query.isEmpty()) exitSearchMode("online") else onlineSearchMode = false
        boardQuery = query
        boardLoadingMore = false
        boardLoading = true
        boardError = null
        val req = beginOnlineRequest("board", query, selectedSource, boardId)
        renderOnlineTab()
        runIo {
            try {
                val res = client.fetchBoardTracksPage(boardId, BOARD_PAGE_SIZE, 0, query)
                val rawList = res.tracks
                main.post {
                    if (!isOnlineRequestActive(req)) return@post
                    boardLoading = false
                    boardError = null
                    onlineTracks = rawList.distinctBy { it.key }
                    boardRawOffset = rawList.size
                    boardHasMore = res.hasMore && boardRawOffset < 500
                    if (activeTab == "online") renderOnlineTab()
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isOnlineRequestActive(req)) return@post
                    boardLoading = false
                    boardHasMore = false
                    boardError = e.message ?: tr("加载失败", "Load failed")
                    if (activeTab == "online") {
                        if (onlineTracks.isNotEmpty()) toast(boardError!!, isError = true)
                        renderOnlineTab()
                    }
                }
            }
        }
    }

    private fun loadMoreBoard() {
        if (onlineSearchMode || !boardHasMore || boardLoadingMore || activeBoardId.isEmpty() || boardRawOffset >= 500) return
        val baseReq = activeOnlineReq ?: return
        if (baseReq.mode != "board" || baseReq.targetId != activeBoardId || baseReq.source != selectedSource) return
        val bid = activeBoardId
        val offset = boardRawOffset
        val q = boardQuery
        boardLoadingMore = true
        syncLoadMoreFooter()
        runIo {
            try {
                val res = client.fetchBoardTracksPage(bid, BOARD_PAGE_SIZE, offset, q)
                val page = res.tracks
                main.post {
                    if (!isOnlineRequestActive(baseReq)) return@post
                    boardLoadingMore = false
                    val existing = onlineTracks.mapTo(HashSet()) { it.key }
                    val fresh = page.filter { existing.add(it.key) }
                    onlineTracks = onlineTracks + fresh
                    // 服务端翻页偏移记原始返回数，不按去重后条数
                    boardRawOffset += page.size
                    boardHasMore = res.hasMore && page.isNotEmpty() && boardRawOffset < 500
                    if (activeTab == "online") {
                        displayedTracks = onlineTracks
                        updateHeaderActions()
                        notifyAdapterPreservingFocus(trackAdapter)
                        syncLoadMoreFooter()
                    }
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isOnlineRequestActive(baseReq)) return@post
                    boardLoadingMore = false
                    syncLoadMoreFooter()
                    toast(tr("加载更多榜单失败：${e.message}", "Failed to load more: ${e.message}"), isError = true)
                }
            }
        }
    }


    private fun recordSearchHistory(query: String) {
        userStore.recordSearch(query).onFailure {
            toast(tr("保存搜索历史失败：${it.message}", "Failed to save search history: ${it.message}"), isError = true)
        }
    }

    private fun currentSearchHistory(): List<String> = when (activeTab) {
        "online" -> userStore.getSearchHistory()
        "podcast" -> userStore.getPodcastHistory()
        "radio" -> userStore.getRadioHistory()
        else -> emptyList()
    }

    private fun clearActiveSearchHistory() {
        when (activeTab) {
            "podcast" -> userStore.clearPodcastHistory()
            "radio" -> userStore.clearRadioHistory()
            "online" -> userStore.clearSearchHistory().onFailure {
                toast(tr("清空搜索历史失败：${it.message}", "Failed to clear search history: ${it.message}"), isError = true)
            }
        }
    }

    /** 对齐 Web / macOS / iOS：搜索框为空聚焦或点击时下拉展示历史关键词与「清空历史」，不抢占输入焦点。 */
    private fun showSearchHistoryDropdown(allowNonTouch: Boolean = false) {
        if (!isUiAlive() || (!allowNonTouch && !searchEt.isInTouchMode) || searchBarBox.visibility != View.VISIBLE || searchEt.text.toString().isNotEmpty()) return
        if (searchHistoryPopupOpen && activeDropdown?.isShowing == true) return
        val history = currentSearchHistory()
        if (history.isEmpty()) return
        val entries = ArrayList<DropEntry>(history.size + 4)
        if (allowNonTouch) {
            entries.add(DropEntry(tr("直接输入关键词", "Type keyword")) {
                searchEt.requestFocus()
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? android.view.inputmethod.InputMethodManager
                imm?.showSoftInput(searchEt, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
            })
            entries.add(DropEntry("", isDivider = true))
        }
        for (kw in history) {
            entries.add(DropEntry(kw, icon = MuzikoIcons.Kind.CLOCK) {
                setSearchTextSilently(kw)
                performSearch()
            })
        }
        entries.add(DropEntry("", isDivider = true))
        entries.add(DropEntry(tr("清空历史", "Clear history"), icon = MuzikoIcons.Kind.TRASH, muted = true) {
            clearActiveSearchHistory()
        })
        showDropdownPopup(searchFieldBox, entries, alignRight = false, focusable = allowNonTouch, matchAnchorWidth = true)
        searchHistoryPopupOpen = true
    }


    private fun isPodcastSubscribed(url: String): Boolean = userStore.isPodcastSubscribed(url)

    private fun togglePodcastSub(feed: PodcastFeed) {
        userStore.togglePodcastSub(feed)
            .onSuccess { nowSubscribed ->
                toast(if (nowSubscribed) tr("已订阅：${feed.name}", "Followed: ${feed.name}") else tr("已取消订阅：${feed.name}", "Unfollowed: ${feed.name}"))
            }
            .onFailure { e -> toast(tr("保存订阅失败：${e.message}", "Failed to save subscription: ${e.message}"), isError = true) }
    }

    private fun loadPodcastBoard(genreId: String) {
        activePodcastBoardId = genreId
        exitSearchMode("podcast")
        podcastSearchResults = emptyList()
        val req = beginPodcastRequest("board", "", podcastSourceMode, genreId)
        podcastLoading = true
        podcastError = null
        podcastListFeeds = emptyList()
        renderPodcastTab()
        runIo {
            try {
                val res = client.fetchPodcastBoards(genre = genreId, limit = 20, country = podcastCountry)
                main.post {
                    if (!isPodcastRequestActive(req)) return@post
                    podcastLoading = false
                    podcastError = null
                    if (res.boards.isNotEmpty()) podcastBoards = res.boards
                    podcastListFeeds = res.feeds
                    loadedTabs.add("podcast")
                    if (activeTab == "podcast") renderPodcastTab()
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isPodcastRequestActive(req)) return@post
                    podcastLoading = false
                    podcastError = e.message ?: tr("加载失败", "Load failed")
                    if (podcastListFeeds.isEmpty()) loadedTabs.remove("podcast")
                    if (activeTab == "podcast") {
                        if (podcastListFeeds.isNotEmpty()) toast(podcastError!!, isError = true)
                        renderPodcastTab()
                    }
                }
            }
        }
    }

    private fun enterPodcastChannel(feed: PodcastFeed, openQueue: Boolean = true) {
        val eng = playerService?.engine
        val cur = eng?.currentTrack
        if (cur != null && cur.kind == "podcast" && cur.feedUrl.isNotEmpty() && cur.feedUrl == feed.url && eng.queue.size > 1 && eng.queue.all { it.kind == "podcast" && it.feedUrl == feed.url }) {
            if (openQueue) openNowPlaying(initialPanel = 1) else eng.togglePlayPause()
            return
        }
        val req = beginPodcastRequest("episodes", "", podcastSourceMode, feed.url.ifEmpty { feed.id })
        loadingPodcastUrl = feed.url
        podcastFeedAdapter.notifyDataSetChanged()
        val podSrc = if (feed.id == "sub") "my" else podcastSourceMode
        val podCountry = if (podSrc == features.feedRegionId("podcast")) podcastCountry else ""
        runIo {
            try {
                val eps = client.fetchPodcastEpisodes(feed).map { ep ->
                    ep.copy(
                        source = ep.source.ifEmpty { podSrc },
                        country = ep.country.ifEmpty { podCountry },
                        feedUrl = feed.url,
                        feedName = feed.name.ifEmpty { ep.artist }
                    )
                }
                main.post {
                    if (!isPodcastRequestActive(req)) return@post
                    loadingPodcastUrl = null
                    podcastFeedAdapter.notifyDataSetChanged()
                    if (eps.isEmpty()) {
                        podcastListFeeds = podcastListFeeds.filterNot { it.url == feed.url }
                        podcastFeeds = podcastFeeds.filterNot { it.url == feed.url }
                        if (activeTab == "podcast") renderPodcastTab()
                        toast(tr("该播客暂无内容，已隐藏", "No episodes found, hidden"))
                        return@post
                    }
                    playTracks(eps, pickPodcastResumeIndex(eps))
                    if (openQueue) openNowPlaying(initialPanel = 1)
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isPodcastRequestActive(req)) return@post
                    loadingPodcastUrl = null
                    podcastFeedAdapter.notifyDataSetChanged()
                    toast(e.message ?: tr("网络请求失败", "Network request failed"), isError = true)
                }
            }
        }
    }

    private fun isPodcastEpisodeFinished(ep: TrackItem): Boolean = playedKeys.contains(ep.key)


    private fun enterPlaylist(pl: TrackItem, openQueue: Boolean = true) {
        val eng = playerService?.engine
        if (activePlaylistQueueKey == pl.key && eng != null && eng.queue.isNotEmpty()) {
            if (openQueue) openNowPlaying(initialPanel = 1) else eng.togglePlayPause()
            return
        }
        if (pl.source == "_local") {
            val localPl = playlists.firstOrNull { it.id == pl.rid } ?: return
            if (localPl.items.isEmpty()) { toast(tr("歌单还是空的", "Playlist is empty")); return }
            playTracks(sortByPref(localPl.items, { it.title }, { it.artist }), 0)
            activePlaylistQueueKey = pl.key
            activeLocalPlaylistId = localPl.id
            activeQueueTitle = localPl.name
            if (openQueue) openNowPlaying(initialPanel = 1)
            return
        }
        if (loadingPlaylistKey == pl.key) return
        loadingPlaylistKey = pl.key
        trackAdapter.notifyDataSetChanged()
        runIo {
            try {
                val (detailPl, rawTracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 100, offset = 0)
                main.post {
                    if (loadingPlaylistKey == pl.key) loadingPlaylistKey = null
                    trackAdapter.notifyDataSetChanged()
                    val tracks = sortByPref(rawTracks, { it.title }, { it.artist })
                    if (tracks.isEmpty()) { toast(tr("歌单暂无可播放曲目", "Playlist has no playable tracks")); return@post }
                    playTracks(tracks, 0)
                    activePlaylistQueueKey = pl.key
                    activeQueueTitle = pl.title.ifEmpty { detailPl.title }
                    if (openQueue) openNowPlaying(initialPanel = 1)
                }
            } catch (e: Throwable) {
                main.post {
                    if (loadingPlaylistKey == pl.key) loadingPlaylistKey = null
                    trackAdapter.notifyDataSetChanged()
                    toast(tr("加载歌单失败：${e.message}", "Failed to load playlist: ${e.message}"), isError = true)
                }
            }
        }
    }

    private fun openOnlinePlaylistFromPaste(input: String) {
        toast(tr("正在解析歌单链接...", "Resolving playlist link..."))
        runIo {
            try {
                val (pl, tracks) = client.fetchOnlinePlaylistDetail(input = input, limit = 100, offset = 0)
                main.post {
                    if (tracks.isEmpty()) {
                        toast(tr("未解析到歌单曲目", "No tracks found in playlist"), isError = true)
                        return@post
                    }
                    playTracks(tracks, 0)
                    activePlaylistQueueKey = pl.key
                    activeQueueTitle = pl.title
                    openNowPlaying(initialPanel = 1)
                }
            } catch (e: Throwable) {
                main.post {
                    toast(tr("解析歌单失败：${e.message}", "Failed to resolve playlist: ${e.message}"), isError = true)
                }
            }
        }
    }

    private fun importOnlinePlaylistAsLocal(pl: TrackItem) {
        toast(tr("正在导入歌单「${pl.title}」...", "Importing \"${pl.title}\"..."))
        runIo {
            try {
                val (_, tracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 200, offset = 0)
                if (tracks.isEmpty()) {
                    main.post { toast(tr("歌单暂无可导入曲目", "No tracks to import")) }
                    return@runIo
                }
                val created = userStore.createPlaylist(pl.title).getOrThrow()
                userStore.addTracksToPlaylist(created.id, tracks)
                main.post {
                    toast(tr("已导入「${created.name}」（${tracks.size} 首）", "Imported \"${created.name}\" (${tracks.size} tracks)"))
                }
            } catch (e: Throwable) {
                main.post { toast(tr("导入歌单失败：${e.message}", "Import failed: ${e.message}"), isError = true) }
            }
        }
    }

    private fun pushPlaylist(targetSource: String, name: String? = null, rawItems: List<TrackItem>? = null, dir: String = "", fromSource: String = "", fromId: String = "") {
        if (libPushing) return
        val tracks = rawItems?.let { syncableTracks(it) } ?: emptyList()
        if (rawItems != null && tracks.isEmpty()) {
            toast(tr("歌单内没有可推送的曲目", "No pushable tracks in playlist"))
            return
        }
        libPushing = true
        val label = features.sourceShortName(targetSource)
        toast(tr("正在推至$label…", "Pushing to $label…"), persist = true)
        var lastMsg = ""
        val poll = object : Runnable {
            override fun run() {
                if (!libPushing || isFinishing || isDestroyed) return
                runIo {
                    val m = client.fetchExportProgress(targetSource)
                    main.post {
                        if (libPushing && !isFinishing && !isDestroyed) {
                            if (m.isNotEmpty() && m != lastMsg) { lastMsg = m; toast(m, persist = true) }
                            main.postDelayed(this, 800)
                        }
                    }
                }
            }
        }
        main.postDelayed(poll, 800)
        runIo {
            try {
                val msg = client.exportPlaylist(targetSource, name = name ?: "", tracks = tracks, dir = dir, fromSource = fromSource, fromId = fromId)
                main.post {
                    main.removeCallbacks(poll)
                    libPushing = false
                    cloudPlaylists.remove(targetSource)
                    toast(msg.ifEmpty { tr("已推至$label", "Pushed to $label") }, persist = true)
                }
            } catch (e: Throwable) {
                main.post {
                    main.removeCallbacks(poll)
                    libPushing = false
                    toast(tr("${if (rawItems != null || fromId.isNotEmpty()) "推送歌单" else "推送曲库"}失败：${e.message}", "Push failed: ${e.message}"), isError = true, persist = true)
                }
            }
        }
    }

    private fun loadCloudPlaylists(source: String, refresh: Boolean = false) {
        if (source.isEmpty() || features.readOnly || cloudPlLoading.contains(source)) return
        cloudPlLoading.add(source)
        runIo {
            val res = runCatching { client.fetchOnlinePlaylists(source = source, mine = true, limit = 50, offset = 0, refresh = refresh).tracks }
            main.post {
                cloudPlLoading.remove(source)
                cloudPlaylists[source] = res.getOrDefault(emptyList())
                res.exceptionOrNull()?.message?.takeIf { it.isNotEmpty() }?.let { toast(it, isError = true) }
                if (activeTab == "mine" && mineMode == "cloud:$source") renderMineTab()
            }
        }
    }

    private fun showOnlinePlaylistContextMenu(anchor: View, pl: TrackItem, alignRight: Boolean = true) {
        val isLibDir = pl.source == "_libdir"
        val items = ArrayList<DropEntry>()
        items.add(DropEntry(tr("立即播放", "Play Now"), icon = MuzikoIcons.Kind.PLAY) { enterPlaylist(pl, openQueue = false) })
        val localPl = if (pl.source == "_local") playlists.firstOrNull { it.id == pl.rid } else null
        if (!isLibDir && features.canWriteLibrary && (localPl == null || localPl.items.any { it.isDownloadable })) {
            items.add(DropEntry(tr("下载歌单", "Download Playlist"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                val dlDir = tr("歌单", "Playlists") + "/" + (localPl?.name ?: pl.title)
                if (localPl != null) enqueueDownloads(localPl.items, dlDir)
                else runIo {
                    try {
                        val (_, tracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 200, offset = 0)
                        main.post { enqueueDownloads(tracks, dlDir) }
                    } catch (e: Throwable) { main.post { toast(tr("下载歌单失败：${e.message}", "Download failed: ${e.message}"), isError = true) } }
                }
            })
        }
        fun addPush(srcs: List<String>, onPick: (String) -> Unit) {
            if (srcs.isEmpty()) return
            items.add(DropEntry("", isDivider = true))
            for (s in srcs) items.add(DropEntry(tr("推至${features.sourceShortName(s)}", "Push ${features.sourceShortName(s)}"), icon = MuzikoIcons.Kind.EXT) { onPick(s) })
        }
        if (localPl != null) {
            if (!libPushing && syncableTracks(localPl.items).isNotEmpty()) addPush(exportablePlaylistSources()) { pushPlaylist(it, name = localPl.name, rawItems = localPl.items) }
            items.add(DropEntry("", isDivider = true))
            items.add(DropEntry(tr("重新命名", "Rename"), icon = MuzikoIcons.Kind.EDIT) { showRenamePlaylistDialog(localPl) })
            items.add(DropEntry(tr("删除歌单", "Delete"), destructive = true, icon = MuzikoIcons.Kind.TRASH) { confirmDeletePlaylist(localPl) })
        } else if (isLibDir) {
            if (!isPodcastDir(pl.rid) && !libPushing) addPush(exportablePlaylistSources()) { pushPlaylist(it, dir = pl.rid) }
        } else {
            items.add(DropEntry(tr("存为歌单", "Save as Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) { importOnlinePlaylistAsLocal(pl) })
            if (!libPushing) addPush(exportablePlaylistSources().filter { it != pl.source }) { pushPlaylist(it, name = pl.title, fromSource = pl.source, fromId = pl.rid) }
        }
        showDropdownPopup(anchor, items, alignRight = alignRight)
    }

    private fun playTracks(list: List<TrackItem>, index: Int) {
        requestNotificationPermOnce()
        val eng = playerService?.engine ?: return
        val playable = ArrayList<TrackItem>(list.size)
        var targetIdx = 0
        for (i in list.indices) {
            val item = list[i]
            if (item.kind == "playlist" || item.kind == "podcast_feed") continue
            if (i == index) targetIdx = playable.size
            playable.add(item)
        }
        val track = playable.getOrNull(targetIdx) ?: return
        activePlaylistQueueKey = null
        activeLocalPlaylistId = ""
        activeQueueTitle = ""
        queueSortMode = ""
        val savedSec = userStore.getProgressSec(track.key)
        val resumeMs = if (savedSec > 5.0) (savedSec * 1000.0).toInt() else 0
        eng.playList(playable, targetIdx, resumeMs)
        if (resumeMs > 5000) toast(tr("已自动续播至 ${formatSec(resumeMs / 1000)}", "Resumed at ${formatSec(resumeMs / 1000)}"))
    }

    private fun podcastFeedOf(track: TrackItem): PodcastFeed? = if (track.kind == "podcast" && track.feedUrl.isNotEmpty()) {
        PodcastFeed(track.feedUrl, track.feedName.ifEmpty { track.artist.ifEmpty { track.title } }, "", track.feedUrl, track.pic, track.source)
    } else null

    private fun isTrackFavorited(track: TrackItem): Boolean =
        if (track.kind == "radio") userStore.isRadioSubscribed(track) else userStore.isFavorite(track.key)

    private fun toggleFavorite(track: TrackItem) {
        runIo {
            val res = if (track.kind == "radio") userStore.toggleRadioSub(track) else userStore.toggleFavorite(track)
            main.post {
                res.onSuccess { nowFav ->
                    val label = if (track.kind == "radio") tr("电台", " radio") else ""
                    toast(if (nowFav) tr("已收藏${label}：${track.title}", "Favorited${label}: ${track.title}") else tr("已取消收藏${label}：${track.title}", "Removed favorite${label}: ${track.title}"))
                }.onFailure { e ->
                    toast(tr("保存收藏失败：${e.message}", "Favorite failed: ${e.message}"), isError = true)
                }
            }
        }
    }

    private fun removeFromQueueSync(index: Int) {
        val eng = playerService?.engine ?: return
        val removed = eng.queue.getOrNull(index)
        activeQueueTitle = ""
        eng.removeFromQueue(index)
        val pid = activeLocalPlaylistId
        if (pid.isNotEmpty() && removed != null) runIo { userStore.removeFromPlaylist(pid, removed.key) }
    }

    private fun sortQueue(mode: String) {
        if (mode.isEmpty()) { queueSortMode = ""; return }
        val eng = playerService?.engine ?: return
        if (eng.queue.size <= 1) return
        val sorted = sortByPref(eng.queue, { it.title }, { it.artist }, mode)
        if (eng.reorderQueue(sorted)) {
            activePlaylistQueueKey = null
            activeQueueTitle = ""
            queueSortMode = mode
            toast(tr("队列已排序：${sortLabel(mode)}", "Queue: ${sortLabel(mode)}"))
        }
    }

    private fun openNowPlaying(initialPanel: Int = 0) {
        val eng = playerService?.engine ?: return
        if (eng.currentTrack == null && eng.queue.isEmpty()) return
        nowPlayingDialog?.dismiss()
        val prevFocus = currentFocus
        nowPlayingDialog = NowPlayingDialog(
            ctx = this,
            engine = eng,
            themeProvider = { currentTheme },
            isFavorite = { isTrackFavorited(it) },
            onToggleFavorite = { toggleFavorite(it) },
            onAddToPlaylist = { showPickOrCreatePlaylistDialog(it) },
            onToast = { toast(it) },
            onDownload = if (features.canWriteLibrary) ({ track: TrackItem -> enqueueDownloads(listOf(track)) }) else null,
            onDeleteLocal = if (features.canWriteLibrary) ({ track: TrackItem -> confirmDeleteLocalTrack(track) }) else null,
            onBatchDownloadQueue = if (features.canWriteLibrary) ({ enqueueDownloads(eng.queue) }) else null,
            onSaveQueuePlaylist = { showCreatePlaylistDialog(eng.queue.filter { it.kind != "radio" && it.kind != "podcast" }, suggestedQueuePlaylistName()) },
            onShowTrackInfo = { showTrackInfoDialog(it) },
            onQueueItemLongClick = { anchor, pos -> showTrackContextMenu(anchor, -1, pos) },
            onRemoveFromQueue = { removeFromQueueSync(it) },
            onQueueCleared = { activeQueueTitle = ""; queueSortMode = "" },
            queueSortMode = { queueSortMode },
            onSortQueue = { sortQueue(it) },
            initialPanel = initialPanel
        ).also {
            it.setOnDismissListener {
                restoreListFocusPending = true
                if (prevFocus != null && prevFocus.isAttachedToWindow && prevFocus.isFocusable) {
                    prevFocus.post { prevFocus.requestFocus() }
                } else {
                    restoreFocusAfterRefresh()
                }
            }
            it.show()
        }
    }

    private fun confirmDeleteLocalTrack(track: TrackItem) {
        val rel = track.localFile
        if (rel.isEmpty() || !features.canWriteLibrary) return
        showConfirmDialog(
            tr("删除曲目", "Delete Track"),
            tr("确定永久删除「${track.title}」？此操作不可撤销。", "Permanently delete \"${track.title}\"? This cannot be undone."),
            tr("删除", "Delete"),
            currentTheme
        ) {
            runIo {
                try {
                    client.deleteLocalTrack(rel)
                    main.post {
                        playerService?.engine?.let { eng ->
                            val idx = eng.queue.indexOfFirst { it.key == track.key }
                            if (idx >= 0) { activeQueueTitle = ""; eng.removeFromQueue(idx) }
                        }
                        nowPlayingDialog?.takeIf { it.isShowing }?.refresh()
                        loadedTabs.remove("library")
                        localDirs = emptyList()
                        localDirCounts = emptyMap()
                        loadLocalPage(reset = true)
                        toast(tr("已删除：${track.title}", "Deleted: ${track.title}"))
                    }
                } catch (e: Throwable) {
                    main.post {
                        toast(tr("删除失败：${e.message}", "Delete failed: ${e.message}"), isError = true)
                    }
                }
            }
        }
    }

    private fun formatSpeed(r: Float): String = "${r}x"

    private fun updateMiniPlayer() {
        val th = currentTheme
        val eng = playerService?.engine
        val track = eng?.currentTrack
        val prevVis = miniBar.visibility
        miniBar.visibility = View.VISIBLE
        if (prevVis != View.VISIBLE) syncDockLayout()
        val mode = eng?.playMode ?: PlayMode.LIST
        val sleepMins = eng?.sleepTimerMinutes ?: 0
        fun syncLoopSleep() {
            val modeKind = when (mode) {
                PlayMode.SINGLE -> MuzikoIcons.Kind.MODE_SINGLE
                PlayMode.SHUFFLE -> MuzikoIcons.Kind.MODE_SHUFFLE
                PlayMode.ORDER -> MuzikoIcons.Kind.MODE_ORDER
                PlayMode.LIST -> MuzikoIcons.Kind.MODE_LIST
            }
            miniLoopBtn.setImageDrawable(MuzikoIcons.drawable(modeKind, if (mode != PlayMode.LIST) th.accent else th.text2, dp(18)))
            miniSleepBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.SLEEP, if (sleepMins > 0) th.accent else th.text2, dp(18)))
        }
        if (track == null) {
            val idleSig = "idle|${th.id}|$mode|$sleepMins"
            if (idleSig != lastMiniVisualSig) {
                lastMiniVisualSig = idleSig; lastMiniPosSec = -1; lastMiniDurSec = -2
                syncBreathing(miniPlayBtn, loadingPodcastUrl != null)
                miniTitle.text = tr("未在播放", "Not Playing")
                miniSub.text = tr("独乐乐 · 不如众乐乐", "One World · One Rhythm")
                miniSub.setTextColor(th.text2)
                miniLiveBadge.visibility = View.GONE
                miniProgressRow.visibility = View.VISIBLE
                miniElapsedTv.text = "00:00"
                miniDurationTv.text = "00:00"
                miniProgress.progress = 0
                bindHeartIcon(miniFavBtn, false, th, sizeDp = 19)
                for (v in listOf(miniFavBtn, miniPrevBtn, miniNextBtn, miniLyricBtn, miniSpeedBtn)) { v.isEnabled = false; v.alpha = 0.38f }
                miniLyricBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.LYRICS, th.text2, dp(18)))
                miniSpeedBtn.text = "1.0x"; miniSpeedBtn.setTextColor(th.text2)
                syncLoopSleep()
                miniPlayBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PLAY, th.accentFg, dp(18)))
                miniPlayBtn.isEnabled = true
                miniPlayBtn.alpha = 1f
                miniPlayBtn.contentDescription = tr("播放当前列表", "Play current list")
                ImageLoader.loadWithFallback("", miniCover, { MuzikoIcons.drawable(MuzikoIcons.Kind.LIBRARY, th.text3, dp(18)) })
            }
            return
        }
        val canFav = track.kind != "podcast" || track.feedUrl.isNotEmpty()
        miniFavBtn.visibility = if (canFav) View.VISIBLE else View.GONE
        val isFav = canFav && isTrackFavorited(track)
        val hasLrc = track.supportsLyrics && eng.lyrics.isNotEmpty()
        val visualSig = "${track.key}|${track.pic}|${track.isLive}|${eng.isPlaying}|${eng.isBuffering}|${eng.isProxied}|$isFav|$mode|${eng.playbackSpeed}|$sleepMins|$hasLrc|${th.id}"
        if (visualSig != lastMiniVisualSig) {
            miniPlayBtn.isEnabled = true
            miniPlayBtn.alpha = 1f
            miniPlayBtn.contentDescription = tr("播放 / 暂停", "Play / Pause")
            lastMiniVisualSig = visualSig; lastMiniPosSec = -1; lastMiniDurSec = -2
            miniTitle.text = track.title
            miniSub.text = track.playerSubtitle + if (eng.isProxied) " · ${tr("代理", "Proxy")}" else ""
            miniSub.setTextColor(th.text2)
            miniLiveBadge.visibility = if (track.isLive) View.VISIBLE else View.GONE
            miniProgressRow.visibility = if (track.isLive) View.GONE else View.VISIBLE
            for (v in listOf(miniFavBtn, miniPrevBtn, miniNextBtn)) { v.isEnabled = true; v.alpha = 1f }
            syncLoopSleep()
            miniSpeedBtn.text = if (track.isLive) "1.0x" else formatSpeed(eng.playbackSpeed)
            miniSpeedBtn.isEnabled = !track.isLive
            miniSpeedBtn.alpha = if (track.isLive) 0.38f else 1f
            miniSpeedBtn.setTextColor(if (!track.isLive && kotlin.math.abs(eng.playbackSpeed - 1.0f) > 0.05f) th.accent else th.text2)
            miniLyricBtn.isEnabled = track.supportsLyrics
            miniLyricBtn.alpha = if (track.supportsLyrics) 1f else 0.38f
            miniLyricBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.LYRICS, if (hasLrc) th.accent else th.text2, dp(18)))
            bindHeartIcon(miniFavBtn, isFav, th, sizeDp = 18)
            val showPause = eng.isPlaying || eng.isBuffering
            miniPlayBtn.setImageDrawable(
                MuzikoIcons.drawable(
                    if (showPause) MuzikoIcons.Kind.PAUSE else MuzikoIcons.Kind.PLAY,
                    th.accentFg,
                    dp(18)
                )
            )
            syncBreathing(miniPlayBtn, eng.isBuffering || loadingPodcastUrl != null)
            val fallbackKind = when (track.kind) {
                "podcast" -> MuzikoIcons.Kind.PODCAST
                "radio" -> MuzikoIcons.Kind.RADIO
                else -> MuzikoIcons.Kind.LIBRARY
            }
            ImageLoader.loadWithFallback(track.pic, miniCover, { MuzikoIcons.drawable(fallbackKind, th.text3, dp(18)) })
        }
        if (nowPlayingDialog?.isShowing == true) return
        if (!track.isLive) {
            val posSec = (eng.currentPositionMs / 1000).coerceAtLeast(0)
            val durSec = if (eng.durationMs > 0) eng.durationMs / 1000 else -1
            if (posSec != lastMiniPosSec) { lastMiniPosSec = posSec; miniElapsedTv.text = formatSec(posSec) }
            if (durSec != lastMiniDurSec) { lastMiniDurSec = durSec; miniDurationTv.text = if (durSec >= 0) formatSec(durSec) else "--:--" }
            miniProgress.progress = if (eng.durationMs > 0) {
                ((eng.currentPositionMs.toLong() * 1000L) / eng.durationMs).toInt().coerceIn(0, 1000)
            } else 0
        }
    }

    // MARK: - 曲目行（对标 Web / Apple：VIP 胶囊 + 收藏 ♡ + 加队列 ＋/✓ + 播放 ▶，自建歌单保留 ✕）

    private val collStackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)

    private fun blendOpaque(base: Int, fg: Int, alpha: Float): Int {
        val a = alpha.coerceIn(0f, 1f)
        val inv = 1f - a
        val r = (Color.red(base) * inv + Color.red(fg) * a + 0.5f).toInt().coerceIn(0, 255)
        val g = (Color.green(base) * inv + Color.green(fg) * a + 0.5f).toInt().coerceIn(0, 255)
        val b = (Color.blue(base) * inv + Color.blue(fg) * a + 0.5f).toInt().coerceIn(0, 255)
        return Color.rgb(r, g, b)
    }

    private class CoverBoxView(ctx: Context, private val paint: android.graphics.Paint) : FrameLayout(ctx) {
        private var card1Color = 0
        private var card2Color = 0
        private var gapColor = 0
        fun setStackColors(c1: Int, c2: Int, gap: Int) {
            if (card1Color == c1 && card2Color == c2 && gapColor == gap) return
            card1Color = c1; card2Color = c2; gapColor = gap
            setWillNotDraw(c1 == 0)
            invalidate()
        }
        override fun onDraw(canvas: android.graphics.Canvas) {
            if (card1Color == 0) return
            val w = width.toFloat()
            val d = resources.displayMetrics.density
            paint.color = card2Color
            canvas.drawRoundRect(8f * d, 0f, w - 8f * d, 14f * d, 6f * d, 6f * d, paint)
            paint.color = gapColor
            canvas.drawRoundRect(8f * d, 1.8f * d, w - 8f * d, 15.8f * d, 6f * d, 6f * d, paint)
            paint.color = card1Color
            canvas.drawRoundRect(4f * d, 3.0f * d, w - 4f * d, 18f * d, 8f * d, 8f * d, paint)
            paint.color = gapColor
            canvas.drawRoundRect(4f * d, 5.2f * d, w - 4f * d, 20.2f * d, 8f * d, 8f * d, paint)
        }
    }

    private class TrackRowHolder(
        val coverBox: CoverBoxView,
        val cover: ImageView,
        val spinScrim: FrameLayout,
        val titleTv: TextView,
        val subTv: TextView,
        val vipTv: TextView,
        val tagTv: TextView,
        val qIv: ImageView
    ) {
        var rowBgKey: Long = 0L
        var coverBgKey: Int = 0
        var vipBgKey: Int = 0
        var tagBgKey: Int = 0
        var qColorKey: Int = 0
    }

    private fun createTrackRowView(): LinearLayout {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            setPadding(dp(10), dp(3), dp(8), dp(3))
        }
        val coverBox = CoverBoxView(this, collStackPaint)
        val cover = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER_CROP; clipToOutline = true }
        coverBox.addView(cover, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER_VERTICAL))
        val spinScrim = FrameLayout(this).apply {
            setBackgroundColor(0x70000000)
            visibility = View.GONE
            addView(ProgressBar(this@PlayerActivity, null, android.R.attr.progressBarStyleSmall).apply {
                indeterminateTintList = android.content.res.ColorStateList.valueOf(0xFFFFFFFF.toInt())
            }, FrameLayout.LayoutParams(dp(18), dp(18), Gravity.CENTER))
        }
        coverBox.addView(spinScrim, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER_VERTICAL))
        row.addView(coverBox, LinearLayout.LayoutParams(dp(44), dp(58)).apply { rightMargin = dp(11) })

        val titleTv = TextView(this).apply { textSize = 14.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val subTv = TextView(this).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; addView(titleTv); addView(subTv) }
        row.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val vipTv = TextView(this).apply { textSize = 10f; setTypeface(null, Typeface.BOLD); setPadding(dp(6), dp(2), dp(6), dp(2)); visibility = View.GONE }
        row.addView(vipTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
        val tagTv = TextView(this).apply { textSize = 10.5f; setTypeface(null, Typeface.BOLD); setPadding(dp(7), dp(2), dp(7), dp(2)); visibility = View.GONE }
        row.addView(tagTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
        val qIv = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER; alpha = 0.75f; contentDescription = tr("更多操作", "More") }
        row.addView(qIv, LinearLayout.LayoutParams(dp(36), dp(36)))
        row.tag = TrackRowHolder(coverBox, cover, spinScrim, titleTv, subTv, vipTv, tagTv, qIv)
        return row
    }

    private fun bindTrackRow(row: LinearLayout, item: TrackItem, position: Int, feed: PodcastFeed? = null) {
        val th = currentTheme
        val h = row.tag as TrackRowHolder
        val isPl = item.kind == "playlist"
        val isFeed = item.kind == "podcast_feed" && feed != null
        val isColl = isPl || isFeed
        val eng = playerService?.engine
        val active = when {
            isFeed -> eng?.currentTrack?.kind == "podcast" && feed!!.url.isNotEmpty() && eng.currentTrack?.feedUrl == feed.url
            isPl -> activePlaylistQueueKey == item.key && eng?.currentTrack != null
            else -> eng?.currentTrack?.key == item.key
        }
        val rowBg = if (active) th.accentSoft else th.card
        val rowBgKey = (rowBg.toLong() shl 32) or (th.accent.toLong() and 0xFFFFFFFFL)
        if (h.rowBgKey != rowBgKey) { h.rowBgKey = rowBgKey; row.background = focusableBg(rowBg, dp(14), th.accent) }
        if (h.coverBgKey != th.cardHover) {
            h.coverBgKey = th.cardHover
            h.cover.background = roundRect(th.cardHover, dp(10))
        }
        if (isColl) {
            val gapBg = if (active) blendOpaque(th.card, th.accentSoft, Color.alpha(th.accentSoft) / 255f) else th.card
            h.coverBox.setStackColors(blendOpaque(gapBg, th.text2, 0.36f), blendOpaque(gapBg, th.text2, 0.20f), gapBg)
        } else {
            h.coverBox.setStackColors(0, 0, 0)
        }
        val fallbackKind = when (item.kind) {
            "podcast", "podcast_feed" -> MuzikoIcons.Kind.PODCAST
            "radio" -> MuzikoIcons.Kind.RADIO
            else -> MuzikoIcons.Kind.LIBRARY
        }
        ImageLoader.loadWithFallback(item.pic, h.cover, { MuzikoIcons.drawable(fallbackKind, th.text3, dp(18)) })
        h.spinScrim.visibility = if (isFeed && feed!!.url.isNotEmpty() && loadingPodcastUrl == feed.url) View.VISIBLE else View.GONE
        h.coverBox.setOnClickListener(when {
            isFeed -> View.OnClickListener { enterPodcastChannel(feed!!, openQueue = false) }
            isPl -> View.OnClickListener { enterPlaylist(item, openQueue = false) }
            else -> null
        })
        h.coverBox.isClickable = isColl
        h.titleTv.text = item.title
        h.titleTv.setTextColor(if (active) th.accent else th.text)

        val qKey = th.text3 xor (th.accent shl 1)
        if (h.qColorKey != qKey) {
            h.qColorKey = qKey
            h.qIv.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MORE, th.text3, dp(16)))
            h.qIv.background = focusableBg(Color.TRANSPARENT, dp(15), th.accent)
        }
        if (isColl) {
            h.subTv.text = if (isPl && loadingPlaylistKey == item.key) tr("正在加载歌单…", "Loading playlist…")
            else item.artist.ifEmpty { if (item.source == "_libdir") tr("目录", "Folder") else if (isFeed) tr("播客频道", "Podcast channel") else tr("在线歌单", "Playlist") }
            h.subTv.setTextColor(th.text2)
            h.vipTv.visibility = View.GONE
            val showFeedBadge = isFeed && activeTab == "mine" && mineMode == "podcast"
            if (showFeedBadge) {
                h.tagTv.visibility = View.VISIBLE; h.tagTv.text = tr("订阅", "Show"); h.tagTv.setTextColor(th.text2)
                if (h.tagBgKey != th.cardHover) { h.tagBgKey = th.cardHover; h.tagTv.background = roundRect(th.cardHover, dp(7)) }
            } else h.tagTv.visibility = View.GONE
            h.qIv.setOnClickListener { if (isFeed) showPodcastFeedContextMenu(it, feed!!, position, alignRight = true) else showOnlinePlaylistContextMenu(it, item, alignRight = true) }
            return
        }

        val resume = progressMap[item.key] ?: 0.0
        val resumeText = when {
            item.kind == "podcast" && isPodcastEpisodeFinished(item) -> tr(" · 已听", " · Played")
            resume > 3.0 -> tr(" · 续播 ${formatSec(resume.toInt())}", " · Resume ${formatSec(resume.toInt())}")
            else -> ""
        }
        h.subTv.text = "${item.subtitle}$resumeText"
        h.subTv.setTextColor(th.text2)

        if (item.vipTag.isNotEmpty()) {
            val vipSt = vips.firstOrNull { it.platform.equals(item.source, ignoreCase = true) }
            val unlocked = if (vipSt != null) vipSt.loggedIn && vipSt.tokenState != "invalid" && (item.vipPlayable || item.vipTag.equals("VIP", ignoreCase = true)) else item.vipPlayable
            h.vipTv.visibility = View.VISIBLE
            h.vipTv.text = item.vipTag
            val vipBg = if (unlocked) Color.argb(40, 245, 158, 11) else th.line
            h.vipTv.setTextColor(if (unlocked) Color.parseColor(if (th.isDark) "#FBBF24" else "#B45309") else th.text3)
            if (h.vipBgKey != vipBg) { h.vipBgKey = vipBg; h.vipTv.background = roundRect(vipBg, dp(6)) }
        } else {
            h.vipTv.visibility = View.GONE
        }

        val badge = if (activeTab == "mine" || (activeTab == "online" && onlineSearchMode && selectedSource.isEmpty())) item.sourceLabel else ""
        if (badge.isNotEmpty()) {
            h.tagTv.visibility = View.VISIBLE; h.tagTv.text = badge; h.tagTv.setTextColor(th.text2)
            if (h.tagBgKey != th.cardHover) { h.tagBgKey = th.cardHover; h.tagTv.background = roundRect(th.cardHover, dp(7)) }
        } else {
            h.tagTv.visibility = View.GONE
        }
        h.qIv.setOnClickListener { showTrackContextMenu(it, position, alignRight = true) }
    }

    private fun showCreateAndAddPlaylistDialog(track: TrackItem) {
        showInputDialog(tr("加入歌单", "Add to Playlist"), message = tr("输入新歌单名称，创建并将「${track.title}」加入", "Enter a playlist name to create and add \"${track.title}\""), hint = tr("新歌单名称", "New playlist name"), confirmText = tr("新建并加入", "Create & Add")) { name ->
            runIo {
                userStore.createPlaylist(name).onSuccess { pl ->
                    userStore.addToPlaylist(pl.id, track)
                    main.post { toast(tr("已加入歌单：${pl.name}", "Added to playlist: ${pl.name}")) }
                }.onFailure { e -> main.post { toast(tr("创建歌单失败：${e.message}", "Failed to create playlist: ${e.message}"), isError = true) } }
            }
        }
    }

    private fun showPickOrCreatePlaylistDialog(track: TrackItem) {
        val snapshot = playlists.filterNot { UserStore.isBuiltinPlaylist(it.id) }
        if (snapshot.isEmpty()) {
            showCreateAndAddPlaylistDialog(track)
            return
        }
        val labels = snapshot.map { "${it.name} (${it.items.size})" }.toTypedArray()
        alertBuilder(currentTheme)
            .setTitle(tr("加入歌单", "Add to Playlist"))
            .setItems(labels) { _, which ->
                val pl = snapshot[which]
                runIo {
                    val res = userStore.addToPlaylist(pl.id, track)
                    main.post {
                        res.onSuccess { toast(tr("已加入歌单：${pl.name}", "Added to playlist: ${pl.name}")) }
                            .onFailure { e -> toast(tr("添加到歌单失败：${e.message}", "Failed to add: ${e.message}"), isError = true) }
                    }
                }
            }
            .setNeutralButton(tr("+ 新建歌单", "+ New Playlist")) { _, _ -> showCreateAndAddPlaylistDialog(track) }
            .setNegativeButton(tr("取消", "Cancel"), null)
            .show()
    }


    private fun isPodcastDir(dir: String): Boolean {
        val seg = dir.trim().split('/').firstOrNull { it.isNotEmpty() }?.lowercase().orEmpty()
        return seg == "播客" || seg == "podcasts"
    }


    private fun suggestedQueuePlaylistName(): String = activeQueueTitle

    private fun showCreatePlaylistDialog(initialTracks: List<TrackItem> = emptyList(), defaultName: String = "") = showInputDialog(
        if (initialTracks.isNotEmpty()) tr("存为歌单", "Save as Playlist") else tr("新建歌单", "New Playlist"),
        hint = tr("歌单名称", "Playlist name"),
        initial = defaultName,
        confirmText = if (initialTracks.isNotEmpty()) tr("保存", "Save") else tr("创建", "Create"),
        singleLine = true
    ) { name ->
        runIo {
            val res = userStore.createPlaylist(name)
            res.getOrNull()?.let { pl -> if (initialTracks.isNotEmpty()) userStore.addTracksToPlaylist(pl.id, initialTracks) }
            main.post {
                res.onSuccess { pl ->
                    if (initialTracks.isEmpty()) {
                        mineMode = UserStore.PL_LOCAL; userStore.setMineTab(UserStore.PL_LOCAL)
                        if (activeTab == "mine") renderMineTab()
                        toast(tr("已创建歌单：${pl.name}", "Created playlist: ${pl.name}"))
                    } else {
                        toast(tr("已存为歌单「${pl.name}」（${initialTracks.size} 首）", "Saved \"${pl.name}\" (${initialTracks.size} tracks)"))
                    }
                }.onFailure { e -> toast(tr("创建歌单失败：${e.message}", "Failed to create playlist: ${e.message}"), isError = true) }
            }
        }
    }

    private fun showRenamePlaylistDialog(pl: PlaylistInfo) = showInputDialog(
        tr("重命名歌单", "Rename Playlist"),
        hint = tr("新歌单名称", "New playlist name"),
        initial = pl.name,
        confirmText = tr("保存", "Save"),
        singleLine = true,
        unchangedValue = pl.name
    ) { next ->
        runIo {
            val res = userStore.renamePlaylist(pl.id, next)
            main.post {
                res.onSuccess { toast(tr("已重命名为：$it", "Renamed to: $it")) }.onFailure { e -> toast(tr("重命名失败：${e.message}", "Rename failed: ${e.message}"), isError = true) }
            }
        }
    }

    private fun confirmDeletePlaylist(pl: PlaylistInfo) = showConfirmDialog(tr("删除歌单", "Delete Playlist"), tr("确定删除歌单「${pl.name}」吗？", "Delete playlist \"${pl.name}\"? This cannot be undone."), tr("删除", "Delete")) {
        runIo {
            val res = userStore.deletePlaylist(pl.id)
            main.post {
                res.onSuccess { toast(tr("已删除歌单", "Playlist deleted")) }.onFailure { e -> toast(tr("删除歌单失败：${e.message}", "Delete failed: ${e.message}"), isError = true) }
            }
        }
    }

    // MARK: - Downloads & VIP & Backup

    private fun buildDownloadStatusBar(): FrameLayout {
        val bar = FrameLayout(this).apply {
            clipToOutline = true
            elevation = dp(7).toFloat()
            visibility = View.GONE
        }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(6), dp(8), dp(7))
        }
        downloadSpin = ProgressBar(this, null, android.R.attr.progressBarStyleSmall).apply {
            isIndeterminate = true
        }
        downloadStatusTv = TextView(this).apply {
            textSize = 12.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            fontFeatureSettings = "tnum"
            maxLines = 1
            minWidth = dp(if (MuzikoL10n.isZh) 86 else 118)
        }
        downloadCancelBtn = TextView(this).apply {
            text = tr("取消", "Cancel")
            textSize = 12f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            minHeight = dp(28)
            setPadding(dp(10), 0, dp(10), 0)
            isFocusable = true
            setOnClickListener { cancelDownloads() }
        }
        row.addView(downloadSpin, LinearLayout.LayoutParams(dp(14), dp(14)).apply { rightMargin = dp(8) })
        row.addView(downloadStatusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
        row.addView(downloadCancelBtn)
        bar.addView(row, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        downloadProgressView = View(this).apply {
            pivotX = 0f
            scaleX = 0.06f
        }
        bar.addView(downloadProgressView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3), Gravity.BOTTOM))
        return bar
    }

    private fun syncDownloadBarProgress() {
        val total = downloadTotal.coerceAtLeast(1)
        val idx = (downloadDone + 1).coerceIn(1, total)
        downloadStatusTv.text = tr("下载中 $idx/$total", "Downloading $idx/$total")
        val target = (downloadDone.toFloat() / total).coerceIn(0.06f, 1f)
        downloadProgressView.pivotX = 0f
        downloadProgressView.animate().scaleX(target).setDuration(200L).start()
    }

    private fun ensureMusicDirWritableForDownload(onReady: () -> Unit) {
        val currentDir = java.io.File(MuzikoConfig.getMusicDir(this))
        if (PermissionHelper.canWriteDirectory(currentDir)) {
            onReady()
            return
        }
        val appDir = MuzikoConfig.getAppMusicDir(this)
        val permLabel = if (Build.VERSION.SDK_INT >= 30) tr("授予存储权限", "Grant Access") else tr("申请存储权限", "Request Permission")
        alertBuilder(currentTheme)
            .setTitle(tr("曲库目录暂无写入权限", "Music Folder Not Writable"))
            .setMessage(tr("当前目录「${currentDir.path}」受 Android 存储限制无法直接保存下载文件。\n\n你可以授予所有文件访问权限以直接保存到公共音乐目录，或切换至应用专属音乐目录（即时可写）。", "Folder \"${currentDir.path}\" is restricted by Android storage rules.\n\nGrant all-files access to save here, or switch to the app's private music folder."))
            .setNegativeButton(tr("取消", "Cancel"), null)
            .setNeutralButton(tr("改存应用目录", "App Folder")) { _, _ -> applyMusicDir(appDir) { onReady() } }
            .setPositiveButton(permLabel) { _, _ ->
                if (Build.VERSION.SDK_INT >= 30) {
                    PermissionHelper.requestAllFilesAccess(this)
                    toast(tr("授权完成后请再次点击下载", "Tap download again after granting access"))
                } else PermissionHelper.requestIfNeeded(this)
            }
            .show()
    }

    private val downloadDirs = java.util.concurrent.ConcurrentHashMap<String, String>()

    private fun enqueueDownloads(tracks: List<TrackItem>, dir: String = "") {
        if (!features.canWriteLibrary) return
        val candidates = tracks.filter { it.isDownloadable }.distinctBy { it.key }
        if (candidates.isEmpty()) {
            toast(tr("当前列表中没有可下载的在线曲目", "No downloadable online tracks in this list"))
            return
        }
        val existingKeys = downloadQueue.mapTo(HashSet()) { it.key }.apply { activeDownloadKey?.let(::add) }
        val pending = candidates.filter { !existingKeys.contains(it.key) }
        if (pending.isEmpty()) {
            toast(tr("所选曲目已在下载队列中", "Selected tracks are already queued"))
            return
        }
        val checkAndConfirm = {
            if (!checkingDownload) {
                checkingDownload = true
                runIo {
                    val exists = client.checkDownloaded(pending, dir)
                    val toDownload = ArrayList<TrackItem>(pending.size)
                    var skipped = 0
                    for (i in pending.indices) {
                        if (i < exists.size && exists[i]) skipped++ else toDownload.add(pending[i])
                    }
                    main.post {
                        checkingDownload = false
                        if (!isUiAlive()) return@post
                        if (toDownload.isEmpty()) {
                            toast(if (skipped == 1) tr("该曲目已存在", "Track already exists") else tr("全部 $skipped 首曲目已存在", "All $skipped tracks already exist"))
                            return@post
                        }
                        val startAction = {
                            val liveKeys = downloadQueue.mapTo(HashSet()) { it.key }.apply { activeDownloadKey?.let(::add) }
                            var added = 0
                            for (t in toDownload) {
                                if (liveKeys.add(t.key)) {
                                    if (dir.isNotEmpty()) downloadDirs[t.key] = dir
                                    downloadQueue.addLast(t)
                                    added++
                                }
                            }
                            if (added > 0) {
                                if (!downloadRunning) {
                                    downloadSeq++
                                    downloadDone = 0
                                    downloadTotal = downloadQueue.size
                                    downloadOk = 0
                                    downloadSkipped = 0
                                    downloadFail = 0
                                    downloadLastErr = ""
                                    processNextDownload(downloadSeq)
                                } else {
                                    downloadTotal += added
                                    syncDownloadBarProgress()
                                    toast(tr("已追加 $added 首到下载队列", "Queued $added more tracks"))
                                }
                            }
                        }
                        if (toDownload.size > 1) {
                            val msg = if (skipped > 0) tr("即将下载 ${toDownload.size} 首在线曲目（已跳过 $skipped 首已存在），是否继续？", "Download ${toDownload.size} tracks ($skipped already exist)?")
                                else tr("即将下载 ${toDownload.size} 首在线曲目到曲库，是否继续？", "Download ${toDownload.size} online tracks to library?")
                            showConfirmDialog(tr("确认下载", "Confirm Download"), msg, tr("开始下载", "Download"), onConfirm = startAction)
                        } else startAction()
                    }
                }
            }
        }
        if (features.isRemote) checkAndConfirm() else ensureMusicDirWritableForDownload(checkAndConfirm)
    }

    private fun resetDownloadBar() {
        val hadCancelFocus = downloadCancelBtn.hasFocus()
        downloadRunning = false
        activeDownloadKey = null
        downloadDone = 0
        downloadTotal = 0
        downloadProgressView.animate().cancel()
        downloadProgressView.scaleX = 0.06f
        downloadBar.visibility = View.GONE
        if (hadCancelFocus) focusTopBar()
    }

    private fun cancelDownloads() {
        if (!downloadRunning) return
        downloadSeq++
        downloadQueue.clear()
        downloadDirs.clear()
        resetDownloadBar()
        toast(tr("已取消下载", "Download cancelled"))
        if (downloadOk > 0) {
            downloadOk = 0
            refreshLibraryAfterDownload()
        }
        client.cancelDownloads()
    }

    private fun refreshLibraryAfterDownload() {
        loadedTabs.remove("library")
        localDirs = emptyList()
        localDirCounts = emptyMap()
        loadLocalPage(reset = true)
    }

    private fun processNextDownload(seq: Int) {
        if (seq != downloadSeq) return
        if (downloadQueue.isEmpty()) {
            resetDownloadBar()
            val ok = downloadOk
            val skipped = downloadSkipped
            val fail = downloadFail
            val errMsg = downloadLastErr
            if (ok + skipped + fail > 0) {
                val parts = ArrayList<String>()
                if (ok > 0) parts.add(tr("成功 $ok 首", "$ok downloaded"))
                if (skipped > 0) parts.add(tr("已存在 $skipped 首", "$skipped existing"))
                if (fail > 0) parts.add(tr("失败 $fail 首", "$fail failed"))
                val base = if (parts.size == 1 && skipped == 1) tr("该曲目已存在", "Track already exists") else tr("下载完成：${parts.joinToString("，")}", "Download finished: ${parts.joinToString(", ")}")
                toast(if (fail > 0 && ok == 0 && errMsg.isNotEmpty()) "$base ($errMsg)" else base, isError = fail > 0 && ok == 0)
            }
            if (ok > 0) refreshLibraryAfterDownload()
            return
        }
        downloadRunning = true
        val track = downloadQueue.removeFirst()
        activeDownloadKey = track.key
        val quality = playerService?.engine?.audioQuality ?: AudioQuality.HIGH
        downloadCancelBtn.visibility = View.VISIBLE; downloadProgressView.visibility = View.VISIBLE
        syncTopStatusBars()
        syncDownloadBarProgress()
        runIo {
            try {
                val res = client.downloadTrack(track, quality, downloadDirs.remove(track.key) ?: "")
                if (!features.isRemote && !res.skipped && res.file.isNotEmpty()) {
                    val absFile = java.io.File(MuzikoConfig.getMusicDir(this), res.file).absolutePath
                    android.media.MediaScannerConnection.scanFile(this, arrayOf(absFile), null, null)
                }
                main.post {
                    if (seq != downloadSeq) {
                        if (!res.skipped) refreshLibraryAfterDownload()
                        return@post
                    }
                    if (res.skipped) downloadSkipped++ else downloadOk++
                    downloadDone++
                    processNextDownload(seq)
                }
            } catch (e: Throwable) {
                main.post {
                    if (seq != downloadSeq) return@post
                    downloadFail++
                    downloadDone++
                    downloadLastErr = e.message.orEmpty()
                    processNextDownload(seq)
                }
            }
        }
    }

    private fun refreshVipsAsync(onDone: (() -> Unit)? = null) {
        runIo {
            try {
                val list = client.fetchVips()
                main.post { applyVips(list); onDone?.invoke() }
            } catch (_: Throwable) {}
        }
    }

    private fun applyVips(updated: List<VIPStatus>, refreshOnline: Boolean = false) {
        vips = updated
        cloudPlaylists.clear()
        updateHeaderActions()
        notifyAdapterPreservingFocus(trackAdapter)
        if (activeTab == "mine") {
            if (mineMode.startsWith("cloud:")) loadCloudPlaylists(mineMode.removePrefix("cloud:"))
            renderMineTab()
        }
        if (refreshOnline && activeTab == "online") {
            when {
                onlineSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                activeBoardId.isNotEmpty() -> loadBoard(activeBoardId)
            }
        } else if (refreshOnline) {
            loadedTabs.remove("online")
        }
    }

    private fun dialogActionPill(label: String, fg: Int, bg: android.graphics.drawable.Drawable, hPadDp: Int = 15, onClick: () -> Unit) = TextView(this).apply {
        text = label; textSize = 13.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(fg); gravity = Gravity.CENTER; isFocusable = true
        background = bg; setPadding(dp(hPadDp), 0, dp(hPadDp), 0); setOnClickListener { onClick() }
    }

    private fun showVipEditorDialog(platform: String, name: String) {
        val th = currentTheme
        val meta = features.sourceMeta.firstOrNull { it.id == platform }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "manual"), onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() })

        if (meta != null && meta.manualHint.isNotEmpty()) {
            card.addView(TextView(this).apply {
                text = meta.manualHint
                textSize = 12.5f
                setTextColor(th.text2)
                setPadding(0, 0, 0, dp(10))
            })
        }

        val curCookie = vips.firstOrNull { it.platform == platform }?.cookie.orEmpty()
        val input = EditText(this).apply {
            hint = tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL")
            if (curCookie.isNotEmpty()) setText(curCookie)
            textSize = 13.5f
            setTextColor(th.text)
            setHintTextColor(th.text3)
            gravity = Gravity.TOP or Gravity.START
            minLines = 4
            isVerticalScrollBarEnabled = true
            scrollBarStyle = View.SCROLLBARS_INSIDE_INSET
            overScrollMode = View.OVER_SCROLL_ALWAYS
            background = cardBorderBg(th.bg, th.line, dp(14))
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        card.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(14) })

        val btns = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val loginUrl = meta?.loginUrl.orEmpty()
        if (loginUrl.isNotEmpty()) {
            btns.addView(dialogActionPill(tr("打开$name ↗", "Open $name ↗"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
                openExternalUrl(loginUrl)
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        }
        btns.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        var saveBtn: TextView? = null
        saveBtn = dialogActionPill(tr("保存", "Save"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
            val cookie = input.text.toString()
            if (cookie.isEmpty()) return@dialogActionPill
            saveBtn?.isEnabled = false
            runIo {
                try {
                    val updated = client.saveVip(platform, cookie)
                    main.post {
                        applyVips(updated, refreshOnline = true)
                        toast(tr("$name 会员凭据已保存", "$name Cookie saved"))
                        vipSubDialog?.dismiss()
                        if (vipDialog?.isShowing == true) showVipDialog()
                    }
                } catch (e: Throwable) {
                    main.post {
                        saveBtn?.isEnabled = true
                        toast(tr("保存失败：${e.message}", "Save failed: ${e.message}"), isError = true)
                    }
                }
            }
        }
        btns.addView(saveBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(btns)

        val waitAsyncCookie = curCookie.isEmpty() && !features.readOnly && (vips.isEmpty() || vips.any { it.platform == platform && it.loggedIn })
        if (waitAsyncCookie) {
            refreshVipsAsync {
                val fresh = vips.firstOrNull { it.platform == platform }?.cookie.orEmpty()
                if (fresh.isNotEmpty() && input.text.isEmpty() && vipSubDialog?.isShowing == true) input.setText(fresh)
            }
        }
        showVipSubDialog(card, autoFocusEmptyInput = !waitAsyncCookie) {
            input.clearFocus()
            (getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(input.windowToken, 0)
        }
    }

    private fun makeQrStage(th: MuzikoTheme, onRefresh: () -> Unit): Pair<FrameLayout, ImageView> {
        val qrIv = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER; alpha = 0f }
        val qrBox = FrameLayout(this).apply {
            background = cardBorderBg(Color.WHITE, th.line, dp(16))
            setPadding(dp(12), dp(12), dp(12), dp(12))
            isFocusable = true
            contentDescription = tr("点击刷新二维码", "Tap to refresh QR")
            setOnClickListener { onRefresh() }
            addView(qrIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        val stage = FrameLayout(this).apply {
            val maxH = (resources.displayMetrics.heightPixels - dp(240)).coerceAtLeast(dp(120))
            val side = minOf(dp(288), (resources.displayMetrics.widthPixels * 0.68f).toInt(), maxH)
            addView(qrBox, FrameLayout.LayoutParams(side, side, Gravity.CENTER))
        }
        return stage to qrIv
    }

    private fun applyTransferImported(kind: String, health: ServerFeatures?, newVips: List<VIPStatus>?): Boolean {
        when (kind) {
            "user" -> {
                userStore.reloadFromCore()
                applyImportedState()
                toast(tr("已导入用户数据", "User data imported"))
            }
            "vip" -> {
                applyVips(newVips ?: vips, refreshOnline = true)
                toast(tr("已导入平台账号", "Platform accounts imported"))
                if (vipDialog?.isShowing == true) showVipDialog()
            }
            "sources" -> {
                if (health != null) return applySourcesReload(health, newVips ?: vips)
                toast(tr("已更新动态音源", "Dynamic sources updated"))
            }
        }
        return false
    }

    private fun showTransferDialog(kind: String, defaultTab: String = "qr") {
        val th = currentTheme
        val kindLabel = when (kind) {
            "vip" -> tr("平台账号", "Platform Accounts")
            "sources" -> tr("动态音源", "Dynamic Sources")
            else -> tr("用户数据", "User Data")
        }
        val pollHandler = Handler(Looper.getMainLooper())
        var alive = true
        var tab = defaultTab
        var gen = 0
        var sessionId = ""
        var polling = false
        var localUrl = ""
        var dlgRef: MuzikoCardDialog? = null

        fun stopSession() {
            gen++
            pollHandler.removeCallbacksAndMessages(null)
            polling = false
            sessionId = ""
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = sheetCardBg(th)
            setPadding(dp(20), dp(16), dp(20), dp(18))
        }
        val qrPanel = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL }
        val textPanel = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val segBtns = ArrayList<Pair<String, TextView>>()
        var startQrRef: (() -> Unit)? = null

        fun syncTab(next: String) {
            tab = next
            for ((k, tv) in segBtns) {
                val on = k == tab
                tv.setTextColor(if (on) th.text else th.text2)
                tv.background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
            }
            qrPanel.visibility = if (tab == "qr") View.VISIBLE else View.GONE
            textPanel.visibility = if (tab == "text") View.VISIBLE else View.GONE
            if (tab == "qr") startQrRef?.invoke() else stopSession()
        }
        val seg = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = roundRect(th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
            for ((k, lbl) in listOf("qr" to tr("扫码", "Scan"), "text" to tr("天书", "Tianshu"))) {
                val tv = TextView(this@PlayerActivity).apply {
                    text = lbl; textSize = 14f; gravity = Gravity.CENTER; isFocusable = true; typeface = MUZIKO_MEDIUM_TYPEFACE
                    setPadding(dp(16), 0, dp(16), 0); setOnClickListener { if (tab != k) syncTab(k) }
                }
                segBtns.add(k to tv)
                addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)))
            }
        }
        card.addView(dialogHeader(kindLabel, th, centerView = seg, bottomPadDp = 12) { dlgRef?.dismiss() })

        val (qrStage, qrIv) = makeQrStage(th) { startQrRef?.invoke() }
        val statusTv = TextView(this).apply { textSize = 12.5f; setTextColor(th.text2); gravity = Gravity.CENTER }
        val openBtn = dialogActionPill(tr("打开迁移页", "Open Transfer Page"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
            if (localUrl.isNotEmpty()) openExternalUrl(localUrl)
        }.apply { visibility = View.GONE }
        qrPanel.addView(qrStage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })
        qrPanel.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(14) })
        qrPanel.addView(openBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))

        fun startQr() {
            stopSession()
            val myGen = ++gen
            val isRefresh = qrIv.drawable != null
            statusTv.setTextColor(th.text2)
            if (!isRefresh) { statusTv.text = tr("正在准备局域网传输…", "Starting local transfer…"); openBtn.visibility = View.GONE }
            runIo {
                try {
                    val res = client.transferStart(kind)
                    if (!alive || gen != myGen || !isUiAlive()) return@runIo
                    val bmp = if (res.qrBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.qrBytes, 0, res.qrBytes.size) else null
                    main.post {
                        if (!alive || gen != myGen || !isUiAlive()) return@post
                        sessionId = res.id; localUrl = res.localUrl
                        qrStage.visibility = if (res.hasLan && bmp != null) View.VISIBLE else View.GONE
                        if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                        openBtn.visibility = if (localUrl.isNotEmpty()) View.VISIBLE else View.GONE
                        if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                        statusTv.text = if (res.hasLan) tr("扫码迁移「$kindLabel」", "Scan to transfer $kindLabel") else tr("未检测到局域网，可点击下方打开迁移页", "No LAN detected — open transfer page below")
                        val task = object : Runnable {
                            override fun run() {
                                if (!alive || gen != myGen || sessionId.isEmpty() || !isUiAlive()) return
                                if (!polling) {
                                    polling = true
                                    val sid = sessionId
                                    runIo {
                                        try {
                                            val pr = client.transferPoll(sid)
                                            main.post {
                                                polling = false
                                                if (!alive || gen != myGen || sessionId != sid) return@post
                                                if (pr.received) {
                                                    statusTv.text = tr("已接收数据，可继续传输或关闭窗口", "Data received — continue transferring or close")
                                                    applyTransferImported(pr.kind.ifEmpty { kind }, pr.health, pr.vips)
                                                } else if (pr.status == "expired") {
                                                    stopSession()
                                                    statusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh")
                                                }
                                            }
                                        } catch (_: Throwable) { main.post { polling = false } }
                                    }
                                }
                                if (alive && gen == myGen && sessionId.isNotEmpty()) pollHandler.postDelayed(this, 1500L)
                            }
                        }
                        pollHandler.postDelayed(task, 1500L)
                    }
                } catch (e: Throwable) {
                    main.post { if (alive && gen == myGen) { statusTv.setTextColor(th.danger); statusTv.text = e.message ?: tr("启动迁移失败", "Failed to start transfer") } }
                }
            }
        }
        startQrRef = ::startQr

        val textHint = when (kind) {
            "vip" -> tr("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste below (contains credentials)")
            "sources" -> tr("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON / 链接导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON / URL below")
            else -> tr("复制用户数据天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy user data Tianshu to another device, or paste below")
        }
        textPanel.addView(TextView(this).apply { text = textHint; textSize = 12.5f; setTextColor(th.text2) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        val input = EditText(this).apply {
            hint = tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import")
            textSize = 12.5f; typeface = Typeface.MONOSPACE; setTextColor(th.text); setHintTextColor(th.text3)
            gravity = Gravity.TOP or Gravity.START; minLines = 6; background = cardBorderBg(th.bg, th.lineStrong, dp(13))
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        textPanel.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(12) })
        val textFoot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        textFoot.addView(dialogActionPill(tr("复制天书", "Copy Tianshu"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
            runIo {
                try {
                    val exp = client.transferExport(kind)
                    main.post { if (exp.empty || exp.tianshu.isEmpty()) toast(tr("当前暂无可导出内容", "Nothing to export"), isError = true) else copyToClipboard(exp.tianshu) }
                } catch (e: Throwable) { main.post { toast(e.message ?: tr("导出失败", "Export failed"), isError = true) } }
            }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        textFoot.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        textFoot.addView(dialogActionPill(tr("导入", "Import"), th.accentFg, focusableBg(th.accent, dp(18), th.accent), 16) {
            val raw = input.text.toString().trim()
            if (raw.isEmpty()) { toast(tr("请先粘贴天书或 JSON", "Please paste Tianshu or JSON first"), isError = true); return@dialogActionPill }
            runIo {
                try {
                    val res = client.transferImport(kind, raw)
                    main.post { dlgRef?.dismiss(); applyTransferImported(res.kind.ifEmpty { kind }, res.health, res.vips) }
                } catch (e: Throwable) { main.post { toast(e.message ?: tr("导入失败", "Import failed"), isError = true) } }
            }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        textPanel.addView(textFoot, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        card.addView(qrPanel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        card.addView(textPanel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        if (!isPhoneSheet()) card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(500))
        dlgRef = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card) {
            alive = false; stopSession()
        }
        syncTab(defaultTab)
    }

    private fun confirmAndClearPersonalData() = showConfirmDialog(
        tr("清除数据", "Clear Data"), tr("确定清空本机所有收藏、历史、歌单、进度与设置吗？此操作不可撤销。", "Clear all local favorites, history, playlists, progress, and settings? This cannot be undone."), tr("清空", "Clear")
    ) {
        playerService?.engine?.clearQueue()
        runIo {
            val res = userStore.clearAllData()
            main.post {
                res.onSuccess {
                    applyImportedState(keepTab = true)
                    toast(tr("已清空本机数据", "Local data cleared"))
                }.onFailure { e -> toast(tr("清空失败：${e.message}", "Clear failed: ${e.message}"), isError = true) }
            }
        }
    }



    @Suppress("DEPRECATION")
    private fun extractAudioUrisFromIntent(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val out = ArrayList<Uri>()
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { out.add(it) }
            Intent.ACTION_SEND -> intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.add(it) }
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.addAll(it) }
        }
        return out
    }

    private fun resolveDisplayName(uri: Uri): String {
        var name = ""
        if (uri.scheme == "content") {
            runCatching {
                contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) name = c.getString(0).orEmpty()
                }
            }
        }
        if (name.isBlank()) name = uri.lastPathSegment?.substringAfterLast('/')?.substringAfterLast(':').orEmpty()
        val cleaned = name.trim().replace(Regex("[\\\\/:*?\"<>|]"), "_").trimStart('.')
        return cleaned.ifEmpty { "audio_${System.currentTimeMillis()}.mp3" }
    }

    private fun importAudioUris(uris: List<Uri>) {
        uris.firstOrNull { it.scheme.equals("muziko", true) }?.let { uri ->
            runIo {
                try { val r = client.transferImport("", uri.toString()); main.post { applyTransferImported(r.kind, r.health, r.vips) } }
                catch (e: Throwable) { main.post { toast(e.message ?: tr("导入失败", "Import failed"), isError = true) } }
            }
            return
        }
        if (uris.isEmpty()) return
        if (features.isRemote) {
            toast(tr("当前已连接远程服务，无法导入到本地曲库", "Connected to remote server — cannot import locally"), isError = true)
            return
        }
        ensureMusicDirWritableForDownload {
            val musicDir = java.io.File(MuzikoConfig.getMusicDir(this))
            toast(tr("正在导入 ${uris.size} 个音频文件...", "Importing ${uris.size} audio file(s)..."))
            runIo {
                var ok = 0
                var skipped = 0
                var fail = 0
                val importedPaths = ArrayList<String>()
                for (uri in uris) {
                    try {
                        val rawName = resolveDisplayName(uri)
                        val ext = rawName.substringAfterLast('.', "").lowercase()
                        if (ext.isEmpty() || ext !in AUDIO_IMPORT_EXTS) {
                            skipped++
                            continue
                        }
                        val stem = rawName.substringBeforeLast('.')
                        var target = java.io.File(musicDir, rawName)
                        var suffix = 1
                        while (target.exists()) {
                            target = java.io.File(musicDir, "$stem ($suffix).$ext")
                            suffix++
                        }
                        val tmp = java.io.File(musicDir, ".muziko_import_${System.nanoTime()}.tmp")
                        var copied = false
                        try {
                            contentResolver.openInputStream(uri)?.use { inp ->
                                tmp.outputStream().use { out -> inp.copyTo(out, 16 * 1024) }
                                copied = true
                            }
                            if (copied && tmp.renameTo(target)) {
                                importedPaths.add(target.absolutePath)
                                ok++
                            } else {
                                tmp.delete()
                                fail++
                            }
                        } catch (_: Throwable) {
                            tmp.delete()
                            fail++
                        }
                    } catch (_: Throwable) {
                        fail++
                    }
                }
                if (importedPaths.isNotEmpty()) {
                    android.media.MediaScannerConnection.scanFile(this, importedPaths.toTypedArray(), null, null)
                }
                main.post {
                    if (!isUiAlive()) return@post
                    if (ok > 0) {
                        loadedTabs.remove("library")
                        rescanLocalLibrary()
                    }
                    val parts = ArrayList<String>()
                    if (ok > 0) parts.add(tr("成功 $ok 个", "$ok imported"))
                    if (skipped > 0) parts.add(tr("跳过 $skipped 个", "$skipped skipped"))
                    if (fail > 0) parts.add(tr("失败 $fail 个", "$fail failed"))
                    toast(tr("音频导入完成：${parts.joinToString("，")}", "Audio import: ${parts.joinToString(", ")}"))
                }
            }
        }
    }

    private fun openMusicDirPicker() {
        // 权限与系统文件选择器不可同时弹窗：未授权时先申请，回调成功后再打开选择器。
        val perm = if (Build.VERSION.SDK_INT >= 33) android.Manifest.permission.READ_MEDIA_AUDIO else android.Manifest.permission.READ_EXTERNAL_STORAGE
        val granted = Build.VERSION.SDK_INT < 23 || checkSelfPermission(perm) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (!granted) {
            pendingMusicDirPick = true
            requestPermissions(arrayOf(perm), REQ_PERM_AUDIO)
            return
        }
        launchMusicDirPicker()
    }

    private fun launchMusicDirPicker() {
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQ_PICK_MUSIC_DIR)
        } catch (_: Throwable) {
            showInputDialog(tr("选择目录", "Choose Folder"), message = tr("输入本机音乐目录路径", "Enter local music folder path"), hint = "/storage/emulated/0/Music", initial = MuzikoConfig.getMusicDir(this), singleLine = true) { applyMusicDir(it) }
        }
    }

    private fun resolveTreeUriToPath(uri: Uri): String? {
        val docId = try {
            android.provider.DocumentsContract.getTreeDocumentId(uri)
        } catch (_: Throwable) {
            uri.lastPathSegment ?: return null
        }
        val parts = docId.split(":", limit = 2)
        val ext = android.os.Environment.getExternalStorageDirectory().absolutePath
        return when {
            parts.size == 2 && parts[0].equals("primary", ignoreCase = true) ->
                if (parts[1].isEmpty()) ext else "$ext/${parts[1]}"
            parts.size == 2 && parts[0].isNotEmpty() -> "/storage/${parts[0]}/${parts[1]}"
            else -> null
        }
    }

    private fun applyMusicDir(path: String, onReady: (() -> Unit)? = null) {
        MuzikoConfig.setMusicDir(this, path)
        rawLocalTracks.clear()
        localTracks.clear()
        localDirs = emptyList()
        localTotal = 0
        selectedLocalDir = ""
        updateHeaderActions()
        val writable = PermissionHelper.canWriteDirectory(java.io.File(path))
        val dirName = java.io.File(path).name.ifEmpty { path }
        toast(if (writable) tr("已切换曲库目录：$dirName", "Music folder: $dirName") else tr("已切换曲库目录：$dirName（当前仅可读，下载需授予存储权限）", "Music folder: $dirName (read-only; grant storage access to download)"))
        runIo {
            try {
                EmbeddedCore.close()
                EmbeddedCore.open(this, path)
                main.post {
                    connectAndLoad()
                    onReady?.invoke()
                }
            } catch (_: Throwable) {
                main.post {
                    bootstrapCoreAndConnect()
                    onReady?.invoke()
                }
            }
        }
    }

    private fun loadRadioBoard(boardId: String) {
        val regionId = features.feedRegionId("radio")
        val mode = radioSourceMode.ifEmpty { regionId }
        val isRegion = regionId.isNotEmpty() && mode == regionId
        val targetId = if (isRegion) boardId.ifEmpty { "hot" } else boardId
        activeRadioBoardId = targetId
        radioSourceMode = mode
        userStore.setRadioSource(mode)
        exitSearchMode("radio")
        val req = beginRadioRequest("board", "", mode, targetId)
        radioLoading = true
        radioError = null
        radioPublicStations = emptyList()
        renderRadioTab()
        val countryParam = if (isRegion) radioCountry else mode
        runIo {
            try {
                val res = client.fetchRadioBoards(targetId, 0, countryParam)
                main.post {
                    if (!isRadioRequestActive(req)) return@post
                    radioLoading = false
                    radioError = null
                    if (res.boards.isNotEmpty()) {
                        radioBoards = res.boards
                        if (targetId.isEmpty()) {
                            activeRadioBoardId = res.boards[0].id
                        }
                    }
                    if (res.countries.isNotEmpty()) radioCountries = res.countries
                    radioPublicStations = res.stations
                    loadedTabs.add("radio")
                    if (activeTab == "radio" && radioSourceMode == mode && !radioSearchMode) renderRadioTab()
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isRadioRequestActive(req)) return@post
                    radioLoading = false
                    radioError = e.message ?: tr("加载失败", "Load failed")
                    if (radioPublicStations.isEmpty()) loadedTabs.remove("radio")
                    if (activeTab == "radio") {
                        if (radioPublicStations.isNotEmpty()) toast(radioError!!, isError = true)
                        renderRadioTab()
                    }
                }
            }
        }
    }

    private fun podcastCountryLabel(code: String): String = TrackItem.regionDisplayName(code)



    private var lastSearchBarW = 0

    private fun shouldCollapsePlainSources(plainLabels: List<String>, regionLabels: List<String>): Boolean {
        if (plainLabels.size <= 1) return false
        val barW = searchBarBox.width.takeIf { it > 0 } ?: (resources.displayMetrics.widthPixels - dp(28))
        val avail = barW - dp(168)
        val paint = android.graphics.Paint().apply { textSize = 14f * resources.displayMetrics.scaledDensity }
        val plainW = plainLabels.sumOf { paint.measureText(it).toInt() + dp(20) }
        val regionW = regionLabels.sumOf { paint.measureText(it).toInt() + dp(32) }
        val expandedW = plainW + regionW + dp(10) + dp(2) * (plainLabels.size + regionLabels.size)
        return expandedW > avail
    }

    private fun renderSearchLeftCapsule(block: (LinearLayout) -> Unit) {
        val hadFocus = searchLeftSlot.hasFocus()
        val host = prepareSearchLeftCapsule()
        block(host)
        if (hadFocus) (host.getChildAt(0) ?: host).requestFocus()
    }

    private fun prepareSearchLeftCapsule(): LinearLayout {
        val th = currentTheme
        hasSearchLeftCapsule = true
        searchLeftSlot.removeAllViews()
        searchLeftSlot.visibility = View.VISIBLE
        val capsule = LinearLayout(this).apply {
            tag = "segCapsule"
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = cardBorderBg(th.card, th.line, dp(14))
        }
        searchLeftSlot.addView(capsule, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
        return capsule
    }

    private fun addSourceBtn(
        host: LinearLayout,
        label: String,
        active: Boolean,
        hasChevron: Boolean = false,
        enabled: Boolean = true,
        onClick: (View) -> Unit
    ) {
        val th = currentTheme
        val fg = if (active) th.chipActiveFg else th.text2
        val radius = dp(10)
        val btn = TextView(this).apply {
            text = label
            textSize = 14f
            setTextColor(fg)
            isSelected = active
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            isEnabled = enabled
            isFocusable = enabled
            alpha = if (enabled) 1f else 0.42f
            background = focusableBg(if (active) th.chipActiveBg else Color.TRANSPARENT, radius, th.accent)
            if (hasChevron) {
                compoundDrawablePadding = dp(3)
                setCompoundDrawablesWithIntrinsicBounds(null, null, MuzikoIcons.drawable(MuzikoIcons.Kind.CHEVRON_DOWN, fg, dp(12)), null)
            }
            setPadding(dp(10), 0, dp(if (hasChevron) 7 else 10), 0)
            setOnClickListener { onClick(it) }
        }
        host.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT).apply {
            if (host.childCount > 0) leftMargin = dp(2)
        })
    }

    private fun showDropdownPopup(
        anchor: View,
        entries: List<DropEntry>,
        alignRight: Boolean = false,
        focusable: Boolean = true,
        matchAnchorWidth: Boolean = false
    ) {
        activeDropdown?.dismiss()
        searchHistoryPopupOpen = false
        var created: PopupWindow? = null
        created = DropdownPopup.show(this, rootLayout, anchor, currentTheme, entries, alignRight, focusable, matchAnchorWidth) {
            if (activeDropdown === created) {
                activeDropdown = null
                searchHistoryPopupOpen = false
                syncBackCallback()
            }
        }
        activeDropdown = created
        syncBackCallback()
    }

    private val flagSupportCache = HashMap<String, Boolean>()

    private fun regionFlagIfRenderable(code: String): String? {
        val c = code.trim().uppercase()
        if (c.length != 2 || c.any { it !in 'A'..'Z' }) return null
        val flag = String(intArrayOf(0x1F1E6 + (c[0] - 'A'), 0x1F1E6 + (c[1] - 'A')), 0, 2)
        val ok = flagSupportCache.getOrPut(c) {
            val bmp = android.graphics.Bitmap.createBitmap(16, 16, android.graphics.Bitmap.Config.ARGB_8888)
            try {
                val canvas = android.graphics.Canvas(bmp)
                val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    textSize = 13f
                    textAlign = android.graphics.Paint.Align.CENTER
                }
                canvas.drawText(flag, 8f, 13f, paint)
                val pixels = IntArray(256)
                bmp.getPixels(pixels, 0, 16, 0, 0, 16, 16)
                var colored = 0
                for (px in pixels) {
                    if ((px ushr 24) > 20) {
                        val r = (px ushr 16) and 0xFF
                        val g = (px ushr 8) and 0xFF
                        val b = px and 0xFF
                        if (kotlin.math.abs(r - g) > 15 || kotlin.math.abs(g - b) > 15) {
                            if (++colored >= 4) return@getOrPut true
                        }
                    }
                }
                false
            } finally {
                bmp.recycle()
            }
        }
        return if (ok) flag else null
    }

    private fun showSelectPopupMenu(
        anchor: View,
        options: List<Pair<String, String>>,
        current: String,
        showFlags: Boolean = false,
        onPick: (String) -> Unit
    ) {
        showDropdownPopup(anchor, options.map { (code, label) ->
            val flag = if (showFlags) regionFlagIfRenderable(code) else null
            DropEntry(
                label = label,
                selected = code.equals(current, ignoreCase = true),
                icon = if (showFlags && flag == null) MuzikoIcons.Kind.DISCOVER else null,
                leadingText = flag
            ) { onPick(code) }
        }, alignRight = false)
    }

    private fun showPodcastCountryMenu(anchor: View, srcId: String = "") {
        val options = features.feedRegions("podcast", srcId).map { it to TrackItem.regionDisplayName(it) }
        if (options.isEmpty()) return
        showSelectPopupMenu(anchor, options, podcastCountry, showFlags = true) { code ->
            podcastCountry = code
            userStore.setPodcastCountry(code)
            if (podcastSearchMode && searchEt.text.toString().isNotEmpty()) {
                performSearch()
            } else {
                podcastSearchMode = false
                loadPodcastBoard(activePodcastBoardId)
            }
        }
    }

    private fun radioCountryLabel(code: String): String =
        TrackItem.regionDisplayName(code, isRadio = true).let {
            if (it.equals(code, true)) radioCountries.firstOrNull { c -> c.id.equals(code, true) }?.name ?: it else it
        }

    private fun showRadioCountryMenu(anchor: View, srcId: String = "") {
        val statics = features.feedRegions("radio", srcId)
        val options = if (statics.isNotEmpty()) {
            listOf("" to tr("全球", "Global")) + statics.map { it.uppercase() to TrackItem.regionDisplayName(it) }
        } else if (radioCountries.isNotEmpty()) {
            val seen = HashSet<String>()
            val list = ArrayList<Pair<String, String>>(radioCountries.size + 1)
            list.add("" to tr("全球", "Global"))
            for (c in radioCountries) {
                val code = c.id.uppercase()
                if (code.length == 2 && seen.add(code)) {
                    list.add(code to radioCountryLabel(code))
                }
            }
            list
        } else {
            listOf("" to tr("全球", "Global"))
        }
        showSelectPopupMenu(anchor, options, radioCountry, showFlags = true) { code ->
            radioCountry = code
            userStore.setRadioCountry(code)
            if (radioSearchMode && searchEt.text.toString().isNotEmpty()) {
                performSearch()
            } else {
                radioSearchMode = false
                loadRadioBoard(activeRadioBoardId)
            }
        }
    }


    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // 无论成功或取消都复位下拉状态，避免返回键被残留菜单吞掉。
        activeDropdown?.dismiss()
        activeDropdown = null
        syncBackCallback()
        if (resultCode != RESULT_OK || data == null) return
        val uri = data.data ?: return
        when (requestCode) {
            REQ_PICK_MUSIC_DIR -> {
                val path = resolveTreeUriToPath(uri)
                if (path != null) applyMusicDir(path)
                else toast(tr("无法识别所选目录路径，请在内部存储中选择", "Could not resolve folder path — pick a folder on internal storage"), isError = true)
            }

        }
    }

    // MARK: - Helpers

    private fun restoreFocusAfterRefresh() {
        if (trackListView.visibility == View.VISIBLE && (currentListAdapter()?.count ?: 0) > 0 &&
            (restoreListFocusPending || currentFocus == null)) {
            restoreListFocusPending = false
            val cols = activeListCols().coerceAtLeast(1)
            val idx = lastFocusedListPos.coerceAtLeast(0)
            val (rowPos, colIdx) = if (showingPodcastChannelList && idx >= displayedPodcastFeeds.size) {
                val epIdx = idx - displayedPodcastFeeds.size
                ((displayedPodcastFeeds.size + cols - 1) / cols + epIdx / cols) to (epIdx % cols)
            } else (idx / cols) to (idx % cols)
            trackListView.post { if (isUiAlive()) focusListCell(rowPos, colIdx, movingDown = true) }
        }
    }

    /** 列表项上下文操作菜单（遥控器长按确认键或按 MENU 键打开，补齐行内小按钮功能）。 */
    private fun showTrackContextMenu(anchor: View, dataIdx: Int, queuePos: Int = -1, alignRight: Boolean = false) {
        if (queuePos < 0 && showingPodcastChannelList && dataIdx < displayedPodcastFeeds.size) {
            val feed = displayedPodcastFeeds.getOrNull(dataIdx) ?: return
            showPodcastFeedContextMenu(anchor, feed, dataIdx, alignRight = alignRight)
            return
        }
        val trackIdx = if (queuePos < 0 && showingPodcastChannelList) dataIdx - displayedPodcastFeeds.size else dataIdx
        val eng = playerService?.engine
        val item = if (queuePos >= 0) eng?.queue?.getOrNull(queuePos) else displayedTracks.getOrNull(trackIdx)
        item ?: return
        if (queuePos < 0 && item.kind == "playlist") {
            showOnlinePlaylistContextMenu(anchor, item, alignRight = alignRight)
            return
        }
        val fav = isTrackFavorited(item)
        val favLabel = if (item.kind == "radio") tr("收藏电台", "Favorite") else tr("加入收藏", "Favorite")
        val entries = ArrayList<DropEntry>()
        entries.add(DropEntry(tr("立即播放", "Play Now"), icon = MuzikoIcons.Kind.PLAY) {
            if (queuePos >= 0) eng?.playIndex(queuePos) else onDataItemClick(dataIdx)
        })
        if (queuePos < 0 && !item.isLive) {
            entries.add(DropEntry(tr("下一首播", "Play Next"), icon = MuzikoIcons.Kind.PLUS) {
                val r = eng?.enqueueNext(item)
                if (r == 1 || r == 2) activeQueueTitle = ""
                when (r) {
                    1 -> toast(tr("已加入队列：${item.title}", "Added to queue: ${item.title}"))
                    2 -> toast(tr("下一首播放：${item.title}", "Playing next: ${item.title}"))
                    0 -> toast(tr("当前正在播放：${item.title}", "Already playing: ${item.title}"))
                }
            })
        }
        entries.add(DropEntry(
            if (fav) tr("取消收藏", "Unfavorite") else favLabel,
            icon = if (fav) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE
        ) { toggleFavorite(item) })
        if (item.kind != "radio") {
            entries.add(DropEntry(tr("加入歌单", "Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) {
                showPickOrCreatePlaylistDialog(item)
            })
        }
        if (features.canWriteLibrary && item.isDownloadable) {
            entries.add(DropEntry(if (item.kind == "podcast") tr("下载单集", "Download") else tr("下载歌曲", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                enqueueDownloads(listOf(item))
            })
        }
        entries.add(DropEntry("", isDivider = true))
        entries.add(DropEntry(tr("曲目详情", "Track Info"), icon = MuzikoIcons.Kind.INFO) {
            showTrackInfoDialog(item)
        })
        if (queuePos >= 0) {
            entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("移出队列", "Remove"), icon = MuzikoIcons.Kind.TRASH, destructive = true) { removeFromQueueSync(queuePos) })
        } else if (features.canWriteLibrary && item.kind == "library" && item.localFile.isNotEmpty()) {
            entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("从曲库删除", "Delete from library"), icon = MuzikoIcons.Kind.TRASH, destructive = true) {
                confirmDeleteLocalTrack(item)
            })
        }
        showDropdownPopup(anchor, entries, alignRight = alignRight, focusable = true)
    }

    private fun copyToClipboard(text: String) {
        if (text.isEmpty()) return
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager ?: return
        cm.setPrimaryClip(android.content.ClipData.newPlainText("muziko", text))
        toast(tr("已复制", "Copied"))
    }

    private fun showTrackInfoDialog(track: TrackItem) {
        val th = currentTheme
        val eng = playerService?.engine
        val isCur = eng?.currentTrack?.key == track.key
        val rows = ArrayList<Triple<String, String, Boolean>>()
        rows.add(Triple(tr("曲目标题", "Title"), track.title, true))
        if (track.artist.isNotEmpty()) rows.add(Triple(tr("歌手频道", "Artist"), track.artist, true))
        if (track.album.isNotEmpty()) rows.add(Triple(tr("所属专辑", "Album"), track.album, true))
        val kindLabel = when (track.kind) {
            "library" -> tr("曲库", "Library")
            "online" -> tr("发现", "Discover")
            "podcast" -> tr("播客", "Podcast")
            "radio" -> tr("电台", "Radio")
            else -> track.kind
        }
        val srcLabel = if (track.source.isNotEmpty()) "${TrackItem.providerName(track.source)} (${track.source})" else ""
        rows.add(Triple(tr("来源类型", "Source"), listOf(kindLabel, srcLabel).filter { it.isNotEmpty() }.joinToString(" · "), false))
        if (track.rid.isNotEmpty()) rows.add(Triple(tr("曲目编号", "Item ID"), track.rid, true))
        if (track.dir.isNotEmpty()) rows.add(Triple(tr("曲库目录", "Folder"), track.dir, true))
        if (track.vipTag.isNotEmpty()) rows.add(Triple(tr("会员标识", "Access"), track.vipTag, false))
        val tech = ArrayList<String>()
        if (isCur && track.kind == "online") tech.add(eng!!.audioQuality.label)
        if (track.codec.isNotEmpty()) tech.add(track.codec.uppercase())
        if (track.bitrate > 0) tech.add("${track.bitrate} kbps")
        if (isCur && eng?.isProxied == true) tech.add(tr("代理", "Proxy"))
        if (tech.isNotEmpty()) rows.add(Triple(tr("音频参数", "Audio"), tech.joinToString(" · "), false))
        if (track.duration.isNotEmpty()) rows.add(Triple(tr("曲目时长", "Length"), track.duration, false))
        if (track.pubDate.isNotEmpty()) rows.add(Triple(tr("发布时间", "Date"), track.pubDate, false))
        if (track.country.isNotEmpty()) rows.add(Triple(tr("国家地区", "Region"), track.country.uppercase(), false))
        if (track.category.isNotEmpty()) rows.add(Triple(tr("所属分类", "Genre"), track.category, false))
        if (track.tags.isNotEmpty()) rows.add(Triple(tr("曲目标签", "Tags"), track.tags, false))
        if (track.localFile.isNotEmpty()) rows.add(Triple(tr("本地路径", "File"), track.localFile, true))
        val seen = HashSet<String>()
        fun addUrl(lbl: String, u: String) { if (u.isNotEmpty() && seen.add(u)) rows.add(Triple(lbl, u, true)) }
        addUrl(tr("曲目地址", "Track"), track.url)
        addUrl(tr("直链地址", "Direct"), track.directUrl)
        addUrl(tr("来源地址", "Link"), track.rawUrl)
        addUrl(tr("封面链接", "Cover"), track.pic)

        var dlgRef: Dialog? = null
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        card.addView(dialogHeader(tr("曲目详情", "Track Info"), th, bottomPadDp = 10) { dlgRef?.dismiss() })
        val infoCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(3), dp(14), dp(3))
        }
        fun addInfoRowView(lbl: String, value: String, copyable: Boolean, first: Boolean) {
            infoCard.addView(aboutCustomRow(lbl, th, first = first, flexibleValue = true) {
                TextView(this@PlayerActivity).apply {
                    text = value
                    textSize = 12.5f
                    setTextColor(th.text)
                    gravity = Gravity.END or Gravity.CENTER_VERTICAL
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                    if (copyable) {
                        isFocusable = true
                        background = focusableBg(Color.TRANSPARENT, dp(6), th.accent)
                        setOnClickListener { copyToClipboard(value) }
                    }
                }
            })
        }
        rows.forEachIndexed { idx, (lbl, value, copyable) -> addInfoRowView(lbl, value, copyable, idx == 0) }
        card.addView(ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(infoCard)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(12) })
        val foot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END }
        foot.addView(dialogActionPill(tr("复制全部", "Copy All"), th.text, focusableBorderBg(th.bg, th.line, dp(18), th.accent)) {
            copyToClipboard(rows.joinToString("\n") { (l, v, _) -> "$l: $v" })
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(foot)
        dlgRef = showCardDialog(card, maxWidthDp = 480)
        if (isCur && eng?.isProxied == true && track.kind == "online" && track.source.isNotEmpty() && track.rid.isNotEmpty()) {
            val qVal = eng.audioQuality.value
            runIo {
                val origin = runCatching {
                    val args = org.json.JSONObject().put("kind", "online").put("source", track.source).put("rid", track.rid).put("quality", qVal)
                    EmbeddedCore.invoke("url", args).optString("url", "")
                }.getOrDefault("")
                if (origin.isNotEmpty()) main.post {
                    if (dlgRef?.isShowing == true && seen.add(origin)) {
                        val lbl = tr("原始地址", "Origin")
                        rows.add(Triple(lbl, origin, true))
                        addInfoRowView(lbl, origin, true, false)
                    }
                }
            }
        }
    }


    private fun showPodcastFeedContextMenu(anchor: View, feed: PodcastFeed, dataIdx: Int, alignRight: Boolean = false) {
        val subbed = isPodcastSubscribed(feed.url)
        val entries = mutableListOf(
            DropEntry(tr("立即播放", "Play Now"), icon = MuzikoIcons.Kind.PLAY) {
                enterPodcastChannel(feed, openQueue = false)
            }
        )
        if (features.canWriteLibrary) entries.add(DropEntry(tr("下载频道", "Download Show"), icon = MuzikoIcons.Kind.DOWNLOAD) {
            runIo {
                runCatching { client.fetchPodcastEpisodes(feed) }
                    .onSuccess { eps -> main.post { enqueueDownloads(eps.map { it.copy(feedUrl = feed.url, feedName = feed.name.ifEmpty { it.artist }) }) } }
                    .onFailure { e -> main.post { toast(tr("下载频道失败：${e.message}", "Download failed: ${e.message}"), isError = true) } }
            }
        })
        entries.add(DropEntry(
            if (subbed) tr("取消订阅", "Unfollow") else tr("订阅频道", "Follow Show"),
            icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE
        ) { togglePodcastSub(feed); renderActiveTab() })
        if (feed.url.isNotEmpty()) entries.add(DropEntry(tr("复制链接", "Copy Link"), icon = MuzikoIcons.Kind.EXT) { copyToClipboard(feed.url) })
        showDropdownPopup(anchor, entries, alignRight = alignRight, focusable = true)
    }

    private fun scrollHIntoView(scroll: HorizontalScrollView, target: View) {
        scroll.post {
            if (!target.isAttachedToWindow) return@post
            val vw = scroll.width - scroll.paddingLeft - scroll.paddingRight
            val maxX = maxOf(0, (scroll.getChildAt(0)?.width ?: 0) - vw)
            if (vw <= 0 || maxX <= 0) return@post
            val cur = scroll.scrollX
            val pad = dp(28)
            val next = when {
                target.left - pad < cur -> maxOf(0, target.left - pad)
                target.right + pad > cur + vw -> minOf(maxX, target.right + pad - vw)
                else -> cur
            }
            if (next != cur) scroll.smoothScrollTo(next, 0)
        }
    }

    private fun addBarChip(
        scroll: HorizontalScrollView,
        container: LinearLayout,
        label: String,
        active: Boolean,
        onClick: () -> Unit
    ): View {
        lateinit var v: View
        v = chipView(label, active, currentTheme, 14, 13f) {
            scrollHIntoView(scroll, v)
            onClick()
        }
        container.addView(
            v,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) }
        )
        if (active) scrollHIntoView(scroll, v)
        return v
    }

    private fun openExternalUrl(url: String) {
        try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } catch (_: Throwable) {}
    }

    private fun formatSec(sec: Int): String = String.format("%02d:%02d", sec / 60, sec % 60)

    private fun onDataItemClick(idx: Int) {
        lastFocusedListPos = idx
        if (showingPodcastChannelList && idx < displayedPodcastFeeds.size) {
            val feed = displayedPodcastFeeds.getOrNull(idx) ?: return
            enterPodcastChannel(feed, openQueue = true)
        } else {
            val trackIdx = if (showingPodcastChannelList) idx - displayedPodcastFeeds.size else idx
            val list = displayedTracks
            val item = list.getOrNull(trackIdx)
            if (item != null && item.kind == "playlist") {
                enterPlaylist(item, openQueue = true)
                return
            }
            val eng = playerService?.engine
            if (item != null && eng?.currentTrack?.key == item.key) {
                if (eng.isPlaying || eng.isBuffering) openNowPlaying(initialPanel = 0) else eng.resume()
            } else if (item != null) {
                when {
                    item.kind == "radio" -> playTracks(listOf(item), 0)
                    activeTab == "mine" && mineMode == "hist" -> {
                        if (item.kind == "podcast") playTracks(listOf(item), 0)
                        else {
                            val music = list.filter { it.kind != "radio" && it.kind != "podcast" }
                            playTracks(music, music.indexOf(item).coerceAtLeast(0))
                        }
                    }
                    activeTab == "online" && onlineSearchMode -> {
                        requestNotificationPermOnce()
                        val resumeSec = progressMap[item.key] ?: 0.0
                        activeQueueTitle = ""
                        eng?.playInsertNext(item, if (resumeSec > 5.0) (resumeSec * 1000).toInt() else 0)
                    }
                    else -> {
                        val playable = list.filter { it.kind != "playlist" }
                        playTracks(playable, playable.indexOf(item).coerceAtLeast(0))
                    }
                }
            }
        }
    }



    private fun styleToast() { toastTv.background = roundRect(if (toastIsError) currentTheme.danger else currentTheme.text, dp(19)); toastTv.setTextColor(if (toastIsError) Color.WHITE else currentTheme.bg) }

    private fun toast(msg: String, isError: Boolean = false, persist: Boolean = false) {
        if (msg.isEmpty() || !::toastTv.isInitialized) return
        main.removeCallbacks(toastHide)
        val dismissible = persist && !libPushing
        toastIsError = isError; styleToast()
        toastTv.text = if (dismissible) "$msg  ×" else msg; toastTv.isClickable = dismissible; toastTv.visibility = View.VISIBLE
        syncTopStatusBars()
        if (!persist) main.postDelayed(toastHide, if (isError || msg.length >= 20) 3500L else 2000L)
    }

    companion object {
        private const val R_GRID_TAG = 0x7f0e0001
        private const val R_GRID_IDX_TAG = 0x7f0e0002
        private const val R_GRID_ROW_TAG = 0x7f0e0003
        private const val R_GRID_COL_TAG = 0x7f0e0004
        private const val LOCAL_PAGE_SIZE = 200
        private const val BOARD_PAGE_SIZE = 30

        private const val REQ_PICK_MUSIC_DIR = 4103
        private const val REQ_PERM_NOTIF = 4104
        private const val REQ_PERM_AUDIO = 4105
        private val AUDIO_IMPORT_EXTS = setOf("mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "wma", "alac", "aiff", "aif", "ape", "wv", "dsf", "dff", "webm", "mp4", "m4b", "3gp")
    }
}

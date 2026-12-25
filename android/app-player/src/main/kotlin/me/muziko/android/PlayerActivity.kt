package me.muziko.android

import android.animation.ValueAnimator
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.PopupWindow
import android.widget.ProgressBar
import android.widget.TextView
import me.muziko.core.MuzikoConfig
import java.text.Collator
import java.util.Locale
import java.util.concurrent.Executors

/**
 * 众乐乐 Android 纯原生 Kotlin 播放器主界面（全面对标 Web Player 与 Apple 端）：
 * - 三系六态主题（绯红：瓷白 / 暗夜、曜金：素笺 / 曜石、翠微：翠微 / 森夜）全域实时切换
 * - 顶栏品牌点击打开「偏好设置」弹窗（含主题切换与「应用信息」）；按当前页展示「会员 / 重扫 / 数据」入口
 * - 完整功能：发现（音源与榜单胶囊 + 失败重试 + 批量下载）、曲库（全部合集筛选 + 重扫）、播客、电台、我的（胶囊切换 + 内联曲目列表）
 * - 保留 Android TV 遥控器 D-pad 焦点框、菜单键与媒体快捷键
 */
internal fun sortLabel(mode: String): String = when (mode) {
    "title" -> tr("标题升序", "Title↑"); "title_desc" -> tr("标题降序", "Title↓")
    "artist" -> tr("歌手升序", "Artist↑"); "artist_desc" -> tr("歌手降序", "Artist↓")
    else -> tr("默认排序", "Default")
}

internal fun nextSortMode(mode: String, allowDefault: Boolean = true): String = when (mode) {
    "title" -> "title_desc"; "title_desc" -> "artist"; "artist" -> "artist_desc"
    "artist_desc" -> if (allowDefault) "" else "title"; else -> "title"
}


internal const val R_GRID_TAG = 0x7f0e0001
internal const val R_GRID_IDX_TAG = 0x7f0e0002
internal const val R_GRID_ROW_TAG = 0x7f0e0003
internal const val R_GRID_COL_TAG = 0x7f0e0004
internal const val LOCAL_PAGE_SIZE = 200
internal const val BOARD_PAGE_SIZE = 30
internal const val REQ_PICK_MUSIC_DIR = 4103
internal const val REQ_PERM_NOTIF = 4104
internal const val REQ_PERM_AUDIO = 4105
internal val AUDIO_IMPORT_EXTS = setOf("mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "wma", "alac", "aiff", "aif", "ape", "wv", "dsf", "dff", "webm", "mp4", "m4b", "3gp")

class PlayerActivity : Activity() {
    internal val isDownloadBarReady: Boolean get() = ::downloadBar.isInitialized
    internal val isSlowNoticeReady: Boolean get() = ::slowNoticeOverlay.isInitialized
    internal val isMiniPlayReady: Boolean get() = ::miniPlayBtn.isInitialized
    internal val isSearchEtReady: Boolean get() = ::searchEt.isInitialized
    internal val isSearchFieldReady: Boolean get() = ::searchFieldBox.isInitialized
    internal val isLoadMoreFooterReady: Boolean get() = ::loadMoreFooterWrap.isInitialized
    internal val isListSkeletonReady: Boolean get() = ::listSkeletonBox.isInitialized

    internal val io = Executors.newCachedThreadPool()
    internal val main = Handler(Looper.getMainLooper())
    internal fun runIo(block: () -> Unit) {
        if (!io.isShutdown && isUiAlive()) try { io.execute(block) } catch (_: java.util.concurrent.RejectedExecutionException) {}
    }
    internal val client = MuzikoClient()
    internal lateinit var userStore: UserStore

    internal var currentThemePref: MuzikoThemePref = MuzikoThemePref.AUTO
    internal var currentTheme: MuzikoTheme = MuzikoTheme.PORCELAIN

    internal var playerService: PlayerService? = null
    internal var serviceBound = false
    internal var nowPlayingDialog: NowPlayingDialog? = null
    internal var aboutDialog: MuzikoCardDialog? = null
    internal var updateDialog: MuzikoCardDialog? = null
    internal var vipDialog: MuzikoCardDialog? = null
    internal var vipCleanup: (() -> Unit)? = null
    internal var vipRefreshUi: (() -> Unit)? = null

    internal var latestUpdateInfo: UpdateInfo? = null
    internal var updateChecking = false
    internal var autoUpdateScheduled = false
    internal var pendingInstallApkFile: java.io.File? = null
    internal var brandUpdateDot: View? = null

    internal var features = ServerFeatures()
    internal var connected = false
    internal var bootGen = 0
    internal var pendingIncomingAudioUris: List<Uri> = emptyList()

    internal var activeTab = "online"
    internal var mineMode = "fav" // "fav" | "podcast" | "radio" | "hist" | "playlist:<id>"
    internal data class RequestIdentity(
        val tab: String,
        val mode: String,
        val query: String,
        val source: String,
        val targetId: String,
        val revision: Int
    )

    internal var selectedSource = ""
    internal var activeBoardId = ""
    internal var boardRawOffset = 0
    internal var boardHasMore = false
    internal var boardLoadingMore = false
    internal var boardLoading = false
    internal var boardError: String? = null
    internal var onlineReqRev = 0
    internal var activeOnlineReq: RequestIdentity? = null
    internal var onlineSearchMode = false
    internal var selectedLocalDir = ""
    internal var localQueryText = ""
    internal var localScanning = false
    internal var localError: String? = null
    internal var sweepBarActive = false
    internal var sweepPending: Runnable? = null
    internal var sweepShownAt = 0L
    internal var localScanAnim: ValueAnimator? = null
    internal var localTotal = 0
    internal var localRawOffset = 0
    internal var localDirs: List<String> = emptyList()
    internal var localDirCounts: Map<String, Int> = emptyMap()
    internal var localScanPollRunnable: Runnable? = null
    internal var localLoadingMore = false
    internal var localReqRev = 0
    internal var activeLocalReq: RequestIdentity? = null
    internal var podcastSourceMode = ""
    internal var podcastCountry = "cn"
    internal var podcastBoards: List<FeedBoard> = emptyList()
    internal var activePodcastBoardId = ""
    internal var podcastListFeeds: List<PodcastFeed> = emptyList()
    internal var podcastSearchResults: List<PodcastFeed> = emptyList()
    internal var loadingPodcastUrl: String? = null
    internal var backInvokedCallback: Any? = null
    internal var podcastSearchMode = false
    internal var podcastLoading = false
    internal var podcastError: String? = null
    internal var podcastReqRev = 0
    internal var activePodcastReq: RequestIdentity? = null
    internal var radioSourceMode = ""
    internal var radioCountry = ""
    internal var radioCountries: List<CountryOption> = emptyList()
    internal var radioBoards: List<FeedBoard> = emptyList()
    internal var activeRadioBoardId = ""
    internal var radioPublicStations: List<TrackItem> = emptyList()
    internal var radioSearchResults: List<TrackItem> = emptyList()
    internal var radioSearchMode = false
    internal var radioLoading = false
    internal var radioError: String? = null
    internal var radioReqRev = 0
    internal var activeRadioReq: RequestIdentity? = null
    internal var selectedPodcastCat = ""
    internal var selectedRadioCat = ""
    internal var onlineQueryText = ""
    internal var podcastQueryText = ""
    internal var radioQueryText = ""
    internal var mineQueryText = ""
    internal var suppressSearchWatcher = false
    internal var lastFocusedListPos = -1
    internal var restoreListFocusPending = false

    internal var boards: List<BoardInfo> = emptyList()
    internal var onlineTracks: List<TrackItem> = emptyList()
    internal var rawLocalTracks: MutableList<TrackItem> = mutableListOf()
    internal var localTracks: MutableList<TrackItem> = mutableListOf()
    internal var podcastFeeds: List<PodcastFeed> = emptyList()
    internal var askedNotifPerm = false
    internal var askedAudioPerm = false

    internal var radios: List<TrackItem> = emptyList()
    internal var favorites: List<TrackItem> = emptyList()

    internal var history: List<TrackItem> = emptyList()
    internal var playlists: List<PlaylistInfo> = emptyList()
    internal var progressMap: Map<String, Double> = emptyMap()
    internal var playedKeys: Set<String> = emptySet()
    internal var vips: List<VIPStatus> = emptyList()
    internal var vipsLoaded = false

    internal val downloadQueue = ArrayDeque<TrackItem>()
    internal var activeDownloadKey: String? = null
    internal var downloadDone = 0
    internal var downloadTotal = 0
    internal var checkingDownload = false
    internal var downloadRunning = false
    internal var downloadSeq = 0
    internal var downloadOk = 0
    internal var downloadSkipped = 0
    internal var downloadFail = 0
    internal var downloadLastErr = ""

    internal val loadedTabs = HashSet<String>()
    internal val tabScrollPos = HashMap<String, Pair<Int, Int>>()

    internal data class TabButtonViews(
        val container: LinearLayout,
        val icon: ImageView,
        val label: TextView,
        val kind: MuzikoIcons.Kind
    )

    internal lateinit var rootLayout: FrameLayout
    internal lateinit var headerWrap: LinearLayout
    internal lateinit var headerBar: LinearLayout
    internal lateinit var brandBox: LinearLayout
    internal lateinit var logoBadge: ImageView
    internal lateinit var headerTitleTv: TextView
    internal lateinit var headerActionsBox: LinearLayout

    internal lateinit var searchBarBox: LinearLayout
    internal lateinit var searchLeftSlot: LinearLayout
    internal lateinit var searchFieldBox: LinearLayout
    internal lateinit var searchEt: EditText
    internal lateinit var searchHintIconView: ImageView
    internal lateinit var searchClearBtn: TextView
    internal lateinit var searchActionBtn: ImageView
    internal var hasSearchLeftCapsule: Boolean = false
    internal var activeDropdown: PopupWindow? = null
    internal var searchHistoryPopupOpen = false
    internal var pendingMusicDirPick = false
    internal lateinit var chipsScroll: HorizontalScrollView
    internal lateinit var chipsContainer: LinearLayout
    internal lateinit var cardsScroll: HorizontalScrollView
    internal lateinit var cardsContainer: LinearLayout
    internal lateinit var slowNoticeOverlay: LinearLayout
    internal lateinit var slowNoticeTv: TextView
    internal lateinit var slowCancelBtn: TextView
    internal var toastPopup: PopupWindow? = null
    internal var toastPopTv: TextView? = null
    internal var toastIsError = false
    internal val toastHide = Runnable { dismissToastPopup() }

    internal lateinit var listCardWrap: FrameLayout
    internal lateinit var nowPlayingHost: FrameLayout
    internal lateinit var listScanBar: View
    internal var finishPullRefresh: ((Boolean) -> Unit)? = null
    internal lateinit var trackListView: ListView
    internal var pendingPinHeader: Runnable? = null
    internal lateinit var emptyHintBox: LinearLayout
    internal lateinit var emptyHintIcon: ImageView
    internal lateinit var emptyHintTv: TextView
    internal lateinit var emptyActionBtn: TextView
    internal lateinit var listSkeletonBox: LinearLayout
    internal var listSkeletonAnim: android.animation.ObjectAnimator? = null
    internal lateinit var loadMoreFooterWrap: FrameLayout
    internal lateinit var loadMoreFooterBtn: TextView
    internal lateinit var dockWrap: LinearLayout
    internal lateinit var dockMainRow: LinearLayout
    internal lateinit var dockDivider: View
    internal lateinit var downloadBar: FrameLayout
    internal lateinit var downloadSpin: ProgressBar
    internal lateinit var downloadStatusTv: TextView
    internal lateinit var downloadCancelBtn: TextView
    internal lateinit var downloadProgressView: View
    internal lateinit var miniBar: LinearLayout
    internal lateinit var miniTopRow: FrameLayout
    internal lateinit var miniLiveBadge: LinearLayout
    internal lateinit var miniLiveIcon: ImageView
    internal lateinit var miniLiveTv: TextView
    internal lateinit var miniProgressRow: LinearLayout
    internal lateinit var miniElapsedTv: TextView
    internal val isTv: Boolean by lazy { isTelevision() }
    internal lateinit var miniDurationTv: TextView
    internal lateinit var miniInfoBox: LinearLayout
    internal lateinit var miniCover: ImageView
    internal lateinit var miniTitle: TextView
    internal lateinit var miniSub: TextView
    internal lateinit var miniFavBtn: ImageView
    internal lateinit var miniLoopBtn: ImageView
    internal lateinit var miniPrevBtn: ImageView
    internal lateinit var miniPlayBtn: ImageView
    internal lateinit var miniNextBtn: ImageView
    internal lateinit var miniSpeedBtn: TextView
    internal lateinit var miniSleepBtn: ImageView
    internal lateinit var miniLyricBtn: ImageView
    internal lateinit var miniQueueBtn: ImageView
    internal lateinit var miniProgress: ProgressBar
    internal lateinit var bottomNav: LinearLayout
    internal val tabButtons = LinkedHashMap<String, TabButtonViews>()

    internal var displayedTracks: List<TrackItem> = emptyList()
    internal var displayedPodcastFeeds: List<PodcastFeed> = emptyList()
    internal var showingPodcastChannelList = false
    internal var boardQuery = ""
    internal var loadingPlaylistKey: String? = null
    internal var activePlaylistQueueKey: String? = null
    internal var activeQueueTitle: String = ""
    internal var queueSortMode: String = ""
    internal var activeLocalPlaylistId: String = ""
    internal val cloudPlaylists: HashMap<String, List<TrackItem>> = HashMap()
    internal val cloudPlLoading: HashSet<String> = HashSet()
    internal val cloudPlErrors: HashMap<String, String> = HashMap()
    internal var libPushing = false
    internal var listCols = 1

    internal val trackAdapter = object : BaseAdapter() {
        override fun getCount(): Int = (displayedTracks.size + listCols - 1) / listCols
        override fun getItem(p: Int): Any = displayedTracks[minOf(p * listCols, displayedTracks.lastIndex)]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View =
            wrapGridRow(convertView, position, displayedTracks.size, ::createTrackRowView) { cell, idx ->
                bindTrackRow(cell, displayedTracks[idx], idx)
            }
    }

    internal val podcastFeedAdapter = object : BaseAdapter() {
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


    internal val userStoreListener = object : UserStore.Listener {
        override fun onPersonalDataChanged() {
            refreshPersonalStateFromStore()
        }
    }

    internal var lastListEngineSig: String = ""
    internal var lastMiniVisualSig: String = ""
    internal var lastMiniPosSec: Int = -1
    internal var lastMiniDurSec: Int = -2

    internal val engineListener = object : PlaybackEngine.Listener {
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

    internal val serviceConn = object : ServiceConnection {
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
            selectedPodcastCat = b.getString("selected_podcast_cat", selectedPodcastCat)
            radioSourceMode = b.getString("radio_source_mode", radioSourceMode)
            activeRadioBoardId = b.getString("active_radio_board", activeRadioBoardId)
            selectedRadioCat = b.getString("selected_radio_cat", selectedRadioCat)
            lastFocusedListPos = b.getInt("last_focused_pos", -1)
        }
        cachedTabOrder().let { cached ->
            if (activeTab !in cached) activeTab = cached.first()
        }
        setContentView(buildMainLayout())
        if (!rootLayout.isInTouchMode || isTv) {
            restoreListFocusPending = true
            rootLayout.post { if (isUiAlive()) focusActiveTabButton() }
        }
        refreshPersonalStateFromStore()
        applyTheme()
        applyCompactLayoutForOrientation()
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

    override fun onResume() {
        super.onResume()
        val pendingApk = pendingInstallApkFile
        if (pendingApk != null && (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls())) {
            pendingInstallApkFile = null
            if (pendingApk.isFile) installDownloadedApk(pendingApk)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        syncSearchFieldBorder(windowFocused = hasFocus)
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
        outState.putString("selected_podcast_cat", selectedPodcastCat)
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

    internal fun seekByStep(sign: Int) {
        val eng = playerService?.engine ?: return
        if (eng.durationMs <= 0) return
        val step = if (eng.currentTrack?.kind == "podcast") 15_000 else 5_000
        eng.seekTo((eng.currentPositionMs + sign * step).coerceIn(0, eng.durationMs))
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (event != null && nowPlayingDialog?.isShowing == true && nowPlayingDialog?.handleKeyDown(keyCode, event) == true) return true
        val eng = playerService?.engine
        when (keyCode) {
            KeyEvent.KEYCODE_MENU -> {
                val focused = currentFocus
                val cellInfo = focused?.takeIf { isDescendantOf(it, trackListView) }?.let(::findCellFocusInfo)
                if (cellInfo != null) {
                    showTrackContextMenu(cellInfo.cell, cellInfo.cellIdx)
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
                KeyEvent.KEYCODE_L -> { if (eng?.currentTrack?.supportsLyrics == true) openNowPlaying(2); return true }
                KeyEvent.KEYCODE_Q -> { openNowPlaying(1); return true }
                KeyEvent.KEYCODE_SLASH -> { if (searchBarBox.visibility == View.VISIBLE) { searchEt.requestFocus(); searchEt.post { showSearchHistoryDropdown(allowNonTouch = true) }; return true } }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    internal fun exitApp() {
        playerService?.stopAndExit() ?: stopService(Intent(this, PlayerService::class.java))
        EmbeddedCore.close()
        finishAndRemoveTask()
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
    internal val searchBarRect = android.graphics.Rect()

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (ev.action == MotionEvent.ACTION_DOWN && searchEt.hasFocus()) {
            searchBarBox.getGlobalVisibleRect(searchBarRect)
            if (!searchBarRect.contains(ev.rawX.toInt(), ev.rawY.toInt())) hideKeyboard()
        }
        return super.dispatchTouchEvent(ev)
    }

    private fun focusDockFromNowPlaying(): Boolean {
        if (miniBar.visibility == View.VISIBLE) {
            if (miniPlayBtn.isShown && miniPlayBtn.isFocusable && miniPlayBtn.requestFocus()) return true
            if (miniBar.collectFocusables().firstOrNull()?.requestFocus() == true) return true
        }
        return focusActiveTabButton()
    }

    private fun handleDockDpad(code: Int, focused: View, onMoveUp: () -> Boolean): Boolean {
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
            if (code == KeyEvent.KEYCODE_DPAD_UP) { onMoveUp(); return true }
        } else {
            val inNav = isDescendantOf(focused, bottomNav)
            if (inNav) {
                if (code == KeyEvent.KEYCODE_DPAD_DOWN) return true
                if (code == KeyEvent.KEYCODE_DPAD_UP) {
                    if (miniBar.visibility == View.VISIBLE && miniBar.collectFocusables().firstOrNull()?.requestFocus() == true) return true
                    onMoveUp()
                    return true
                }
            } else {
                if (code == KeyEvent.KEYCODE_DPAD_DOWN) { focusActiveTabButton(); return true }
                if (code == KeyEvent.KEYCODE_DPAD_UP) { onMoveUp(); return true }
            }
        }
        return false
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action != KeyEvent.ACTION_DOWN) return super.dispatchKeyEvent(event)
        val code = event.keyCode
        val isDpad = code == KeyEvent.KEYCODE_DPAD_UP || code == KeyEvent.KEYCODE_DPAD_DOWN ||
            code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT
        if (!isDpad || activeDropdown?.isShowing == true) return super.dispatchKeyEvent(event)
        restoreListFocusPending = false
        if ((event.metaState and (KeyEvent.META_SHIFT_MASK or KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)) != 0) {
            return super.dispatchKeyEvent(event)
        }
        if (!::rootLayout.isInitialized) return super.dispatchKeyEvent(event)

        val focused = rootLayout.findFocus()
        if (nowPlayingDialog?.isShowing == true) {
            if (focused != null && isDescendantOf(focused, dockWrap)) {
                if (handleDockDpad(code, focused) { nowPlayingDialog?.focusFromDock() == true }) return true
                return super.dispatchKeyEvent(event)
            }
            return if (nowPlayingDialog?.handleDispatchKeyEvent(event) { focusDockFromNowPlaying() } == true) true else super.dispatchKeyEvent(event)
        }
        if (focused == null) {
            if (focusActiveTabButton() || focusFirstContentItemOrDock()) return true
            return super.dispatchKeyEvent(event)
        }

        // L3a: 焦点在列表数据单元格内（单列/多列统一按行/列与 3 段子焦点导航：0图标 / 1行 / 2更多）
        val cellInfo = if (isDescendantOf(focused, trackListView)) findCellFocusInfo(focused) else null
        if (cellInfo != null) {
            val cols = activeListCols().coerceAtLeast(1)
            val rowCount = currentListAdapter()?.count ?: 0
            val (rowPos, colIdx, subIdx) = Triple(cellInfo.rowPos, cellInfo.colIdx, cellInfo.subIdx)
            lastFocusedListPos = cellInfo.cellIdx
            when (code) {
                KeyEvent.KEYCODE_DPAD_LEFT -> {
                    when {
                        subIdx > 0 -> focusListCell(rowPos, colIdx, movingDown = false, subIdx = subIdx - 1)
                        colIdx > 0 -> focusListCell(rowPos, colIdx - 1, movingDown = false, subIdx = 2)
                        else -> focusHeaderFromListTop()
                    }
                    return true
                }
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    when {
                        subIdx < 2 -> focusListCell(rowPos, colIdx, movingDown = true, subIdx = subIdx + 1)
                        colIdx + 1 < cols && findVisibleCellView(rowPos, colIdx + 1, fallback = false) != null ->
                            focusListCell(rowPos, colIdx + 1, movingDown = true, subIdx = 0)
                        else -> focusActiveTabButton()
                    }
                    return true
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (rowPos + 1 < rowCount) {
                        focusListCell(rowPos + 1, colIdx, movingDown = true, subIdx = subIdx)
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
                        focusListCell(rowPos - 1, colIdx, movingDown = false, subIdx = subIdx)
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

        if (focused === loadMoreFooterBtn || focused === emptyActionBtn) {
            if (code == KeyEvent.KEYCODE_DPAD_UP && focused === loadMoreFooterBtn && (currentListAdapter()?.count ?: 0) > 0) {
                focusListCell((currentListAdapter()?.count ?: 1) - 1, 0, movingDown = false)
            } else if (code == KeyEvent.KEYCODE_DPAD_UP || code == KeyEvent.KEYCODE_DPAD_LEFT) focusHeaderFromListTop()
            else focusActiveTabButton()
            return true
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
            if (handleDockDpad(code, focused) { focusContentFromDock(); true }) return true
        }

        return super.dispatchKeyEvent(event)
    }

    internal var preservingBarFocus = false

    internal fun requestNotificationPermOnce() {
        if (askedNotifPerm || Build.VERSION.SDK_INT < 33) return
        askedNotifPerm = true
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQ_PERM_NOTIF)
        }
    }

    internal fun requestAudioPermOnce() {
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
    internal fun openMusicDirPickerFallback() {
        showInputDialog(tr("选择目录", "Choose Folder"), message = tr("输入本机音乐目录路径", "Enter local music folder path"), hint = "/storage/emulated/0/Music", initial = MuzikoConfig.getMusicDir(this), singleLine = true) { path ->
            path.trim().takeIf { it.isNotEmpty() }?.let { applyMusicDir(it) }
        }
    }

    override fun onDestroy() {
        if (::miniPlayBtn.isInitialized) syncBreathing(miniPlayBtn, false)
        localScanAnim?.cancel()
        localScanAnim = null
        listSkeletonAnim?.cancel()
        listSkeletonAnim = null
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
        dismissToastPopup()
        activeDropdown?.dismiss()
        updateDialog?.dismissImmediate()
        aboutDialog?.dismissImmediate()
        vipCleanup?.invoke(); vipCleanup = null
        vipRefreshUi = null
        vipDialog?.dismissImmediate()
        nowPlayingDialog?.dismissImmediate()
        super.onDestroy()
    }

    internal fun isUiAlive(): Boolean = !isFinishing && !isDestroyed

    internal fun beginOnlineRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("online", mode, query, source, targetId, ++onlineReqRev)
        activeOnlineReq = req
        return req
    }

    internal fun isOnlineRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeOnlineReq == req

    internal fun invalidateOnlineRequests() {
        onlineReqRev++
        activeOnlineReq = null
        boardLoading = false
        boardLoadingMore = false
    }

    internal fun beginLocalRequest(mode: String, query: String, dir: String): RequestIdentity {
        val req = RequestIdentity("library", mode, query, dir, "", ++localReqRev)
        activeLocalReq = req
        return req
    }

    internal fun isLocalRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeLocalReq == req

    internal fun beginPodcastRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("podcast", mode, query, source, targetId, ++podcastReqRev)
        activePodcastReq = req
        return req
    }

    internal fun isPodcastRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activePodcastReq == req

    internal fun invalidatePodcastRequests() {
        podcastReqRev++
        activePodcastReq = null
        podcastLoading = false
    }

    internal fun beginRadioRequest(mode: String, query: String, source: String, targetId: String): RequestIdentity {
        val req = RequestIdentity("radio", mode, query, source, targetId, ++radioReqRev)
        activeRadioReq = req
        return req
    }

    internal fun isRadioRequestActive(req: RequestIdentity): Boolean = isUiAlive() && activeRadioReq == req

    internal fun invalidateRadioRequests() {
        radioReqRev++
        activeRadioReq = null
        radioLoading = false
    }

    internal fun invalidateAllRequests() {
        invalidateOnlineRequests()
        localReqRev++
        activeLocalReq = null
        localLoadingMore = false
        invalidatePodcastRequests()
        invalidateRadioRequests()
    }

    internal fun refreshPersonalStateFromStore() {
        favorites = userStore.getFavorites()

        history = userStore.getHistory()
        playlists = userStore.getPlaylists()
        progressMap = userStore.getAllProgressSec()
        playedKeys = userStore.getPlayedKeys()
        if (activeTab == "mine") {
            renderMineTab()
        } else {
            notifyAdapterPreservingFocus(trackAdapter)
        }
        updateMiniPlayer()
        nowPlayingDialog?.takeIf { it.isShowing }?.refresh()
    }

    internal fun applyImportedState(keepTab: Boolean = false) {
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

    internal fun bootstrapCoreAndConnect() {
        runIo {
            try {
                val reopened = !EmbeddedCore.isRunning
                EmbeddedCore.open(this, EmbeddedCore.musicDir(this))
                if (reopened) userStore.reloadFromCore()
                main.post { connectAndLoad() }
            } catch (e: Throwable) {
                main.post { toast(tr("服务启动失败：${e.message}", "Core start failed: ${e.message}"), isError = true) }
            }
        }
    }

    internal fun isTabEnabled(tab: String, feat: ServerFeatures): Boolean = when (tab) {
        "online" -> feat.online && feat.onlineSources.isNotEmpty()
        "library" -> feat.sources.contains("library")
        "podcast" -> feat.podcast
        "radio" -> feat.radio
        else -> true
    }

    internal fun orderedTabs(feat: ServerFeatures): List<String> {
        val out = ArrayList<String>(5)
        for (src in feat.sources) {
            if ((src == "library" || src == "online" || src == "radio" || src == "podcast") && isTabEnabled(src, feat) && !out.contains(src)) {
                out.add(src)
            }
        }
        out.add("mine")
        return out
    }

    internal fun cachedTabOrder(): List<String> {
        val raw = getSharedPreferences("muziko_ui", MODE_PRIVATE).getString("tab_order", null).orEmpty()
        val parsed = raw.split(',').filter { it in setOf("library", "online", "podcast", "radio", "mine") }.distinct()
        if (parsed.isEmpty()) return listOf("library", "online", "podcast", "radio", "mine")
        return if ("mine" in parsed) parsed else parsed + "mine"
    }

    internal fun applyFeatureVisibility() {
        val visible = orderedTabs(features)
        val sameOrder = bottomNav.childCount == visible.size &&
            visible.indices.all { i -> bottomNav.getChildAt(i) === tabButtons[visible[i]]?.container }
        if (!sameOrder) {
            preserveFocusInContainer(bottomNav) {
                bottomNav.removeAllViews()
                visible.forEachIndexed { idx, k ->
                    val holder = tabButtons[k] ?: return@forEachIndexed
                    holder.container.visibility = View.VISIBLE
                    val lp = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
                        if (idx > 0) leftMargin = dp(4)
                    }
                    bottomNav.addView(holder.container, lp)
                }
            }
            syncDockLayout()
        }
        if (features.remoteError.isEmpty()) {
            val serialized = visible.joinToString(",")
            val prefs = getSharedPreferences("muziko_ui", MODE_PRIVATE)
            if (prefs.getString("tab_order", null) != serialized) {
                prefs.edit().putString("tab_order", serialized).apply()
            }
        }
        if (!visible.contains(activeTab)) {
            activeTab = visible.firstOrNull() ?: "mine"
            updateTabStyles()
        }
    }

    internal fun applySourcesReload(feat: ServerFeatures, fetchedVips: List<VIPStatus>): Boolean {
        invalidateOnlineRequests()
        invalidatePodcastRequests()
        invalidateRadioRequests()
        setSearchTextSilently("")
        localQueryText = ""
        features = feat
        vips = fetchedVips
        vipsLoaded = true
        boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); boardHasMore = false; onlineSearchMode = false; boardError = null
        cloudPlaylists.clear(); cloudPlLoading.clear(); cloudPlErrors.clear()
        podcastFeeds = emptyList(); selectedPodcastCat = ""; podcastBoards = emptyList(); podcastListFeeds = emptyList(); activePodcastBoardId = ""; podcastSearchMode = false; podcastSearchResults = emptyList(); loadingPodcastUrl = null; podcastError = null
        radios = emptyList(); selectedRadioCat = ""; radioBoards = emptyList(); radioPublicStations = emptyList(); activeRadioBoardId = ""; radioCountries = emptyList(); radioSearchMode = false; radioSearchResults = emptyList()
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
        val prevTab = activeTab
        applyFeatureVisibility()
        toast(feat.message.ifEmpty { tr("音源配置已更新", "Sources updated") })
        val parts = feat.focus.split(":", limit = 2)
        val tab = parts.getOrNull(0).orEmpty()
        val id = parts.getOrNull(1).orEmpty()
        if (tab.isNotEmpty() && isTabEnabled(tab, feat)) {
            when (tab) {
                "online" -> if (id.isNotEmpty() && id in feat.onlineSources) { selectedSource = id; userStore.setOnlineSource(id) }
                "podcast" -> if (id.isNotEmpty() && id in feat.podcastSources) { podcastSourceMode = id; userStore.setPodcastSource(id) }
                "radio" -> if (id.isNotEmpty() && id in feat.radioSources) { radioSourceMode = id; userStore.setRadioSource(id) }
            }
            if (activeTab == tab) ensureTabLoaded(tab, force = true) else switchTab(tab)
            return true
        }
        if (activeTab != "library" || prevTab != "library") ensureTabLoaded(activeTab, force = activeTab != "library")
        return false
    }

    internal fun beginBootConnect() { syncSweepBar(true) }
    internal fun endBootConnect() { syncSweepBar(false) }

    internal fun connectAndLoad() {
        val gen = ++bootGen
        vipsLoaded = false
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
                        vipsLoaded = true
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
                    scheduleAutoUpdateCheck()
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
                    vipsLoaded = true
                    if (activeTab == "mine") renderMineTab()
                    toast(tr("音频服务连接异常：${e.message}", "Core connection error: ${e.message}"), isError = true)
                }
            }
        }
    }

    internal fun ensureTabLoaded(tab: String, force: Boolean = false) {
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
                        val firstErr = if (target != null && boot.firstBoardId == target.id && boot.tracks.isEmpty()) boot.firstError else ""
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
                            if (target != null) activeBoardId = target.id
                            if (firstErr.isNotEmpty()) {
                                boardError = firstErr
                                if (!onlineSearchMode) {
                                    activeOnlineReq = req.copy(mode = "board", targetId = activeBoardId)
                                    onlineTracks = emptyList()
                                    boardRawOffset = 0
                                    boardHasMore = false
                                }
                            } else {
                                boardError = null
                                if (!onlineSearchMode) {
                                    activeOnlineReq = req.copy(mode = "board", targetId = activeBoardId)
                                    onlineTracks = rawTracks.distinctBy { it.key }
                                    boardRawOffset = rawTracks.size
                                    boardHasMore = res.hasMore && boardRawOffset < 500
                                }
                                loadedTabs.add("online")
                            }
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
                if (features.feedIsRemote("podcast", podcastSourceMode)) {
                    podcastSearchMode = false
                    loadPodcastBoard(activePodcastBoardId)
                } else {
                    loadBuiltinPodcastFeeds()
                }
            }
            "radio" -> {
                if (features.feedIsRemote("radio", radioSourceMode)) {
                    val regionId = features.feedRegionId("radio")
                    loadRadioBoard(if (regionId.isNotEmpty() && radioSourceMode == regionId) activeRadioBoardId else "")
                } else {
                    loadBuiltinRadios()
                }
            }
            "mine" -> {
                loadedTabs.add("mine")
                renderActiveTab()
            }
        }
    }

    internal fun loadBuiltinPodcastFeeds() {
        val req = beginPodcastRequest("init", "", podcastSourceMode, activePodcastBoardId)
        podcastLoading = true
        podcastError = null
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
                    if (activeTab == "podcast") renderActiveTab()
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

    internal fun loadBuiltinRadios() {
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
                    if (activeTab == "radio") renderActiveTab()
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

    internal var slowLoadRunnable: Runnable? = null

    internal val zhCollator: Comparator<Any> by lazy {
        if (Build.VERSION.SDK_INT >= 24) {
            android.icu.text.Collator.getInstance(Locale.CHINA).apply {
                strength = android.icu.text.Collator.PRIMARY
                (this as? android.icu.text.RuleBasedCollator)?.setNumericCollation(true)
            }
        } else {
            Collator.getInstance(Locale.CHINA).apply { strength = Collator.PRIMARY }
        }
    }

    internal val collStackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)

    internal val downloadDirs = java.util.concurrent.ConcurrentHashMap<String, String>()

    internal var lastSearchBarW = 0

    internal val flagSupportCache = HashMap<String, Boolean>()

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

    internal fun copyToClipboard(text: String) {
        if (text.isEmpty()) return
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager ?: return
        cm.setPrimaryClip(android.content.ClipData.newPlainText("muziko", text))
        toast(tr("已复制", "Copied"))
    }

    internal fun openExternalUrl(url: String) {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
        val resolved = intent.resolveActivity(packageManager)
        val isStub = resolved == null ||
            resolved.packageName.contains("stub", ignoreCase = true) ||
            resolved.className.contains("stub", ignoreCase = true)
        if (!isStub && runCatching { startActivity(intent); true }.getOrDefault(false)) return
        if (url.isNotEmpty()) {
            (getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager)
                ?.setPrimaryClip(android.content.ClipData.newPlainText("muziko", url))
        }
        toast(tr("未检测到浏览器，已复制链接", "No browser found — link copied"))
    }

    internal fun formatSec(sec: Int): String = String.format("%02d:%02d", sec / 60, sec % 60)

    internal fun dismissToastPopup() {
        toastPopup?.let { runCatching { if (it.isShowing) it.dismiss() } }
        toastPopup = null
        toastPopTv = null
    }

    internal fun styleToast() {
        val bgColor = if (toastIsError) currentTheme.danger else currentTheme.text
        val fgColor = if (toastIsError) Color.WHITE else currentTheme.bg
        toastPopTv?.let { it.background = roundRect(bgColor, dp(19)); it.setTextColor(fgColor) }
    }

    internal fun toast(msg: String, isError: Boolean = false, persist: Boolean = false) {
        if (msg.isEmpty() || !isUiAlive()) return
        main.removeCallbacks(toastHide)
        val dismissible = persist && !libPushing
        toastIsError = isError
        dismissToastPopup()
        val anchor: View? = listOfNotNull(
            MuzikoCardDialog.topAnchorView(this),
            window?.decorView
        ).firstOrNull { it.windowToken != null }
        if (anchor == null) {
            window?.decorView?.post { if (isUiAlive()) toast(msg, isError, persist) }
            return
        }
        val tv = TextView(this).apply {
            text = if (dismissible) "$msg  ×" else msg
            textSize = 13.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = android.view.Gravity.CENTER
            maxLines = 3
            ellipsize = android.text.TextUtils.TruncateAt.END
            maxWidth = (resources.displayMetrics.widthPixels - dp(48)).coerceAtLeast(dp(180))
            setPadding(dp(18), dp(10), dp(18), dp(10))
            background = roundRect(if (isError) currentTheme.danger else currentTheme.text, dp(19))
            setTextColor(if (isError) Color.WHITE else currentTheme.bg)
            if (dismissible) setOnClickListener { main.removeCallbacks(toastHide); dismissToastPopup() }
        }
        val pop = PopupWindow(tv, ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, false).apply {
            isTouchable = dismissible
            isOutsideTouchable = false
            setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
            elevation = dp(12).toFloat()
        }
        toastPopTv = tv
        toastPopup = pop
        runCatching { pop.showAtLocation(anchor, android.view.Gravity.CENTER, 0, 0) }
        if (!persist) main.postDelayed(toastHide, if (isError || msg.length >= 20) 3500L else 2000L)
    }

}

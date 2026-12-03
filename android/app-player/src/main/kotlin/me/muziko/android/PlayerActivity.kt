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
import android.view.WindowInsetsController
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
import android.widget.Toast
import me.muziko.core.MuzikoConfig
import me.muziko.core.PermissionHelper
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * 众乐乐 Android 纯原生 Kotlin 播放器主界面（全面对标 Web Player 与 Apple 端）：
 * - 5 套 Web 主题（瓷白 / 流光 / 素笺 / 暗夜 / 暮蓝）全域实时切换
 * - 顶栏品牌点击打开「关于」弹窗（含 5 色主题切换与「使用概览」实时运行时长）；按当前页展示「会员 / 重扫 / 数据」入口
 * - 完整功能：发现（音源与榜单胶囊 + 失败重试 + 批量下载）、曲库（全部合集筛选 + 重扫）、播客、电台、我的（胶囊切换 + 内联曲目列表）
 * - 保留 Android TV 遥控器 D-pad 焦点框、菜单键与媒体快捷键
 */
class PlayerActivity : Activity() {
    private val io = ThreadPoolExecutor(4, 4, 30L, TimeUnit.SECONDS, LinkedBlockingQueue()).apply { allowCoreThreadTimeOut(true) }
    private val main = Handler(Looper.getMainLooper())
    private fun runIo(block: () -> Unit) {
        if (!io.isShutdown && isUiAlive()) try { io.execute(block) } catch (_: java.util.concurrent.RejectedExecutionException) {}
    }
    private val client = MuzikoClient()
    private lateinit var userStore: UserStore

    private val launchedAtMs = System.currentTimeMillis()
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
    private var selectedPodcast: PodcastFeed? = null
    private var podcastSourceMode = ""
    private var podcastCountry = "cn"
    private var podcastBoards: List<PodcastBoard> = emptyList()
    private var activePodcastBoardId = ""
    private var podcastListFeeds: List<PodcastFeed> = emptyList()
    private var podcastSearchResults: List<PodcastFeed> = emptyList()
    private var podcastInEpisodes = false
    private var podcastFeedScrollPos: Pair<Int, Int>? = null
    private var backInvokedCallback: Any? = null
    private var podcastSearchMode = false
    private var podcastUnheardOnly = false
    private var podcastLoading = false
    private var bgPodcastLoading = 0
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
    private var suppressSearchWatcher = false
    private var lastFocusedListPos = -1
    private var restoreListFocusPending = false

    private var boards: List<BoardInfo> = emptyList()
    private var onlineTracks: List<TrackItem> = emptyList()
    private var localTracks: MutableList<TrackItem> = mutableListOf()
    private var podcastFeeds: List<PodcastFeed> = emptyList()
    private var askedNotifPerm = false
    private var askedAudioPerm = false
    private var podcastEpisodes: List<TrackItem> = emptyList()
    private var radios: List<TrackItem> = emptyList()
    private var favorites: List<TrackItem> = emptyList()
    private var podcastFavEpisodes: List<TrackItem> = emptyList()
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
    private lateinit var headerDivider: View
    private lateinit var brandBox: LinearLayout
    private lateinit var logoBadge: ImageView
    private lateinit var headerTitleTv: TextView
    private lateinit var headerSubTv: TextView
    private lateinit var headerActionsBox: LinearLayout
    private var headerScrolled = false

    private lateinit var searchBarBox: LinearLayout
    private lateinit var searchLeftSlot: LinearLayout
    private lateinit var searchEt: EditText
    private lateinit var searchClearBtn: TextView
    private lateinit var searchActionBtn: TextView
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
    private var activeToast: Toast? = null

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
    private var showingMinePodcasts = false
    private var activePlaylistIdForRows: String? = null
    private var listCols = 1

    private fun activeListCols(): Int = if (showingMinePodcasts) 1 else listCols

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
        bindCell: (LinearLayout, Int) -> Unit
    ): View {
        if (listCols == 1) {
            val cell = (convertView as? LinearLayout)?.takeIf { it.getTag(R_GRID_TAG) == null }
                ?: createCell().also(::attachCellInteraction)
            cell.setTag(R_GRID_IDX_TAG, rowPos)
            cell.setTag(R_GRID_ROW_TAG, rowPos)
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
                cell.setTag(R_GRID_IDX_TAG, idx)
                cell.setTag(R_GRID_ROW_TAG, rowPos)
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
        override fun getCount(): Int = (displayedPodcastFeeds.size + listCols - 1) / listCols
        override fun getItem(p: Int): Any = displayedPodcastFeeds[minOf(p * listCols, displayedPodcastFeeds.lastIndex)]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View =
            wrapGridRow(convertView, position, displayedPodcastFeeds.size, ::createPodcastFeedRowView) { cell, idx ->
                bindPodcastFeedRow(cell, displayedPodcastFeeds[idx])
            }
    }

    private val minePodcastAdapter = object : BaseAdapter() {
        override fun getCount(): Int = podcastFavEpisodes.size + displayedPodcastFeeds.size
        override fun getItem(p: Int): Any = if (p < podcastFavEpisodes.size) podcastFavEpisodes[p] else displayedPodcastFeeds[p - podcastFavEpisodes.size]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getViewTypeCount(): Int = 2
        override fun getItemViewType(position: Int): Int = if (position < podcastFavEpisodes.size) 0 else 1
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val row = if (position < podcastFavEpisodes.size) {
                val r = (convertView as? LinearLayout) ?: createTrackRowView().also(::attachCellInteraction)
                bindTrackRow(r, podcastFavEpisodes[position], position)
                r
            } else {
                val r = (convertView as? LinearLayout) ?: createPodcastFeedRowView().also(::attachCellInteraction)
                bindPodcastFeedRow(r, displayedPodcastFeeds[position - podcastFavEpisodes.size])
                r
            }
            row.setTag(R_GRID_IDX_TAG, position)
            row.setTag(R_GRID_ROW_TAG, position)
            row.setTag(R_GRID_COL_TAG, 0)
            row.isFocusable = true
            return row
        }
    }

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
                if (showingMinePodcasts) notifyAdapterPreservingFocus(minePodcastAdapter)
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
        else -> false
    }

    private fun syncBackCallback(unregister: Boolean = false) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val need = !unregister && (isTv || activeDropdown != null || (activeTab == "podcast" && podcastInEpisodes) || isInSearchMode())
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
        if (activeTab == "podcast" && podcastInEpisodes) {
            leavePodcastChannel()
            if (!rootLayout.isInTouchMode || isTv) focusFirstContentItemOrDock()
            return true
        }
        if (isInSearchMode()) {
            onlineSearchMode = false; podcastSearchMode = false; podcastSearchResults = emptyList(); radioSearchMode = false
            when (activeTab) {
                "online" -> onlineQueryText = ""
                "library" -> { localQueryText = ""; loadLocalPage(reset = true) }
                "podcast" -> podcastQueryText = ""
                "radio" -> radioQueryText = ""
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
        val active = items.firstOrNull { (it as? TextView)?.typeface?.isBold == true } ?: items.first()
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
        activeToast?.cancel(); activeToast = null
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
        podcastFavEpisodes = userStore.getPodcastFavEpisodes()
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
        val trimmed = url
        beginBootConnect()
        runIo {
            try {
                client.setRemote(trimmed)
                main.post {
                    localTracks.clear(); localDirs = emptyList(); localDirCounts = emptyMap(); localTotal = 0; selectedLocalDir = ""
                    boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); onlineSearchMode = false; boardError = null
                    podcastFeeds = emptyList(); podcastListFeeds = emptyList(); podcastSearchResults = emptyList(); selectedPodcast = null; podcastInEpisodes = false; podcastSearchMode = false; podcastEpisodes = emptyList(); podcastError = null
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

    private fun applySourcesReload(feat: ServerFeatures, fetchedVips: List<VIPStatus>) {
        val prev = features
        setSearchTextSilently("")
        localQueryText = ""
        features = feat
        vips = fetchedVips
        boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); boardHasMore = false; onlineSearchMode = false; boardError = null
        podcastFeeds = emptyList(); selectedPodcast = null; podcastEpisodes = emptyList(); podcastBoards = emptyList(); podcastListFeeds = emptyList(); activePodcastBoardId = ""; podcastSearchMode = false; podcastSearchResults = emptyList(); podcastInEpisodes = false; podcastError = null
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
            switchTab(tab)
            break
        }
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
                            podcastInEpisodes = false
                            podcastSearchMode = false
                            loadedTabs.add("podcast")
                            if (features.feedIsRemote("podcast", podcastSourceMode) && podcastListFeeds.isEmpty()) {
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
                if (activeTab == "radio") renderActiveTab()
                runIo {
                    try {
                        val list = client.fetchRadios()
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
                            radios = list
                            loadedTabs.add("radio")
                            if (features.feedIsRemote("radio", radioSourceMode) && radioPublicStations.isEmpty()) {
                                val regionId = features.feedRegionId("radio")
                                loadRadioBoard(if (regionId.isNotEmpty() && radioSourceMode == regionId) activeRadioBoardId else "")
                            } else if (activeTab == "radio") {
                                renderActiveTab()
                            }
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!isRadioRequestActive(req)) return@post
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
            setPadding(dp(10), dp(8), dp(16), dp(6))
            setOnClickListener { hideKeyboard() }
            isFocusable = false
            isFocusableInTouchMode = false
        }
        brandBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), dp(4), dp(10), dp(4))
            isFocusable = true
            contentDescription = tr("众乐乐 设置与关于", "Muziko Settings & About")
            setOnClickListener { showAboutDialog() }
        }
        logoBadge = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER
            elevation = dp(2).toFloat()
        }
        brandBox.addView(logoBadge, LinearLayout.LayoutParams(dp(36), dp(36)).apply { rightMargin = dp(10) })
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
        headerDivider = View(this).apply { visibility = View.INVISIBLE }
        val headerRowWrap = FrameLayout(this).apply {
            addView(headerBar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        headerWrap.addView(headerRowWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        headerWrap.addView(headerDivider, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

        // 搜索栏（左侧支持自适应源/目录胶囊，三段统一高度 46dp）
        val searchBarH = dp(46)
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
        searchClearBtn = TextView(this).apply {
            text = "×"
            textSize = 16f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
            isFocusable = true
            visibility = View.GONE
            setOnClickListener {
                setSearchTextSilently("")
                when (activeTab) {
                    "online" -> { onlineQueryText = ""; if (onlineSearchMode) performSearch() }
                    "library" -> { if (localQueryText.isNotEmpty()) { localQueryText = ""; loadLocalPage(reset = true) } }
                    "podcast" -> { podcastQueryText = ""; if (podcastSearchMode) performSearch() }
                    "radio" -> { radioQueryText = ""; if (radioSearchMode) performSearch() else renderRadioTab() }
                }
            }
        }
        searchEt = EditText(this).apply {
            textSize = 14f
            setSingleLine(true)
            gravity = Gravity.CENTER_VERTICAL
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setPadding(dp(14), 0, dp(14), 0)
            setOnFocusChangeListener { _, hasFocus ->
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
                    searchClearBtn.visibility = if (raw.isNotEmpty()) View.VISIBLE else View.GONE
                    if (raw.isNotEmpty()) activeDropdown?.dismiss()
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
                    }
                }
            })
        }
        searchActionBtn = TextView(this).apply {
            text = tr("搜索", "Search")
            textSize = 14f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
            isFocusable = true
            setPadding(dp(15), 0, dp(15), 0)
            setOnClickListener { performSearch() }
        }
        searchBarBox.addView(searchLeftSlot, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, searchBarH).apply { rightMargin = dp(8) })
        searchBarBox.addView(searchEt, LinearLayout.LayoutParams(0, searchBarH, 1f).apply { rightMargin = dp(4) })
        searchBarBox.addView(searchClearBtn, LinearLayout.LayoutParams(dp(34), searchBarH).apply { rightMargin = dp(4) })
        searchBarBox.addView(searchActionBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, searchBarH))
        listHeaderBox.addView(searchBarBox)

        // 主胶囊筛选栏（音源 / 合集 / 分类 / 我的胶囊）
        chipsScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            isHorizontalFadingEdgeEnabled = true
            setFadingEdgeLength(dp(24))
            setPadding(dp(2), dp(2), dp(2), dp(8))
        }
        chipsContainer = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        chipsScroll.addView(chipsContainer)
        listHeaderBox.addView(chipsScroll)

        // 次级横向胶囊栏（官方榜单胶囊 / 播客频道）
        cardsScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            isHorizontalFadingEdgeEnabled = true
            setFadingEdgeLength(dp(24))
            setPadding(dp(2), 0, dp(2), dp(8))
            visibility = View.GONE
        }
        cardsContainer = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        cardsScroll.addView(cardsContainer)
        listHeaderBox.addView(cardsScroll)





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
        trackListView = ListView(this).apply {
            divider = null
            dividerHeight = dp(4)
            setPadding(dp(12), dp(60), dp(12), dp(148))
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
            var pullStartY = -1f
            var pullReady = false
            val pullThreshold = dp(72).toFloat()
            val maxPullShift = dp(32).toFloat()
            setOnTouchListener { v, ev ->
                val atTop = firstVisiblePosition == 0 && (childCount == 0 || getChildAt(0).top >= paddingTop)
                when (ev.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        v.animate().cancel()
                        pullStartY = if (atTop) ev.rawY else -1f
                        pullReady = false
                    }
                    MotionEvent.ACTION_MOVE -> {
                        if (!atTop) {
                            if (pullStartY >= 0f) { pullStartY = -1f; pullReady = false; v.translationY = 0f }
                        } else if (pullStartY < 0f) {
                            pullStartY = ev.rawY
                        } else {
                            val dy = ev.rawY - pullStartY
                            if (dy > dp(8)) {
                                v.translationY = ((dy - dp(8)) * 0.35f).coerceAtMost(maxPullShift)
                                pullReady = dy >= pullThreshold
                            } else if (v.translationY != 0f) {
                                v.translationY = 0f
                                pullReady = false
                            }
                        }
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        val fire = ev.actionMasked == MotionEvent.ACTION_UP && pullReady
                        pullStartY = -1f; pullReady = false
                        if (v.translationY != 0f) v.animate().translationY(0f).setDuration(160L).start()
                        if (fire) {
                            v.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                            refreshCurrentTab()
                        }
                    }
                }
                false
            }
            setOnScrollListener(object : AbsListView.OnScrollListener {
                override fun onScrollStateChanged(view: AbsListView?, scrollState: Int) {
                    if (scrollState == AbsListView.OnScrollListener.SCROLL_STATE_TOUCH_SCROLL) hideKeyboard()
                }
                override fun onScroll(view: AbsListView?, firstVisibleItem: Int, visibleItemCount: Int, totalItemCount: Int) {
                    val scrolled = firstVisibleItem > 0 || (getChildAt(0)?.let { it.top < paddingTop - dp(4) } ?: false)
                    if (scrolled != headerScrolled) syncHeaderScrollVisual(scrolled)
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
            setTypeface(null, Typeface.BOLD)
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
        listCardWrap.addView(trackListView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        listCardWrap.addView(emptyHintBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        rootLayout.addView(listCardWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        // 顶部半透明导航栏（叠加在滚动区上方）
        headerRowWrap.addView(listScanBar, FrameLayout.LayoutParams(dp(120), dp(2), Gravity.BOTTOM))
        rootLayout.addView(headerWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP))

        // 覆盖式慢加载浮条（零视觉跳动）
        slowNoticeTv = TextView(this).apply { textSize = 12.5f; text = tr("网络较慢", "Slow") }
        slowCancelBtn = TextView(this).apply {
            text = tr("取消", "Cancel"); textSize = 12f; setTypeface(null, Typeface.BOLD); gravity = Gravity.CENTER
            minHeight = dp(28); setPadding(dp(10), 0, dp(10), 0); isFocusable = true; setOnClickListener { cancelActiveTabLoading() }
        }
        slowNoticeOverlay = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(6), dp(8), dp(6)); elevation = dp(6).toFloat(); visibility = View.GONE
            addView(slowNoticeTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
            addView(slowCancelBtn)
        }
        headerRowWrap.addView(slowNoticeOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        downloadBar = buildDownloadStatusBar()
        headerRowWrap.addView(downloadBar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))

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
            val topPad = headerWrap.height.coerceAtLeast(dp(56))
            val botPad = (dockWrap.height + dp(6)).coerceAtLeast(dp(84))
            if (trackListView.paddingTop != topPad || trackListView.paddingBottom != botPad) {
                trackListView.setPadding(dp(12), topPad, dp(12), botPad)
            }
        }
        headerWrap.addOnLayoutChangeListener(syncListInsets)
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
            textSize = 13.5f
            setTypeface(null, Typeface.BOLD)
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
        window.statusBarColor = th.bg
        window.navigationBarColor = th.bg
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.setSystemBarsAppearance(
                if (th.isDark) 0 else WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            @Suppress("DEPRECATION")
            val flags = window.decorView.systemUiVisibility
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = if (th.isDark) {
                flags and View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR.inv()
            } else {
                flags or View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
            }
        }

        rootLayout.setBackgroundColor(th.bg)
        syncHeaderScrollVisual(headerScrolled)
        brandBox.background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
        logoBadge.background = cardBorderBg(th.card, th.line, dp(11))
        headerTitleTv.setTextColor(th.text)
        headerSubTv.setTextColor(th.text3)
        updateHeaderBrand()

        searchBarBox.setBackgroundColor(Color.TRANSPARENT)
        searchEt.setTextColor(th.text)
        searchEt.setHintTextColor(th.text3)
        searchEt.background = focusableBorderBg(th.card, th.line, dp(15), th.accent)
        searchClearBtn.setTextColor(th.text3)
        searchClearBtn.background = focusableBg(Color.TRANSPARENT, dp(11), th.accent)
        searchActionBtn.setTextColor(th.accentFg)
        searchActionBtn.background = focusableBg(th.accent, dp(15), th.text)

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

    private fun syncHeaderScrollVisual(scrolled: Boolean) {
        headerScrolled = scrolled
        val th = currentTheme
        headerBar.setBackgroundColor(if (scrolled) alphaColor(th.bg, 0.70f) else Color.TRANSPARENT)
        headerDivider.setBackgroundColor(th.line)
        headerDivider.visibility = if (scrolled) View.VISIBLE else View.INVISIBLE
    }

    private fun shouldShowHeaderSub(): Boolean =
        resources.configuration.screenHeightDp !in 1..480 && resources.configuration.screenWidthDp >= 720

    private fun updateHeaderBrand() {
        val th = currentTheme
        val feed = if (activeTab == "podcast" && podcastInEpisodes) selectedPodcast else null
        if (feed != null) {
            logoBadge.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BACK, th.accent, dp(18)))
            headerTitleTv.text = feed.name
            headerSubTv.visibility = View.GONE
            brandBox.setOnClickListener { leavePodcastChannel() }
        } else {
            logoBadge.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BRAND, th.accent, dp(22)))
            headerTitleTv.text = tr("众乐乐", "Muziko")
            headerSubTv.visibility = if (shouldShowHeaderSub()) View.VISIBLE else View.GONE
            brandBox.setOnClickListener { showAboutDialog() }
        }
    }

    private fun applyCompactLayoutForOrientation() {
        val compact = resources.configuration.screenHeightDp in 1..480
        headerBar.setPadding(dp(16), dp(if (compact) 4 else 12), dp(16), dp(if (compact) 2 else 8))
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

    private fun addHeaderPill(
        label: String,
        icon: MuzikoIcons.Kind? = null,
        trailingIcon: MuzikoIcons.Kind? = null,
        accent: Boolean = false,
        active: Boolean = false,
        tinted: Boolean = false,
        enabled: Boolean = true,
        onClick: (View) -> Unit
    ) {
        val th = currentTheme
        val fg = when {
            accent -> th.accentFg
            active || tinted -> th.accent
            else -> th.text
        }
        val bg = when {
            accent -> focusableBg(th.accent, dp(18), th.text)
            active -> focusableBg(th.accentSoft, dp(18), th.accent)
            else -> focusableBorderBg(th.card, th.line, dp(18), th.accent)
        }
        val iconOnly = resources.configuration.screenWidthDp < 560 && icon != null
        val btn = TextView(this).apply {
            text = if (iconOnly) "" else label
            contentDescription = label
            textSize = 13.5f
            setTypeface(null, if (accent) Typeface.BOLD else Typeface.NORMAL)
            setTextColor(fg)
            gravity = if (iconOnly) Gravity.CENTER else Gravity.CENTER_VERTICAL
            isEnabled = enabled
            isFocusable = enabled
            alpha = if (enabled) 1f else 0.38f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            background = bg
            compoundDrawablePadding = if (iconOnly) 0 else dp(5)
            val leftD = icon?.let { MuzikoIcons.drawable(it, fg, dp(14)) }
            val rightD = if (iconOnly) null else trailingIcon?.let { MuzikoIcons.drawable(it, if (accent) fg else th.text3, dp(12)) }
            setCompoundDrawablesWithIntrinsicBounds(leftD, null, rightD, null)
            setPadding(dp(if (iconOnly) 11 else 15), 0, dp(if (iconOnly) 11 else if (trailingIcon != null) 11 else 15), 0)
            if (enabled) setOnClickListener { onClick(it) }
        }
        headerActionsBox.addView(btn, LinearLayout.LayoutParams(if (iconOnly) dp(36) else ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply {
            if (headerActionsBox.childCount > 0) leftMargin = dp(6)
        })
    }

    private fun updateHeaderActions() {
        updateHeaderBrand()
        preserveFocusInContainer(headerActionsBox) {
            headerActionsBox.removeAllViews()
            when (activeTab) {
                "online" -> {
                    if (features.canWriteLibrary && displayedTracks.any { it.isDownloadable }) {
                        addHeaderPill(tr("下载", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                            enqueueDownloads(displayedTracks)
                        }
                    }
                    if (features.sourceMeta.any { it.supportsVip }) {
                        val logged = vips.count { it.loggedIn && it.tokenState != "invalid" }
                        addHeaderPill(tr("会员", "VIP"), icon = MuzikoIcons.Kind.CROWN, tinted = logged > 0) {
                            showVipDialog()
                        }
                    }
                }
                "library" -> {}
                "podcast" -> {
                    if (podcastInEpisodes) {
                        val feed = selectedPodcast
                        if (podcastUnheardOnly || (podcastEpisodes.any { isPodcastEpisodeFinished(it) } && podcastEpisodes.any { !isPodcastEpisodeFinished(it) })) {
                            addHeaderPill(tr("未听", "Unheard"), icon = MuzikoIcons.Kind.FILTER, active = podcastUnheardOnly) {
                                podcastUnheardOnly = !podcastUnheardOnly
                                renderPodcastTab()
                            }
                        }
                        if (feed != null) {
                            val subbed = isPodcastSubscribed(feed.url)
                            addHeaderPill(if (subbed) tr("已收藏", "Saved") else tr("收藏", "Save"), icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE, active = subbed) {
                                togglePodcastSub(feed)
                                renderPodcastTab()
                            }
                        }
                    }
                }
                "radio" -> {}
                "mine" -> {
                    if (features.canWriteLibrary && mineMode != "podcast" && mineMode != "radio" && displayedTracks.any { it.isDownloadable }) {
                        addHeaderPill(tr("下载", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                            enqueueDownloads(displayedTracks)
                        }
                    }
                    val activePl = activePlaylistIdForRows?.let { pid -> playlists.firstOrNull { it.id == pid } }
                    if (activePl != null) {
                        addHeaderPill(tr("歌单", "Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD, trailingIcon = MuzikoIcons.Kind.CHEVRON_DOWN) { v ->
                            showDropdownPopup(v, listOf(
                                DropEntry(tr("新建歌单", "New Playlist")) { showCreatePlaylistDialog() },
                                DropEntry(tr("重新命名", "Rename")) { showRenamePlaylistDialog(activePl) },
                                DropEntry(tr("删除歌单", "Delete"), destructive = true) { confirmDeletePlaylist(activePl) }
                            ), alignRight = true)
                        }
                    } else {
                        addHeaderPill(tr("歌单", "Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) { showCreatePlaylistDialog() }
                    }
                    addHeaderPill(tr("设置", "Settings"), icon = MuzikoIcons.Kind.SETTINGS) {
                        showAboutDialog()
                    }
                }
            }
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
            firstVisiblePodcastFeed()?.let { enterPodcastChannel(it, autoPlay = true, openPage = false) }
                ?: toast(tr("暂无可播放内容", "Nothing to play"))
        }
    }

    private fun currentTabPlayableTracks(): List<TrackItem> = when (activeTab) {
        "library" -> localTracks
        "podcast" -> if (podcastInEpisodes) displayedTracks else emptyList()
        "mine" -> if (showingMinePodcasts) podcastFavEpisodes else displayedTracks
        else -> displayedTracks
    }

    private fun firstVisiblePodcastFeed(): PodcastFeed? = when {
        activeTab == "podcast" && !podcastInEpisodes -> displayedPodcastFeeds.firstOrNull()
        activeTab == "mine" && showingMinePodcasts -> displayedPodcastFeeds.firstOrNull()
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
            slowLoadRunnable = Runnable { if (isUiAlive() && activeTab == scheduledTab && !downloadRunning) slowNoticeOverlay.visibility = View.VISIBLE }.also { main.postDelayed(it, 5000) }
        }
    }

    private fun resolveMineTab(): String {
        val has: (String) -> Boolean = { when (it) { "hist" -> history.isNotEmpty(); "fav" -> favorites.isNotEmpty(); "podcast" -> features.podcast && (userStore.getPodcastSubs().isNotEmpty() || podcastFavEpisodes.isNotEmpty()); "radio" -> features.radio && userStore.getRadioSubs().isNotEmpty(); else -> false } }
        val saved = userStore.getMineTab()
        return if (has(saved)) saved else listOf("hist", "fav", "podcast", "radio").firstOrNull(has) ?: "hist"
    }

    private fun setSearchTextSilently(text: String) {
        suppressSearchWatcher = true
        try {
            searchEt.setText(text)
            searchEt.setSelection(text.length)
            searchClearBtn.visibility = if (text.isNotEmpty()) View.VISIBLE else View.GONE
        } finally {
            suppressSearchWatcher = false
        }
    }

    private fun syncSearchInputForTab(tab: String) {
        val q = when (tab) {
            "online" -> onlineQueryText
            "library" -> localQueryText
            "podcast" -> podcastQueryText
            "radio" -> radioQueryText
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
                podcastInEpisodes && selectedPodcast != null -> enterPodcastChannel(selectedPodcast!!, autoPlay = false, openPage = true)
                podcastSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                else -> ensureTabLoaded("podcast", force = true)
            }
            "radio" -> when {
                radioSearchMode && searchEt.text.isNotEmpty() -> performSearch()
                else -> ensureTabLoaded("radio", force = true)
            }
            "mine" -> {
                refreshPersonalStateFromStore()
                renderMineTab()
            }
        }
    }

    private fun switchTab(tab: String) {
        hideKeyboard()
        activeDropdown?.dismiss()
        val sameTab = activeTab == tab
        if (sameTab) {
            val scrolled = trackListView.firstVisiblePosition > 0 ||
                (trackListView.getChildAt(0)?.let { it.top < trackListView.paddingTop - dp(4) } ?: false)
            if (scrolled) {
                if (trackListView.firstVisiblePosition > 20) {
                    trackListView.setSelection(15)
                    trackListView.post { trackListView.smoothScrollToPosition(0) }
                } else {
                    trackListView.smoothScrollToPosition(0)
                }
                tabScrollPos.remove(tab)
            } else if (tab == "podcast" && podcastInEpisodes) {
                leavePodcastChannel()
            } else {
                refreshCurrentTab()
            }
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
            syncHeaderScrollVisual(saved.first > 0 || saved.second < -dp(4))
        } else {
            trackListView.setSelection(0)
            syncHeaderScrollVisual(false)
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
            holder.label.setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)
            holder.container.background = focusableBg(if (active) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
        }
    }

    private fun renderActiveTab() = preserveBarFocus {
        val isMine = activeTab == "mine"
        slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null; slowNoticeOverlay.visibility = View.GONE
        if (!(activeTab == "library" && localScanning)) sweepBarActive = false
        trackListView.animate().cancel()
        trackListView.alpha = 1f
        searchBarBox.visibility = if (isMine) View.GONE else View.VISIBLE
        searchLeftSlot.removeAllViews()
        searchLeftSlot.visibility = View.GONE
        chipsScroll.visibility = View.VISIBLE
        activePlaylistIdForRows = null

        when (activeTab) {
            "online" -> renderOnlineTab()
            "library" -> renderLibraryTab()
            "podcast" -> renderPodcastTab()
            "radio" -> renderRadioTab()
            "mine" -> renderMineTab()
        }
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
        searchEt.hint = tr("歌曲或歌手", "Song or artist")
        searchActionBtn.text = tr("搜索", "Search")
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
                    addSourceBtn(host, curLabel, active = false, compact = true, hasChevron = true) { anchor ->
                        showSelectPopupMenu(anchor, entries, selectedSource, applyOnline)
                    }
                } else {
                    for ((id, label) in entries) {
                        addSourceBtn(host, label, selectedSource == id, compact = true) { applyOnline(id) }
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
            addSecondaryChip(tr("搜索结果 · ${onlineTracks.size}", "Results · ${onlineTracks.size}"), true) {}
        }
        for (b in visibleBoards) {
            addSecondaryChip(b.name, !onlineSearchMode && b.id == activeBoardId) { loadBoard(b.id) }
        }
        cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE

        syncListLoadingVisual(boardLoading, onlineTracks.isNotEmpty(), boardError != null && onlineTracks.isEmpty())

        displayedTracks = onlineTracks
        updateHeaderActions()
        updateEmptyHint(if (boardLoading) tr("正在加载曲目...", "Loading tracks...") else tr("暂无曲目，可输入歌名或歌手搜索", "No tracks — search by title or artist"))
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
                val reloadedVips = if (res.health != null) runCatching { client.fetchVips() }.getOrDefault(emptyList()) else emptyList()
                main.post {
                    if (!isLocalRequestActive(req)) return@post
                    localLoadingMore = false
                    if (res.health != null) {
                        applySourcesReload(res.health, reloadedVips)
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
                        localTracks.clear()
                        localRawOffset = 0
                    }
                    val existing = localTracks.mapTo(HashSet()) { it.key }
                    for (t in res.tracks) {
                        if (existing.add(t.key)) localTracks.add(t)
                    }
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
        ensureTrackAdapter()
        cardsScroll.visibility = View.GONE
        chipsScroll.visibility = View.GONE
        chipsContainer.removeAllViews()
        searchEt.hint = tr("歌曲、歌手或音源", "Song, artist, or source")
        searchActionBtn.text = tr("搜索", "Search")
        val dirs = if (localDirs.isNotEmpty()) localDirs else localTracks.map { it.dir }.filter { it.isNotEmpty() }.distinct().sorted()
        val totalCount = if (localTotal > 0) localTotal else localTracks.size
        val curDirLabel = if (selectedLocalDir.isEmpty()) tr("全部", "All") else selectedLocalDir.take(10)
        if (dirs.isNotEmpty() || (!localDirsLoaded && lastHasLocalDirs)) {
            val host = prepareSearchLeftCapsule()
            addSourceBtn(host, curDirLabel, active = false, compact = true, hasChevron = true, enabled = dirs.isNotEmpty()) { anchor ->
                if (dirs.isEmpty()) return@addSourceBtn
                val items = ArrayList<DropEntry>(dirs.size + 2)
                items.add(DropEntry(tr("全部 ($totalCount)", "All ($totalCount)"), selected = selectedLocalDir.isEmpty()) {
                    if (selectedLocalDir.isNotEmpty()) {
                        selectedLocalDir = ""
                        loadLocalPage(reset = true)
                    }
                })
                items.add(DropEntry("", isDivider = true))
                for (d in dirs) {
                    val cnt = localDirCounts[d]
                    val lbl = if (cnt != null && cnt > 0) "$d ($cnt)" else d
                    items.add(DropEntry(lbl, selected = selectedLocalDir == d) {
                        if (selectedLocalDir != d) {
                            selectedLocalDir = d
                            loadLocalPage(reset = true)
                        }
                    })
                }
                showDropdownPopup(anchor, items, alignRight = false)
            }
        } else {
            searchLeftSlot.removeAllViews()
            searchLeftSlot.visibility = View.GONE
        }
        displayedTracks = localTracks.toList()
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
        trackAdapter.notifyDataSetChanged()
        syncLoadMoreFooter()
        restoreFocusAfterRefresh()
    }

    private fun ensureTrackAdapter() {
        if (showingPodcastChannelList || showingMinePodcasts || currentListAdapter() !== trackAdapter) {
            showingPodcastChannelList = false
            showingMinePodcasts = false
            trackListView.adapter = trackAdapter
        }
    }

    private fun renderPodcastTab() = preserveBarFocus { renderPodcastTabImpl() }
    private fun renderPodcastTabImpl() {
        chipsScroll.visibility = View.VISIBLE
        chipsContainer.removeAllViews()
        cardsContainer.removeAllViews()

        if (podcastInEpisodes) {
            ensureTrackAdapter()
            searchBarBox.visibility = View.GONE
            chipsScroll.visibility = View.GONE
            cardsScroll.visibility = View.GONE
            val filtered = if (podcastUnheardOnly) {
                podcastEpisodes.filter { ep -> !isPodcastEpisodeFinished(ep) }
            } else podcastEpisodes
            displayedTracks = filtered
            syncListLoadingVisual(podcastLoading, filtered.isNotEmpty(), podcastError != null && filtered.isEmpty())
            updateHeaderActions()
            updateEmptyHint(if (podcastLoading) tr("正在加载单集...", "Loading episodes...") else if (podcastError != null) tr("加载单集失败：${podcastError}", "Failed to load episodes: ${podcastError}") else if (podcastUnheardOnly) tr("暂无未听节目", "No unheard episodes") else tr("暂无播客单集", "No episodes available"))
            trackAdapter.notifyDataSetChanged()
            return
        }

        // 播客频道列表模式（搜索框左侧固定 [精选 | 地区 ▾]，去重地区芯片与添加按钮）
        searchBarBox.visibility = View.VISIBLE
        chipsScroll.visibility = View.GONE
        searchEt.hint = tr("播客或网址", "Podcast or URL")
        searchActionBtn.text = tr("搜索", "Search")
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
                    addSourceBtn(host, label, multi && activePlain != null, compact = true, hasChevron = true) { anchor ->
                        if (activePlain != null) showSelectPopupMenu(anchor, plainPods.map { it to features.podcastSourceLabel(it) }, podcastSourceMode, applyPodPlain)
                        else applyPodPlain(plainPods.first())
                    }
                } else {
                    for (src in plainPods) {
                        addSourceBtn(host, features.podcastSourceLabel(src), multi && !podcastSearchMode && podcastSourceMode == src, compact = true) { applyPodPlain(src) }
                    }
                }
                regionPods.forEachIndexed { idx, rid ->
                    val active = multi && !podcastSearchMode && podcastSourceMode == rid
                    addSourceBtn(host, regionLabels[idx], active, compact = true, hasChevron = true) { anchor ->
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
            addSecondaryChip(tr("搜索结果 · ${podcastSearchResults.size}", "Results · ${podcastSearchResults.size}"), true) {}
        }
        if (isPodRemote) {
            val boardsToShow = if (podcastBoards.isNotEmpty()) podcastBoards else listOf(PodcastBoard("", tr("总榜", "Top")))
            for (b in boardsToShow) {
                addSecondaryChip(b.name, !podcastSearchMode && activePodcastBoardId == b.id) { loadPodcastBoard(b.id) }
            }
        }
        cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE

        showingMinePodcasts = false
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
        searchEt.hint = tr("电台或网址", "Radio or URL")
        searchActionBtn.text = tr("搜索", "Search")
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
                    addSourceBtn(host, label, multi && activePlain != null, compact = true, hasChevron = true) { anchor ->
                        if (activePlain != null) showSelectPopupMenu(anchor, plainRadios.map { it to features.radioSourceLabel(it) }, radioSourceMode, applyRadioPlain)
                        else applyRadioPlain(plainRadios.first())
                    }
                } else {
                    for (src in plainRadios) {
                        addSourceBtn(host, features.radioSourceLabel(src), multi && !radioSearchMode && radioSourceMode == src, compact = true) { applyRadioPlain(src) }
                    }
                }
                regionRadios.forEachIndexed { idx, rid ->
                    val active = multi && !radioSearchMode && radioSourceMode == rid
                    addSourceBtn(host, regionLabels[idx], active, compact = true, hasChevron = true) { anchor ->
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
                    addSecondaryChip(tr("搜索结果 · ${radioSearchResults.size}", "Results · ${radioSearchResults.size}"), true) {}
                }
                val isRegion = isRemote && features.sourceMetaFor(radioSourceMode, "radio")?.region == true
                if (isRemote) {
                    val boardsToShow = when {
                        radioBoards.isNotEmpty() -> radioBoards
                        isRegion -> listOf(RadioBoard("hot", tr("全部", "All")))
                        else -> emptyList()
                    }
                    for (b in boardsToShow) {
                        addSecondaryChip(b.name, !radioSearchMode && activeRadioBoardId == b.id) { loadRadioBoard(b.id) }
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
                addSecondaryChip(tr("全部 (${radios.size})", "All (${radios.size})"), selectedRadioCat.isEmpty()) {
                    selectedRadioCat = ""
                    renderRadioTab()
                }
                for (c in cats) {
                    addSecondaryChip(c, selectedRadioCat == c) {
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

    private fun renderMineTab() = preserveBarFocus { renderMineTabImpl() }
    private fun renderMineTabImpl() {
        cardsScroll.visibility = View.GONE
        chipsContainer.removeAllViews()

        val podSubs = userStore.getPodcastSubs()
        val radSubs = userStore.getRadioSubs()
        val customPls = playlists.filterNot { UserStore.isBuiltinPlaylist(it.id) }

        if ((mineMode == "podcast" && !features.podcast) || (mineMode == "radio" && !features.radio)) mineMode = "hist"
        val activePl = if (mineMode.startsWith("playlist:")) customPls.firstOrNull { it.id == mineMode.removePrefix("playlist:") } else null
        if (activePl == null && mineMode.startsWith("playlist:")) mineMode = "fav"

        val th = currentTheme
        val segBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = cardBorderBg(th.card, th.line, dp(15))
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(46))
        }
        var activeSegView: View? = null
        fun addMineSeg(label: String, active: Boolean, onClick: () -> Unit): View? {
            addSourceBtn(segBox, label, active, compact = true) { onClick() }
            val v = segBox.getChildAt(segBox.childCount - 1)
            if (active) activeSegView = v
            return v
        }
        addMineSeg(tr("最近播放", "Recent"), mineMode == "hist") {
            mineMode = "hist"; userStore.setMineTab("hist"); renderMineTab()
        }
        addMineSeg(if (favorites.isEmpty()) tr("音乐收藏", "Music") else tr("音乐收藏 (${favorites.size})", "Music (${favorites.size})"), mineMode == "fav") {
            mineMode = "fav"; userStore.setMineTab("fav"); renderMineTab()
        }
        if (features.podcast) {
            val podCount = podSubs.size + podcastFavEpisodes.size
            addMineSeg(if (podCount == 0) tr("播客收藏", "Podcast") else tr("播客收藏 ($podCount)", "Podcast ($podCount)"), mineMode == "podcast") {
                mineMode = "podcast"; userStore.setMineTab("podcast"); renderMineTab()
            }
        }
        if (features.radio) {
            addMineSeg(if (radSubs.isEmpty()) tr("电台收藏", "Radio") else tr("电台收藏 (${radSubs.size})", "Radio (${radSubs.size})"), mineMode == "radio") {
                mineMode = "radio"; userStore.setMineTab("radio"); renderMineTab()
            }
        }
        for (pl in customPls) {
            val lbl = if (pl.items.isEmpty()) pl.name else "${pl.name} (${pl.items.size})"
            val key = "playlist:${pl.id}"
            addMineSeg(lbl, mineMode == key) { mineMode = key; renderMineTab() }
        }
        chipsContainer.addView(segBox)
        chipsScroll.post {
            val act = activeSegView ?: return@post
            val l = segBox.left + act.left - dp(12)
            val r = segBox.left + act.right + dp(12)
            val cur = chipsScroll.scrollX
            val vw = chipsScroll.width
            if (l < cur) chipsScroll.smoothScrollTo(maxOf(0, l), 0)
            else if (r > cur + vw) chipsScroll.smoothScrollTo(r - vw, 0)
        }

        activePlaylistIdForRows = activePl?.id
        if (mineMode == "podcast") {
            showingPodcastChannelList = false
            showingMinePodcasts = true
            if (currentListAdapter() !== minePodcastAdapter) {
                trackListView.adapter = minePodcastAdapter
            }
            displayedPodcastFeeds = podSubs
            displayedTracks = podcastFavEpisodes
            updateHeaderActions()
            val empty = podSubs.isEmpty() && podcastFavEpisodes.isEmpty()
            emptyHintTv.text = tr("暂无播客收藏，在播客页或播放条点击爱心即可收藏", "No favorite podcasts yet")
            emptyActionBtn.visibility = View.GONE
            emptyHintBox.visibility = if (empty) View.VISIBLE else View.GONE
            minePodcastAdapter.notifyDataSetChanged()
            return
        }

        ensureTrackAdapter()
        val (list, emptyMsg) = when {
            activePl != null -> activePl.items to tr("歌单还是空的，可在播放页点击「加入歌单」收录曲目", "Playlist is empty — add tracks from Now Playing")
            mineMode == "radio" -> radSubs to tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet")
            mineMode == "hist" -> history to tr("暂无最近播放记录", "No recent plays")
            else -> favorites to tr("暂无音乐收藏，在播放条或播放页点击爱心即可收藏", "No favorite music yet")
        }
        displayedTracks = list
        updateHeaderActions()
        updateEmptyHint(emptyMsg)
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
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }

        card.addView(dialogHeader(
            tr("偏好设置", "Settings"),
            th,
            titleSizeSp = 18f,
            bottomPadDp = 10
        ) { dialogRef?.dismiss() })

        fun settingPill(label: String, destructive: Boolean = false, accent: Boolean = false, active: Boolean = false, onClick: () -> Unit): TextView {
            val fg = when {
                destructive -> th.danger
                accent || active -> th.accent
                else -> th.text
            }
            return TextView(this).apply {
                text = label
                textSize = 12f
                setTypeface(null, Typeface.BOLD)
                setTextColor(fg)
                gravity = Gravity.CENTER
                minHeight = dp(32)
                isFocusable = true
                background = if (active) focusableBg(th.accentSoft, dp(16), th.accent) else focusableBorderBg(th.card, th.line, dp(16), th.accent)
                setPadding(dp(11), 0, dp(11), 0)
                setOnClickListener { onClick() }
            }
        }

        // Section 1: 应用信息（顺序与命名完全对标 macOS / Web）
        card.addView(TextView(this).apply {
            text = tr("应用信息", "App Info")
            textSize = 12.5f
            setTypeface(null, Typeface.BOLD)
            setTextColor(th.text3)
            setPadding(0, 0, 0, dp(6))
        })
        val infoCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(3), dp(14), dp(3))
        }
        val versionStr = features.version.ifEmpty { "—" }
        val buildStr = if (features.buildTime.isNotEmpty() && features.buildTime != "dev") features.buildTime else "—"

        infoCard.addView(aboutInfoRow(tr("程序版本", "Version"), versionStr, th, first = true, mono = true))
        infoCard.addView(aboutInfoRow(tr("构建时间", "Build Time"), buildStr, th, mono = true))
        infoCard.addView(aboutInfoRow(tr("产品主页", "Homepage"), "muziko.me ↗", th, mono = true, linkUrl = "https://muziko.me"))
        infoCard.addView(aboutInfoRow(tr("代码仓库", "Code"), "github.com/Yonsm/Muziko ↗", th, mono = true, linkUrl = "https://github.com/Yonsm/Muziko"))
        card.addView(infoCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

        // Section 2: 应用设置（界面主题、用户数据、核心服务与远程代理开关，对齐 macOS SettingsView）
        card.addView(TextView(this).apply {
            text = tr("应用设置", "Settings")
            textSize = 12.5f
            setTypeface(null, Typeface.BOLD)
            setTextColor(th.text3)
            setPadding(0, 0, 0, dp(6))
        })
        val settingsCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(3), dp(14), dp(3))
        }
        settingsCard.addView(aboutCustomRow(tr("界面主题", "Theme"), th, first = true) {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                for (pref in MuzikoThemePref.entries) {
                    val selected = pref == currentThemePref
                    val dotWrap = FrameLayout(this@PlayerActivity).apply {
                        contentDescription = tr("主题：${pref.label}", "Theme: ${pref.label}")
                        isFocusable = true
                        background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
                        addView(View(this@PlayerActivity).apply {
                            background = MuzikoTheme.dotDrawable(pref, selected, th.accent, th.lineStrong, dp(1).toFloat())
                        }, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
                        setOnClickListener {
                            currentThemePref = pref
                            MuzikoTheme.savePref(this@PlayerActivity, pref)
                            currentTheme = MuzikoTheme.resolve(this@PlayerActivity, pref)
                            applyTheme()
                            toast(tr("已切换主题：${pref.label}", "Theme: ${pref.label}"))
                            showAboutDialog(animate = false)
                        }
                    }
                    addView(dotWrap, LinearLayout.LayoutParams(dp(28), dp(28)))
                }
            }
        })
        settingsCard.addView(aboutCustomRow(tr("用户数据", "User Data"), th) {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(settingPill(tr("清除", "Clear"), destructive = true) {
                    confirmAndClearPersonalData()
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
                addView(settingPill(tr("导入", "Import")) {
                    confirmAndStartImportBackup()
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
                addView(settingPill(tr("导出", "Export")) {
                    startExportBackup()
                })
            }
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
                        text = tr("内置核心", "Built-in"); textSize = 12f; setTypeface(null, Typeface.BOLD); setTextColor(th.text)
                    }, gap())
                } else {
                    val webUrl = features.remoteUrl
                    addView(TextView(this@PlayerActivity).apply {
                        text = when { webUrl.isNotEmpty() -> "${features.remoteUrl} ↗"; features.remoteUrl.isNotEmpty() -> features.remoteUrl; else -> tr("远程服务", "Remote") }
                        textSize = 12f; typeface = Typeface.MONOSPACE; setTypeface(typeface, Typeface.BOLD)
                        setTextColor(if (webUrl.isNotEmpty()) th.accent else th.text); gravity = Gravity.END or Gravity.CENTER_VERTICAL
                        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE
                        if (webUrl.isNotEmpty()) { isFocusable = true; background = focusableBg(Color.TRANSPARENT, dp(6), th.accent); setOnClickListener { openExternalUrl(webUrl) } }
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                    if (features.remoteError.isNotEmpty()) {
                        addView(miniBadge(tr("未连接", "Offline"), th.danger, roundRect(alphaColor(th.danger, 0.12f), dp(11))), gap())
                    } else if (features.readOnly) {
                        addView(miniBadge(tr("只读", "Read-only"), th.text2, cardBorderBg(th.card, th.line, dp(11))), gap())
                    }
                }
                addView(settingPill(tr("切换", "Switch"), accent = true) { showRemoteServerDialog() })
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
                        textSize = 12f; setTypeface(null, Typeface.BOLD); setTextColor(th.text)
                        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; gravity = Gravity.END
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                    addView(settingPill(tr("切换", "Switch"), accent = true) {
                        openMusicDirPicker()
                    })
                }
            })
        } else {
            val proxyOn = playerService?.engine?.forceProxy ?: userStore.getForceProxy()
            settingsCard.addView(aboutCustomRow(tr("服务代理", "Server Proxy"), th) {
                settingPill(if (proxyOn) tr("开启", "On") else tr("关闭", "Off"), active = proxyOn) {
                    val next = !proxyOn
                    playerService?.engine?.forceProxy = next
                    if (playerService == null) userStore.setForceProxy(next)
                    toast(if (next) tr("已开启服务端代理", "Server proxy enabled") else tr("已关闭服务端代理，恢复直连", "Server proxy disabled"))
                    showAboutDialog(animate = false)
                }
            })
        }
        card.addView(settingsCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

        // Section 3: 服务信息（窄屏 2+1 布局，宽屏单行 3 卡片，运行时长每 1 分钟刷新）
        card.addView(TextView(this).apply {
            text = tr("服务信息", "Service Info")
            textSize = 12.5f
            setTypeface(null, Typeface.BOLD)
            setTextColor(th.text3)
            setPadding(0, 0, 0, dp(6))
        })
        fun statCard(title: String, initialValue: String): Pair<LinearLayout, TextView> {
            val valTv = TextView(this).apply {
                text = initialValue
                textSize = if (isCompactDialog) 11.5f else 13f
                setTypeface(null, Typeface.BOLD)
                setTextColor(th.text)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            val padH = dp(if (isCompactDialog) 7 else 10)
            val padV = dp(8)
            val cell = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = cardBorderBg(th.bg, th.line, dp(if (isCompactDialog) 12 else 14))
                setPadding(padH, padV, padH, padV)
                addView(TextView(this@PlayerActivity).apply {
                    text = title
                    textSize = if (isCompactDialog) 9.5f else 10.5f
                    setTextColor(th.text3)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                addView(valTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(3) })
            }
            return cell to valTv
        }
        val localNum = maxOf(localTotal, features.libraryCount)
        val podNum = maxOf(podcastFeeds.size, features.podcastCount)
        val radioNum = maxOf(radios.size, features.radioCount)
        val (c1, _) = statCard(tr("曲库 / 播客 / 电台", "Lib / Pod / Radio"), "$localNum / $podNum / $radioNum")
        val (c2, _) = statCard(tr("收藏 / 歌单 / 历史", "Fav / List / Hist"), "${favorites.size} / ${playlists.count { !UserStore.isBuiltinPlaylist(it.id) }} / ${history.size}")
        val uptimeSec = if (features.isRemote) features.uptimeSec.toLong() else (System.currentTimeMillis() - launchedAtMs) / 1000L
        val (c3, _) = statCard(tr("运行时长", "Uptime"), formatUptime(uptimeSec))
        val statGap = dp(if (isCompactDialog) 6 else 8)
        val statsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(c1, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = statGap })
            addView(c2, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = statGap })
            addView(c3, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
        card.addView(statsRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(card)
        }

        val reuse = dialogRef
        if (reuse != null) {
            val prevScrollY = (reuse.currentContent as? ScrollView)?.scrollY ?: 0
            reuse.replaceContent(scroll)
            if (prevScrollY > 0) scroll.post { scroll.scrollTo(0, prevScrollY) }
        } else {
            val dlg = showCardDialog(scroll, animate = animate) {
                if (aboutDialog === dialogRef) aboutDialog = null
            }
            dialogRef = dlg
            aboutDialog = dlg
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
            typeface = if (mono) Typeface.MONOSPACE else Typeface.DEFAULT
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(if (linkUrl != null) th.accent else th.text)
            if (linkUrl != null) {
                isFocusable = true
                background = focusableBg(Color.TRANSPARENT, dp(6), th.accent)
                setOnClickListener { openExternalUrl(linkUrl) }
            }
        }
    }

    private fun showVipSubDialog(
        content: View,
        maxWidthDp: Int = 500,
        widthRatio: Float = 0.92f,
        lockHeight: Boolean = true,
        onCleanup: (() -> Unit)? = null
    ): MuzikoCardDialog {
        vipSubCleanup?.invoke()
        vipSubCleanup = onCleanup
        if (lockHeight) {
            val maxH = (resources.displayMetrics.heightPixels - dp(48)).coerceAtLeast(dp(260))
            val lockH = (vipDialog?.currentContent?.height ?: 0).coerceIn(minOf(dp(440), maxH), maxH)
            content.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, lockH)
        }
        val existing = vipSubDialog?.takeIf { it.isShowing }
        if (existing != null) {
            existing.replaceContent(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false)
            return existing
        }
        var dlgRef: MuzikoCardDialog? = null
        val dlg = showCardDialog(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false) {
            vipSubCleanup?.invoke(); vipSubCleanup = null
            if (vipSubDialog === dlgRef) vipSubDialog = null
        }.apply {
            window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        dlgRef = dlg
        vipSubDialog = dlg
        return dlg
    }

    private fun vipAuthTabs(meta: SourceMeta?, name: String, active: String): View? {
        val m = meta ?: return null
        val tabs = ArrayList<Triple<String, String, () -> Unit>>(3)
        tabs.add(Triple("manual", tr("凭据", "Cookie")) { if (active != "manual") showVipEditorDialog(m.id, name) })
        if (m.supportsWebLogin) tabs.add(Triple("web", tr("登录", "Web")) { if (active != "web") showWebLoginDialog(m, name) })
        if (m.supportsQr) tabs.add(Triple("qr", tr("扫码", "QR")) { if (active != "qr") showQrLoginDialog(m, name) })
        if (tabs.size <= 1) return null
        val th = currentTheme
        return LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = roundRect(th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
            for ((key, label, onClick) in tabs) {
                val on = key == active
                addView(TextView(this@PlayerActivity).apply {
                    text = label; textSize = 14f; gravity = Gravity.CENTER; isFocusable = true
                    setTypeface(null, if (on) Typeface.BOLD else Typeface.NORMAL)
                    setTextColor(if (on) th.text else th.text2)
                    background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
                    setPadding(dp(16), 0, dp(16), 0); setOnClickListener { onClick() }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)))
            }
        }
    }

    private fun showVipDialog() {
        if (features.sourceMeta.none { it.supportsVip }) return
        val th = currentTheme
        val isCompactVip = resources.configuration.screenWidthDp < 480
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(20), dp(18), dp(20), dp(18))
        }

        card.addView(dialogHeader(tr("会员登录", "Member login"), th, bottomPadDp = 6) { vipDialog?.dismiss() })

        card.addView(TextView(this).apply {
            text = tr("支持扫码、网页登录或输入凭据；凭据仅保存在本机", "Sign in with QR, web, or Cookie; Cookie stays local")
            textSize = 12.5f
            setTextColor(th.text2)
            setPadding(0, 0, 0, dp(12))
        })

        // 音质分段切换（对齐 iOS 胶囊分段器，原地切换无闪烁）
        val qRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(14))
        }
        qRow.addView(TextView(this).apply {
            text = tr("音质", "Quality")
            textSize = 13f
            setTextColor(th.text2)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(10) })

        val qSeg = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(999))
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        val qBtns = ArrayList<Pair<AudioQuality, TextView>>()
        fun refreshQualitySeg(selected: AudioQuality) {
            for ((itemQ, tv) in qBtns) {
                val active = itemQ == selected
                tv.setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)
                tv.setTextColor(if (active) th.chipActiveFg else th.text2)
                tv.background = focusableBg(if (active) th.chipActiveBg else Color.TRANSPARENT, dp(999), th.accent)
            }
        }
        val currentQ = playerService?.engine?.audioQuality ?: AudioQuality.HIGH
        for (q in AudioQuality.entries) {
            val tv = TextView(this).apply {
                text = q.label
                textSize = 12.5f
                gravity = Gravity.CENTER
                isFocusable = true
                setPadding(dp(if (isCompactVip) 10 else 12), 0, dp(if (isCompactVip) 10 else 12), 0)
                setOnClickListener {
                    playerService?.engine?.audioQuality = q
                    refreshQualitySeg(q)
                    toast(tr("音质已切换：${q.label}", "Quality: ${q.label}"))
                }
            }
            qBtns.add(q to tv)
            qSeg.addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)))
        }
        refreshQualitySeg(currentQ)
        qRow.addView(HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(qSeg)
        })
        card.addView(qRow)

        val canEditVip = !features.readOnly
        val vipMap = vips.associateBy { it.platform }
        for (meta in features.sourceMeta.filter { it.supportsVip }) {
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
                        setTypeface(null, Typeface.BOLD)
                        setTextColor(tint)
                        includeFontPadding = false
                        maxLines = 2
                        ellipsize = TextUtils.TruncateAt.END
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
            } else {
                TextView(this).apply {
                    text = if (!canEditVip) tr("会员凭据由主用户统一管理", "Managed by primary user") else tr("未登录", "Not signed in")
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
                val pillPadX = dp(if (isCompactVip) 9 else 11)
                val pillGap = dp(6)
                fun addVipPill(label: String, destructive: Boolean = false, onClick: () -> Unit) {
                    val btn = TextView(this).apply {
                        text = label
                        textSize = 12f
                        setTextColor(if (destructive) th.danger else th.text)
                        gravity = Gravity.CENTER
                        includeFontPadding = false
                        setSingleLine(true)
                        isFocusable = true
                        background = focusableBorderBg(th.card, th.line, dp(14), th.accent)
                        setPadding(pillPadX, 0, pillPadX, 0)
                        setOnClickListener { onClick() }
                    }
                    actions.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)).apply {
                        if (actions.childCount > 0) leftMargin = pillGap
                    })
                }
                addVipPill(if (logged) tr("管理", "Manage") else tr("登录", "Sign in")) {
                    showVipEditorDialog(pf, pfName)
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
            card.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8) })
        }

        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(card)
        }
        val existing = vipDialog?.takeIf { it.isShowing }
        if (existing != null) existing.replaceContent(scroll, maxWidthDp = 500)
        else vipDialog = showCardDialog(scroll, maxWidthDp = 500) { vipDialog = null }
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
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "qr"), onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        card.addView(TextView(this).apply {
            text = tr("请使用另一台手机的 $name 相关 App 扫码登录", "Scan with the $name app on another phone")
            textSize = 12.5f
            setTextColor(th.text2)
            gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

        val qrBox = object : FrameLayout(this) {
            override fun onMeasure(wSpec: Int, hSpec: Int) {
                val aw = MeasureSpec.getSize(wSpec)
                val ah = MeasureSpec.getSize(hSpec)
                val side = (if (MeasureSpec.getMode(hSpec) == MeasureSpec.UNSPECIFIED) aw else minOf(aw, ah)).coerceAtMost(dp(256))
                val exact = MeasureSpec.makeMeasureSpec(side, MeasureSpec.EXACTLY)
                super.onMeasure(exact, exact)
            }
        }.apply {
            background = cardBorderBg(Color.WHITE, th.line, dp(16))
            setPadding(dp(12), dp(12), dp(12), dp(12))
        }
        val qrIv = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            alpha = 0f
        }
        qrBox.addView(qrIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        val qrStage = FrameLayout(this).apply {
            addView(qrBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER))
        }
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
            if (qrIv.drawable != null) qrIv.alpha = 0.35f
            statusTv.setTextColor(th.text2); statusTv.setTypeface(null, Typeface.NORMAL); statusTv.background = null; statusTv.setPadding(0, 0, 0, 0)
            statusTv.text = tr("正在获取二维码...", "Loading QR code...")
            runIo {
                try {
                    val res = client.startVipQr(meta.id)
                    val bmp = if (res.imageBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.imageBytes, 0, res.imageBytes.size) else null
                    main.post {
                        if (!alive || gen != myGen || !isUiAlive()) return@post
                        sessionId = res.id
                        if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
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
                                                    "scanned" -> statusTv.text = tr("已扫码，请在手机上确认登录", "Scanned — confirm on your phone")
                                                    "expired" -> { sessionId = ""; statusTv.text = tr("二维码已过期，请点击刷新二维码", "QR code expired — tap Refresh QR") }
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

        val foot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER }
        foot.addView(dialogActionPill(tr("刷新二维码", "Refresh QR"), th.text, focusableBorderBg(th.bg, th.line, dp(18), th.accent), 14) { startQr() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(foot)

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
            background = cardBorderBg(th.card, th.line, dp(22))
            clipToOutline = true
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
                        applyVips(updated, refreshOnline = true)
                        toast(tr("已登录：$name", "Signed in: $name"))
                        vipSubDialog?.dismiss()
                        if (vipDialog?.isShowing == true) showVipDialog()
                    }
                } catch (e: Throwable) {
                    main.post {
                        captured = false
                        toast(tr("保存凭据失败：${e.message}", "Failed to save Cookie: ${e.message}"), isError = true)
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
        val wvHeight = (resources.displayMetrics.heightPixels * 0.68f).toInt().coerceIn(dp(360), dp(620))
        webWrap.addView(webView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webWrap.addView(webErrOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webWrap.addView(webSweepBar, FrameLayout.LayoutParams(dp(80), dp(2), Gravity.TOP or Gravity.START))
        card.addView(webWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, wvHeight))
        card.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

        val foot = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(10))
        }
        foot.addView(dialogActionPill(tr("我已登录", "Read Cookie"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
            tryCapture(webViewRef?.url, manual = true)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(foot)

        val pollTask = object : Runnable {
            override fun run() {
                if (captured || !isUiAlive()) return
                tryCapture(webViewRef?.url)
                if (!captured) pollHandler.postDelayed(this, 1500L)
            }
        }
        pollHandler.postDelayed(pollTask, 1500L)

        showVipSubDialog(card, maxWidthDp = 720, widthRatio = 0.96f, lockHeight = false) {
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
        val q = searchEt.text.toString()
        when (activeTab) {
            "online" -> {
                onlineQueryText = q
                if (q.isEmpty()) {
                    onlineSearchMode = false
                    invalidateOnlineRequests()
                    keepOrLoadFirstBoardForSource()
                    return
                }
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
                podcastInEpisodes = false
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
                                    selectedPodcast = feed
                                    podcastInEpisodes = true
                                    podcastEpisodes = res.episodes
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

    private fun loadBoard(boardId: String) {
        activeBoardId = boardId
        exitSearchMode("online")
        boardLoadingMore = false
        boardLoading = true
        boardError = null
        val req = beginOnlineRequest("board", "", selectedSource, boardId)
        renderOnlineTab()
        runIo {
            try {
                val res = client.fetchBoardTracksPage(boardId, BOARD_PAGE_SIZE, 0)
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
        boardLoadingMore = true
        syncLoadMoreFooter()
        runIo {
            try {
                val res = client.fetchBoardTracksPage(bid, BOARD_PAGE_SIZE, offset)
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
        "podcast" -> if (podcastInEpisodes) emptyList() else userStore.getPodcastHistory()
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
                val imm = getSystemService(android.view.inputmethod.InputMethodManager::class.java)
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
        showDropdownPopup(searchEt, entries, alignRight = false, focusable = allowNonTouch, matchAnchorWidth = true)
        searchHistoryPopupOpen = true
    }


    private fun isPodcastSubscribed(url: String): Boolean = userStore.isPodcastSubscribed(url)

    private fun togglePodcastSub(feed: PodcastFeed) {
        userStore.togglePodcastSub(feed)
            .onSuccess { nowSubscribed ->
                toast(if (nowSubscribed) tr("已收藏播客：${feed.name}", "Saved podcast: ${feed.name}") else tr("已取消收藏：${feed.name}", "Removed podcast: ${feed.name}"))
            }
            .onFailure { e -> toast(tr("保存订阅失败：${e.message}", "Failed to save subscription: ${e.message}"), isError = true) }
        if (activePodcastBoardId == "mine" && !podcastInEpisodes) {
            podcastListFeeds = myPodcastFeeds()
        }
    }

    private fun myPodcastFeeds(): List<PodcastFeed> {
        val seen = HashSet<String>()
        val out = ArrayList<PodcastFeed>()
        for (f in podcastFeeds + userStore.getPodcastSubs()) {
            val key = f.url.ifEmpty { f.id }
            if (seen.add(key)) out.add(f)
        }
        return out
    }

    private fun loadPodcastBoard(genreId: String) {
        activePodcastBoardId = genreId
        exitSearchMode("podcast")
        podcastSearchResults = emptyList()
        podcastInEpisodes = false
        if (genreId == "mine") {
            invalidatePodcastRequests()
            podcastListFeeds = myPodcastFeeds()
            renderPodcastTab()
            return
        }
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
                    if (activeTab == "podcast" && !podcastInEpisodes) renderPodcastTab()
                }
            } catch (e: Throwable) {
                main.post {
                    if (!isPodcastRequestActive(req)) return@post
                    podcastLoading = false
                    podcastError = e.message ?: tr("加载失败", "Load failed")
                    if (podcastListFeeds.isEmpty()) loadedTabs.remove("podcast")
                    if (activeTab == "podcast" && !podcastInEpisodes) {
                        if (podcastListFeeds.isNotEmpty()) toast(podcastError!!, isError = true)
                        renderPodcastTab()
                    }
                }
            }
        }
    }

    private fun enterPodcastChannel(feed: PodcastFeed, autoPlay: Boolean = false, openPage: Boolean = true) {
        val req = beginPodcastRequest("episodes", "", podcastSourceMode, feed.url.ifEmpty { feed.id })
        selectedPodcast = feed
        podcastLoading = true
        podcastError = null
        podcastEpisodes = emptyList()
        if (openPage) {
            if (activeTab == "podcast" && !podcastInEpisodes) podcastFeedScrollPos = trackListView.firstVisiblePosition to (trackListView.getChildAt(0)?.top ?: 0)
            tabScrollPos.remove("podcast")
            podcastInEpisodes = true
            renderPodcastTab()
            syncBackCallback()
            trackListView.setSelection(0)
            animatePanelEnter(listCardWrap, fromRight = true)
        } else {
            bgPodcastLoading++
            syncBreathing(miniPlayBtn, true)
        }
        val podSrc = if (feed.id == "sub") "my" else podcastSourceMode
        val podCountry = if (podSrc == features.feedRegionId("podcast")) podcastCountry else ""
        runIo {
            try {
                val eps = client.fetchPodcastEpisodes(feed).map { ep ->
                    ep.copy(
                        source = ep.source.ifEmpty { podSrc },
                        country = ep.country.ifEmpty { podCountry }
                    )
                }
                main.post {
                    if (!openPage) {
                        bgPodcastLoading = (bgPodcastLoading - 1).coerceAtLeast(0)
                        if (bgPodcastLoading == 0 && playerService?.engine?.isBuffering != true) syncBreathing(miniPlayBtn, false)
                    }
                    if (!isPodcastRequestActive(req)) return@post
                    podcastLoading = false
                    podcastError = null
                    if (eps.isEmpty()) { podcastListFeeds = podcastListFeeds.filterNot { it.url == feed.url }; podcastFeeds = podcastFeeds.filterNot { it.url == feed.url }; if (openPage) leavePodcastChannel() else if (activeTab == "podcast") renderPodcastTab(); toast(tr("该播客暂无内容，已隐藏", "No episodes found, hidden")); return@post }
                    podcastEpisodes = eps
                    if (activeTab == "podcast" && podcastInEpisodes) renderPodcastTab()
                    if (autoPlay) playTracks(eps, pickPodcastResumeIndex(eps))
                }
            } catch (e: Throwable) {
                main.post {
                    if (!openPage) {
                        bgPodcastLoading = (bgPodcastLoading - 1).coerceAtLeast(0)
                        if (bgPodcastLoading == 0 && playerService?.engine?.isBuffering != true) syncBreathing(miniPlayBtn, false)
                    }
                    if (!isPodcastRequestActive(req)) return@post
                    podcastLoading = false
                    podcastError = e.message ?: tr("网络请求失败", "Network request failed")
                    if (activeTab == "podcast" && podcastInEpisodes) renderPodcastTab() else if (!openPage) toast(podcastError!!, isError = true)
                }
            }
        }
    }

    private fun leavePodcastChannel() {
        invalidatePodcastRequests()
        podcastInEpisodes = false
        podcastUnheardOnly = false
        tabScrollPos.remove("podcast")
        if (activePodcastBoardId == "mine") podcastListFeeds = myPodcastFeeds()
        renderPodcastTab()
        syncBackCallback()
        podcastFeedScrollPos?.let { (p, t) -> trackListView.setSelectionFromTop(p, t) }
        animatePanelEnter(listCardWrap, fromRight = false)
    }

    private fun isPodcastEpisodeFinished(ep: TrackItem): Boolean = playedKeys.contains(ep.key)

    private fun createPodcastFeedRowView(): LinearLayout {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            setPadding(dp(10), dp(10), dp(8), dp(10))
        }
        val cover = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            clipToOutline = true
        }
        row.addView(cover, LinearLayout.LayoutParams(dp(46), dp(46)).apply { rightMargin = dp(11) })
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(TextView(this).apply { textSize = 14.5f; setTypeface(null, Typeface.BOLD); maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
        col.addView(TextView(this).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END })
        row.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        // 来源标签胶囊（精选 / 播客）
        row.addView(TextView(this).apply {
            textSize = 10.5f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(7), dp(2), dp(7), dp(2))
            visibility = View.GONE
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        row.addView(ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("播放播客", "Play podcast")
        }, LinearLayout.LayoutParams(dp(34), dp(34)).apply { leftMargin = dp(4) })
        return row
    }

    private fun bindPodcastFeedRow(row: LinearLayout, feed: PodcastFeed) {
        val th = currentTheme
        val cover = row.getChildAt(0) as ImageView
        val col = row.getChildAt(1) as LinearLayout
        val titleTv = col.getChildAt(0) as TextView
        val subTv = col.getChildAt(1) as TextView
        val tagTv = row.getChildAt(2) as TextView
        val playBtn = row.getChildAt(3) as ImageView

        val rowKey = (th.card.toLong() shl 32) or (th.accent.toLong() and 0xFFFFFFFFL)
        if (row.tag != rowKey) { row.tag = rowKey; row.background = focusableBg(th.card, dp(14), th.accent); cover.background = roundRect(th.cardHover, dp(10)) }
        ImageLoader.loadWithFallback(feed.pic, cover, { MuzikoIcons.drawable(MuzikoIcons.Kind.PODCAST, th.text3, dp(20)) })
        titleTv.text = feed.name
        titleTv.setTextColor(th.text)
        subTv.text = feed.category.ifEmpty { tr("播客频道", "Podcast") }
        subTv.setTextColor(th.text2)

        val badge = if (activeTab == "mine") features.podcastSourceLabel(feed.source.ifEmpty { podcastSourceMode }) else ""
        if (badge.isNotEmpty()) {
            tagTv.visibility = View.VISIBLE
            tagTv.text = badge
            tagTv.setTextColor(th.text2)
            if (tagTv.tag != th.cardHover) { tagTv.tag = th.cardHover; tagTv.background = roundRect(th.cardHover, dp(7)) }
        } else {
            tagTv.visibility = View.GONE
        }

        playBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PLAY, th.text3, dp(15)))
        playBtn.setOnClickListener {
            animatePop(playBtn)
            if (activeTab != "podcast") {
                activeTab = "podcast"
                userStore.setTab("podcast")
                updateTabStyles()
                syncSearchInputForTab("podcast")
            }
            enterPodcastChannel(feed, autoPlay = true)
        }
    }

    private fun playTracks(list: List<TrackItem>, index: Int) {
        requestNotificationPermOnce()
        val eng = playerService?.engine ?: return
        val rebasedList = list
        val track = rebasedList.getOrNull(index) ?: return
        val savedSec = userStore.getProgressSec(track.key)
        val resumeMs = if (savedSec > 5.0) (savedSec * 1000.0).toInt() else 0
        eng.playList(rebasedList, index, resumeMs)
        if (resumeMs > 5000) toast(tr("已自动续播至 ${formatSec(resumeMs / 1000)}", "Resumed at ${formatSec(resumeMs / 1000)}"))
    }

    private fun isTrackFavorited(track: TrackItem): Boolean = when (track.kind) {
        "radio" -> userStore.isRadioSubscribed(track)
        "podcast" -> userStore.isPodcastEpisodeFavorited(track.key)
        else -> userStore.isFavorite(track.key)
    }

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
            onShowTrackInfo = { showTrackInfoDialog(it) },
            onQueueItemLongClick = { anchor, pos -> showTrackContextMenu(anchor, -1, pos) },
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
                            if (idx >= 0) eng.removeFromQueue(idx)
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

    private fun formatSpeed(r: Float): String = if (r % 1f == 0f) String.format("%.1fx", r) else String.format("%gx", r)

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
                syncBreathing(miniPlayBtn, bgPodcastLoading > 0)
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
        val isFav = isTrackFavorited(track)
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
            syncBreathing(miniPlayBtn, eng.isBuffering || bgPodcastLoading > 0)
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

    private class TrackRowHolder(
        val cover: ImageView,
        val titleTv: TextView,
        val subTv: TextView,
        val vipTv: TextView,
        val tagTv: TextView,
        val qIv: ImageView,
        val removeTv: TextView,
        var rowBgKey: Long = Long.MIN_VALUE,
        var coverBgKey: Int = Int.MIN_VALUE,
        var vipBgKey: Int = Int.MIN_VALUE,
        var tagBgKey: Int = Int.MIN_VALUE,
        var qColorKey: Int = Int.MIN_VALUE
    )

    private fun createTrackRowView(): LinearLayout {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            setPadding(dp(10), dp(9), dp(8), dp(9))
        }
        val cover = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            clipToOutline = true
        }
        row.addView(cover, LinearLayout.LayoutParams(dp(44), dp(44)).apply { rightMargin = dp(11) })

        val titleTv = TextView(this).apply { textSize = 14f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val subTv = TextView(this).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(titleTv)
            addView(subTv)
        }
        row.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        // VIP 状态胶囊（默认隐藏）
        val vipTv = TextView(this).apply {
            textSize = 10f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(6), dp(2), dp(6), dp(2))
            visibility = View.GONE
        }
        row.addView(vipTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
        // 来源标签胶囊（对齐 Web/macOS）
        val tagTv = TextView(this).apply {
            textSize = 10.5f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(7), dp(2), dp(7), dp(2))
            visibility = View.GONE
        }
        row.addView(tagTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
        // 下一首播放无状态 + 矢量图标
        val qIv = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER; contentDescription = tr("下一首播放", "Play next") }
        row.addView(qIv, LinearLayout.LayoutParams(dp(30), dp(30)))
        // 自建歌单移出 ✕（默认隐藏）
        val removeTv = TextView(this).apply { text = "✕"; textSize = 13f; gravity = Gravity.CENTER; setPadding(dp(7), dp(6), dp(7), dp(6)); visibility = View.GONE }
        row.addView(removeTv)
        row.tag = TrackRowHolder(cover, titleTv, subTv, vipTv, tagTv, qIv, removeTv)
        return row
    }

    private fun bindTrackRow(row: LinearLayout, item: TrackItem, position: Int) {
        val th = currentTheme
        val h = row.tag as TrackRowHolder
        val cover = h.cover
        val titleTv = h.titleTv
        val subTv = h.subTv
        val vipTv = h.vipTv
        val tagTv = h.tagTv
        val qIv = h.qIv
        val removeTv = h.removeTv

        val eng = playerService?.engine
        val active = eng?.currentTrack?.key == item.key
        val rowBg = if (active) th.accentSoft else th.card
        val rowBgKey = (rowBg.toLong() shl 32) or (th.accent.toLong() and 0xFFFFFFFFL)
        if (h.rowBgKey != rowBgKey) { h.rowBgKey = rowBgKey; row.background = focusableBg(rowBg, dp(14), th.accent) }
        if (h.coverBgKey != th.cardHover) { h.coverBgKey = th.cardHover; cover.background = roundRect(th.cardHover, dp(10)) }
        val fallbackKind = when (item.kind) {
            "podcast" -> MuzikoIcons.Kind.PODCAST
            "radio" -> MuzikoIcons.Kind.RADIO
            else -> MuzikoIcons.Kind.LIBRARY
        }
        ImageLoader.loadWithFallback(item.pic, cover, { MuzikoIcons.drawable(fallbackKind, th.text3, dp(18)) })

        titleTv.text = item.title
        titleTv.setTextColor(if (active) th.accent else th.text)
        titleTv.setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)

        val resume = progressMap[item.key] ?: 0.0
        val resumeText = when {
            item.kind == "podcast" && isPodcastEpisodeFinished(item) -> tr(" · 已听", " · Played")
            resume > 3.0 -> tr(" · 续播 ${formatSec(resume.toInt())}", " · Resume ${formatSec(resume.toInt())}")
            else -> ""
        }
        subTv.text = "${item.subtitle}$resumeText"
        subTv.setTextColor(th.text2)

        if (item.vipTag.isNotEmpty()) {
            val vipSt = vips.firstOrNull { it.platform.equals(item.source, ignoreCase = true) }
            val unlocked = if (vipSt != null) vipSt.loggedIn && vipSt.tokenState != "invalid" && (item.vipPlayable || item.vipTag.equals("VIP", ignoreCase = true)) else item.vipPlayable
            vipTv.visibility = View.VISIBLE
            vipTv.text = item.vipTag
            val vipBg = if (unlocked) Color.argb(40, 245, 158, 11) else th.line
            vipTv.setTextColor(if (unlocked) Color.parseColor(if (th.isDark) "#FBBF24" else "#B45309") else th.text3)
            if (h.vipBgKey != vipBg) { h.vipBgKey = vipBg; vipTv.background = roundRect(vipBg, dp(6)) }
        } else {
            vipTv.visibility = View.GONE
        }

        val badge = if (activeTab == "mine" || (activeTab == "online" && onlineSearchMode && selectedSource.isEmpty())) item.sourceLabel else ""
        if (badge.isNotEmpty()) {
            tagTv.visibility = View.VISIBLE
            tagTv.text = badge
            tagTv.setTextColor(th.text2)
            if (h.tagBgKey != th.cardHover) { h.tagBgKey = th.cardHover; tagTv.background = roundRect(th.cardHover, dp(7)) }
        } else {
            tagTv.visibility = View.GONE
        }

        if (h.qColorKey != th.text3) {
            h.qColorKey = th.text3
            qIv.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PLUS, th.text3, dp(15)))
        }
        qIv.setOnClickListener {
            animatePop(qIv)
            when (playerService?.engine?.enqueueNext(item)) {
                1 -> toast(tr("已加入队列：${item.title}", "Added to queue: ${item.title}"))
                2 -> toast(tr("下一首播放：${item.title}", "Playing next: ${item.title}"))
                0 -> toast(tr("当前正在播放：${item.title}", "Already playing: ${item.title}"))
            }
        }

        val plId = activePlaylistIdForRows
        if (plId != null) {
            removeTv.visibility = View.VISIBLE
            removeTv.setTextColor(th.text3)
            removeTv.setOnClickListener {
                runIo {
                    val res = userStore.removeFromPlaylist(plId, item.key)
                    main.post {
                        res.onSuccess { toast(tr("已从歌单移出：${item.title}", "Removed from playlist: ${item.title}")) }
                            .onFailure { e -> toast(tr("移出失败：${e.message}", "Remove failed: ${e.message}"), isError = true) }
                    }
                }
            }
        } else {
            removeTv.visibility = View.GONE
        }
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
        val th = currentTheme
        var dlgRef: Dialog? = null
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(20), dp(18), dp(20), dp(16))
        }
        card.addView(dialogHeader(tr("加入歌单", "Add to Playlist"), th, bottomPadDp = 10) { dlgRef?.dismiss() })
        val listBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (pl in snapshot) {
            val row = TextView(this).apply {
                text = "${pl.name} (${pl.items.size})"
                textSize = 14f
                setTextColor(th.text)
                gravity = Gravity.CENTER_VERTICAL
                minHeight = dp(44)
                isFocusable = true
                background = focusableBorderBg(th.bg, th.line, dp(12), th.accent)
                setPadding(dp(14), 0, dp(14), 0)
                setOnClickListener {
                    dlgRef?.dismiss()
                    runIo {
                        val res = userStore.addToPlaylist(pl.id, track)
                        main.post {
                            res.onSuccess { toast(tr("已加入歌单：${pl.name}", "Added to playlist: ${pl.name}")) }
                                .onFailure { e -> toast(tr("添加到歌单失败：${e.message}", "Failed to add: ${e.message}"), isError = true) }
                        }
                    }
                }
            }
            listBox.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8) })
        }
        val newRow = TextView(this).apply {
            text = tr("+ 新建歌单并加入", "+ New Playlist & Add")
            textSize = 14f
            setTypeface(null, Typeface.BOLD)
            setTextColor(th.accent)
            gravity = Gravity.CENTER
            minHeight = dp(44)
            isFocusable = true
            background = focusableBg(th.accentSoft, dp(12), th.accent)
            setPadding(dp(14), 0, dp(14), 0)
            setOnClickListener {
                dlgRef?.dismiss()
                showCreateAndAddPlaylistDialog(track)
            }
        }
        listBox.addView(newRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        card.addView(ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(listBox)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        dlgRef = showCardDialog(card, maxWidthDp = 420)
    }

    private fun showCreatePlaylistDialog() = showInputDialog(tr("新建歌单", "New Playlist"), hint = tr("歌单名称", "Playlist name"), confirmText = tr("创建", "Create"), singleLine = true) { name ->
        runIo {
            val res = userStore.createPlaylist(name)
            main.post {
                res.onSuccess { pl ->
                    mineMode = "playlist:${pl.id}"
                    if (activeTab == "mine") renderMineTab()
                    toast(tr("已创建歌单：${pl.name}", "Created playlist: ${pl.name}"))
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
        mineMode = "fav"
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
            setTypeface(null, Typeface.BOLD)
            fontFeatureSettings = "tnum"
            maxLines = 1
            minWidth = dp(if (MuzikoL10n.isZh) 86 else 118)
        }
        downloadCancelBtn = TextView(this).apply {
            text = tr("取消", "Cancel")
            textSize = 12f
            setTypeface(null, Typeface.BOLD)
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
        val th = currentTheme
        var dlgRef: MuzikoCardDialog? = null
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.card, th.line, dp(22))
            setPadding(dp(20), dp(18), dp(20), dp(18))
        }
        card.addView(dialogHeader(tr("曲库目录暂无写入权限", "Music Folder Not Writable"), th, bottomPadDp = 8) { dlgRef?.dismiss() })
        card.addView(TextView(this).apply {
            text = tr("当前目录「${currentDir.path}」受 Android 存储限制无法直接保存下载文件。\n\n你可以授予所有文件访问权限以直接保存到公共音乐目录，或切换至应用专属音乐目录（即时可写）。", "Folder \"${currentDir.path}\" is restricted by Android storage rules.\n\nGrant all-files access to save here, or switch to the app's private music folder.")
            textSize = 13.5f; setTextColor(th.text2); setPadding(0, 0, 0, dp(16))
        })
        val foot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL }
        foot.addView(dialogPill(tr("改存应用目录", "App Folder"), th) { dlgRef?.dismiss(); applyMusicDir(appDir) { onReady() } },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(8) })
        val permLabel = if (Build.VERSION.SDK_INT >= 30) tr("授予存储权限", "Grant Access") else tr("申请存储权限", "Request Permission")
        foot.addView(dialogPill(permLabel, th, primary = true) {
            dlgRef?.dismiss()
            if (Build.VERSION.SDK_INT >= 30) {
                PermissionHelper.requestAllFilesAccess(this)
                toast(tr("授权完成后请再次点击下载", "Tap download again after granting access"))
            } else PermissionHelper.requestIfNeeded(this)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(foot)
        dlgRef = showCardDialog(card, maxWidthDp = 440)
    }

    private fun enqueueDownloads(tracks: List<TrackItem>) {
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
                    val exists = client.checkDownloaded(pending)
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
        slowNoticeOverlay.visibility = View.GONE
        downloadBar.visibility = View.VISIBLE
        syncDownloadBarProgress()
        runIo {
            try {
                val res = client.downloadTrack(track, quality)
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

    private fun refreshVipsAsync() {
        runIo {
            try {
                val list = client.fetchVips()
                main.post { applyVips(list) }
            } catch (_: Throwable) {}
        }
    }

    private fun applyVips(updated: List<VIPStatus>, refreshOnline: Boolean = false) {
        vips = updated
        updateHeaderActions()
        notifyAdapterPreservingFocus(trackAdapter)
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
        text = label; textSize = 13.5f; setTypeface(null, Typeface.BOLD); setTextColor(fg); gravity = Gravity.CENTER; isFocusable = true
        background = bg; setPadding(dp(hPadDp), 0, dp(hPadDp), 0); setOnClickListener { onClick() }
    }

    private fun showVipEditorDialog(platform: String, name: String) {
        val th = currentTheme
        val meta = features.sourceMeta.firstOrNull { it.id == platform }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.card, th.line, dp(22))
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

        showVipSubDialog(card) {
            input.clearFocus()
            (getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(input.windowToken, 0)
        }
    }

    private fun startExportBackup() {
        val filename = "muziko.json"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/json"
            putExtra(Intent.EXTRA_TITLE, filename)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_EXPORT_BACKUP)
        } catch (_: Throwable) {
            runIo {
                try {
                    val dir = getExternalFilesDir(null) ?: filesDir
                    val outFile = java.io.File(dir, filename)
                    outFile.writeText(userStore.exportBackupJson(), Charsets.UTF_8)
                    main.post { toast(tr("已导出到：${outFile.absolutePath}", "Exported to: ${outFile.absolutePath}")) }
                } catch (e: Throwable) {
                    main.post { toast(tr("导出失败：${e.message}", "Export failed: ${e.message}"), isError = true) }
                }
            }
        }
    }

    private fun confirmAndStartImportBackup() = showConfirmDialog(
        tr("导入数据", "Import Data"),
        tr("导入 muziko.json 将覆盖本机当前的收藏、历史、歌单、进度、播放队列、订阅与偏好设置（不影响会员凭据）。是否继续？", "Importing muziko.json will overwrite local favorites, history, playlists, progress, queue, subscriptions, and preferences (VIP credentials are kept). Continue?"),
        tr("选择文件", "Choose File")
    ) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/plain"))
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_IMPORT_BACKUP)
        } catch (_: Throwable) {
            toast(tr("当前设备不支持系统文件选择器", "System file picker is not available"), isError = true)
        }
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
        val actionW = searchActionBtn.width.takeIf { it > 0 } ?: dp(60)
        val avail = barW - actionW - dp(16) - dp(148)
        val paint = android.graphics.Paint().apply { textSize = 12.5f * resources.displayMetrics.scaledDensity }
        val plainW = plainLabels.sumOf { paint.measureText(it).toInt() + dp(22) }
        val regionW = regionLabels.sumOf { paint.measureText(it).toInt() + dp(34) }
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
        searchLeftSlot.removeAllViews()
        searchLeftSlot.visibility = View.VISIBLE
        val capsule = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = cardBorderBg(th.card, th.line, dp(15))
        }
        searchLeftSlot.addView(capsule, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
        return capsule
    }

    private fun addSourceBtn(
        host: LinearLayout,
        label: String,
        active: Boolean,
        compact: Boolean = false,
        hasChevron: Boolean = false,
        enabled: Boolean = true,
        onClick: (View) -> Unit
    ) {
        val th = currentTheme
        val fg = if (active) th.chipActiveFg else th.text2
        val radius = dp(if (compact) 11 else 16)
        val btn = TextView(this).apply {
            text = label
            textSize = if (compact) 14f else 12.5f
            setTextColor(fg)
            setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            isEnabled = enabled
            isFocusable = enabled
            alpha = if (enabled) 1f else 0.42f
            background = if (active) {
                focusableBg(th.chipActiveBg, radius, th.accent)
            } else if (compact) {
                focusableBg(Color.TRANSPARENT, radius, th.accent)
            } else {
                focusableBorderBg(th.card, th.line, radius, th.accent)
            }
            if (hasChevron) {
                compoundDrawablePadding = dp(3)
                setCompoundDrawablesWithIntrinsicBounds(null, null, MuzikoIcons.drawable(MuzikoIcons.Kind.CHEVRON_DOWN, fg, dp(12)), null)
            }
            setPadding(dp(if (compact) 10 else 12), if (compact) 0 else dp(6), dp(if (hasChevron) 7 else if (compact) 10 else 12), if (compact) 0 else dp(6))
            setOnClickListener { onClick(it) }
        }
        val h = if (compact) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT
        host.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, h).apply {
            if (host.childCount > 0) leftMargin = dp(if (compact) 2 else 8)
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

    private fun showSelectPopupMenu(anchor: View, options: List<Pair<String, String>>, current: String, onPick: (String) -> Unit) {
        showDropdownPopup(anchor, options.map { (code, label) ->
            DropEntry(label, selected = code.equals(current, ignoreCase = true)) { onPick(code) }
        }, alignRight = false)
    }

    private fun showPodcastCountryMenu(anchor: View, srcId: String = "") {
        val options = features.feedRegions("podcast", srcId).map { it to TrackItem.regionDisplayName(it) }
        if (options.isEmpty()) return
        showSelectPopupMenu(anchor, options, podcastCountry) { code ->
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
        showSelectPopupMenu(anchor, options, radioCountry) { code ->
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
            REQ_EXPORT_BACKUP -> runIo {
                try {
                    val json = userStore.exportBackupJson()
                    contentResolver.openOutputStream(uri, "wt")?.use { it.write(json.toByteArray(Charsets.UTF_8)) }
                        ?: throw java.io.IOException(tr("无法写入所选文件", "Cannot write to selected file"))
                    main.post { toast(tr("个人数据导出成功", "Data exported")) }
                } catch (e: Throwable) {
                    main.post { toast(tr("导出失败：${e.message}", "Export failed: ${e.message}"), isError = true) }
                }
            }
            REQ_IMPORT_BACKUP -> runIo {
                try {
                    val raw = contentResolver.openInputStream(uri)?.use { inp ->
                        val buf = java.io.ByteArrayOutputStream()
                        val chunk = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val n = inp.read(chunk)
                            if (n < 0) break
                            total += n
                            if (total > 8 * 1024 * 1024) throw IllegalArgumentException(tr("备份文件超过 8 MiB 上限", "Backup file exceeds 8 MiB limit"))
                            buf.write(chunk, 0, n)
                        }
                        buf.toString("UTF-8")
                    } ?: throw java.io.IOException(tr("无法读取所选文件", "Cannot read selected file"))
                    val res = userStore.importBackupJson(raw)
                    main.post {
                        res.onSuccess { msg ->
                            applyImportedState()
                            toast(msg)
                        }.onFailure { e -> toast(tr("导入失败：${e.message}", "Import failed: ${e.message}"), isError = true) }
                    }
                } catch (e: Throwable) {
                    main.post { toast(tr("导入失败：${e.message}", "Import failed: ${e.message}"), isError = true) }
                }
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
            val rowPos = idx / cols
            val colIdx = idx % cols
            trackListView.post { if (isUiAlive()) focusListCell(rowPos, colIdx, movingDown = true) }
        }
    }

    /** 列表项上下文操作菜单（遥控器长按确认键或按 MENU 键打开，补齐行内小按钮功能）。 */
    private fun showTrackContextMenu(anchor: View, dataIdx: Int, queuePos: Int = -1) {
        if (queuePos < 0) {
            if (showingMinePodcasts && dataIdx >= podcastFavEpisodes.size) {
                val feed = displayedPodcastFeeds.getOrNull(dataIdx - podcastFavEpisodes.size) ?: return
                showPodcastFeedContextMenu(anchor, feed, dataIdx)
                return
            }
            if (showingPodcastChannelList) {
                val feed = displayedPodcastFeeds.getOrNull(dataIdx) ?: return
                showPodcastFeedContextMenu(anchor, feed, dataIdx)
                return
            }
        }
        val eng = playerService?.engine
        val item = if (queuePos >= 0) eng?.queue?.getOrNull(queuePos) else when {
            showingMinePodcasts -> podcastFavEpisodes
            activeTab == "library" -> localTracks.toList()
            else -> displayedTracks
        }.getOrNull(dataIdx)
        item ?: return
        val fav = isTrackFavorited(item)
        val favLabel = when (item.kind) {
            "podcast" -> tr("收藏节目", "Favorite")
            "radio" -> tr("收藏电台", "Favorite")
            else -> tr("收藏歌曲", "Favorite")
        }
        val entries = ArrayList<DropEntry>()
        entries.add(DropEntry(tr("立即播放", "Play Now"), icon = MuzikoIcons.Kind.PLAY) {
            if (queuePos >= 0) eng?.playIndex(queuePos) else onDataItemClick(dataIdx)
        })
        if (queuePos < 0 && !item.isLive) {
            entries.add(DropEntry(tr("下一首播", "Play Next"), icon = MuzikoIcons.Kind.PLUS) {
                when (eng?.enqueueNext(item)) {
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
        entries.add(DropEntry(tr("加入歌单", "Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) {
            showPickOrCreatePlaylistDialog(item)
        })
        if (features.canWriteLibrary && item.isDownloadable) {
            entries.add(DropEntry(tr("下载歌曲", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) {
                enqueueDownloads(listOf(item))
            })
        }
        entries.add(DropEntry("", isDivider = true))
        entries.add(DropEntry(tr("复制信息", "Copy Info"), icon = MuzikoIcons.Kind.INFO) {
            copyToClipboard(if (item.artist.isEmpty()) item.title else "${item.title} - ${item.artist}")
        })
        entries.add(DropEntry(tr("曲目详情", "Track Info"), icon = MuzikoIcons.Kind.INFO) {
            showTrackInfoDialog(item)
        })
        val plId = if (queuePos >= 0) null else activePlaylistIdForRows
        if (queuePos >= 0) {
            entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("移出队列", "Remove"), icon = MuzikoIcons.Kind.TRASH, destructive = true) { eng?.removeFromQueue(queuePos) })
        } else if (plId != null) {
            entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("移出歌单", "Remove It"), icon = MuzikoIcons.Kind.TRASH, destructive = true) {
                runIo {
                    val res = userStore.removeFromPlaylist(plId, item.key)
                    main.post {
                        res.onSuccess { toast(tr("已从歌单移出：${item.title}", "Removed from playlist: ${item.title}")) }
                            .onFailure { e -> toast(tr("移出失败：${e.message}", "Remove failed: ${e.message}"), isError = true) }
                    }
                }
            })
        } else if (features.canWriteLibrary && item.kind == "library" && item.localFile.isNotEmpty()) {
            entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("从曲库删除", "Delete from library"), icon = MuzikoIcons.Kind.TRASH, destructive = true) {
                confirmDeleteLocalTrack(item)
            })
        }
        showDropdownPopup(anchor, entries, alignRight = false, focusable = true)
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


    private fun showPodcastFeedContextMenu(anchor: View, feed: PodcastFeed, dataIdx: Int) {
        val subbed = isPodcastSubscribed(feed.url)
        val entries = listOf(
            DropEntry(tr("立即播放", "Play Now"), icon = MuzikoIcons.Kind.PLAY) {
                if (activeTab != "podcast") {
                    activeTab = "podcast"
                    userStore.setTab("podcast")
                    updateTabStyles()
                    syncSearchInputForTab("podcast")
                }
                enterPodcastChannel(feed, autoPlay = true)
            },
            DropEntry(
                if (subbed) tr("取消收藏", "Unfavorite") else tr("收藏频道", "Favorite"),
                icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE
            ) { togglePodcastSub(feed); renderActiveTab() }
        )
        showDropdownPopup(anchor, entries, alignRight = false, focusable = true)
    }

    private fun addChip(label: String, active: Boolean, icon: MuzikoIcons.Kind? = null, onClick: () -> Unit) {
        chipsContainer.addView(
            chipView(label, active, currentTheme, 16, 12.5f, icon) { onClick() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) }
        )
    }

    private fun addSecondaryChip(label: String, active: Boolean, onClick: () -> Unit) {
        cardsContainer.addView(
            chipView(label, active, currentTheme, 15, 12f) { onClick() },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) }
        )
    }

    private fun openExternalUrl(url: String) {
        try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } catch (_: Throwable) {}
    }

    private fun formatSec(sec: Int): String = String.format("%02d:%02d", sec / 60, sec % 60)

    private fun formatUptime(sec: Long): String {
        val m = sec.coerceAtLeast(0L) / 60L
        if (m < 1L) return tr("< 1 分钟", "< 1m")
        if (m < 60L) return if (MuzikoL10n.isZh) "${m} 分钟" else "${m}m"
        val h = m / 60L
        if (h < 24L) return if (MuzikoL10n.isZh) "${h} 小时 ${m % 60L} 分" else "${h}h ${m % 60L}m"
        return if (MuzikoL10n.isZh) "${h / 24L} 天 ${h % 24L} 小时" else "${h / 24L}d ${h % 24L}h"
    }

    private fun onDataItemClick(idx: Int) {
        lastFocusedListPos = idx
        if (showingMinePodcasts) {
            if (idx < podcastFavEpisodes.size) {
                val item = podcastFavEpisodes[idx]
                val eng = playerService?.engine
                if (eng?.currentTrack?.key == item.key) {
                    if (eng.isPlaying || eng.isBuffering) openNowPlaying(initialPanel = 0) else eng.resume()
                } else {
                    playTracks(podcastFavEpisodes, idx)
                }
            } else {
                val feed = displayedPodcastFeeds.getOrNull(idx - podcastFavEpisodes.size) ?: return
                activeTab = "podcast"
                userStore.setTab("podcast")
                updateTabStyles()
                syncSearchInputForTab("podcast")
                enterPodcastChannel(feed)
            }
        } else if (showingPodcastChannelList) {
            displayedPodcastFeeds.getOrNull(idx)?.let { enterPodcastChannel(it) }
        } else {
            val list = if (activeTab == "library") localTracks.toList() else displayedTracks
            val item = list.getOrNull(idx)
            val eng = playerService?.engine
            if (item != null && eng?.currentTrack?.key == item.key) {
                if (eng.isPlaying || eng.isBuffering) openNowPlaying(initialPanel = 0) else eng.resume()
            } else if (item != null) {
                when {
                    item.kind == "radio" -> playTracks(listOf(item), 0)
                    activeTab == "online" && onlineSearchMode -> {
                        requestNotificationPermOnce()
                        val resumeSec = progressMap[item.key] ?: 0.0
                        eng?.playInsertNext(item, if (resumeSec > 5.0) (resumeSec * 1000).toInt() else 0)
                    }
                    else -> playTracks(list, idx)
                }
            }
        }
    }



    private fun toast(msg: String, isError: Boolean = false) {
        if (msg.isEmpty()) return
        activeToast?.cancel()
        activeToast = Toast.makeText(this, msg, if (isError || msg.length >= 20) Toast.LENGTH_LONG else Toast.LENGTH_SHORT).also { it.show() }
    }

    companion object {
        private const val R_GRID_TAG = 0x7f0e0001
        private const val R_GRID_IDX_TAG = 0x7f0e0002
        private const val R_GRID_ROW_TAG = 0x7f0e0003
        private const val R_GRID_COL_TAG = 0x7f0e0004
        private const val LOCAL_PAGE_SIZE = 100
        private const val BOARD_PAGE_SIZE = 30
        private const val REQ_EXPORT_BACKUP = 4101
        private const val REQ_IMPORT_BACKUP = 4102
        private const val REQ_PICK_MUSIC_DIR = 4103
        private const val REQ_PERM_NOTIF = 4104
        private const val REQ_PERM_AUDIO = 4105
        private val AUDIO_IMPORT_EXTS = setOf("mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "wma", "alac", "aiff", "aif", "ape", "wv", "dsf", "dff", "webm", "mp4", "m4b", "3gp")
    }
}

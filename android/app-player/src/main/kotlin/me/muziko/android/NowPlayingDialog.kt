package me.muziko.android

import android.app.Dialog
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.transition.Fade
import android.transition.TransitionManager
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextView

/**
 * 纯原生沉浸式全屏播放页（对标 Web 版 #sheetBackdrop 与 Apple 端 NowPlayingSheetView）：
 * - 接入 MuzikoTheme 全套主题（支持自动跟随系统暗黑模式实时刷新）
 * - 顶栏按窗口宽度自适应 3/2/1 栏：>= 1000dp 三栏（封面 | 歌词 | 队列，分段锁定）；>= 720dp 双栏（封面 | 歌词或队列）；< 720dp 单栏切换，底部播控常驻
 * - 全矢量 Canvas 图标（播放/暂停/上下首/爱心/下载/工具卡/队列），彻底消除系统 Emoji 渲染错乱
 * - 底部平滑滑入/滑出转场与面板横向微位移过渡
 */
class NowPlayingDialog(
    private val ctx: Context,
    private val engine: PlaybackEngine,
    private val themeProvider: () -> MuzikoTheme,
    private val isFavorite: (TrackItem) -> Boolean,
    private val onToggleFavorite: (TrackItem) -> Unit,
    private val onAddToPlaylist: (TrackItem) -> Unit,
    private val onToast: (String) -> Unit,
    private val onDownload: ((TrackItem) -> Unit)? = null,
    private val onDeleteLocal: ((TrackItem) -> Unit)? = null,
    private val onBatchDownloadQueue: (() -> Unit)? = null,
    private val onSaveQueuePlaylist: (() -> Unit)? = null,
    private val onShowTrackInfo: ((TrackItem) -> Unit)? = null,
    private val onQueueItemLongClick: ((View, Int) -> Unit)? = null,
    private val onRemoveFromQueue: ((Int) -> Unit)? = null,
    private val onQueueCleared: (() -> Unit)? = null,
    private val queueSortMode: () -> String = { "" },
    private val onSortQueue: ((String) -> Unit)? = null,
    private val onCancelDownload: (() -> Unit)? = null,
    private val isVipUnlocked: (TrackItem) -> Boolean = { it.vipPlayable },
    private val initialPanel: Int = 0
) : Dialog(ctx, android.R.style.Theme_Material_NoActionBar) {

    private val isWideLayout: Boolean get() = ctx.resources.configuration.screenWidthDp >= 720
    private val isShortLandscape: Boolean get() = isWideLayout && ctx.resources.configuration.screenHeightDp < 480
    private val hasSplitLyrics: Boolean get() = isWideLayout && !isShortLandscape
    private val isThreeColLayout: Boolean get() = ctx.resources.configuration.screenWidthDp >= 1000 && !isShortLandscape
    private val isQueueVisible: Boolean get() = isThreeColLayout || activePanel == 1
    private val isLyricsVisible: Boolean get() = isThreeColLayout || (hasSplitLyrics && activePanel != 1) || (!hasSplitLyrics && activePanel == 2)
    private var layoutKey: Int = ctx.resources.configuration.let { (it.screenWidthDp shl 16) or it.screenHeightDp }
    private var activePanel = when (initialPanel) { 1 -> 1; 2 -> 2; else -> 0 } // 0=封面, 1=队列, 2=歌词
    private var draggingSeek = false
    private var dragQueueIdx = -1
    private var pendingQueuePreDraw: android.view.ViewTreeObserver.OnPreDrawListener? = null
    private var dragOverIdx = -1
    private var dragGrabOffsetY = 0f
    private var dragGhostBmp: android.graphics.Bitmap? = null
    private val queueListLoc = IntArray(2)
    private var lastScrolledLyricIdx = -1
    private var activeLyricIdx = -1
    private var lyricUserScrollUntilMs = 0L
    private var lastTrackKey = ""
    private var lastMetaSig = ""
    private var lastPlayBtnKey = ""
    private val renderSigs = HashMap<String, String>()
    private val coverEase = android.view.animation.PathInterpolator(0.22f, 1f, 0.36f, 1f)
    private lateinit var bodyFrame: FrameLayout

    private inline fun ifChanged(key: String, sig: String, block: () -> Unit) {
        if (renderSigs[key] != sig) {
            renderSigs[key] = sig
            block()
        }
    }

    private fun TextView.setTextIf(s: CharSequence) { if (text.toString() != s.toString()) text = s }

    private val uiHandler = Handler(Looper.getMainLooper())
    private val sleepTick = object : Runnable {
        override fun run() {
            if (isShowing && engine.sleepTimerMinutes > 0) {
                updateSleepTile()
                uiHandler.postDelayed(this, 1000L)
            }
        }
    }

    private lateinit var rootView: LinearLayout
    private lateinit var segWrap: LinearLayout
    private lateinit var tabNowBtn: TextView
    private lateinit var tabLyricBtn: TextView
    private lateinit var tabQueueBtn: TextView
    private lateinit var closeBtn: ImageView
    private lateinit var queueMoreBtn: ImageView

    private lateinit var nowPlayingPanel: LinearLayout
    private lateinit var coverBox: FrameLayout
    private lateinit var coverImg: ImageView
    private lateinit var lyricContainer: LinearLayout
    private lateinit var lyricList: ListView
    private lateinit var lyricEmptyBox: LinearLayout
    private lateinit var lyricEmptyTitle: TextView
    private lateinit var lyricEmptySub: TextView

    private lateinit var titleTv: TextView
    private lateinit var subtitleTv: TextView
    private lateinit var metaTagsRow: LinearLayout
    private lateinit var seekBar: SeekBar
    private lateinit var timeRow: LinearLayout
    private lateinit var liveBadgeRow: LinearLayout
    private lateinit var liveBadgeIcon: ImageView
    private lateinit var liveBadgeTv: TextView
    private lateinit var elapsedTv: TextView
    private lateinit var durationTv: TextView
    private lateinit var prevBtn: ImageView
    private lateinit var playPauseBtn: ImageView
    private lateinit var nextBtn: ImageView

    private lateinit var tileFav: LinearLayout
    private lateinit var tileFavIcon: ImageView
    private lateinit var tileFavLabel: TextView
    private lateinit var tileDownload: LinearLayout
    private lateinit var tileDownloadIcon: ImageView
    private lateinit var tileDownloadLabel: TextView
    private lateinit var tileDelete: LinearLayout
    private lateinit var tileDeleteIcon: ImageView
    private lateinit var tileDeleteLabel: TextView
    private lateinit var tileInfo: LinearLayout
    private lateinit var tileInfoIcon: ImageView
    private lateinit var tileInfoLabel: TextView
    private lateinit var tileMode: LinearLayout
    private lateinit var tileModeIcon: ImageView
    private lateinit var tileModeLabel: TextView
    private lateinit var tileSpeed: LinearLayout
    private lateinit var tileSpeedIcon: ImageView
    private lateinit var tileSpeedLabel: TextView
    private lateinit var tileSleep: LinearLayout
    private lateinit var tileSleepIcon: ImageView
    private lateinit var tileSleepLabel: TextView
    private lateinit var tilePlaylist: LinearLayout
    private lateinit var tilePlaylistIcon: ImageView
    private lateinit var tilePlaylistLabel: TextView

    private lateinit var queuePanel: LinearLayout
    private var podcastUnheardOnly = false
    private lateinit var queueCard: FrameLayout
    private lateinit var queueList: ListView
    private lateinit var queueDropLine: View
    private lateinit var queueDragGhost: ImageView
    private lateinit var queueEmptyTv: TextView

    private lateinit var dlBar: FrameLayout
    private lateinit var dlSpin: ProgressBar
    private lateinit var dlStatusTv: TextView
    private lateinit var dlCancelBtn: TextView
    private lateinit var dlProgressView: View
    private var dlRunning = false
    private var dlText = ""
    private var dlProgress = 0.06f

    private val th: MuzikoTheme get() = themeProvider()
    private val lyricActiveTf: Typeface = if (android.os.Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, 600, false) else Typeface.DEFAULT_BOLD
    private val lyricNormalTf: Typeface = if (android.os.Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, 500, false) else Typeface.DEFAULT

    private val lyricAdapter = object : BaseAdapter() {
        override fun getCount(): Int = engine.lyrics.size
        override fun getItem(p: Int): Any = engine.lyrics[p]
        override fun getItemId(p: Int): Long = p.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val row = (convertView as? FrameLayout) ?: FrameLayout(ctx).apply {
                descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
                val tv = TextView(ctx).apply {
                    gravity = if (hasSplitLyrics) Gravity.START else Gravity.CENTER
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                }
                addView(tv, FrameLayout.LayoutParams(
                    if (hasSplitLyrics) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    if (hasSplitLyrics) Gravity.START else Gravity.CENTER_HORIZONTAL
                ))
            }
            val tv = row.getChildAt(0) as TextView
            val active = position == activeLyricIdx
            tv.text = engine.lyrics[position].text
            tv.setTextColor(if (active) th.lyricActive else th.text3)
            tv.alpha = when { active -> 1f; activeLyricIdx >= 0 && kotlin.math.abs(position - activeLyricIdx) == 1 -> 0.7f; else -> 0.4f }
            tv.textSize = if (active) (if (hasSplitLyrics) 21f else 19f) else (if (hasSplitLyrics) 19f else 17f)
            tv.typeface = if (active) lyricActiveTf else lyricNormalTf
            return row
        }
    }

    private fun queuePodcastFeed(): PodcastFeed? {
        val cur = engine.currentTrack
        val item = if (cur?.kind == "podcast" && cur.feedUrl.isNotEmpty()) cur else engine.queue.firstOrNull { it.kind == "podcast" && it.feedUrl.isNotEmpty() }
        return item?.let { PodcastFeed(it.feedUrl, it.feedName.ifEmpty { it.artist.ifEmpty { it.title } }, "", it.feedUrl, it.pic, it.source) }
    }
    private var cachedVisibleQueueIndices: List<Int> = emptyList()
    private var cachedPlayedKeys: Set<String> = emptySet()
    private fun rebuildVisibleQueueIndices(podFeed: PodcastFeed?, playedKeys: Set<String>?) {
        val prevSize = cachedVisibleQueueIndices.size
        cachedPlayedKeys = playedKeys ?: emptySet()
        val hidePlayed = podcastUnheardOnly && podFeed != null
        cachedVisibleQueueIndices = if (!hidePlayed || playedKeys == null) engine.queue.indices.toList()
        else engine.queue.indices.filter { i -> i == engine.currentIndex || engine.queue[i].kind != "podcast" || !playedKeys.contains(engine.queue[i].key) }
        if (dragQueueIdx >= 0 && cachedVisibleQueueIndices.size != prevSize) clearQueueDrag()
    }
    private val queueAdapter = object : BaseAdapter() {
        override fun getCount(): Int = cachedVisibleQueueIndices.size
        override fun getItem(p: Int): Any = engine.queue[cachedVisibleQueueIndices[p]]
        override fun getItemId(p: Int): Long = cachedVisibleQueueIndices[p].toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup?): View {
            val realIdx = cachedVisibleQueueIndices[position]
            val row = (convertView as? LinearLayout) ?: createQueueRow()
            bindQueueRow(row, realIdx, engine.queue[realIdx])
            return row
        }
    }

    init {
        requestWindowFeature(Window.FEATURE_NO_TITLE)
        setContentView(buildRootView())
        switchPanel(activePanel, animate = false)
    }

    private var dismissing = false

    private fun animateSheet(open: Boolean, onEnd: (() -> Unit)? = null) {
        rootView.animate().cancel()
        rootView.pivotX = rootView.width * 0.5f
        rootView.pivotY = rootView.height.toFloat()
        val s = if (open) 1f else 0.985f
        rootView.animate()
            .alpha(if (open) 1f else 0f)
            .translationY(if (open) 0f else dp(16).toFloat())
            .scaleX(s).scaleY(s)
            .setDuration(if (open) 220L else 160L)
            .setInterpolator(if (open) android.view.animation.DecelerateInterpolator(1.6f) else android.view.animation.AccelerateDecelerateInterpolator())
            .withLayer()
            .apply { if (onEnd != null) withEndAction(onEnd) }
            .start()
    }

    override fun show() {
        dismissing = false
        window?.setWindowAnimations(0)
        window?.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
        window?.setDimAmount(0.32f)
        rootView.alpha = 0f
        rootView.translationY = dp(16).toFloat()
        rootView.scaleX = 0.985f
        rootView.scaleY = 0.985f
        super.show()
        uiHandler.removeCallbacks(sleepTick)
        if (engine.sleepTimerMinutes > 0) uiHandler.post(sleepTick)
        rootView.post {
            if (!isShowing || dismissing) return@post
            animateSheet(true)
            focusActivePanel()
        }
    }

    private fun clearQueueDrag() {
        dragQueueIdx = -1
        dragOverIdx = -1
        if (::queueDropLine.isInitialized) queueDropLine.visibility = View.GONE
        if (::queueDragGhost.isInitialized) { queueDragGhost.visibility = View.GONE; queueDragGhost.setImageDrawable(null) }
        dragGhostBmp?.recycle(); dragGhostBmp = null
        if (::queueList.isInitialized) queueList.requestDisallowInterceptTouchEvent(false)
    }

    private fun stopEffects() {
        clearQueueDrag()
        pendingQueuePreDraw?.let {
            if (::queueList.isInitialized && queueList.viewTreeObserver.isAlive) queueList.viewTreeObserver.removeOnPreDrawListener(it)
        }
        pendingQueuePreDraw = null
        if (::playPauseBtn.isInitialized) syncBreathing(playPauseBtn, false)
        uiHandler.removeCallbacks(sleepTick)
    }

    fun dismissImmediate() {
        dismissing = false
        if (::rootView.isInitialized) rootView.animate().cancel()
        stopEffects()
        if (isShowing) {
            window?.setWindowAnimations(0)
            super.dismiss()
        }
    }

    override fun dismiss() {
        if (!isShowing || dismissing) return
        stopEffects()
        if (!::rootView.isInitialized) { super.dismiss(); return }
        dismissing = true
        animateSheet(false) { dismissing = false; if (isShowing) super.dismiss() }
    }

    fun refreshTheme() {
        lastPlayBtnKey = ""
        applyTheme()
        refresh()
    }

    fun onConfigChanged(themeChanged: Boolean) {
        val key = ctx.resources.configuration.let { (it.screenWidthDp shl 16) or it.screenHeightDp }
        if (key == layoutKey) { if (themeChanged) refreshTheme() else refresh(); return }
        layoutKey = key
        draggingSeek = false; clearQueueDrag()
        if (::playPauseBtn.isInitialized) syncBreathing(playPauseBtn, false)
        lastMetaSig = ""; lastPlayBtnKey = ""; lastScrolledLyricIdx = -1; renderSigs.clear()
        rootView.animate().cancel()
        setContentView(buildRootView())
        switchPanel(activePanel, animate = false)
    }

    private fun buildRootView(): View {
        rootView = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            setPadding(dp(if (isWideLayout) 14 else 18), dp(if (isShortLandscape) 10 else 16), dp(if (isWideLayout) 14 else 18), dp(if (isShortLandscape) 12 else 20))
        }

        // 顶栏：三栏锁死「封面 | 歌词 | 队列」、两栏「歌词 | 队列」、单栏「封面 | 歌词 | 队列」
        val topBar = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(if (isShortLandscape) 6 else 12))
        }
        segWrap = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        tabNowBtn = segButton(tr("封面", "Cover")) {
            if (isThreeColLayout) playPauseBtn.requestFocus() else switchPanel(0)
        }
        tabLyricBtn = segButton(tr("歌词", "Lyrics")) {
            if (isThreeColLayout) scrollToActiveLyric(force = true, instant = false) else switchPanel(2)
        }
        tabQueueBtn = segButton(tr("队列 (0)", "Queue (0)")) {
            if (isThreeColLayout) focusQueueRow() else switchPanel(1)
        }
        segWrap.addView(tabNowBtn)
        segWrap.addView(tabLyricBtn)
        segWrap.addView(tabQueueBtn)
        tabNowBtn.visibility = if (hasSplitLyrics && !isThreeColLayout) View.GONE else View.VISIBLE
        closeBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("返回", "Back")
            isFocusable = true
            setOnClickListener { dismiss() }
        }
        topBar.addView(closeBtn, LinearLayout.LayoutParams(dp(40), dp(40)))
        topBar.addView(FrameLayout(ctx).apply {
            addView(segWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(6); rightMargin = dp(6) })
        queueMoreBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("队列操作", "Queue actions")
            isFocusable = true
            visibility = View.INVISIBLE
            setOnClickListener { openQueueMenu(it) }
        }
        topBar.addView(queueMoreBtn, LinearLayout.LayoutParams(dp(40), dp(40)))
        var dragY0 = 0f
        topBar.setOnTouchListener { _, ev ->
            when (ev.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> { dragY0 = ev.rawY; rootView.animate().cancel(); true }
                android.view.MotionEvent.ACTION_MOVE -> {
                    val dy = (ev.rawY - dragY0 - dp(6)).coerceAtLeast(0f)
                    if (dy > 0f || rootView.translationY > 0f) rootView.translationY = dy
                    true
                }
                android.view.MotionEvent.ACTION_UP, android.view.MotionEvent.ACTION_CANCEL -> {
                    val dy = rootView.translationY
                    if (ev.actionMasked == android.view.MotionEvent.ACTION_UP && dy > dp(56)) dismiss()
                    else if (dy > 0f) rootView.animate().translationY(0f).setDuration(140L).start()
                    true
                }
                else -> false
            }
        }
        rootView.addView(topBar)

        // 中间切换容器（宽屏 2/3 栏内嵌队列，窄屏 1 栏在 bodyFrame 切换）
        bodyFrame = FrameLayout(ctx)
        queuePanel = buildQueuePanel()
        nowPlayingPanel = buildNowPlayingPanel()
        bodyFrame.addView(nowPlayingPanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        if (!hasSplitLyrics) {
            bodyFrame.addView(queuePanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        dlBar = buildDownloadBar()
        bodyFrame.addView(dlBar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = dp(6) })
        rootView.addView(bodyFrame, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        return rootView
    }

    private fun buildLyricContainer(): LinearLayout {
        lyricContainer = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            visibility = if (isLyricsVisible) View.VISIBLE else View.GONE
            setPadding(dp(8), dp(4), dp(8), dp(4))
            if (!hasSplitLyrics) setOnClickListener { switchPanel(0) }
        }
        lyricList = ListView(ctx).apply {
            divider = null
            isVerticalScrollBarEnabled = false
            clipToPadding = false
            setPadding(0, dp(28), 0, dp(48))
            isVerticalFadingEdgeEnabled = true
            setFadingEdgeLength(dp(12))
            adapter = lyricAdapter
            setOnItemClickListener { _, _, pos, _ -> lyricUserScrollUntilMs = 0L; engine.lyrics.getOrNull(pos)?.let { engine.seekTo(it.timeMs.toInt()) } }
            setOnKeyListener { _, code, ev -> if (ev.action == KeyEvent.ACTION_DOWN && (code == KeyEvent.KEYCODE_DPAD_UP || code == KeyEvent.KEYCODE_DPAD_DOWN)) lyricUserScrollUntilMs = System.currentTimeMillis() + 4500L; false }
            if (!hasSplitLyrics) {
                var downX = 0f; var downY = 0f
                setOnTouchListener { _, ev ->
                    when (ev.action) {
                        android.view.MotionEvent.ACTION_DOWN -> { downX = ev.x; downY = ev.y }
                        android.view.MotionEvent.ACTION_UP -> {
                            if (kotlin.math.abs(ev.x - downX) < dp(10) && kotlin.math.abs(ev.y - downY) < dp(10) &&
                                pointToPosition(ev.x.toInt(), ev.y.toInt()) == android.widget.AdapterView.INVALID_POSITION
                            ) switchPanel(0)
                        }
                    }
                    false
                }
            }
            setOnScrollListener(object : AbsListView.OnScrollListener {
                override fun onScrollStateChanged(view: AbsListView?, scrollState: Int) {
                    if (scrollState == AbsListView.OnScrollListener.SCROLL_STATE_TOUCH_SCROLL ||
                        scrollState == AbsListView.OnScrollListener.SCROLL_STATE_FLING
                    ) {
                        lyricUserScrollUntilMs = System.currentTimeMillis() + 4500L
                    }
                }
                override fun onScroll(view: AbsListView?, firstVisibleItem: Int, visibleItemCount: Int, totalItemCount: Int) {}
            })
        }
        lyricEmptyBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            visibility = View.GONE
            setPadding(dp(20), dp(20), dp(20), dp(20))
            if (!hasSplitLyrics) setOnClickListener { switchPanel(0) }
        }
        lyricEmptyTitle = TextView(ctx).apply {
            textSize = 16f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
        }
        lyricEmptySub = TextView(ctx).apply {
            textSize = 13f
            gravity = Gravity.CENTER
        }
        lyricEmptyBox.addView(lyricEmptyTitle)
        lyricEmptyBox.addView(lyricEmptySub, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(6) })
        lyricContainer.addView(lyricList, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        lyricContainer.addView(lyricEmptyBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        return lyricContainer
    }

    private fun buildControlsBlock(target: LinearLayout) {
        // 居中标题 + 副标题 + 元数据标签（对齐全端封面页规范）
        val infoCol = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }
        titleTv = TextView(ctx).apply {
            textSize = 19f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER_HORIZONTAL
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        subtitleTv = TextView(ctx).apply {
            textSize = 13f
            gravity = Gravity.CENTER_HORIZONTAL
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        metaTagsRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(6), 0, 0)
        }
        infoCol.addView(titleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        infoCol.addView(subtitleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
        infoCol.addView(metaTagsRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        target.addView(infoCol, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        })

        // 进度条与时间
        seekBar = SeekBar(ctx).apply {
            max = 1000
            contentDescription = tr("播放进度", "Playback progress")
            setOnKeyListener { _, keyCode, ev ->
                if (ev.action == KeyEvent.ACTION_DOWN && (keyCode == KeyEvent.KEYCODE_DPAD_LEFT || keyCode == KeyEvent.KEYCODE_DPAD_RIGHT)) {
                    if (engine.durationMs > 0 && engine.currentTrack?.isLive != true) {
                        val step = if (engine.currentTrack?.kind == "podcast") 15_000 else 5_000
                        engine.seekRelative(if (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT) step else -step)
                        return@setOnKeyListener true
                    }
                }
                false
            }
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun sendAccessibilityEvent(host: View, eventType: Int) {
                    if (draggingSeek || (eventType != android.view.accessibility.AccessibilityEvent.TYPE_VIEW_SELECTED && eventType != android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)) {
                        super.sendAccessibilityEvent(host, eventType)
                    }
                }
            }
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, progress: Int, fromUser: Boolean) {
                    if (fromUser && engine.durationMs > 0) {
                        elapsedTv.setTextIf(formatMs(progress))
                        if (!draggingSeek) engine.seekTo(progress)
                    }
                }
                override fun onStartTrackingTouch(sb: SeekBar?) { draggingSeek = true }
                override fun onStopTrackingTouch(sb: SeekBar?) {
                    draggingSeek = false
                    sb?.let { engine.seekTo(it.progress) }
                }
            })
        }
        liveBadgeRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            visibility = View.GONE
            setPadding(dp(4), dp(4), dp(4), dp(8))
        }
        liveBadgeIcon = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER }
        liveBadgeTv = TextView(ctx).apply {
            text = tr("LIVE 实时直播", "LIVE")
            textSize = 12f
            setTypeface(null, Typeface.BOLD)
        }
        liveBadgeRow.addView(liveBadgeIcon, LinearLayout.LayoutParams(dp(15), dp(15)).apply { rightMargin = dp(6) })
        liveBadgeRow.addView(liveBadgeTv)
        target.addView(liveBadgeRow)

        target.addView(seekBar)

        timeRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(4), 0, dp(4), dp(6))
        }
        elapsedTv = TextView(ctx).apply { textSize = 11.5f; importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
        durationTv = TextView(ctx).apply { textSize = 11.5f; gravity = Gravity.END }
        timeRow.addView(elapsedTv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        timeRow.addView(durationTv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        target.addView(timeRow)

        // 3 键全矢量主播控（对齐 Web .np-controls：24dp 上下首 + 52dp 圆形主播放键）
        val ctrlRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, dp(2), 0, dp(10))
        }
        prevBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("上一首", "Previous")
            isFocusable = true
            setOnClickListener { engine.previous() }
        }
        playPauseBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("播放或暂停", "Play or pause")
            isFocusable = true
            setOnClickListener { engine.togglePlayPause() }
        }
        nextBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("下一首", "Next")
            isFocusable = true
            setOnClickListener { engine.next(userInitiated = true) }
        }
        ctrlRow.addView(prevBtn, LinearLayout.LayoutParams(dp(46), dp(46)).apply { rightMargin = dp(24) })
        ctrlRow.addView(playPauseBtn, LinearLayout.LayoutParams(dp(52), dp(52)))
        ctrlRow.addView(nextBtn, LinearLayout.LayoutParams(dp(46), dp(46)).apply { leftMargin = dp(24) })
        target.addView(ctrlRow)

        // 两行工具卡（对齐全端封面操作区：核心动作行 + 扩展控制行）
        val deckRow1 = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        val (favBox, favIcon, favLbl) = createToolTile(tr("收藏", "Fav")) {
            engine.currentTrack?.let { onToggleFavorite(it); refresh() }
        }
        tileFav = favBox; tileFavIcon = favIcon; tileFavLabel = favLbl

        val (plBox, plIcon, plLbl) = createToolTile(tr("歌单", "Playlist")) {
            val cur = engine.currentTrack
            if (cur != null) onAddToPlaylist(cur) else onToast(tr("当前未在播放", "Nothing playing"))
        }
        tilePlaylist = plBox; tilePlaylistIcon = plIcon; tilePlaylistLabel = plLbl

        val (dlBox, dlIcon, dlLbl) = createToolTile(tr("下载", "Download")) {
            engine.currentTrack?.takeIf { it.isDownloadable }?.let { onDownload?.invoke(it) }
        }
        tileDownload = dlBox; tileDownloadIcon = dlIcon; tileDownloadLabel = dlLbl

        val (delBox, delIcon, delLbl) = createToolTile(tr("删除", "Delete")) {
            engine.currentTrack?.takeIf { it.kind == "library" && it.localFile.isNotEmpty() }?.let { onDeleteLocal?.invoke(it) }
        }
        tileDelete = delBox; tileDeleteIcon = delIcon; tileDeleteLabel = delLbl
        tileDelete.visibility = View.GONE

        val (infoBox, infoIcon, infoLbl) = createToolTile(tr("详情", "Info")) {
            engine.currentTrack?.let { onShowTrackInfo?.invoke(it) }
        }
        tileInfo = infoBox; tileInfoIcon = infoIcon; tileInfoLabel = infoLbl

        deckRow1.addView(tileFav, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        deckRow1.addView(tilePlaylist, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        deckRow1.addView(tileDownload, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        deckRow1.addView(tileDelete, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        deckRow1.addView(tileInfo, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        target.addView(deckRow1)

        val deckRow2 = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        val (mBox, mIcon, mLbl) = createToolTile(PlayMode.LIST.label) {
            engine.cyclePlayMode()
            refresh()
        }
        tileMode = mBox; tileModeIcon = mIcon; tileModeLabel = mLbl

        val (sBox, sIcon, sLbl) = createToolTile("1.0x") {
            engine.cycleSpeed()
            refresh()
        }
        tileSpeed = sBox; tileSpeedIcon = sIcon; tileSpeedLabel = sLbl

        val (slBox, slIcon, slLbl) = createToolTile(tr("定时", "Sleep")) {
            engine.cycleSleepTimer()
            refresh()
        }
        tileSleep = slBox; tileSleepIcon = slIcon; tileSleepLabel = slLbl

        deckRow2.addView(tileMode, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        deckRow2.addView(tileSpeed, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        deckRow2.addView(tileSleep, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(8) })
        target.addView(deckRow2, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(8)
        })
    }

    private fun buildCoverLyricsStage(coverSide: Int): FrameLayout = FrameLayout(ctx).apply {
        coverBox = FrameLayout(ctx).apply {
            clipToOutline = true
            isFocusable = true
            setOnClickListener { switchPanel(2) }
        }
        coverImg = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER_CROP }
        coverBox.addView(coverImg, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(coverBox, FrameLayout.LayoutParams(coverSide, coverSide, Gravity.CENTER))
        addView(buildLyricContainer(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    private fun buildNowPlayingPanel(): LinearLayout {
        val dm = ctx.resources.displayMetrics
        if (isWideLayout) {
            val split = LinearLayout(ctx).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val leftCol = LinearLayout(ctx).apply {
                orientation = LinearLayout.VERTICAL
                gravity = if (isShortLandscape) Gravity.CENTER_VERTICAL else Gravity.NO_GRAVITY
            }
            if (!isShortLandscape) {
                val coverWrap = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER }
                coverBox = FrameLayout(ctx).apply {
                    clipToOutline = true
                    if (hasSplitLyrics && !isThreeColLayout) {
                        isFocusable = true
                        setOnClickListener { switchPanel(if (activePanel == 1) 2 else 1) }
                    }
                }
                coverImg = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER_CROP }
                coverBox.addView(coverImg, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                val wideCover = minOf(dp(if (isThreeColLayout) 248 else 264), (dm.heightPixels - dp(390)).coerceAtLeast(dp(88)))
                coverWrap.addView(coverBox, LinearLayout.LayoutParams(wideCover, wideCover))
                leftCol.addView(coverWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })
            }
            buildControlsBlock(leftCol)
            val leftScroll = ScrollView(ctx).apply {
                isFillViewport = true
                isVerticalScrollBarEnabled = false
                isVerticalFadingEdgeEnabled = true
                setFadingEdgeLength(dp(12))
                addView(leftCol, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            }
            val leftW = dp(if (isThreeColLayout) 316 else 340)
            split.addView(leftScroll, LinearLayout.LayoutParams(leftW, ViewGroup.LayoutParams.MATCH_PARENT).apply { rightMargin = dp(if (isThreeColLayout) 20 else 24) })
            when {
                isThreeColLayout -> {
                    split.addView(buildLyricContainer(), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply { rightMargin = dp(20) })
                    queuePanel.visibility = View.VISIBLE
                    split.addView(queuePanel, LinearLayout.LayoutParams(dp(316), ViewGroup.LayoutParams.MATCH_PARENT))
                }
                hasSplitLyrics -> {
                    val rightPane = FrameLayout(ctx).apply {
                        addView(buildLyricContainer(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                        addView(queuePanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                    }
                    split.addView(rightPane, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
                }
                else -> {
                    val side = minOf(dp(264), (dm.heightPixels - dp(96)).coerceAtLeast(dp(88)), (dm.widthPixels - dp(420)).coerceAtLeast(dp(88)))
                    split.addView(buildCoverLyricsStage(side), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
                }
            }
            return split
        }

        // 窄屏上半区：封面与同步歌词原地切换，下方播控区常驻不动
        val panel = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        val coverSide = minOf(dp(280), (dm.widthPixels * 0.76f).toInt(), (dm.heightPixels - dp(380)).coerceAtLeast(dp(88)))
        panel.addView(buildCoverLyricsStage(coverSide), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })
        buildControlsBlock(panel)
        return panel
    }

    private fun buildQueuePanel(): LinearLayout {
        val panel = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }


        queueCard = FrameLayout(ctx)
        queueList = object : ListView(ctx) {
            override fun onRequestFocusInDescendants(direction: Int, previouslyFocusedRect: android.graphics.Rect?): Boolean {
                val curVis = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
                val target = (if (curVis in firstVisiblePosition..lastVisiblePosition) curVis else firstVisiblePosition)
                    .coerceIn(0, (cachedVisibleQueueIndices.lastIndex).coerceAtLeast(0))
                val mainArea = (getChildAt(target - firstVisiblePosition) as? ViewGroup)?.getChildAt(0)
                if (mainArea != null && mainArea.isFocusable && mainArea.requestFocus()) return true
                return super.onRequestFocusInDescendants(direction, previouslyFocusedRect)
            }
        }.apply {
            divider = null
            dividerHeight = dp(4)
            itemsCanFocus = true
            setPadding(0, dp(2), 0, dp(2))
            clipToPadding = false
            isVerticalFadingEdgeEnabled = true
            setFadingEdgeLength(dp(12))
            adapter = queueAdapter
            setOnItemClickListener { _, _, pos, _ ->
                val realIdx = cachedVisibleQueueIndices.getOrNull(pos) ?: return@setOnItemClickListener
                if (realIdx == engine.currentIndex) {
                    if (engine.isPlaying || engine.isBuffering) switchPanel(0)
                    else engine.resume()
                } else {
                    engine.playIndex(realIdx)
                }
            }
            setOnItemLongClickListener { _, v, pos, _ -> val realIdx = cachedVisibleQueueIndices.getOrNull(pos) ?: pos; onQueueItemLongClick?.invoke(v, realIdx) ?: (onRemoveFromQueue ?: engine::removeFromQueue)(realIdx); true }
        }
        queueEmptyTv = TextView(ctx).apply {
            text = tr("播放队列为空，点击任意曲目即可加入", "Queue is empty — tap any track to play")
            textSize = 14.5f
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        queueDropLine = View(ctx).apply { visibility = View.GONE }
        queueDragGhost = ImageView(ctx).apply { visibility = View.GONE; clipToOutline = true; elevation = dp(10).toFloat(); alpha = 0.94f; scaleX = 1.01f; scaleY = 1.01f }
        queueCard.addView(queueList, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        queueCard.addView(queueDropLine, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, (2.5f * ctx.resources.displayMetrics.density).toInt().coerceAtLeast(2), Gravity.TOP).apply { leftMargin = dp(12); rightMargin = dp(12) })
        queueCard.addView(queueDragGhost, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.START))
        queueCard.addView(queueEmptyTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        panel.addView(queueCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        return panel
    }

    private class QueueRowHolder(
        val cover: ImageView,
        val t1: TextView,
        val t2: TextView,
        val vipTv: TextView,
        val dragIv: ImageView,
        val moreBtn: ImageView,
        var rowBg: Int = Int.MIN_VALUE,
        var coverBg: Int = Int.MIN_VALUE,
        var vipBg: Int = Int.MIN_VALUE,
        var dragColor: Int = Int.MIN_VALUE,
        var moreColor: Int = Int.MIN_VALUE
    )

    private fun createQueueRow(): LinearLayout {
        val row = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            setPadding(dp(8), dp(8), dp(6), dp(8))
        }
        val cover = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            clipToOutline = true
        }
        val t1 = TextView(ctx).apply { textSize = 14.5f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val t2 = TextView(ctx).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val info = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            addView(t1)
            addView(t2)
        }
        val vipTv = TextView(ctx).apply {
            textSize = 10f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(6), dp(2), dp(6), dp(2))
            visibility = View.GONE
        }
        val mainArea = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isFocusable = true
            setPadding(dp(2), dp(2), dp(4), dp(2))
            addView(cover, LinearLayout.LayoutParams(dp(44), dp(44)).apply { rightMargin = dp(11) })
            addView(info, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(vipTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        }
        row.addView(mainArea, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(2) })

        val dragIv = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            isFocusable = false
            alpha = 0.72f
            contentDescription = tr("拖动排序", "Drag to reorder")
        }
        row.addView(dragIv, LinearLayout.LayoutParams(dp(22), dp(36)).apply { rightMargin = dp(2) })

        val moreBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            isFocusable = true
            alpha = 0.78f
            contentDescription = tr("更多操作", "More")
        }
        row.addView(moreBtn, LinearLayout.LayoutParams(dp(36), dp(36)))
        row.tag = QueueRowHolder(cover, t1, t2, vipTv, dragIv, moreBtn)
        return row
    }

    private fun bindQueueRow(row: LinearLayout, position: Int, item: TrackItem) {
        val h = row.tag as QueueRowHolder
        val active = position == engine.currentIndex
        val wantRowBg = when {
            position == dragQueueIdx -> th.cardHover
            active -> th.accentSoft
            else -> th.card
        }
        if (h.rowBg != wantRowBg) { h.rowBg = wantRowBg; row.background = roundRect(wantRowBg, dp(14)) }
        row.alpha = if (position == dragQueueIdx) 0.28f else 1f

        val mainArea = row.getChildAt(0)
        val canDrag = !ctx.isTelevision() && cachedVisibleQueueIndices.size > 1
        h.dragIv.visibility = if (canDrag) View.VISIBLE else View.GONE
        if (h.dragColor != th.text3) {
            h.dragColor = th.text3
            h.dragIv.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.DRAG_HANDLE, th.text3, dp(15)))
            mainArea.background = focusRingBg(Color.TRANSPARENT, dp(10), th.accent)
        }
        mainArea.setOnClickListener {
            if (position == engine.currentIndex) {
                if (engine.isPlaying || engine.isBuffering) {
                    if (!isThreeColLayout) switchPanel(0)
                } else engine.resume()
            } else engine.playIndex(position)
        }
        h.dragIv.setOnTouchListener { v, ev ->
            when (ev.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> {
                    clearQueueDrag()
                    dragQueueIdx = position
                    dragOverIdx = position
                    queueList.getLocationOnScreen(queueListLoc)
                    dragGrabOffsetY = (ev.rawY - queueListLoc[1]) - row.top
                    if (row.width > 0 && row.height > 0) {
                        val bmp = android.graphics.Bitmap.createBitmap(row.width, row.height, android.graphics.Bitmap.Config.ARGB_8888)
                        row.draw(android.graphics.Canvas(bmp))
                        dragGhostBmp = bmp
                        queueDragGhost.setImageBitmap(bmp)
                        queueDragGhost.background = cardBorderBg(th.card, th.lineStrong, dp(14))
                        queueDragGhost.layoutParams = FrameLayout.LayoutParams(row.width, row.height, Gravity.TOP or Gravity.START).apply { leftMargin = row.left }
                        queueDragGhost.translationY = row.top.toFloat()
                        queueDragGhost.visibility = View.VISIBLE
                    }
                    queueList.requestDisallowInterceptTouchEvent(true)
                    h.rowBg = th.cardHover
                    row.background = roundRect(th.cardHover, dp(14))
                    row.alpha = 0.28f
                    v.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
                    true
                }
                android.view.MotionEvent.ACTION_MOVE -> {
                    if (dragQueueIdx < 0) return@setOnTouchListener false
                    queueList.getLocationOnScreen(queueListLoc)
                    val rawY = ev.rawY - queueListLoc[1]
                    val y = rawY.toInt()
                    if (queueDragGhost.visibility == View.VISIBLE) {
                        val ghostH = queueDragGhost.height.takeIf { it > 0 } ?: row.height
                        queueDragGhost.translationY = (rawY - dragGrabOffsetY).coerceIn(0f, (queueCard.height - ghostH).coerceAtLeast(0).toFloat())
                    }
                    if (y < dp(36)) queueList.scrollListBy(-dp(8))
                    else if (y > queueList.height - dp(36)) queueList.scrollListBy(dp(8))
                    var visTarget = queueList.pointToPosition(queueList.width / 2, y.coerceIn(0, (queueList.height - 1).coerceAtLeast(0)))
                    if (visTarget == android.widget.AdapterView.INVALID_POSITION && cachedVisibleQueueIndices.isNotEmpty() && queueList.childCount > 0) {
                        val lastChild = queueList.getChildAt(queueList.childCount - 1)
                        if (y >= lastChild.bottom) visTarget = cachedVisibleQueueIndices.lastIndex
                    }
                    if (visTarget in cachedVisibleQueueIndices.indices) {
                        val realTarget = cachedVisibleQueueIndices[visTarget]
                        dragOverIdx = realTarget
                        val child = queueList.getChildAt(visTarget - queueList.firstVisiblePosition)
                        if (realTarget == dragQueueIdx || child == null) {
                            queueDropLine.visibility = View.GONE
                        } else {
                            val lineY = if (realTarget > dragQueueIdx) child.bottom else child.top
                            queueDropLine.translationY = lineY.toFloat().coerceIn(0f, (queueList.height - dp(3)).coerceAtLeast(0).toFloat())
                            queueDropLine.visibility = View.VISIBLE
                        }
                    }
                    true
                }
                android.view.MotionEvent.ACTION_UP, android.view.MotionEvent.ACTION_CANCEL -> {
                    val from = dragQueueIdx
                    val to = if (ev.actionMasked == android.view.MotionEvent.ACTION_UP) dragOverIdx else -1
                    clearQueueDrag()
                    if (from in engine.queue.indices && to in engine.queue.indices && from != to) {
                        engine.moveQueueItem(from, to)
                    }
                    queueAdapter.notifyDataSetChanged()
                    true
                }
                else -> false
            }
        }

        if (h.coverBg != th.cardHover) { h.coverBg = th.cardHover; h.cover.background = roundRect(th.cardHover, dp(10)) }
        val fbKind = when (item.kind) { "podcast" -> MuzikoIcons.Kind.PODCAST; "radio" -> MuzikoIcons.Kind.RADIO; else -> MuzikoIcons.Kind.LIBRARY }
        ImageLoader.loadWithFallback(item.pic, h.cover, { MuzikoIcons.drawable(fbKind, th.text3, dp(18)) })

        h.t1.text = item.title
        h.t1.setTextColor(if (active) th.accent else th.text)
        h.t1.typeface = if (active) MUZIKO_MEDIUM_TYPEFACE else Typeface.DEFAULT
        h.t2.text = if (item.kind == "podcast") listOfNotNull(item.artist.ifEmpty { null }, item.duration.ifEmpty { null }, if (cachedPlayedKeys.contains(item.key)) tr("已听", "Played") else null).joinToString(" · ") else item.artist.ifEmpty { if (item.kind == "radio") tr("网络电台", "Radio") else tr("曲库", "Lib") }
        h.t2.setTextColor(th.text2)

        if (item.vipTag.isNotEmpty()) {
            val unlocked = isVipUnlocked(item)
            h.vipTv.visibility = View.VISIBLE
            h.vipTv.text = item.vipTag
            val vipBg = if (unlocked) Color.argb(40, 245, 158, 11) else th.line
            h.vipTv.setTextColor(if (unlocked) Color.parseColor(if (th.isDark) "#FBBF24" else "#B45309") else th.text3)
            if (h.vipBg != vipBg) { h.vipBg = vipBg; h.vipTv.background = roundRect(vipBg, dp(6)) }
        } else {
            h.vipTv.visibility = View.GONE
        }

        if (h.moreColor != th.text3) {
            h.moreColor = th.text3
            h.moreBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MORE, th.text3, dp(16)))
            h.moreBtn.background = focusRingBg(Color.TRANSPARENT, dp(18), th.accent)
        }
        h.moreBtn.setOnClickListener {
            onQueueItemLongClick?.invoke(it, position) ?: (onRemoveFromQueue ?: engine::removeFromQueue)(position)
        }
    }

    private fun focusQueueChildBeforeDraw(targetPos: Int, childIdx: Int, retries: Int = 2) {
        val vto = queueList.viewTreeObserver
        if (!vto.isAlive) return
        pendingQueuePreDraw?.let { vto.removeOnPreDrawListener(it) }
        var left = retries.coerceAtLeast(1)
        val listener = object : android.view.ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                val target = if (targetPos in cachedVisibleQueueIndices.indices) {
                    (queueList.getChildAt(targetPos - queueList.firstVisiblePosition) as? ViewGroup)?.getChildAt(childIdx)
                } else tabQueueBtn
                if (target == null && --left > 0) return true
                if (queueList.viewTreeObserver.isAlive) queueList.viewTreeObserver.removeOnPreDrawListener(this)
                if (pendingQueuePreDraw === this) pendingQueuePreDraw = null
                if (target != null && target.isAttachedToWindow && !target.hasFocus()) { target.requestFocus(); return false }
                return true
            }
        }
        pendingQueuePreDraw = listener
        vto.addOnPreDrawListener(listener)
    }

    private fun updateLyricsVisibility() {
        val lyricsVisible = isLyricsVisible
        if (!hasSplitLyrics) {
            coverBox.visibility = if (activePanel == 2) View.GONE else View.VISIBLE
            lyricContainer.visibility = if (activePanel == 2) View.VISIBLE else View.GONE
        } else {
            coverBox.visibility = View.VISIBLE
            lyricContainer.visibility = if (lyricsVisible) View.VISIBLE else View.GONE
        }
        if (lyricsVisible) {
            val empty = engine.lyrics.isEmpty()
            lyricList.visibility = if (empty) View.GONE else View.VISIBLE
            lyricEmptyBox.visibility = if (empty) View.VISIBLE else View.GONE
            if (empty) {
                val cur = engine.currentTrack
                when {
                    cur == null -> {
                        lyricEmptyTitle.text = tr("未在播放", "Not Playing")
                        lyricEmptySub.text = tr("从曲库、发现、播客或电台挑选内容开始聆听", "Pick a track, podcast, or radio station to start")
                    }
                    cur.kind == "radio" -> {
                        lyricEmptyTitle.text = tr("网络电台直播中", "Live Radio Stream")
                        lyricEmptySub.text = if (cur.category.isNotEmpty()) tr("${cur.category} · 实时音频流，无需歌词同步", "${cur.category} · Live audio stream") else tr("实时音频流，无需歌词同步", "Live audio stream")
                    }
                    cur.kind == "podcast" -> {
                        lyricEmptyTitle.text = tr("播客收听中", "Listening to Podcast")
                        lyricEmptySub.text = tr("自动记录收听进度，下次打开可断点续播", "Progress is saved automatically for resuming")
                    }
                    cur.album.isNotEmpty() -> {
                        lyricEmptyTitle.text = tr("暂无同步歌词", "No Synced Lyrics")
                        lyricEmptySub.text = tr("专辑：${cur.album}", "Album: ${cur.album}")
                    }
                    else -> {
                        lyricEmptyTitle.text = tr("暂无同步歌词", "No Synced Lyrics")
                        lyricEmptySub.text = tr("纯音乐或当前曲目暂未收录歌词", "Instrumental or no lyrics available")
                    }
                }
            }
        }
    }

    private fun scrollToActiveLyric(force: Boolean = false, instant: Boolean = false) {
        if (!isLyricsVisible || engine.lyrics.isEmpty()) return
        val idx = engine.activeLyricIndex()
        if (idx < 0) return
        if (!force && idx == lastScrolledLyricIdx) return
        if (!force && System.currentTimeMillis() < lyricUserScrollUntilMs) return
        lastScrolledLyricIdx = idx
        lyricList.post {
            val offset = (lyricList.height / 2 - dp(24)).coerceAtLeast(0)
            if (instant) lyricList.setSelectionFromTop(idx, offset)
            else lyricList.smoothScrollToPositionFromTop(idx, offset, 260)
        }
    }

    private fun focusQueueRow(visPos: Int = cachedVisibleQueueIndices.indexOf(engine.currentIndex).coerceAtLeast(0)) {
        if (cachedVisibleQueueIndices.isEmpty()) { tabQueueBtn.requestFocus(); return }
        val target = visPos.coerceIn(0, cachedVisibleQueueIndices.lastIndex)
        val first = queueList.firstVisiblePosition
        val last = queueList.lastVisiblePosition
        val row = if (last >= first && target in first..last) queueList.getChildAt(target - first) as? ViewGroup else null
        val fullyVisible = row != null && queueList.height > 0 &&
            row.top >= queueList.paddingTop && row.bottom <= queueList.height - queueList.paddingBottom
        val child = if (fullyVisible) row?.getChildAt(0) else null
        if (child != null && child.isAttachedToWindow) child.requestFocus()
        else {
            if (!fullyVisible) queueList.setSelection(target)
            focusQueueChildBeforeDraw(target, 0)
        }
    }

    private fun focusActivePanel() {
        if (!isThreeColLayout && activePanel == 1) focusQueueRow() else playPauseBtn.requestFocus()
    }

    private fun switchPanel(idx: Int, animate: Boolean = true) {
        clearQueueDrag()
        val clamped = when {
            isThreeColLayout -> 0
            hasSplitLyrics -> if (idx == 1) 1 else 2
            else -> when (idx) { 1 -> 1; 2 -> 2; else -> 0 }
        }
        val changed = clamped != activePanel
        if (!changed && clamped == 1 && !isThreeColLayout) {
            val visPos = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
            val curVis = visPos in queueList.firstVisiblePosition..queueList.lastVisiblePosition
            if (visPos >= 0 && !curVis) {
                if (!rootView.isInTouchMode || ctx.isTelevision()) focusQueueRow(visPos)
                else queueList.smoothScrollToPosition(visPos)
            } else if (queueList.firstVisiblePosition > 0 || (queueList.childCount > 0 && queueList.getChildAt(0).top < queueList.paddingTop - dp(4))) {
                queueList.smoothScrollToPosition(0)
            }
            return
        }
        val focusInHidden = (!hasSplitLyrics && clamped != 1 && queuePanel.hasFocus()) || (!hasSplitLyrics && clamped == 1 && nowPlayingPanel.hasFocus())
        activePanel = clamped
        if (animate && changed && ::bodyFrame.isInitialized && !isThreeColLayout) {
            TransitionManager.beginDelayedTransition(bodyFrame, Fade().apply {
                duration = 160L
                addTarget(nowPlayingPanel)
                addTarget(queuePanel)
                addTarget(lyricContainer)
                if (::coverBox.isInitialized) addTarget(coverBox)
            })
        }
        when {
            isThreeColLayout -> {
                nowPlayingPanel.visibility = View.VISIBLE
                lyricContainer.visibility = View.VISIBLE
                queuePanel.visibility = View.VISIBLE
            }
            hasSplitLyrics -> {
                nowPlayingPanel.visibility = View.VISIBLE
                lyricContainer.visibility = if (clamped != 1) View.VISIBLE else View.GONE
                queuePanel.visibility = if (clamped == 1) View.VISIBLE else View.GONE
            }
            else -> {
                nowPlayingPanel.visibility = if (clamped != 1) View.VISIBLE else View.GONE
                queuePanel.visibility = if (clamped == 1) View.VISIBLE else View.GONE
            }
        }
        if (isLyricsVisible) lastScrolledLyricIdx = engine.activeLyricIndex()
        applyTheme()
        refresh()
        if (focusInHidden) focusActivePanel()
        if (isLyricsVisible) {
            scrollToActiveLyric(force = true, instant = true)
        }
    }

    private fun applyTheme() {
        val t = th
        window?.applySystemBars(t.card, t.bg, t.isDark)
        rootView.background = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(t.card, t.bg)
        )
        segWrap.background = roundRect(t.line, dp(20))
        styleSegBtn(tabNowBtn, !hasSplitLyrics && activePanel == 0, t, locked = isThreeColLayout)
        styleSegBtn(tabLyricBtn, (hasSplitLyrics && activePanel != 1) || (!hasSplitLyrics && activePanel == 2), t, locked = isThreeColLayout)
        styleSegBtn(tabQueueBtn, activePanel == 1, t, locked = isThreeColLayout)

        closeBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BACK, t.text2, dp(18)))
        closeBtn.background = focusRingBg(t.subtleCircleColor(), dp(20), t.accent)
        queueMoreBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MENU, t.text2, dp(18)))
        queueMoreBtn.background = focusRingBg(t.subtleCircleColor(), dp(20), t.accent)

        coverBox.background = ctx.focusableBorderBg(t.cardHover, t.line, dp(22), t.accent)
        coverBox.foreground = if (!isThreeColLayout) focusRingBg(Color.TRANSPARENT, dp(22), t.accent) else null
        lyricEmptyTitle.setTextColor(t.text2)
        lyricEmptySub.setTextColor(t.text3)

        titleTv.setTextColor(t.text)
        subtitleTv.setTextColor(t.text2)
        liveBadgeIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.RADIO, t.accent, dp(14)))
        liveBadgeTv.setTextColor(t.accent)

        seekBar.background = focusRingBg(Color.TRANSPARENT, dp(10), t.accent)
        seekBar.progressTintList = android.content.res.ColorStateList.valueOf(t.accent)
        seekBar.thumbTintList = android.content.res.ColorStateList.valueOf(t.accent)
        seekBar.progressBackgroundTintList = android.content.res.ColorStateList.valueOf(t.lineStrong)
        elapsedTv.setTextColor(t.text3)
        durationTv.setTextColor(t.text3)

        prevBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PREV, t.text2, dp(22)))
        prevBtn.background = focusRingBg(Color.TRANSPARENT, dp(24), t.accent)
        playPauseBtn.background = focusRingBg(t.accent, dp(26), t.text)
        nextBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.NEXT, t.text2, dp(22)))
        nextBtn.background = focusRingBg(Color.TRANSPARENT, dp(24), t.accent)


        queueList.selector = ctx.focusableBg(Color.TRANSPARENT, dp(12), t.accent)
        lyricList.selector = ctx.focusableBg(Color.TRANSPARENT, dp(12), t.accent)
        queueDropLine.background = roundRect(t.accent, dp(2))
        queueEmptyTv.setTextColor(t.text3)

        dlBar.background = cardBorderBg(t.card, t.lineStrong, dp(999))
        dlSpin.indeterminateTintList = android.content.res.ColorStateList.valueOf(t.accent)
        dlProgressView.setBackgroundColor(t.accent)
        dlStatusTv.setTextColor(t.text)
        dlCancelBtn.background = ctx.focusableBorderBg(t.card, t.line, dp(999), t.accent)
        dlCancelBtn.setTextColor(t.danger)
    }

    private fun buildDownloadBar(): FrameLayout {
        val bar = FrameLayout(ctx).apply {
            clipToOutline = true
            elevation = dp(7).toFloat()
            visibility = if (dlRunning) View.VISIBLE else View.GONE
        }
        val row = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(6), dp(8), dp(7))
        }
        dlSpin = ProgressBar(ctx, null, android.R.attr.progressBarStyleSmall).apply {
            isIndeterminate = true
        }
        dlStatusTv = TextView(ctx).apply {
            text = dlText
            textSize = 12.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            fontFeatureSettings = "tnum"
            maxLines = 1
            minWidth = dp(if (MuzikoL10n.isZh) 86 else 118)
        }
        dlCancelBtn = TextView(ctx).apply {
            text = tr("取消", "Cancel")
            textSize = 12f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            minHeight = dp(28)
            setPadding(dp(10), 0, dp(10), 0)
            isFocusable = true
            setOnClickListener { onCancelDownload?.invoke() }
        }
        row.addView(dlSpin, LinearLayout.LayoutParams(dp(14), dp(14)).apply { rightMargin = dp(8) })
        row.addView(dlStatusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
        row.addView(dlCancelBtn)
        bar.addView(row, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        dlProgressView = View(ctx).apply {
            pivotX = 0f
            scaleX = dlProgress.coerceIn(0.06f, 1f)
        }
        bar.addView(dlProgressView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3), Gravity.BOTTOM))
        return bar
    }

    fun updateDownloadStatus(running: Boolean, text: String, progress: Float) {
        dlRunning = running
        dlText = text
        dlProgress = progress.coerceIn(0.06f, 1f)
        if (!::dlBar.isInitialized) return
        dlBar.visibility = if (running) View.VISIBLE else View.GONE
        if (running) {
            dlStatusTv.setTextIf(text)
            dlProgressView.pivotX = 0f
            dlProgressView.animate().scaleX(dlProgress).setDuration(200L).start()
        } else {
            dlProgressView.animate().cancel()
            dlProgressView.scaleX = 0.06f
        }
    }

    private fun styleSegBtn(btn: TextView, active: Boolean, t: MuzikoTheme, locked: Boolean = false) {
        btn.background = focusRingBg(if (active && !locked) t.card else Color.TRANSPARENT, dp(16), t.accent)
        btn.setTextColor(if (active || locked) t.text else t.text2)
    }

    fun refresh() {
        val t = engine.currentTrack
        val curKey = t?.key.orEmpty()
        if (curKey != lastTrackKey) {
            lastTrackKey = curKey
            lastScrolledLyricIdx = -1
            lyricUserScrollUntilMs = 0L
        }
        val qTot = engine.queue.size
        val qCnt = if (qTot > 0 && engine.currentIndex in engine.queue.indices) "${engine.currentIndex + 1}/$qTot" else "$qTot"
        tabQueueBtn.setTextIf(tr("队列 ($qCnt)", "Queue ($qCnt)"))
        titleTv.setTextIf(t?.title ?: tr("未在播放", "Not Playing"))
        subtitleTv.setTextIf(t?.let { it.playerSubtitle + if (engine.isProxied) " · ${tr("代理", "Proxy")}" else "" } ?: tr("选择曲目、播客或电台开始聆听", "Pick a track, podcast, or radio station"))

        // 元数据标签与封面仅在曲目/音质/主题变化时重建，避免播放暂停或进度刷新触发布局抖动
        val metaSig = "$curKey|${t?.pic.orEmpty()}|${engine.audioQuality.name}|${th.id}"
        if (metaSig != lastMetaSig) {
            lastMetaSig = metaSig
            metaTagsRow.removeAllViews()
            val tags = buildList {
                if (t == null) return@buildList
                when (t.kind) {
                    "radio" -> {
                        add(tr("网络电台", "Radio"))
                        if (t.category.isNotEmpty()) add(t.category)
                        add(tr("实时直播", "Live"))
                    }
                    "podcast" -> {
                        add(tr("播客节目", "Podcast"))
                        if (t.duration.isNotEmpty()) add(t.duration)
                    }
                    "library" -> {
                        add(tr("曲库", "Library"))
                        if (t.dir.isNotEmpty()) add(t.dir)
                    }
                    else -> {
                        add(if (t.source.isNotEmpty()) TrackItem.providerName(t.source) else tr("音乐", "Music"))
                        add(engine.audioQuality.label)
                        if (t.vipTag.isNotEmpty()) add(t.vipTag)
                    }
                }
            }.take(3)
            for ((idx, tag) in tags.withIndex()) {
                metaTagsRow.addView(TextView(ctx).apply {
                    text = tag
                    textSize = 11f
                    setTypeface(null, Typeface.BOLD)
                    setTextColor(th.text2)
                    background = roundRect(th.line, dp(6))
                    setPadding(dp(7), dp(2), dp(7), dp(2))
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    if (idx > 0) leftMargin = dp(6)
                })
            }
            val coverFb = when (t?.kind) { "podcast" -> MuzikoIcons.Kind.PODCAST; "radio" -> MuzikoIcons.Kind.RADIO; else -> MuzikoIcons.Kind.LIBRARY }
            ImageLoader.loadWithFallback(t?.pic, coverImg, { MuzikoIcons.drawable(coverFb, th.text3, dp(56)) }, highRes = true)
        }

        val canFav = t != null
        val fav = canFav && isFavorite(t!!)
        val canDownload = t?.isDownloadable == true && onDownload != null
        val canDeleteLocal = !canDownload && t?.kind == "library" && t.localFile.isNotEmpty() && onDeleteLocal != null
        val dlVis = if (canDownload) View.VISIBLE else View.GONE
        val delVis = if (canDeleteLocal) View.VISIBLE else View.GONE
        val infoVis = if (onShowTrackInfo != null) View.VISIBLE else View.GONE
        if (tileDownload.visibility != dlVis) tileDownload.visibility = dlVis
        if (tileDelete.visibility != delVis) tileDelete.visibility = delVis
        if (tileInfo.visibility != infoVis) tileInfo.visibility = infoVis

        val live = t?.isLive == true
        val liveVis = if (live) View.VISIBLE else View.GONE
        val progVis = if (live) View.GONE else View.VISIBLE
        if (liveBadgeRow.visibility != liveVis) liveBadgeRow.visibility = liveVis
        if (seekBar.visibility != progVis) seekBar.visibility = progVis
        if (timeRow.visibility != progVis) timeRow.visibility = progVis
        seekBar.isEnabled = !live && engine.durationMs > 0
        if (!live && !draggingSeek) {
            val maxMs = engine.durationMs.coerceAtLeast(1)
            val posMs = engine.currentPositionMs.coerceIn(0, maxMs)
            val stepMs = if (t?.kind == "podcast") 15_000 else 5_000
            if (seekBar.max != maxMs) seekBar.max = maxMs
            if (seekBar.keyProgressIncrement != stepMs) seekBar.keyProgressIncrement = stepMs
            if (seekBar.progress != posMs) seekBar.progress = posMs
            elapsedTv.setTextIf(formatMs(engine.currentPositionMs))
            durationTv.setTextIf(formatMs(engine.durationMs))
        }

        val showPause = engine.isPlaying || engine.isBuffering
        val hadCoverScale = "coverScale" in renderSigs
        ifChanged("coverScale", "$showPause") {
            val s = if (showPause) 1f else 0.94f
            coverBox.animate().cancel()
            if (hadCoverScale) coverBox.animate().scaleX(s).scaleY(s).setDuration(360L).setInterpolator(coverEase).start()
            else { coverBox.scaleX = s; coverBox.scaleY = s }
        }
        val playBtnKey = "$showPause|${th.accentFg}"
        if (playBtnKey != lastPlayBtnKey) {
            lastPlayBtnKey = playBtnKey
            playPauseBtn.setImageDrawable(
                MuzikoIcons.drawable(
                    if (showPause) MuzikoIcons.Kind.PAUSE else MuzikoIcons.Kind.PLAY,
                    th.accentFg,
                    dp(25)
                )
            )
        }
        val hasTrack = t != null
        val hasQueue = engine.queue.isNotEmpty()
        fun setDim(v: View, enabled: Boolean) { v.isEnabled = enabled; v.alpha = if (enabled) 1f else 0.38f }
        setDim(prevBtn, hasQueue)
        setDim(nextBtn, hasQueue)
        setDim(tileFav, canFav)
        setDim(tileInfo, hasTrack)
        val canPl = hasTrack && t!!.kind != "radio"
        tilePlaylist.visibility = if (!hasTrack || canPl) View.VISIBLE else View.GONE
        setDim(tilePlaylist, canPl)
        playPauseBtn.isEnabled = hasTrack
        syncBreathing(playPauseBtn, hasTrack && engine.isBuffering, if (hasTrack) 1f else 0.38f)

        // 两行工具卡（全矢量图标，按状态签名缓存避免 500ms 重复分配 Drawable）
        val modeActive = engine.playMode != PlayMode.LIST
        val modeIconKind = when (engine.playMode) {
            PlayMode.SINGLE -> MuzikoIcons.Kind.MODE_SINGLE
            PlayMode.SHUFFLE -> MuzikoIcons.Kind.MODE_SHUFFLE
            PlayMode.ORDER -> MuzikoIcons.Kind.MODE_ORDER
            else -> MuzikoIcons.Kind.MODE_LIST
        }
        val themeSig = "${th.accent}|${th.card}|${th.line}|${th.text2}|${th.danger}"
        ifChanged("fav", "$fav|$themeSig") {
            tileFavLabel.text = tr(if (fav) "已收藏" else "收藏", if (fav) "Saved" else "Fav")
            styleTile(tileFav, tileFavIcon, if (fav) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE, tileFavLabel, fav)
        }
        ifChanged("dl", themeSig) {
            styleTile(tileDownload, tileDownloadIcon, MuzikoIcons.Kind.DOWNLOAD, tileDownloadLabel, false)
        }
        ifChanged("del", themeSig) {
            tileDelete.background = ctx.focusableBorderBg(th.card, th.line, dp(14), th.accent)
            tileDeleteIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.TRASH, th.danger, dp(16)))
            tileDeleteLabel.setTextColor(th.danger)
        }
        ifChanged("info", themeSig) {
            styleTile(tileInfo, tileInfoIcon, MuzikoIcons.Kind.INFO, tileInfoLabel, false)
        }
        ifChanged("mode", "$modeIconKind|$modeActive|$themeSig") {
            tileModeLabel.text = engine.playMode.label
            styleTile(tileMode, tileModeIcon, modeIconKind, tileModeLabel, modeActive)
        }

        val speedActive = !live && kotlin.math.abs(engine.playbackSpeed - 1.0f) > 0.05f
        val speedTxt = if (live) "1.0x" else "${engine.playbackSpeed}x"
        setDim(tileSpeed, !live)
        tileSpeed.isFocusable = !live
        ifChanged("speed", "$speedTxt|$speedActive|$live|$themeSig") {
            tileSpeedLabel.text = speedTxt
            styleTile(tileSpeed, tileSpeedIcon, MuzikoIcons.Kind.SPEED, tileSpeedLabel, speedActive)
        }

        updateSleepTile()
        ifChanged("pl", themeSig) {
            styleTile(tilePlaylist, tilePlaylistIcon, MuzikoIcons.Kind.PLAYLIST_ADD, tilePlaylistLabel, false)
        }

        // 队列栏
        val qSize = engine.queue.size
        if (qSize == 0 && queuePanel.hasFocus()) tabQueueBtn.requestFocus()
        queueMoreBtn.visibility = if (isQueueVisible && qSize > 0) View.VISIBLE else View.INVISIBLE
        if (qSize > 0) {
            val store = UserStore.get(ctx)
            val podFeed = queuePodcastFeed()
            if (podFeed == null) podcastUnheardOnly = false
            val playedKeys = if (podFeed != null) store.getPlayedKeys() else null
            rebuildVisibleQueueIndices(podFeed, playedKeys)
        } else {
            cachedVisibleQueueIndices = emptyList()
        }
        queueEmptyTv.visibility = if (qSize == 0) View.VISIBLE else View.GONE
        queueList.visibility = if (qSize == 0) View.GONE else View.VISIBLE

        updateLyricsVisibility()
        if (isLyricsVisible) {
            activeLyricIdx = engine.activeLyricIndex()
            ifChanged("lyric", "${engine.playSeq}|${engine.lyrics.size}|$activeLyricIdx|${th.accent}|${th.text}|${th.text2}") {
                lyricAdapter.notifyDataSetChanged()
                scrollToActiveLyric()
            }
        }
        if (isQueueVisible) {
            val favVer = UserStore.get(ctx).playlistVersion
            ifChanged("queue", "${engine.queueVersion}|${engine.currentIndex}|${engine.isPlaying}|${engine.isBuffering}|$podcastUnheardOnly|$favVer|${th.accent}|${th.card}|${th.text}") {
                queueAdapter.notifyDataSetChanged()
            }
        }
    }

    private fun updateSleepTile() {
        val remainSec = if (engine.sleepTimerMinutes > 0 && engine.sleepTimerEndMs > 0L) {
            ((engine.sleepTimerEndMs - System.currentTimeMillis() + 999L) / 1000L).toInt().coerceAtLeast(0)
        } else 0
        val active = engine.sleepTimerMinutes > 0 && remainSec > 0
        tileSleepLabel.setTextIf(if (active) String.format("%02d:%02d", remainSec / 60, remainSec % 60) else tr("定时", "Sleep"))
        if (active && isShowing) { uiHandler.removeCallbacks(sleepTick); uiHandler.postDelayed(sleepTick, 1000L) } else uiHandler.removeCallbacks(sleepTick)
        ifChanged("sleep", "$active|${th.accent}|${th.card}|${th.line}|${th.text2}") {
            styleTile(tileSleep, tileSleepIcon, MuzikoIcons.Kind.SLEEP, tileSleepLabel, active)
        }
    }

    private fun styleTile(box: LinearLayout, icon: ImageView, kind: MuzikoIcons.Kind, label: TextView, active: Boolean) {
        val t = th
        box.background = if (active) focusRingBg(t.accentSoft, dp(14), t.accent) else ctx.focusableBorderBg(t.card, t.line, dp(14), t.accent)
        val fg = if (active) t.accent else t.text2
        icon.setImageDrawable(MuzikoIcons.drawable(kind, fg, dp(16)))
        label.setTextColor(fg)
    }

    private fun createToolTile(labelText: String, onClick: () -> Unit): Triple<LinearLayout, ImageView, TextView> {
        val icon = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
        }
        val label = TextView(ctx).apply {
            text = labelText
            textSize = 11f
            maxLines = 1
            gravity = Gravity.CENTER
        }
        val box = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            isFocusable = true
            minimumHeight = dp(54)
            setPadding(dp(4), dp(7), dp(4), dp(7))
            addView(icon, LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(label, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
            setOnClickListener { onClick() }
        }
        return Triple(box, icon, label)
    }

    private fun segButton(label: String, onClick: () -> Unit) = TextView(ctx).apply {
        text = label
        textSize = 14f
        typeface = MUZIKO_MEDIUM_TYPEFACE
        gravity = Gravity.CENTER
        minHeight = dp(34)
        isFocusable = true
        val padH = dp(16)
        setPadding(padH, 0, padH, 0)
        setOnClickListener { onClick() }
    }

    private fun openQueueMenu(anchor: View) {
        if (engine.queue.isEmpty()) return
        val entries = ArrayList<DropEntry>()
        val store = UserStore.get(ctx)
        val podFeed = queuePodcastFeed()
        if (podFeed != null) {
            val playedKeys = store.getPlayedKeys()
            val hasMix = podcastUnheardOnly || (engine.queue.any { it.kind == "podcast" && playedKeys.contains(it.key) } && engine.queue.any { it.kind == "podcast" && !playedKeys.contains(it.key) })
            if (hasMix) entries.add(DropEntry(if (podcastUnheardOnly) tr("显示全部", "Show All") else tr("只看未听", "Unheard Only"), icon = MuzikoIcons.Kind.PODCAST) {
                podcastUnheardOnly = !podcastUnheardOnly; refresh()
            })
            val subbed = store.isPodcastSubscribed(podFeed.url)
            entries.add(DropEntry(if (subbed) tr("取消订阅", "Unfollow") else tr("订阅频道", "Follow Show"), icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE) {
                store.togglePodcastSub(podFeed).onSuccess { added ->
                    onToast(if (added) tr("已订阅：${podFeed.name}", "Followed: ${podFeed.name}") else tr("已取消订阅：${podFeed.name}", "Unfollowed: ${podFeed.name}"))
                    refresh()
                }
            })
        } else if (onSaveQueuePlaylist != null && engine.queue.any { it.kind != "radio" && it.kind != "podcast" }) {
            entries.add(DropEntry(tr("存为歌单", "Save Playlist"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) { onSaveQueuePlaylist.invoke() })
        }
        if (onBatchDownloadQueue != null && engine.queue.any { it.isDownloadable }) {
            entries.add(DropEntry(tr("下载全部", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) { onBatchDownloadQueue.invoke() })
        }
        if (entries.isNotEmpty() && (engine.currentIndex in engine.queue.indices || engine.queue.size > 1)) entries.add(DropEntry("", isDivider = true))
        if (engine.currentIndex in engine.queue.indices) {
            entries.add(DropEntry(tr("定位当前", "Locate Track"), icon = MuzikoIcons.Kind.PLAY) {
                val visPos = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
                if (visPos >= 0) {
                    if (!rootView.isInTouchMode || ctx.isTelevision()) focusQueueRow(visPos)
                    else queueList.setSelection(visPos)
                }
            })
        }
        if (engine.queue.size > 1) {
            entries.add(DropEntry(tr("打乱队列", "Shuffle Queue"), icon = MuzikoIcons.Kind.MODE_SHUFFLE) {
                if (engine.shuffleQueue()) {
                    onSortQueue?.invoke("")
                    queueList.setSelection(0)
                    onToast(tr("已随机打乱待播队列", "Queue shuffled"))
                }
            })
            if (onSortQueue != null) {
                val cur = queueSortMode()
                entries.add(DropEntry(sortLabel(cur), icon = MuzikoIcons.Kind.FILTER) {
                    onSortQueue.invoke(nextSortMode(cur, allowDefault = false))
                })
            }
        }
        if (entries.isNotEmpty()) entries.add(DropEntry("", isDivider = true))
        entries.add(DropEntry(tr("清空队列", "Clear Queue"), destructive = true, icon = MuzikoIcons.Kind.TRASH) {
            if (queueMoreBtn.isFocused) tabQueueBtn.requestFocus()
            engine.clearQueue()
            onQueueCleared?.invoke()
            onToast(tr("已清空播放队列", "Queue cleared"))
        })
        DropdownPopup.show(ctx, rootView, anchor, th, entries, alignRight = true)
    }

    private fun focusRingBg(color: Int, radius: Int, strokeColor: Int) = ctx.focusableBg(color, radius, strokeColor)
    private fun cardBorderBg(fillColor: Int, strokeColor: Int, radius: Int) = ctx.cardBorderBg(fillColor, strokeColor, radius)
    private fun dp(v: Int): Int = ctx.dp(v)

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.keyCode == KeyEvent.KEYCODE_DPAD_DOWN && isQueueVisible && !isThreeColLayout && cachedVisibleQueueIndices.isNotEmpty()) {
            val cur = currentFocus
            if (cur === closeBtn || cur === tabNowBtn || cur === tabLyricBtn || cur === tabQueueBtn || cur === queueMoreBtn) {
                focusQueueRow()
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        when (keyCode) {
            KeyEvent.KEYCODE_MENU -> { switchPanel(if (activePanel == 1) 0 else 1); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> { engine.togglePlayPause(); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY -> { engine.resume(); return true }
            KeyEvent.KEYCODE_MEDIA_PAUSE -> { engine.pause(); return true }
            KeyEvent.KEYCODE_MEDIA_STOP -> { engine.pause(); return true }
            KeyEvent.KEYCODE_MEDIA_REWIND -> { engine.seekRelative(if (engine.currentTrack?.kind == "podcast") -15_000 else -5_000); return true }
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { engine.seekRelative(if (engine.currentTrack?.kind == "podcast") 15_000 else 5_000); return true }
            KeyEvent.KEYCODE_MEDIA_NEXT -> { engine.next(userInitiated = true); return true }
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> { engine.previous(); return true }
            KeyEvent.KEYCODE_ESCAPE -> { dismiss(); return true }
        }
        if ((event.metaState and (KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)) == 0) {
            val shift = (event.metaState and KeyEvent.META_SHIFT_MASK) != 0
            if (shift && (keyCode == KeyEvent.KEYCODE_DPAD_LEFT || keyCode == KeyEvent.KEYCODE_DPAD_RIGHT)) {
                val step = if (engine.currentTrack?.kind == "podcast") 15_000 else 5_000
                engine.seekRelative(if (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT) step else -step); return true
            }
            if (!shift && event.repeatCount == 0) when (keyCode) {
                KeyEvent.KEYCODE_SPACE -> { engine.togglePlayPause(); return true }
                KeyEvent.KEYCODE_F -> { engine.currentTrack?.let { onToggleFavorite(it) }; return true }
                KeyEvent.KEYCODE_L -> { if (isLyricsVisible) dismiss() else switchPanel(2); return true }
                KeyEvent.KEYCODE_Q -> { if (isQueueVisible) dismiss() else switchPanel(1); return true }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun formatMs(ms: Int): String {
        val sec = (ms / 1000).coerceAtLeast(0)
        return String.format("%02d:%02d", sec / 60, sec % 60)
    }
}

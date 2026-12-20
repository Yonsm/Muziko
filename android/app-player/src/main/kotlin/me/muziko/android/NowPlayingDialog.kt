package me.muziko.android

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.transition.Fade
import android.transition.TransitionManager
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView

/**
 * 纯原生沉浸式播放页（全面对齐 iOS NowPlayingSheetView & MainShellView）：
 * - 底部常驻毛玻璃悬浮 Dock 承载播放控制与进度条，播放页零重复播控，自动承接 Dock 溢出能力（循环/倍速/定时）
 * - 顶栏左品牌图标（>=580dp 显标题 + 更新红点）、中分段胶囊（封面 | 歌词 | 队列 X/N）、右常驻菜单（队列可见且非空时合并队列操作 + 分隔线 + 全局菜单）
 * - 严格 3/2/1 栏断点（>=1000dp 三栏 / >=720dp 双栏 / <720dp 单栏）等宽分栏，矮屏（可用高 <340dp）左栏自适应横向紧凑封面+信息
 * - 全屏穿透至毛玻璃 Dock 后方，队列自带自然高度圆角卡片、首次自动居中定位当前曲目、重复点击队列标签在定位与回顶间切换
 */
internal class NowPlayingDialog(
    private val host: FrameLayout,
    private val ctx: Context,
    private val engine: PlaybackEngine,
    private val themeProvider: () -> MuzikoTheme,
    private val isFavorite: (TrackItem) -> Boolean,
    private val onToggleFavorite: (TrackItem) -> Unit,
    private val onAddToPlaylist: (TrackItem) -> Unit,
    private val onToast: (String) -> Unit,
    private val onOpenSettings: () -> Unit,
    private val hasUpdateBadge: () -> Boolean,
    private val globalMenuEntries: () -> List<DropEntry>,
    private val onShowDropdown: (View, List<DropEntry>) -> Unit,
    private val dockOverflowProvider: () -> Triple<Boolean, Boolean, Boolean>,
    private val bottomInsetProvider: () -> Int,
    private val onPanelChanged: (() -> Unit)? = null,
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
) {
    var isShowing: Boolean = false; private set
    val currentPanel: Int get() = activePanel
    val isThreeCol: Boolean get() = isThreeColLayout
    val hasSplit: Boolean get() = hasSplitLyrics
    private var onDismissCb: (() -> Unit)? = null
    fun setOnDismissListener(fn: () -> Unit) { onDismissCb = fn }
    fun switchPanelPublic(panel: Int) = switchPanel(panel)

    private val screenW: Int get() = ctx.resources.configuration.screenWidthDp
    private val screenH: Int get() = ctx.resources.configuration.screenHeightDp
    private val isWideLayout: Boolean get() = screenW >= 720
    private val hasSplitLyrics: Boolean get() = isWideLayout
    private val isThreeColLayout: Boolean get() = screenW >= 1000
    private val usableHeightDp: Int get() = (screenH - (bottomInsetPx / ctx.resources.displayMetrics.density).toInt() - 64).coerceAtLeast(160)
    private val isCompactH: Boolean get() = usableHeightDp < 340
    private val isQueueVisible: Boolean get() = isThreeColLayout || activePanel == 1
    private val isLyricsVisible: Boolean get() = isThreeColLayout || (hasSplitLyrics && activePanel != 1) || (!hasSplitLyrics && activePanel == 2)

    private var bottomInsetPx: Int = bottomInsetProvider()
    private var layoutKey: Int = (screenW shl 16) or screenH
    private var activePanel = when (initialPanel) { 1 -> 1; 2 -> 2; else -> 0 }
    private var hasCenteredQueue = false
    private var dragQueueIdx = -1
    private var keyDragVisPos = -1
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
    private val renderSigs = HashMap<String, String>()
    private val coverEase = android.view.animation.PathInterpolator(0.22f, 1f, 0.36f, 1f)
    private lateinit var bodyFrame: FrameLayout

    private inline fun ifChanged(key: String, sig: String, block: () -> Unit) {
        if (renderSigs[key] != sig) { renderSigs[key] = sig; block() }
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
    private lateinit var topBar: LinearLayout
    private lateinit var brandBox: LinearLayout
    private lateinit var logoBadge: ImageView
    private lateinit var brandUpdateDot: View
    private lateinit var brandTitleTv: TextView
    private lateinit var segWrap: LinearLayout
    private lateinit var tabNowBtn: TextView
    private lateinit var tabLyricBtn: TextView
    private lateinit var tabQueueBtn: TextView
    private lateinit var topMenuBtn: ImageView

    private lateinit var nowPlayingPanel: LinearLayout
    private var leftScroll: ScrollView? = null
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
    private lateinit var deckRow1: LinearLayout
    private lateinit var deckRow2: LinearLayout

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
            bindQueueRow(row, realIdx, position, engine.queue[realIdx])
            return row
        }
    }

    private fun mountRoot() {
        bottomInsetPx = bottomInsetProvider()
        host.removeAllViews()
        host.addView(buildRootView(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        applyBottomInsets()
    }

    fun updateBottomInset(px: Int) {
        if (px == bottomInsetPx) return
        val wasCompact = isCompactH
        bottomInsetPx = px
        if (!isShowing || !::rootView.isInitialized) return
        if (isCompactH != wasCompact && isWideLayout) {
            onConfigChanged(false)
        } else {
            applyBottomInsets()
        }
    }

    private fun applyBottomInsets() {
        val padB = bottomInsetPx
        if (::lyricList.isInitialized) lyricList.setPadding(0, dp(28), 0, padB + dp(24))
        if (::queueList.isInitialized) queueList.setPadding(dp(8), dp(10), dp(8), padB + dp(16))
        leftScroll?.setPadding(0, 0, 0, padB + dp(12))
        if (::nowPlayingPanel.isInitialized && !isWideLayout) {
            nowPlayingPanel.setPadding(0, 0, 0, padB + dp(8))
        }
        if (::queueEmptyTv.isInitialized) {
            (queueEmptyTv.layoutParams as? FrameLayout.LayoutParams)?.let { lp ->
                if (lp.bottomMargin != padB + dp(10)) { lp.bottomMargin = padB + dp(10); queueEmptyTv.layoutParams = lp }
            }
        }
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

    fun show(autoFocus: Boolean = true) {
        dismissing = false; hasCenteredQueue = false
        mountRoot(); switchPanel(activePanel, animate = false)
        host.visibility = View.VISIBLE; isShowing = true
        rootView.alpha = 0f; rootView.translationY = dp(16).toFloat(); rootView.scaleX = 0.985f; rootView.scaleY = 0.985f
        uiHandler.removeCallbacks(sleepTick)
        if (engine.sleepTimerMinutes > 0) uiHandler.post(sleepTick)
        rootView.post { if (isShowing && !dismissing) { animateSheet(true); if (autoFocus) focusActivePanel() } }
    }

    private fun clearQueueDrag() {
        dragQueueIdx = -1; dragOverIdx = -1; keyDragVisPos = -1
        if (::queueDropLine.isInitialized) queueDropLine.visibility = View.GONE
        if (::queueDragGhost.isInitialized) { queueDragGhost.visibility = View.GONE; queueDragGhost.setImageDrawable(null) }
        dragGhostBmp?.recycle(); dragGhostBmp = null
        if (::queueList.isInitialized) queueList.requestDisallowInterceptTouchEvent(false)
    }

    fun handleBack(): Boolean {
        if (keyDragVisPos >= 0) {
            val prev = keyDragVisPos
            keyDragVisPos = -1
            queueAdapter.notifyDataSetChanged()
            focusQueueChildBeforeDraw(prev, 2)
            return true
        }
        dismiss()
        return true
    }

    private fun stopEffects() {
        clearQueueDrag()
        pendingQueuePreDraw?.let {
            if (::queueList.isInitialized && queueList.viewTreeObserver.isAlive) queueList.viewTreeObserver.removeOnPreDrawListener(it)
        }
        pendingQueuePreDraw = null
        uiHandler.removeCallbacks(sleepTick)
    }

    private fun finishDismiss() {
        isShowing = false; dismissing = false
        host.removeAllViews(); host.visibility = View.GONE
        onDismissCb?.invoke()
    }

    fun dismissImmediate() {
        if (::rootView.isInitialized) rootView.animate().cancel()
        stopEffects()
        if (isShowing) finishDismiss()
    }

    fun dismiss() {
        if (!isShowing || dismissing) return
        stopEffects()
        if (!::rootView.isInitialized) { finishDismiss(); return }
        dismissing = true
        animateSheet(false) { if (isShowing) finishDismiss() }
    }

    fun refreshTheme() { applyTheme(); refresh() }

    fun onConfigChanged(themeChanged: Boolean) {
        val key = (screenW shl 16) or screenH
        if (key == layoutKey && !isWideLayout) { if (themeChanged) refreshTheme() else refresh(); return }
        val hadFocus = ::rootView.isInitialized && rootView.findFocus() != null
        layoutKey = key
        clearQueueDrag()
        lastMetaSig = ""; lastScrolledLyricIdx = -1; hasCenteredQueue = false; renderSigs.clear()
        rootView.animate().cancel()
        mountRoot()
        switchPanel(activePanel, animate = false)
        if (hadFocus || !rootView.isInTouchMode || ctx.isTelevision()) {
            rootView.post { if (isShowing && rootView.findFocus() == null) focusActivePanel() }
        }
    }

    private fun buildRootView(): View {
        val hPad = dp(if (screenW <= 430) 12 else if (isWideLayout) 14 else 16)
        rootView = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(hPad, dp(if (isCompactH) 4 else 10), hPad, 0)
        }

        // 顶栏（对齐 iOS MainShellView）：左品牌图标（>=580dp 显名 + 更新红点）、中分段胶囊、右常驻 MENU
        topBar = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(if (isCompactH) 6 else 10))
        }
        brandBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isFocusable = true
            contentDescription = tr("众乐乐 设置与关于", "Muziko Settings & About")
            setPadding(dp(2), dp(2), dp(if (screenW >= 580) 8 else 2), dp(2))
            setOnClickListener { onOpenSettings() }
        }
        logoBadge = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER }
        brandUpdateDot = View(ctx).apply { visibility = View.GONE }
        val logoWrap = FrameLayout(ctx).apply {
            addView(logoBadge, FrameLayout.LayoutParams(dp(40), dp(40)))
            addView(brandUpdateDot, FrameLayout.LayoutParams(dp(8), dp(8), Gravity.TOP or Gravity.END).apply { topMargin = dp(2); rightMargin = dp(2) })
        }
        brandBox.addView(logoWrap, LinearLayout.LayoutParams(dp(40), dp(40)))
        brandTitleTv = TextView(ctx).apply {
            text = tr("众乐乐", "Muziko")
            textSize = 18f
            setTypeface(null, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            visibility = if (screenW >= 580) View.VISIBLE else View.GONE
        }
        brandBox.addView(brandTitleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(9) })

        segWrap = ctx.segTrack()
        tabNowBtn = segButton(tr("封面", "Cover")) {
            if (isThreeColLayout) { leftScroll?.smoothScrollTo(0, 0); focusLeftColumn() } else switchPanel(0)
        }
        tabLyricBtn = segButton(tr("歌词", "Lyrics")) {
            if (isThreeColLayout) { lyricUserScrollUntilMs = 0L; scrollToActiveLyric(force = true, instant = false) } else switchPanel(2)
        }
        tabQueueBtn = segButton(tr("队列 (0)", "Queue (0)")) {
            if (isThreeColLayout) toggleQueueLocateOrTop() else switchPanel(1)
        }.apply { fontFeatureSettings = "tnum" }
        segWrap.addView(tabNowBtn)
        segWrap.addView(tabLyricBtn)
        segWrap.addView(tabQueueBtn)
        tabNowBtn.visibility = if (hasSplitLyrics && !isThreeColLayout) View.GONE else View.VISIBLE

        topMenuBtn = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER
            contentDescription = tr("菜单", "Menu")
            isFocusable = true
            setOnClickListener { openTopMenu(it) }
        }
        topBar.addView(brandBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        topBar.addView(FrameLayout(ctx).apply {
            addView(segWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(6); rightMargin = dp(6) })
        topBar.addView(topMenuBtn, LinearLayout.LayoutParams(dp(40), dp(40)))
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
            setPadding(dp(8), 0, dp(8), 0)
            if (!hasSplitLyrics) { setOnClickListener { switchPanel(0) }; isFocusable = false; isFocusableInTouchMode = false }
        }
        lyricList = ListView(ctx).apply {
            divider = null
            isVerticalScrollBarEnabled = false
            clipToPadding = false
            setPadding(0, dp(28), 0, bottomInsetPx + dp(24))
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
                    ) lyricUserScrollUntilMs = System.currentTimeMillis() + 4500L
                }
                override fun onScroll(view: AbsListView?, firstVisibleItem: Int, visibleItemCount: Int, totalItemCount: Int) {}
            })
        }
        lyricEmptyBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            visibility = View.GONE
            setPadding(dp(20), dp(20), dp(20), dp(20) + bottomInsetPx / 2)
            if (!hasSplitLyrics) { setOnClickListener { switchPanel(0) }; isFocusable = false; isFocusableInTouchMode = false }
        }
        lyricEmptyTitle = TextView(ctx).apply { textSize = 16f; setTypeface(null, Typeface.BOLD); gravity = Gravity.CENTER }
        lyricEmptySub = TextView(ctx).apply { textSize = 13f; gravity = Gravity.CENTER }
        lyricEmptyBox.addView(lyricEmptyTitle)
        lyricEmptyBox.addView(lyricEmptySub, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(6) })
        lyricContainer.addView(lyricList, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        lyricContainer.addView(lyricEmptyBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        return lyricContainer
    }

    private fun buildInfoViews(alignStart: Boolean): LinearLayout {
        val g = if (alignStart) Gravity.START else Gravity.CENTER_HORIZONTAL
        return LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = g
            titleTv = TextView(ctx).apply {
                textSize = if (alignStart) 17.5f else 19f
                setTypeface(null, Typeface.BOLD)
                gravity = g; maxLines = 1; ellipsize = TextUtils.TruncateAt.END
            }
            subtitleTv = TextView(ctx).apply {
                textSize = 13f; gravity = g; maxLines = 1; ellipsize = TextUtils.TruncateAt.END
            }
            metaTagsRow = LinearLayout(ctx).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = g; setPadding(0, dp(6), 0, 0)
            }
            addView(titleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(subtitleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
            addView(metaTagsRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    private fun buildActionDeck(target: LinearLayout) {
        val (favBox, favIcon, favLbl) = createToolTile(tr("收藏", "Like")) { engine.currentTrack?.let { onToggleFavorite(it); refresh() } }
        tileFav = favBox; tileFavIcon = favIcon; tileFavLabel = favLbl

        val (plBox, plIcon, plLbl) = createToolTile(tr("歌单", "Playlist")) {
            val cur = engine.currentTrack
            if (cur != null) onAddToPlaylist(cur) else onToast(tr("当前未在播放", "Nothing playing"))
        }
        tilePlaylist = plBox; tilePlaylistIcon = plIcon; tilePlaylistLabel = plLbl

        val (dlBox, dlIcon, dlLbl) = createToolTile(tr("下载", "Download")) { engine.currentTrack?.takeIf { it.isDownloadable }?.let { onDownload?.invoke(it) } }
        tileDownload = dlBox; tileDownloadIcon = dlIcon; tileDownloadLabel = dlLbl

        val (delBox, delIcon, delLbl) = createToolTile(tr("删除", "Delete")) { engine.currentTrack?.takeIf { it.kind == "library" && it.localFile.isNotEmpty() }?.let { onDeleteLocal?.invoke(it) } }
        tileDelete = delBox; tileDeleteIcon = delIcon; tileDeleteLabel = delLbl

        val (infoBox, infoIcon, infoLbl) = createToolTile(tr("详情", "Info")) { engine.currentTrack?.let { onShowTrackInfo?.invoke(it) } }
        tileInfo = infoBox; tileInfoIcon = infoIcon; tileInfoLabel = infoLbl

        val (mBox, mIcon, mLbl) = createToolTile(PlayMode.LIST.label) { engine.cyclePlayMode(); refresh() }
        tileMode = mBox; tileModeIcon = mIcon; tileModeLabel = mLbl

        val (sBox, sIcon, sLbl) = createToolTile("1.0x") { engine.cycleSpeed(); refresh() }
        tileSpeed = sBox; tileSpeedIcon = sIcon; tileSpeedLabel = sLbl

        val (slBox, slIcon, slLbl) = createToolTile(tr("定时", "Sleep")) { engine.cycleSleepTimer(); refresh() }
        tileSleep = slBox; tileSleepIcon = slIcon; tileSleepLabel = slLbl

        deckRow1 = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        deckRow2 = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL; visibility = View.GONE }
        target.addView(deckRow1, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        target.addView(deckRow2, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(8) })
    }

    private fun buildCoverBox(onTap: (() -> Unit)?): FrameLayout {
        coverBox = FrameLayout(ctx).apply {
            clipToOutline = true
            if (onTap != null) { isFocusable = true; setOnClickListener { onTap() } }
        }
        coverImg = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER_CROP }
        coverBox.addView(coverImg, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        return coverBox
    }

    private fun buildNowPlayingPanel(): LinearLayout {
        val dm = ctx.resources.displayMetrics
        leftScroll = null
        if (isWideLayout) {
            val split = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
            val leftCol = LinearLayout(ctx).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val onCoverTap: (() -> Unit)? = if (!isThreeColLayout) ({ switchPanel(if (activePanel == 1) 2 else 1) }) else null
            if (isCompactH) {
                // 对齐 iOS 73ab1fa9：矮屏（usableH < 340dp）左栏切换为横向「左封面 + 右标题/标签」，不破坏 2/3 栏结构
                val compactSide = dp((usableHeightDp - 96).coerceIn(84, 124))
                val hRow = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
                hRow.addView(buildCoverBox(onCoverTap), LinearLayout.LayoutParams(compactSide, compactSide).apply { rightMargin = dp(14) })
                hRow.addView(buildInfoViews(alignStart = true), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                leftCol.addView(hRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })
            } else {
                val wideCover = dp(minOf(if (isThreeColLayout) 256 else 272, (usableHeightDp - 190).coerceIn(132, 272)))
                val coverWrap = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER }
                coverWrap.addView(buildCoverBox(onCoverTap), LinearLayout.LayoutParams(wideCover, wideCover))
                leftCol.addView(coverWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })
                leftCol.addView(buildInfoViews(alignStart = false), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })
            }
            buildActionDeck(leftCol)
            val sc = ScrollView(ctx).apply {
                isFillViewport = true; isVerticalScrollBarEnabled = false; clipToPadding = false
                setPadding(0, 0, 0, bottomInsetPx + dp(12))
                addView(leftCol, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            }
            leftScroll = sc
            // 对齐 iOS 等宽分栏（weight = 1f，列间距 16dp）
            split.addView(sc, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply { rightMargin = dp(16) })
            if (isThreeColLayout) {
                split.addView(buildLyricContainer(), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply { rightMargin = dp(16) })
                queuePanel.visibility = View.VISIBLE
                split.addView(queuePanel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            } else {
                val rightPane = FrameLayout(ctx).apply {
                    addView(buildLyricContainer(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                    addView(queuePanel, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                }
                split.addView(rightPane, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            }
            return split
        }

        // 单栏（<720dp）：上半区封面/歌词原地切换，下半区曲目信息 + 工具卡（紧贴毛玻璃 Dock 上方）
        val panel = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; setPadding(0, 0, 0, bottomInsetPx + dp(8)) }
        val coverSide = minOf(dp(280), (dm.widthPixels * 0.74f).toInt(), dp((usableHeightDp - 190).coerceIn(112, 280)))
        val stage = FrameLayout(ctx).apply {
            addView(buildCoverBox { switchPanel(2) }, FrameLayout.LayoutParams(coverSide, coverSide, Gravity.CENTER))
            addView(buildLyricContainer(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        panel.addView(stage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(12) })
        panel.addView(buildInfoViews(alignStart = false), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })
        buildActionDeck(panel)
        return panel
    }

    private fun buildQueuePanel(): LinearLayout {
        val panel = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; visibility = View.GONE }
        queueCard = FrameLayout(ctx)
        queueList = object : ListView(ctx) {
            private val cardFill = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
            private val cardStroke = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { style = android.graphics.Paint.Style.STROKE; strokeWidth = dp(1).toFloat() }
            private val cardRect = android.graphics.RectF()
            override fun dispatchDraw(canvas: android.graphics.Canvas) {
                val cnt = cachedVisibleQueueIndices.size
                if (cnt > 0 && childCount > 0) {
                    val first = firstVisiblePosition; val last = cnt - 1
                    val r = dp(22).toFloat()
                    val top = if (first == 0) getChildAt(0).top.toFloat() - dp(6) else -r - dp(4)
                    val bot = if (first + childCount - 1 >= last) maxOf(getChildAt(childCount - 1).bottom.toFloat() + dp(6), (height - paddingBottom + dp(6)).toFloat()) else height + r + dp(4)
                    cardRect.set(dp(1).toFloat(), top, (width - dp(1)).toFloat(), bot)
                    cardFill.color = th.card; cardStroke.color = th.line
                    canvas.drawRoundRect(cardRect, r, r, cardFill); canvas.drawRoundRect(cardRect, r, r, cardStroke)
                }
                super.dispatchDraw(canvas)
            }
            override fun onRequestFocusInDescendants(direction: Int, previouslyFocusedRect: android.graphics.Rect?): Boolean {
                val curVis = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
                val safeTop = paddingTop
                val safeBot = (height - paddingBottom).coerceAtLeast(safeTop + dp(56))
                val curRow = if (curVis in firstVisiblePosition..lastVisiblePosition) getChildAt(curVis - firstVisiblePosition) else null
                val target = if (curRow != null && curRow.top >= safeTop && curRow.bottom <= safeBot) curVis
                    else findVisibleQueuePos(fromBottom = direction == View.FOCUS_UP).coerceAtLeast(0)
                val rowVg = getChildAt(target - firstVisiblePosition) as? ViewGroup
                val mainArea = rowVg?.getChildAt(1)?.takeIf { it.isFocusable } ?: rowVg?.getChildAt(0)
                if (mainArea != null && mainArea.isFocusable && mainArea.requestFocus()) return true
                return super.onRequestFocusInDescendants(direction, previouslyFocusedRect)
            }
        }.apply {
            divider = null; dividerHeight = dp(4); itemsCanFocus = true
            setPadding(dp(8), dp(10), dp(8), bottomInsetPx + dp(16))
            clipToPadding = false; isVerticalScrollBarEnabled = true
            isVerticalFadingEdgeEnabled = true; setFadingEdgeLength(dp(12))
            adapter = queueAdapter
            setOnItemClickListener { _, _, pos, _ ->
                val realIdx = cachedVisibleQueueIndices.getOrNull(pos) ?: return@setOnItemClickListener
                if (realIdx == engine.currentIndex) {
                    if (engine.isPlaying || engine.isBuffering) { if (!isThreeColLayout) switchPanel(0) }
                    else engine.resume()
                } else engine.playIndex(realIdx)
            }
            setOnItemLongClickListener { _, v, pos, _ -> val realIdx = cachedVisibleQueueIndices.getOrNull(pos) ?: pos; onQueueItemLongClick?.invoke(v, realIdx) ?: (onRemoveFromQueue ?: engine::removeFromQueue)(realIdx); true }
        }
        queueEmptyTv = TextView(ctx).apply {
            text = tr("播放队列为空，点击任意曲目即可加入", "Queue is empty — tap any track to play")
            textSize = 14.5f; gravity = Gravity.CENTER; setPadding(dp(20), dp(20), dp(20), dp(20)); visibility = View.GONE
        }
        queueDropLine = View(ctx).apply { visibility = View.GONE }
        queueDragGhost = ImageView(ctx).apply { visibility = View.GONE; clipToOutline = true; elevation = dp(10).toFloat(); alpha = 0.94f; scaleX = 1.01f; scaleY = 1.01f }
        queueCard.addView(queueList, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        queueCard.addView(queueDropLine, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, (2.5f * ctx.resources.displayMetrics.density).toInt().coerceAtLeast(2), Gravity.TOP).apply { leftMargin = dp(12); rightMargin = dp(12) })
        queueCard.addView(queueDragGhost, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.START))
        queueCard.addView(queueEmptyTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT).apply { topMargin = dp(4); bottomMargin = bottomInsetPx + dp(10) })
        panel.addView(queueCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        return panel
    }

    private class QueueRowHolder(
        val coverBtn: FrameLayout, val cover: ImageView, val stateIv: ImageView, val mainArea: LinearLayout, val t1: TextView, val t2: TextView, val vipTv: TextView,
        val dragIv: ImageView, val moreBtn: ImageView,
        var visPos: Int = -1,
        var rowBg: Int = Int.MIN_VALUE, var coverBg: Int = Int.MIN_VALUE, var vipBg: Int = Int.MIN_VALUE,
        var focusAccent: Int = Int.MIN_VALUE, var dragKey: Int = Int.MIN_VALUE, var moreColor: Int = Int.MIN_VALUE,
        var stateKey: Int = 0
    )

    private fun createQueueRow(): LinearLayout {
        val row = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            setPadding(dp(8), dp(6), dp(4), dp(6))
        }
        val coverBtn = FrameLayout(ctx).apply {
            isFocusable = true; isClickable = true
            contentDescription = tr("播放 / 暂停", "Play / Pause")
        }
        val cover = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER_CROP; clipToOutline = true }
        coverBtn.addView(cover, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        val stateIv = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER; background = roundRect(0x6B000000, dp(10)); visibility = View.GONE
        }
        coverBtn.addView(stateIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        row.addView(coverBtn, LinearLayout.LayoutParams(dp(44), dp(44)).apply { rightMargin = dp(6) })
        val t1 = TextView(ctx).apply { textSize = 14.5f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val t2 = TextView(ctx).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        val info = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; addView(t1); addView(t2) }
        val vipTv = TextView(ctx).apply { textSize = 10f; setTypeface(null, Typeface.BOLD); setPadding(dp(6), dp(2), dp(6), dp(2)); visibility = View.GONE }
        val mainArea = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; isFocusable = true
            setPadding(dp(5), dp(4), dp(4), dp(4))
            addView(info, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(vipTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) })
        }
        row.addView(mainArea, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(2) })
        val dragIv = ImageView(ctx).apply {
            scaleType = ImageView.ScaleType.CENTER; isFocusable = true; isClickable = true; alpha = 0.78f
            contentDescription = tr("排序", "Reorder")
        }
        row.addView(dragIv, LinearLayout.LayoutParams(dp(28), dp(36)).apply { rightMargin = dp(2) })
        val moreBtn = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER; isFocusable = true; alpha = 0.78f; contentDescription = tr("更多操作", "More") }
        row.addView(moreBtn, LinearLayout.LayoutParams(dp(36), dp(36)))
        row.tag = QueueRowHolder(coverBtn, cover, stateIv, mainArea, t1, t2, vipTv, dragIv, moreBtn)
        return row
    }

    private fun bindQueueRow(row: LinearLayout, position: Int, visPos: Int, item: TrackItem) {
        val h = row.tag as QueueRowHolder
        h.visPos = visPos
        val active = position == engine.currentIndex
        val keyDragging = visPos == keyDragVisPos
        val wantRowBg = when { position == dragQueueIdx -> th.cardHover; keyDragging || active -> th.accentSoft; else -> Color.TRANSPARENT }
        if (h.rowBg != wantRowBg) { h.rowBg = wantRowBg; row.background = roundRect(wantRowBg, dp(14)) }
        row.alpha = if (position == dragQueueIdx) 0.28f else 1f

        val canDrag = cachedVisibleQueueIndices.size > 1
        h.dragIv.visibility = if (canDrag) View.VISIBLE else View.GONE
        if (h.focusAccent != th.accent) {
            h.focusAccent = th.accent
            h.coverBtn.foreground = focusRingBg(Color.TRANSPARENT, dp(10), th.accent)
            h.mainArea.background = focusRingBg(Color.TRANSPARENT, dp(10), th.accent)
        }
        val dragKey = (if (keyDragging) th.accent else th.text3) xor (th.accent shl 1) xor (if (keyDragging) 0x55 else 0)
        if (h.dragKey != dragKey) {
            h.dragKey = dragKey
            h.dragIv.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.DRAG_HANDLE, if (keyDragging) th.accent else th.text3, dp(15)))
            h.dragIv.background = focusRingBg(if (keyDragging) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
        }
        h.coverBtn.setOnClickListener {
            if (position == engine.currentIndex) engine.togglePlayPause() else engine.playIndex(position)
        }
        h.mainArea.setOnClickListener {
            if (position == engine.currentIndex) {
                if (engine.isPlaying || engine.isBuffering) { if (!isThreeColLayout) switchPanel(0) } else engine.resume()
            } else engine.playIndex(position)
        }
        h.dragIv.setOnClickListener {
            if (cachedVisibleQueueIndices.size <= 1) return@setOnClickListener
            keyDragVisPos = if (keyDragVisPos == visPos) -1 else visPos
            it.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
            queueAdapter.notifyDataSetChanged()
            focusQueueChildBeforeDraw(visPos, 2)
        }
        h.dragIv.setOnTouchListener { v, ev ->
            when (ev.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> {
                    clearQueueDrag(); dragQueueIdx = position; dragOverIdx = position
                    queueList.getLocationOnScreen(queueListLoc)
                    dragGrabOffsetY = (ev.rawY - queueListLoc[1]) - row.top
                    if (row.width > 0 && row.height > 0) {
                        val bmp = android.graphics.Bitmap.createBitmap(row.width, row.height, android.graphics.Bitmap.Config.ARGB_8888)
                        row.draw(android.graphics.Canvas(bmp)); dragGhostBmp = bmp
                        queueDragGhost.setImageBitmap(bmp)
                        queueDragGhost.background = cardBorderBg(th.card, th.lineStrong, dp(14))
                        queueDragGhost.layoutParams = FrameLayout.LayoutParams(row.width, row.height, Gravity.TOP or Gravity.START).apply { leftMargin = row.left }
                        queueDragGhost.translationY = row.top.toFloat(); queueDragGhost.visibility = View.VISIBLE
                    }
                    queueList.requestDisallowInterceptTouchEvent(true)
                    h.rowBg = th.cardHover; row.background = roundRect(th.cardHover, dp(14)); row.alpha = 0.28f
                    v.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS); true
                }
                android.view.MotionEvent.ACTION_MOVE -> {
                    if (dragQueueIdx < 0) return@setOnTouchListener false
                    queueList.getLocationOnScreen(queueListLoc)
                    val rawY = ev.rawY - queueListLoc[1]; val y = rawY.toInt()
                    if (queueDragGhost.visibility == View.VISIBLE) {
                        val ghostH = queueDragGhost.height.takeIf { it > 0 } ?: row.height
                        queueDragGhost.translationY = (rawY - dragGrabOffsetY).coerceIn(0f, (queueCard.height - ghostH).coerceAtLeast(0).toFloat())
                    }
                    if (y < dp(36)) queueList.scrollListBy(-dp(8)) else if (y > queueList.height - dp(36)) queueList.scrollListBy(dp(8))
                    var visTarget = queueList.pointToPosition(queueList.width / 2, y.coerceIn(0, (queueList.height - 1).coerceAtLeast(0)))
                    if (visTarget == android.widget.AdapterView.INVALID_POSITION && cachedVisibleQueueIndices.isNotEmpty() && queueList.childCount > 0) {
                        if (y >= queueList.getChildAt(queueList.childCount - 1).bottom) visTarget = cachedVisibleQueueIndices.lastIndex
                    }
                    if (visTarget in cachedVisibleQueueIndices.indices) {
                        val realTarget = cachedVisibleQueueIndices[visTarget]; dragOverIdx = realTarget
                        val child = queueList.getChildAt(visTarget - queueList.firstVisiblePosition)
                        if (realTarget == dragQueueIdx || child == null) queueDropLine.visibility = View.GONE
                        else {
                            val lineY = if (realTarget > dragQueueIdx) child.bottom else child.top
                            queueDropLine.translationY = lineY.toFloat().coerceIn(0f, (queueList.height - dp(3)).coerceAtLeast(0).toFloat())
                            queueDropLine.visibility = View.VISIBLE
                        }
                    }
                    true
                }
                android.view.MotionEvent.ACTION_UP, android.view.MotionEvent.ACTION_CANCEL -> {
                    val from = dragQueueIdx; val to = if (ev.actionMasked == android.view.MotionEvent.ACTION_UP) dragOverIdx else -1
                    clearQueueDrag()
                    if (from in engine.queue.indices && to in engine.queue.indices && from != to) engine.moveQueueItem(from, to)
                    queueAdapter.notifyDataSetChanged(); true
                }
                else -> false
            }
        }

        if (h.coverBg != th.cardHover) { h.coverBg = th.cardHover; h.cover.background = roundRect(th.cardHover, dp(10)) }
        val fbKind = when (item.kind) { "podcast" -> MuzikoIcons.Kind.PODCAST; "radio" -> MuzikoIcons.Kind.RADIO; else -> MuzikoIcons.Kind.LIBRARY }
        ImageLoader.loadWithFallback(item.pic, h.cover, { MuzikoIcons.drawable(fbKind, th.text3, dp(18)) })
        val wantState = if (!active) 0 else if (engine.isPlaying || engine.isBuffering) 2 else 1
        if (h.stateKey != wantState) {
            h.stateKey = wantState
            if (wantState == 0) h.stateIv.visibility = View.GONE
            else {
                h.stateIv.visibility = View.VISIBLE
                h.stateIv.setImageDrawable(MuzikoIcons.drawable(if (wantState == 2) MuzikoIcons.Kind.PAUSE else MuzikoIcons.Kind.PLAY, 0xFFFFFFFF.toInt(), dp(16)))
            }
        }

        h.t1.text = item.title; h.t1.setTextColor(if (active) th.accent else th.text); h.t1.typeface = if (active) MUZIKO_MEDIUM_TYPEFACE else Typeface.DEFAULT
        val played = item.kind == "podcast" && cachedPlayedKeys.contains(item.key)
        h.t2.text = if (played) "${item.subtitle} · ${tr("已听", "Played")}" else item.subtitle
        h.t2.setTextColor(th.text2)

        if (item.vipTag.isNotEmpty()) {
            val unlocked = isVipUnlocked(item)
            h.vipTv.visibility = View.VISIBLE; h.vipTv.text = item.vipTag
            val vipBg = if (unlocked) Color.argb(40, 245, 158, 11) else th.line
            h.vipTv.setTextColor(if (unlocked) Color.parseColor(if (th.isDark) "#FBBF24" else "#B45309") else th.text3)
            if (h.vipBg != vipBg) { h.vipBg = vipBg; h.vipTv.background = roundRect(vipBg, dp(6)) }
        } else h.vipTv.visibility = View.GONE

        val moreKey = th.text3 xor (th.accent shl 1)
        if (h.moreColor != moreKey) {
            h.moreColor = moreKey
            h.moreBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MORE, th.text3, dp(16)))
            h.moreBtn.background = focusRingBg(Color.TRANSPARENT, dp(18), th.accent)
        }
        h.moreBtn.setOnClickListener { onQueueItemLongClick?.invoke(it, position) ?: (onRemoveFromQueue ?: engine::removeFromQueue)(position) }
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

    private fun centerQueueOnCurrent(instant: Boolean = true) {
        val visPos = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
        if (visPos < 0) return
        val apply = {
            val usableH = (queueList.height - queueList.paddingTop - queueList.paddingBottom).coerceAtLeast(dp(120))
            val offset = (usableH / 2 - dp(30)).coerceAtLeast(0)
            if (instant) queueList.setSelectionFromTop(visPos, offset)
            else queueList.smoothScrollToPositionFromTop(visPos, offset, 260)
        }
        if (instant && queueList.height > 0) apply() else queueList.post(apply)
    }

    private fun toggleQueueLocateOrTop() {
        if (cachedVisibleQueueIndices.isEmpty()) return
        val visPos = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
        val first = queueList.firstVisiblePosition; val last = queueList.lastVisiblePosition
        val row = if (visPos in first..last) queueList.getChildAt(visPos - first) else null
        val curFullyVis = row != null && row.top >= queueList.paddingTop - dp(2) && row.bottom <= queueList.height - queueList.paddingBottom + dp(2)
        if (visPos >= 0 && !curFullyVis) {
            centerQueueOnCurrent(instant = false)
        } else if (first > 0 || (queueList.childCount > 0 && queueList.getChildAt(0).top < queueList.paddingTop - dp(4))) {
            queueList.smoothScrollToPosition(0)
        }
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
                    cur == null -> { lyricEmptyTitle.text = tr("未在播放", "Not Playing"); lyricEmptySub.text = tr("从曲库、发现、播客或电台挑选内容开始聆听", "Pick a track, podcast, or radio station to start") }
                    cur.kind == "radio" -> { lyricEmptyTitle.text = tr("网络电台直播中", "Live Radio Stream"); lyricEmptySub.text = if (cur.category.isNotEmpty()) tr("${cur.category} · 实时音频流，无需歌词同步", "${cur.category} · Live audio stream") else tr("实时音频流，无需歌词同步", "Live audio stream") }
                    cur.kind == "podcast" -> { lyricEmptyTitle.text = tr("播客收听中", "Listening to Podcast"); lyricEmptySub.text = tr("自动记录收听进度，下次打开可断点续播", "Progress is saved automatically for resuming") }
                    cur.album.isNotEmpty() -> { lyricEmptyTitle.text = tr("暂无同步歌词", "No Synced Lyrics"); lyricEmptySub.text = tr("专辑：${cur.album}", "Album: ${cur.album}") }
                    else -> { lyricEmptyTitle.text = tr("暂无同步歌词", "No Synced Lyrics"); lyricEmptySub.text = tr("纯音乐或当前曲目暂未收录歌词", "Instrumental or no lyrics available") }
                }
            }
        }
    }

    private fun scrollToActiveLyric(force: Boolean = false, instant: Boolean = false) {
        if (!isLyricsVisible || engine.lyrics.isEmpty()) return
        val idx = engine.activeLyricIndex()
        if (idx < 0 || (!force && idx == lastScrolledLyricIdx) || (!force && System.currentTimeMillis() < lyricUserScrollUntilMs)) return
        lastScrolledLyricIdx = idx
        lyricList.post {
            val usableH = (lyricList.height - lyricList.paddingTop - lyricList.paddingBottom).coerceAtLeast(dp(120))
            val offset = (usableH / 2 - dp(24)).coerceAtLeast(0)
            if (instant) lyricList.setSelectionFromTop(idx, offset)
            else lyricList.smoothScrollToPositionFromTop(idx, offset, 260)
        }
    }

    private fun isDescendantOf(child: View, ancestor: View): Boolean {
        var cur: View? = child
        while (cur != null) {
            if (cur === ancestor) return true
            cur = cur.parent as? View
        }
        return false
    }

    private fun moveFocusInGroup(views: List<View>, cur: View, forward: Boolean): Boolean {
        val idx = views.indexOf(cur)
        if (idx < 0) return false
        val next = idx + if (forward) 1 else -1
        return if (next in views.indices) views[next].requestFocus() else false
    }

    private fun focusTopBar(preferQueue: Boolean = false): Boolean {
        if (preferQueue && tabQueueBtn.isShown && tabQueueBtn.isFocusable && tabQueueBtn.requestFocus()) return true
        val activeSeg = when {
            !hasSplitLyrics && activePanel == 0 -> tabNowBtn
            activePanel == 1 -> tabQueueBtn
            else -> tabLyricBtn
        }
        if (activeSeg.isShown && activeSeg.isFocusable && activeSeg.requestFocus()) return true
        return topBar.collectFocusables().firstOrNull()?.requestFocus() == true
    }

    private fun focusLeftColumn(preferBottom: Boolean = false, fromRight: Boolean = false): Boolean {
        val r2 = if (::deckRow2.isInitialized && deckRow2.isShown) deckRow2.collectFocusables() else emptyList()
        val r1 = if (::deckRow1.isInitialized && deckRow1.isShown) deckRow1.collectFocusables() else emptyList()
        val cover = if (::coverBox.isInitialized && coverBox.isShown && coverBox.isFocusable) coverBox else null
        val pick: (List<View>) -> View? = { if (fromRight) it.lastOrNull() else it.firstOrNull() }
        val order = if (preferBottom) listOfNotNull(pick(r2), pick(r1), cover)
            else listOfNotNull(pick(r1), pick(r2), cover)
        return order.any { it.requestFocus() }
    }

    private fun focusLyricList(fromBottom: Boolean = false): Boolean {
        if (!isLyricsVisible || !::lyricList.isInitialized || !lyricList.isShown || engine.lyrics.isEmpty()) return false
        val target = if (fromBottom) engine.lyrics.lastIndex else activeLyricIdx.coerceIn(0, engine.lyrics.lastIndex)
        if (target !in lyricList.firstVisiblePosition..lyricList.lastVisiblePosition) {
            lyricList.setSelection(target)
        } else if (lyricList.selectedItemPosition !in 0..engine.lyrics.lastIndex) {
            val offset = lyricList.getChildAt(target - lyricList.firstVisiblePosition)?.top ?: lyricList.paddingTop
            lyricList.setSelectionFromTop(target, offset)
        }
        return lyricList.requestFocus()
    }

    private fun focusQueueRow(
        visPos: Int = cachedVisibleQueueIndices.indexOf(engine.currentIndex).coerceAtLeast(0),
        childIdx: Int = 1
    ): Boolean {
        if (cachedVisibleQueueIndices.isEmpty()) return false
        val target = visPos.coerceIn(0, cachedVisibleQueueIndices.lastIndex)
        val first = queueList.firstVisiblePosition; val last = queueList.lastVisiblePosition
        val row = if (last >= first && target in first..last) queueList.getChildAt(target - first) as? ViewGroup else null
        val fullyVisible = row != null && queueList.height > 0 && row.top >= queueList.paddingTop && row.bottom <= queueList.height - queueList.paddingBottom
        val wantChild = if (fullyVisible) (row?.getChildAt(childIdx)?.takeIf { it.isShown && it.isFocusable } ?: row?.getChildAt(1) ?: row?.getChildAt(0)) else null
        if (wantChild != null && wantChild.isAttachedToWindow && wantChild.requestFocus()) return true
        if (!fullyVisible) {
            val rowH = row?.height?.takeIf { it > 0 } ?: dp(58)
            val usableH = (queueList.height - queueList.paddingTop - queueList.paddingBottom).coerceAtLeast(dp(120))
            val topOffset = when {
                last < first || (target > last + 1) || (target < first - 1) -> (usableH / 2 - dp(30)).coerceAtLeast(queueList.paddingTop)
                target > last || (row != null && row.bottom > queueList.height - queueList.paddingBottom) ->
                    (queueList.height - queueList.paddingBottom - rowH).coerceAtLeast(queueList.paddingTop)
                else -> queueList.paddingTop
            }
            queueList.setSelectionFromTop(target, topOffset)
        }
        focusQueueChildBeforeDraw(target, childIdx)
        return true
    }

    private fun focusActivePanel() {
        if (!isThreeColLayout && activePanel == 1) {
            if (!focusQueueRow()) focusTopBar(preferQueue = true)
            return
        }
        if (!hasSplitLyrics && activePanel == 2) {
            if (!focusLyricList() && !focusLeftColumn()) focusTopBar()
            return
        }
        if (coverBox.isShown && coverBox.isFocusable && coverBox.requestFocus()) return
        if (!focusLyricList() && !(isQueueVisible && focusQueueRow()) && !focusLeftColumn()) focusTopBar()
    }

    private fun findVisibleQueuePos(fromBottom: Boolean): Int {
        if (cachedVisibleQueueIndices.isEmpty() || queueList.childCount <= 0) return -1
        val safeTop = queueList.paddingTop
        val safeBot = (queueList.height - queueList.paddingBottom).coerceAtLeast(safeTop + dp(56))
        val first = queueList.firstVisiblePosition
        val range = if (fromBottom) (queueList.childCount - 1) downTo 0 else 0 until queueList.childCount
        for (i in range) {
            val v = queueList.getChildAt(i) ?: continue
            if (v.top >= safeTop && v.bottom <= safeBot) return (first + i).coerceIn(0, cachedVisibleQueueIndices.lastIndex)
        }
        for (i in range) {
            val v = queueList.getChildAt(i) ?: continue
            if (v.bottom > safeTop + dp(8) && v.top < safeBot - dp(8)) return (first + i).coerceIn(0, cachedVisibleQueueIndices.lastIndex)
        }
        return (if (fromBottom) queueList.lastVisiblePosition else first).coerceIn(0, cachedVisibleQueueIndices.lastIndex)
    }

    fun focusFromDock(): Boolean {
        if (!isShowing || !::rootView.isInitialized) return false
        if (!isThreeColLayout && activePanel == 1) {
            val lastVis = findVisibleQueuePos(fromBottom = true)
            if (lastVis >= 0 && focusQueueRow(lastVis)) return true
            return focusTopBar(preferQueue = true)
        }
        if (focusLeftColumn(preferBottom = true)) return true
        if (focusLyricList(fromBottom = true)) return true
        if (isQueueVisible) {
            val lastVis = findVisibleQueuePos(fromBottom = true)
            if (lastVis >= 0 && focusQueueRow(lastVis)) return true
        }
        return focusTopBar()
    }

    private fun switchPanel(idx: Int, animate: Boolean = true) {
        clearQueueDrag()
        val clamped = when {
            isThreeColLayout -> 0
            hasSplitLyrics -> if (idx == 1) 1 else 2
            else -> when (idx) { 1 -> 1; 2 -> 2; else -> 0 }
        }
        val changed = clamped != activePanel
        if (animate && !changed && !isThreeColLayout) {
            when (clamped) {
                0 -> leftScroll?.smoothScrollTo(0, 0)
                1 -> toggleQueueLocateOrTop()
                2 -> { lyricUserScrollUntilMs = 0L; scrollToActiveLyric(force = true, instant = false) }
            }
            return
        }
        val prevFocus = if (::rootView.isInitialized) rootView.findFocus() else null
        val prevPanel = activePanel
        activePanel = clamped
        val reduceMotion = android.provider.Settings.Global.getFloat(
            ctx.contentResolver,
            android.provider.Settings.Global.ANIMATOR_DURATION_SCALE,
            1f
        ) <= 0f
        if (animate && !reduceMotion && changed && ::bodyFrame.isInitialized && !isThreeColLayout) {
            TransitionManager.beginDelayedTransition(bodyFrame, Fade().apply {
                duration = 160L
                when {
                    hasSplitLyrics -> { addTarget(lyricContainer); addTarget(queuePanel) }
                    prevPanel == 1 || clamped == 1 -> { addTarget(nowPlayingPanel); addTarget(queuePanel) }
                    else -> { addTarget(lyricContainer); if (::coverBox.isInitialized) addTarget(coverBox) }
                }
            })
        }
        when {
            isThreeColLayout -> { nowPlayingPanel.visibility = View.VISIBLE; lyricContainer.visibility = View.VISIBLE; queuePanel.visibility = View.VISIBLE }
            hasSplitLyrics -> { nowPlayingPanel.visibility = View.VISIBLE; lyricContainer.visibility = if (clamped != 1) View.VISIBLE else View.GONE; queuePanel.visibility = if (clamped == 1) View.VISIBLE else View.GONE }
            else -> { nowPlayingPanel.visibility = if (clamped != 1) View.VISIBLE else View.GONE; queuePanel.visibility = if (clamped == 1) View.VISIBLE else View.GONE }
        }
        if (isLyricsVisible) lastScrolledLyricIdx = engine.activeLyricIndex()
        if (animate) updateSegTabs() else applyTheme()
        refresh()
        onPanelChanged?.invoke()
        if (prevFocus != null && (!prevFocus.isShown || !prevFocus.isFocusable)) focusActivePanel()
        if (isLyricsVisible) scrollToActiveLyric(force = true, instant = true)
        if (isQueueVisible && !hasCenteredQueue && cachedVisibleQueueIndices.isNotEmpty()) {
            hasCenteredQueue = true; centerQueueOnCurrent(instant = true)
        }
    }

    private fun updateSegTabs() {
        val t = th
        segWrap.alpha = if (isThreeColLayout) 0.72f else 1f
        ctx.styleSegTab(tabNowBtn, !hasSplitLyrics && activePanel == 0, t, locked = isThreeColLayout)
        ctx.styleSegTab(tabLyricBtn, (hasSplitLyrics && activePanel != 1) || (!hasSplitLyrics && activePanel == 2), t, locked = isThreeColLayout)
        ctx.styleSegTab(tabQueueBtn, activePanel == 1, t, locked = isThreeColLayout)
    }

    private fun applyTheme() {
        val t = th
        rootView.background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM, intArrayOf(t.card, t.bg))
        brandBox.background = focusRingBg(Color.TRANSPARENT, dp(15), t.accent)
        logoBadge.background = cardBorderBg(t.card, t.line, dp(11))
        logoBadge.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BRAND, t.accent, dp(26)))
        brandUpdateDot.background = roundRect(t.accent, dp(4))
        brandUpdateDot.visibility = if (hasUpdateBadge()) View.VISIBLE else View.GONE
        brandTitleTv.setTextColor(t.text)

        segWrap.background = roundRect(t.line, dp(999))
        updateSegTabs()

        topMenuBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MENU, t.text2, dp(18)))
        topMenuBtn.background = focusRingBg(t.subtleCircleColor(), dp(20), t.accent)

        coverBox.background = ctx.focusableBorderBg(t.cardHover, t.line, dp(22), t.accent)
        coverBox.foreground = if (!isThreeColLayout) focusRingBg(Color.TRANSPARENT, dp(22), t.accent) else null
        lyricEmptyTitle.setTextColor(t.text2); lyricEmptySub.setTextColor(t.text3)
        titleTv.setTextColor(t.text); subtitleTv.setTextColor(t.text2)

        queueList.selector = ctx.focusableBg(Color.TRANSPARENT, dp(12), t.accent)
        lyricList.selector = ctx.focusableBg(Color.TRANSPARENT, dp(12), t.accent)
        queueDropLine.background = roundRect(t.accent, dp(2))
        queueEmptyTv.setTextColor(t.text3)
        queueEmptyTv.background = cardBorderBg(t.card, t.line, dp(22))

        dlBar.background = cardBorderBg(t.card, t.lineStrong, dp(999))
        dlSpin.indeterminateTintList = android.content.res.ColorStateList.valueOf(t.accent)
        dlProgressView.setBackgroundColor(t.accent)
        dlStatusTv.setTextColor(t.text)
        dlCancelBtn.background = ctx.focusableBorderBg(t.card, t.line, dp(999), t.accent)
        dlCancelBtn.setTextColor(t.danger)
    }

    private fun buildDownloadBar(): FrameLayout {
        val bar = FrameLayout(ctx).apply { clipToOutline = true; elevation = dp(7).toFloat(); visibility = if (dlRunning) View.VISIBLE else View.GONE }
        val row = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(12), dp(6), dp(8), dp(7)) }
        dlSpin = ProgressBar(ctx, null, android.R.attr.progressBarStyleSmall).apply { isIndeterminate = true }
        dlStatusTv = TextView(ctx).apply { text = dlText; textSize = 12.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; fontFeatureSettings = "tnum"; maxLines = 1; minWidth = dp(if (MuzikoL10n.isZh) 86 else 118) }
        dlCancelBtn = TextView(ctx).apply { text = tr("取消", "Cancel"); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; minHeight = dp(28); setPadding(dp(10), 0, dp(10), 0); isFocusable = true; setOnClickListener { onCancelDownload?.invoke() } }
        row.addView(dlSpin, LinearLayout.LayoutParams(dp(14), dp(14)).apply { rightMargin = dp(8) })
        row.addView(dlStatusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
        row.addView(dlCancelBtn)
        bar.addView(row, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        dlProgressView = View(ctx).apply { pivotX = 0f; scaleX = dlProgress.coerceIn(0.06f, 1f) }
        bar.addView(dlProgressView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3), Gravity.BOTTOM))
        return bar
    }

    fun updateDownloadStatus(running: Boolean, text: String, progress: Float) {
        dlRunning = running; dlText = text; dlProgress = progress.coerceIn(0.06f, 1f)
        if (!::dlBar.isInitialized) return
        dlBar.visibility = if (running) View.VISIBLE else View.GONE
        if (running) { dlStatusTv.setTextIf(text); dlProgressView.pivotX = 0f; dlProgressView.animate().scaleX(dlProgress).setDuration(200L).start() }
        else { dlProgressView.animate().cancel(); dlProgressView.scaleX = 0.06f }
    }

    private fun syncActionDeck(showPl: Boolean, canDl: Boolean, canDel: Boolean, showInfo: Boolean, missLoop: Boolean, missSpeed: Boolean, missSleep: Boolean) {
        val sig = "$showPl|$canDl|$canDel|$showInfo|$missLoop|$missSpeed|$missSleep"
        ifChanged("deckLayout", sig) {
            val primary = ArrayList<View>(5)
            primary.add(tileFav)
            if (showPl) primary.add(tilePlaylist)
            if (canDl) primary.add(tileDownload)
            if (canDel) primary.add(tileDelete)
            if (showInfo) primary.add(tileInfo)
            val overflow = ArrayList<View>(3)
            if (missLoop) overflow.add(tileMode)
            if (missSpeed) overflow.add(tileSpeed)
            if (missSleep) overflow.add(tileSleep)
            // 对齐 iOS 4aa0c870：若 Dock 仅溢出 1 项则并入第一行，>=2 项独立成第二行，0 项隐藏第二行
            val row1 = if (overflow.size == 1) primary + overflow else primary
            val row2 = if (overflow.size >= 2) overflow else emptyList()
            val focusedTile = if (::rootView.isInitialized) rootView.findFocus()?.takeIf { isDescendantOf(it, deckRow1) || isDescendantOf(it, deckRow2) } else null
            deckRow1.removeAllViews(); deckRow2.removeAllViews()
            row1.forEachIndexed { i, v ->
                (v.parent as? ViewGroup)?.removeView(v)
                deckRow1.addView(v, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { if (i > 0) leftMargin = dp(8) })
            }
            deckRow2.visibility = if (row2.isNotEmpty()) View.VISIBLE else View.GONE
            row2.forEachIndexed { i, v ->
                (v.parent as? ViewGroup)?.removeView(v)
                deckRow2.addView(v, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { if (i > 0) leftMargin = dp(8) })
            }
            if (focusedTile != null) {
                if (focusedTile.parent != null && focusedTile.isShown && focusedTile.isFocusable) focusedTile.requestFocus()
                else if (!focusLeftColumn()) focusTopBar()
            }
        }
    }

    fun refresh() {
        val t = engine.currentTrack
        val curKey = t?.key.orEmpty()
        if (curKey != lastTrackKey) { lastTrackKey = curKey; lastScrolledLyricIdx = -1; lyricUserScrollUntilMs = 0L }
        val qTot = engine.queue.size
        val qCnt = if (qTot > 0 && engine.currentIndex in engine.queue.indices) "${engine.currentIndex + 1}/$qTot" else "$qTot"
        tabQueueBtn.setTextIf(tr("队列 ($qCnt)", "Queue ($qCnt)"))
        titleTv.setTextIf(t?.title ?: tr("未在播放", "Not Playing"))
        subtitleTv.setTextIf(t?.let { it.playerSubtitle + if (engine.isProxied) " · ${tr("代理", "Proxy")}" else "" } ?: tr("选择曲目、播客或电台开始聆听", "Pick a track, podcast, or radio station"))
        brandUpdateDot.visibility = if (hasUpdateBadge()) View.VISIBLE else View.GONE

        val metaSig = "$curKey|${t?.pic.orEmpty()}|${engine.audioQuality.name}|${th.id}"
        if (metaSig != lastMetaSig) {
            lastMetaSig = metaSig
            metaTagsRow.removeAllViews()
            val tags = buildList {
                if (t == null) return@buildList
                when (t.kind) {
                    "radio" -> { add(tr("网络电台", "Radio")); if (t.category.isNotEmpty()) add(t.category); add(tr("实时直播", "Live")) }
                    "podcast" -> { add(tr("播客节目", "Podcast")); if (t.duration.isNotEmpty()) add(t.duration) }
                    "library" -> { add(tr("曲库", "Library")); if (t.dir.isNotEmpty()) add(t.dir) }
                    else -> { add(if (t.source.isNotEmpty()) TrackItem.providerName(t.source) else tr("音乐", "Music")); add(engine.audioQuality.label); if (t.vipTag.isNotEmpty()) add(t.vipTag) }
                }
            }.take(3)
            for ((idx, tag) in tags.withIndex()) {
                metaTagsRow.addView(TextView(ctx).apply {
                    text = tag; textSize = 11f; setTypeface(null, Typeface.BOLD); setTextColor(th.text2)
                    background = roundRect(th.line, dp(6)); setPadding(dp(7), dp(2), dp(7), dp(2))
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { if (idx > 0) leftMargin = dp(6) })
            }
            val coverFb = when (t?.kind) { "podcast" -> MuzikoIcons.Kind.PODCAST; "radio" -> MuzikoIcons.Kind.RADIO; else -> MuzikoIcons.Kind.LIBRARY }
            ImageLoader.loadWithFallback(t?.pic, coverImg, { MuzikoIcons.drawable(coverFb, th.text3, dp(56)) }, highRes = true)
        }

        val hasTrack = t != null
        val fav = hasTrack && isFavorite(t!!)
        val canDownload = t?.isDownloadable == true && onDownload != null
        val canDeleteLocal = !canDownload && t?.kind == "library" && t.localFile.isNotEmpty() && onDeleteLocal != null
        val showInfo = onShowTrackInfo != null
        val canPl = hasTrack && t!!.kind != "radio"
        val (missLoop, missSpeed, missSleep) = dockOverflowProvider()
        syncActionDeck(!hasTrack || canPl, canDownload, canDeleteLocal, showInfo, missLoop, missSpeed, missSleep)

        val live = t?.isLive == true
        val showPause = engine.isPlaying || engine.isBuffering
        val hadCoverScale = "coverScale" in renderSigs
        ifChanged("coverScale", "$showPause") {
            val s = if (showPause) 1f else 0.94f
            coverBox.animate().cancel()
            if (hadCoverScale) coverBox.animate().scaleX(s).scaleY(s).setDuration(360L).setInterpolator(coverEase).start()
            else { coverBox.scaleX = s; coverBox.scaleY = s }
        }
        var lostTileFocus = false
        fun setDim(v: View, enabled: Boolean) {
            if (!enabled && v.hasFocus()) lostTileFocus = true
            v.isEnabled = enabled; v.isFocusable = enabled; v.alpha = if (enabled) 1f else 0.38f
        }
        setDim(tileFav, hasTrack); setDim(tileInfo, hasTrack); setDim(tilePlaylist, canPl)

        val modeActive = engine.playMode != PlayMode.LIST
        val modeIconKind = when (engine.playMode) {
            PlayMode.SINGLE -> MuzikoIcons.Kind.MODE_SINGLE; PlayMode.SHUFFLE -> MuzikoIcons.Kind.MODE_SHUFFLE
            PlayMode.ORDER -> MuzikoIcons.Kind.MODE_ORDER; else -> MuzikoIcons.Kind.MODE_LIST
        }
        val themeSig = "${th.accent}|${th.card}|${th.line}|${th.text2}|${th.danger}"
        ifChanged("fav", "$fav|$themeSig") {
            tileFavLabel.text = tr("收藏", if (fav) "Unlike" else "Like")
            styleTile(tileFav, tileFavIcon, if (fav) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE, tileFavLabel, fav)
        }
        ifChanged("dl", themeSig) { styleTile(tileDownload, tileDownloadIcon, MuzikoIcons.Kind.DOWNLOAD, tileDownloadLabel, false) }
        ifChanged("del", themeSig) {
            tileDelete.background = ctx.focusableBorderBg(th.card, th.line, dp(14), th.accent)
            tileDeleteIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.TRASH, th.danger, dp(16)))
            tileDeleteLabel.setTextColor(th.danger)
        }
        ifChanged("info", themeSig) { styleTile(tileInfo, tileInfoIcon, MuzikoIcons.Kind.INFO, tileInfoLabel, false) }
        ifChanged("mode", "$modeIconKind|$modeActive|$themeSig") {
            tileModeLabel.text = engine.playMode.label
            styleTile(tileMode, tileModeIcon, modeIconKind, tileModeLabel, modeActive)
        }
        val speedActive = !live && kotlin.math.abs(engine.playbackSpeed - 1.0f) > 0.05f
        val speedTxt = if (live) "1.0x" else "${engine.playbackSpeed}x"
        setDim(tileSpeed, !live)
        if (lostTileFocus && !focusLeftColumn()) focusTopBar()
        ifChanged("speed", "$speedTxt|$speedActive|$live|$themeSig") {
            tileSpeedLabel.text = speedTxt
            styleTile(tileSpeed, tileSpeedIcon, MuzikoIcons.Kind.SPEED, tileSpeedLabel, speedActive)
        }
        updateSleepTile()
        ifChanged("pl", themeSig) { styleTile(tilePlaylist, tilePlaylistIcon, MuzikoIcons.Kind.PLAYLIST_ADD, tilePlaylistLabel, false) }

        val qSize = engine.queue.size
        if (qSize == 0 && queuePanel.hasFocus()) focusTopBar(preferQueue = true)
        if (qSize > 0) {
            val store = UserStore.get(ctx)
            val podFeed = queuePodcastFeed()
            if (podFeed == null) podcastUnheardOnly = false
            rebuildVisibleQueueIndices(podFeed, if (podFeed != null) store.getPlayedKeys() else null)
        } else cachedVisibleQueueIndices = emptyList()
        queueEmptyTv.visibility = if (qSize == 0) View.VISIBLE else View.GONE
        queueList.visibility = if (qSize == 0) View.GONE else View.VISIBLE

        updateLyricsVisibility()
        if (isLyricsVisible) {
            activeLyricIdx = engine.activeLyricIndex()
            ifChanged("lyric", "${engine.playSeq}|${engine.lyrics.size}|$activeLyricIdx|${th.accent}|${th.text}|${th.text2}") {
                lyricAdapter.notifyDataSetChanged(); scrollToActiveLyric()
            }
        }
        if (isQueueVisible) {
            val favVer = UserStore.get(ctx).playlistVersion
            ifChanged("queue", "${engine.queueVersion}|${engine.currentIndex}|${engine.isPlaying}|${engine.isBuffering}|$podcastUnheardOnly|$favVer|${th.accent}|${th.card}|${th.text}") {
                val focusedInQueue = rootView.findFocus()?.takeIf { isDescendantOf(it, queueList) }
                val savedFocus = if (keyDragVisPos >= 0) keyDragVisPos to 2 else focusedInQueue?.let { findQueueRowHolder(it) }
                queueAdapter.notifyDataSetChanged()
                if (savedFocus != null && cachedVisibleQueueIndices.isNotEmpty()) {
                    focusQueueChildBeforeDraw(savedFocus.first.coerceIn(0, cachedVisibleQueueIndices.lastIndex), savedFocus.second)
                }
                if (!hasCenteredQueue && cachedVisibleQueueIndices.isNotEmpty()) {
                    hasCenteredQueue = true; centerQueueOnCurrent(instant = true)
                }
            }
        }
    }

    private fun updateSleepTile() {
        val remainSec = if (engine.sleepTimerMinutes > 0 && engine.sleepTimerEndMs > 0L) ((engine.sleepTimerEndMs - System.currentTimeMillis() + 999L) / 1000L).toInt().coerceAtLeast(0) else 0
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
        val icon = ImageView(ctx).apply { scaleType = ImageView.ScaleType.CENTER }
        val label = TextView(ctx).apply { text = labelText; textSize = 11f; maxLines = 1; gravity = Gravity.CENTER }
        val box = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; isFocusable = true; minimumHeight = dp(52)
            setPadding(dp(4), dp(7), dp(4), dp(7))
            addView(icon, LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(label, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
            setOnClickListener { onClick() }
        }
        return Triple(box, icon, label)
    }

    private fun segButton(label: String, onClick: () -> Unit) =
        ctx.segTabButton(label, padHDp = if (!hasSplitLyrics || isThreeColLayout) 12 else 16, onClick = onClick).apply { minHeight = dp(32) }

    private fun openTopMenu(anchor: View) {
        val entries = ArrayList<DropEntry>()
        if (isQueueVisible && engine.queue.isNotEmpty()) {
            val store = UserStore.get(ctx)
            val podFeed = queuePodcastFeed()
            if (podFeed != null) {
                val playedKeys = store.getPlayedKeys()
                val hasMix = podcastUnheardOnly || (engine.queue.any { it.kind == "podcast" && playedKeys.contains(it.key) } && engine.queue.any { it.kind == "podcast" && !playedKeys.contains(it.key) })
                if (hasMix) entries.add(DropEntry(if (podcastUnheardOnly) tr("显示全部", "Show") else tr("只看未听", "Unheard"), icon = MuzikoIcons.Kind.PODCAST) {
                    podcastUnheardOnly = !podcastUnheardOnly; refresh()
                })
                val subbed = store.isPodcastSubscribed(podFeed.url)
                entries.add(DropEntry(if (subbed) tr("取消订阅", "Unfollow") else tr("订阅频道", "Follow"), icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE) {
                    store.togglePodcastSub(podFeed).onSuccess { added ->
                        onToast(if (added) tr("已订阅：${podFeed.name}", "Followed: ${podFeed.name}") else tr("已取消订阅：${podFeed.name}", "Unfollowed: ${podFeed.name}"))
                        refresh()
                    }
                })
            } else if (onSaveQueuePlaylist != null && engine.queue.any { it.kind != "radio" && it.kind != "podcast" }) {
                entries.add(DropEntry(tr("存为歌单", "Save"), icon = MuzikoIcons.Kind.PLAYLIST_ADD) { onSaveQueuePlaylist.invoke() })
            }
            if (onBatchDownloadQueue != null && engine.queue.any { it.isDownloadable }) {
                entries.add(DropEntry(tr("下载全部", "Download"), icon = MuzikoIcons.Kind.DOWNLOAD) { onBatchDownloadQueue.invoke() })
            }
            if (entries.isNotEmpty() && (engine.currentIndex in engine.queue.indices || engine.queue.size > 1)) entries.add(DropEntry("", isDivider = true))
            if (engine.currentIndex in engine.queue.indices) {
                entries.add(DropEntry(tr("定位当前", "Locate"), icon = MuzikoIcons.Kind.PLAY) {
                    val visPos = cachedVisibleQueueIndices.indexOf(engine.currentIndex)
                    if (visPos >= 0) { if (!rootView.isInTouchMode || ctx.isTelevision()) focusQueueRow(visPos) else centerQueueOnCurrent(instant = false) }
                })
            }
            if (engine.queue.size > 1) {
                entries.add(DropEntry(tr("打乱队列", "Shuffle"), icon = MuzikoIcons.Kind.MODE_SHUFFLE) {
                    if (engine.shuffleQueue()) { onSortQueue?.invoke(""); queueList.setSelection(0); onToast(tr("已随机打乱待播队列", "Queue shuffled")) }
                })
                if (onSortQueue != null) {
                    val cur = queueSortMode()
                    entries.add(DropEntry(sortLabel(cur), icon = MuzikoIcons.Kind.FILTER) { onSortQueue.invoke(nextSortMode(cur, allowDefault = false)) })
                }
            }
            if (entries.isNotEmpty()) entries.add(DropEntry("", isDivider = true))
            entries.add(DropEntry(tr("清空队列", "Clear"), destructive = true, icon = MuzikoIcons.Kind.TRASH) {
                if (topMenuBtn.isFocused) tabQueueBtn.requestFocus()
                engine.clearQueue(); onQueueCleared?.invoke(); onToast(tr("已清空播放队列", "Queue cleared"))
            })
            entries.add(DropEntry("", isDivider = true))
        }
        entries.addAll(globalMenuEntries())
        onShowDropdown(anchor, entries)
    }

    private fun focusRingBg(color: Int, radius: Int, strokeColor: Int) = ctx.focusableBg(color, radius, strokeColor)
    private fun cardBorderBg(fillColor: Int, strokeColor: Int, radius: Int) = ctx.cardBorderBg(fillColor, strokeColor, radius)
    private fun dp(v: Int): Int = ctx.dp(v)

    private fun findQueueRowHolder(view: View): Pair<Int, Int>? {
        var p: View? = view
        while (p != null && p !== queueList) {
            val h = p.tag as? QueueRowHolder
            if (h != null && h.visPos >= 0) {
                val cIdx = when {
                    view === h.coverBtn -> 0
                    view === h.dragIv -> 2
                    view === h.moreBtn -> 3
                    else -> 1
                }
                return h.visPos to cIdx
            }
            p = p.parent as? View
        }
        return null
    }

    fun handleDispatchKeyEvent(event: KeyEvent, onMoveToDock: () -> Boolean): Boolean {
        if (event.action != KeyEvent.ACTION_DOWN || !::rootView.isInitialized) return false
        val code = event.keyCode
        val isDpad = code == KeyEvent.KEYCODE_DPAD_UP || code == KeyEvent.KEYCODE_DPAD_DOWN ||
            code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT
        if (!isDpad) return false
        if ((event.metaState and (KeyEvent.META_SHIFT_MASK or KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)) != 0) {
            return false
        }
        val cur = rootView.findFocus() ?: run { focusActivePanel(); return true }

        if (isDescendantOf(cur, topBar)) {
            when (code) {
                KeyEvent.KEYCODE_DPAD_UP -> return true
                KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    moveFocusInGroup(topBar.collectFocusables(), cur, code == KeyEvent.KEYCODE_DPAD_RIGHT)
                    return true
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (dlBar.isShown && dlCancelBtn.isShown && dlCancelBtn.isFocusable) { dlCancelBtn.requestFocus(); return true }
                    if (cur === tabQueueBtn && isQueueVisible && focusQueueRow()) return true
                    if (cur === tabLyricBtn && isLyricsVisible && focusLyricList()) return true
                    if (!isThreeColLayout && activePanel == 1) { if (!focusQueueRow()) onMoveToDock(); return true }
                    if (!hasSplitLyrics && activePanel == 2) { if (!focusLyricList() && !focusLeftColumn()) onMoveToDock(); return true }
                    if (coverBox.isShown && coverBox.isFocusable) { coverBox.requestFocus(); return true }
                    if (!focusLeftColumn() && !focusLyricList() && !(isQueueVisible && focusQueueRow())) onMoveToDock()
                    return true
                }
            }
        }

        if (cur === dlCancelBtn) {
            when (code) {
                KeyEvent.KEYCODE_DPAD_UP -> { focusTopBar(); return true }
                KeyEvent.KEYCODE_DPAD_DOWN -> { focusActivePanel(); return true }
                KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> return true
            }
        }

        if (cur === coverBox) {
            when (code) {
                KeyEvent.KEYCODE_DPAD_UP -> { focusTopBar(); return true }
                KeyEvent.KEYCODE_DPAD_DOWN -> { if (!focusLeftColumn()) onMoveToDock(); return true }
                KeyEvent.KEYCODE_DPAD_LEFT -> return true
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    if (isWideLayout && !(isLyricsVisible && focusLyricList()) && isQueueVisible) focusQueueRow()
                    return true
                }
            }
        }

        if (isDescendantOf(cur, deckRow1) || isDescendantOf(cur, deckRow2)) {
            val inRow2 = isDescendantOf(cur, deckRow2)
            val rowViews = (if (inRow2) deckRow2 else deckRow1).collectFocusables()
            val colIdx = rowViews.indexOf(cur).coerceAtLeast(0)
            when (code) {
                KeyEvent.KEYCODE_DPAD_LEFT -> {
                    if (colIdx > 0) rowViews[colIdx - 1].requestFocus()
                    return true
                }
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    if (colIdx + 1 < rowViews.size) { rowViews[colIdx + 1].requestFocus(); return true }
                    if (isWideLayout && !(isLyricsVisible && focusLyricList()) && isQueueVisible) focusQueueRow()
                    return true
                }
                KeyEvent.KEYCODE_DPAD_UP -> {
                    if (inRow2) {
                        val r1 = deckRow1.collectFocusables()
                        if (r1.isNotEmpty()) { r1[colIdx.coerceAtMost(r1.lastIndex)].requestFocus(); return true }
                    }
                    if (coverBox.isShown && coverBox.isFocusable) { coverBox.requestFocus(); return true }
                    if (!hasSplitLyrics && activePanel == 2 && focusLyricList(fromBottom = true)) return true
                    focusTopBar(); return true
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (!inRow2 && deckRow2.isShown) {
                        val r2 = deckRow2.collectFocusables()
                        if (r2.isNotEmpty()) { r2[colIdx.coerceAtMost(r2.lastIndex)].requestFocus(); return true }
                    }
                    onMoveToDock(); return true
                }
            }
        }

        if (cur === lyricList || isDescendantOf(cur, lyricList)) {
            when (code) {
                KeyEvent.KEYCODE_DPAD_UP -> {
                    if (lyricList.selectedItemPosition <= 0) { focusTopBar(); return true }
                    return false
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (lyricList.selectedItemPosition >= engine.lyrics.lastIndex) {
                        if (!hasSplitLyrics && focusLeftColumn()) return true
                        onMoveToDock(); return true
                    }
                    return false
                }
                KeyEvent.KEYCODE_DPAD_LEFT -> {
                    if (isWideLayout && !focusLeftColumn(fromRight = true)) {
                        if (!(coverBox.isShown && coverBox.isFocusable && coverBox.requestFocus())) focusTopBar()
                    }
                    return true
                }
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    if (!(isThreeColLayout && focusQueueRow())) onMoveToDock()
                    return true
                }
            }
        }

        if (cur === queueList || isDescendantOf(cur, queueList)) {
            val info = findQueueRowHolder(cur)
            if (info == null) {
                if (code == KeyEvent.KEYCODE_DPAD_UP) focusTopBar(preferQueue = true)
                else if (!focusQueueRow()) onMoveToDock()
                return true
            }
            val (visPos, childIdx) = info
            if (keyDragVisPos >= 0 && (visPos != keyDragVisPos || childIdx != 2)) {
                keyDragVisPos = -1; queueAdapter.notifyDataSetChanged()
            }
            val rowVg = queueList.getChildAt(visPos - queueList.firstVisiblePosition) as? ViewGroup
            when (code) {
                KeyEvent.KEYCODE_DPAD_LEFT -> {
                    val wasDragging = keyDragVisPos >= 0
                    if (wasDragging) { keyDragVisPos = -1; queueAdapter.notifyDataSetChanged() }
                    val prev = ((childIdx - 1) downTo 0).firstOrNull { i -> rowVg?.getChildAt(i)?.let { it.isShown && it.isFocusable } == true }
                    if (prev != null) { if (wasDragging) focusQueueChildBeforeDraw(visPos, prev) else focusQueueRow(visPos, prev); return true }
                    if (isThreeColLayout && focusLyricList()) return true
                    if (isWideLayout && (focusLeftColumn(fromRight = true) || (coverBox.isShown && coverBox.isFocusable && coverBox.requestFocus()))) return true
                    return true
                }
                KeyEvent.KEYCODE_DPAD_RIGHT -> {
                    val wasDragging = keyDragVisPos >= 0
                    if (wasDragging) { keyDragVisPos = -1; queueAdapter.notifyDataSetChanged() }
                    val next = ((childIdx + 1)..3).firstOrNull { i -> rowVg?.getChildAt(i)?.let { it.isShown && it.isFocusable } == true }
                    if (next != null) { if (wasDragging) focusQueueChildBeforeDraw(visPos, next) else focusQueueRow(visPos, next) } else onMoveToDock()
                    return true
                }
                KeyEvent.KEYCODE_DPAD_UP -> {
                    if (keyDragVisPos == visPos && childIdx == 2) {
                        if (visPos > 0) {
                            keyDragVisPos = visPos - 1
                            engine.moveQueueItem(cachedVisibleQueueIndices[visPos], cachedVisibleQueueIndices[visPos - 1])
                            focusQueueRow(visPos - 1, 2)
                        }
                        return true
                    }
                    if (visPos > 0) focusQueueRow(visPos - 1, childIdx) else focusTopBar(preferQueue = true)
                    return true
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    if (keyDragVisPos == visPos && childIdx == 2) {
                        if (visPos + 1 < cachedVisibleQueueIndices.size) {
                            keyDragVisPos = visPos + 1
                            engine.moveQueueItem(cachedVisibleQueueIndices[visPos], cachedVisibleQueueIndices[visPos + 1])
                            focusQueueRow(visPos + 1, 2)
                        }
                        return true
                    }
                    if (visPos + 1 < cachedVisibleQueueIndices.size) focusQueueRow(visPos + 1, childIdx) else onMoveToDock()
                    return true
                }
            }
        }

        return false
    }

    fun handleKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        when (keyCode) {
            KeyEvent.KEYCODE_MENU -> { if (isThreeColLayout) topMenuBtn.performClick() else switchPanel(if (activePanel == 1) 0 else 1); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> { engine.togglePlayPause(); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY -> { engine.resume(); return true }
            KeyEvent.KEYCODE_MEDIA_PAUSE, KeyEvent.KEYCODE_MEDIA_STOP -> { engine.pause(); return true }
            KeyEvent.KEYCODE_MEDIA_REWIND -> { engine.seekRelative(if (engine.currentTrack?.kind == "podcast") -15_000 else -5_000); return true }
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { engine.seekRelative(if (engine.currentTrack?.kind == "podcast") 15_000 else 5_000); return true }
            KeyEvent.KEYCODE_MEDIA_NEXT -> { engine.next(userInitiated = true); return true }
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> { engine.previous(); return true }
            KeyEvent.KEYCODE_ESCAPE -> { handleBack(); return true }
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
        return false
    }
}

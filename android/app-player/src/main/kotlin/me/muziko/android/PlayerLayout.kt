package me.muziko.android

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.AbsListView
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.TextView

internal fun PlayerActivity.activeListCols(): Int = listCols

internal fun PlayerActivity.currentListAdapter(): android.widget.ListAdapter? =
    (trackListView.adapter as? android.widget.HeaderViewListAdapter)?.wrappedAdapter ?: trackListView.adapter

internal data class CellFocusInfo(val cell: View, val cellIdx: Int, val rowPos: Int, val colIdx: Int, val subIdx: Int)

internal fun trackCellSubView(cell: View, subIdx: Int): View? {
    val h = cell.tag as? TrackRowHolder ?: return cell.takeIf { it.isShown && it.isFocusable }
    val target: View = when (subIdx) { 0 -> h.coverBtn; 2 -> h.qIv; else -> h.mainArea }
    return target.takeIf { it.isShown && it.isFocusable } ?: h.mainArea.takeIf { it.isShown && it.isFocusable }
}

internal fun PlayerActivity.findCellFocusInfo(view: View?): CellFocusInfo? {
    var p: View? = view
    while (p != null && p !== trackListView) {
        val idx = p.getTag(R_GRID_IDX_TAG) as? Int
        if (idx != null) {
            val cols = activeListCols().coerceAtLeast(1)
            val rowPos = (p.getTag(R_GRID_ROW_TAG) as? Int) ?: (idx / cols)
            val colIdx = (p.getTag(R_GRID_COL_TAG) as? Int) ?: (idx % cols)
            val h = p.tag as? TrackRowHolder
            val subIdx = when {
                h == null -> 1
                view === h.coverBtn -> 0
                view === h.qIv -> 2
                else -> 1
            }
            return CellFocusInfo(p, idx, rowPos, colIdx, subIdx)
        }
        p = p.parent as? View
    }
    return null
}

private fun PlayerActivity.attachCellInteraction(cell: LinearLayout) {
    val mainArea = (cell.tag as? TrackRowHolder)?.mainArea ?: cell
    mainArea.setOnClickListener { (cell.getTag(R_GRID_IDX_TAG) as? Int)?.let(::onDataItemClick) }
    mainArea.setOnLongClickListener {
        val idx = cell.getTag(R_GRID_IDX_TAG) as? Int ?: return@setOnLongClickListener false
        showTrackContextMenu(cell, idx)
        true
    }
}

internal fun PlayerActivity.wrapGridRow(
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
        cell.descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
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
            cell.descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            cell.visibility = View.VISIBLE
            bindCell(cell, idx)
        } else {
            cell.setTag(R_GRID_IDX_TAG, null)
            cell.setTag(R_GRID_ROW_TAG, null)
            cell.setTag(R_GRID_COL_TAG, null)
            cell.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            cell.visibility = View.INVISIBLE
        }
    }
    return container
}

internal fun PlayerActivity.backfillListPic(key: String, pic: String) {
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

internal fun PlayerActivity.buildMainLayout(): View {
    if (android.os.Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false)
    else @Suppress("DEPRECATION") { window.decorView.systemUiVisibility = window.decorView.systemUiVisibility or View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION }
    rootLayout = object : FrameLayout(this) {
        private val contentNode = if (android.os.Build.VERSION.SDK_INT >= 31) android.graphics.RenderNode("dockSrc") else null
        private val blurNode = if (android.os.Build.VERSION.SDK_INT >= 31) android.graphics.RenderNode("dockBlur").apply {
            val r = dp(20).toFloat()
            val sat = android.graphics.ColorMatrix().apply { setSaturation(1.35f) }
            setRenderEffect(android.graphics.RenderEffect.createChainEffect(
                android.graphics.RenderEffect.createBlurEffect(r, r, android.graphics.Shader.TileMode.CLAMP),
                android.graphics.RenderEffect.createColorFilterEffect(android.graphics.ColorMatrixColorFilter(sat))
            ))
        } else null
        private val blurClip = android.graphics.Path()
        private val blurRect = android.graphics.RectF()
        private val blurRadius = dp(22).toFloat()
        override fun dispatchDraw(canvas: android.graphics.Canvas) {
            val cn = contentNode; val bn = blurNode
            if (android.os.Build.VERSION.SDK_INT < 31 || cn == null || bn == null || !canvas.isHardwareAccelerated || width <= 0 || height <= 0) {
                super.dispatchDraw(canvas); return
            }
            val dt = drawingTime
            cn.setPosition(0, 0, width, height)
            val rc = cn.beginRecording()
            rc.drawColor(currentTheme.bg)
            if (listCardWrap.visibility == View.VISIBLE) drawChild(rc, listCardWrap, dt)
            if (nowPlayingHost.visibility == View.VISIBLE) drawChild(rc, nowPlayingHost, dt)
            cn.endRecording()
            canvas.drawRenderNode(cn)
            if (dockWrap.visibility == View.VISIBLE && dockWrap.height > 0) {
                val bTop = (dockWrap.top - dp(24)).coerceAtLeast(0)
                bn.setPosition(0, bTop, width, height)
                val bc = bn.beginRecording()
                bc.translate(0f, -bTop.toFloat())
                bc.drawRenderNode(cn)
                bn.endRecording()
                fun drawBlurCard(c: View) {
                    if (c.visibility != View.VISIBLE || c.width <= 0 || c.height <= 0) return
                    var l = c.left.toFloat(); var t = c.top.toFloat(); var p = c.parent as? View
                    while (p != null && p !== this) { l += p.left; t += p.top; p = p.parent as? View }
                    blurRect.set(l, t, l + c.width, t + c.height)
                    blurClip.reset()
                    blurClip.addRoundRect(blurRect, blurRadius, blurRadius, android.graphics.Path.Direction.CW)
                    canvas.save(); canvas.clipPath(blurClip); canvas.drawRenderNode(bn); canvas.restore()
                }
                if (dockMainRow.orientation == LinearLayout.HORIZONTAL) drawBlurCard(dockMainRow)
                else { drawBlurCard(miniBar); drawBlurCard(bottomNav) }
            }
            for (i in 0 until childCount) {
                val ch = getChildAt(i)
                if (ch !== listCardWrap && ch !== nowPlayingHost && ch.visibility == View.VISIBLE) drawChild(canvas, ch, dt)
            }
        }
    }.apply {
        isFocusable = false; isFocusableInTouchMode = false
        setOnApplyWindowInsetsListener { v, ins ->
            val (l, t, r, b) = if (android.os.Build.VERSION.SDK_INT >= 30) ins.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout()).let { intArrayOf(it.left, it.top, it.right, it.bottom) }
            else @Suppress("DEPRECATION") intArrayOf(ins.systemWindowInsetLeft, ins.systemWindowInsetTop, ins.systemWindowInsetRight, ins.systemWindowInsetBottom)
            v.setPadding(l, t, r, 0)
            if (dockWrap.tag != b) { dockWrap.tag = b; syncDockLayout() }
            ins
        }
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
        setPadding(dp(5), dp(5), dp(12), dp(5))
        isFocusable = true
        contentDescription = tr("众乐乐 设置与关于", "Muziko Settings & About")
        setOnClickListener { showAboutDialog() }
    }
    logoBadge = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER
    }
    val logoWrap = FrameLayout(this).apply {
        addView(logoBadge, FrameLayout.LayoutParams(dp(40), dp(40)))
        brandUpdateDot = View(this@buildMainLayout).apply { visibility = View.GONE }.also {
            addView(it, FrameLayout.LayoutParams(dp(8), dp(8), Gravity.TOP or Gravity.END).apply { topMargin = dp(2); rightMargin = dp(2) })
        }
    }
    brandBox.addView(logoWrap, LinearLayout.LayoutParams(dp(40), dp(40)).apply { rightMargin = dp(10) })
    headerTitleTv = TextView(this).apply {
        text = tr("众乐乐", "Muziko")
        textSize = 18.5f
        setTypeface(null, Typeface.BOLD)
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }
    brandBox.addView(headerTitleTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    val headerLeftWrap = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        addView(brandBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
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
            val openedHistory = text.toString().isEmpty() && showSearchHistoryDropdown(allowNonTouch = !isInTouchMode || isTv)
            if (!openedHistory) showSearchIme()
        }
        setOnEditorActionListener { _, actionId, event ->
            val submit = actionId == EditorInfo.IME_ACTION_SEARCH ||
                actionId == EditorInfo.IME_ACTION_DONE ||
                actionId == EditorInfo.IME_ACTION_GO ||
                (actionId == EditorInfo.IME_NULL && event?.action == android.view.KeyEvent.ACTION_DOWN && event.keyCode == android.view.KeyEvent.KEYCODE_ENTER)
            if (submit) { performSearch(); true } else false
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
                    "podcast" -> {
                        podcastQueryText = raw
                        if (!podcastSearchMode && !features.feedIsRemote("podcast", podcastSourceMode)) renderPodcastTab()
                    }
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
            else if (activeTab == "online") loadMoreOnline()
        }
    }
    loadMoreFooterWrap = FrameLayout(this).apply {
        setPadding(0, dp(10), 0, dp(12))
        visibility = View.GONE
        addView(loadMoreFooterBtn, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), Gravity.CENTER))
    }
    val pullSpinner = object : View(this) {
        var progress = 0f
        var accent = false
        private val arcPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            style = android.graphics.Paint.Style.STROKE
            strokeWidth = dp(2).toFloat().coerceAtLeast(2f)
            strokeCap = android.graphics.Paint.Cap.ROUND
        }
        private val arcRect = android.graphics.RectF()
        override fun onDraw(canvas: android.graphics.Canvas) {
            val pad = arcPaint.strokeWidth
            arcRect.set(pad, pad, width - pad, height - pad)
            arcPaint.color = if (accent) currentTheme.accent else currentTheme.text3
            canvas.drawArc(arcRect, -90f, 300f * progress.coerceIn(0f, 1f), false, arcPaint)
        }
    }.apply { visibility = View.GONE }
    val pullIndicatorBox = FrameLayout(this).apply {
        addView(pullSpinner, FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER))
    }
    trackListView = object : ListView(this) {
        private var pullStartX = 0f
        private var pullStartY = -1f
        private var pullReady = false
        private var pullDragging = false
        private var pullRejected = false
        private var pullRefreshing = false
        private var pullRefreshAt = 0L
        private var pullReboundAnim: android.animation.ObjectAnimator? = null
        private var pullSpinAnim: android.animation.ObjectAnimator? = null
        private var pullEndTask: Runnable? = null
        private val pullStartSlop = (android.view.ViewConfiguration.get(this@buildMainLayout).scaledTouchSlop * 0.6f).coerceAtLeast(dp(4).toFloat())
        private val pullThreshold = dp(52).toFloat()
        private val pullHoldH = dp(44).toFloat()
        private val pullEaseOut = android.view.animation.PathInterpolator(0.22f, 1f, 0.36f, 1f)
        private val cardFill = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        private val cardStroke = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { style = android.graphics.Paint.Style.STROKE; strokeWidth = dp(1).toFloat() }
        private val cardRect = android.graphics.RectF()
        override fun dispatchDraw(canvas: android.graphics.Canvas) {
            val cnt = currentListAdapter()?.count ?: 0
            if (cnt > 0 && childCount > 0) {
                val first = firstVisiblePosition; val h = headerViewsCount; val last = h + cnt - 1
                val fIdx = (h - first).coerceAtLeast(0); val lIdx = (last - first).coerceAtMost(childCount - 1)
                if (fIdx <= lIdx) {
                    val r = dp(22).toFloat()
                    val top = if (first < h) getChildAt(fIdx).top.toFloat() - dp(6) else -r - dp(4)
                    val bot = if (first + childCount - 1 >= last) getChildAt(lIdx).bottom.toFloat() + dp(6) else height + r + dp(4)
                    cardRect.set(paddingLeft.toFloat(), top, (width - paddingRight).toFloat(), bot)
                    cardFill.color = currentTheme.card; cardStroke.color = currentTheme.line
                    canvas.drawRoundRect(cardRect, r, r, cardFill); canvas.drawRoundRect(cardRect, r, r, cardStroke)
                }
            }
            super.dispatchDraw(canvas)
        }

        private fun isAtTop(): Boolean = firstVisiblePosition == 0 && (childCount == 0 || getChildAt(0).top >= paddingTop - 2)

        private fun rubberBand(d: Float): Float {
            if (d <= 0f) return 0f
            val dim = height.coerceAtLeast(dp(360)).toFloat()
            val x = d * 0.55f
            return (x * dim) / (x + dim)
        }

        private fun syncPullIndicator(shift: Float) {
            val ratio = (shift / pullThreshold).coerceIn(0f, 1f)
            val vis = if (pullRefreshing || shift > 1f) View.VISIBLE else View.GONE
            if (pullSpinner.visibility != vis) pullSpinner.visibility = vis
            pullIndicatorBox.translationY = ((shift - pullHoldH) * 0.5f).coerceAtLeast(0f)
            if (emptyHintBox.visibility == View.VISIBLE || emptyHintBox.translationY != 0f) emptyHintBox.translationY = shift
            if (vis == View.VISIBLE) {
                pullSpinner.alpha = if (pullRefreshing) 1f else (shift / (pullHoldH * 0.7f)).coerceIn(0f, 1f)
                pullSpinner.progress = if (pullRefreshing) 0.9f else ratio
                pullSpinner.accent = pullRefreshing || pullReady
                if (!pullRefreshing) pullSpinner.rotation = shift * 2.2f
                pullSpinner.invalidate()
            }
        }

        private fun animatePullTo(target: Float) {
            pullReboundAnim?.cancel()
            val dist = kotlin.math.abs(translationY - target)
            if (dist < 0.5f) {
                if (translationY != target) translationY = target
                syncPullIndicator(target)
                return
            }
            pullReboundAnim = android.animation.ObjectAnimator.ofFloat(this, View.TRANSLATION_Y, translationY, target).apply {
                duration = (240L + (dist / dp(5)).toLong()).coerceAtMost(360L)
                interpolator = pullEaseOut
                addUpdateListener { syncPullIndicator(translationY) }
                start()
            }
        }

        private fun updatePullOffset(dy: Float) {
            val shift = rubberBand(dy)
            translationY = shift
            val nowReady = shift >= pullThreshold
            if (nowReady && !pullReady) performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
            pullReady = nowReady
            syncPullIndicator(shift)
        }

        private fun endRefreshingNow(immediate: Boolean = false) {
            if (!pullRefreshing) {
                if (immediate && (translationY != 0f || pullReboundAnim?.isRunning == true)) resetPull(rebound = false)
                return
            }
            pullEndTask?.let(main::removeCallbacks); pullEndTask = null
            if (!immediate) {
                val wait = (420L - (android.os.SystemClock.uptimeMillis() - pullRefreshAt)).coerceAtLeast(0L)
                if (wait > 0L) {
                    pullEndTask = Runnable { endRefreshingNow() }.also { main.postDelayed(it, wait) }
                    return
                }
            }
            pullRefreshing = false
            pullSpinAnim?.cancel(); pullSpinAnim = null
            if (immediate) resetPull(rebound = false) else animatePullTo(0f)
        }

        init {
            finishPullRefresh = { immediate -> endRefreshingNow(immediate) }
        }

        private fun startRefreshing() {
            pullStartY = -1f; pullReady = false; pullDragging = false
            pullRefreshing = true
            pullRefreshAt = android.os.SystemClock.uptimeMillis()
            pullEndTask?.let(main::removeCallbacks); pullEndTask = null
            pullSpinAnim?.cancel()
            pullSpinAnim = android.animation.ObjectAnimator.ofFloat(pullSpinner, View.ROTATION, pullSpinner.rotation, pullSpinner.rotation + 360f).apply {
                duration = 800L; repeatCount = android.animation.ValueAnimator.INFINITE
                interpolator = android.view.animation.LinearInterpolator()
                start()
            }
            animatePullTo(pullHoldH)
            performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
            refreshCurrentTab()
            val timeout = if (sweepPending != null || sweepBarActive) 3500L else 480L
            pullEndTask = Runnable { endRefreshingNow() }.also { main.postDelayed(it, timeout) }
        }

        private fun resetPull(rebound: Boolean, reject: Boolean = false) {
            pullStartY = -1f; pullReady = false; pullDragging = false; pullRejected = reject
            if (pullRefreshing) return
            if (!rebound || translationY == 0f) {
                pullReboundAnim?.cancel()
                if (translationY != 0f) translationY = 0f
                syncPullIndicator(0f)
            } else {
                animatePullTo(0f)
            }
        }

        override fun layoutChildren() {
            val f = findFocus()
            val headerFocus = f?.takeIf { isDescendantOf(it, listHeaderBox) }
            val cellInfo = if (headerFocus == null) findCellFocusInfo(f) else null
            super.layoutChildren()
            if (headerFocus != null && headerFocus.isAttachedToWindow && headerFocus.isShown &&
                headerFocus.isFocusable && !headerFocus.hasFocus() && (listHeaderBox.hasFocus() || isFocused)
            ) {
                headerFocus.requestFocus()
            } else if (cellInfo != null) {
                val now = findFocus()
                if (now == null || now === this || isDescendantOf(now, listHeaderBox)) {
                    findVisibleCellView(cellInfo.rowPos, cellInfo.colIdx, subIdx = cellInfo.subIdx)?.requestFocus()
                }
            }
        }

        override fun onDetachedFromWindow() {
            pullReboundAnim?.cancel()
            pullSpinAnim?.cancel()
            pullEndTask?.let(main::removeCallbacks); pullEndTask = null
            super.onDetachedFromWindow()
        }

        override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    if (!pullRefreshing) resetPull(rebound = false, reject = false)
                    pullStartX = ev.rawX
                    pullStartY = if (!pullRefreshing && isAtTop()) ev.rawY else -1f
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    if (pullDragging) { resetPull(rebound = true, reject = true); return true }
                    pullRejected = true; pullStartY = -1f
                }
                MotionEvent.ACTION_MOVE -> {
                    if (pullRefreshing) return super.dispatchTouchEvent(ev)
                    if (pullDragging) {
                        val dy = ev.rawY - pullStartY
                        if (dy <= 0f) {
                            resetPull(rebound = false)
                            val downEv = MotionEvent.obtain(ev).apply { action = MotionEvent.ACTION_DOWN }
                            super.dispatchTouchEvent(downEv)
                            downEv.recycle()
                            return super.dispatchTouchEvent(ev)
                        }
                        updatePullOffset(dy)
                        return true
                    }
                    if (!pullRejected) {
                        if (pullStartY < 0f) {
                            if (isAtTop()) { pullStartX = ev.rawX; pullStartY = ev.rawY }
                        } else {
                            val dy = ev.rawY - pullStartY
                            val dx = kotlin.math.abs(ev.rawX - pullStartX)
                            if (dx > pullStartSlop && dx >= dy) {
                                pullRejected = true
                            } else if (dy < -pullStartSlop) {
                                pullStartY = -1f
                            } else if (dy > pullStartSlop && dy > dx * 1.2f && isAtTop()) {
                                pullDragging = true
                                pullStartY = ev.rawY
                                val cancelEv = MotionEvent.obtain(ev).apply { action = MotionEvent.ACTION_CANCEL }
                                super.dispatchTouchEvent(cancelEv)
                                cancelEv.recycle()
                                updatePullOffset(0f)
                                return true
                            }
                        }
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    val consumed = pullDragging
                    val fire = consumed && ev.actionMasked == MotionEvent.ACTION_UP && pullReady
                    if (fire) startRefreshing() else resetPull(rebound = consumed)
                    if (consumed) return true
                }
            }
            return super.dispatchTouchEvent(ev)
        }
    }.apply {
        divider = null
        dividerHeight = dp(4)
        setPadding(dp(12), dp(4), dp(12), dp(8))
        clipToPadding = false
        itemsCanFocus = true
        descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
        addHeaderView(listHeaderBox, null, true)
        addFooterView(loadMoreFooterWrap, null, true)
        adapter = trackAdapter
        setOnItemClickListener { _, view, pos, _ ->
            if (activeListCols() > 1 || view?.isFocusable == true) return@setOnItemClickListener
            val idx = pos - headerViewsCount
            if (idx in 0 until (currentListAdapter()?.count ?: 0)) onDataItemClick(idx)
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
                } else if (activeTab == "online" && boardHasMore && !boardLoadingMore &&
                    dataTotal > 0 && dataEnd >= dataTotal - 5) {
                    loadMoreOnline()
                }
            }
        })
    }
    emptyHintIcon = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER
        visibility = View.GONE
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
        gravity = Gravity.CENTER
        minimumHeight = dp(98)
        setPadding(dp(20), dp(20), dp(20), dp(20))
        visibility = View.GONE
        addView(emptyHintIcon, LinearLayout.LayoutParams(dp(34), dp(34)).apply { bottomMargin = dp(10) })
        addView(emptyHintTv)
        addView(emptyActionBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(12) })
    }
    listCardWrap.addView(pullIndicatorBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44), Gravity.TOP))
    listCardWrap.addView(trackListView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    listSkeletonBox = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(10), dp(8), dp(10), dp(8))
        visibility = View.GONE
        isClickable = false
        isFocusable = false
    }
    listCardWrap.addView(emptyHintBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP).apply { leftMargin = dp(12); rightMargin = dp(12) })
    listCardWrap.addView(listSkeletonBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP).apply { leftMargin = dp(12); rightMargin = dp(12) })
    val syncOverlayRunnable = Runnable {
        if (emptyHintBox.visibility == View.VISIBLE) syncListOverlayTop(emptyHintBox)
        if (listSkeletonBox.visibility == View.VISIBLE) syncListOverlayTop(listSkeletonBox)
    }
    listHeaderBox.addOnLayoutChangeListener { v, _, _, _, b, _, _, _, ob ->
        if (b != ob) {
            v.removeCallbacks(syncOverlayRunnable)
            v.post(syncOverlayRunnable)
        }
    }

    // 底部毛玻璃悬浮 Dock（对齐 iOS，内容穿透并实时高斯模糊）
    dockWrap = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(12), dp(8), dp(12), dp(12))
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
    val maxLabelPx = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 11.5f, resources.displayMetrics).toInt().coerceAtLeast(1)
    val minLabelPx = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP, 9f, resources.displayMetrics).toInt().coerceAtLeast(1)
    val labelH = (maxLabelPx * 1.4f).toInt().coerceAtLeast(dp(16))
    tabs.forEachIndexed { idx, (key, label, iconKind) ->
        val iconIv = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER }
        val labelTv = TextView(this).apply {
            text = label
            textSize = 11.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            gravity = Gravity.CENTER
            maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.END
            if (android.os.Build.VERSION.SDK_INT >= 26 && minLabelPx < maxLabelPx) {
                setAutoSizeTextTypeUniformWithConfiguration(minLabelPx, maxLabelPx, 1, android.util.TypedValue.COMPLEX_UNIT_PX)
            }
        }
        val itemBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            isFocusable = true
            contentDescription = label
            setPadding(dp(2), dp(4), dp(2), dp(4))
            addView(iconIv, LinearLayout.LayoutParams(dp(20), dp(20)))
            addView(labelTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, labelH).apply { topMargin = dp(3) })
            setOnClickListener { switchTab(key) }
        }
        tabButtons[key] = PlayerActivity.TabButtonViews(itemBox, iconIv, labelTv, iconKind)
        bottomNav.addView(itemBox, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
            if (idx > 0) leftMargin = dp(4)
        })
    }
    dockMainRow.addView(miniBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(68)).apply { bottomMargin = dp(10) })
    dockMainRow.addView(bottomNav, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(68)))
    dockWrap.addView(dockMainRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

    nowPlayingHost = FrameLayout(this).apply { visibility = View.GONE; isClickable = true; isFocusable = false }
    rootLayout.addView(listCardWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    rootLayout.addView(nowPlayingHost, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    rootLayout.addView(dockWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
    val syncDockInsetRunnable = Runnable {
        val h = dockWrap.height
        if (trackListView.paddingBottom != h + dp(8)) {
            trackListView.setPadding(dp(12), dp(4), dp(12), h + dp(8))
        }
        nowPlayingDialog?.takeIf { it.isShowing }?.updateBottomInset(h)
    }
    dockWrap.addOnLayoutChangeListener { v, _, t, _, b, _, ot, _, ob ->
        if (b - t != ob - ot) {
            v.removeCallbacks(syncDockInsetRunnable)
            v.post(syncDockInsetRunnable)
        }
    }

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

    return rootLayout
}

private fun PlayerActivity.buildMiniPlayerBar(): LinearLayout {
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
        setOnTouchListener { v, ev ->
            val eng = playerService?.engine
            val cur = eng?.currentTrack
            val dur = eng?.durationMs ?: 0
            val barW = miniProgress.width
            if (eng == null || cur == null || cur.isLive || dur <= 0 || barW <= 0) return@setOnTouchListener false
            val ratio = ((ev.x - miniProgress.left) / barW.toFloat()).coerceIn(0f, 1f)
            val targetMs = (dur * ratio).toInt()
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE -> {
                    v.tag = true
                    v.parent?.requestDisallowInterceptTouchEvent(true)
                    miniProgress.progress = (ratio * 1000f).toInt().coerceIn(0, 1000)
                    miniElapsedTv.text = formatSec(targetMs / 1000)
                    true
                }
                MotionEvent.ACTION_UP -> {
                    v.tag = false
                    v.parent?.requestDisallowInterceptTouchEvent(false)
                    eng.seekTo(targetMs)
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    v.tag = false
                    v.parent?.requestDisallowInterceptTouchEvent(false)
                    true
                }
                else -> false
            }
        }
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
        toggleNowPlayingPanel(if (hasCover || track?.supportsLyrics != true) 0 else 2, fromMiniInfo = true)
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
        setPadding(dp(4), dp(4), dp(10), dp(4))
        setOnClickListener { openCurrentNowPlaying() }
    }
    miniCover = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        clipToOutline = true
        isDuplicateParentStateEnabled = true
    }
    miniInfoBox.addView(miniCover, LinearLayout.LayoutParams(dp(34), dp(34)).apply { rightMargin = dp(9) })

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
    col.addView(miniTitle, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    col.addView(miniSub, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2) })
    miniInfoBox.addView(col, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    val infoSlot = FrameLayout(this).apply {
        setOnClickListener { openCurrentNowPlaying() }
        isFocusable = false
        isFocusableInTouchMode = false
        addView(miniInfoBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.START or Gravity.CENTER_VERTICAL))
    }
    bar.addView(infoSlot, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

    fun dockIcon(cd: String? = null, opt: Boolean = false, onClick: (ImageView) -> Unit) = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER; isFocusable = true
        if (cd != null) contentDescription = cd
        if (opt) visibility = View.GONE
        setOnClickListener { onClick(this) }
    }
    miniFavBtn = dockIcon(tr("收藏", "Favorite"), opt = true) { animatePop(it); playerService?.engine?.currentTrack?.let(::toggleFavorite) }
    miniLoopBtn = dockIcon(tr("播放模式", "Play mode"), opt = true) { playerService?.engine?.cyclePlayMode()?.let { m -> toast(m.label); updateMiniPlayer() } }
    miniPrevBtn = dockIcon(tr("上一首", "Previous")) { playerService?.engine?.previous() }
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
        if (playerService?.engine?.currentTrack?.supportsLyrics == true) toggleNowPlayingPanel(2)
    }
    miniQueueBtn = dockIcon(tr("播放队列", "Queue")) { toggleNowPlayingPanel(1) }
    bar.addView(miniLyricBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniQueueBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniPrevBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniPlayBtn, LinearLayout.LayoutParams(dp(36), dp(36)).apply { leftMargin = dp(4) })
    bar.addView(miniNextBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniFavBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniLoopBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniSpeedBtn, LinearLayout.LayoutParams(dp(42), dp(32)).apply { leftMargin = dp(4) })
    bar.addView(miniSleepBtn, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(4) })
    wrap.addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    return wrap
}

internal fun PlayerActivity.applyTheme() {
    val th = currentTheme
    window.applySystemBars(Color.TRANSPARENT, Color.TRANSPARENT, th.isDark)

    rootLayout.setBackgroundColor(th.bg)
    headerBar.setBackgroundColor(Color.TRANSPARENT)
    brandBox.background = focusableBg(Color.TRANSPARENT, dp(15), th.accent)
    logoBadge.background = cardBorderBg(th.card, th.line, dp(11))
    headerTitleTv.setTextColor(th.text)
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
    if (isToastReady) styleToast()

    listCardWrap.setBackgroundColor(Color.TRANSPARENT)
    listScanBar.background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(Color.TRANSPARENT, th.accent, Color.TRANSPARENT))
    trackListView.selector = focusableBg(Color.TRANSPARENT, dp(12), th.accent)
    emptyHintBox.background = cardBorderBg(th.card, th.line, dp(22))
    listSkeletonBox.background = cardBorderBg(th.card, th.line, dp(22))
    rebuildListSkeletons()
    emptyHintIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.ALERT, th.danger, dp(32)))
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
    miniCover.background = roundRect(th.cardHover, dp(8))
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

internal fun PlayerActivity.alphaColor(color: Int, alpha: Float): Int =
    Color.argb((alpha * 255).toInt().coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))


internal fun PlayerActivity.updateHeaderBrand() {
    val th = currentTheme
    logoBadge.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.BRAND, th.accent, dp(26)))
    brandUpdateDot?.apply { background = roundRect(th.danger, dp(4)); visibility = if (hasVisibleUpdateBadge()) View.VISIBLE else View.GONE }
    headerTitleTv.text = tr("众乐乐", "Muziko")
    brandBox.setOnClickListener { showAboutDialog() }
}

internal fun PlayerActivity.syncTopStatusBars() {
    val hasToast = isToastReady && toastTv.visibility == View.VISIBLE
    if (isDownloadBarReady) downloadBar.visibility = if (downloadRunning && !hasToast) View.VISIBLE else View.GONE
    if (isSlowNoticeReady && (hasToast || downloadRunning)) slowNoticeOverlay.visibility = View.GONE
    syncNowPlayingDownloadBar()
}

internal fun PlayerActivity.applyCompactLayoutForOrientation() {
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
        rebuildListSkeletons()
    }
    syncDockLayout()
}

internal fun PlayerActivity.syncDockLayout() {
    val th = currentTheme
    val hasBlur = android.os.Build.VERSION.SDK_INT >= 31
    val dockCardBg = alphaColor(th.card, if (hasBlur) (if (th.isDark) 0.62f else 0.58f) else (if (th.isDark) 0.86f else 0.88f))
    val screenW = resources.configuration.screenWidthDp
    val compactH = resources.configuration.screenHeightDp in 1..480
    val unified = isWideScreen() || resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
    val hasMini = miniBar.visibility == View.VISIBLE
    val hPad = dp(if (screenW <= 430) 12 else 16)
    val navB = (dockWrap.tag as? Int) ?: 0
    dockWrap.setPadding(hPad, dp(if (compactH) 4 else 8), hPad, dp(if (compactH) 6 else 12) + navB)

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
    // 0.9.0 统一宽度预算：常驻 上一首/播放/下一首/队列（>430dp 常驻歌词）；按顺序溢出 收藏→循环→倍速→定时
    val lrcVis = if (screenW <= 430) View.GONE else View.VISIBLE
    if (miniLyricBtn.visibility != lrcVis) miniLyricBtn.visibility = lrcVis
    val compactWide = screenW < 1120
    val tabDp = if (compactWide) 58 else 66
    val visTabs = (0 until bottomNav.childCount).count { bottomNav.getChildAt(it).visibility == View.VISIBLE }.coerceAtLeast(1)
    val playerW = if (unified) (screenW - 32 - visTabs * tabDp - (visTabs - 1) * 4 - (if (compactWide) 45 else 65)) else (screenW - (if (screenW <= 430) 46 else 54))
    var leftDp = playerW - 410
    val curTrack = playerService?.engine?.currentTrack
    val curCanFav = curTrack == null || curTrack.kind != "podcast" || curTrack.feedUrl.isNotEmpty()
    for ((v, cost) in listOf(miniFavBtn to 36, miniLoopBtn to 36, miniSpeedBtn to 44, miniSleepBtn to 36)) {
        val ok = leftDp >= cost
        if (v === miniFavBtn) v.tag = ok
        val vis = if (ok && (v !== miniFavBtn || curCanFav)) View.VISIBLE else View.GONE
        if (v.visibility != vis) v.visibility = vis
        leftDp = if (ok) leftDp - cost else -1
    }
    val dockStyleKey = "${screenW}|${compactH}|${unified}|${hasMini}|${visTabs}|${th.id}"
    if (dockMainRow.tag == dockStyleKey) return
    dockMainRow.tag = dockStyleKey
    val plp = miniPlayBtn.layoutParams
    if (plp.width != miniPlayPx) {
        plp.width = miniPlayPx; plp.height = miniPlayPx; miniPlayBtn.layoutParams = plp
        miniPlayBtn.background = focusableBg(th.accent, miniPlayPx / 2, th.text)
    }
    val coverPx = dp(if (unified) 32 else 34)
    val clp = miniCover.layoutParams
    if (clp.width != coverPx) { clp.width = coverPx; clp.height = coverPx; miniCover.layoutParams = clp }
    val tabBarH = dp(68)
    miniTopRow.setPadding(dp(if (unified) 6 else 14), dp(if (unified) 0 else 4), dp(if (unified) 6 else 14), dp(1))
    miniBar.getChildAt(1)?.setPadding(dp(if (unified) 2 else 10), dp(2), dp(if (unified) 2 else 10), dp(if (unified) 0 else 4))
    dockMainRow.clipToOutline = unified
    miniBar.clipToOutline = !unified
    val tabGapPx = dp(4)
    val navFixedW = if (unified && hasMini) visTabs * dp(tabDp) + (visTabs - 1) * tabGapPx else ViewGroup.LayoutParams.MATCH_PARENT
    if (unified) {
        val padX = dp(if (compactWide) 12 else 16)
        dockMainRow.background = cardBorderBg(dockCardBg, th.lineStrong, dp(22))
        dockMainRow.elevation = dp(8).toFloat()
        dockMainRow.setPadding(padX, dp(4), padX, dp(4))
        dockMainRow.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, tabBarH)
        bottomNav.background = null
        bottomNav.elevation = 0f
        bottomNav.setPadding(0, 0, 0, 0)
        bottomNav.layoutParams = LinearLayout.LayoutParams(navFixedW, ViewGroup.LayoutParams.MATCH_PARENT)
        dockDivider.setBackgroundColor(th.lineStrong)
        dockDivider.visibility = if (hasMini) View.VISIBLE else View.GONE
        dockDivider.layoutParams = LinearLayout.LayoutParams(dp(1), dp(32)).apply {
            val m = dp(if (compactWide) 10 else 16)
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
            0, ViewGroup.LayoutParams.MATCH_PARENT, 1f
        ).apply { if (i > 0) leftMargin = tabGapPx }
    }
}

private fun PlayerActivity.isWideScreen(): Boolean = resources.configuration.screenWidthDp >= 720

private fun PlayerActivity.openHeaderMenu(anchor: View) {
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
            entries.add(DropEntry(tr("推至$sl", "→$sl"), icon = MuzikoIcons.Kind.EXT) {
                if (canPushLib) pushPlaylist(s, dir = curDir) else pushPlaylist(s, name = tr("音乐收藏", "Favorites"), rawItems = favItems)
            })
        }
    }
    entries.add(DropEntry("", isDivider = true))
    entries.addAll(globalHeaderMenuEntries())
    showDropdownPopup(anchor, entries, alignRight = true)
}

internal fun PlayerActivity.globalHeaderMenuEntries(): List<DropEntry> = buildList {
    if (!features.readOnly) {
        add(DropEntry(tr("动态音源", "Sources"), icon = MuzikoIcons.Kind.SLIDERS) { showSourcesDialog(false) })
    }
    if (features.sourceMeta.any { it.supportsVip }) {
        add(DropEntry(tr("平台账号", "Accounts"), icon = MuzikoIcons.Kind.USER) { refreshVipsAsync(); showVipDialog() })
    }
    add(DropEntry(tr("偏好设置", "Settings"), icon = MuzikoIcons.Kind.SETTINGS) { showAboutDialog() })
    add(DropEntry(tr("退出应用", "Exit"), icon = MuzikoIcons.Kind.EXIT) { exitApp() })
}

internal fun PlayerActivity.dockOverflowFlags(): Triple<Boolean, Boolean, Boolean> = Triple(
    miniLoopBtn.visibility != View.VISIBLE,
    miniSpeedBtn.visibility != View.VISIBLE,
    miniSleepBtn.visibility != View.VISIBLE
)

internal fun PlayerActivity.rebuildListSkeletons() {
    if (!isListSkeletonReady) return
    val th = currentTheme
    val cols = listCols.coerceAtLeast(1)
    listSkeletonBox.removeAllViews()
    val barColor = alphaColor(th.text3, if (th.isDark) 0.22f else 0.14f)
    val rows = 6
    val titleFracs = listOf(0.56f, 0.42f, 0.64f, 0.48f, 0.52f, 0.38f)
    val subFracs = listOf(0.32f, 0.26f, 0.36f, 0.28f, 0.34f, 0.24f)
    for (r in 0 until rows) {
        val rowWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        for (c in 0 until cols) {
            val idx = r * cols + c
            val cell = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), dp(7), dp(8), dp(7))
            }
            cell.addView(View(this).apply { background = roundRect(barColor, dp(10)) }, LinearLayout.LayoutParams(dp(44), dp(44)).apply { rightMargin = dp(11) })
            val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val tw = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            tw.addView(View(this).apply { background = roundRect(barColor, dp(6)) }, LinearLayout.LayoutParams(0, dp(13), titleFracs[idx % titleFracs.size]))
            tw.addView(View(this), LinearLayout.LayoutParams(0, dp(1), 1f - titleFracs[idx % titleFracs.size]))
            val sw = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            sw.addView(View(this).apply { background = roundRect(barColor, dp(5)) }, LinearLayout.LayoutParams(0, dp(10), subFracs[idx % subFracs.size]))
            sw.addView(View(this), LinearLayout.LayoutParams(0, dp(1), 1f - subFracs[idx % subFracs.size]))
            col.addView(tw, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            col.addView(sw, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(7) })
            cell.addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            rowWrap.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { if (c + 1 < cols) rightMargin = dp(8) })
        }
        listSkeletonBox.addView(rowWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { if (r > 0) topMargin = dp(4) })
    }
}

internal fun PlayerActivity.syncListOverlayTop(view: View) {
    fun apply() {
        val headerBot = if (trackListView.firstVisiblePosition == 0 && trackListView.childCount > 0) {
            trackListView.getChildAt(0).bottom.coerceAtLeast(dp(64))
        } else dp(108)
        (view.layoutParams as? FrameLayout.LayoutParams)?.let { lp ->
            val wantTop = headerBot + dp(4)
            if (lp.topMargin != wantTop) { lp.topMargin = wantTop; view.layoutParams = lp }
        }
    }
    apply()
    trackListView.post { if (isUiAlive() && view.visibility == View.VISIBLE) apply() }
}

internal fun PlayerActivity.syncListSkeleton(show: Boolean) {
    if (!isListSkeletonReady) return
    if (!show) {
        if (listSkeletonBox.visibility != View.GONE) listSkeletonBox.visibility = View.GONE
        listSkeletonAnim?.cancel()
        listSkeletonBox.alpha = 1f
        return
    }
    syncListOverlayTop(listSkeletonBox)
    if (listSkeletonBox.childCount == 0) rebuildListSkeletons()
    listSkeletonBox.visibility = View.VISIBLE
    if (listSkeletonAnim == null) {
        listSkeletonAnim = android.animation.ObjectAnimator.ofFloat(listSkeletonBox, View.ALPHA, 0.45f, 0.9f).apply {
            duration = 800L
            repeatMode = android.animation.ValueAnimator.REVERSE
            repeatCount = android.animation.ValueAnimator.INFINITE
        }
    }
    if (listSkeletonAnim?.isStarted != true) listSkeletonAnim?.start()
}

internal fun PlayerActivity.updateHeaderActions() {
    updateHeaderBrand()
    preserveFocusInContainer(headerActionsBox) {
        headerActionsBox.removeAllViews()
        val th = currentTheme
        val btn = FrameLayout(this).apply {
            contentDescription = tr("菜单", "Menu"); isFocusable = true; descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            background = focusableBg(th.subtleCircleColor(), dp(20), th.accent)
            addView(ImageView(this@updateHeaderActions).apply { scaleType = ImageView.ScaleType.CENTER; setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MENU, th.text2, dp(18))) },
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            setOnClickListener { openHeaderMenu(it) }
        }
        headerActionsBox.addView(btn, LinearLayout.LayoutParams(dp(40), dp(40)))
    }
    if (isMiniPlayReady) updateMiniPlayer()
}

private fun PlayerActivity.formatSpeed(r: Float): String = "${r}x"

internal fun PlayerActivity.updateMiniPlayer() {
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
    val dlg = nowPlayingDialog?.takeIf { it.isShowing }
    val isNpOpen = dlg != null
    val activePanel = if (dlg == null) -1 else when {
        dlg.isThreeCol -> 3
        dlg.hasSplit && dlg.currentPanel != 1 -> 2
        else -> dlg.currentPanel
    }
    val lyricActive = activePanel == 2 || activePanel == 3
    val queueActive = activePanel == 1 || activePanel == 3
    fun syncMiniPanelState(lyricEnabled: Boolean) {
        val d = resources.displayMetrics.density
        val subtleBorder = GradientDrawable().apply {
            setColor(Color.TRANSPARENT); cornerRadius = dp(8).toFloat(); setStroke(d.toInt().coerceAtLeast(1), th.line)
        }
        miniCover.foreground = if (isNpOpen) {
            android.graphics.drawable.StateListDrawable().apply {
                addState(intArrayOf(android.R.attr.state_focused), subtleBorder)
                addState(intArrayOf(), GradientDrawable().apply {
                    setColor(Color.TRANSPARENT); cornerRadius = dp(8).toFloat()
                    setStroke((1.5f * d).toInt().coerceAtLeast(1), th.accent)
                })
            }
        } else subtleBorder
        val lActive = lyricEnabled && lyricActive
        miniLyricBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.LYRICS, if (lActive) th.accent else th.text2, dp(18)))
        miniLyricBtn.background = focusableBg(if (lActive) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
        miniQueueBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.QUEUE, if (queueActive) th.accent else th.text2, dp(18)))
        miniQueueBtn.background = focusableBg(if (queueActive) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
    }
    if (track == null) {
        val idleSig = "idle|${th.id}|$mode|$sleepMins|$isNpOpen|$activePanel"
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
            miniSpeedBtn.text = "1.0x"; miniSpeedBtn.setTextColor(th.text2)
            syncLoopSleep()
            syncMiniPanelState(lyricEnabled = false)
            miniPlayBtn.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.PLAY, th.accentFg, dp(18)))
            miniPlayBtn.isEnabled = true
            miniPlayBtn.alpha = 1f
            miniPlayBtn.contentDescription = tr("播放当前列表", "Play current list")
            ImageLoader.loadWithFallback("", miniCover, { MuzikoIcons.drawable(MuzikoIcons.Kind.LIBRARY, th.text3, dp(18)) })
        }
        return
    }
    val canFav = track.kind != "podcast" || track.feedUrl.isNotEmpty()
    val favAllowed = (miniFavBtn.tag as? Boolean) ?: false
    miniFavBtn.visibility = if (favAllowed && canFav) View.VISIBLE else View.GONE
    val isFav = canFav && isTrackFavorited(track)
    val hasQueue = eng.queue.isNotEmpty()
    val visualSig = "${track.key}|${track.pic}|${track.isLive}|${eng.isPlaying}|${eng.isBuffering}|${eng.isProxied}|$isFav|$mode|${eng.playbackSpeed}|$sleepMins|$hasQueue|$isNpOpen|$activePanel|${th.id}"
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
        miniFavBtn.isEnabled = true; miniFavBtn.alpha = 1f
        for (v in listOf(miniPrevBtn, miniNextBtn)) { v.isEnabled = hasQueue; v.alpha = if (hasQueue) 1f else 0.38f }
        syncLoopSleep()
        miniSpeedBtn.text = if (track.isLive) "1.0x" else formatSpeed(eng.playbackSpeed)
        miniSpeedBtn.isEnabled = !track.isLive
        miniSpeedBtn.alpha = if (track.isLive) 0.38f else 1f
        miniSpeedBtn.setTextColor(if (!track.isLive && kotlin.math.abs(eng.playbackSpeed - 1.0f) > 0.05f) th.accent else th.text2)
        miniLyricBtn.isEnabled = track.supportsLyrics
        miniLyricBtn.alpha = if (track.supportsLyrics) 1f else 0.38f
        syncMiniPanelState(lyricEnabled = track.supportsLyrics)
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
    if (!track.isLive && miniProgressRow.tag != true) {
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

private fun PlayerActivity.blendOpaque(base: Int, fg: Int, alpha: Float): Int {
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
    val coverBtn: FrameLayout,
    val cover: ImageView,
    val stateIv: ImageView,
    val spinScrim: FrameLayout,
    val mainArea: LinearLayout,
    val titleTv: TextView,
    val subTv: TextView,
    val vipTv: TextView,
    val tagTv: TextView,
    val qIv: ImageView
) {
    var rowBgKey: Int = Int.MIN_VALUE
    var focusAccentKey: Int = Int.MIN_VALUE
    var coverBgKey: Int = 0
    var vipBgKey: Int = 0
    var tagBgKey: Int = 0
    var qColorKey: Int = 0
}

internal fun PlayerActivity.createTrackRowView(): LinearLayout {
    val row = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        isFocusable = false
        descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
        setPadding(dp(8), dp(3), dp(6), dp(3))
    }
    val coverBox = CoverBoxView(this, collStackPaint)
    val coverBtn = FrameLayout(this).apply {
        isFocusable = true; isClickable = true; clipToOutline = true
        contentDescription = tr("播放", "Play")
    }
    val cover = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER_CROP; clipToOutline = true }
    coverBtn.addView(cover, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    val stateIv = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER
        background = roundRect(0x6B000000, dp(10))
        visibility = View.GONE
    }
    coverBtn.addView(stateIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    val spinScrim = FrameLayout(this).apply {
        background = roundRect(0x70000000, dp(10))
        visibility = View.GONE
        addView(ProgressBar(this@createTrackRowView, null, android.R.attr.progressBarStyleSmall).apply {
            indeterminateTintList = android.content.res.ColorStateList.valueOf(0xFFFFFFFF.toInt())
        }, FrameLayout.LayoutParams(dp(18), dp(18), Gravity.CENTER))
    }
    coverBtn.addView(spinScrim, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    coverBox.addView(coverBtn, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER_VERTICAL))
    row.addView(coverBox, LinearLayout.LayoutParams(dp(44), dp(58)).apply { rightMargin = dp(6) })

    val titleTv = TextView(this).apply { textSize = 14.5f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
    val subTv = TextView(this).apply { textSize = 12f; maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
    val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; addView(titleTv); addView(subTv) }
    val vipTv = TextView(this).apply { textSize = 10f; setTypeface(null, Typeface.BOLD); setPadding(dp(6), dp(2), dp(6), dp(2)); visibility = View.GONE }
    val tagTv = TextView(this).apply { textSize = 10.5f; setTypeface(null, Typeface.BOLD); setPadding(dp(7), dp(2), dp(7), dp(2)); visibility = View.GONE }
    val mainArea = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; isFocusable = true
        setPadding(dp(5), dp(5), dp(4), dp(5))
        addView(col, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        addView(vipTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
        addView(tagTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(4); rightMargin = dp(2) })
    }
    row.addView(mainArea, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(2) })

    val qIv = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER; isFocusable = true; alpha = 0.75f; contentDescription = tr("更多操作", "More") }
    row.addView(qIv, LinearLayout.LayoutParams(dp(36), dp(36)))
    row.tag = TrackRowHolder(coverBox, coverBtn, cover, stateIv, spinScrim, mainArea, titleTv, subTv, vipTv, tagTv, qIv)
    return row
}

internal fun PlayerActivity.bindTrackRow(row: LinearLayout, item: TrackItem, position: Int, feed: PodcastFeed? = null) {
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
    if (h.rowBgKey != rowBg) { h.rowBgKey = rowBg; row.background = roundRect(rowBg, dp(14)) }
    if (h.focusAccentKey != th.accent) {
        h.focusAccentKey = th.accent
        h.coverBtn.foreground = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
        h.mainArea.background = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
    }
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
    val isLoading = (isFeed && feed!!.url.isNotEmpty() && loadingPodcastUrl == feed.url) || (isPl && loadingPlaylistKey == item.key)
    h.spinScrim.visibility = if (isLoading) View.VISIBLE else View.GONE
    if (!isLoading && active) {
        h.stateIv.visibility = View.VISIBLE
        h.stateIv.setImageDrawable(MuzikoIcons.drawable(if (eng?.isPlaying == true || eng?.isBuffering == true) MuzikoIcons.Kind.PAUSE else MuzikoIcons.Kind.PLAY, 0xFFFFFFFF.toInt(), dp(16)))
    } else h.stateIv.visibility = View.GONE
    h.coverBtn.setOnClickListener {
        when {
            isFeed -> enterPodcastChannel(feed!!, openQueue = false)
            isPl -> enterPlaylist(item, openQueue = false)
            active && eng != null -> eng.togglePlayPause()
            else -> onDataItemClick(position)
        }
    }
    h.titleTv.text = item.title
    h.titleTv.setTextColor(if (active) th.accent else th.text)
    h.titleTv.typeface = if (active) MUZIKO_MEDIUM_TYPEFACE else Typeface.DEFAULT

    val qKey = th.text3 xor (th.accent shl 1)
    if (h.qColorKey != qKey) {
        h.qColorKey = qKey
        h.qIv.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.MORE, th.text3, dp(16)))
        h.qIv.background = focusableBg(Color.TRANSPARENT, dp(18), th.accent)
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

    val badge = if (activeTab == "mine" || (activeTab == "online" && onlineSearchMode && selectedSource.isEmpty() && features.onlineSources.size > 1)) item.sourceLabel else ""
    if (badge.isNotEmpty()) {
        h.tagTv.visibility = View.VISIBLE; h.tagTv.text = badge; h.tagTv.setTextColor(th.text2)
        if (h.tagBgKey != th.cardHover) { h.tagBgKey = th.cardHover; h.tagTv.background = roundRect(th.cardHover, dp(7)) }
    } else {
        h.tagTv.visibility = View.GONE
    }
    h.qIv.setOnClickListener { showTrackContextMenu(it, position, alignRight = true) }
}

private fun PlayerActivity.scrollHIntoView(scroll: HorizontalScrollView, target: View) {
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

internal fun PlayerActivity.addBarChip(
    scroll: HorizontalScrollView,
    container: LinearLayout,
    label: String,
    active: Boolean,
    onClick: () -> Unit
): View {
    scroll.setOnTouchListener(null)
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

internal fun PlayerActivity.addChipSkeletons(scroll: HorizontalScrollView, container: LinearLayout) {
    scroll.scrollTo(0, 0)
    scroll.setOnTouchListener { _, _ -> true }
    val th = currentTheme
    val sw = listOf(64, 82, 68, 76, 60)
    var used = 0
    val maxW = resources.displayMetrics.widthPixels
    var i = 0
    while (used < maxW) {
        val w = dp(sw[i++ % 5])
        container.addView(View(this).apply {
            background = cardBorderBg(th.card, th.line, dp(14)).apply { alpha = 166 }
            isClickable = false
            isFocusable = false
        }, LinearLayout.LayoutParams(w, dp(32)).apply { rightMargin = dp(8) })
        used += w + dp(8)
    }
}


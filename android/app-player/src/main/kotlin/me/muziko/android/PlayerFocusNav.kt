package me.muziko.android

import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.LinearLayout
import android.widget.TextView

private fun PlayerActivity.isInSearchMode(): Boolean = when (activeTab) {
    "online" -> onlineSearchMode
    "podcast" -> podcastSearchMode
    "radio" -> radioSearchMode
    "library" -> localQueryText.isNotEmpty()
    "mine" -> mineQueryText.isNotEmpty()
    else -> false
}

internal fun PlayerActivity.syncBackCallback(unregister: Boolean = false) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    val need = !unregister && (isTv || activeDropdown != null || isInSearchMode() || nowPlayingDialog?.isShowing == true)
    if (need && backInvokedCallback == null) {
        val cb = android.window.OnBackInvokedCallback { if (!handleBackAction()) finish() }
        onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb)
        backInvokedCallback = cb
    } else if (!need && backInvokedCallback != null) {
        runCatching { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(backInvokedCallback as android.window.OnBackInvokedCallback) }
        backInvokedCallback = null
    }
}

internal fun PlayerActivity.handleBackAction(): Boolean {
    if (activeDropdown != null) { activeDropdown?.dismiss(); activeDropdown = null; syncBackCallback(); return true }
    if (nowPlayingDialog?.isShowing == true) { nowPlayingDialog?.handleBack(); return true }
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

internal fun PlayerActivity.isDescendantOf(view: View, ancestor: View): Boolean {
    if (view === ancestor) return true
    var p: android.view.ViewParent? = view.parent
    while (p != null) {
        if (p === ancestor) return true
        p = p.parent
    }
    return false
}

private fun PlayerActivity.isInBottomNav(): Boolean {
    val f = rootLayout.findFocus() ?: return false
    return isDescendantOf(f, bottomNav)
}

internal fun PlayerActivity.collectDockUnifiedItems(): List<View> = bottomNav.collectFocusables() +
    if (miniBar.visibility == View.VISIBLE) miniBar.collectFocusables() else emptyList()

internal fun PlayerActivity.focusActiveTabButton(): Boolean = (tabButtons[activeTab]?.container?.takeIf { it.isShown && it.isFocusable }
    ?: bottomNav.collectFocusables().firstOrNull())?.requestFocus() == true

internal fun PlayerActivity.focusTopBar(): Boolean {
    val target = headerWrap.collectFocusables().firstOrNull() ?: return false
    ensureHeaderFullyVisible { target.requestFocus() }
    return true
}

internal fun PlayerActivity.cancelPendingPinHeader() {
    pendingPinHeader?.let { trackListView.removeCallbacks(it) }
    pendingPinHeader = null
}

internal fun PlayerActivity.pinHeaderToTop() {
    cancelPendingPinHeader()
    trackListView.setSelectionFromTop(0, 0)
    val task = Runnable {
        pendingPinHeader = null
        if (isUiAlive() && trackListView.firstVisiblePosition <= 1) {
            trackListView.setSelectionFromTop(0, 0)
        }
    }
    pendingPinHeader = task
    trackListView.post(task)
}

internal fun PlayerActivity.moveFocusInGroup(items: List<View>, focused: View, forward: Boolean) {
    val idx = items.indexOf(focused).takeIf { it >= 0 } ?: items.indexOfFirst { isDescendantOf(focused, it) }
    if (idx >= 0) {
        val next = idx + (if (forward) 1 else -1)
        if (next in items.indices) items[next].requestFocus()
    }
}

private fun PlayerActivity.ensureHeaderFullyVisible(after: () -> Unit) {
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

internal fun PlayerActivity.focusSearchBar(): Boolean {
    if (searchBarBox.visibility != View.VISIBLE) return false
    val target = searchEt.takeIf { it.isShown && it.isFocusable }
        ?: searchBarBox.collectFocusables().firstOrNull() ?: return false
    ensureHeaderFullyVisible { target.requestFocus() }
    return true
}

internal fun PlayerActivity.focusChipRow(container: LinearLayout): Boolean {
    val scroll = container.parent as? View ?: return false
    if (scroll.visibility != View.VISIBLE || container.childCount == 0) return false
    val items = container.collectFocusables()
    if (items.isEmpty()) return false
    val active = items.firstOrNull { it.isSelected || (it as? TextView)?.typeface?.isBold == true } ?: items.first()
    ensureHeaderFullyVisible { active.requestFocus() }
    return true
}

internal fun PlayerActivity.focusHeaderFromListTop() {
    ensureHeaderFullyVisible {
        if (!focusChipRow(cardsContainer) && !focusChipRow(chipsContainer) && !focusSearchBar()) {
            focusTopBar()
        }
    }
}

internal fun PlayerActivity.focusFirstContentItemOrDock(): Boolean {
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

internal fun PlayerActivity.focusContentFromDock() {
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

internal fun PlayerActivity.findVisibleCellView(rowPos: Int, colIdx: Int, fallback: Boolean = true, subIdx: Int = 1): View? {
    val listPos = rowPos + trackListView.headerViewsCount
    val childIdx = listPos - trackListView.firstVisiblePosition
    if (childIdx !in 0 until trackListView.childCount) return null
    val rowView = trackListView.getChildAt(childIdx) ?: return null
    val cols = activeListCols().coerceAtLeast(1)
    if (cols == 1) return rowView.takeIf { it.visibility == View.VISIBLE }?.let { trackCellSubView(it, subIdx) }
    val vg = rowView as? ViewGroup ?: return null
    val direct = vg.getChildAt(colIdx)?.takeIf { it.visibility == View.VISIBLE }?.let { trackCellSubView(it, subIdx) }
    if (direct != null || !fallback) return direct
    for (c in (vg.childCount - 1) downTo 0) {
        vg.getChildAt(c)?.takeIf { it.visibility == View.VISIBLE }?.let { trackCellSubView(it, subIdx) }?.let { return it }
    }
    return null
}

internal fun PlayerActivity.focusListCell(targetRow: Int, targetCol: Int, movingDown: Boolean = true, subIdx: Int = 1) {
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
    val cell = findVisibleCellView(row, col, subIdx = subIdx)
    if (rowView != null && cell != null && rowView.top >= safeTop && rowView.bottom <= safeBottom) {
        cell.requestFocus()
        return
    }
    val estRowH = rowView?.height?.takeIf { it > 0 } ?: dp(68)
    val targetY = if (movingDown) (safeBottom - estRowH - dp(8)).coerceAtLeast(safeTop) else (safeTop + dp(6))
    trackListView.setSelectionFromTop(listPos, targetY)
    trackListView.post {
        if (!isUiAlive()) return@post
        findVisibleCellView(row, col, subIdx = subIdx)?.requestFocus()
    }
}

internal fun PlayerActivity.focusNearestVisibleListCell(fromBottom: Boolean) {
    val rowCount = currentListAdapter()?.count ?: 0
    if (rowCount <= 0) return
    val safeTop = trackListView.paddingTop
    val safeBottom = (trackListView.height - trackListView.paddingBottom).coerceAtLeast(safeTop + dp(64))
    val headerCount = trackListView.headerViewsCount
    val range = if (fromBottom) (trackListView.childCount - 1) downTo 0 else 0 until trackListView.childCount
    for (strict in listOf(true, false)) {
        for (i in range) {
            val dataRow = trackListView.firstVisiblePosition + i - headerCount
            if (dataRow !in 0 until rowCount) continue
            val v = trackListView.getChildAt(i) ?: continue
            val ok = if (strict) v.top >= safeTop && v.bottom <= safeBottom else v.bottom > safeTop + dp(8) && v.top < safeBottom - dp(8)
            if (ok) { focusListCell(dataRow, 0, movingDown = fromBottom); return }
        }
    }
    focusListCell(if (fromBottom) rowCount - 1 else 0, 0, movingDown = fromBottom)
}

internal fun PlayerActivity.preserveBarFocus(rebuild: () -> Unit) {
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

internal fun PlayerActivity.preserveFocusInContainer(container: ViewGroup, rebuild: () -> Unit) {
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
    if (hadFocus && (!container.isInTouchMode || isTv)) {
        val items = container.collectFocusables()
        if (items.isNotEmpty()) {
            val target = savedKey?.let { k -> items.firstOrNull { it.focusKey() == k } }
                ?: items[savedIdx.coerceIn(0, items.lastIndex)]
            target.requestFocus()
            if (container === chipsContainer || container === cardsContainer || container === searchLeftSlot) {
                ensureHeaderFullyVisible { if (target.isAttachedToWindow && !target.hasFocus()) target.requestFocus() }
            }
        }
    }
}

internal fun PlayerActivity.notifyAdapterPreservingFocus(adapter: BaseAdapter) {
    val focused = rootLayout.findFocus()
    val saved = focused?.takeIf { isDescendantOf(it, trackListView) }?.let(::findCellFocusInfo)
    adapter.notifyDataSetChanged()
    if (saved != null && (!rootLayout.isInTouchMode || isTv)) {
        trackListView.post {
            if (!isUiAlive()) return@post
            val cur = rootLayout.findFocus()
            if (cur == null || cur === trackListView || isDescendantOf(cur, headerWrap)) {
                val count = currentListAdapter()?.count ?: 0
                if (count > 0) focusListCell(saved.rowPos.coerceAtMost(count - 1), saved.colIdx, subIdx = saved.subIdx)
            }
        }
    }
}

internal fun PlayerActivity.restoreFocusAfterRefresh() {
    if ((!rootLayout.isInTouchMode || isTv) && trackListView.visibility == View.VISIBLE &&
        (currentListAdapter()?.count ?: 0) > 0 && (restoreListFocusPending || currentFocus == null)) {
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


package me.muziko.android

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.SystemClock
import android.view.View
import android.view.animation.AccelerateDecelerateInterpolator
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout

internal fun PlayerActivity.triggerPlayOrFallback() {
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

internal fun PlayerActivity.currentTabPlayableTracks(): List<TrackItem> = when (activeTab) {
    "library" -> localTracks.filter { it.kind != "playlist" }
    "podcast" -> emptyList()
    "online" -> if (!onlineSearchMode && activeBoardIsPlaylists()) emptyList() else displayedTracks
    "mine" -> if (showingPodcastChannelList || mineMode == UserStore.PL_LOCAL || mineMode.startsWith("cloud:")) emptyList() else displayedTracks
    else -> displayedTracks
}

private fun PlayerActivity.firstVisiblePodcastFeed(): PodcastFeed? = when {
    activeTab == "podcast" -> displayedPodcastFeeds.firstOrNull()
    activeTab == "mine" && showingPodcastChannelList -> displayedPodcastFeeds.firstOrNull()
    else -> null
}

internal fun PlayerActivity.pickPodcastResumeIndex(eps: List<TrackItem>): Int {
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

internal fun PlayerActivity.cancelActiveTabLoading() {
    slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null
    slowNoticeOverlay.visibility = View.GONE
    when (activeTab) {
        "online" -> { invalidateOnlineRequests(); renderOnlineTab() }
        "podcast" -> { invalidatePodcastRequests(); renderPodcastTab() }
        "radio" -> { invalidateRadioRequests(); renderRadioTab() }
    }
}

private fun PlayerActivity.syncListLoadingVisual(loading: Boolean, hasContent: Boolean, hasError: Boolean) {
    slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null
    slowNoticeOverlay.visibility = View.GONE
    val networkTab = activeTab == "online" || activeTab == "podcast" || activeTab == "radio"
    syncListSkeleton(networkTab && loading && !hasContent && !hasError)
    syncSweepBar(networkTab && loading && !hasError)
    trackListView.animate().alpha(if (networkTab && loading && hasContent) 0.48f else 1f).setDuration(160).start()
    if (networkTab && loading && !hasError) {
        val scheduledTab = activeTab
        slowLoadRunnable = Runnable { if (isUiAlive() && activeTab == scheduledTab && !downloadRunning) slowNoticeOverlay.visibility = View.VISIBLE }.also { main.postDelayed(it, 5000) }
    }
}

private fun PlayerActivity.resolveMineTab(): String {
    val cloudSrcs = loggedInUserPlaylistSources()
    val has: (String) -> Boolean = {
        when {
            it == "hist" -> history.isNotEmpty()
            it == "fav" -> favorites.isNotEmpty()
            it == "podcast" -> (!connected || features.podcast) && (userStore.getPodcastSubs().isNotEmpty() || userStore.getPodcastFavEpisodes().isNotEmpty())
            it == "radio" -> (!connected || features.radio) && userStore.getRadioSubs().isNotEmpty()
            it == UserStore.PL_LOCAL -> true
            it.startsWith("cloud:") -> !vipsLoaded || cloudSrcs.contains(it.removePrefix("cloud:"))
            else -> false
        }
    }
    val saved = userStore.getMineTab()
    return if (has(saved)) saved else listOf("hist", "fav", "podcast", "radio").firstOrNull(has) ?: "hist"
}

internal fun PlayerActivity.setSearchTextSilently(text: String) {
    suppressSearchWatcher = true
    try {
        searchEt.setText(text)
        searchEt.setSelection(text.length)
        syncSearchBarChrome()
    } finally {
        suppressSearchWatcher = false
    }
}

internal fun PlayerActivity.clearCurrentSearch(collapse: Boolean) {
    setSearchTextSilently("")
    when (activeTab) {
        "online" -> { onlineQueryText = ""; if (onlineSearchMode) performSearch() }
        "library" -> { if (localQueryText.isNotEmpty()) { localQueryText = ""; loadLocalPage(reset = true) } }
        "podcast" -> { podcastQueryText = ""; if (podcastSearchMode) performSearch() else renderPodcastTab() }
        "radio" -> { radioQueryText = ""; if (radioSearchMode) performSearch() else renderRadioTab() }
        "mine" -> { mineQueryText = ""; renderMineTab(rebuildChips = false) }
    }
    if (collapse) {
        searchEt.clearFocus()
        (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(searchEt.windowToken, 0)
        syncSearchBarChrome()
    }
}

internal fun PlayerActivity.syncSearchFieldBorder(
    focused: Boolean = isSearchEtReady && searchEt.hasFocus(),
    windowFocused: Boolean = hasWindowFocus()
) {
    if (!isSearchFieldReady) return
    val th = currentTheme
    val showTvRing = focused && windowFocused && (isTv || !searchFieldBox.isInTouchMode)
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

internal fun PlayerActivity.syncSearchBarChrome() {
    if (!isSearchEtReady) return
    val hasText = searchEt.text?.isNotEmpty() == true
    val showSubmit = hasText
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

private fun PlayerActivity.syncSearchInputForTab(tab: String) {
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

internal fun PlayerActivity.syncSweepBar(on: Boolean) {
    sweepPending?.let(main::removeCallbacks); sweepPending = null
    if (on) {
        if (sweepShownAt > 0L) { sweepBarActive = true; updateScanBarVisibility(); return }
        sweepPending = Runnable { sweepPending = null; sweepShownAt = SystemClock.uptimeMillis(); sweepBarActive = true; updateScanBarVisibility() }.also { main.postDelayed(it, 2000L) }
    } else if (sweepShownAt == 0L) {
        sweepBarActive = false; updateScanBarVisibility(); finishPullRefresh?.invoke(false)
    } else {
        val wait = (1000L - (SystemClock.uptimeMillis() - sweepShownAt)).coerceAtLeast(0L)
        sweepShownAt = 0L
        finishPullRefresh?.invoke(false)
        if (wait <= 0L) { sweepBarActive = false; updateScanBarVisibility() }
        else sweepPending = Runnable { sweepPending = null; sweepBarActive = false; updateScanBarVisibility() }.also { main.postDelayed(it, wait) }
    }
}
internal fun PlayerActivity.syncLocalScanBar(on: Boolean) { if (activeTab == "library") syncSweepBar(on) }

private fun PlayerActivity.updateScanBarVisibility() {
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

internal fun PlayerActivity.showSearchIme() {
    if (!isUiAlive() || !isSearchEtReady) return
    searchEt.requestFocus()
    searchEt.setSelection(searchEt.text?.length ?: 0)
    fun open(allowForced: Boolean): Boolean {
        if (!isUiAlive() || !searchEt.hasFocus()) return true
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            searchEt.windowInsetsController?.show(android.view.WindowInsets.Type.ime())
        }
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return false
        @Suppress("DEPRECATION")
        return imm.showSoftInput(searchEt, InputMethodManager.SHOW_IMPLICIT) ||
            (allowForced && imm.showSoftInput(searchEt, InputMethodManager.SHOW_FORCED))
    }
    searchEt.post {
        if (!open(allowForced = false)) {
            searchEt.postDelayed({ open(allowForced = true) }, 120L)
        }
    }
}

internal fun PlayerActivity.hideKeyboard() {
    activeDropdown?.dismiss()
    val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
    imm?.hideSoftInputFromWindow((currentFocus ?: searchEt).windowToken, 0)
    if (searchEt.hasFocus()) {
        searchEt.clearFocus()
        rootLayout.requestFocus()
    }
}

internal fun PlayerActivity.refreshCurrentTab() {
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
            loadCloudPlaylists(mineMode.removePrefix("cloud:"), refresh = true)
        } else {
            refreshPersonalStateFromStore(); renderMineTab()
        }
    }
}

internal fun PlayerActivity.switchTab(tab: String) {
    hideKeyboard()
    activeDropdown?.dismiss()
    val wasNp = nowPlayingDialog?.isShowing == true
    if (wasNp) nowPlayingDialog?.dismiss()
    val sameTab = activeTab == tab
    if (sameTab) {
        if (wasNp) return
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
    finishPullRefresh?.invoke(true)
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
        cancelPendingPinHeader()
        trackListView.setSelectionFromTop(saved.first, saved.second)
    } else {
        pinHeaderToTop()
    }
    fadeListContent()
}

internal fun PlayerActivity.fadeListContent() {
    listCardWrap.animate().cancel()
    listCardWrap.alpha = 0.35f
    listCardWrap.animate().alpha(1f).setDuration(120L).start()
}

internal fun PlayerActivity.updateTabStyles() {
    val th = currentTheme
    for ((k, holder) in tabButtons) {
        val active = k == activeTab && nowPlayingDialog?.isShowing != true
        val fg = if (active) th.accent else th.text3
        holder.icon.setImageDrawable(MuzikoIcons.drawable(holder.kind, fg, dp(20)))
        holder.label.setTextColor(fg)
        holder.container.background = focusableBg(if (active) th.accentSoft else Color.TRANSPARENT, dp(16), th.accent)
    }
}

internal fun PlayerActivity.renderActiveTab() = preserveBarFocus {
    slowLoadRunnable?.let { main.removeCallbacks(it) }; slowLoadRunnable = null; slowNoticeOverlay.visibility = View.GONE
    syncListSkeleton(false)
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
    restoreFocusAfterRefresh()
}

internal fun PlayerActivity.syncLoadMoreFooter() {
    if (!isLoadMoreFooterReady) return
    val (show, loading, label) = when {
        activeTab == "online" && boardHasMore && onlineTracks.isNotEmpty() ->
            Triple(true, boardLoadingMore, if (boardLoadingMore) tr("加载中…", "Loading…") else tr("加载更多", "Load more"))
        activeTab == "library" && localRawOffset < localTotal && localTracks.isNotEmpty() -> {
            val rem = (localTotal - localRawOffset).coerceAtLeast(1)
            Triple(true, localLoadingMore, if (localLoadingMore) tr("加载中…", "Loading…") else tr("加载更多（剩余 $rem 首）", "Load more ($rem left)"))
        }
        else -> Triple(false, false, "")
    }
    val refocus = !show && loadMoreFooterBtn.hasFocus()
    loadMoreFooterWrap.setPadding(0, if (show) dp(10) else 0, 0, if (show) dp(12) else 0)
    loadMoreFooterBtn.visibility = if (show) View.VISIBLE else View.GONE
    loadMoreFooterWrap.visibility = if (show) View.VISIBLE else View.GONE
    if (refocus) focusContentFromDock()
    if (show) {
        loadMoreFooterBtn.text = label
        loadMoreFooterBtn.isEnabled = !loading
        loadMoreFooterBtn.alpha = if (loading) 0.38f else 1f
    }
}

private fun PlayerActivity.shortSourceLabel(src: String): String = features.sourceShortName(src)

internal fun PlayerActivity.renderOnlineTab() = preserveBarFocus { renderOnlineTabImpl() }
private fun PlayerActivity.renderOnlineTabImpl() {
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
    if (visibleBoards.isEmpty() && boardLoading && !onlineSearchMode) {
        addChipSkeletons(cardsScroll, cardsContainer)
    } else {
        for (b in visibleBoards) {
            addBarChip(cardsScroll, cardsContainer, b.name, !onlineSearchMode && b.id == activeBoardId) { loadBoard(b.id) }
        }
    }
    cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE

    val errMsg = features.remoteError.ifEmpty { boardError.orEmpty() }
    val showErr = !boardLoading && errMsg.isNotEmpty() && onlineTracks.isEmpty()
    syncListLoadingVisual(boardLoading, onlineTracks.isNotEmpty(), showErr)
    displayedTracks = onlineTracks
    updateHeaderActions()
    if (showErr) {
        updateEmptyHint(
            errMsg,
            actionLabel = tr("重试", "Retry"),
            onAction = { if (features.remoteError.isNotEmpty()) connectAndLoad() else refreshCurrentTab() },
            isError = true
        )
    } else {
        val emptyMsg = when {
            !connected -> ""
            boardLoading && activeBoardIsPlaylists() -> tr("正在加载歌单…", "Loading playlists…")
            boardLoading -> tr("正在加载曲目…", "Loading tracks…")
            onlineSearchMode -> tr("未找到匹配结果", "No matching results")
            activeBoardIsPlaylists() -> tr("暂无歌单，可输入关键词搜索或粘贴歌单链接", "No playlists — search or paste a playlist URL")
            visibleBoards.isEmpty() -> tr("输入歌名或歌手搜索", "Search by song or artist")
            else -> tr("选择榜单或输入歌名搜索", "Pick a chart or search")
        }
        updateEmptyHint(emptyMsg)
    }
    trackAdapter.notifyDataSetChanged()
    syncLoadMoreFooter()
}

private fun PlayerActivity.scheduleLocalScanPoll() {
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

internal fun PlayerActivity.loadLocalPage(reset: Boolean) {
    if (!reset && (localLoadingMore || localRawOffset >= localTotal)) return
    val offset = if (reset) 0 else localRawOffset
    val dir = selectedLocalDir
    val query = localQueryText
    val req = beginLocalRequest(if (reset) "reset" else "more", query, dir)
    localLoadingMore = true
    if (reset) localError = null
    if (!reset) syncLoadMoreFooter()
    val wantDirs = reset && (localDirs.isEmpty() || localScanning)
    runIo {
        try {
            val res = client.fetchLocalDetailed(dir = dir, query = query, offset = offset, limit = LOCAL_PAGE_SIZE, includeDirs = wantDirs)
            val reloadedVips = if (res.transfer?.health != null) runCatching { client.fetchVips() }.getOrDefault(emptyList()) else null
            main.post {
                if (!isLocalRequestActive(req)) return@post
                localLoadingMore = false
                localError = null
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
                val msg = e.message?.takeIf { it.isNotEmpty() } ?: tr("加载曲库失败", "Failed to load library")
                localError = msg
                if (localTracks.isNotEmpty()) toast(msg, isError = true)
                if (activeTab == "library") renderLibraryTab()
            }
        }
    }
}

internal fun PlayerActivity.rescanLocalLibrary(silent: Boolean = false) {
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
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("重扫失败", "Rescan failed"), isError = true)
                renderLibraryTab()
            }
        }
    }
}

internal fun PlayerActivity.renderLibraryTab() = preserveBarFocus { renderLibraryTabImpl() }
private fun PlayerActivity.renderLibraryTabImpl() {
    cardsScroll.visibility = View.GONE
    hasSearchLeftCapsule = false
    searchLeftSlot.removeAllViews()
    searchLeftSlot.visibility = View.GONE
    searchEt.hint = tr("歌曲、歌手或天书", "Song, artist, or Tianshu")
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
    val libErr = features.remoteError.ifEmpty { localError.orEmpty() }
    val showErr = !localScanning && libErr.isNotEmpty() && localTracks.isEmpty()
    syncListSkeleton((localScanning || localLoadingMore) && localTracks.isEmpty() && !showErr)
    if (showErr) {
        updateEmptyHint(
            libErr,
            actionLabel = tr("重试", "Retry"),
            onAction = { if (features.remoteError.isNotEmpty()) connectAndLoad() else loadLocalPage(reset = true) },
            isError = true
        )
    } else {
        val showPickDir = connected && !localScanning && !features.isRemote && localTracks.isEmpty() && localQueryText.isEmpty() && selectedLocalDir.isEmpty()
        updateEmptyHint(
            when {
                !connected -> ""
                localScanning -> tr("正在扫描曲库…", "Scanning library…")
                features.isRemote -> tr("远程曲库暂无音频", "No tracks in remote library")
                showPickDir -> tr("暂无本地音频", "No local audio")
                else -> tr("没有匹配的曲目", "No matching tracks")
            },
            actionLabel = if (showPickDir) tr("选择目录", "Choose Folder") else null,
            onAction = if (showPickDir) ({ openMusicDirPicker() }) else null
        )
    }
    syncLoadMoreFooter()
    restoreFocusAfterRefresh()
}

private fun PlayerActivity.ensureListAdapter(target: android.widget.BaseAdapter, isPodcastList: Boolean) {
    if (showingPodcastChannelList != isPodcastList || currentListAdapter() !== target) {
        val keepTop = trackListView.firstVisiblePosition <= 1
        showingPodcastChannelList = isPodcastList
        trackListView.adapter = target
        if (keepTop) pinHeaderToTop()
    }
}

private fun PlayerActivity.ensureTrackAdapter() = ensureListAdapter(trackAdapter, isPodcastList = false)

internal fun PlayerActivity.renderPodcastTab() = preserveBarFocus { renderPodcastTabImpl() }
private fun PlayerActivity.renderPodcastTabImpl() {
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
        selectedPodcastCat = ""
        userStore.setPodcastSource(src)
        exitSearchMode("podcast")
        podcastSearchResults = emptyList()
        if (features.feedIsRemote("podcast", src)) loadPodcastBoard(activePodcastBoardId)
        else if (podcastFeeds.isEmpty()) loadBuiltinPodcastFeeds()
        else renderPodcastTab()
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
                        selectedPodcastCat = ""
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
        if (podcastBoards.isEmpty() && podcastLoading && !podcastSearchMode) {
            addChipSkeletons(cardsScroll, cardsContainer)
        } else {
            for (b in podcastBoards) {
                addBarChip(cardsScroll, cardsContainer, b.name, !podcastSearchMode && activePodcastBoardId == b.id) { loadPodcastBoard(b.id) }
            }
        }
    } else if (!podcastSearchMode) {
        val cats = podcastFeeds.map { it.category.trim() }.filter { it.isNotEmpty() }.distinct()
        if (selectedPodcastCat.isNotEmpty() && selectedPodcastCat !in cats) selectedPodcastCat = ""
        if (cats.size >= 2) {
            val pickCat: (String) -> Unit = { cat ->
                if (selectedPodcastCat != cat) {
                    selectedPodcastCat = cat
                    renderPodcastTab()
                    fadeListContent()
                }
            }
            addBarChip(cardsScroll, cardsContainer, tr("全部 (${podcastFeeds.size})", "All (${podcastFeeds.size})"), selectedPodcastCat.isEmpty()) { pickCat("") }
            for (c in cats) {
                val cnt = podcastFeeds.count { it.category.trim() == c }
                addBarChip(cardsScroll, cardsContainer, "$c ($cnt)", selectedPodcastCat == c) { pickCat(c) }
            }
        }
    }
    cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE


    ensureListAdapter(podcastFeedAdapter, isPodcastList = true)
    val podQ = podcastQueryText.trim().lowercase()
    displayedPodcastFeeds = when {
        podcastSearchMode -> podcastSearchResults
        !isPodRemote -> podcastFeeds.filter { f ->
            val cat = f.category.trim()
            (selectedPodcastCat.isEmpty() || cat == selectedPodcastCat) &&
                (podQ.isEmpty() || f.name.lowercase().contains(podQ) || cat.lowercase().contains(podQ))
        }
        else -> podcastListFeeds
    }
    updateHeaderActions()
    val empty = displayedPodcastFeeds.isEmpty()
    val podErr = features.remoteError.ifEmpty { podcastError.orEmpty() }
    val showErr = !podcastLoading && podErr.isNotEmpty() && empty
    syncListLoadingVisual(podcastLoading, !empty, showErr)
    if (showErr) {
        updateEmptyHint(
            podErr,
            actionLabel = tr("重试", "Retry"),
            onAction = { if (features.remoteError.isNotEmpty()) connectAndLoad() else refreshCurrentTab() },
            isError = true,
            empty = true
        )
    } else {
        updateEmptyHint(
            when {
                !connected -> ""
                podcastLoading -> tr("正在加载播客榜单…", "Loading podcasts…")
                else -> tr("暂无播客频道，可输入关键词搜索", "No podcasts — search by keyword")
            },
            empty = empty
        )
    }
    podcastFeedAdapter.notifyDataSetChanged()
    restoreFocusAfterRefresh()
}

internal fun PlayerActivity.renderRadioTab() = preserveBarFocus { renderRadioTabImpl() }
private fun PlayerActivity.renderRadioTabImpl() {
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
        selectedRadioCat = ""
        userStore.setRadioSource(src)
        exitSearchMode("radio")
        if (!features.feedIsRemote("radio", src)) {
            if (radios.isEmpty()) loadBuiltinRadios() else renderRadioTab()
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
                        selectedRadioCat = ""
                        userStore.setRadioSource(rid)
                        exitSearchMode("radio")
                        activeRadioBoardId = ""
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
                if (radioBoards.isEmpty() && radioLoading && !radioSearchMode) {
                    addChipSkeletons(cardsScroll, cardsContainer)
                } else {
                    for (b in radioBoards) {
                        addBarChip(cardsScroll, cardsContainer, b.name, !radioSearchMode && activeRadioBoardId == b.id) { loadRadioBoard(b.id) }
                    }
                }
            }
            cardsScroll.visibility = if (cardsContainer.childCount > 0) View.VISIBLE else View.GONE
            if (radioSearchMode) radioSearchResults else if (q.isEmpty() || isRegion) radioPublicStations else radioPublicStations.filter { r ->
                r.title.lowercase().contains(q) || r.displayCategory.lowercase().contains(q) || r.tags.lowercase().contains(q)
            }
        }

        else -> {
            cardsScroll.visibility = View.VISIBLE
            val cats = radios.map { it.displayCategory }.distinct()
            if (selectedRadioCat.isNotEmpty() && selectedRadioCat !in cats) selectedRadioCat = ""
            val pickCat: (String) -> Unit = { cat ->
                if (selectedRadioCat != cat) {
                    selectedRadioCat = cat
                    renderRadioTab()
                    fadeListContent()
                }
            }
            addBarChip(cardsScroll, cardsContainer, tr("全部 (${radios.size})", "All (${radios.size})"), selectedRadioCat.isEmpty()) {
                pickCat("")
            }
            for (c in cats) {
                val cnt = radios.count { it.displayCategory == c }
                addBarChip(cardsScroll, cardsContainer, "$c ($cnt)", selectedRadioCat == c) {
                    pickCat(c)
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
    val radErr = features.remoteError.ifEmpty { radioError.orEmpty() }
    val showErr = !radioLoading && radErr.isNotEmpty() && displayedTracks.isEmpty()
    syncListLoadingVisual(radioLoading, displayedTracks.isNotEmpty(), showErr)
    if (showErr) {
        updateEmptyHint(
            radErr,
            actionLabel = tr("重试", "Retry"),
            onAction = { if (features.remoteError.isNotEmpty()) connectAndLoad() else refreshCurrentTab() },
            isError = true
        )
    } else {
        updateEmptyHint(
            when {
                !connected -> ""
                radioLoading -> tr("正在加载电台榜单…", "Loading radio stations…")
                else -> tr("暂无匹配电台，输入关键词点击「搜索」可在线发现", "No matching stations — search to discover online")
            }
        )
    }
    trackAdapter.notifyDataSetChanged()
    restoreFocusAfterRefresh()
}

internal fun <T> PlayerActivity.sortByPref(list: List<T>, titleFn: (T) -> String, artistFn: (T) -> String = { "" }, mode: String = userStore.getSort()): List<T> {
    if (mode.isEmpty() || list.size <= 1) return list
    val byArtist = mode.startsWith("artist")
    val sign = if (mode.endsWith("_desc")) -1 else 1
    return list.sortedWith { a, b ->
        val cmp = if (byArtist) zhCollator.compare(artistFn(a).ifBlank { titleFn(a) }, artistFn(b).ifBlank { titleFn(b) }) else zhCollator.compare(titleFn(a), titleFn(b))
        sign * (if (cmp == 0 && byArtist) zhCollator.compare(titleFn(a), titleFn(b)) else cmp)
    }
}

private fun PlayerActivity.sortLocalItems(list: List<TrackItem>, mode: String = userStore.getSort()): List<TrackItem> {
    if (mode.isEmpty() || list.size <= 1) return list
    val (dirs, tracks) = list.partition { it.kind == "playlist" }
    val dirMode = if (mode.endsWith("_desc")) "title_desc" else "title"
    return sortByPref(dirs, { it.title }, { it.artist }, dirMode) + sortByPref(tracks, { it.title }, { it.artist }, mode)
}

internal fun PlayerActivity.applyLocalSort() {
    localTracks = sortLocalItems(rawLocalTracks).toMutableList()
}

internal fun PlayerActivity.renderMineTab(rebuildChips: Boolean = true) = preserveBarFocus { renderMineTabImpl(rebuildChips) }
private fun PlayerActivity.renderMineTabImpl(rebuildChips: Boolean = true) {
    searchEt.hint = tr("名称、歌手或天书", "Name, artist, or Tianshu")
    cardsScroll.visibility = View.GONE

    val podSubs = userStore.getPodcastSubs()
    val podFavEps = userStore.getPodcastFavEpisodes()
    val podCount = podSubs.size + podFavEps.size
    val radSubs = userStore.getRadioSubs()
    val cloudSrcs = loggedInUserPlaylistSources()
    val customPls = playlists.filterNot { UserStore.isBuiltinPlaylist(it.id) }

    if ((mineMode == "podcast" && ((connected && !features.podcast) || podCount == 0)) ||
        (mineMode == "radio" && ((connected && !features.radio) || radSubs.isEmpty())) ||
        (mineMode.startsWith("cloud:") && vipsLoaded && !cloudSrcs.contains(mineMode.removePrefix("cloud:"))) ||
        mineMode.startsWith("playlist:")) {
        mineMode = "hist"; userStore.setMineTab("hist")
    }

    if (rebuildChips) {
        chipsContainer.removeAllViews()
        fun switchMine(mode: String) {
            if (mineMode == mode) return
            mineMode = mode; userStore.setMineTab(mode); renderMineTab(); fadeListContent()
        }
        addBarChip(chipsScroll, chipsContainer, tr("最近播放", "Recent"), mineMode == "hist") {
            switchMine("hist")
        }
        addBarChip(chipsScroll, chipsContainer, if (favorites.isEmpty()) tr("音乐收藏", "Music") else tr("音乐收藏 (${favorites.size})", "Music (${favorites.size})"), mineMode == "fav") {
            switchMine("fav")
        }
        if ((!connected || features.podcast) && podCount > 0) {
            addBarChip(chipsScroll, chipsContainer, tr("播客收藏 ($podCount)", "Podcast ($podCount)"), mineMode == "podcast") {
                switchMine("podcast")
            }
        }
        if ((!connected || features.radio) && radSubs.isNotEmpty()) {
            addBarChip(chipsScroll, chipsContainer, tr("电台收藏 (${radSubs.size})", "Radio (${radSubs.size})"), mineMode == "radio") {
                switchMine("radio")
            }
        }
        val localLbl = if (customPls.isEmpty()) tr("自建歌单", "Playlists") else tr("自建歌单 (${customPls.size})", "Playlists (${customPls.size})")
        addBarChip(chipsScroll, chipsContainer, localLbl, mineMode == UserStore.PL_LOCAL) {
            switchMine(UserStore.PL_LOCAL)
        }
        for (s in cloudSrcs) {
            val base = features.sourceMeta.firstOrNull { it.id == s }?.playlistName.orEmpty().ifEmpty { features.sourceShortName(s) }
            val cnt = cloudPlaylists[s]?.size ?: 0
            val lbl = if (cnt > 0) "$base ($cnt)" else base
            val key = "cloud:$s"
            addBarChip(chipsScroll, chipsContainer, lbl, mineMode == key) {
                switchMine(key)
                if (!cloudPlaylists.containsKey(s) && !cloudPlLoading.contains(s)) loadCloudPlaylists(s)
            }
        }
    }

    val q = mineQueryText.trim().lowercase()
    fun filterTracks(src: List<TrackItem>): List<TrackItem> = if (q.isEmpty()) src else src.filter {
        it.title.lowercase().contains(q) || it.artist.lowercase().contains(q) || it.album.lowercase().contains(q)
    }
    displayedPodcastFeeds = emptyList()
    if (mineMode == UserStore.PL_LOCAL) {
        val filtered = (if (q.isEmpty()) customPls else customPls.filter { it.name.lowercase().contains(q) }).map { pl ->
            TrackItem(key = "_local:${pl.id}", kind = "playlist", title = pl.name, artist = if (pl.items.isNotEmpty()) tr("${pl.items.size} 首", "${pl.items.size} tracks") else tr("空歌单", "Empty"), source = "_local", rid = pl.id, pic = pl.items.firstOrNull { it.pic.isNotEmpty() }?.pic.orEmpty(), url = "")
        }
        ensureTrackAdapter()
        displayedTracks = sortByPref(filtered, { it.title })
        updateHeaderActions()
        updateEmptyHint(
            if (q.isNotEmpty()) tr("没有匹配的歌单", "No matching playlists") else tr("暂无自建歌单", "No playlists yet"),
            empty = filtered.isEmpty()
        )
        trackAdapter.notifyDataSetChanged()
        return
    }
    if (mineMode.startsWith("cloud:")) {
        val src = mineMode.removePrefix("cloud:")
        if (vipsLoaded && !cloudPlaylists.containsKey(src) && !cloudPlLoading.contains(src) && !cloudPlErrors.containsKey(src)) loadCloudPlaylists(src)
        val allPls = cloudPlaylists[src].orEmpty()
        val filtered = if (q.isEmpty()) allPls else allPls.filter { it.title.lowercase().contains(q) || it.artist.lowercase().contains(q) }
        ensureTrackAdapter()
        displayedTracks = sortByPref(filtered, { it.title }, { it.artist })
        updateHeaderActions()
        val cloudErr = cloudPlErrors[src].orEmpty()
        val cloudLoading = cloudPlLoading.contains(src)
        syncListSkeleton(cloudLoading && filtered.isEmpty() && cloudErr.isEmpty())
        if (!cloudLoading && cloudErr.isNotEmpty() && filtered.isEmpty()) {
            updateEmptyHint(
                cloudErr,
                actionLabel = tr("重试", "Retry"),
                onAction = { loadCloudPlaylists(src, refresh = true) },
                isError = true,
                empty = true
            )
        } else {
            updateEmptyHint(
                when {
                    cloudLoading || !vipsLoaded -> tr("正在加载云端歌单…", "Loading cloud playlists…")
                    q.isNotEmpty() -> tr("没有匹配的歌单", "No matching playlists")
                    else -> tr("暂无云端歌单", "No cloud playlists")
                },
                empty = filtered.isEmpty()
            )
        }
        trackAdapter.notifyDataSetChanged()
        return
    }
    if (mineMode == "podcast") {
        val fSubs = sortByPref(if (q.isEmpty()) podSubs else podSubs.filter { it.name.lowercase().contains(q) || it.category.lowercase().contains(q) }, { it.name })
        val fEps = sortByPref(filterTracks(podFavEps), { it.title }, { it.artist })
        if (fSubs.isNotEmpty()) {
            ensureListAdapter(podcastFeedAdapter, isPodcastList = true)
            displayedPodcastFeeds = fSubs
            displayedTracks = fEps
            updateHeaderActions()
            emptyHintIcon.visibility = View.GONE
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

private fun PlayerActivity.updateEmptyHint(
    msg: String,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    isError: Boolean = false,
    empty: Boolean = displayedTracks.isEmpty()
) {
    val th = currentTheme
    emptyHintIcon.visibility = if (empty && isError) View.VISIBLE else View.GONE
    if (empty && isError) {
        emptyHintIcon.setImageDrawable(MuzikoIcons.drawable(MuzikoIcons.Kind.ALERT, th.danger, dp(32)))
        emptyHintTv.setTextColor(th.text2)
    } else {
        emptyHintTv.setTextColor(th.text3)
    }
    emptyHintTv.text = msg
    if (empty && actionLabel != null && onAction != null) {
        emptyActionBtn.text = actionLabel
        emptyActionBtn.setOnClickListener { onAction() }
        emptyActionBtn.visibility = View.VISIBLE
    } else {
        emptyActionBtn.visibility = View.GONE
    }
    val show = empty && (!isListSkeletonReady || listSkeletonBox.visibility != View.VISIBLE)
    emptyHintBox.visibility = if (show) View.VISIBLE else View.GONE
    if (show) syncListOverlayTop(emptyHintBox)
}

// MARK: - 独立弹窗：关于（全面对标 macOS / Web #coreModal：自动+5色主题、应用信息、服务信息 1 分钟刷新运行时长）


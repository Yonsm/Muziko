package me.muziko.android

import android.app.Dialog
import android.content.Context
import android.graphics.Color
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import android.widget.TextView

internal fun PlayerActivity.activeBoardIsPlaylists(): Boolean =
    boards.firstOrNull { it.id == activeBoardId }?.isPlaylists == true

internal fun PlayerActivity.loggedInUserPlaylistSources(): List<String> =
    if (features.readOnly) emptyList() else features.sourceMeta.filter { m -> m.hasUserPlaylists && vips.any { it.platform == m.id && it.loggedIn && it.tokenState != "invalid" } }.map { it.id }

internal fun PlayerActivity.exportablePlaylistSources(): List<String> =
    if (features.readOnly) emptyList() else features.sourceMeta.filter { m -> m.canExportPlaylist && vips.any { it.platform == m.id && it.loggedIn && it.tokenState != "invalid" } }.map { it.id }

internal fun PlayerActivity.syncableTracks(items: List<TrackItem>): List<TrackItem> =
    items.filter { it.kind != "radio" && it.kind != "podcast" && it.title.isNotEmpty() }

internal fun PlayerActivity.performSearch() {
    hideKeyboard()
    val q = searchEt.text.toString().trim()
    when (activeTab) {
        "online" -> {
            onlineQueryText = q
            if (q.isEmpty()) {
                onlineSearchMode = false
                boardQuery = ""
                boardHasMore = false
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
            onlineTracks = emptyList()
            onlineSearchMode = true
            renderOnlineTab()
            runIo {
                try {
                    val res = client.searchOnlineDetailed(q, req.source, BOARD_PAGE_SIZE, 0)
                    main.post {
                        if (!isOnlineRequestActive(req)) return@post
                        boardLoading = false
                        onlineSearchMode = true
                        onlineTracks = res.tracks.distinctBy { it.key }
                        boardError = if (onlineTracks.isEmpty() && res.error.isNotEmpty()) res.error else null
                        boardRawOffset = BOARD_PAGE_SIZE
                        boardHasMore = res.hasMore && res.tracks.isNotEmpty() && boardRawOffset < 300
                        if (activeTab == "online") renderOnlineTab()
                        if (boardError == null && res.incompleteSources.isNotEmpty()) {
                            val names = res.incompleteSources.joinToString(tr("、", ", ")) { features.sourceShortName(it) }
                            toast(tr("部分音源超时，已展示其余结果（$names）", "Some sources timed out ($names)"))
                        }
                    }
                } catch (e: Throwable) {
                    main.post {
                        if (!isOnlineRequestActive(req)) return@post
                        boardLoading = false
                        boardError = e.message ?: tr("搜索失败", "Search failed")
                        if (activeTab == "online") renderOnlineTab()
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
            podcastError = null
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
            radioError = null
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
        "mine" -> {
            if (q.isNotEmpty() && displayedTracks.isEmpty() && displayedPodcastFeeds.isEmpty()) {
                runIo {
                    try {
                        val r = client.transferImport("", q, probe = true)
                        if (r.kind.isNotEmpty()) main.post { mineQueryText = ""; setSearchTextSilently(""); applyTransferImported(r.kind, r.health, r.vips) }
                    } catch (e: Throwable) { main.post { toast(e.message ?: tr("导入失败", "Import failed"), isError = true) } }
                }
            }
        }
    }
}

internal fun PlayerActivity.keepOrLoadFirstBoardForSource() {
    val visible = if (selectedSource.isEmpty()) boards else boards.filter { it.source == selectedSource }
    if (visible.any { it.id == activeBoardId }) {
        loadBoard(activeBoardId)
    } else {
        visible.firstOrNull()?.let { loadBoard(it.id) } ?: run {
            invalidateOnlineRequests()
            activeBoardId = ""
            onlineTracks = emptyList()
            boardRawOffset = 0
            boardHasMore = false
            boardLoading = false
            boardLoadingMore = false
            boardError = null
            renderOnlineTab()
        }
    }
}

internal fun PlayerActivity.exitSearchMode(tab: String) {
    val was = when (tab) {
        "online" -> onlineSearchMode.also { onlineSearchMode = false; if (it) onlineQueryText = "" }
        "podcast" -> podcastSearchMode.also { podcastSearchMode = false; if (it) podcastQueryText = "" }
        "radio" -> radioSearchMode.also { radioSearchMode = false; if (it) radioQueryText = "" }
        else -> false
    }
    if (was && activeTab == tab) setSearchTextSilently("")
}

internal fun PlayerActivity.loadBoard(boardId: String, query: String = "") {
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

internal fun PlayerActivity.loadMoreOnline() {
    val isSearch = onlineSearchMode
    val maxOff = if (isSearch) 300 else 500
    if (!boardHasMore || boardLoadingMore || boardRawOffset >= maxOff || (!isSearch && activeBoardId.isEmpty())) return
    val baseReq = activeOnlineReq ?: return
    if (baseReq.source != selectedSource) return
    if (isSearch) { if (baseReq.mode != "search" || baseReq.query.isEmpty()) return }
    else { if (baseReq.mode != "board" || baseReq.targetId != activeBoardId) return }
    val bid = activeBoardId
    val offset = boardRawOffset
    val q = if (isSearch) baseReq.query else boardQuery
    boardLoadingMore = true
    syncLoadMoreFooter()
    runIo {
        try {
            val (page, hasMore) = if (isSearch) {
                client.searchOnlineDetailed(q, baseReq.source, BOARD_PAGE_SIZE, offset).let { it.tracks to it.hasMore }
            } else {
                client.fetchBoardTracksPage(bid, BOARD_PAGE_SIZE, offset, q).let { it.tracks to it.hasMore }
            }
            main.post {
                if (!isOnlineRequestActive(baseReq)) return@post
                boardLoadingMore = false
                val existing = onlineTracks.mapTo(HashSet()) { it.key }
                val fresh = page.filter { existing.add(it.key) }
                if (fresh.isNotEmpty()) onlineTracks = onlineTracks + fresh
                // 搜索按页大小步进对齐后端 offset/limit，榜单按原始返回数推进
                boardRawOffset += if (isSearch) BOARD_PAGE_SIZE else page.size
                boardHasMore = hasMore && (if (isSearch) fresh.isNotEmpty() else page.isNotEmpty()) && boardRawOffset < maxOff
                if (activeTab == "online") {
                    if (fresh.isNotEmpty()) {
                        displayedTracks = onlineTracks
                        if (isSearch) {
                            (cardsContainer.getChildAt(0) as? TextView)?.text = tr("搜索结果 · ${onlineTracks.size}", "Results · ${onlineTracks.size}")
                        }
                        updateHeaderActions()
                        notifyAdapterPreservingFocus(trackAdapter)
                    }
                    syncLoadMoreFooter()
                }
            }
        } catch (e: Throwable) {
            main.post {
                if (!isOnlineRequestActive(baseReq)) return@post
                boardLoadingMore = false
                syncLoadMoreFooter()
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("加载失败", "Load failed"), isError = true)
            }
        }
    }
}


private fun PlayerActivity.recordSearchHistory(query: String) {
    userStore.recordSearch(query).onFailure {
        toast(it.message?.takeIf { s -> s.isNotEmpty() } ?: tr("保存搜索历史失败", "Failed to save search history"), isError = true)
    }
}

private fun PlayerActivity.currentSearchHistory(): List<String> = when (activeTab) {
    "online" -> userStore.getSearchHistory()
    "podcast" -> userStore.getPodcastHistory()
    "radio" -> userStore.getRadioHistory()
    else -> emptyList()
}

private fun PlayerActivity.clearActiveSearchHistory() {
    when (activeTab) {
        "podcast" -> userStore.clearPodcastHistory()
        "radio" -> userStore.clearRadioHistory()
        "online" -> userStore.clearSearchHistory().onFailure {
            toast(it.message?.takeIf { s -> s.isNotEmpty() } ?: tr("清空搜索历史失败", "Failed to clear search history"), isError = true)
        }
    }
}

/** 对齐 Web / macOS / iOS：搜索框为空聚焦或点击时下拉展示历史关键词与「清空历史」，不抢占输入焦点。 */
internal fun PlayerActivity.showSearchHistoryDropdown(allowNonTouch: Boolean = false): Boolean {
    if (!isUiAlive() || (!allowNonTouch && !searchEt.isInTouchMode) || searchBarBox.visibility != View.VISIBLE || searchEt.text.toString().isNotEmpty()) return false
    if (searchHistoryPopupOpen && activeDropdown?.isShowing == true) return true
    val history = currentSearchHistory()
    if (history.isEmpty()) return false
    val entries = ArrayList<DropEntry>(history.size + 4)
    if (allowNonTouch) {
        entries.add(DropEntry(tr("直接输入关键词", "Type keyword")) { showSearchIme() })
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
    return true
}


internal fun PlayerActivity.isPodcastSubscribed(url: String): Boolean = userStore.isPodcastSubscribed(url)

internal fun PlayerActivity.togglePodcastSub(feed: PodcastFeed) {
    userStore.togglePodcastSub(feed)
        .onSuccess { nowSubscribed ->
            toast(if (nowSubscribed) tr("已订阅：${feed.name}", "Followed: ${feed.name}") else tr("已取消订阅：${feed.name}", "Unfollowed: ${feed.name}"))
        }
        .onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("保存订阅失败", "Failed to save subscription"), isError = true) }
}

internal fun PlayerActivity.loadPodcastBoard(genreId: String) {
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

internal fun PlayerActivity.enterPodcastChannel(feed: PodcastFeed, openQueue: Boolean = true) {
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

internal fun PlayerActivity.isPodcastEpisodeFinished(ep: TrackItem): Boolean = playedKeys.contains(ep.key)


internal fun PlayerActivity.enterPlaylist(pl: TrackItem, openQueue: Boolean = true) {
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
        trackAdapter.notifyDataSetChanged()
        if (openQueue) openNowPlaying(initialPanel = 1)
        return
    }
    if (loadingPlaylistKey == pl.key) return
    loadingPlaylistKey = pl.key
    trackAdapter.notifyDataSetChanged()
    runIo {
        try {
            val (detailPl, rawTracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 500, offset = 0)
            main.post {
                if (loadingPlaylistKey == pl.key) loadingPlaylistKey = null
                trackAdapter.notifyDataSetChanged()
                val tracks = sortByPref(rawTracks, { it.title }, { it.artist })
                if (tracks.isEmpty()) { toast(tr("歌单暂无可播放曲目", "Playlist has no playable tracks")); return@post }
                playTracks(tracks, 0)
                activePlaylistQueueKey = pl.key
                activeQueueTitle = pl.title.ifEmpty { detailPl.title }
                trackAdapter.notifyDataSetChanged()
                if (openQueue) openNowPlaying(initialPanel = 1)
            }
        } catch (e: Throwable) {
            main.post {
                if (loadingPlaylistKey == pl.key) loadingPlaylistKey = null
                trackAdapter.notifyDataSetChanged()
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("加载歌单失败", "Failed to load playlist"), isError = true)
            }
        }
    }
}

private fun PlayerActivity.openOnlinePlaylistFromPaste(input: String) {
    toast(tr("正在解析歌单链接…", "Resolving playlist link…"))
    runIo {
        try {
            val (pl, tracks) = client.fetchOnlinePlaylistDetail(input = input, limit = 500, offset = 0)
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
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("解析歌单失败", "Failed to resolve playlist"), isError = true)
            }
        }
    }
}

private fun PlayerActivity.importOnlinePlaylistAsLocal(pl: TrackItem) {
    toast(tr("正在导入歌单「${pl.title}」…", "Importing \"${pl.title}\"…"))
    runIo {
        try {
            val (_, tracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 500, offset = 0)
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
            main.post { toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("导入歌单失败", "Import failed"), isError = true) }
        }
    }
}

internal fun PlayerActivity.pushPlaylist(targetSource: String, name: String? = null, rawItems: List<TrackItem>? = null, dir: String = "", fromSource: String = "", fromId: String = "") {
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
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("推送失败", "Push failed"), isError = true, persist = true)
            }
        }
    }
}

internal fun PlayerActivity.loadCloudPlaylists(source: String, refresh: Boolean = false) {
    if (source.isEmpty() || features.readOnly || cloudPlLoading.contains(source)) return
    cloudPlLoading.add(source)
    cloudPlErrors.remove(source)
    if (activeTab == "mine" && mineMode == "cloud:$source") renderMineTab(rebuildChips = false)
    runIo {
        val res = runCatching { client.fetchOnlinePlaylists(source = source, mine = true, limit = 50, offset = 0, refresh = refresh).tracks }
        main.post {
            cloudPlLoading.remove(source)
            val err = res.exceptionOrNull()
            if (err != null) {
                val msg = err.message?.takeIf { it.isNotEmpty() } ?: tr("加载云端歌单失败", "Failed to load cloud playlists")
                cloudPlErrors[source] = msg
                if (cloudPlaylists[source].orEmpty().isNotEmpty()) toast(msg, isError = true)
            } else {
                cloudPlErrors.remove(source)
                cloudPlaylists[source] = res.getOrDefault(emptyList())
            }
            if (activeTab == "mine" && mineMode == "cloud:$source") renderMineTab()
        }
    }
}

internal fun PlayerActivity.showOnlinePlaylistContextMenu(anchor: View, pl: TrackItem, alignRight: Boolean = true) {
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
                    val (_, tracks) = client.fetchOnlinePlaylistDetail(source = pl.source, id = pl.rid, limit = 500, offset = 0)
                    main.post { enqueueDownloads(tracks, dlDir) }
                } catch (e: Throwable) { main.post { toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("下载歌单失败", "Download failed"), isError = true) } }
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

internal fun PlayerActivity.playTracks(list: List<TrackItem>, index: Int) {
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

private fun PlayerActivity.podcastFeedOf(track: TrackItem): PodcastFeed? = if (track.kind == "podcast" && track.feedUrl.isNotEmpty()) {
    PodcastFeed(track.feedUrl, track.feedName.ifEmpty { track.artist.ifEmpty { track.title } }, "", track.feedUrl, track.pic, track.source)
} else null

internal fun PlayerActivity.isTrackFavorited(track: TrackItem): Boolean =
    if (track.kind == "radio") userStore.isRadioSubscribed(track) else userStore.isFavorite(track.key)

internal fun PlayerActivity.toggleFavorite(track: TrackItem) {
    runIo {
        val res = if (track.kind == "radio") userStore.toggleRadioSub(track) else userStore.toggleFavorite(track)
        main.post {
            res.onSuccess { nowFav ->
                val label = if (track.kind == "radio") tr("电台", " radio") else ""
                toast(if (nowFav) tr("已收藏${label}：${track.title}", "Favorited${label}: ${track.title}") else tr("已取消收藏${label}：${track.title}", "Removed favorite${label}: ${track.title}"))
            }.onFailure { e ->
                toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("保存收藏失败", "Favorite failed"), isError = true)
            }
        }
    }
}

private fun PlayerActivity.removeFromQueueSync(index: Int) {
    val eng = playerService?.engine ?: return
    val removed = eng.queue.getOrNull(index)
    activeQueueTitle = ""
    eng.removeFromQueue(index)
    val pid = activeLocalPlaylistId
    if (pid.isNotEmpty() && removed != null) runIo { userStore.removeFromPlaylist(pid, removed.key) }
}

private fun PlayerActivity.sortQueue(mode: String) {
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

internal fun PlayerActivity.toggleNowPlayingPanel(panel: Int, fromMiniInfo: Boolean = false) {
    val dlg = nowPlayingDialog?.takeIf { it.isShowing }
    if (dlg != null) {
        val cur = if (dlg.hasSplit && !dlg.isThreeCol && dlg.currentPanel != 1) 2 else dlg.currentPanel
        if (dlg.isThreeCol || cur == panel || (fromMiniInfo && dlg.hasSplit)) dlg.dismiss() else dlg.switchPanelPublic(panel)
        return
    }
    openNowPlaying(panel)
}

internal fun PlayerActivity.openNowPlaying(initialPanel: Int = 0) {
    val eng = playerService?.engine ?: return
    if (eng.currentTrack == null && eng.queue.isEmpty()) return
    nowPlayingDialog?.dismissImmediate()
    val prevFocus = currentFocus
    val fromDock = prevFocus != null && dockWrap.findFocus() === prevFocus
    val dlg = NowPlayingDialog(
        host = nowPlayingHost,
        ctx = this,
        engine = eng,
        themeProvider = { currentTheme },
        isFavorite = { isTrackFavorited(it) },
        onToggleFavorite = { toggleFavorite(it) },
        onAddToPlaylist = { showPickOrCreatePlaylistDialog(it) },
        onToast = { toast(it) },
        onOpenSettings = { showAboutDialog() },
        hasUpdateBadge = { hasVisibleUpdateBadge() },
        globalMenuEntries = { globalHeaderMenuEntries() },
        onShowDropdown = { anchor, entries -> showDropdownPopup(anchor, entries, alignRight = true) },
        dockOverflowProvider = { dockOverflowFlags() },
        bottomInsetProvider = { dockWrap.height },
        onPanelChanged = { updateMiniPlayer() },
        onDownload = if (features.canWriteLibrary) ({ track: TrackItem -> enqueueDownloads(listOf(track)) }) else null,
        onDeleteLocal = if (features.canWriteLibrary) ({ track: TrackItem -> confirmDeleteLocalTrack(track) }) else null,
        onBatchDownloadQueue = if (features.canWriteLibrary) ({ enqueueDownloads(eng.queue) }) else null,
        onSaveQueuePlaylist = { showCreatePlaylistDialog(eng.queue.filter { it.kind != "radio" && it.kind != "podcast" }, suggestedQueuePlaylistName()) },
        onShowTrackInfo = { showTrackInfoDialog(it) },
        onQueueItemLongClick = { anchor, pos -> showTrackContextMenu(anchor, -1, pos, alignRight = true) },
        onRemoveFromQueue = { removeFromQueueSync(it) },
        onQueueCleared = { activeQueueTitle = ""; queueSortMode = "" },
        queueSortMode = { queueSortMode },
        onSortQueue = { sortQueue(it) },
        onCancelDownload = { cancelDownloads() },
        isVipUnlocked = { item ->
            val vipSt = vips.firstOrNull { it.platform.equals(item.source, ignoreCase = true) }
            if (vipSt != null) vipSt.loggedIn && vipSt.tokenState != "invalid" && (item.vipPlayable || item.vipTag.equals("VIP", ignoreCase = true)) else item.vipPlayable
        },
        initialPanel = initialPanel
    )
    nowPlayingDialog = dlg
    dlg.setOnDismissListener {
        val keepDock = dockWrap.findFocus() != null
        listCardWrap.visibility = View.VISIBLE; updateTabStyles(); updateMiniPlayer(); syncBackCallback()
        if (!keepDock) {
            restoreListFocusPending = true
            if (prevFocus != null && prevFocus.isAttachedToWindow && prevFocus.isFocusable) prevFocus.post { prevFocus.requestFocus() } else restoreFocusAfterRefresh()
        }
    }
    listCardWrap.visibility = View.INVISIBLE
    dlg.show(autoFocus = !fromDock); updateTabStyles(); updateMiniPlayer(); syncBackCallback()
    if (downloadRunning) syncNowPlayingDownloadBar()
}

private fun PlayerActivity.confirmDeleteLocalTrack(track: TrackItem) {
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
                    toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("删除失败", "Delete failed"), isError = true)
                }
            }
        }
    }
}

internal fun PlayerActivity.loadRadioBoard(boardId: String) {
    val regionId = features.feedRegionId("radio")
    val mode = radioSourceMode.ifEmpty { regionId }
    val isRegion = regionId.isNotEmpty() && mode == regionId
    val targetId = boardId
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

internal fun PlayerActivity.podcastCountryLabel(code: String): String = TrackItem.regionDisplayName(code)

internal fun PlayerActivity.shouldCollapsePlainSources(plainLabels: List<String>, regionLabels: List<String>): Boolean {
    if (plainLabels.size <= 1) return false
    val barW = searchBarBox.width.takeIf { it > 0 } ?: (resources.displayMetrics.widthPixels - dp(28))
    val avail = barW - dp(168)
    val paint = android.graphics.Paint().apply { textSize = 14f * resources.displayMetrics.scaledDensity }
    val plainW = plainLabels.sumOf { paint.measureText(it).toInt() + dp(20) }
    val regionW = regionLabels.sumOf { paint.measureText(it).toInt() + dp(32) }
    val expandedW = plainW + regionW + dp(10) + dp(2) * (plainLabels.size + regionLabels.size)
    return expandedW > avail
}

internal fun PlayerActivity.renderSearchLeftCapsule(block: (LinearLayout) -> Unit) {
    val hadFocus = searchLeftSlot.hasFocus()
    val host = prepareSearchLeftCapsule()
    block(host)
    if (hadFocus) (host.getChildAt(0) ?: host).requestFocus()
}

private fun PlayerActivity.prepareSearchLeftCapsule(): LinearLayout {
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

internal fun PlayerActivity.addSourceBtn(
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

internal fun PlayerActivity.showDropdownPopup(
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

private fun PlayerActivity.regionFlagIfRenderable(code: String): String? {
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

internal fun PlayerActivity.showSelectPopupMenu(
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

internal fun PlayerActivity.showPodcastCountryMenu(anchor: View, srcId: String = "") {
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

internal fun PlayerActivity.radioCountryLabel(code: String): String =
    TrackItem.regionDisplayName(code, isRadio = true).let {
        if (it.equals(code, true)) radioCountries.firstOrNull { c -> c.id.equals(code, true) }?.name ?: it else it
    }

internal fun PlayerActivity.showRadioCountryMenu(anchor: View, srcId: String = "") {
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


/** 列表项上下文操作菜单（遥控器长按确认键或按 MENU 键打开，补齐行内小按钮功能）。 */
internal fun PlayerActivity.showTrackContextMenu(anchor: View, dataIdx: Int, queuePos: Int = -1, alignRight: Boolean = false) {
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
        entries.add(DropEntry(tr("移出队列", "Remove"), icon = MuzikoIcons.Kind.MINUS_CIRCLE, destructive = true) { removeFromQueueSync(queuePos) })
    } else if (features.canWriteLibrary && item.kind == "library" && item.localFile.isNotEmpty()) {
        entries.add(DropEntry("", isDivider = true))
        entries.add(DropEntry(tr("从曲库删除", "Delete from library"), icon = MuzikoIcons.Kind.TRASH, destructive = true) {
            confirmDeleteLocalTrack(item)
        })
    }
    showDropdownPopup(anchor, entries, alignRight = alignRight, focusable = true)
}

private fun PlayerActivity.showTrackInfoDialog(track: TrackItem) {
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
        background = if (!isTv) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))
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
            TextView(this@showTrackInfoDialog).apply {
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
        isFocusable = false
        addView(infoCard)
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(12) })
    val foot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END }
    foot.addView(dialogActionPill(tr("复制全部", "Copy All"), th.text, focusableBorderBg(th.bg, th.line, dp(18), th.accent), icon = "copy") {
        copyToClipboard(rows.joinToString("\n") { (l, v, _) -> "$l: $v" })
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    card.addView(foot)
    dlgRef = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card)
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


internal fun PlayerActivity.showPodcastFeedContextMenu(anchor: View, feed: PodcastFeed, dataIdx: Int, alignRight: Boolean = false) {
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
                .onFailure { e -> main.post { toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("下载频道失败", "Download failed"), isError = true) } }
        }
    })
    entries.add(DropEntry(
        if (subbed) tr("取消订阅", "Unfollow") else tr("订阅频道", "Follow Show"),
        icon = if (subbed) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE
    ) { togglePodcastSub(feed); renderActiveTab() })
    if (feed.url.isNotEmpty()) entries.add(DropEntry(tr("复制链接", "Copy Link"), icon = MuzikoIcons.Kind.EXT) { copyToClipboard(feed.url) })
    showDropdownPopup(anchor, entries, alignRight = alignRight, focusable = true)
}

internal fun PlayerActivity.onDataItemClick(idx: Int) {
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


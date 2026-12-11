import Foundation
import MuzikoCore

extension AppState {
    // MARK: - Online Boards & Search

    public func setOnlineSource(_ source: String) {
        selectedOnlineSource = source
        userStore.onlineSource = source
    }

    public func loadBoard(_ boardID: String, query: String = "") async {
        onlineQuerySeq += 1
        let seq = onlineQuerySeq
        activeBoardID = boardID
        boardQuery = query
        onlineSearchMode = false
        boardLoadingMore = false
        searchHasMore = false
        searchLoadingMore = false
        onlineError = nil
        onlineLoading = true
        await runTabTask("online") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.fetchBoardTracksPage(boardID: boardID, limit: 30, offset: 0, query: query)
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                self.boardRawOffset = res.tracks.count
                if self.boardTracks != res.tracks { self.boardTracks = res.tracks }
                let hasMore = res.hasMore && self.boardRawOffset < 500
                if self.boardHasMore != hasMore { self.boardHasMore = hasMore }
            } catch {
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                self.boardHasMore = false
                self.onlineError = error.localizedDescription
                if !self.boardTracks.isEmpty { self.showToast(tr("加载榜单失败：\(error.localizedDescription)", "Failed to load chart: \(error.localizedDescription)"), isError: true) }
            }
        }
    }

    public func loadMoreBoard() async {
        guard !onlineSearchMode, boardHasMore, !boardLoadingMore, !activeBoardID.isEmpty, boardRawOffset < 500 else { return }
        let seq = onlineQuerySeq
        let bid = activeBoardID
        let offset = boardRawOffset
        let q = boardQuery
        boardLoadingMore = true
        do {
            let res = try await client.fetchBoardTracksPage(boardID: bid, limit: 30, offset: offset, query: q)
            guard seq == onlineQuerySeq, !Task.isCancelled else { return }
            boardLoadingMore = false
            let existing = Set(boardTracks.map(\.key))
            let fresh = res.tracks.filter { !existing.contains($0.key) }
            boardTracks.append(contentsOf: fresh)
            boardRawOffset += res.tracks.count
            boardHasMore = !res.tracks.isEmpty && boardRawOffset < 500 && res.hasMore
        } catch {
            guard seq == onlineQuerySeq, !Task.isCancelled else { return }
            boardLoadingMore = false
            showToast(tr("加载更多榜单失败：\(error.localizedDescription)", "Failed to load more: \(error.localizedDescription)"), isError: true)
        }
    }

    public func fetchOnlinePlaylistForQueue(_ pl: TrackItem) async -> [TrackItem]? {
        let key = "\(pl.source):\(pl.rid)"
        loadingPlaylistKey = key
        defer { if loadingPlaylistKey == key { loadingPlaylistKey = nil } }
        do {
            let detail = try await client.fetchOnlinePlaylistDetail(source: pl.source, id: pl.rid, limit: 500, offset: 0)
            if detail.tracks.isEmpty {
                showToast(tr("该歌单暂无曲目", "Playlist is empty"))
                return nil
            }
            return sorted(detail.tracks)
        } catch {
            showToast(tr("歌单加载失败：\(error.localizedDescription)", "Failed to load playlist: \(error.localizedDescription)"), isError: true)
            return nil
        }
    }

    public var suggestedQueuePlaylistName: String { activeQueueTitle }

    public static func isPodcastDir(_ dir: String) -> Bool {
        let seg = dir.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/").first.map { $0.lowercased() } ?? ""
        return seg == "播客" || seg == "podcasts"
    }

    public func saveTracksAsPlaylist(name: String, tracks: [TrackItem]) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !tracks.isEmpty else { return }
        do {
            let created = try await client.createPlaylist(name: trimmed)
            try? await client.addToPlaylist(playlistID: created.id, tracks: tracks)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已存为歌单「\(trimmed)」（\(tracks.count) 首）", "Saved \"\(trimmed)\" (\(tracks.count) tracks)"))
        } catch {
            showToast(tr("保存歌单失败：\(error.localizedDescription)", "Save playlist failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func importOnlinePlaylistAsLocal(_ pl: TrackItem) async {
        showToast(tr("正在存为歌单…", "Saving playlist…"))
        do {
            let detail = try await client.fetchOnlinePlaylistDetail(source: pl.source, id: pl.rid, limit: 500, offset: 0)
            guard !detail.tracks.isEmpty else { showToast(tr("该歌单暂无曲目", "Playlist is empty")); return }
            let name = !pl.title.isEmpty ? pl.title : (!detail.playlist.title.isEmpty ? detail.playlist.title : tr("自建歌单", "Playlist"))
            await saveTracksAsPlaylist(name: name, tracks: detail.tracks)
        } catch {
            showToast(tr("存为歌单失败：\(error.localizedDescription)", "Save playlist failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func clearHistory() async {
        await client.clearHistory()
        history = []
        showToast(tr("已清空最近播放", "Play history cleared"))
    }

    public func loadCloudPlaylists(source: String, refresh: Bool = false) async {
        guard !source.isEmpty, !features.readOnly, !cloudPlLoading.contains(source) else { return }
        cloudPlLoading.insert(source)
        await Task { [weak self] in
            guard let self else { return }
            defer { self.cloudPlLoading.remove(source) }
            do {
                self.cloudPlaylists[source] = try await self.client.fetchOnlinePlaylists(source: source, mine: true, limit: 50, offset: 0, refresh: refresh).tracks
            } catch {
                self.cloudPlaylists.removeValue(forKey: source)
                self.showToast(error.localizedDescription, isError: true)
            }
        }.value
    }

    public func pushPlaylist(source: String, name: String? = nil, items: [TrackItem]? = nil, dir: String = "", fromSource: String = "", fromId: String = "") async {
        guard !libraryPushing else { return }
        var tracks: [TrackItem] = []
        if dir.isEmpty, let items {
            tracks = items.filter { $0.kind != "radio" && $0.kind != "podcast" }
            guard !tracks.isEmpty else { showToast(tr("歌单内没有可推送的曲目", "No pushable tracks in playlist")); return }
        }
        libraryPushing = true
        defer { libraryPushing = false }
        let label = features.sourceShortName(source)
        showToast(tr("正在推至\(label)…", "Pushing to \(label)…"), persist: true)
        let progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard !Task.isCancelled, let self, self.libraryPushing else { break }
                if let msg = await self.client.fetchExportProgress(targetSource: source),
                   !Task.isCancelled, self.libraryPushing, self.toastMessage != msg {
                    self.showToast(msg, persist: true)
                }
            }
        }
        defer { progressTask.cancel() }
        do {
            let msg = try await client.exportPlaylist(targetSource: source, name: name ?? "", tracks: tracks, dir: dir, fromSource: fromSource, fromId: fromId)
            progressTask.cancel()
            cloudPlaylists.removeValue(forKey: source)
            showToast(msg.isEmpty ? tr("已推至\(label)", "Pushed to \(label)") : msg, persist: true)
        } catch {
            progressTask.cancel()
            showToast(tr("\(dir.isEmpty ? "推送歌单" : "推送曲库")失败：\(error.localizedDescription)", "Push failed: \(error.localizedDescription)"), isError: true, persist: true)
        }
    }

    public func removeTrackFromQueue(at index: Int) {
        guard index >= 0 && index < player.queue.count else { return }
        let removed = player.queue[index]
        activeQueueTitle = ""
        player.removeFromQueue(at: index)
        if !activeLocalPlaylistID.isEmpty {
            let pid = activeLocalPlaylistID
            Task { await removeFromPlaylist(playlistID: pid, trackKey: removed.key) }
        }
    }

    @discardableResult
    public func openOnlinePlaylistFromPaste(_ input: String) async -> [TrackItem]? {
        showToast(tr("正在解析歌单链接…", "Resolving playlist URL…"))
        do {
            let detail = try await client.fetchOnlinePlaylistDetail(input: input, limit: 500, offset: 0)
            guard !detail.tracks.isEmpty else {
                showToast(tr("未解析到可播放曲目", "No playable tracks found"), isError: true)
                return nil
            }
            let name = detail.playlist.title.isEmpty ? tr("在线歌单", "Playlist") : detail.playlist.title
            showToast(tr("已加载「\(name)」（\(detail.tracks.count) 首）", "Loaded \"\(name)\" (\(detail.tracks.count) tracks)"))
            activeQueueTitle = detail.playlist.title
            return detail.tracks
        } catch {
            showToast(tr("解析歌单失败：\(error.localizedDescription)", "Resolve failed: \(error.localizedDescription)"), isError: true)
            return nil
        }
    }

    public func searchOnline(query: String) async {
        let q = query
        if q.range(of: "https?://", options: .regularExpression) != nil {
            if let tracks = await openOnlinePlaylistFromPaste(q) {
                let title = activeQueueTitle
                playTracks(tracks, startIndex: 0)
                activeQueueTitle = title
                openNowPlayingQueue()
            }
            return
        }
        lastOnlineQuery = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty, let b = activeBoard, b.isPlaylists {
            recordSearchHistory(q)
            onlineSearchMode = false
            await loadBoard(b.id, query: q)
            return
        }
        onlineQuerySeq += 1
        let seq = onlineQuerySeq
        if q.isEmpty {
            onlineSearchMode = false
            searchHasMore = false
            searchLoadingMore = false
            searchRawOffset = 0
            onlineError = nil
            if let b = activeBoard, b.isPlaylists && !boardQuery.isEmpty {
                await loadBoard(b.id, query: "")
            }
            return
        }
        recordSearchHistory(q)
        let wasSearch = onlineSearchMode
        onlineSearchMode = true
        if !wasSearch { searchTracks = [] }
        searchHasMore = false
        searchLoadingMore = false
        searchRawOffset = 0
        let src = selectedOnlineSource
        searchActiveQuery = q
        searchActiveSource = src
        onlineError = nil
        onlineLoading = true
        await runTabTask("online") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.searchOnlineDetailed(query: q, source: src, limit: 30, offset: 0)
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                var seen = Set<String>()
                let tracks = res.tracks.filter { seen.insert($0.key).inserted }
                self.searchRawOffset = 30
                if self.searchTracks != tracks { self.searchTracks = tracks }
                self.searchHasMore = res.hasMore && !tracks.isEmpty && self.searchRawOffset < 300
                if !res.incompleteSources.isEmpty {
                    let names = res.incompleteSources.map { self.features.sourceShortName($0) }.joined(separator: "、")
                    self.showToast(tr("部分音源响应较慢，已展示其余结果（超时：\(names)）", "Some sources timed out (\(names)); showing remaining results"))
                }
            } catch {
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                self.searchHasMore = false
                self.onlineError = error.localizedDescription
                if !self.searchTracks.isEmpty { self.showToast(tr("在线搜索失败：\(error.localizedDescription)", "Search failed: \(error.localizedDescription)"), isError: true) }
            }
        }
    }

    public func loadMoreOnline() async {
        if onlineSearchMode { await loadMoreSearch() } else { await loadMoreBoard() }
    }

    public func loadMoreSearch() async {
        guard onlineSearchMode, searchHasMore, !searchLoadingMore, !searchActiveQuery.isEmpty, searchRawOffset < 300 else { return }
        let seq = onlineQuerySeq
        let q = searchActiveQuery
        let src = searchActiveSource
        let offset = searchRawOffset
        searchLoadingMore = true
        do {
            let res = try await client.searchOnlineDetailed(query: q, source: src, limit: 30, offset: offset)
            guard seq == onlineQuerySeq, !Task.isCancelled else { return }
            searchLoadingMore = false
            var existing = Set(searchTracks.map(\.key))
            let fresh = res.tracks.filter { existing.insert($0.key).inserted }
            if !fresh.isEmpty { searchTracks.append(contentsOf: fresh) }
            searchRawOffset += 30
            searchHasMore = res.hasMore && !fresh.isEmpty && searchRawOffset < 300
        } catch {
            guard seq == onlineQuerySeq, !Task.isCancelled else { return }
            searchLoadingMore = false
            showToast(tr("加载更多搜索结果失败：\(error.localizedDescription)", "Failed to load more: \(error.localizedDescription)"), isError: true)
        }
    }

    // MARK: - Podcasts & Radios

    public func loadPodcastSource(_ source: String, country: String? = nil, autoLoadFirst: Bool = true) async {
        let enabled = features.podcastSources
        let normalized = enabled.contains(source) ? source : (enabled.first ?? source)
        let switching = podcastSource != normalized
        podcastSource = normalized
        userStore.podcastSource = normalized
        if let country {
            let code = country.lowercased()
            podcastCountry = code.isEmpty ? "cn" : code
            userStore.podcastCountry = podcastCountry
        }
        podcastSearchMode = false
        podcastSearchResults = []
        podcastError = nil
        if switching {
            podcastBoards = []
            podcastFeeds = []
        }
        if !features.feedIsRemote(kind: "podcast", id: normalized) {
            tabTasks["podcast"]?.cancel()
            podcastListSeq += 1
            let seq = podcastListSeq
            podcastLoading = true
            do {
                let feeds = try await client.fetchPodcastFeeds()
                guard seq == podcastListSeq, !Task.isCancelled else { return }
                podcastLoading = false
                if podcastFeeds != feeds { podcastFeeds = feeds }
                if autoLoadFirst, let first = feeds.first, selectedPodcastFeed == nil || !feeds.contains(where: { $0.id == selectedPodcastFeed?.id }) {
                    await loadPodcast(first)
                }
            } catch {
                guard seq == podcastListSeq, !Task.isCancelled else { return }
                podcastLoading = false
                podcastError = error.localizedDescription
                if !podcastFeeds.isEmpty { showToast(tr("加载播客失败：\(error.localizedDescription)", "Failed to load podcasts: \(error.localizedDescription)"), isError: true) }
            }
        } else {
            await loadPodcastBoard(genre: activePodcastGenre, autoLoadFirst: autoLoadFirst)
        }
    }

    public func setPodcastCountry(_ country: String, autoLoadFirst: Bool = true) async {
        let code = country.lowercased()
        podcastCountry = code.isEmpty ? "cn" : code
        userStore.podcastCountry = podcastCountry
        if podcastSource == features.feedRegionID(kind: "podcast") {
            await loadPodcastBoard(genre: activePodcastGenre, autoLoadFirst: autoLoadFirst)
        }
    }

    public func loadPodcastBoard(genre: String, autoLoadFirst: Bool = true) async {
        podcastListSeq += 1
        let seq = podcastListSeq
        activePodcastGenre = genre
        podcastSearchMode = false
        podcastSearchResults = []
        podcastError = nil
        podcastLoading = true
        await runTabTask("podcast") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.fetchPodcastBoards(genre: genre, limit: 20, country: self.podcastCountry)
                guard seq == self.podcastListSeq, !Task.isCancelled else { return }
                self.podcastLoading = false
                if !res.boards.isEmpty && self.podcastBoards != res.boards { self.podcastBoards = res.boards }
                if self.podcastFeeds != res.feeds { self.podcastFeeds = res.feeds }
                if autoLoadFirst {
                    if let first = res.feeds.first {
                        await self.loadPodcast(first)
                    } else {
                        self.selectedPodcastFeed = nil
                        self.podcastEpisodes = []
                    }
                }
            } catch {
                guard seq == self.podcastListSeq, !Task.isCancelled else { return }
                self.podcastLoading = false
                self.podcastError = error.localizedDescription
                if !self.podcastFeeds.isEmpty { self.showToast(tr("加载播客榜失败：\(error.localizedDescription)", "Failed to load podcast chart: \(error.localizedDescription)"), isError: true) }
            }
        }
    }

    public func loadPodcast(_ feed: PodcastFeed) async {
        podcastQuerySeq += 1
        let seq = podcastQuerySeq
        let sameFeed = selectedPodcastFeed?.id == feed.id && selectedPodcastFeed?.url == feed.url
        selectedPodcastFeed = feed
        if !sameFeed { podcastEpisodes = [] }
        podcastError = nil
        podcastLoading = true
        do {
            let regionID = features.feedRegionID(kind: "podcast")
            let eps = try await client.fetchPodcastEpisodes(feed: feed, source: podcastSource, country: podcastSource == regionID ? podcastCountry : "")
            guard seq == podcastQuerySeq, !Task.isCancelled else { return }
            podcastLoading = false
            if eps.isEmpty { podcastFeeds.removeAll { $0.url == feed.url }; selectedPodcastFeed = nil; showToast(tr("该播客暂无内容，已隐藏", "No episodes — hidden")); return }
            if podcastEpisodes != eps { podcastEpisodes = eps }
        } catch {
            guard seq == podcastQuerySeq, !Task.isCancelled else { return }
            podcastLoading = false
            podcastError = error.localizedDescription
            if !podcastEpisodes.isEmpty { showToast(tr("加载播客失败：\(error.localizedDescription)", "Failed to load episodes: \(error.localizedDescription)"), isError: true) }
        }
    }

    public func fetchPodcastForQueue(_ feed: PodcastFeed) async -> [TrackItem]? {
        podcastQuerySeq += 1
        let seq = podcastQuerySeq
        loadingPodcastURL = feed.url
        defer { if seq == podcastQuerySeq { loadingPodcastURL = nil } }
        do {
            let regionID = features.feedRegionID(kind: "podcast")
            let eps = try await client.fetchPodcastEpisodes(feed: feed, source: podcastSource, country: podcastSource == regionID ? podcastCountry : "")
            guard seq == podcastQuerySeq, !Task.isCancelled else { return nil }
            if eps.isEmpty {
                podcastFeeds.removeAll { $0.url == feed.url }
                showToast(tr("该播客暂无内容，已隐藏", "No episodes — hidden"))
                return nil
            }
            return eps
        } catch {
            guard seq == podcastQuerySeq, !Task.isCancelled else { return nil }
            showToast(tr("加载播客失败：\(error.localizedDescription)", "Failed to load episodes: \(error.localizedDescription)"), isError: true)
            return nil
        }
    }


    /// 统一播客搜索/粘贴 URL/.json 清单提交（解析逻辑下沉至 Go 核心）
    @discardableResult
    public func submitPodcastQuery(_ raw: String, autoLoadFirst: Bool = true) async -> (isURL: Bool, openedFeed: Bool) {
        let q = raw
        guard !q.isEmpty else { return (false, false) }
        podcastListSeq += 1
        let seq = podcastListSeq
        podcastLoading = true
        podcastError = nil
        var result: (isURL: Bool, openedFeed: Bool) = (false, false)
        await runTabTask("podcast") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.resolvePodcastInput(q, country: self.podcastCountry)
                guard seq == self.podcastListSeq, !Task.isCancelled else { return }
                self.podcastLoading = false
                switch res.mode {
                case "list":
                    var added = 0
                    for f in res.list where !self.podcastFeeds.contains(where: { $0.url == f.url }) {
                        self.podcastFeeds.append(f); added += 1
                    }
                    if autoLoadFirst, let first = res.list.first { await self.loadPodcast(first) }
                    self.showToast(tr("已导入 \(res.list.count) 个播客（新增 \(added) 个）", "Imported \(res.list.count) podcasts (\(added) new)"))
                    result = (true, false)
                case "single":
                    guard let feed = res.feed else { result = (true, false); return }
                    if !self.podcastFeeds.contains(where: { $0.url == feed.url }) { self.podcastFeeds.insert(feed, at: 0) }
                    self.selectedPodcastFeed = feed
                    self.podcastEpisodes = res.episodes
                    if !self.isPodcastSubscribed(feed) {
                        _ = self.userStore.togglePodcastSub(feed)
                        self.podcastSubs = self.userStore.podcastSubs
                    }
                    self.showToast(tr("已添加并收藏播客：\(feed.name)", "Added & saved podcast: \(feed.name)"))
                    result = (true, true)
                default:
                    self.recordPodcastHistory(q)
                    self.podcastSearchMode = true
                    self.podcastSearchResults = res.list
                    if res.list.isEmpty {
                        self.showToast(tr("未发现相关播客", "No matching podcasts found"))
                    } else {
                        if autoLoadFirst, let first = res.list.first { await self.loadPodcast(first) }
                        self.showToast(tr("已发现 \(res.list.count) 个播客频道", "Found \(res.list.count) podcast channels"))
                    }
                    result = (false, false)
                }
            } catch {
                guard seq == self.podcastListSeq, !Task.isCancelled else { return }
                self.podcastLoading = false
                self.podcastError = error.localizedDescription
                self.showToast(tr("操作失败：\(error.localizedDescription)", "Operation failed: \(error.localizedDescription)"), isError: true)
            }
        }
        return result
    }

    /// 统一电台搜索/粘贴流地址/.json 清单提交（解析逻辑下沉至 Go 核心）
    @discardableResult
    public func submitRadioQuery(_ raw: String) async -> Bool {
        let q = raw
        guard !q.isEmpty else { exitRadioSearch(); return false }
        radioQuerySeq += 1; let seq = radioQuerySeq
        radioLoading = true
        radioError = nil
        var handledURL = false
        await runTabTask("radio") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.resolveRadioInput(q, country: self.radioCountry)
                guard seq == self.radioQuerySeq, !Task.isCancelled else { return }
                self.radioLoading = false
                switch res.mode {
                case "list":
                    var added = 0
                    for s in res.list where !self.radios.contains(where: { $0.key == s.key || $0.url == s.url }) {
                        self.radios.insert(s, at: 0); added += 1
                    }
                    self.showToast(tr("已导入 \(res.list.count) 个电台（新增 \(added) 个）", "Imported \(res.list.count) stations (\(added) new)"))
                    handledURL = true
                case "single":
                    if let track = res.list.first {
                        if !self.radios.contains(where: { $0.key == track.key || $0.url == track.url }) { self.radios.insert(track, at: 0) }
                        if !self.isRadioSubscribed(track) {
                            _ = self.userStore.toggleRadioSub(track)
                            self.radioSubs = self.userStore.radioSubs
                        }
                        self.showToast(tr("已添加并收藏电台：\(track.title)", "Added & saved station: \(track.title)"))
                    }
                    handledURL = true
                default:
                    self.recordRadioHistory(q)
                    self.radioSearchMode = true
                    self.radioSearchResults = res.list
                    self.showToast(res.list.isEmpty ? tr("未发现新电台", "No stations found") : tr("已发现 \(res.list.count) 个在线电台", "Found \(res.list.count) radio stations"))
                }
            } catch {
                guard seq == self.radioQuerySeq, !Task.isCancelled else { return }
                self.radioLoading = false
                self.radioError = error.localizedDescription
                self.showToast(tr("操作失败：\(error.localizedDescription)", "Operation failed: \(error.localizedDescription)"), isError: true)
            }
        }
        return handledURL
    }


    public func loadRadioSource(_ source: String, country: String? = nil) async {
        let enabled = features.radioSources
        let normalized = enabled.contains(source) ? source : (enabled.first ?? source)
        let switching = radioSource != normalized
        radioSource = normalized
        userStore.radioSource = normalized
        if let country {
            radioCountry = country.uppercased()
            userStore.radioCountry = radioCountry
        }
        radioSearchMode = false
        radioSearchResults = []
        radioError = nil
        if switching { radios = [] }
        radioLoading = true
        if !features.feedIsRemote(kind: "radio", id: normalized) {
            tabTasks["radio"]?.cancel()
            radioQuerySeq += 1; let seq = radioQuerySeq
            radioBoards = []
            do {
                let list = try await client.fetchRadios()
                guard seq == radioQuerySeq, !Task.isCancelled else { return }
                radioLoading = false
                if radios != list { radios = list }
            } catch {
                guard seq == radioQuerySeq, !Task.isCancelled else { return }
                radioLoading = false
                radioError = error.localizedDescription
                if !radios.isEmpty { showToast(tr("加载电台失败：\(error.localizedDescription)", "Failed to load radio: \(error.localizedDescription)"), isError: true) }
            }
        } else {
            radioBoards = []
            let regionID = features.feedRegionID(kind: "radio")
            let initialBoard = (!regionID.isEmpty && normalized == regionID) ? (activeRadioBoard.isEmpty ? "hot" : activeRadioBoard) : ""
            await loadRadioBoard(initialBoard)
        }
    }

    public func setRadioCountry(_ country: String) async {
        radioCountry = country.uppercased()
        userStore.radioCountry = radioCountry
        let regionID = features.feedRegionID(kind: "radio")
        if !regionID.isEmpty && radioSource == regionID {
            await loadRadioBoard(activeRadioBoard)
        }
    }

    public func loadRadioBoard(_ id: String) async {
        radioQuerySeq += 1; let seq = radioQuerySeq
        let regionID = features.feedRegionID(kind: "radio")
        let isRegion = !regionID.isEmpty && radioSource == regionID
        let target = isRegion ? (id.isEmpty ? "hot" : id) : id
        activeRadioBoard = target
        radioSearchMode = false
        radioSearchResults = []
        radioError = nil
        radioLoading = true
        let countryParam = isRegion ? radioCountry : radioSource
        await runTabTask("radio") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.fetchRadioBoards(id: target, limit: 0, country: countryParam)
                guard seq == self.radioQuerySeq, !Task.isCancelled else { return }
                self.radioLoading = false
                if !res.boards.isEmpty {
                    if self.radioBoards != res.boards { self.radioBoards = res.boards }
                    if target.isEmpty {
                        self.activeRadioBoard = res.boards[0].id
                    }
                }
                if !res.countries.isEmpty && self.radioCountries != res.countries { self.radioCountries = res.countries }
                if self.radios != res.stations { self.radios = res.stations }
            } catch {
                guard seq == self.radioQuerySeq, !Task.isCancelled else { return }
                self.radioLoading = false
                self.radioError = error.localizedDescription
                if !self.radios.isEmpty { self.showToast(tr("加载电台榜单失败：\(error.localizedDescription)", "Failed to load radio chart: \(error.localizedDescription)"), isError: true) }
            }
        }
    }

    public func exitPodcastSearch() {
        podcastSearchMode = false
        podcastSearchResults = []
    }

    public func exitRadioSearch() {
        radioSearchMode = false
        radioSearchResults = []
    }
}

import Foundation
import MuzikoCore

extension AppState {
    // MARK: - Initial Load

    private func beginSlowConnect() {
        slowConnectDepth += 1
        guard slowConnectDepth == 1 else { return }
        slowConnectTask?.cancel()
        isBootConnecting = false
        slowConnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { self?.isBootConnecting = true }
        }
    }

    private func endSlowConnect() {
        slowConnectDepth = max(0, slowConnectDepth - 1)
        guard slowConnectDepth == 0 else { return }
        slowConnectTask?.cancel()
        slowConnectTask = nil
        isBootConnecting = false
    }

    public func refreshAll(initialTab: String? = nil) async {
        guard !embeddedCoreURL.isEmpty else {
            await startEmbeddedCoreAndConnect(musicDir: config.localMusicDir)
            return
        }
        refreshSeq += 1
        let seq = refreshSeq
        isLoading = true
        connectionStatus = .connecting
        loadedTabs.removeAll()
        loadingTabGen.removeAll()
        beginSlowConnect()
        defer {
            if seq == refreshSeq { isLoading = false }
            endSlowConnect()
        }
        do {
            let requestedTab = initialTab ?? lastTab
            let prefetchLocal = !features.isRemote && (requestedTab == "library" || requestedTab.isEmpty)
            async let featTask = client.fetchFeatures()
            async let localTask: LocalLibraryResult? = prefetchLocal
                ? (try? await client.fetchLocalDetailed(dir: selectedLocalDir, query: localQuery, offset: 0, limit: localPageSize, includeDirs: true))
                : nil
            let feat = try await featTask
            guard seq == refreshSeq else { return }
            self.features = feat
            if !feat.remoteError.isEmpty {
                self.isConnected = false
                self.connectionStatus = .unreachable(feat.remoteError)
                self.syncStoreFavorites()
                self.history = (try? await self.client.fetchHistory()) ?? self.history
                self.playlists = (try? await self.client.fetchPlaylists()) ?? self.playlists
                self.progressMap = (try? await self.client.fetchAllProgress()) ?? self.progressMap
                return
            }
            DeviceConfig.shared.cachedFeatures = feat
            self.syncLocalScanning(feat.libraryScanning)
            self.isConnected = true
            self.connectionStatus = .connected
            normalizeActiveSources(for: feat)

            let targetTab = isTabEnabled(requestedTab, in: feat) ? requestedTab : firstVisibleTab(from: feat)
            if targetTab == "library", !feat.isRemote, let bootLocal = await localTask, bootLocal.transfer == nil {
                rawLocalTracks = bootLocal.tracks
                localTracks = sortLocalItems(bootLocal.tracks)
                localTotal = bootLocal.total
                localRawOffset = bootLocal.tracks.count
                localServerDirs = bootLocal.dirs
                localDirCounts = bootLocal.dirCounts
                noteLocalDirsLoaded(scanning: bootLocal.scanning)
                localError = bootLocal.error
                syncLocalScanning(bootLocal.scanning)
                if bootLocal.scanning { scheduleLocalRefresh() }
                loadedTabs.insert("library")
            } else if targetTab == "library" || targetTab == "mine" {
                await ensureTabLoaded(targetTab, force: true)
            } else {
                Task { @MainActor [weak self] in
                    await self?.ensureTabLoaded(targetTab, force: true)
                }
            }

            Task { @MainActor in
                async let progTask = (try? await self.client.fetchAllProgress()) ?? [:]
                async let vipTask = (try? await self.client.fetchVips()) ?? []
                if targetTab != "mine" {
                    async let histTask = (try? await self.client.fetchHistory()) ?? []
                    async let plTask = (try? await self.client.fetchPlaylists()) ?? []
                    let (h, pl) = await (histTask, plTask)
                    self.syncStoreFavorites()
                    self.history = h
                    self.playlists = pl
                }
                let (prog, vips) = await (progTask, vipTask)
                self.progressMap = prog
                self.vips = vips
            }
        } catch {
            guard seq == refreshSeq else { return }
            self.isConnected = false
            self.connectionStatus = .unreachable(error.localizedDescription)
            showToast(tr("音乐服务暂未响应：\(error.localizedDescription)", "Core not responding: \(error.localizedDescription)"), isError: true)
        }
    }

    public func refreshHealthSummary() async {
        if let feat = try? await client.fetchFeatures() {
            self.features = feat
            self.syncLocalScanning(feat.libraryScanning)
        }
    }

    private func normalizeActiveSources(for feat: ServerFeatures) {
        if feat.onlineSources.count <= 1 {
            selectedOnlineSource = feat.onlineSources.first ?? ""
        } else if !selectedOnlineSource.isEmpty && !feat.onlineSources.contains(selectedOnlineSource) {
            selectedOnlineSource = ""; userStore.onlineSource = ""
        }
        if let first = feat.podcastSources.first, !feat.podcastSources.contains(podcastSource) {
            podcastSource = first; userStore.podcastSource = first
        }
        if let first = feat.radioSources.first, !feat.radioSources.contains(radioSource) {
            radioSource = first; userStore.radioSource = first
        }
    }

    private func resetRemoteTabCaches() {
        boards = []; activeBoardID = ""; boardTracks = []; boardRawOffset = 0; boardHasMore = false; boardLoadingMore = false; boardQuery = ""; cloudPlaylists = [:]; cloudPlLoading = []; cloudPlErrors = [:]; activePlaylistQueueKey = ""; activeLocalPlaylistID = ""; searchTracks = []; searchRawOffset = 0; searchHasMore = false; searchLoadingMore = false; searchActiveQuery = ""; searchActiveSource = ""; onlineSearchMode = false; onlineError = nil
        podcastFeeds = []; selectedPodcastFeed = nil; podcastEpisodes = []; podcastBoards = []; activePodcastGenre = ""; podcastSearchMode = false; podcastSearchResults = []; podcastError = nil
        radios = []; radioBoards = []; activeRadioBoard = "hot"; radioCountries = []; radioSearchMode = false; radioSearchResults = []; radioError = nil; vips = []
    }

    @discardableResult
    public func applyRemoteServer(url: String) async -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = { (s: String) -> String in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if t.isEmpty { return "" }
            let full = t.contains("://") ? t : "http://" + t
            guard var comps = URLComponents(string: full) else { return full }
            comps.scheme = comps.scheme?.lowercased()
            comps.host = comps.host?.lowercased()
            return comps.string ?? full
        }
        let cur = features.isRemote ? norm(features.remoteURL) : ""
        if norm(trimmed) == cur { return nil }
        beginSlowConnect()
        defer { endSlowConnect() }
        do {
            try await client.setRemote(url: trimmed)
            rawLocalTracks = []; localTracks = []; localTotal = 0; localRawOffset = 0; localServerDirs = []; localDirCounts = [:]; selectedLocalDir = ""; localQuery = ""; localLoadingMore = false; localError = nil
            resetRemoteTabCaches()
            await CoverImageCache.shared.clearAll()
            await refreshAll(initialTab: lastTab)
            showToast(features.isRemote ? tr("已连接远程服务：\(features.remoteURL)", "Connected: \(features.remoteURL)") : tr("已切回内置核心", "Switched to built-in core"))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func applySourcesReload(_ feat: ServerFeatures) async -> String {
        self.features = feat
        DeviceConfig.shared.cachedFeatures = feat
        resetRemoteTabCaches()
        for t in ["online", "podcast", "radio"] {
            cancelTabLoading(t)
            loadedTabs.remove(t)
        }
        normalizeActiveSources(for: feat)
        var targetTab = ""
        let parts = feat.focus.split(separator: ":", maxSplits: 1).map(String.init)
        if let tab = parts.first, !tab.isEmpty, isTabEnabled(tab, in: feat) {
            let id = parts.count > 1 ? parts[1] : ""
            if tab == "online", !id.isEmpty, feat.onlineSources.contains(id) { setOnlineSource(id) }
            else if tab == "podcast", !id.isEmpty, feat.podcastSources.contains(id) { podcastSource = id; userStore.podcastSource = id }
            else if tab == "radio", !id.isEmpty, feat.radioSources.contains(id) { radioSource = id; userStore.radioSource = id }
            targetTab = tab
            focusTab = tab
            focusTabTick += 1
        }
        if let fetchedVips = try? await client.fetchVips() {
            vips = fetchedVips
        }
        showToast(feat.message.isEmpty ? tr("音源配置已更新", "Sources updated") : feat.message)
        return targetTab
    }

    func reloadTabAfterSources(_ feat: ServerFeatures, focusTab: String) async {
        let target = focusTab.isEmpty
            ? (isTabEnabled(lastTab, in: feat) ? lastTab : firstVisibleTab(from: feat))
            : focusTab
        if !target.isEmpty { await ensureTabLoaded(target) }
    }

    public func manageSources(
        raw: String = "",
        toggle: String = "",
        del: String = "",
        move: String = "",
        useDefault: Bool = false,
        preview: Bool = false
    ) async throws -> MuzikoClient.SourcesResult {
        let res = try await client.manageSources(raw: raw, toggle: toggle, del: del, move: move, useDefault: useDefault, preview: preview)
        if !preview {
            if let h = res.health {
                Task { let t = await applySourcesReload(h); await reloadTabAfterSources(h, focusTab: t) }
            } else if !raw.isEmpty {
                showToast(tr("音源配置已更新", "Sources updated"))
            }
        }
        return res
    }

    func isTabEnabled(_ tab: String, in feat: ServerFeatures) -> Bool {
        switch tab {
        case "online": return feat.online && !feat.onlineSources.isEmpty
        case "library": return feat.sources.contains("library")
        case "podcast": return feat.podcast
        case "radio": return feat.radio
        case "mine": return true
        default: return false
        }
    }

    private func firstVisibleTab(from feat: ServerFeatures) -> String {
        feat.sources.first { isTabEnabled($0, in: feat) } ?? "mine"
    }

    private func applyOnlineBoards(_ res: BoardsResult) async {
        boards = res.boards
        if let targetBoard = filteredBoards.first(where: { $0.id == activeBoardID }) ?? filteredBoards.first {
            if !res.firstBoardID.isEmpty && res.firstBoardID == targetBoard.id {
                activeBoardID = targetBoard.id
                onlineSearchMode = false
                if res.tracks.isEmpty && !res.firstError.isEmpty {
                    boardTracks = []
                    boardRawOffset = 0
                    boardHasMore = false
                    onlineError = res.firstError
                } else {
                    boardTracks = res.tracks
                    boardRawOffset = res.tracks.count
                    boardHasMore = res.hasMore && boardRawOffset < 500
                    onlineError = nil
                }
            } else if boardTracks.isEmpty || activeBoardID != targetBoard.id {
                await loadBoard(targetBoard.id)
            }
        } else {
            activeBoardID = ""
            boardTracks = []
            boardRawOffset = 0
            boardHasMore = false
            onlineError = nil
        }
    }

    public func ensureTabLoaded(_ tab: String, force: Bool = false) async {
        guard isConnected else { return }
        if !force && (loadingTabGen[tab] != nil || (loadedTabs.contains(tab) && !(tab == "library" && isDownloading))) { return }
        nextLoadGen += 1
        let loadGen = nextLoadGen
        loadingTabGen[tab] = loadGen
        defer { if loadingTabGen[tab] == loadGen { loadingTabGen[tab] = nil } }
        switch tab {
        case "library":
            await loadLocalPage(reset: true)
            if localError == nil || !localTracks.isEmpty { loadedTabs.insert(tab) }
        case "online":
            guard features.online else { return }
            onlineQuerySeq += 1
            let seq = onlineQuerySeq
            onlineError = nil
            onlineLoading = true
            var fetched: BoardsResult? = nil
            await runTabTask("online") { [weak self] in
                guard let self else { return }
                do {
                    let res = try await self.client.fetchBoardsWithFirst(includeFirst: self.activeBoardID.isEmpty, limit: 30)
                    guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                    self.onlineLoading = false
                    fetched = res
                } catch {
                    guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                    self.onlineLoading = false
                    self.onlineError = error.localizedDescription
                }
            }
            if let res = fetched, seq == onlineQuerySeq {
                await applyOnlineBoards(res)
                if onlineError == nil || !boardTracks.isEmpty { loadedTabs.insert(tab) }
            }
        case "podcast":
            guard features.podcast else { return }
            await loadPodcastSource(podcastSource, autoLoadFirst: false)
            if podcastError == nil || !podcastFeeds.isEmpty { loadedTabs.insert(tab) }
        case "radio":
            guard features.radio else { return }
            await loadRadioSource(radioSource)
            if radioError == nil || !radios.isEmpty { loadedTabs.insert(tab) }
        case "mine", "favorites", "history", "playlists", "settings":
            async let histTask = try? await client.fetchHistory()
            async let plTask = try? await client.fetchPlaylists()
            let (h, pl) = await (histTask, plTask)
            syncStoreFavorites()
            if let h, history != h { history = h }
            if let pl, playlists != pl { playlists = pl }
            loadedTabs.insert(tab)
        default:
            break
        }
    }

    @discardableResult
    public func loadLocalPage(reset: Bool, dir: String? = nil, query: String? = nil) async -> String? {
        if let dir { selectedLocalDir = dir }
        if let query { localQuery = query }
        if !reset && (localLoadingMore || localRawOffset >= localTotal) { return nil }

        localQuerySeq += 1
        let seq = localQuerySeq
        let targetDir = selectedLocalDir
        let targetQuery = localQuery
        let offset = reset ? 0 : localRawOffset
        let needDirs = reset && localServerDirs.isEmpty
        localLoadingMore = true
        if reset { localError = nil }

        do {
            let res = try await client.fetchLocalDetailed(
                dir: targetDir,
                query: targetQuery,
                offset: offset,
                limit: localPageSize,
                includeDirs: needDirs
            )
            guard seq == localQuerySeq else { return nil }
            localLoadingMore = false
            if let tr = res.transfer {
                localQuery = ""
                let switched = await applyTransferImported(kind: tr.kind, health: tr.health, vips: tr.vips) ?? ""
                if switched.isEmpty { _ = await loadLocalPage(reset: true) }
                return switched
            }
            syncLocalScanning(res.scanning)
            if localTotal != res.total { localTotal = res.total }
            if localError != res.error { localError = res.error }
            if !res.dirs.isEmpty && localServerDirs != res.dirs { localServerDirs = res.dirs }
            if !res.dirCounts.isEmpty && localDirCounts != res.dirCounts { localDirCounts = res.dirCounts }
            if reset { noteLocalDirsLoaded(scanning: res.scanning) }
            if reset {
                localRawOffset = res.tracks.count
                rawLocalTracks = res.tracks
                let next = sortLocalItems(res.tracks)
                if localTracks != next { localTracks = next }
            } else {
                let existing = Set(rawLocalTracks.map(\.key))
                let fresh = res.tracks.filter { !existing.contains($0.key) }
                if !fresh.isEmpty {
                    rawLocalTracks.append(contentsOf: fresh)
                    localTracks.append(contentsOf: sortLocalItems(fresh))
                }
                localRawOffset += res.tracks.count
                if res.tracks.isEmpty { localTotal = localRawOffset }
            }
            if res.scanning { scheduleLocalRefresh() }
            return nil
        } catch {
            guard seq == localQuerySeq else { return nil }
            localLoadingMore = false
            if error is CancellationError {
                if localScanSince != nil { scheduleLocalRefresh() }
                return nil
            }
            syncLocalScanning(false)
            localError = error.localizedDescription
            if !localTracks.isEmpty { showToast(error.localizedDescription, isError: true) }
            return nil
        }
    }

    private func syncLocalScanning(_ on: Bool) {
        if on {
            localScanHideTask?.cancel()
            localScanSince = localScanSince ?? Date()
            localScanning = true
            return
        }
        localRefreshTask?.cancel()
        localRefreshTask = nil
        guard let since = localScanSince else {
            localScanning = false
            return
        }
        localScanSince = nil
        localScanHideTask?.cancel()
        let wait = max(0, 1.0 - Date().timeIntervalSince(since))
        if wait <= 0 { localScanning = false; return }
        localScanHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if !Task.isCancelled { self?.localScanning = false }
        }
    }

    private func scheduleLocalRefresh() {
        guard localRefreshTask == nil else { return }
        localRefreshTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.localRefreshTask = nil } }
            var tick = 0
            while !Task.isCancelled {
                let delayNs: UInt64 = tick < 25 ? 800_000_000 : 2_000_000_000
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, !Task.isCancelled, self.localScanSince != nil else { return }
                tick += 1
                await self.loadLocalPage(reset: true)
                if self.localScanSince == nil { return }
            }
        }
    }

    public func rescanLocal() async {
        // 独立于外部（如 iOS .refreshable）取消，避免下拉回弹取消 Task 后 localScanning 永久卡死
        await Task { [weak self] in
            guard let self else { return }
            guard self.features.canWriteLibrary else { await self.loadLocalPage(reset: true); return }
            self.syncLocalScanning(true)
            self.localError = nil
            do {
                try await self.client.rescanLocal()
                self.localServerDirs = []
                await self.loadLocalPage(reset: true)
            } catch {
                self.syncLocalScanning(false)
                self.localError = error.localizedDescription.isEmpty ? tr("重扫失败", "Rescan failed") : error.localizedDescription
                self.showToast(self.localError ?? "", isError: true)
            }
        }.value
    }

    public func deleteLocalTrack(_ track: TrackItem) async {
        let rel = track.localFile
        guard !rel.isEmpty else { return }
        do {
            try await client.deleteLocalTrack(file: rel)
            if let idx = player.queue.firstIndex(where: { $0.key == track.key }) {
                activeQueueTitle = ""
                player.removeFromQueue(at: idx)
            }
            localServerDirs = []
            showToast(tr("已删除：\(track.title)", "Deleted: \(track.title)"))
            await loadLocalPage(reset: true)
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("删除失败", "Delete failed") : error.localizedDescription, isError: true)
        }
    }
}

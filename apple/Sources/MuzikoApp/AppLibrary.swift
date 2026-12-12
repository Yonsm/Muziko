import Foundation
import MuzikoCore

extension AppState {
    // MARK: - Playback Helpers

    public func playTracks(_ list: [TrackItem], startIndex: Int) {
        var playable: [TrackItem] = []
        var targetIdx = 0
        for (i, item) in list.enumerated() where item.kind != "playlist" && item.kind != "podcast_feed" {
            if i == startIndex { targetIdx = playable.count }
            playable.append(item)
        }
        guard !playable.isEmpty else { return }
        activePlaylistQueueKey = ""
        activeLocalPlaylistID = ""
        activeQueueTitle = ""
        queueSortMode = ""
        let track = playable[targetIdx]
        let resume = progressMap[track.key] ?? 0
        player.playList(playable, startIndex: targetIdx, resumeAt: resume > 3 ? resume : 0)
        if resume > 3 {
            showToast(tr("已自动续播至 \(Self.formatTime(resume))", "Resumed at \(Self.formatTime(resume))"))
        }
    }

    public func enqueueNext(_ track: TrackItem) {
        switch player.enqueueNext(track) {
        case .queuedEmpty: activeQueueTitle = ""; showToast(tr("已加入队列：\(track.title)", "Queued: \(track.title)"))
        case .queuedNext: activeQueueTitle = ""; showToast(tr("下一首播放：\(track.title)", "Playing next: \(track.title)"))
        case .alreadyPlaying: showToast(tr("当前正在播放：\(track.title)", "Already playing: \(track.title)"))
        }
    }

    public func playInsertNext(_ track: TrackItem) {
        activeQueueTitle = ""
        let resume = progressMap[track.key] ?? 0
        player.playInsertNext(track, resumeAt: resume > 3 ? resume : 0)
        if resume > 3 {
            showToast(tr("已自动续播至 \(Self.formatTime(resume))", "Resumed at \(Self.formatTime(resume))"))
        }
    }

    public func pickPodcastResumeIndex(_ episodes: [TrackItem]) -> Int {
        guard !episodes.isEmpty else { return 0 }
        let idxMap = Dictionary(episodes.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        for h in history {
            if let idx = idxMap[h.key], !isEpisodeFinished(episodes[idx]) { return idx }
        }
        return episodes.firstIndex(where: { !isEpisodeFinished($0) }) ?? 0
    }

    // MARK: - Favorites & Playlists

    func syncStoreFavorites() {
        let f = userStore.favorites
        let pe = userStore.podcastFavEpisodes
        if favorites != f || podcastFavEpisodes != pe {
            favorites = f
            podcastFavEpisodes = pe
            favoriteKeys = Set(f.map(\.key)).union(pe.map(\.key))
        }
        let subs = userStore.podcastSubs
        if podcastSubs != subs { podcastSubs = subs }
        let rs = userStore.radioSubs
        if radioSubs != rs { radioSubs = rs }
    }

    public func canFavorite(_ track: TrackItem) -> Bool { true }

    public func isFavorite(_ track: TrackItem) -> Bool {
        track.kind == "radio" ? isRadioSubscribed(track) : favoriteKeys.contains(track.key)
    }

    public func toggleFavorite(_ track: TrackItem) async {
        if track.kind == "radio" {
            _ = toggleRadioSub(track)
            return
        }
        do {
            let added = try await client.toggleFavorite(track)
            syncStoreFavorites()
            showToast(added ? tr("已收藏：\(track.title)", "Favorited: \(track.title)") : tr("已取消收藏：\(track.title)", "Removed favorite: \(track.title)"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("收藏操作失败", "Favorite failed") : error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    public func createPlaylist(name: String) async -> PlaylistInfo? {
        let trimmed = name
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await client.createPlaylist(name: trimmed)
            playlists.insert(created, at: 0)
            showToast(tr("已创建歌单：\(trimmed)", "Created playlist: \(trimmed)"))
            return created
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("创建歌单失败", "Create playlist failed") : error.localizedDescription, isError: true)
            return nil
        }
    }

    public func deletePlaylist(_ playlist: PlaylistInfo) async {
        do {
            try await client.deletePlaylist(id: playlist.id)
            playlists.removeAll { $0.id == playlist.id }
            showToast(tr("已删除歌单：\(playlist.name)", "Deleted playlist: \(playlist.name)"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("删除歌单失败", "Delete playlist failed") : error.localizedDescription, isError: true)
        }
    }

    public func addToPlaylist(playlistID: String, track: TrackItem) async {
        do {
            try await client.addToPlaylist(playlistID: playlistID, track: track)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已加入歌单", "Added to playlist"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("加入歌单失败", "Add to playlist failed") : error.localizedDescription, isError: true)
        }
    }

    public func removeFromPlaylist(playlistID: String, trackKey: String) async {
        do {
            try await client.removeFromPlaylist(playlistID: playlistID, trackKey: trackKey)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已从歌单移除", "Removed from playlist"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("移除失败", "Remove failed") : error.localizedDescription, isError: true)
        }
    }

    public func renamePlaylist(id: String, name: String) async {
        let trimmed = name
        guard !trimmed.isEmpty else { return }
        do {
            try await client.renamePlaylist(id: id, name: trimmed)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已重命名歌单为：\(trimmed)", "Renamed to: \(trimmed)"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("重命名失败", "Rename failed") : error.localizedDescription, isError: true)
        }
    }

    public func movePlaylist(id: String, to index: Int) async {
        await client.movePlaylist(id: id, to: index)
        playlists = (try? await client.fetchPlaylists()) ?? playlists
    }

    // MARK: - 在线下载入库（单曲 / 批量队列 + 取消）

    public func enqueueDownloads(_ tracks: [TrackItem], dir: String = "", confirmed: Bool = false) {
        guard features.canWriteLibrary else { return }
        var seen = Set<String>()
        let candidates = tracks.filter { t in
            t.isDownloadable && seen.insert(t.key).inserted
        }
        guard !candidates.isEmpty else {
            showToast(tr("当前列表中没有可下载的在线曲目", "No downloadable online tracks"))
            return
        }
        var queuedKeys = Set(downloadQueue.map(\.key))
        if let cur = activeDownloadKey { queuedKeys.insert(cur) }
        let pending = candidates.filter { !queuedKeys.contains($0.key) }
        guard !pending.isEmpty else {
            showToast(tr("所选曲目已在下载队列中", "Already in download queue"))
            return
        }
        if !confirmed {
            guard !checkingDownload else { return }
            checkingDownload = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.checkingDownload = false }
                let exists = await self.client.checkDownloaded(pending, dir: dir)
                var toDownload: [TrackItem] = []
                var skipped = 0
                for (i, t) in pending.enumerated() {
                    if i < exists.count && exists[i] { skipped += 1 } else { toDownload.append(t) }
                }
                guard !toDownload.isEmpty else {
                    self.showToast(skipped == 1 ? tr("该曲目已存在", "Track already exists") : tr("全部 \(skipped) 首曲目已存在", "All \(skipped) tracks already exist"))
                    return
                }
                if toDownload.count > 1 {
                    self.pendingBatchDownloadTracks = toDownload
                    self.pendingBatchDownloadDir = dir
                    self.pendingBatchDownloadSkipped = skipped
                    self.showBatchDownloadConfirm = true
                    return
                }
                self.enqueueDownloads(toDownload, dir: dir, confirmed: true)
            }
            return
        }
        if !dir.isEmpty { for t in pending { downloadDirs[t.key] = dir } }
        downloadQueue.append(contentsOf: pending)
        if isDownloading {
            downloadTotal += pending.count
            syncDownloadProgress()
            showToast(tr("已追加 \(pending.count) 首到下载队列", "Added \(pending.count) to download queue"))
        } else {
            startDownloadWorker()
        }
    }

    public func cancelDownloads() {
        guard isDownloading else { return }
        downloadTask?.cancel()
        downloadTask = nil
        downloadSeq += 1
        downloadQueue.removeAll()
        downloadDirs.removeAll()
        activeDownloadKey = nil
        downloadDone = 0
        downloadTotal = 0
        downloadProgress = 0
        downloadHoverTitle = ""
        isDownloading = false
        downloadStatusText = ""
        showToast(tr("已取消下载", "Download cancelled"))
        _ = try? EmbeddedCoreManager.shared.invoke("cancel_downloads")
    }

    private func syncDownloadProgress() {
        let total = max(1, downloadTotal)
        let idx = min(downloadDone + 1, total)
        downloadStatusText = tr("下载中 \(idx)/\(total)", "Downloading \(idx)/\(total)")
        downloadProgress = Double(downloadDone) / Double(total)
    }

    private func startDownloadWorker() {
        downloadTask?.cancel()
        downloadSeq += 1
        let seq = downloadSeq
        downloadDone = 0
        downloadTotal = downloadQueue.count
        downloadProgress = 0
        isDownloading = true
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var ok = 0, skipped = 0, fail = 0, lastErr = ""
            while self.downloadSeq == seq && !self.downloadQueue.isEmpty {
                let track = self.downloadQueue.removeFirst()
                self.activeDownloadKey = track.key
                self.downloadHoverTitle = track.title
                self.syncDownloadProgress()
                do {
                    let dir = self.downloadDirs.removeValue(forKey: track.key) ?? ""
                    let res = try await self.client.downloadTrack(track, quality: self.player.audioQuality, dir: dir)
                    if res.skipped { skipped += 1 } else { ok += 1 }
                } catch {
                    if self.downloadSeq == seq { fail += 1; lastErr = error.localizedDescription }
                }
                if self.downloadSeq == seq {
                    self.downloadDone += 1
                    self.downloadProgress = Double(self.downloadDone) / Double(max(1, self.downloadTotal))
                }
            }
            if self.downloadSeq == seq {
                self.activeDownloadKey = nil
                self.downloadHoverTitle = ""
                self.downloadProgress = 0
                self.isDownloading = false
                self.downloadStatusText = ""
                if ok + skipped + fail > 0 {
                    var parts: [String] = []
                    if ok > 0 { parts.append(tr("成功 \(ok) 首", "\(ok) saved")) }
                    if skipped > 0 { parts.append(tr("已存在 \(skipped) 首", "\(skipped) skipped")) }
                    if fail > 0 { parts.append(tr("失败 \(fail) 首", "\(fail) failed")) }
                    let base = parts.count == 1 && skipped == 1
                        ? tr("该曲目已存在", "Track already exists")
                        : tr("下载完成：", "Download done: ") + parts.joined(separator: tr("，", ", "))
                    let msg = (fail > 0 && ok == 0 && !lastErr.isEmpty) ? "\(base) (\(lastErr))" : base
                    self.showToast(msg, isError: fail > 0 && ok == 0)
                }
            }
            if ok > 0 {
                self.loadedTabs.remove("library")
                self.localServerDirs = []
                await self.loadLocalPage(reset: true)
            }
        }
    }
}

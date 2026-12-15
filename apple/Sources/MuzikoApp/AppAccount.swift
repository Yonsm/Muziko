import Foundation
import MuzikoCore

extension AppState {
    // MARK: - 个人数据清理与统一迁移

    private func syncFromUserStore(applyTab: Bool) async {
        syncStoreFavorites()
        history = (try? await client.fetchHistory()) ?? []
        playlists = (try? await client.fetchPlaylists()) ?? []
        progressMap = (try? await client.fetchAllProgress()) ?? [:]
        themeRaw = userStore.theme
        #if os(macOS)
        systemColorScheme = MuzikoWebTheme.currentSystemColorScheme
        #endif
        activeTheme.applySystemAppearance()
        if applyTab { lastTab = userStore.tab }
        if sortMode != userStore.sort {
            sortMode = userStore.sort
            loadedTabs.remove("library")
            activePlaylistQueueKey = ""
        }
        searchHistory = userStore.searchHistory
        podcastHistory = userStore.podcastHistory
        radioHistory = userStore.radioHistory
        selectedOnlineSource = userStore.onlineSource
        podcastSource = userStore.podcastSource
        podcastCountry = userStore.podcastCountry
        radioSource = userStore.radioSource
        radioCountry = userStore.radioCountry
        mineTab = userStore.mineTab
        autoCheckUpdate = userStore.autoCheckUpdate
        ignoredUpdateVersion = userStore.ignoredUpdateVersion
        recomputeAvailableUpdate()
        player.reloadPersistedState()
    }

    public func transferExport(kind: String) async throws -> MuzikoClient.TransferExportResult {
        try await client.transferExport(kind: kind)
    }

    @discardableResult
    public func transferImport(kind: String, text: String, probe: Bool = false) async throws -> Bool {
        let res = try await client.transferImport(kind: kind, text: text, probe: probe)
        guard !res.kind.isEmpty else { return false }
        await applyTransferImported(kind: res.kind, health: res.health, vips: res.vips)
        return true
    }

    public func transferStart(kind: String) async throws -> MuzikoClient.TransferStartResult {
        try await client.transferStart(kind: kind)
    }

    public func transferPoll(id: String) async throws -> MuzikoClient.TransferPollResult {
        try await client.transferPoll(id: id)
    }


    @discardableResult
    public func applyTransferImported(kind: String, health: ServerFeatures? = nil, vips newVips: [VIPStatus]? = nil) async -> String? {
        switch kind {
        case "user":
            await syncFromUserStore(applyTab: true)
            showToast(tr("已导入用户数据", "User data imported"))
        case "vip":
            if let newVips { vips = newVips } else { await refreshVips() }
            cloudPlaylists = [:]
            refreshOnlineAfterVipChange()
            showToast(tr("已导入平台账号", "Platform accounts imported"))
        case "sources":
            if let h = health {
                let t = await applySourcesReload(h)
                await reloadTabAfterSources(h, focusTab: t)
                return t
            }
            showToast(tr("音源配置已更新", "Sources updated"))
        default:
            break
        }
        return nil
    }


    public func clearAllPersonalData() async {
        do {
            player.clearQueue()
            try await client.clearAllPersonalData()
            await syncFromUserStore(applyTab: false)
            showToast(tr("已清空本机数据", "Local data cleared"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("清空失败", "Clear failed") : error.localizedDescription, isError: true)
        }
    }

    // MARK: - Multi-Platform VIP

    public func refreshVips() async {
        if let fresh = try? await client.fetchVips() { vips = fresh }
    }

    private func refreshOnlineAfterVipChange() {
        guard features.online else { return }
        if onlineSearchMode, let q = searchHistory.first, !q.isEmpty {
            Task { await searchOnline(query: q) }
        } else if !activeBoardID.isEmpty {
            Task { await loadBoard(activeBoardID) }
        }
    }

    @discardableResult
    public func saveVip(platform: String, cookie: String, nickname: String = "") async -> Bool {
        do {
            vips = try await client.saveVip(platform: platform, cookie: cookie, nickname: nickname)
            refreshOnlineAfterVipChange()
            let label = features.sourceShortName(platform)
            showToast(tr("\(label) 会员凭据已保存", "Saved VIP Cookie for \(label)"))
            return true
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("保存失败", "Save failed") : error.localizedDescription, isError: true)
            return false
        }
    }

    public func deleteVip(platform: String) async {
        do {
            vips = try await client.deleteVip(platform: platform)
            refreshOnlineAfterVipChange()
            let label = features.sourceShortName(platform)
            showToast(tr("已清除 \(label) 会员", "Signed out of \(label)"))
        } catch {
            showToast(error.localizedDescription.isEmpty ? tr("退出失败", "Sign out failed") : error.localizedDescription, isError: true)
        }
    }

    public func startVipQr(platform: String) async throws -> VIPQRStart {
        try await client.startVipQr(platform: platform)
    }

    public func pollVipQr(platform: String, id: String) async throws -> VIPQRPoll {
        let res = try await client.pollVipQr(platform: platform, id: id)
        if res.status == "ok" {
            if let list = res.vips {
                vips = list
            } else if let list = try? await client.fetchVips() {
                vips = list
            }
            refreshOnlineAfterVipChange()
            let label = features.sourceShortName(platform)
            showToast(tr("已登录 \(label) 会员", "Signed in to \(label)"))
        }
        return res
    }


    public var podcastRegionOptions: [(id: String, name: String)] {
        features.feedRegions(kind: "podcast").map { ($0, TrackItem.regionDisplayName($0, isRadio: false)) }
    }

    public var radioRegionOptions: [(id: String, name: String)] {
        var opts: [(id: String, name: String)] = [("", tr("全球", "Global"))]
        var seen: Set<String> = [""]
        let rawCodes = radioCountries.isEmpty ? features.feedRegions(kind: "radio") : radioCountries.map(\.id)
        for code in rawCodes {
            let up = code.uppercased()
            guard up.count == 2, seen.insert(up).inserted else { continue }
            opts.append((up, TrackItem.regionDisplayName(up, isRadio: true)))
        }
        return opts
    }

    public func isEpisodeFinished(_ track: TrackItem) -> Bool {
        userStore.isPlayed(key: track.key)
    }

    public func playedEpisodeKeys() -> Set<String> {
        userStore.playedKeys()
    }

    private func importSchemeURL(_ url: URL) async {
        if !EmbeddedCoreManager.shared.isRunning {
            let dir = UserStore.shared.musicDir
            await Task.detached(priority: .userInitiated) {
                _ = EmbeddedCoreManager.shared.open(musicDir: dir)
            }.value
        }
        do { try await transferImport(kind: "", text: url.absoluteString) }
        catch { showToast(error.localizedDescription, isError: true) }
    }

    #if os(iOS)
    /// 接收来自「文件」或隔空投送打开的音频文件，安全拷贝入本地曲库并自动重扫。
    public func handleIncomingAudioURL(_ url: URL) async {
        if url.scheme?.lowercased() == "muziko" { await importSchemeURL(url); return }
        guard url.isFileURL else { return }
        if features.isRemote {
            showToast(tr("当前已连接远程服务，无法导入到本地曲库", "Connected to remote server — cannot import locally"), isError: true)
            return
        }
        let targetDir = EmbeddedCoreManager.shared.currentMusicDir.isEmpty
            ? EmbeddedCoreManager.defaultMusicDir()
            : EmbeddedCoreManager.shared.currentMusicDir
        let summary = await iOSAudioImportService.importAudioFiles([url], into: targetDir)
        if summary.importedCount > 0 {
            await rescanLocal()
        }
        showToast(summary.toastMessage)
    }
    #elseif os(macOS)
    private static let supportedAudioExts: Set<String> = ["mp3", "flac", "m4a", "aac", "ogg", "opus", "wav", "ape"]

    /// 接收 macOS 双击打开或拖入窗口的本地音频文件/文件夹，直接加入队列播放。
    public func handleIncomingAudioURLs(_ urls: [URL]) {
        if let u = urls.first(where: { $0.scheme?.lowercased() == "muziko" }) { Task { await importSchemeURL(u) }; return }
        var audioURLs: [URL] = []
        let fm = FileManager.default
        for url in urls where url.isFileURL {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    audioURLs.append(contentsOf: items.filter { Self.supportedAudioExts.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent })
                }
            } else if Self.supportedAudioExts.contains(url.pathExtension.lowercased()) {
                audioURLs.append(url)
            }
        }
        guard !audioURLs.isEmpty else { return }
        let tracks = audioURLs.map { u in
            TrackItem(
                key: "localfile:\(u.path)",
                kind: "library",
                title: u.deletingPathExtension().lastPathComponent,
                url: u.absoluteString,
                directUrl: u.absoluteString
            )
        }
        player.playList(tracks, startIndex: 0)
        showToast(tracks.count == 1 ? tr("正在播放：\(tracks[0].title)", "Playing: \(tracks[0].title)") : tr("已加载 \(tracks.count) 首音频", "Loaded \(tracks.count) tracks"))
    }
    #endif
}

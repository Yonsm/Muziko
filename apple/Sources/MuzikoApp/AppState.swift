import Foundation
import SwiftUI
import MuzikoCore

public enum ConnectionStatus: Equatable, Sendable {
    case connecting
    case connected
    case unreachable(String)
}

public enum MineTabMode: Equatable, Sendable {
    case favorites
    case localPlaylists
    case cloudPlaylists(String)
    case podcast
    case radio
    case history

    public init(mineTabKey: String) {
        if mineTabKey.hasPrefix("cloud:") {
            self = .cloudPlaylists(String(mineTabKey.dropFirst(6)))
            return
        }
        switch mineTabKey {
        case "hist": self = .history
        case "localpls": self = .localPlaylists
        case "podcast": self = .podcast
        case "radio": self = .radio
        default: self = .favorites
        }
    }

    public var emptyMessage: String {
        switch self {
        case .favorites: return tr("暂无收藏，在播放条或播放页点击爱心即可收藏", "No favorite music yet")
        case .localPlaylists: return tr("暂无自建歌单", "No playlists yet")
        case .cloudPlaylists: return tr("暂无云端歌单", "No cloud playlists")
        case .podcast: return tr("暂无播客收藏，订阅频道或收藏单集后会显示在这里", "No podcasts yet — follow a show or favorite an episode")
        case .radio: return tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet")
        case .history: return tr("暂无最近播放记录", "No recent plays")
        }
    }
}

/// 应用级状态中心：协调进程内内置 Go 核心与原生 PlaybackManager。
@MainActor
public final class AppState: ObservableObject {
    @Published public var config: ServerConfig
    @Published public var embeddedCoreURL: String = ""
    @Published public var embeddedCoreError: String? = nil
    @Published public var connectionStatus: ConnectionStatus = .connecting
    @Published public var features: ServerFeatures = .default
    @Published public var isConnected: Bool = false
    @Published public var isLoading: Bool = true
    @Published public var isBootConnecting: Bool = false
    @Published public var localScanning: Bool = false
    @Published public var toastMessage: String? = nil
    @Published public var toastIsError: Bool = false
    @Published public var toastPersist: Bool = false
    @Published public var toastHostStack: [UUID] = []
    @Published public var openNowPlayingTick: Int = 0
    @Published public var focusTab: String = ""
    @Published public var focusTabTick: Int = 0
    @Published public var openNowPlayingQueueTick: Int = 0

    var rawLocalTracks: [TrackItem] = []
    @Published public var localTracks: [TrackItem] = []
    @Published public var localTotal: Int = 0
    @Published public var localServerDirs: [String] = []
    @Published public var localDirCounts: [String: Int] = [:]
    @Published public var localDirsLoaded: Bool = false
    @Published public var lastHasLocalDirs: Bool = DeviceConfig.shared.hasLocalDirs
    @Published public var libraryPushing: Bool = false

    func noteLocalDirsLoaded(scanning: Bool) {
        guard !scanning || !localDirs.isEmpty else { return }
        localDirsLoaded = true
        let hasDirs = !localDirs.isEmpty
        if lastHasLocalDirs != hasDirs {
            lastHasLocalDirs = hasDirs
            DeviceConfig.shared.hasLocalDirs = hasDirs
        }
    }
    @Published public var localLoadingMore: Bool = false
    @Published public var localError: String? = nil
    @Published public var selectedLocalDir: String = ""
    @Published public var localQuery: String = ""
    @Published public var boards: [BoardInfo] = []
    @Published public var activeBoardID: String = ""
    @Published public var boardTracks: [TrackItem] = []
    @Published public var boardHasMore: Bool = false
    @Published public var boardLoadingMore: Bool = false
    @Published public var boardQuery: String = ""
    @Published public var loadingPlaylistKey: String? = nil
    @Published public var cloudPlaylists: [String: [TrackItem]] = [:]
    @Published public var cloudPlLoading: Set<String> = []
    @Published public var cloudPlErrors: [String: String] = [:]
    @Published public var activePlaylistQueueKey: String = ""
    public var activeLocalPlaylistID: String = ""
    public var activeQueueTitle: String = ""
    @Published public var onlineLoading: Bool = false
    @Published public var onlineError: String? = nil
    @Published public var searchTracks: [TrackItem] = []
    @Published public var searchHasMore: Bool = false
    @Published public var searchLoadingMore: Bool = false
    public var onlineHasMore: Bool { onlineSearchMode ? searchHasMore : boardHasMore }
    public var onlineLoadingMore: Bool { onlineSearchMode ? searchLoadingMore : boardLoadingMore }
    @Published public var searchHistory: [String] = []
    @Published public var onlineSearchMode: Bool = false
    public var lastOnlineQuery: String = ""
    @Published public var selectedOnlineSource: String = ""
    @Published public var lastTab: String = ""
    @Published public var sortMode: String = ""
    @Published public var queueSortMode: String = ""
    @Published public var themeRaw: String = "auto"
    @Published public internal(set) var systemColorScheme: ColorScheme = MuzikoWebTheme.currentSystemColorScheme
    @Published public var mineTab: String = "fav"

    @Published public var podcastFeeds: [PodcastFeed] = []
    @Published public var selectedPodcastFeed: PodcastFeed? = nil
    @Published public var podcastEpisodes: [TrackItem] = []
    @Published public var podcastSource: String = ""
    @Published public var podcastCountry: String = "cn"
    @Published public var podcastHistory: [String] = []
    @Published public var podcastBoards: [PodcastBoard] = []
    @Published public var activePodcastGenre: String = ""
    @Published public var podcastSearchMode: Bool = false
    @Published public var podcastSearchResults: [PodcastFeed] = []
    @Published public var podcastLoading: Bool = false
    @Published public var loadingPodcastURL: String? = nil
    @Published public var podcastError: String? = nil
    @Published public var podcastSubs: [PodcastFeed] = []
    @Published public var podcastFavEpisodes: [TrackItem] = []

    @Published public var radios: [TrackItem] = []
    @Published public var radioSource: String = ""
    @Published public var radioCountry: String = ""
    @Published public var radioHistory: [String] = []
    @Published public var radioBoards: [RadioBoard] = []
    @Published public var activeRadioBoard: String = ""
    @Published public var radioCountries: [CountryOption] = []
    @Published public var radioSearchMode: Bool = false
    @Published public var radioSearchResults: [TrackItem] = []
    @Published public var radioLoading: Bool = false
    @Published public var radioError: String? = nil
    @Published public var radioSubs: [TrackItem] = []
    @Published public var favorites: [TrackItem] = []
    @Published public var favoriteKeys: Set<String> = []
    @Published public var history: [TrackItem] = []
    @Published public var playlists: [PlaylistInfo] = []
    @Published public var progressMap: [String: TimeInterval] = [:]
    @Published public var vips: [VIPStatus] = []
    @Published public var isDownloading: Bool = false
    @Published public var downloadStatusText: String = ""
    @Published public var downloadProgress: Double = 0
    @Published public var downloadHoverTitle: String = ""
    @Published public var autoCheckUpdate: Bool = true
    @Published public var ignoredUpdateVersion: String = ""
    @Published public var updateResult: UpdateCheckResult? = nil
    @Published public var isCheckingUpdate: Bool = false
    @Published public var hasAvailableUpdate: Bool = false
    @Published public var pendingBatchDownloadTracks: [TrackItem] = []
    @Published public var pendingBatchDownloadDir: String = ""
    @Published public var pendingBatchDownloadSkipped: Int = 0
    var downloadDirs: [String: String] = [:]
    @Published public var showBatchDownloadConfirm: Bool = false

    var downloadQueue: [TrackItem] = []
    var activeDownloadKey: String? = nil
    var downloadDone: Int = 0
    var downloadTotal: Int = 0
    var checkingDownload: Bool = false
    var downloadSeq: Int = 0
    var downloadTask: Task<Void, Never>? = nil

    public let localPageSize: Int = 200
    var boardRawOffset: Int = 0
    var searchRawOffset: Int = 0
    var searchActiveQuery: String = ""
    var searchActiveSource: String = ""
    var localRawOffset: Int = 0
    public var localRemaining: Int { max(0, localTotal - localRawOffset) }
    public let player: PlaybackManager
    let client: MuzikoClient
    let userStore: UserStore
    private var toastTask: Task<Void, Never>?
    var slowConnectTask: Task<Void, Never>?
    var slowConnectDepth: Int = 0
    var refreshSeq: Int = 0
    var localRefreshTask: Task<Void, Never>?
    var localScanSince: Date?
    var localScanHideTask: Task<Void, Never>?
    private var trackStartedTask: Task<Void, Never>?
    private var silentUpdateTask: Task<Void, Never>?
    private var silentUpdateScheduled: Bool = false
    var loadedTabs: Set<String> = []
    var loadingTabGen: [String: Int] = [:]
    var nextLoadGen: Int = 0
    var localQuerySeq: Int = 0
    var onlineQuerySeq: Int = 0
    var podcastQuerySeq: Int = 0
    var podcastListSeq: Int = 0
    var radioQuerySeq: Int = 0
    var tabTasks: [String: Task<Void, Never>] = [:]
    #if os(macOS)
    private var appearanceObservers: [NSObjectProtocol] = []
    #endif
    public init(userStore: UserStore = .shared) {
        self.userStore = userStore
        self.config = ServerConfig(
            localMusicDir: userStore.musicDir,
            audioQuality: userStore.quality,
            playMode: userStore.playMode,
            playbackRate: userStore.playbackRate
        )
        self.connectionStatus = .connecting
        if let cached = DeviceConfig.shared.cachedFeatures {
            self.features = cached
            TrackItem.updateSourceNames(cached.sourceMeta)
        }
        self.client = MuzikoClient(store: userStore)
        self.player = PlaybackManager(store: userStore)
        self.lastTab = userStore.tab
        self.sortMode = userStore.sort
        self.searchHistory = userStore.searchHistory
        self.themeRaw = userStore.theme
        self.mineTab = userStore.mineTab
        self.selectedOnlineSource = userStore.onlineSource
        self.podcastSource = userStore.podcastSource
        self.podcastCountry = userStore.podcastCountry
        self.podcastHistory = userStore.podcastHistory
        self.radioSource = userStore.radioSource
        self.radioCountry = userStore.radioCountry
        self.radioHistory = userStore.radioHistory
        self.autoCheckUpdate = userStore.autoCheckUpdate
        self.ignoredUpdateVersion = userStore.ignoredUpdateVersion
        self.syncStoreFavorites()
        bindPlayerCallbacks()
        installSystemAppearanceObservers()
        (MuzikoWebTheme(rawValue: themeRaw) ?? .auto).applySystemAppearance()
    }

    public var activeTheme: MuzikoWebTheme {
        MuzikoWebTheme(rawValue: themeRaw) ?? .auto
    }

    public var resolvedPreferredColorScheme: ColorScheme? {
        activeTheme.resolvedPreferredColorScheme(system: systemColorScheme)
    }

    public func palette(for envColorScheme: ColorScheme) -> WebPalette {
        #if os(macOS)
        return WebPalette(theme: activeTheme, colorScheme: systemColorScheme)
        #else
        return WebPalette(theme: activeTheme, colorScheme: envColorScheme)
        #endif
    }

    private func installSystemAppearanceObservers() {
        #if os(macOS)
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let next = MuzikoWebTheme.currentSystemColorScheme
                if self.systemColorScheme != next {
                    self.systemColorScheme = next
                }
                if self.activeTheme.isAuto {
                    self.activeTheme.applySystemAppearance()
                }
            }
        }
        let distObs = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main,
            using: refresh
        )
        let activeObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main,
            using: refresh
        )
        appearanceObservers = [distObs, activeObs]
        #endif
    }

    public func setLastTab(_ tab: String) {
        guard !tab.isEmpty else { return }
        let normalized = UserStore.tabs.contains(tab) ? tab : "mine"
        lastTab = normalized
        userStore.tab = normalized
    }

    public func setTheme(_ raw: String) {
        themeRaw = UserStore.themes.contains(raw) ? raw : "auto"
        userStore.theme = themeRaw
        #if os(macOS)
        systemColorScheme = MuzikoWebTheme.currentSystemColorScheme
        #endif
        activeTheme.applySystemAppearance()
    }

    public func setForceProxy(_ on: Bool) {
        guard player.forceProxy != on else { return }
        player.forceProxy = on
        showToast(on ? tr("已开启服务端代理（所有音频经服务端转发）", "Server proxy enabled") : tr("已关闭服务端代理（恢复直连）", "Server proxy disabled"))
    }

    func runTabTask(_ tab: String, _ work: @escaping @MainActor () async -> Void) async {
        tabTasks[tab]?.cancel()
        let task = Task { @MainActor in await work() }
        tabTasks[tab] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if tabTasks[tab] == task { tabTasks[tab] = nil }
    }

    public func cancelTabLoading(_ tab: String) {
        tabTasks[tab]?.cancel()
        tabTasks[tab] = nil
        loadingTabGen[tab] = nil
        switch tab {
        case "online": onlineQuerySeq += 1; onlineLoading = false; boardLoadingMore = false; searchLoadingMore = false
        case "podcast": podcastListSeq += 1; podcastQuerySeq += 1; podcastLoading = false
        case "radio": radioQuerySeq += 1; radioLoading = false
        default: break
        }
    }

    public var hasPodcastCollections: Bool { !podcastSubs.isEmpty || !podcastFavEpisodes.isEmpty }
    public var podcastCollectionCount: Int { podcastSubs.count + podcastFavEpisodes.count }

    public var activeBoard: BoardInfo? { boards.first(where: { $0.id == activeBoardID }) }
    public var isPlaylistBoardActive: Bool { activeBoard?.isPlaylists == true }

    public func isVipLoggedIn(_ src: String) -> Bool {
        vips.first(where: { $0.platform == src })?.isUsable == true
    }

    public var loggedInUserPlaylistSources: [String] {
        if features.readOnly { return [] }
        return features.onlineSources.filter { (features.sourceMeta(for: $0)?.hasUserPlaylists == true) && isVipLoggedIn($0) }
    }

    public var exportablePlaylistSources: [String] {
        if features.readOnly { return [] }
        return features.onlineSources.filter { (features.sourceMeta(for: $0)?.canExportPlaylist == true) && isVipLoggedIn($0) }
    }

    public func setMineTab(_ value: String) {
        let valid = ["hist", "fav", "localpls", "podcast", "radio"].contains(value) || value.hasPrefix("cloud:")
        mineTab = valid ? value : "hist"
        userStore.mineTab = mineTab
    }

    public func resolvedMineTab() -> String {
        let cloudSrcs = loggedInUserPlaylistSources
        let has: (String) -> Bool = { id in
            if id.hasPrefix("cloud:") {
                let src = String(id.dropFirst(6))
                return self.features.online && cloudSrcs.contains(src)
            }
            switch id {
            case "hist": return !self.history.isEmpty
            case "fav": return !self.favorites.isEmpty
            case "localpls": return true
            case "podcast": return self.features.podcast && self.hasPodcastCollections
            case "radio": return self.features.radio && !self.radioSubs.isEmpty
            default: return false
            }
        }
        let order = ["hist", "fav", "localpls"] + cloudSrcs.map { "cloud:\($0)" } + ["podcast", "radio"]
        return has(mineTab) ? mineTab : (order.first(where: has) ?? "hist")
    }

    public func resolvedMineMode(preserving current: MineTabMode? = nil) -> MineTabMode {
        MineTabMode(mineTabKey: resolvedMineTab())
    }

    public func sortLabel(for mode: String) -> String {
        switch mode {
        case "title": return tr("标题升序", "Title ↑")
        case "title_desc": return tr("标题降序", "Title ↓")
        case "artist": return tr("歌手升序", "Artist ↑")
        case "artist_desc": return tr("歌手降序", "Artist ↓")
        default: return tr("默认排序", "Default")
        }
    }

    public var sortModeLabel: String { sortLabel(for: sortMode) }

    private static let zhLocale = Locale(identifier: "zh_CN")

    public func cycleSortMode() {
        let modes = UserStore.sortModes
        let next = modes[((modes.firstIndex(of: sortMode) ?? -1) + 1) % modes.count]
        sortMode = next
        userStore.sort = next
        activePlaylistQueueKey = ""
        applyLocalSort()
    }

    public func sorted<T>(_ items: [T], mode: String? = nil, title: (T) -> String, artist: (T) -> String = { _ in "" }) -> [T] {
        let m = mode ?? sortMode
        guard !m.isEmpty, UserStore.sortModes.contains(m), items.count > 1 else { return items }
        let want: ComparisonResult = m.hasSuffix("_desc") ? .orderedDescending : .orderedAscending
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .numeric]
        return items.sorted {
            let t0 = title($0), t1 = title($1)
            if m.hasPrefix("artist") {
                let a0 = artist($0).trimmingCharacters(in: .whitespacesAndNewlines)
                let a1 = artist($1).trimmingCharacters(in: .whitespacesAndNewlines)
                let c = (a0.isEmpty ? t0 : a0).compare(a1.isEmpty ? t1 : a1, options: opts, locale: Self.zhLocale)
                if c != .orderedSame { return c == want }
            }
            return t0.compare(t1, options: opts, locale: Self.zhLocale) == want
        }
    }

    public func sorted(_ tracks: [TrackItem], mode: String? = nil) -> [TrackItem] {
        sorted(tracks, mode: mode, title: \.title, artist: \.artist)
    }

    func sortLocalItems(_ items: [TrackItem], mode: String? = nil) -> [TrackItem] {
        let m = mode ?? sortMode
        guard !m.isEmpty, items.count > 1 else { return items }
        let dirs = items.filter { $0.kind == "playlist" }
        let tracks = items.filter { $0.kind != "playlist" }
        let dirMode = m.hasSuffix("_desc") ? "title_desc" : "title"
        return sorted(dirs, mode: dirMode) + sorted(tracks, mode: m)
    }

    private func applyLocalSort() {
        let next = sortLocalItems(rawLocalTracks)
        if localTracks != next { localTracks = next }
    }

    @discardableResult
    public func sortQueue(mode: String) -> Bool {
        guard player.queue.count > 1 else { return false }
        let indexed = sorted(Array(player.queue.enumerated()), mode: mode, title: { $0.element.title }, artist: { $0.element.artist })
        player.reorderQueue(indexed.map(\.element), currentIndex: indexed.firstIndex { $0.offset == player.currentIndex })
        queueSortMode = mode
        activePlaylistQueueKey = ""
        activeQueueTitle = ""
        return true
    }

    @discardableResult
    public func cycleQueueSort() -> Bool {
        let modes = UserStore.sortModes.filter { !$0.isEmpty }
        let next = modes[((modes.firstIndex(of: queueSortMode) ?? -1) + 1) % modes.count]
        return sortQueue(mode: next)
    }

    public func mineTracks(for mode: MineTabMode) -> [TrackItem] {
        switch mode {
        case .favorites: return sorted(favorites)
        case .localPlaylists, .cloudPlaylists, .podcast: return []
        case .radio: return sorted(radioSubs)
        case .history: return sorted(history)
        }
    }

    public func mineSegmentTitle(for mode: MineTabMode) -> String {
        switch mode {
        case .history: return tr("最近播放", "Recent")
        case .favorites: return favorites.isEmpty ? tr("音乐收藏", "Music") : tr("音乐收藏 (\(favorites.count))", "Music (\(favorites.count))")
        case .localPlaylists: return playlists.isEmpty ? tr("自建歌单", "Playlists") : tr("自建歌单 (\(playlists.count))", "Playlists (\(playlists.count))")
        case .cloudPlaylists(let src):
            let pn = features.sourceMeta(for: src)?.playlistName ?? ""
            let base = pn.isEmpty ? features.sourceShortName(src) : pn
            let c = cloudPlaylists[src]?.count ?? 0
            return c > 0 ? "\(base) (\(c))" : base
        case .podcast: return tr("播客收藏 (\(podcastCollectionCount))", "Podcast (\(podcastCollectionCount))")
        case .radio: return tr("电台收藏 (\(radioSubs.count))", "Radio (\(radioSubs.count))")
        }
    }

    public func playMineTrack(mode: MineTabMode, index: Int, tracks customTracks: [TrackItem]? = nil) {
        let tracks = customTracks ?? mineTracks(for: mode)
        guard tracks.indices.contains(index) else { return }
        let item = tracks[index]
        if mode == .radio || item.kind == "radio" {
            playTracks([item], startIndex: 0)
        } else if mode == .history {
            if item.kind == "podcast" {
                playTracks([item], startIndex: 0)
            } else {
                let music = tracks.filter { $0.kind != "radio" && $0.kind != "podcast" }
                playTracks(music, startIndex: music.firstIndex(of: item) ?? 0)
            }
        } else {
            playTracks(tracks, startIndex: index)
        }
    }

    private func prependHistory(_ query: String, to list: [String]) -> [String]? {
        let q = query
        guard !q.isEmpty else { return nil }
        return Array(([q] + list.filter { $0 != q }).prefix(UserStore.maxSearchHistory))
    }

    public func recordSearchHistory(_ query: String) {
        if let list = prependHistory(query, to: searchHistory) { searchHistory = list; userStore.searchHistory = list }
    }
    public func clearSearchHistory() { searchHistory = []; userStore.searchHistory = [] }

    public func recordPodcastHistory(_ query: String) {
        if let list = prependHistory(query, to: podcastHistory) { podcastHistory = list; userStore.podcastHistory = list }
    }
    public func clearPodcastHistory() { podcastHistory = []; userStore.podcastHistory = [] }

    public func recordRadioHistory(_ query: String) {
        if let list = prependHistory(query, to: radioHistory) { radioHistory = list; userStore.radioHistory = list }
    }
    public func clearRadioHistory() { radioHistory = []; userStore.radioHistory = [] }

    public func isPodcastSubscribed(_ feed: PodcastFeed) -> Bool {
        userStore.isPodcastSubscribed(feed.url)
    }

    @discardableResult
    public func togglePodcastSub(_ feed: PodcastFeed) -> Bool {
        let added = userStore.togglePodcastSub(feed)
        podcastSubs = userStore.podcastSubs
        showToast(added ? tr("已订阅：\(feed.name)", "Followed: \(feed.name)") : tr("已取消订阅：\(feed.name)", "Unfollowed: \(feed.name)"))
        return added
    }

    public func isRadioSubscribed(_ track: TrackItem) -> Bool {
        userStore.isRadioSubscribed(track)
    }

    @discardableResult
    public func toggleRadioSub(_ track: TrackItem) -> Bool {
        let added = userStore.toggleRadioSub(track)
        radioSubs = userStore.radioSubs
        showToast(added ? tr("已收藏电台：\(track.title)", "Saved radio: \(track.title)") : tr("已取消收藏：\(track.title)", "Removed: \(track.title)"))
        return added
    }

    public func bootstrapIfNeeded() async {
        await startEmbeddedCoreAndConnect(musicDir: config.localMusicDir)
    }

    public func startEmbeddedCoreAndConnect(musicDir: String = "", initialTab: String? = nil) async {
        connectionStatus = .connecting
        embeddedCoreError = nil
        let targetDir = musicDir
        let result = await Task.detached(priority: .userInitiated) {
            EmbeddedCoreManager.shared.open(musicDir: targetDir)
        }.value

        switch result {
        case .success:
            embeddedCoreURL = tr("进程内直调", "In-process Core")
            var next = config
            next.localMusicDir = EmbeddedCoreManager.shared.currentMusicDir
            userStore.musicDir = next.localMusicDir
            config = next
            autoCheckUpdate = userStore.autoCheckUpdate
            ignoredUpdateVersion = userStore.ignoredUpdateVersion
            recomputeAvailableUpdate()
            await refreshAll(initialTab: initialTab)
            scheduleSilentUpdateCheckIfNeeded()
        case .failure(let err):
            isLoading = false
            embeddedCoreError = err.localizedDescription
            connectionStatus = .unreachable(tr("服务启动失败：\(err.localizedDescription)", "Core start failed: \(err.localizedDescription)"))
            showToast(tr("音乐服务启动失败：\(err.localizedDescription)", "Core start failed: \(err.localizedDescription)"), isError: true)
        }
    }

    public func updateLocalMusicDir(_ dir: String) async {
        let trimmed = dir
        guard !trimmed.isEmpty else { return }
        rawLocalTracks = []
        localTracks = []
        localTotal = 0
        localRawOffset = 0
        localServerDirs = []
        selectedLocalDir = ""
        localQuery = ""
        localError = nil
        await startEmbeddedCoreAndConnect(musicDir: trimmed, initialTab: "library")
        showToast(tr("已切换曲库目录并开始扫描", "Library folder updated, scanning…"))
    }

    private func bindPlayerCallbacks() {
        player.onToast = { [weak self] message, isError in
            self?.showToast(message, isError: isError)
        }
        player.onTrackStarted = { [weak self] track, sessionID in
            guard let self else { return }
            self.trackStartedTask?.cancel()
            self.trackStartedTask = Task { @MainActor [weak self] in
                guard let self else { return }
                self.history.removeAll { $0.key == track.key }
                self.history.insert(track, at: 0)
                if self.history.count > 200 { self.history = Array(self.history.prefix(200)) }
                if !track.pic.isEmpty { self.backfillListPic(key: track.key, pic: track.pic) }
                let needLyrics = track.supportsLyrics
                let needPic = track.pic.isEmpty && track.kind != "radio"
                async let histTask: Void = { _ = try? await self.client.recordHistory(track) }()
                async let lyricTask: [LrcLine]? = needLyrics ? (try? await self.client.fetchLyricLines(for: track)) : nil
                async let picTask: String? = needPic ? (try? await self.client.fetchPic(for: track)) : nil
                let (_, lines, fetchedPic) = await (histTask, lyricTask, picTask)
                guard !Task.isCancelled, self.player.playSessionID == sessionID else { return }
                if let lines, !lines.isEmpty {
                    self.player.setLyrics(lines)
                }
                if let pic = fetchedPic, !pic.isEmpty {
                    self.player.updateCurrentTrackPic(pic, sessionID: sessionID)
                    self.backfillListPic(key: track.key, pic: pic)
                    var updated = track; updated.pic = pic
                    try? await self.client.recordHistory(updated)
                }
            }
        }
        player.onProgressTick = { [weak self] track, pos, dur in
            guard let self else { return }
            guard track.kind == "podcast" || dur >= 600 else { return }
            let finished = dur > 0 && (pos / dur >= 0.97 || dur - pos <= 3)
            if finished {
                self.progressMap.removeValue(forKey: track.key)
            } else {
                self.progressMap[track.key] = pos
            }
            Task {
                try? await self.client.saveProgress(key: track.key, position: pos, duration: dur)
            }
        }
    }

    private func backfillListPic(key: String, pic: String) {
        if key.hasPrefix("library:") {
            if let i = rawLocalTracks.firstIndex(where: { $0.key == key && $0.pic.isEmpty }) { rawLocalTracks[i].pic = pic }
            if let i = localTracks.firstIndex(where: { $0.key == key && $0.pic.isEmpty }) { localTracks[i].pic = pic }
        } else {
            if let i = boardTracks.firstIndex(where: { $0.key == key && $0.pic.isEmpty }) { boardTracks[i].pic = pic }
            if let i = searchTracks.firstIndex(where: { $0.key == key && $0.pic.isEmpty }) { searchTracks[i].pic = pic }
        }
        if let i = history.firstIndex(where: { $0.key == key && $0.pic.isEmpty }) { history[i].pic = pic }
    }



    public func openNowPlaying() {
        openNowPlayingTick += 1
    }

    public func openNowPlayingQueue() {
        openNowPlayingQueueTick += 1
    }

    public func showToast(_ msg: String, isError: Bool = false, persist: Bool = false) {
        guard !msg.isEmpty else { return }
        toastTask?.cancel()
        toastTask = nil
        toastIsError = isError
        toastPersist = persist
        toastMessage = msg
        if persist { return }
        let sec: UInt64 = (isError || msg.count >= 20) ? 3_500_000_000 : 2_000_000_000
        toastTask = Task {
            try? await Task.sleep(nanoseconds: sec)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    public func isVIPPlayable(for track: TrackItem) -> Bool {
        if !track.source.isEmpty && !track.vipTag.isEmpty,
           let st = vips.first(where: { $0.platform == track.source }) {
            return st.isUsable && (track.vipPlayable || track.vipTag.caseInsensitiveCompare("VIP") == .orderedSame)
        }
        return track.vipPlayable
    }

    public var localDirs: [String] {
        if !localServerDirs.isEmpty { return localServerDirs }
        return Array(Set(localTracks.map(\.dir).filter { !$0.isEmpty })).sorted()
    }


    public var radioCategories: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for r in radios {
            let c = r.displayCategory
            if seen.insert(c).inserted { out.append(c) }
        }
        return out
    }

    public var filteredBoards: [BoardInfo] {
        if selectedOnlineSource.isEmpty { return boards }
        return boards.filter { $0.source == selectedOnlineSource }
    }

    public static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    // MARK: - 应用更新检查

    private static let updateCheckCooldown: TimeInterval = 24 * 60 * 60

    private static var updatePlatform: String {
        #if os(macOS)
        return "macos"
        #else
        return "ios"
        #endif
    }

    private static var updateArch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "amd64"
        #else
        return "arm64"
        #endif
    }

    private static var updatePackageType: String {
        #if os(macOS)
        return "dmg"
        #else
        return ""
        #endif
    }

    public static var appClientVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    public static func normalizedVersion(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            return String(s.dropFirst())
        }
        return s
    }

    public static func formattedVersion(_ raw: String) -> String {
        let norm = normalizedVersion(raw)
        return norm.isEmpty ? "" : "v\(norm)"
    }

    public func recomputeAvailableUpdate() {
        guard let res = updateResult, res.hasUpdate, !res.latestVersion.isEmpty else {
            hasAvailableUpdate = false
            return
        }
        let latest = Self.normalizedVersion(res.latestVersion)
        let ignored = Self.normalizedVersion(ignoredUpdateVersion)
        hasAvailableUpdate = ignored.isEmpty || latest.caseInsensitiveCompare(ignored) != .orderedSame
    }

    public func setAutoCheckUpdate(_ enabled: Bool) {
        guard autoCheckUpdate != enabled else { return }
        autoCheckUpdate = enabled
        userStore.autoCheckUpdate = enabled
        if !enabled {
            silentUpdateTask?.cancel()
            silentUpdateTask = nil
        }
    }

    public func ignoreUpdateVersion(_ version: String) {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ignoredUpdateVersion = trimmed
        userStore.ignoredUpdateVersion = trimmed
        recomputeAvailableUpdate()
        showToast(tr("已忽略此版本更新提醒", "Ignored this version"))
    }

    public func scheduleSilentUpdateCheckIfNeeded() {
        guard !silentUpdateScheduled else { return }
        silentUpdateScheduled = true
        silentUpdateTask?.cancel()
        silentUpdateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.autoCheckUpdate, self.isConnected else { return }
            let now = Date().timeIntervalSince1970
            let last = DeviceConfig.shared.lastUpdateCheckAt
            guard last <= 0 || (now - last) >= Self.updateCheckCooldown else { return }
            guard !self.isCheckingUpdate else { return }
            do {
                let res = try await self.client.checkUpdate(
                    platform: Self.updatePlatform,
                    arch: Self.updateArch,
                    packageType: Self.updatePackageType,
                    clientVersion: Self.appClientVersion,
                    force: false
                )
                guard !Task.isCancelled else { return }
                DeviceConfig.shared.lastUpdateCheckAt = Date().timeIntervalSince1970
                self.updateResult = res
                self.recomputeAvailableUpdate()
            } catch {
                // 静默检查失败不打扰用户
            }
        }
    }

    public func checkForUpdatesManually() async -> UpdateCheckResult? {
        guard !isCheckingUpdate else { return nil }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        do {
            let res = try await client.checkUpdate(
                platform: Self.updatePlatform,
                arch: Self.updateArch,
                packageType: Self.updatePackageType,
                clientVersion: Self.appClientVersion,
                force: true
            )
            DeviceConfig.shared.lastUpdateCheckAt = Date().timeIntervalSince1970
            updateResult = res
            recomputeAvailableUpdate()
            if !res.hasUpdate {
                showToast(tr("当前已是最新版本", "You're up to date"))
            }
            return res
        } catch {
            let detail = error.localizedDescription
            showToast(
                detail.isEmpty
                    ? tr("检查更新失败", "Update check failed")
                    : tr("检查更新失败：\(detail)", "Update check failed: \(detail)"),
                isError: true
            )
            return nil
        }
    }
}

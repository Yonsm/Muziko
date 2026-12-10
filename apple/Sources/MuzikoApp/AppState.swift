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
        case .localPlaylists: return tr("暂无自建歌单，点击右上角菜单「新建歌单」即可创建", "No playlists yet — create one from the top-right menu")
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
    @Published public var openNowPlayingQueueTick: Int = 0

    private var rawLocalTracks: [TrackItem] = []
    @Published public var localTracks: [TrackItem] = []
    @Published public var localTotal: Int = 0
    @Published public var localServerDirs: [String] = []
    @Published public var localDirCounts: [String: Int] = [:]
    @Published public var localDirsLoaded: Bool = false
    @Published public var lastHasLocalDirs: Bool = DeviceConfig.shared.hasLocalDirs
    @Published public var libraryPushing: Bool = false

    private func noteLocalDirsLoaded(scanning: Bool) {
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
    @Published public var activePlaylistQueueKey: String = ""
    public var activeLocalPlaylistID: String = ""
    public var activeQueueTitle: String = ""
    @Published public var onlineLoading: Bool = false
    @Published public var onlineError: String? = nil
    @Published public var searchTracks: [TrackItem] = []
    @Published public var searchHistory: [String] = []
    @Published public var onlineSearchMode: Bool = false
    public var lastOnlineQuery: String = ""
    @Published public var selectedOnlineSource: String = ""
    @Published public var lastTab: String = ""
    @Published public var sortMode: String = ""
    @Published public var queueSortMode: String = ""
    @Published public var themeRaw: String = "auto"
    @Published public private(set) var systemColorScheme: ColorScheme = MuzikoWebTheme.currentSystemColorScheme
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
    @Published public var activeRadioBoard: String = "hot"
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
    @Published public var pendingBatchDownloadTracks: [TrackItem] = []
    @Published public var pendingBatchDownloadDir: String = ""
    @Published public var pendingBatchDownloadSkipped: Int = 0
    private var downloadDirs: [String: String] = [:]
    @Published public var showBatchDownloadConfirm: Bool = false

    private var downloadQueue: [TrackItem] = []
    private var activeDownloadKey: String? = nil
    private var downloadDone: Int = 0
    private var downloadTotal: Int = 0
    private var checkingDownload: Bool = false
    private var downloadSeq: Int = 0
    private var downloadTask: Task<Void, Never>? = nil

    public let localPageSize: Int = 200
    private var boardRawOffset: Int = 0
    private var localRawOffset: Int = 0
    public var localRemaining: Int { max(0, localTotal - localRawOffset) }
    public let player: PlaybackManager
    private let client: MuzikoClient
    private let userStore: UserStore
    private var toastTask: Task<Void, Never>?
    private var slowConnectTask: Task<Void, Never>?
    private var slowConnectDepth: Int = 0
    private var refreshSeq: Int = 0
    private var localRefreshTask: Task<Void, Never>?
    private var localScanSince: Date?
    private var localScanHideTask: Task<Void, Never>?
    private var trackStartedTask: Task<Void, Never>?
    private var loadedTabs: Set<String> = []
    private var loadingTabGen: [String: Int] = [:]
    private var nextLoadGen: Int = 0
    private var localQuerySeq: Int = 0
    private var onlineQuerySeq: Int = 0
    private var podcastQuerySeq: Int = 0
    private var podcastListSeq: Int = 0
    private var radioQuerySeq: Int = 0
    private var tabTasks: [String: Task<Void, Never>] = [:]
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

    private func runTabTask(_ tab: String, _ work: @escaping @MainActor () async -> Void) async {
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
        case "online": onlineQuerySeq += 1; onlineLoading = false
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

    private func sortLocalItems(_ items: [TrackItem], mode: String? = nil) -> [TrackItem] {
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
            await refreshAll(initialTab: initialTab)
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
        showToast(tr("已切换曲库目录并开始扫描", "Library folder updated, scanning..."))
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
        let preferred = MuzikoL10n.isZh
            ? ["音乐", "国际", "交通", "新闻", "文艺", "综合"]
            : ["Music", "Global", "Traffic", "News", "Arts", "General"]
        let present = Set(radios.map(\.displayCategory))
        var out = preferred.filter { present.contains($0) }
        for c in present.sorted() where !out.contains(c) {
            out.append(c)
        }
        return out
    }

    public var filteredBoards: [BoardInfo] {
        if selectedOnlineSource.isEmpty { return boards }
        return boards.filter { $0.source == selectedOnlineSource }
    }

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
        boards = []; activeBoardID = ""; boardTracks = []; boardRawOffset = 0; boardHasMore = false; boardLoadingMore = false; boardQuery = ""; cloudPlaylists = [:]; cloudPlLoading = []; activePlaylistQueueKey = ""; activeLocalPlaylistID = ""; searchTracks = []; onlineSearchMode = false; onlineError = nil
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

    private func applySourcesReload(_ feat: ServerFeatures) async -> String {
        let prev = features
        self.features = feat
        DeviceConfig.shared.cachedFeatures = feat
        resetRemoteTabCaches()
        loadedTabs.remove("online"); loadedTabs.remove("podcast"); loadedTabs.remove("radio")
        normalizeActiveSources(for: feat)
        var targetTab = ""
        for tab in feat.sources {
            let added = tab == "online" ? feat.onlineSources.first { !prev.onlineSources.contains($0) }
                : tab == "podcast" ? feat.podcastSources.first { !prev.podcastSources.contains($0) }
                : tab == "radio" ? feat.radioSources.first { !prev.radioSources.contains($0) } : nil
            guard let id = added else { continue }
            if tab == "online" { setOnlineSource(id) }
            else if tab == "podcast" { podcastSource = id; userStore.podcastSource = id }
            else { radioSource = id; userStore.radioSource = id }
            targetTab = tab
            break
        }
        if let fetchedVips = try? await client.fetchVips() {
            vips = fetchedVips
        }
        showToast(tr("音源配置已更新", "Sources updated"))
        return targetTab
    }

    public func manageSources(off: String? = nil, raw: String = "") async throws -> MuzikoClient.SourcesResult {
        let res = try await client.manageSources(off: off, raw: raw)
        if let h = res.health {
            Task { let t = await applySourcesReload(h); let r = t.isEmpty ? (isTabEnabled("online", in: h) ? "online" : "") : t; if !r.isEmpty { await ensureTabLoaded(r, force: true) } }
        }
        return res
    }

    private func isTabEnabled(_ tab: String, in feat: ServerFeatures) -> Bool {
        switch tab {
        case "online": return feat.online && !feat.onlineSources.isEmpty
        case "library": return true
        case "podcast": return feat.podcast
        case "radio": return feat.radio
        case "mine": return true
        default: return false
        }
    }

    private func firstVisibleTab(from feat: ServerFeatures) -> String {
        "library"
    }

    private func applyOnlineBoards(_ res: BoardsResult) async {
        boards = res.boards
        if let targetBoard = filteredBoards.first(where: { $0.id == activeBoardID }) ?? filteredBoards.first {
            if !res.firstBoardID.isEmpty && res.firstBoardID == targetBoard.id {
                activeBoardID = targetBoard.id
                onlineSearchMode = false
                boardTracks = res.tracks
                boardRawOffset = res.tracks.count
                boardHasMore = res.hasMore && boardRawOffset < 500
                onlineError = nil
            } else if boardTracks.isEmpty || activeBoardID != targetBoard.id {
                await loadBoard(targetBoard.id)
            }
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
                self.localError = tr("重扫失败：\(error.localizedDescription)", "Rescan failed: \(error.localizedDescription)")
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
            showToast(tr("删除失败：\(error.localizedDescription)", "Delete failed: \(error.localizedDescription)"), isError: true)
        }
    }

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
            let detail = try await client.fetchOnlinePlaylistDetail(source: pl.source, id: pl.rid, limit: 100, offset: 0)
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
            let detail = try await client.fetchOnlinePlaylistDetail(source: pl.source, id: pl.rid, limit: 100, offset: 0)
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
            let detail = try await client.fetchOnlinePlaylistDetail(input: input, limit: 100, offset: 0)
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
        onlineError = nil
        onlineLoading = true
        await runTabTask("online") { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.searchOnlineDetailed(query: q, source: self.selectedOnlineSource, limit: 25)
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                if self.searchTracks != res.tracks { self.searchTracks = res.tracks }
                if !res.incompleteSources.isEmpty {
                    let names = res.incompleteSources.map { self.features.sourceShortName($0) }.joined(separator: "、")
                    self.showToast(tr("部分音源响应较慢，已展示其余结果（超时：\(names)）", "Some sources timed out (\(names)); showing remaining results"))
                }
            } catch {
                guard seq == self.onlineQuerySeq, !Task.isCancelled else { return }
                self.onlineLoading = false
                self.onlineError = error.localizedDescription
                if !self.searchTracks.isEmpty { self.showToast(tr("在线搜索失败：\(error.localizedDescription)", "Search failed: \(error.localizedDescription)"), isError: true) }
            }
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

    private func syncStoreFavorites() {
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
            showToast(tr("收藏操作失败：\(error.localizedDescription)", "Favorite failed: \(error.localizedDescription)"), isError: true)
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
            showToast(tr("创建歌单失败：\(error.localizedDescription)", "Create playlist failed: \(error.localizedDescription)"), isError: true)
            return nil
        }
    }

    public func deletePlaylist(_ playlist: PlaylistInfo) async {
        do {
            try await client.deletePlaylist(id: playlist.id)
            playlists.removeAll { $0.id == playlist.id }
            showToast(tr("已删除歌单：\(playlist.name)", "Deleted playlist: \(playlist.name)"))
        } catch {
            showToast(tr("删除歌单失败：\(error.localizedDescription)", "Delete playlist failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func addToPlaylist(playlistID: String, track: TrackItem) async {
        do {
            try await client.addToPlaylist(playlistID: playlistID, track: track)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已加入歌单", "Added to playlist"))
        } catch {
            showToast(tr("加入歌单失败：\(error.localizedDescription)", "Add to playlist failed: \(error.localizedDescription)"), isError: true)
        }
    }

    public func removeFromPlaylist(playlistID: String, trackKey: String) async {
        do {
            try await client.removeFromPlaylist(playlistID: playlistID, trackKey: trackKey)
            playlists = (try? await client.fetchPlaylists()) ?? playlists
            showToast(tr("已从歌单移除", "Removed from playlist"))
        } catch {
            showToast(tr("移除失败：\(error.localizedDescription)", "Remove failed: \(error.localizedDescription)"), isError: true)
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
            showToast(tr("重命名失败：\(error.localizedDescription)", "Rename failed: \(error.localizedDescription)"), isError: true)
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
        player.reloadPersistedState()
    }

    public func transferExport(kind: String) async throws -> MuzikoClient.TransferExportResult {
        try await client.transferExport(kind: kind)
    }

    public func transferImport(kind: String, text: String) async throws {
        let res = try await client.transferImport(kind: kind, text: text)
        await applyTransferImported(kind: res.kind, health: res.health, vips: res.vips)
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
                let r = t.isEmpty ? (isTabEnabled("online", in: h) ? "online" : "") : t
                if !r.isEmpty { await ensureTabLoaded(r, force: true) }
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
            showToast(tr("清空失败：\(error.localizedDescription)", "Clear failed: \(error.localizedDescription)"), isError: true)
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
            showToast(tr("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), isError: true)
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
            showToast(tr("退出失败：\(error.localizedDescription)", "Sign out failed: \(error.localizedDescription)"), isError: true)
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

    public static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }
}

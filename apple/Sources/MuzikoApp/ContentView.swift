import SwiftUI
import MuzikoCore
#if os(iOS)
import UIKit
#endif


public enum MuzikoTab: String, Identifiable, Hashable, CaseIterable {
    case online
    case library
    case podcast
    case radio
    case mine

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .library: return tr("曲库", "Library")
        case .online: return tr("发现", "Discover")
        case .podcast: return tr("播客", "Podcast")
        case .radio: return tr("电台", "Radio")
        case .mine: return tr("我的", "Mine")
        }
    }

    public var sfSymbol: String {
        switch self {
        case .library: return "music.note"
        case .online: return "globe"
        case .podcast: return "mic"
        case .radio: return "dot.radiowaves.left.and.right"
        case .mine: return "heart"
        }
    }
}

extension AppState {
    var activeTabs: [MuzikoTab] {
        var out: [MuzikoTab] = [.library]
        for src in features.sources {
            switch src {
            case "online":
                if features.online && !features.onlineSources.isEmpty && !out.contains(.online) { out.append(.online) }
            case "radio":
                if features.radio && !out.contains(.radio) { out.append(.radio) }
            case "podcast":
                if features.podcast && !out.contains(.podcast) { out.append(.podcast) }
            default: break
            }
        }
        out.append(.mine)
        return out
    }
}

/// Apple 全系原生自适应主界面：
/// - macOS / iPadOS / iOS：统一原生主界面壳（MainShellView，宽屏单条合一 Dock，窄屏上下双条 Dock）
/// - tvOS：原生 TabView + 遥控器焦点导航 + 悬浮迷你播放条
public struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var selectedTab: MuzikoTab
    @State private var showNowPlaying: Bool = false
    @State private var nowPlayingInitialPanel: Int = 0
    #if os(tvOS)
    @State private var showAboutSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    #endif

    private var pal: WebPalette { state.palette(for: colorScheme) }

    public init() {
        let savedRaw = UserStore.shared.tab
        _selectedTab = State(initialValue: MuzikoTab(rawValue: savedRaw) ?? .library)
    }

    private var activeTabs: [MuzikoTab] { state.activeTabs }

    public var body: some View {
        ZStack(alignment: .bottom) {
            mainShell

            #if os(tvOS)
            if state.isDownloading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(pal.accent).fixedSize()
                    Text(state.downloadStatusText).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(pal.text).lineLimit(1).frame(minWidth: MuzikoL10n.isZh ? 108 : 144, alignment: .leading)
                    MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .danger, size: .sm) { state.cancelDownloads() }.fixedSize()
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(pal.card)
                .overlay(alignment: .bottomLeading) {
                    Rectangle()
                        .fill(pal.accent)
                        .frame(height: 3)
                        .scaleEffect(x: max(0.06, min(1, state.downloadProgress)), y: 1, anchor: .leading)
                        .animation(.easeOut(duration: 0.22), value: state.downloadProgress)
                        .allowsHitTesting(false)
                }
                .clipShape(Capsule())
                .overlay(Capsule().stroke(pal.lineStrong, lineWidth: 1))
                .padding(.bottom, player.currentTrack != nil ? 156 : 86)
            }
            #endif
        }
        .overlay(alignment: .top) {
            MuzikoToastOverlay(pal: pal)
        }

        .tint(pal.accent)
        #if os(tvOS)
        .background(pal.bg.ignoresSafeArea())
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .animation(.easeInOut(duration: 0.2), value: state.isDownloading)
        #endif
        .onValueChange(of: state.features.sources) { _ in
            if !activeTabs.contains(selectedTab) {
                selectedTab = .library
            }
        }
        .alert(tr("确认下载", "Confirm Download"), isPresented: $state.showBatchDownloadConfirm) {
            Button(tr("继续下载", "Download")) {
                let pending = state.pendingBatchDownloadTracks
                let dir = state.pendingBatchDownloadDir
                state.pendingBatchDownloadTracks = []
                state.pendingBatchDownloadDir = ""
                state.pendingBatchDownloadSkipped = 0
                state.enqueueDownloads(pending, dir: dir, confirmed: true)
            }
            Button(tr("取消", "Cancel"), role: .cancel) {
                state.pendingBatchDownloadTracks = []
                state.pendingBatchDownloadDir = ""
                state.pendingBatchDownloadSkipped = 0
            }
        } message: {
            if state.pendingBatchDownloadSkipped > 0 {
                Text(tr("将下载 \(state.pendingBatchDownloadTracks.count) 首到曲库（已跳过 \(state.pendingBatchDownloadSkipped) 首已存在），继续？", "Download \(state.pendingBatchDownloadTracks.count) tracks (\(state.pendingBatchDownloadSkipped) already exist)?"))
            } else {
                Text(tr("将下载 \(state.pendingBatchDownloadTracks.count) 首到曲库，继续？", "Download \(state.pendingBatchDownloadTracks.count) tracks to library?"))
            }
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { showNowPlaying && horizontalSizeClass != .regular }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        .fullScreenCover(isPresented: Binding(get: { showNowPlaying && horizontalSizeClass == .regular }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        #elseif os(macOS)
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingSheetView(
                initialPanel: nowPlayingInitialPanel,
                onClose: { showNowPlaying = false },
                onPanelChange: { nowPlayingInitialPanel = $0 }
            )
            .environmentObject(state)
            .environmentObject(player)
            .environmentObject(player.timeState)
            .muzikoSheetFrame(idealWidth: 920, idealHeight: 680)
        }
        #elseif os(tvOS)
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        #endif
        #if os(tvOS)
        .sheet(isPresented: $showAboutSheet) {
            SettingsView(onClose: { showAboutSheet = false })
                .environmentObject(state)
                .environmentObject(player)
        }
        .sheet(isPresented: $showVIPSheet) {
            AppleVIPSheet(onClose: { showVIPSheet = false })
                .environmentObject(state)
                .environmentObject(player)
        }
        #endif
        .task {
            await state.bootstrapIfNeeded()
            if !activeTabs.contains(selectedTab), let first = activeTabs.first {
                selectedTab = first
            }
            await state.ensureTabLoaded(selectedTab.rawValue)
        }
        .onValueChange(of: state.openNowPlayingTick) { _ in
            nowPlayingInitialPanel = 0
            showNowPlaying = true
        }
        .onValueChange(of: state.openNowPlayingQueueTick) { _ in
            nowPlayingInitialPanel = 1
            showNowPlaying = true
        }
        .onValueChange(of: activeTabs) { tabs in
            if !tabs.contains(selectedTab), let first = tabs.first {
                selectedTab = first
            }
        }
        .onValueChange(of: selectedTab) { newTab in
            state.setLastTab(newTab.rawValue)
            Task { await state.ensureTabLoaded(newTab.rawValue) }
        }
    }

    @ViewBuilder
    private var mainShell: some View {
        #if os(macOS) || os(iOS)
        MainShellView(
            activeTabs: activeTabs,
            selectedTab: $selectedTab,
            showNowPlaying: $showNowPlaying,
            nowPlayingInitialPanel: $nowPlayingInitialPanel
        )
        #else
        TabView(selection: $selectedTab) {
            ForEach(activeTabs) { tab in
                NavigationStack {
                    iOSTabContent(tab)
                }
                .tabItem {
                    Label(tab.title, systemImage: tab.sfSymbol)
                }
                .tag(tab)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if state.isBootConnecting {
                MuzikoSweepBar(accent: pal.accent)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if player.currentTrack != nil {
                iOSMiniPlayerBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
        }
        .onPlayPauseCommand {
            player.togglePlayPause()
        }
        #endif
    }

    // MARK: - tvOS Tab Content & Floating Mini Player

    #if os(tvOS)
    @ViewBuilder
    private func iOSTabContent(_ tab: MuzikoTab) -> some View {
        switch tab {
        case .library:
            LocalLibraryView(onOpenAbout: { showAboutSheet = true })
        case .online:
            OnlineMusicView(
                onOpenAbout: { showAboutSheet = true },
                onOpenVIP: { showVIPSheet = true }
            )
        case .podcast:
            PodcastView(onOpenAbout: { showAboutSheet = true })
        case .radio:
            RadioView(onOpenAbout: { showAboutSheet = true })
        case .mine:
            MineAndSettingsView()
        }
    }

    private var iOSMiniPlayerBar: some View {
        let track = player.currentTrack
        let isFav = track.map { state.isFavorite($0) } ?? false
        return VStack(spacing: 0) {
            HStack(spacing: 11) {
                Button {
                    nowPlayingInitialPanel = 0
                    showNowPlaying = true
                } label: {
                    HStack(spacing: 11) {
                        MiniArtworkView(urlString: track?.pic, size: 42, symbol: track?.placeholderSymbol ?? "muziko.music")

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track?.title ?? tr("未在播放", "Not Playing"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(pal.text)
                                .lineLimit(1)
                            Text(track?.subtitle ?? tr("独乐乐 · 不如众乐乐", "One World · One Rhythm"))
                                .font(.caption)
                                .foregroundStyle(pal.text2)
                                .lineLimit(1)
                                .frame(height: 16, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let track, state.canFavorite(track) {
                    Button {
                        Task { await state.toggleFavorite(track) }
                    } label: {
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .font(.subheadline)
                            .foregroundStyle(isFav ? pal.accent : pal.text2)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    MuzikoSymbolView(player.isPlaying ? "pause.fill" : "play.fill", size: 18)
                        .foregroundStyle(pal.accentFg)
                        .frame(width: 36, height: 36)
                        .background(pal.accent, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    player.next(userInitiated: true)
                } label: {
                    MuzikoSymbolView("forward.end.fill", size: 18)
                        .foregroundStyle(pal.text2)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)

                Button {
                    nowPlayingInitialPanel = 1
                    showNowPlaying = true
                } label: {
                    MuzikoSymbolView("muziko.queue", size: 15, weight: .medium)
                        .foregroundStyle(pal.text2)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("播放队列", "Queue"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            MiniProgressBar(isLive: track?.isLive ?? false, pal: pal)
        }
        .background(pal.card.opacity(0.92), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(pal.line, lineWidth: 1)
        )
        .shadow(color: pal.dockShadow, radius: 14, y: 5)
    }
    #endif
}

#if os(tvOS)
// MARK: - tvOS Shared Artwork & Progress Helpers

private struct MiniProgressBar: View {
    @EnvironmentObject private var timeState: PlaybackTimeState
    let isLive: Bool
    let pal: WebPalette

    var body: some View {
        let progress = (timeState.duration > 0 && !isLive)
            ? min(1, max(0, timeState.currentTime / timeState.duration))
            : 0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(pal.line.opacity(0.6))
                Rectangle().fill(pal.accent).frame(width: geo.size.width * progress)
            }
        }
        .frame(height: 2.5)
    }
}

private struct MiniArtworkView: View {
    let urlString: String?
    let size: CGFloat
    var symbol: String = "muziko.music"

    var body: some View {
        ZStack {
            if let pic = urlString, let url = URL(string: pic), !pic.isEmpty {
                CoverImage(url: url) { phase in
                    if case .success(let img) = phase {
                        img.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.24), Color.indigo.opacity(0.2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            MuzikoSymbolView(symbol, size: 15, weight: .medium)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Online Music View (Web-aligned Discover Tab)

private struct OnlineMusicView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var query: String = ""

    var onOpenAbout: () -> Void = {}
    var onOpenVIP: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var activeTracks: [TrackItem] {
        state.onlineSearchMode ? state.searchTracks : state.boardTracks
    }

    private var activeBoardName: String {
        state.filteredBoards.first(where: { $0.id == state.activeBoardID })?.name ?? tr("精选推荐", "Featured")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 音源筛选胶囊（单源自动隐藏）
                if state.features.onlineSources.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            sourceChip(tr("全部音源", "All Sources"), value: "")
                            ForEach(state.features.onlineSources, id: \.self) { src in
                                sourceChip(TrackItem.providerName(src), value: src)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 最近搜索
                if !state.searchHistory.isEmpty && !state.onlineSearchMode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Text(tr("最近搜索", "Recent"))
                                .font(.caption2)
                                .foregroundStyle(pal.text3)
                            ForEach(state.searchHistory, id: \.self) { kw in
                                Button(kw) {
                                    query = kw
                                    Task { await state.searchOnline(query: kw) }
                                }
                                .font(.caption)
                                .foregroundStyle(pal.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                            Button(tr("清空", "Clear")) {
                                state.clearSearchHistory()
                            }
                            .font(.caption2)
                            .foregroundStyle(pal.text2)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 官方榜单胶囊横滑（对齐 Web 黑白/主题胶囊）
                if !state.filteredBoards.isEmpty && !state.onlineSearchMode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(state.filteredBoards) { board in
                                boardChip(board)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 曲目列表卡片区
                VStack(alignment: .leading, spacing: 10) {
                    Text(state.onlineSearchMode ? tr("搜索结果（\(activeTracks.count)）", "Results (\(activeTracks.count))") : activeBoardName)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(pal.text)
                        .lineLimit(1)
                        .padding(.horizontal, 16)

                    if let err = state.onlineError, activeTracks.isEmpty {
                        VStack(spacing: 12) {
                            EmptyStateView(
                                icon: "exclamationmark.triangle",
                                title: tr("加载失败", "Load Failed"),
                                subtitle: err,
                                pal: pal
                            )
                            Button(tr("重试", "Retry")) {
                                if state.onlineSearchMode && !query.isEmpty {
                                    Task { await state.searchOnline(query: query) }
                                } else if !state.activeBoardID.isEmpty {
                                    Task { await state.loadBoard(state.activeBoardID) }
                                } else if let first = state.filteredBoards.first {
                                    Task { await state.loadBoard(first.id) }
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(pal.accentFg)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(pal.accent, in: Capsule())
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 20)
                    } else if activeTracks.isEmpty {
                        EmptyStateView(
                            icon: (state.isLoading || state.onlineLoading) ? "hourglass" : "music.note.list",
                            title: (state.isLoading || state.onlineLoading) ? tr("正在加载曲目...", "Loading tracks...") : tr("暂无曲目", "No tracks"),
                            subtitle: tr("输入歌名或歌手回车搜索全网音源，或切换上方官方榜单", "Search by song or artist, or pick a chart above"),
                            pal: pal
                        )
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(activeTracks.enumerated()), id: \.element.id) { idx, item in
                                TrackRowView(track: item, index: idx) {
                                    state.playTracks(activeTracks, startIndex: idx)
                                }
                                .onAppear {
                                    if state.onlineHasMore && !state.onlineLoadingMore && idx >= activeTracks.count - 5 {
                                        Task { await state.loadMoreOnline() }
                                    }
                                }
                                if idx < activeTracks.count - 1 {
                                    Divider().overlay(pal.line.opacity(0.6)).padding(.leading, 64)
                                }
                            }
                        }
                        .background(pal.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                        .padding(.horizontal, 16)

                        if state.onlineHasMore {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await state.loadMoreOnline() }
                                } label: {
                                    if state.onlineLoadingMore {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(tr("加载更多", "Load more"))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(pal.text)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                                Spacer()
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(pal.bg.ignoresSafeArea())
        .searchable(text: $query, prompt: tr("歌曲、歌手或链接", "Song, artist, or link"))
        .onSubmit(of: .search) {
            Task { await state.searchOnline(query: query) }
        }
        .onValueChange(of: query) { newValue in
            if newValue.isEmpty {
                state.onlineSearchMode = false
            }
        }
        .navigationTitle(tr("发现", "Discover"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    state.playTracks(activeTracks, startIndex: 0)
                } label: {
                    Label(tr("播放", "Play"), systemImage: "play.fill")
                }
                .disabled(activeTracks.isEmpty)
                if !state.features.vipSourceMetas.isEmpty {
                    let hasVIP = state.vips.contains(where: \.isUsable)
                    Button {
                        onOpenVIP()
                    } label: {
                        Label(tr("平台账号", "Accounts"), systemImage: "person")
                            .foregroundStyle(hasVIP ? pal.accent : pal.text)
                    }
                    .tint(hasVIP ? pal.accent : nil)
                }
                Button {
                    onOpenAbout()
                } label: {
                    Label(tr("关于", "About"), systemImage: "paintpalette")
                }
            }
        }
    }

    private func boardChip(_ board: BoardInfo) -> some View {
        let active = (state.activeBoardID == board.id)
        return Button {
            Task { await state.loadBoard(board.id) }
        } label: {
            HStack(spacing: 5) {
                Text(board.name)
                    .font(.caption.weight(active ? .semibold : .medium))
                    .lineLimit(1)
                if state.selectedOnlineSource.isEmpty {
                    Text(TrackItem.providerName(board.source))
                        .font(.caption2)
                        .opacity(active ? 0.78 : 0.65)
                }
            }
            .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
            .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func sourceChip(_ title: String, value: String) -> some View {
        let active = (state.selectedOnlineSource == value)
        return Button(title) {
            state.setOnlineSource(value)
            if state.onlineSearchMode && !query.isEmpty {
                Task { await state.searchOnline(query: query) }
            } else {
                let candidates = state.filteredBoards
                if !candidates.contains(where: { $0.id == state.activeBoardID }), let first = candidates.first {
                    Task { await state.loadBoard(first.id) }
                }
            }
        }
        .font(.caption.weight(active ? .semibold : .medium))
        .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
        .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
        .buttonStyle(.plain)
    }
}

// MARK: - Local Library View (Web-aligned Local Tab)

private struct LocalLibraryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var query: String = ""

    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {

                if !state.localDirs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            let allTotal = state.localDirCounts[""] ?? (state.localTotal > 0 ? state.localTotal : state.localTracks.count)
                            dirChip(tr("全部 (\(allTotal))", "All (\(allTotal))"), value: "")
                            ForEach(state.localDirs, id: \.self) { dir in
                                let name = dir == "." ? MuzikoTab.library.title : dir
                                dirChip(state.localDirCounts[dir].map { "\(name) (\($0))" } ?? name, value: dir)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if let err = state.localError {
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            title: tr("本地曲库加载失败", "Failed to Load Library"),
                            subtitle: err,
                            pal: pal
                        )
                        Button(tr("重试加载", "Retry")) {
                            Task { await state.loadLocalPage(reset: true) }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(pal.accent, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if state.localTracks.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: state.localScanning ? "hourglass" : "music.note.list",
                            title: state.localScanning ? tr("正在扫描曲库...", "Scanning library...") : (state.features.isRemote ? tr("远程曲库暂无音频", "No tracks in remote library") : tr("暂无本地音频", "No local audio")),
                            subtitle: state.features.isRemote ? tr("当前已连接远程服务", "Connected to remote server") : tr("当前目录：\(state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir)", "Folder: \(state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir)"),
                            pal: pal
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { if state.localScanning { MuzikoSweepBar(accent: pal.accent).padding(.horizontal, 16) } }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.localTracks.enumerated()), id: \.element.id) { idx, item in
                            TrackRowView(track: item, index: idx, onPlay: {
                                state.playTracks(state.localTracks, startIndex: idx)
                            })
                            .onAppear {
                                if idx >= state.localTracks.count - 15 && state.localTracks.count < state.localTotal {
                                    Task { await state.loadLocalPage(reset: false) }
                                }
                            }
                            if idx < state.localTracks.count - 1 {
                                Divider().overlay(pal.line.opacity(0.6)).padding(.leading, 64)
                            }
                        }
                    }
                    .background(pal.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .top) { if state.localScanning { MuzikoSweepBar(accent: pal.accent) } }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    .padding(.horizontal, 16)

                    if state.localRemaining > 0 {
                        HStack {
                            Spacer()
                            Button {
                                Task { await state.loadLocalPage(reset: false) }
                            } label: {
                                if state.localLoadingMore {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(tr("加载更多（剩余 \(state.localRemaining) 首）", "Load more (\(state.localRemaining) left)"))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(pal.text)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(pal.card, in: Capsule())
                            .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(pal.bg.ignoresSafeArea())
        .searchable(text: $query, prompt: tr("歌曲、歌手或天书", "Song, artist, or Tianshu"))
        .onSubmit(of: .search) {
            Task { if await state.loadLocalPage(reset: true, query: query) != nil { query = "" } }
        }
        .onValueChange(of: query) { newValue in
            if newValue.isEmpty && !state.localQuery.isEmpty {
                Task { await state.loadLocalPage(reset: true, query: "") }
            }
        }
        .navigationTitle(tr("曲库", "Library"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    state.cycleSortMode()
                } label: { Label { Text(state.sortModeLabel) } icon: { MuzikoSymbolView("muziko.order", size: 16) } }
                Button {
                    onOpenAbout()
                } label: {
                    Label(tr("关于", "About"), systemImage: "paintpalette")
                }
            }
        }
    }

    private func dirChip(_ title: String, value: String) -> some View {
        let active = (state.selectedLocalDir == value)
        return Button(title) {
            Task { await state.loadLocalPage(reset: true, dir: value) }
        }
        .font(.caption.weight(active ? .semibold : .medium))
        .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
        .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
        .buttonStyle(.plain)
    }
}

// MARK: - Podcast View

private struct PodcastView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var discoverQuery: String = ""
    @State private var openedRSSFeed: PodcastFeed? = nil
    @State private var showOpenedRSSFeed: Bool = false

    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var podcastCountryBinding: Binding<String> {
        Binding(get: { state.podcastCountry }, set: { id in Task { await state.setPodcastCountry(id, autoLoadFirst: false) } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 精选 / 地区下拉合并到来源按钮（对齐 Web）
                let enabledPod = state.features.podcastSources
                let podRegionID = state.features.feedRegionID(kind: "podcast")
                if enabledPod.count > 1 || (!podRegionID.isEmpty && enabledPod.contains(podRegionID)) {
                    HStack(spacing: 8) {
                        ForEach(enabledPod, id: \.self) { src in
                            if !podRegionID.isEmpty && src == podRegionID {
                                let current = TrackItem.regionDisplayName(state.podcastCountry, isRadio: false)
                                let active = state.podcastSource == podRegionID
                                if active {
                                    if #available(iOS 16.0, macOS 14.0, tvOS 17.0, *) {
                                        Menu {
                                            Picker("", selection: podcastCountryBinding) {
                                                ForEach(state.podcastRegionOptions, id: \.id) { c in Text(c.name).tag(c.id) }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(current).font(.caption.weight(.semibold))
                                                Image(systemName: "chevron.down").font(.caption2)
                                            }
                                            .foregroundStyle(pal.chipActiveFg)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(pal.chipActiveBg, in: Capsule())
                                        }
                                    } else {
                                        Picker(current, selection: podcastCountryBinding) {
                                            ForEach(state.podcastRegionOptions, id: \.id) { c in Text(c.name).tag(c.id) }
                                        }
                                    }
                                } else {
                                    Button {
                                        Task { await state.loadPodcastSource(podRegionID, autoLoadFirst: false) }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(current).font(.caption.weight(.medium))
                                            Image(systemName: "chevron.down").font(.caption2)
                                        }
                                        .foregroundStyle(pal.text2)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(pal.card, in: Capsule())
                                        .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                sourcePill(state.features.podcastSourceLabel(src), active: state.podcastSource == src) {
                                    Task { await state.loadPodcastSource(src, autoLoadFirst: false) }
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                }

                if !state.podcastHistory.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(state.podcastHistory, id: \.self) { kw in
                                Button(kw) {
                                    discoverQuery = kw
                                    Task { await state.submitPodcastQuery(kw, autoLoadFirst: false) }
                                }
                                .font(.caption)
                                .foregroundStyle(pal.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                            Button(tr("清空", "Clear")) { state.clearPodcastHistory() }
                                .font(.caption2)
                                .foregroundStyle(pal.text2)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if state.features.feedIsRemote(kind: "podcast", id: state.podcastSource) && !state.podcastBoards.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(state.podcastBoards) { board in
                                sourcePill(board.name, active: state.activePodcastGenre == board.id) {
                                    Task { await state.loadPodcastBoard(genre: board.id, autoLoadFirst: false) }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if let err = state.podcastError, state.podcastFeeds.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(icon: "exclamationmark.triangle", title: tr("加载失败", "Load Failed"), subtitle: err, pal: pal)
                        Button(tr("重试", "Retry")) {
                            Task { await state.loadPodcastSource(state.podcastSource, autoLoadFirst: false) }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(pal.accent, in: Capsule()).buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if state.podcastFeeds.isEmpty {
                    EmptyStateView(
                        icon: state.podcastLoading ? "hourglass" : "mic",
                        title: state.podcastLoading ? tr("正在加载播客频道...", "Loading podcasts...") : tr("暂无播客频道", "No podcasts"),
                        subtitle: tr("在顶部搜索框输入关键词可在线发现新播客，或粘贴订阅地址", "Search by keyword or paste an RSS URL above"),
                        pal: pal
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.podcastFeeds.enumerated()), id: \.element.id) { idx, feed in
                            NavigationLink {
                                PodcastEpisodesDetailView(feed: feed)
                            } label: {
                                podcastFeedRow(feed)
                            }
                            .buttonStyle(.plain)
                            if idx < state.podcastFeeds.count - 1 {
                                Divider().overlay(pal.line.opacity(0.6)).padding(.leading, 68)
                            }
                        }
                    }
                    .background(pal.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
        }
        .background(pal.bg.ignoresSafeArea())
        .searchable(text: $discoverQuery, prompt: tr("播客或链接", "Podcast or link"))
        .onSubmit(of: .search) {
            let raw = discoverQuery
            guard !raw.isEmpty else { return }
            Task {
                let res = await state.submitPodcastQuery(raw, autoLoadFirst: false)
                if res.isURL { discoverQuery = "" }
                if res.openedFeed, let feed = state.selectedPodcastFeed {
                    openedRSSFeed = feed
                    showOpenedRSSFeed = true
                }
            }
        }
        .navigationDestination(isPresented: $showOpenedRSSFeed) {
            if let feed = openedRSSFeed {
                PodcastEpisodesDetailView(feed: feed)
            }
        }
        .navigationTitle(tr("播客", "Podcast"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    onOpenAbout()
                } label: {
                    Label(tr("关于", "About"), systemImage: "paintpalette")
                }
            }
        }
    }

    private func sourcePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(active ? .semibold : .medium))
            .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
            .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
            .buttonStyle(.plain)
    }

    private func podcastFeedRow(_ feed: PodcastFeed) -> some View {
        let subbed = state.isPodcastSubscribed(feed)
        return HStack(spacing: 12) {
            if !feed.pic.isEmpty {
                MiniArtworkView(urlString: feed.pic, size: 44, symbol: "mic")
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(pal.accentSoft)
                    Image(systemName: "mic")
                        .font(.subheadline)
                        .foregroundStyle(pal.accent)
                }
                .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(feed.name)
                    .font(.subheadline)
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                Text(feed.category.isEmpty ? tr("播客", "Podcast") : feed.category)
                    .font(.caption)
                    .foregroundStyle(pal.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if subbed {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(pal.accent)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(pal.text3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

struct PodcastEpisodesDetailView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    let feed: PodcastFeed
    @State private var unplayedOnly: Bool = false
    @State private var hasLoaded: Bool = false

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var isCurrentFeed: Bool { state.selectedPodcastFeed?.id == feed.id }

    private var rawEpisodes: [TrackItem] {
        isCurrentFeed ? state.podcastEpisodes : []
    }

    private var displayedEpisodes: [TrackItem] {
        guard unplayedOnly else { return rawEpisodes }
        return rawEpisodes.filter { !state.isEpisodeFinished($0) }
    }

    private var showUnplayedToggle: Bool {
        unplayedOnly || (rawEpisodes.contains(where: state.isEpisodeFinished) && rawEpisodes.contains(where: { !state.isEpisodeFinished($0) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let err = state.podcastError, isCurrentFeed, displayedEpisodes.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(icon: "exclamationmark.triangle", title: tr("加载失败", "Load Failed"), subtitle: err, pal: pal)
                        Button(tr("重试", "Retry")) {
                            Task { await state.loadPodcast(feed) }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(pal.accent, in: Capsule()).buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if displayedEpisodes.isEmpty {
                    let loading = state.podcastLoading || (!isCurrentFeed && !hasLoaded)
                    EmptyStateView(
                        icon: loading ? "hourglass" : "mic",
                        title: loading ? tr("正在加载单集...", "Loading episodes...") : (unplayedOnly ? tr("暂无未听单集", "No unheard episodes") : tr("暂无播客单集", "No episodes available")),
                        subtitle: loading ? feed.name : (unplayedOnly ? tr("关闭右上角未听筛选可查看全部单集", "Turn off the Unheard filter to view all episodes") : tr("该频道暂未返回可播放节目", "This channel has no playable episodes yet")),
                        pal: pal
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayedEpisodes.enumerated()), id: \.element.id) { idx, item in
                            TrackRowView(track: item, index: idx) {
                                state.playTracks(displayedEpisodes, startIndex: idx)
                            }
                            if idx < displayedEpisodes.count - 1 {
                                Divider().overlay(pal.line.opacity(0.6)).padding(.leading, 64)
                            }
                        }
                    }
                    .background(pal.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
        }
        .background(pal.bg.ignoresSafeArea())
        .navigationTitle(feed.name)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    unplayedOnly.toggle()
                } label: {
                    Label(tr("未听", "Unheard"), systemImage: unplayedOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .disabled(!showUnplayedToggle)
                let subbed = state.isPodcastSubscribed(feed)
                Button {
                    _ = state.togglePodcastSub(feed)
                } label: {
                    Label(subbed ? tr("已收藏", "Saved") : tr("收藏", "Save"), systemImage: subbed ? "heart.fill" : "heart")
                }
                Button {
                    state.playTracks(displayedEpisodes, startIndex: 0)
                } label: {
                    Label(tr("播放", "Play"), systemImage: "play.fill")
                }
                .disabled(displayedEpisodes.isEmpty)
            }
        }
        .task(id: feed.id) {
            hasLoaded = false
            if state.selectedPodcastFeed?.id != feed.id || state.podcastEpisodes.isEmpty {
                await state.loadPodcast(feed)
            }
            hasLoaded = true
        }
    }
}

// MARK: - Radio View (Card Grid + Stream Health Check)

private struct RadioView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedCategory: String = ""
    @State private var query: String = ""


    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var filtered: [TrackItem] {
        if state.radioSearchMode {
            return state.radioSearchResults
        }
        let q = query.lowercased()
        if state.features.feedIsRemote(kind: "radio", id: state.radioSource) {
            guard !q.isEmpty else { return state.radios }
            return state.radios.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) || $0.tags.lowercased().contains(q) }
        }
        return state.radios.filter { r in
            let cat = r.displayCategory
            if !selectedCategory.isEmpty && cat != selectedCategory { return false }
            if !q.isEmpty {
                return r.title.lowercased().contains(q) || cat.lowercased().contains(q)
            }
            return true
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 12)]

    private var radioCountryBinding: Binding<String> {
        Binding(get: { state.radioCountry.uppercased() }, set: { id in Task { await state.setRadioCountry(id) } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let enabledRadio = state.features.radioSources
                let radioRegionID = state.features.feedRegionID(kind: "radio")
                if enabledRadio.count > 1 || (!radioRegionID.isEmpty && enabledRadio.contains(radioRegionID)) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(enabledRadio, id: \.self) { src in
                                if !radioRegionID.isEmpty && src == radioRegionID {
                                    let regionOpts = state.radioRegionOptions
                                    let current = TrackItem.regionDisplayName(state.radioCountry, isRadio: true)
                                    let active = state.radioSource == radioRegionID
                                    if active {
                                        if #available(iOS 16.0, macOS 14.0, tvOS 17.0, *) {
                                            Menu {
                                                Picker("", selection: radioCountryBinding) {
                                                    ForEach(regionOpts, id: \.id) { c in Text(c.name).tag(c.id) }
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Text(current).font(.caption.weight(.semibold))
                                                    Image(systemName: "chevron.down").font(.caption2)
                                                }
                                                .foregroundStyle(pal.chipActiveFg)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .background(pal.chipActiveBg, in: Capsule())
                                            }
                                        } else {
                                            Picker(current, selection: radioCountryBinding) {
                                                ForEach(regionOpts, id: \.id) { c in Text(c.name).tag(c.id) }
                                            }
                                        }
                                    } else {
                                        Button {
                                            Task { await state.loadRadioSource(radioRegionID) }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(current).font(.caption.weight(.medium))
                                                Image(systemName: "chevron.down").font(.caption2)
                                            }
                                            .foregroundStyle(pal.text2)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(pal.card, in: Capsule())
                                            .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                } else {
                                    catActionChip(state.features.radioSourceLabel(src), active: state.radioSource == src) {
                                        Task { await state.loadRadioSource(src) }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if !state.radioHistory.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(state.radioHistory, id: \.self) { kw in
                                Button(kw) {
                                    query = kw
                                    Task { await state.submitRadioQuery(kw) }
                                }
                                .font(.caption)
                                .foregroundStyle(pal.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                            Button(tr("清空", "Clear")) { state.clearRadioHistory() }
                                .font(.caption2)
                                .foregroundStyle(pal.text2)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if state.radioSearchMode {
                            catActionChip(tr("搜索结果 · \(state.radioSearchResults.count)", "Results · \(state.radioSearchResults.count)"), active: true) {}
                        }
                        if state.features.feedIsRemote(kind: "radio", id: state.radioSource) {
                            ForEach(state.radioBoards) { b in
                                catActionChip(b.name, active: !state.radioSearchMode && state.activeRadioBoard == b.id) {
                                    Task { await state.loadRadioBoard(b.id) }
                                }
                            }
                        } else if !state.radioSearchMode {
                            catChip(tr("全部 (\(state.radios.count))", "All (\(state.radios.count))"), value: "")
                            ForEach(state.radioCategories, id: \.self) { cat in
                                catChip(cat, value: cat)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if let err = state.radioError, filtered.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(icon: "exclamationmark.triangle", title: tr("加载失败", "Load Failed"), subtitle: err, pal: pal)
                        Button(tr("重试", "Retry")) {
                            if state.radioSearchMode && !query.isEmpty {
                                Task { await state.submitRadioQuery(query) }
                            } else {
                                Task { await state.loadRadioSource(state.radioSource) }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(pal.accent, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if filtered.isEmpty {
                    EmptyStateView(icon: "dot.radiowaves.left.and.right", title: tr("暂无电台", "No radio stations"), subtitle: tr("输入关键词回车可在线发现全球网络电台", "Search by keyword to discover online radio stations"), pal: pal)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, station in
                            radioCard(station: station, idx: idx)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
        }
        .background(pal.bg.ignoresSafeArea())
        .searchable(text: $query, prompt: tr("电台或链接", "Radio or link"))
        .onSubmit(of: .search) {
            let raw = query
            guard !raw.isEmpty else { return }
            Task {
                if await state.submitRadioQuery(raw) { query = "" }
            }
        }
        .onValueChange(of: query) { newValue in
            if newValue.isEmpty && state.radioSearchMode {
                state.exitRadioSearch()
            }
        }
        .onValueChange(of: state.radioSearchMode) { if !$0 { query = "" } }
        .navigationTitle(tr("电台", "Radio"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    state.playTracks(filtered, startIndex: 0)
                } label: {
                    Label(tr("播放", "Play"), systemImage: "play.fill")
                }
                .disabled(filtered.isEmpty)
                Button {
                    onOpenAbout()
                } label: {
                    Label(tr("关于", "About"), systemImage: "paintpalette")
                }
            }
        }
    }

    private func radioCard(station: TrackItem, idx: Int) -> some View {
        let active = (player.currentTrack?.key == station.key)
        let subbed = state.isRadioSubscribed(station)
        return HStack(spacing: 12) {
            Button {
                if active && player.isPlayingOrLoading {
                    state.openNowPlaying()
                } else {
                    state.playTracks(filtered, startIndex: idx)
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(active ? pal.accent : pal.accentSoft)
                        Image(systemName: active ? "waveform" : "dot.radiowaves.left.and.right")
                            .font(.title3)
                            .foregroundStyle(active ? pal.accentFg : pal.accent)
                    }
                    .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.title)
                            .font(.subheadline.weight(active ? .medium : .regular))
                            .foregroundStyle(active ? pal.accent : pal.text)
                            .lineLimit(1)
                        Text(station.subtitle)
                            .font(.caption2)
                            .foregroundStyle(pal.text2)
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                _ = state.toggleRadioSub(station)
            } label: {
                Image(systemName: subbed ? "heart.fill" : "heart")
                    .font(.caption)
                    .foregroundStyle(subbed ? pal.accent : pal.text2)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(active ? pal.accentSoft : pal.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(active ? pal.accent.opacity(0.55) : pal.line, lineWidth: 1)
        )
    }

    private func catChip(_ title: String, value: String) -> some View {
        let active = (selectedCategory == value)
        return catActionChip(title, active: active) { selectedCategory = value }
    }

    private func catActionChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(active ? .semibold : .medium))
            .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
            .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
            .buttonStyle(.plain)
    }
}

private struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    let pal: WebPalette

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(pal.text3)
            Text(title)
                .font(.headline)
                .foregroundStyle(pal.text)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(pal.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }
}
#endif

extension View {
    /// 兼容 macOS 14+ 与 iOS 16 / tvOS 16 的值变更监听，消除 macOS 14 onChange 弃用警告。
    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, iOS 17.0, tvOS 17.0, *) {
            self.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

struct MuzikoToastOverlay: View {
    @EnvironmentObject private var state: AppState
    let pal: WebPalette
    var inSheet: Bool = false
    var topPadding: CGFloat? = nil
    @State private var hostID = UUID()

    private var resolvedTopPadding: CGFloat {
        if let topPadding { return topPadding }
        if inSheet { return 18 }
        #if os(macOS)
        return 6
        #else
        return 8
        #endif
    }

    private var isActiveHost: Bool {
        inSheet ? (state.toastHostStack.last == hostID) : state.toastHostStack.isEmpty
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: 0)
            .overlay(alignment: .top) {
                if isActiveHost, let toast = state.toastMessage {
                    Text(state.toastPersist && !state.libraryPushing ? "\(toast)  ×" : toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(state.toastIsError ? Color.white : pal.bg)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .frame(minWidth: inSheet ? 120 : nil, minHeight: 38)
                        .background(
                            state.toastIsError ? pal.danger : pal.text,
                            in: RoundedRectangle(cornerRadius: 19, style: .continuous)
                        )
                        .shadow(color: pal.shadowColor, radius: 12, y: 4)
                        .padding(.horizontal, topPadding == 0 ? 0 : 16)
                        .padding(.top, resolvedTopPadding)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { if !state.libraryPushing { state.toastMessage = nil } }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: state.toastMessage)
            .allowsHitTesting(state.toastMessage != nil && !state.libraryPushing)
            .onAppear {
                if inSheet && !state.toastHostStack.contains(hostID) {
                    state.toastHostStack.append(hostID)
                }
            }
            .onDisappear {
                if inSheet {
                    state.toastHostStack.removeAll { $0 == hostID }
                }
            }
    }
}

struct MuzikoSweepBar: View {
    let accent: Color
    @State private var move = false
    var body: some View {
        GeometryReader { geo in
            let w = max(60, geo.size.width * 0.38)
            LinearGradient(colors: [.clear, accent, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: w, height: 2)
                .offset(x: move ? geo.size.width : -w)
                .onAppear {
                    move = false
                    withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) { move = true }
                }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

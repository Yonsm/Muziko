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
        case .podcast: return tr("播客", "Podcasts")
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

/// Apple 全系原生自适应主界面：
/// - macOS / iPadOS / iOS：统一原生主界面壳（MainShellView，宽屏单条合一 Dock，窄屏上下双条 Dock）
/// - tvOS：原生 TabView + 遥控器焦点导航 + 悬浮迷你播放条
public struct ContentView: View {
    @EnvironmentObject private var store: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @State private var rootSize: CGSize = .zero
    #endif
    @State private var selectedTab: MuzikoTab
    @State private var showNowPlaying: Bool = false
    @State private var nowPlayingInitialPanel: Int = 0
    #if os(tvOS)
    @State private var showAboutSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    #endif

    private var pal: WebPalette { store.palette(for: colorScheme) }

    public init() {
        let savedRaw = UserStore.shared.tab
        _selectedTab = State(initialValue: MuzikoTab(rawValue: savedRaw) ?? .library)
    }

    private var activeTabs: [MuzikoTab] {
        var out: [MuzikoTab] = [.library]
        for src in store.features.sources {
            switch src {
            case "online":
                if store.features.online && !store.features.onlineSources.isEmpty && !out.contains(.online) { out.append(.online) }
            case "radio":
                if store.features.radio && !out.contains(.radio) { out.append(.radio) }
            case "podcast":
                if store.features.podcast && !out.contains(.podcast) { out.append(.podcast) }
            default: break
            }
        }
        out.append(.mine)
        return out
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            mainShell

            #if os(macOS)
            if showNowPlaying {
                GeometryReader { geo in
                    let isNarrow = geo.size.width < 720
                    let cardW = min(920, max(320, geo.size.width - (isNarrow ? 20 : 48)))
                    let cardH = min(680, max(420, geo.size.height - (isNarrow ? 24 : 48)))
                    let radius: CGFloat = isNarrow ? 18 : 24
                    ZStack {
                        Color.black.opacity(pal.theme.isDark ? 0.56 : 0.34)
                            .ignoresSafeArea()
                            .onTapGesture { showNowPlaying = false }
                        NowPlayingSheetView(
                            initialPanel: nowPlayingInitialPanel,
                            knownSize: CGSize(width: cardW, height: cardH),
                            onClose: { showNowPlaying = false }
                        )
                            .id(nowPlayingInitialPanel)
                            .environmentObject(store)
                            .environmentObject(player)
                            .environmentObject(player.timeState)
                            .frame(width: cardW, height: cardH)
                            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                            .shadow(color: pal.dockShadow, radius: 28, y: 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity)
                .zIndex(10)
            }
            #endif

            VStack(spacing: 8) {
                if store.isDownloading {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(store.downloadStatusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(pal.text)
                            .lineLimit(1)
                        MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .sm) {
                            store.cancelDownloads()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(pal.card, in: Capsule())
                    .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                    .shadow(color: pal.shadowColor, radius: 10, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            #if os(macOS)
            .padding(.bottom, 108)
            #elseif os(iOS)
            .padding(.bottom, {
                let unified = rootSize.width >= 720 || (rootSize.width > rootSize.height && rootSize.height > 0 && rootSize.height < 500)
                if unified { return 108 }
                return player.currentTrack != nil ? 174 : 96
            }())
            #else
            .padding(.bottom, player.currentTrack != nil ? 156 : 86)
            #endif
        }
        .overlay(alignment: .top) {
            MuzikoToastOverlay(pal: pal)
        }
        #if os(iOS)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { rootSize = geo.size }
                    .onValueChange(of: geo.size) { rootSize = $0 }
            }
        )
        #endif
        .tint(pal.accent)
        #if os(tvOS)
        .background(pal.bg.ignoresSafeArea())
        .preferredColorScheme(store.resolvedPreferredColorScheme)
        #endif
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .animation(.easeInOut(duration: 0.2), value: store.isDownloading)
        .onValueChange(of: player.statusMessage) { message in
            if let message { store.showToast(message) }
        }
        .onValueChange(of: store.features.sources) { _ in
            if !activeTabs.contains(selectedTab) {
                selectedTab = .library
            }
        }
        .alert(tr("确认下载", "Confirm Download"), isPresented: $store.showBatchDownloadConfirm) {
            Button(tr("继续下载", "Download")) {
                let pending = store.pendingBatchDownloadTracks
                store.pendingBatchDownloadTracks = []
                store.enqueueDownloads(pending, confirmed: true)
            }
            Button(tr("取消", "Cancel"), role: .cancel) {
                store.pendingBatchDownloadTracks = []
            }
        } message: {
            Text(tr("将下载 \(store.pendingBatchDownloadTracks.count) 首到曲库，继续？", "Download \(store.pendingBatchDownloadTracks.count) tracks to library?"))
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { showNowPlaying && UIDevice.current.userInterfaceIdiom != .pad }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        .fullScreenCover(isPresented: Binding(get: { showNowPlaying && UIDevice.current.userInterfaceIdiom == .pad }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        #elseif os(tvOS)
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        #endif
        #if os(tvOS)
        .sheet(isPresented: $showAboutSheet) {
            SettingsView(onClose: { showAboutSheet = false })
                .environmentObject(store)
                .environmentObject(player)
        }
        .sheet(isPresented: $showVIPSheet) {
            AppleVIPSheet(onClose: { showVIPSheet = false })
                .environmentObject(store)
                .environmentObject(player)
        }
        #endif
        .task {
            await store.bootstrapIfNeeded()
            if !activeTabs.contains(selectedTab), let first = activeTabs.first {
                selectedTab = first
            }
            await store.ensureTabLoaded(selectedTab.rawValue)
        }
        .onValueChange(of: store.openNowPlayingTick) { _ in
            nowPlayingInitialPanel = 0
            showNowPlaying = true
        }
        .onValueChange(of: activeTabs) { tabs in
            if !tabs.contains(selectedTab), let first = tabs.first {
                selectedTab = first
            }
        }
        .onValueChange(of: selectedTab) { newTab in
            store.setLastTab(newTab.rawValue)
            Task { await store.ensureTabLoaded(newTab.rawValue) }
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
            if store.isBootConnecting {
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
        let isFav = track.map { store.isFavorite($0) } ?? false
        return VStack(spacing: 0) {
            HStack(spacing: 11) {
                MiniArtworkView(urlString: track?.pic, size: 42, symbol: track?.placeholderSymbol ?? "music.note")
                    .onTapGesture {
                        nowPlayingInitialPanel = 0
                        showNowPlaying = true
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? tr("未在播放", "Not Playing"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(pal.text)
                        .lineLimit(1)
                    Text(track?.subtitle ?? tr("众乐乐 · 世界大同 · 音律相融", "Muziko · One World, One Rhythm"))
                        .font(.caption)
                        .foregroundStyle(pal.text2)
                        .lineLimit(1)
                        .frame(height: 16, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    nowPlayingInitialPanel = 0
                    showNowPlaying = true
                }

                Spacer(minLength: 4)

                if let track {
                    Button {
                        Task { await store.toggleFavorite(track) }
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
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(pal.accentFg)
                        .frame(width: 36, height: 36)
                        .background(pal.accent, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    player.next(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                        .foregroundStyle(pal.text2)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)

                Button {
                    nowPlayingInitialPanel = 1
                    showNowPlaying = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.subheadline)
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
        .background(pal.card.opacity(0.9), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(pal.line, lineWidth: 1)
        )
        .shadow(color: pal.dockShadow, radius: 14, y: 5)
        .onTapGesture {
            nowPlayingInitialPanel = 0
            showNowPlaying = true
        }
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
    var symbol: String = "music.note"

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
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Online Music View (Web-aligned Discover Tab)

private struct OnlineMusicView: View {
    @EnvironmentObject private var store: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var query: String = ""

    var onOpenAbout: () -> Void = {}
    var onOpenVIP: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var activeTracks: [TrackItem] {
        store.onlineSearchMode ? store.searchTracks : store.boardTracks
    }

    private var activeBoardName: String {
        store.filteredBoards.first(where: { $0.id == store.activeBoardID })?.name ?? tr("精选推荐", "Featured")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 音源筛选胶囊（单源自动隐藏）
                if store.features.onlineSources.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            sourceChip(tr("全部音源", "All Sources"), value: "")
                            ForEach(store.features.onlineSources, id: \.self) { src in
                                sourceChip(TrackItem.providerName(src), value: src)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 最近搜索
                if !store.searchHistory.isEmpty && !store.onlineSearchMode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Text(tr("最近搜索", "Recent"))
                                .font(.caption2)
                                .foregroundStyle(pal.text3)
                            ForEach(store.searchHistory, id: \.self) { kw in
                                Button(kw) {
                                    query = kw
                                    Task { await store.searchOnline(query: kw) }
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
                                store.clearSearchHistory()
                            }
                            .font(.caption2)
                            .foregroundStyle(pal.text2)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 官方榜单胶囊横滑（对齐 Web 黑白/主题胶囊）
                if !store.filteredBoards.isEmpty && !store.onlineSearchMode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.filteredBoards) { board in
                                boardChip(board)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 曲目列表卡片区
                VStack(alignment: .leading, spacing: 10) {
                    Text(store.onlineSearchMode ? tr("搜索结果（\(activeTracks.count)）", "Results (\(activeTracks.count))") : activeBoardName)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(pal.text)
                        .lineLimit(1)
                        .padding(.horizontal, 16)

                    if let err = store.onlineError, activeTracks.isEmpty {
                        VStack(spacing: 12) {
                            EmptyStateView(
                                icon: "exclamationmark.triangle",
                                title: tr("加载失败", "Load Failed"),
                                subtitle: err,
                                pal: pal
                            )
                            Button(tr("重试", "Retry")) {
                                if store.onlineSearchMode && !query.isEmpty {
                                    Task { await store.searchOnline(query: query) }
                                } else if !store.activeBoardID.isEmpty {
                                    Task { await store.loadBoard(store.activeBoardID) }
                                } else if let first = store.filteredBoards.first {
                                    Task { await store.loadBoard(first.id) }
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
                            icon: (store.isLoading || store.onlineLoading) ? "hourglass" : "music.note.list",
                            title: (store.isLoading || store.onlineLoading) ? tr("正在加载曲目...", "Loading tracks...") : tr("暂无曲目", "No tracks"),
                            subtitle: tr("输入歌名或歌手回车搜索全网音源，或切换上方官方榜单", "Search by song or artist, or pick a chart above"),
                            pal: pal
                        )
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(activeTracks.enumerated()), id: \.element.id) { idx, item in
                                TrackRowView(track: item, index: idx) {
                                    store.playTracks(activeTracks, startIndex: idx)
                                }
                                .onAppear {
                                    if !store.onlineSearchMode && store.boardHasMore && idx >= activeTracks.count - 5 {
                                        Task { await store.loadMoreBoard() }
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

                        if !store.onlineSearchMode && store.boardHasMore {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await store.loadMoreBoard() }
                                } label: {
                                    if store.boardLoadingMore {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text(tr("加载更多榜单曲目（已载 \(activeTracks.count) 首）", "Load more (\(activeTracks.count) loaded)"))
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
        .searchable(text: $query, prompt: tr("歌曲或歌手", "Song or artist"))
        .onSubmit(of: .search) {
            Task { await store.searchOnline(query: query) }
        }
        .onValueChange(of: query) { newValue in
            if newValue.isEmpty {
                store.onlineSearchMode = false
            }
        }
        .navigationTitle(tr("发现", "Discover"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    store.playTracks(activeTracks, startIndex: 0)
                } label: {
                    Label(tr("播放", "Play"), systemImage: "play.fill")
                }
                .disabled(activeTracks.isEmpty)
                if !store.features.vipSourceMetas.isEmpty {
                    let hasVIP = store.vips.contains(where: \.loggedIn)
                    Button {
                        onOpenVIP()
                    } label: {
                        Label(tr("会员", "VIP"), systemImage: hasVIP ? "crown.fill" : "crown")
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
        let active = (store.activeBoardID == board.id)
        return Button {
            Task { await store.loadBoard(board.id) }
        } label: {
            HStack(spacing: 5) {
                Text(board.name)
                    .font(.caption.weight(active ? .semibold : .medium))
                    .lineLimit(1)
                if store.selectedOnlineSource.isEmpty {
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
        let active = (store.selectedOnlineSource == value)
        return Button(title) {
            store.setOnlineSource(value)
            if store.onlineSearchMode && !query.isEmpty {
                Task { await store.searchOnline(query: query) }
            } else {
                let candidates = store.filteredBoards
                if !candidates.contains(where: { $0.id == store.activeBoardID }), let first = candidates.first {
                    Task { await store.loadBoard(first.id) }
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
    @EnvironmentObject private var store: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var query: String = ""

    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {

                if !store.localDirs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            dirChip(tr("全部合集 (\(store.localTotal > 0 ? store.localTotal : store.localTracks.count))", "All (\(store.localTotal > 0 ? store.localTotal : store.localTracks.count))"), value: "")
                            ForEach(store.localDirs, id: \.self) { dir in
                                let cnt = store.localDirCounts[dir]
                                dirChip(cnt.map { "\(dir) (\($0))" } ?? dir, value: dir)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if let err = store.localError {
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            title: tr("本地曲库加载失败", "Failed to Load Library"),
                            subtitle: err,
                            pal: pal
                        )
                        Button(tr("重试加载", "Retry")) {
                            Task { await store.loadLocalPage(reset: true) }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(pal.accent, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if store.localTracks.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: store.localScanning ? "hourglass" : "folder.badge.music.note",
                            title: store.localScanning ? tr("正在扫描曲库...", "Scanning library...") : (store.features.isRemote ? tr("远程曲库暂无音频", "No tracks in remote library") : tr("暂无本地音频", "No local audio")),
                            subtitle: store.features.isRemote ? tr("当前已连接远程服务", "Connected to remote server") : tr("当前目录：\(store.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : store.config.localMusicDir)", "Folder: \(store.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : store.config.localMusicDir)"),
                            pal: pal
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { if store.localScanning { MuzikoSweepBar(accent: pal.accent).padding(.horizontal, 16) } }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(store.localTracks.enumerated()), id: \.element.id) { idx, item in
                            TrackRowView(track: item, index: idx, onPlay: {
                                store.playLocalTracks(startIndex: idx)
                            })
                            .onAppear {
                                if idx >= store.localTracks.count - 15 && store.localTracks.count < store.localTotal {
                                    Task { await store.loadLocalPage(reset: false) }
                                }
                            }
                            if idx < store.localTracks.count - 1 {
                                Divider().overlay(pal.line.opacity(0.6)).padding(.leading, 64)
                            }
                        }
                    }
                    .background(pal.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .top) { if store.localScanning { MuzikoSweepBar(accent: pal.accent) } }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    .padding(.horizontal, 16)

                    if store.localTracks.count < store.localTotal {
                        HStack {
                            Spacer()
                            Button {
                                Task { await store.loadLocalPage(reset: false) }
                            } label: {
                                if store.localLoadingMore {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(tr("加载更多（已载 \(store.localTracks.count) / 共 \(store.localTotal) 首）", "Load more (\(store.localTracks.count) / \(store.localTotal))"))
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
        .searchable(text: $query, prompt: tr("歌曲或歌手，音源或天书", "Song, artist, or source"))
        .onSubmit(of: .search) {
            Task { if await store.loadLocalPage(reset: true, query: query) { query = "" } }
        }
        .onValueChange(of: query) { newValue in
            if newValue.isEmpty && !store.localQuery.isEmpty {
                Task { await store.loadLocalPage(reset: true, query: "") }
            }
        }
        .navigationTitle(tr("曲库", "Library"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    store.playLocalTracks(startIndex: 0)
                } label: {
                    Label(tr("播放全部", "Play All"), systemImage: "play.fill")
                }
                .disabled(store.localTracks.isEmpty)
                Button {
                    onOpenAbout()
                } label: {
                    Label(tr("关于", "About"), systemImage: "paintpalette")
                }
            }
        }
    }

    private func dirChip(_ title: String, value: String) -> some View {
        let active = (store.selectedLocalDir == value)
        return Button(title) {
            Task { await store.loadLocalPage(reset: true, dir: value) }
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
    @EnvironmentObject private var store: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var discoverQuery: String = ""
    @State private var openedRSSFeed: PodcastFeed? = nil
    @State private var showOpenedRSSFeed: Bool = false

    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var podcastCountryBinding: Binding<String> {
        Binding(get: { store.podcastCountry }, set: { id in Task { await store.setPodcastCountry(id, autoLoadFirst: false) } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 精选 / 地区下拉合并到来源按钮（对齐 Web）
                let enabledPod = store.features.podcastSources
                let podRegionID = store.features.feedRegionID(kind: "podcast")
                if enabledPod.count > 1 || (!podRegionID.isEmpty && enabledPod.contains(podRegionID)) {
                    HStack(spacing: 8) {
                        ForEach(enabledPod, id: \.self) { src in
                            if !podRegionID.isEmpty && src == podRegionID {
                                let current = TrackItem.regionDisplayName(store.podcastCountry, isRadio: false)
                                let active = store.podcastSource == podRegionID
                                if active {
                                    if #available(iOS 16.0, macOS 14.0, tvOS 17.0, *) {
                                        Menu {
                                            Picker("", selection: podcastCountryBinding) {
                                                ForEach(store.podcastRegionOptions, id: \.id) { c in Text(c.name).tag(c.id) }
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
                                            ForEach(store.podcastRegionOptions, id: \.id) { c in Text(c.name).tag(c.id) }
                                        }
                                    }
                                } else {
                                    Button {
                                        Task { await store.loadPodcastSource(podRegionID, autoLoadFirst: false) }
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
                                sourcePill(store.features.podcastSourceLabel(src), active: store.podcastSource == src) {
                                    Task { await store.loadPodcastSource(src, autoLoadFirst: false) }
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                }

                if !store.podcastHistory.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.podcastHistory, id: \.self) { kw in
                                Button(kw) {
                                    discoverQuery = kw
                                    Task { await store.submitPodcastQuery(kw, autoLoadFirst: false) }
                                }
                                .font(.caption)
                                .foregroundStyle(pal.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                            Button(tr("清空", "Clear")) { store.clearPodcastHistory() }
                                .font(.caption2)
                                .foregroundStyle(pal.text2)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if store.features.feedIsRemote(kind: "podcast", id: store.podcastSource) && !store.podcastBoards.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.podcastBoards) { board in
                                sourcePill(board.name, active: store.activePodcastGenre == board.id) {
                                    Task { await store.loadPodcastBoard(genre: board.id, autoLoadFirst: false) }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if let err = store.podcastError, store.podcastFeeds.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(icon: "exclamationmark.triangle", title: tr("加载失败", "Load Failed"), subtitle: err, pal: pal)
                        Button(tr("重试", "Retry")) {
                            Task { await store.loadPodcastSource(store.podcastSource, autoLoadFirst: false) }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(pal.accent, in: Capsule()).buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if store.podcastFeeds.isEmpty {
                    EmptyStateView(
                        icon: store.podcastLoading ? "hourglass" : "mic",
                        title: store.podcastLoading ? tr("正在加载播客频道...", "Loading podcasts...") : tr("暂无播客频道", "No podcasts"),
                        subtitle: tr("在顶部搜索框输入关键词可在线发现新播客，或粘贴订阅地址", "Search by keyword or paste an RSS URL above"),
                        pal: pal
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(store.podcastFeeds.enumerated()), id: \.element.id) { idx, feed in
                            NavigationLink {
                                PodcastEpisodesDetailView(feed: feed)
                            } label: {
                                podcastFeedRow(feed)
                            }
                            .buttonStyle(.plain)
                            if idx < store.podcastFeeds.count - 1 {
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
        .searchable(text: $discoverQuery, prompt: tr("播客或网址", "Podcast or URL"))
        .onSubmit(of: .search) {
            let raw = discoverQuery
            guard !raw.isEmpty else { return }
            Task {
                let res = await store.submitPodcastQuery(raw, autoLoadFirst: false)
                if res.isURL { discoverQuery = "" }
                if res.openedFeed, let feed = store.selectedPodcastFeed {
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
        let subbed = store.isPodcastSubscribed(feed)
        return HStack(spacing: 12) {
            if !feed.pic.isEmpty {
                MiniArtworkView(urlString: feed.pic, size: 44, symbol: "mic.fill")
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(pal.accentSoft)
                    Image(systemName: "mic.fill")
                        .font(.subheadline)
                        .foregroundStyle(pal.accent)
                }
                .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(feed.name)
                    .font(.subheadline.weight(.semibold))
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
    @EnvironmentObject private var store: AppState
    @Environment(\.colorScheme) private var colorScheme
    let feed: PodcastFeed
    @State private var unplayedOnly: Bool = false
    @State private var hasLoaded: Bool = false

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var isCurrentFeed: Bool { store.selectedPodcastFeed?.id == feed.id }

    private var rawEpisodes: [TrackItem] {
        isCurrentFeed ? store.podcastEpisodes : []
    }

    private var displayedEpisodes: [TrackItem] {
        guard unplayedOnly else { return rawEpisodes }
        return rawEpisodes.filter { !store.isEpisodeFinished($0) }
    }

    private var showUnplayedToggle: Bool {
        unplayedOnly || (rawEpisodes.contains(where: store.isEpisodeFinished) && rawEpisodes.contains(where: { !store.isEpisodeFinished($0) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let err = store.podcastError, isCurrentFeed, displayedEpisodes.isEmpty {
                    VStack(spacing: 12) {
                        EmptyStateView(icon: "exclamationmark.triangle", title: tr("加载失败", "Load Failed"), subtitle: err, pal: pal)
                        Button(tr("重试", "Retry")) {
                            Task { await store.loadPodcast(feed) }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(pal.accentFg)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(pal.accent, in: Capsule()).buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                } else if displayedEpisodes.isEmpty {
                    let loading = store.podcastLoading || (!isCurrentFeed && !hasLoaded)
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
                                store.playTracks(displayedEpisodes, startIndex: idx)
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
                let subbed = store.isPodcastSubscribed(feed)
                Button {
                    _ = store.togglePodcastSub(feed)
                } label: {
                    Label(subbed ? tr("已收藏", "Saved") : tr("收藏", "Save"), systemImage: subbed ? "heart.fill" : "heart")
                }
                Button {
                    store.playTracks(displayedEpisodes, startIndex: 0)
                } label: {
                    Label(tr("播放", "Play"), systemImage: "play.fill")
                }
                .disabled(displayedEpisodes.isEmpty)
            }
        }
        .task(id: feed.id) {
            hasLoaded = false
            if store.selectedPodcastFeed?.id != feed.id || store.podcastEpisodes.isEmpty {
                await store.loadPodcast(feed)
            }
            hasLoaded = true
        }
    }
}

// MARK: - Radio View (Card Grid + Stream Health Check)

private struct RadioView: View {
    @EnvironmentObject private var store: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedCategory: String = ""
    @State private var query: String = ""


    var onOpenAbout: () -> Void = {}

    private var theme: MuzikoWebTheme { MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto }
    private var pal: WebPalette { WebPalette(theme: theme, colorScheme: colorScheme) }

    private var filtered: [TrackItem] {
        if store.radioSearchMode {
            return store.radioSearchResults
        }
        let q = query.lowercased()
        if store.features.feedIsRemote(kind: "radio", id: store.radioSource) {
            guard !q.isEmpty else { return store.radios }
            return store.radios.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) || $0.tags.lowercased().contains(q) }
        }
        return store.radios.filter { r in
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
        Binding(get: { store.radioCountry.uppercased() }, set: { id in Task { await store.setRadioCountry(id) } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let enabledRadio = store.features.radioSources
                let radioRegionID = store.features.feedRegionID(kind: "radio")
                if enabledRadio.count > 1 || (!radioRegionID.isEmpty && enabledRadio.contains(radioRegionID)) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(enabledRadio, id: \.self) { src in
                                if !radioRegionID.isEmpty && src == radioRegionID {
                                    let regionOpts = store.radioRegionOptions
                                    let current = TrackItem.regionDisplayName(store.radioCountry, isRadio: true)
                                    let active = store.radioSource == radioRegionID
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
                                            Task { await store.loadRadioSource(radioRegionID) }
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
                                    catActionChip(store.features.radioSourceLabel(src), active: store.radioSource == src) {
                                        Task { await store.loadRadioSource(src) }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if !store.radioHistory.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.radioHistory, id: \.self) { kw in
                                Button(kw) {
                                    query = kw
                                    Task { await store.submitRadioQuery(kw) }
                                }
                                .font(.caption)
                                .foregroundStyle(pal.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(pal.card, in: Capsule())
                                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                            Button(tr("清空", "Clear")) { store.clearRadioHistory() }
                                .font(.caption2)
                                .foregroundStyle(pal.text2)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if store.radioSearchMode {
                            catActionChip(tr("← 返回", "← Back"), active: false) {
                                query = ""
                                store.exitRadioSearch()
                            }
                            catActionChip(tr("搜索结果 · \(store.radioSearchResults.count)", "Results · \(store.radioSearchResults.count)"), active: true) {}
                        } else if store.features.feedIsRemote(kind: "radio", id: store.radioSource) {
                            ForEach(store.radioBoards) { b in
                                catActionChip(b.name, active: store.activeRadioBoard == b.id) {
                                    Task { await store.loadRadioBoard(b.id) }
                                }
                            }
                        } else {
                            catChip(tr("全部 (\(store.radios.count))", "All (\(store.radios.count))"), value: "")
                            ForEach(store.radioCategories, id: \.self) { cat in
                                catChip(cat, value: cat)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if filtered.isEmpty {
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
        .searchable(text: $query, prompt: tr("电台或网址", "Radio or URL"))
        .onSubmit(of: .search) {
            let raw = query
            guard !raw.isEmpty else { return }
            Task {
                if await store.submitRadioQuery(raw) { query = "" }
            }
        }
        .navigationTitle(tr("电台", "Radio"))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    store.playTracks(filtered, startIndex: 0)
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
        let subbed = store.isRadioSubscribed(station)
        return HStack(spacing: 12) {
            Button {
                if active && player.isPlayingOrLoading {
                    store.openNowPlaying()
                } else {
                    store.playTracks(filtered, startIndex: idx)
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
                            .font(.subheadline.weight(.semibold))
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
                _ = store.toggleRadioSub(station)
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
    @EnvironmentObject private var store: AppState
    let pal: WebPalette
    var inSheet: Bool = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: 0)
            .overlay(alignment: .top) {
                if (inSheet || store.toastSheetDepth == 0), let toast = store.toastMessage {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(store.toastIsError ? Color.white : pal.bg)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(store.toastIsError ? pal.danger : pal.text, in: Capsule())
                        .shadow(color: pal.shadowColor, radius: 12, y: 4)
                        .padding(.top, 10)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
            .onAppear { if inSheet { store.toastSheetDepth += 1 } }
            .onDisappear { if inSheet { store.toastSheetDepth = max(0, store.toastSheetDepth - 1) } }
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

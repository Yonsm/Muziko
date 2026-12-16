import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

extension MainShellView {
    // MARK: - Bottom Floating Dock（宽窗单条合一并随窗宽伸展，窄窗 <760pt 自动拆为上下同宽双条）

    func playPodcastFeed(_ feed: PodcastFeed, openQueue: Bool = true) {
        if player.currentTrack?.kind == "podcast",
           !feed.url.isEmpty,
           player.currentTrack?.feedUrl == feed.url,
           player.queue.count > 1,
           player.queue.allSatisfy({ $0.kind == "podcast" && $0.feedUrl == feed.url }) {
            if openQueue {
                nowPlayingInitialPanel = 1
                showNowPlaying = true
            } else {
                player.togglePlayPause()
            }
            return
        }
        Task {
            guard let eps = await state.fetchPodcastForQueue(feed), !eps.isEmpty else { return }
            let start = state.pickPodcastResumeIndex(eps)
            state.playTracks(eps, startIndex: start)
            if openQueue {
                nowPlayingInitialPanel = 1
                showNowPlaying = true
            }
        }
    }

    func playOnlinePlaylist(_ pl: TrackItem, openQueue: Bool = true) {
        let plKey = "\(pl.source):\(pl.rid)"
        if !plKey.isEmpty, state.activePlaylistQueueKey == plKey, !player.queue.isEmpty {
            if openQueue {
                nowPlayingInitialPanel = 1
                showNowPlaying = true
            } else {
                player.togglePlayPause()
            }
            return
        }
        if pl.source == "_local" {
            guard let localPl = state.playlists.first(where: { $0.id == pl.rid }) else { return }
            guard !localPl.items.isEmpty else { state.showToast(tr("歌单还是空的", "Playlist is empty")); return }
            state.playTracks(state.sorted(localPl.items), startIndex: 0)
            state.activePlaylistQueueKey = plKey
            state.activeLocalPlaylistID = localPl.id
            state.activeQueueTitle = localPl.name
            if openQueue { state.openNowPlayingQueue() }
            return
        }
        state.activeLocalPlaylistID = ""
        Task {
            guard let tracks = await state.fetchOnlinePlaylistForQueue(pl), !tracks.isEmpty else { return }
            state.playTracks(tracks, startIndex: 0)
            state.activePlaylistQueueKey = plKey
            state.activeQueueTitle = pl.title
            if openQueue {
                nowPlayingInitialPanel = 1
                showNowPlaying = true
            }
        }
    }

    var dockFallbackAction: (() -> Void)? {
        let list = currentTabPlayableTracks
        if !list.isEmpty {
            if list[0].kind == "radio" { return { state.playTracks([list[0]], startIndex: 0) } }
            return { state.playTracks(list, startIndex: 0) }
        }
        if selectedTab == .online && !state.onlineSearchMode && state.isPlaylistBoardActive {
            if let first = state.boardTracks.first { return { playOnlinePlaylist(first, openQueue: false) } }
        } else if selectedTab == .podcast {
            if let first = visiblePodcastFeeds.first { return { playPodcastFeed(first, openQueue: false) } }
        } else if selectedTab == .mine && mineMode == .localPlaylists {
            if let first = state.sorted(state.playlists, title: \.name).first(where: { !$0.items.isEmpty }) {
                return {
                    state.playTracks(state.sorted(first.items), startIndex: 0)
                    state.activePlaylistQueueKey = "_local:\(first.id)"
                    state.activeLocalPlaylistID = first.id
                    state.activeQueueTitle = first.name
                }
            }
        } else if selectedTab == .mine, case .cloudPlaylists(let src) = mineMode {
            if let first = state.sorted(state.cloudPlaylists[src] ?? []).first { return { playOnlinePlaylist(first, openQueue: false) } }
        } else if selectedTab == .mine && mineMode == .podcast {
            if let first = state.sorted(state.podcastSubs, title: \.name).first { return { playPodcastFeed(first, openQueue: false) } }
            let eps = state.sorted(state.podcastFavEpisodes)
            if !eps.isEmpty { return { state.playTracks(eps, startIndex: 0) } }
        }
        return { state.showToast(tr("暂无可播放内容", "Nothing to play")) }
    }

    func shellMetrics(_ size: CGSize) -> (popMaxH: CGFloat, colCount: Int, isCompact: Bool, hPad: CGFloat) {
        let winW = size.width, winH = size.height
        let isCompact = winW <= 430
        #if os(iOS)
        let popMaxH = min(max(220, winH - 280), winH >= 700 ? 520 : 420)
        #else
        let popMaxH = max(280, winH - 150)
        #endif
        let colCount = winW >= 1200 ? 3 : (winW >= 720 ? 2 : 1)
        return (popMaxH, colCount, isCompact, isCompact ? 12 : 16)
    }

    func dockPlayerWidth(winW: CGFloat, isUnified: Bool) -> CGFloat {
        let isCompactDock = winW <= 430
        if !isUnified { return winW - (isCompactDock ? 44 : 60) }
        let isCompactWide = winW < 1024
        let tabsW = CGFloat(activeTabs.count) * (isCompactWide ? 52 : 66)
            + CGFloat(max(0, activeTabs.count - 1)) * 4
            + (isCompactWide ? 45 : 65)
        return winW - 32 - tabsW
    }

    private func toggleNowPlayingPanel(_ panel: Int, fromMiniInfo: Bool = false, isSingleCol: Bool = false) {
        #if os(macOS)
        if showNowPlaying && (nowPlayingInitialPanel == panel || (fromMiniInfo && !isSingleCol)) {
            showNowPlaying = false
            return
        }
        #endif
        nowPlayingInitialPanel = panel
        showNowPlaying = true
    }

    @ViewBuilder
    func floatingDock(winW: CGFloat, isUnified: Bool, onReselectTab: @escaping () -> Void) -> some View {
        let isLive = player.currentTrack?.isLive ?? false
        let fallbackPlay = player.currentTrack == nil ? dockFallbackAction : nil
        let isCompactDock = winW <= 430
        let isCompactWide = winW < 1024
        let playerW = dockPlayerWidth(winW: winW, isUnified: isUnified)
        let dockShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let npCols = NowPlayingSheetView.columnCount(for: winW)
        let showPanelBtns = npCols < 3
        let activePanel = showNowPlaying ? nowPlayingInitialPanel : -1
        if !isUnified {
            #if os(iOS)
            let stackGap: CGFloat = 6
            let playerH: CGFloat = 64
            let tabBarH: CGFloat = 50
            let tabBtnH: CGFloat = 42
            #else
            let stackGap: CGFloat = 10
            let playerH: CGFloat = 82
            let tabBarH: CGFloat = 68
            let tabBtnH: CGFloat = 56
            #endif
            VStack(spacing: stackGap) {
                DockPlayerConsole(
                    pal: pal,
                    isLive: isLive,
                    isLoadingFallback: state.loadingPodcastURL != nil || state.loadingPlaylistKey != nil,
                    onPlayFallback: fallbackPlay,
                    playerWidth: playerW,
                    isCompact: isCompactDock,
                    isNowPlayingOpen: showNowPlaying,
                    showPanelButtons: showPanelBtns,
                    activeNowPlayingPanel: activePanel,
                    onOpenNowPlaying: { panel, fromMini in toggleNowPlayingPanel(panel, fromMiniInfo: fromMini, isSingleCol: npCols == 1) }
                )
                .padding(.horizontal, isCompactDock ? 10 : 14)
                .frame(maxWidth: .infinity)
                .frame(height: playerH)
                .modifier(DockGlassSurfaceModifier(pal: pal, shape: dockShape))

                HStack(spacing: 4) {
                    ForEach(activeTabs) { tab in
                        dockTabButton(tab, width: nil, height: tabBtnH, onReselect: onReselectTab)
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity)
                .frame(height: tabBarH)
                .modifier(DockGlassSurfaceModifier(pal: pal, shape: dockShape))
            }
            .transition(.opacity)
        } else {
            #if os(iOS)
            let unifiedH: CGFloat = 66
            let unifiedTabH: CGFloat = 54
            #else
            let unifiedH: CGFloat = 84
            let unifiedTabH: CGFloat = 64
            #endif
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(activeTabs) { tab in
                        dockTabButton(tab, width: isCompactWide ? 52 : 66, height: unifiedTabH, onReselect: onReselectTab)
                    }
                }

                Rectangle()
                    .fill(pal.lineStrong)
                    .frame(width: 1, height: 34)
                    .padding(.horizontal, isCompactWide ? 10 : 16)

                DockPlayerConsole(
                    pal: pal,
                    isLive: isLive,
                    isLoadingFallback: state.loadingPodcastURL != nil || state.loadingPlaylistKey != nil,
                    onPlayFallback: fallbackPlay,
                    playerWidth: playerW,
                    isNowPlayingOpen: showNowPlaying,
                    showPanelButtons: showPanelBtns,
                    activeNowPlayingPanel: activePanel,
                    onOpenNowPlaying: { panel, fromMini in toggleNowPlayingPanel(panel, fromMiniInfo: fromMini, isSingleCol: npCols == 1) }
                )
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, isCompactWide ? 12 : 16)
            .frame(maxWidth: .infinity)
            .frame(height: unifiedH)
            .modifier(DockGlassSurfaceModifier(pal: pal, shape: dockShape, wide: true))
            .transition(.opacity)
        }
    }

    func dockTabButton(_ tab: MuzikoTab, width: CGFloat?, height: CGFloat, onReselect: @escaping () -> Void) -> some View {
        let active = (!showNowPlaying && selectedTab == tab)
        return DockTabButtonView(tab: tab, active: active, width: width, height: height, pal: pal) {
            muzikoHaptic(.light)
            if showNowPlaying {
                showNowPlaying = false
                selectedTab = tab
            } else if active {
                onReselect()
            } else {
                selectedTab = tab
            }
        }
    }
}

private struct DockTabButtonView: View {
    let tab: MuzikoTab
    let active: Bool
    let width: CGFloat?
    let height: CGFloat
    let pal: WebPalette
    let action: () -> Void
    #if os(macOS)
    @State private var isHovered: Bool = false
    #endif

    var body: some View {
        #if os(macOS)
        let hov = (!active && isHovered)
        let fg = active ? pal.accent : (hov ? pal.text2 : pal.text3)
        let bg = active ? pal.tabLens : (hov ? pal.cardHover.opacity(0.6) : Color.clear)
        #else
        let fg = active ? pal.accent : pal.text3
        let bg = active ? pal.tabLens : Color.clear
        #endif
        Button(action: action) {
            VStack(spacing: 3) {
                MuzikoSymbolView(tab == .library ? "muziko.music" : tab.sfSymbol, size: 20, weight: active ? .semibold : .regular)
                    .frame(height: 22)
                Text(tab.title)
                    #if os(iOS)
                    .font(.system(size: 10.5, weight: .medium))
                    #else
                    .font(.system(size: 11.5, weight: .medium))
                    #endif
            }
            .foregroundStyle(fg)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(bg)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
    }
}

// MARK: - Dock Right Player Console (2-Row Web .float-player)

struct DockProgressRow: View {
    @EnvironmentObject private var timeState: PlaybackTimeState
    let pal: WebPalette
    let isLive: Bool
    let hasTrack: Bool
    let onSeek: (TimeInterval) -> Void

    @State private var isDragging: Bool = false
    @State private var dragVal: TimeInterval = 0

    var body: some View {
        let hasDuration = timeState.duration > 0
        let maxDur = hasDuration ? timeState.duration : 1
        let shownTime = isDragging ? dragVal : timeState.currentTime
        let sliderValue = hasDuration ? min(max(shownTime, 0), maxDur) : 0
        HStack(spacing: 10) {
            if isLive {
                Label(tr("LIVE 实时直播", "LIVE"), systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.accent)
                Spacer()
            } else {
                Text(AppState.formatTime(shownTime))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(pal.text3)
                    .lineLimit(1)
                    .frame(width: 42, alignment: .trailing)

                #if os(macOS)
                Slider(
                    value: Binding(
                        get: { sliderValue },
                        set: { v in
                            isDragging = true
                            dragVal = v
                        }
                    ),
                    in: 0...maxDur,
                    onEditingChanged: { editing in
                        if !editing {
                            if hasDuration { onSeek(dragVal) }
                            isDragging = false
                        }
                    }
                )
                .controlSize(.mini)
                .disabled(!hasTrack || !hasDuration)
                .opacity(hasTrack ? 1.0 : 0.38)
                #else
                GeometryReader { geo in
                    let ratio = maxDur > 0 ? min(1, max(0, sliderValue / maxDur)) : 0
                    let trackH: CGFloat = isDragging ? 6 : 3.5
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(pal.lineStrong)
                            .frame(height: trackH)
                        Capsule()
                            .fill(hasTrack ? pal.accent : pal.text3.opacity(0.4))
                            .frame(width: max(trackH, geo.size.width * ratio), height: trackH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                guard hasTrack, hasDuration, geo.size.width > 0 else { return }
                                isDragging = true
                                let pct = min(1, max(0, val.location.x / geo.size.width))
                                dragVal = pct * maxDur
                            }
                            .onEnded { val in
                                guard hasTrack, hasDuration, geo.size.width > 0 else {
                                    isDragging = false
                                    return
                                }
                                let pct = min(1, max(0, val.location.x / geo.size.width))
                                onSeek(pct * maxDur)
                                isDragging = false
                            }
                    )
                }
                .frame(height: 16)
                .opacity(hasTrack ? 1.0 : 0.38)
                #endif

                Text(AppState.formatTime(timeState.duration))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(pal.text3)
                    .lineLimit(1)
                    .frame(width: 42, alignment: .leading)
            }
        }
        .frame(height: 16)
        .transaction { $0.animation = nil }
    }
}

struct DockPlayerConsole: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager

    let pal: WebPalette
    let isLive: Bool
    var isLoadingFallback: Bool = false
    var onPlayFallback: (() -> Void)? = nil
    var playerWidth: CGFloat = 800
    var isCompact: Bool = false
    var showProgressRow: Bool = true
    var isInlineAccessory: Bool = false
    var isNowPlayingOpen: Bool = false
    var showPanelButtons: Bool = true
    var activeNowPlayingPanel: Int = -1
    let onOpenNowPlaying: (Int, Bool) -> Void
    private static let optTransition: AnyTransition = .opacity.combined(with: .scale(scale: 0.88))
    #if os(macOS)
    @State private var infoHovered: Bool = false
    @State private var playHovered: Bool = false
    @State private var speedHovered: Bool = false
    @State private var deletingTrack: TrackItem? = nil
    #endif

    enum Tool: Int, CaseIterable {
        case fav, loop, speed, sleep, playlist, download, info, volumeMute, volumeSlider
    }

    static func speedText(rate: Float, isLive: Bool) -> String {
        guard !isLive else { return "1.0x" }
        return rate.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.1fx", rate) : String(format: "%gx", rate)
    }

    // 统一优先级预算（宽度不足时从右往左逐个隐藏最后一个；不随 isNowPlayingOpen 变化，保证播控区位置恒定不跳动）：
    // 收藏 → 循环 → 倍速 → 休眠 → 歌单 → 下载/删除 → 信息 → 音量图标 → 音量条
    static func visibleTools(
        for playerWidth: CGFloat,
        canWriteLibrary: Bool,
        canFavorite: Bool,
        track: TrackItem?,
        hasPanelButtons: Bool = true
    ) -> Set<Tool> {
        var left = playerWidth - (hasPanelButtons ? 410 : 338)
        var out = Set<Tool>()
        let canDownload = canWriteLibrary && (track?.isDownloadable ?? false)
        let canDeleteLocal = !canDownload && canWriteLibrary && track?.kind == "library" && !(track?.localFile.isEmpty ?? true)
        let candidates: [(Tool, CGFloat, Bool)] = [
            (.fav, 36, canFavorite),
            (.loop, 36, true),
            (.speed, 44, true),
            (.sleep, 36, true),
            (.playlist, 36, track == nil || track?.kind != "radio"),
            (.download, 36, canDownload || canDeleteLocal),
            (.info, 36, true),
            (.volumeMute, 32, true),
            (.volumeSlider, 74, true),
        ]
        for (tool, cost, enabled) in candidates where enabled {
            guard left >= cost else { break }
            left -= cost
            out.insert(tool)
        }
        return out
    }

    var body: some View {
        let track = player.currentTrack
        let hasQueue = !player.queue.isEmpty
        let hasTrack = track != nil
        let canFav = track == nil || state.canFavorite(track!)
        let tools: Set<Tool> = isInlineAccessory ? [] : Self.visibleTools(
            for: playerWidth,
            canWriteLibrary: state.features.canWriteLibrary,
            canFavorite: canFav,
            track: track,
            hasPanelButtons: showPanelButtons
        )
        let dense = isCompact || !showProgressRow
        let coverSize: CGFloat = isInlineAccessory ? 28 : (!showProgressRow ? 32 : (isCompact ? 34 : 38))
        let coverRadius: CGFloat = isInlineAccessory ? 7 : (!showProgressRow ? 8 : (isCompact ? 9 : 10))
        let playSize: CGFloat = !showProgressRow ? 32 : (isCompact ? 36 : 38)

        VStack(spacing: showProgressRow ? 5 : 0) {
            if showProgressRow {
                DockProgressRow(pal: pal, isLive: isLive, hasTrack: hasTrack, onSeek: { player.seek(to: $0) })
            }

            HStack(spacing: isInlineAccessory || isCompact ? 6 : 10) {
                Button {
                    onOpenNowPlaying(0, true)
                } label: {
                    HStack(spacing: dense ? 8 : 10) {
                        ZStack {
                            if let pic = track?.pic, let url = URL(string: pic), !pic.isEmpty {
                                CoverImage(url: url) { phase in
                                    if case .success(let img) = phase {
                                        img.resizable().scaledToFill()
                                    } else {
                                        dockCoverPlaceholder
                                    }
                                }
                            } else {
                                dockCoverPlaceholder
                            }
                        }
                        .frame(width: coverSize, height: coverSize)
                        .clipShape(RoundedRectangle(cornerRadius: coverRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: coverRadius, style: .continuous).stroke(isNowPlayingOpen ? pal.accent : pal.line, lineWidth: isNowPlayingOpen ? 1.5 : 1))

                        VStack(alignment: .leading, spacing: 1) {
                            Text(track?.title ?? tr("未在播放", "Not Playing"))
                                .font(.system(size: dense ? 13.5 : 14.5, weight: .medium))
                                .foregroundStyle(isNowPlayingOpen ? pal.accent : pal.text)
                                .lineLimit(1)
                                .frame(height: 18, alignment: .leading)
                            if !isInlineAccessory {
                                Text(track?.playerSubtitle ?? tr("独乐乐 · 不如众乐乐", "One World · One Rhythm"))
                                    .font(.system(size: dense ? 11.5 : 12))
                                    .foregroundStyle(pal.text2)
                                    .lineLimit(1)
                                    .frame(height: 15, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #if os(macOS)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(isNowPlayingOpen ? pal.tabLens : (infoHovered ? pal.cardHover : Color.clear), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, -6)
                    #endif
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .onHover { infoHovered = $0 }
                #endif
                .help(isNowPlayingOpen ? tr("收起正在播放", "Close Now Playing") : tr("展开正在播放与歌词", "Open Now Playing & Lyrics"))

                HStack(spacing: dense ? 1 : 3) {
                    if !isInlineAccessory, showPanelButtons {
                        if !isCompact {
                            let canLyric = track?.supportsLyrics ?? false
                            dockIconButton(
                                "muziko.lyrics",
                                active: activeNowPlayingPanel == 2,
                                disabled: !canLyric,
                                help: (!hasTrack || canLyric) ? tr("同步歌词", "Lyrics") : tr("播客与电台不支持歌词", "Lyrics unavailable for podcasts & radio")
                            ) {
                                guard canLyric else { return }
                                onOpenNowPlaying(2, false)
                            }
                            .transition(Self.optTransition)
                        }

                        dockIconButton(
                            "muziko.queue",
                            active: activeNowPlayingPanel == 1,
                            help: tr("播放队列 (\(player.queue.count))", "Playback queue (\(player.queue.count))")
                        ) {
                            onOpenNowPlaying(1, false)
                        }
                        .transition(Self.optTransition)
                    }

                    dockIconButton("backward.end.fill", disabled: !hasQueue, help: tr("上一首 (←)", "Previous (←)")) {
                        muzikoHaptic(.light)
                        player.previous()
                    }

                    Button {
                        muzikoHaptic(.medium)
                        if hasTrack {
                            player.togglePlayPause()
                        } else {
                            onPlayFallback?()
                        }
                    } label: {
                        MuzikoSymbolView(player.isPlayingOrLoading ? "pause.fill" : "play.fill", size: !showProgressRow ? 15 : (isCompact ? 18 : 20))
                            .foregroundStyle(pal.accentFg)
                            .frame(width: playSize, height: playSize)
                            .background(pal.accent, in: Circle())
                            #if os(macOS)
                            .overlay(Circle().fill(Color.white.opacity(playHovered ? 0.16 : 0)))
                            #endif
                            .modifier(PlayPulseModifier(active: player.isBuffering || isLoadingFallback, color: pal.accent))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.muzikoIcon)
                    #if os(macOS)
                    .onHover { playHovered = $0 }
                    #endif
                    .help(hasTrack ? tr("播放 / 暂停 (Space)", "Play / Pause (Space)") : tr("播放当前列表", "Play current list"))

                    dockIconButton("forward.end.fill", disabled: !hasQueue, help: tr("下一首 (→)", "Next (→)")) {
                        muzikoHaptic(.light)
                        player.next(userInitiated: true)
                    }

                    if tools.contains(.fav) {
                        let isFav = track.map { state.isFavorite($0) } ?? false
                        dockIconButton(
                            isFav ? "heart.fill" : "heart",
                            active: isFav,
                            disabled: !hasTrack,
                            help: isFav ? tr("取消收藏", "Remove favorite") : tr("收藏", "Favorite")
                        ) {
                            guard let track else { return }
                            muzikoHaptic(.light)
                            Task { await state.toggleFavorite(track) }
                        }
                        .transition(Self.optTransition)
                    }

                    if tools.contains(.loop) {
                        dockIconButton(player.playMode.sfSymbol, active: player.playMode != .list, help: tr("播放模式：\(player.playMode.label)", "Loop mode: \(player.playMode.label)")) {
                            let m = player.cyclePlayMode()
                            state.showToast(m.label)
                        }
                        .transition(Self.optTransition)
                    }

                    if tools.contains(.speed) {
                        let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
                        let speedText = Self.speedText(rate: player.playbackRate, isLive: isLive)
                        Button {
                            guard !isLive else { return }
                            let r = player.cyclePlaybackRate()
                            state.showToast(String(format: tr("倍速 %.2gx", "Speed %.2gx"), r))
                        } label: {
                            #if os(macOS)
                            let spHov = (!isLive && speedHovered)
                            let fg = speedActive ? pal.accent : (spHov ? pal.text : pal.text2)
                            let bg = spHov ? pal.line : Color.clear
                            #else
                            let fg = speedActive ? pal.accent : pal.text2
                            let bg = Color.clear
                            #endif
                            Text(speedText)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(fg)
                                .frame(width: 40, height: 34)
                                .background(bg, in: Capsule())
                                .opacity(isLive ? 0.38 : 1.0)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.muzikoIcon)
                        .disabled(isLive)
                        #if os(macOS)
                        .onHover { speedHovered = $0 }
                        #endif
                        .help(isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("播放倍速", "Playback speed"))
                        .transition(Self.optTransition)
                    }

                    if tools.contains(.sleep) {
                        Group {
                            if player.sleepTimerMinutes > 0, let end = player.sleepTimerEndDate {
                                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                                    let rem = max(1, Int(ceil(end.timeIntervalSince(ctx.date) / 60)))
                                    dockIconButton("moon.zzz", active: true, help: tr("睡眠定时：剩余 \(rem) 分钟", "Sleep: \(rem) min")) {
                                        let mins = player.cycleSleepTimer()
                                        state.showToast(mins == 0 ? tr("已关闭睡眠定时", "Sleep timer off") : tr("\(mins) 分钟后自动暂停", "Sleep in \(mins)m"))
                                    }
                                }
                            } else {
                                dockIconButton("moon.zzz", active: false, help: tr("睡眠定时", "Sleep timer")) {
                                    let mins = player.cycleSleepTimer()
                                    state.showToast(mins == 0 ? tr("已关闭睡眠定时", "Sleep timer off") : tr("\(mins) 分钟后自动暂停", "Sleep in \(mins)m"))
                                }
                            }
                        }
                        .transition(Self.optTransition)
                    }

                    #if os(macOS)
                    if tools.contains(.playlist) {
                        let canAddPl = track.map { $0.kind != "radio" } ?? false
                        dockIconButton("text.badge.plus", disabled: !canAddPl, help: tr("添加到自定义歌单", "Add to playlist")) {
                            if let track { MacDialogRouter.presentAddToPlaylist(track: track, pal: pal, state: state) }
                        }
                        .transition(Self.optTransition)
                    }

                    if tools.contains(.download) {
                        let canDownload = state.features.canWriteLibrary && (track?.isDownloadable ?? false)
                        if let track, canDownload {
                            dockIconButton("arrow.down.to.line", help: tr("下载当前曲目到曲库", "Download current track to library")) {
                                state.enqueueDownloads([track])
                            }
                            .transition(Self.optTransition)
                        } else if let track {
                            dockIconButton("trash", help: tr("从曲库删除", "Delete from library")) {
                                deletingTrack = track
                            }
                            .transition(Self.optTransition)
                        }
                    }

                    if tools.contains(.info) {
                        dockIconButton("info.circle", disabled: !hasTrack, help: tr("曲目详情与链接", "Track Info & Links")) {
                            if let track { MacDialogRouter.presentTrackInfo(track: track, pal: pal, state: state, player: player) }
                        }
                        .transition(Self.optTransition)
                    }
                    #endif

                    #if os(macOS)
                    if tools.contains(.volumeMute) {
                        MuzikoIconBtn(player.volume <= 0.01 ? "speaker.slash" : "speaker.wave.2", pal: pal, size: 28, iconSize: 13, active: player.volume <= 0.01, tint: pal.text3) {
                            player.toggleMute()
                        }
                        .help(player.volume <= 0.01 ? tr("取消静音", "Unmute") : tr("静音", "Mute"))
                        .transition(Self.optTransition)
                    }
                    if tools.contains(.volumeSlider) {
                        Slider(value: $player.volume, in: 0...1)
                            .controlSize(.mini)
                            .frame(width: 68)
                            .padding(.leading, 2)
                            .transition(Self.optTransition)
                    }
                    #endif
                }
                .animation(.snappy(duration: 0.2), value: tools.count)
                .animation(.snappy(duration: 0.2), value: isNowPlayingOpen)
            }
            .frame(height: 44)
        }
        #if os(macOS)
        .alert(tr("删除曲目", "Delete Track"), isPresented: Binding(get: { deletingTrack != nil }, set: { if !$0 { deletingTrack = nil } }), presenting: deletingTrack) { track in
            Button(tr("删除", "Delete"), role: .destructive) { Task { await state.deleteLocalTrack(track) } }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: { track in
            Text(tr("确定从本机曲库删除「\(track.title)」吗？此操作不可撤销。", "Delete \"\(track.title)\" from your library? This cannot be undone."))
        }
        #endif
    }

    private var dockCoverPlaceholder: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(player.currentTrack?.placeholderSymbol ?? "muziko.music", size: isCompact ? 14 : 16, weight: .medium)
                .foregroundStyle(pal.text3)
        }
    }

    private func dockIconButton(_ symbol: String, active: Bool = false, disabled: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        MuzikoIconBtn(symbol, pal: pal, size: isCompact ? 30 : 34, iconSize: isCompact ? 13 : 14, active: active, action: action)
            .disabled(disabled)
            .help(help)
    }
}

#if os(iOS)
@available(iOS 26.0, *)
struct IOS26PlayerAccessoryHost: View {
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var accessoryWidth: CGFloat = 360

    let pal: WebPalette
    let isLoadingFallback: Bool
    let onPlayFallback: (() -> Void)?
    let onOpenNowPlaying: (Int) -> Void

    var body: some View {
        let isInline = placement == .inline
        let isLive = player.currentTrack?.isLive ?? false
        DockPlayerConsole(
            pal: pal,
            isLive: isLive,
            isLoadingFallback: isLoadingFallback,
            onPlayFallback: onPlayFallback,
            playerWidth: accessoryWidth,
            isCompact: accessoryWidth <= 430,
            showProgressRow: false,
            isInlineAccessory: isInline,
            onOpenNowPlaying: { panel, _ in onOpenNowPlaying(panel) }
        )
        .padding(.horizontal, isInline ? 6 : 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if abs(w - accessoryWidth) > 1 { accessoryWidth = w }
        }
        .overlay(alignment: .bottom) {
            if !isInline && !isLive && player.currentTrack != nil {
                IOS26AccessoryProgressLine(accent: pal.accent)
            }
        }
    }
}

@available(iOS 26.0, *)
private struct IOS26AccessoryProgressLine: View {
    @EnvironmentObject private var timeState: PlaybackTimeState
    let accent: Color

    var body: some View {
        let pct = timeState.duration > 0 ? min(1, max(0, timeState.currentTime / timeState.duration)) : 0
        GeometryReader { geo in
            Rectangle()
                .fill(accent.opacity(0.75))
                .frame(width: geo.size.width * pct, height: 2)
        }
        .frame(height: 2)
        .padding(.horizontal, 18)
        .allowsHitTesting(false)
    }
}
#endif

struct DockGlassSurfaceModifier: ViewModifier {
    let pal: WebPalette
    let shape: RoundedRectangle
    var wide: Bool = false

    func body(content: Content) -> some View {
        #if os(iOS)
        let shadowR: CGFloat = wide ? 18 : 14, shadowY: CGFloat = wide ? 8 : 6, cardAlpha = 0.62, lineW: CGFloat = 0.75
        #else
        let shadowR: CGFloat = wide ? 22 : 18, shadowY: CGFloat = wide ? 10 : 8, cardAlpha = 0.72, lineW: CGFloat = 1
        #endif
        Group {
            if #available(iOS 26.0, macOS 26.0, *) {
                content.glassEffect(.regular.tint(pal.card.opacity(0.35)), in: shape)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(pal.card.opacity(cardAlpha), in: shape)
                    .overlay(shape.stroke(pal.lineStrong, lineWidth: lineW))
            }
        }
        .shadow(color: pal.dockShadow, radius: shadowR, y: shadowY)
    }
}

import SwiftUI
import MuzikoCore
#if os(iOS)
import AVKit
import UIKit
#endif

/// 沉浸式播放 / 同步歌词 / 播放队列浮层（对标 Web 版 #sheetBackdrop 布局、5 套主题与完整交互）：
/// - 顶栏分段切换：宽窄屏统一「播放中 / 队列 (N)」+ 右侧关闭按钮（Esc 快捷键）
/// - 播放页：宽屏左大封面+贴底控区、右常驻歌词；窄屏封面与歌词在上方原地点击切换，底部播控常驻
/// - 队列页：吸顶工具栏（第 X/N 首提示 + 定位 / 打乱 / 下载 / 清空）+ 卡片队列（拖拽排序 + 封面 + 来源标签 + 收藏 + 移出）
public struct NowPlayingSheetView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedPanel: Int
    #if os(iOS)
    @State private var addToPlaylistTrack: TrackItem? = nil
    @State private var trackInfoTarget: TrackItem? = nil
    #endif
    @State private var deletingTrack: TrackItem? = nil
    @State private var draggingQueueIndex: Int? = nil
    @State private var dragTargetIndex: Int? = nil
    @State private var dragOffsetY: CGFloat = 0
    @State private var dragScrollDelta: Int = 0
    @State private var dragAutoScrollDir: Int = 0
    @State private var dragAutoScrollTask: Task<Void, Never>? = nil

    private let initialPanel: Int
    private let windowWidth: CGFloat?
    private let hPad: CGFloat
    private let isCompact: Bool
    private let dockPlayerWidth: CGFloat
    private let dockHasProgress: Bool
    private let bottomInset: CGFloat
    private let externalLocateToken: Int
    private let externalTopToken: Int
    private let externalToggleToken: Int
    private let externalLyricLocateToken: Int
    private let externalCoverTopToken: Int
    private let externalPodcastUnplayedOnly: Binding<Bool>?
    @State private var queueLocateToken: Int = 0
    @State private var queueTopToken: Int = 0
    @State private var queueToggleToken: Int = 0
    @State private var visibleQueueIndices: Set<Int> = []
    #if os(macOS)
    @State private var postDragHoveredIndex: Int? = nil
    #endif
    private let onPanelChange: ((Int) -> Void)?

    public init(
        initialPanel: Int = 0,
        windowWidth: CGFloat? = nil,
        hPad: CGFloat = 16,
        isCompact: Bool = false,
        dockPlayerWidth: CGFloat = 800,
        dockHasProgress: Bool = true,
        bottomInset: CGFloat = 0,
        externalLocateToken: Int = 0,
        externalTopToken: Int = 0,
        externalToggleToken: Int = 0,
        externalLyricLocateToken: Int = 0,
        externalCoverTopToken: Int = 0,
        externalPodcastUnplayedOnly: Binding<Bool>? = nil,
        onPanelChange: ((Int) -> Void)? = nil
    ) {
        self.initialPanel = initialPanel
        self.windowWidth = windowWidth
        self.hPad = hPad
        self.isCompact = isCompact
        self.dockPlayerWidth = dockPlayerWidth
        self.dockHasProgress = dockHasProgress
        self.bottomInset = bottomInset
        self.externalLocateToken = externalLocateToken
        self.externalTopToken = externalTopToken
        self.externalToggleToken = externalToggleToken
        self.externalLyricLocateToken = externalLyricLocateToken
        self.externalCoverTopToken = externalCoverTopToken
        self.externalPodcastUnplayedOnly = externalPodcastUnplayedOnly
        _selectedPanel = State(initialValue: initialPanel)
        self.onPanelChange = onPanelChange
    }

    private func presentAddToPlaylist(_ track: TrackItem) {
        #if os(macOS)
        MacDialogRouter.presentAddToPlaylist(track: track, pal: pal, state: state)
        #else
        addToPlaylistTrack = track
        #endif
    }

    private func presentTrackInfo(_ track: TrackItem) {
        #if os(macOS)
        MacDialogRouter.presentTrackInfo(track: track, pal: pal, state: state, player: player)
        #else
        trackInfoTarget = track
        #endif
    }

    private var pal: WebPalette {
        state.palette(for: colorScheme)
    }

    private var activeUnplayedOnly: Bool { externalPodcastUnplayedOnly?.wrappedValue ?? false }

    private func setPanel(_ next: Int) { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { selectedPanel = next } }

    public var body: some View {
        GeometryReader { geo in
            let cols = Self.columnCount(for: windowWidth ?? geo.size.width)
            responsiveBody(cols: cols, size: geo.size)
        }
        .overlay(alignment: .top) {
            LinearGradient(colors: [pal.bg, pal.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
                .allowsHitTesting(false)
        }
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onValueChange(of: initialPanel) { next in
            if selectedPanel != next { selectedPanel = next }
        }
        .onValueChange(of: selectedPanel) { onPanelChange?($0) }
        .onValueChange(of: externalLocateToken) { _ in queueLocateToken += 1 }
        .onValueChange(of: externalTopToken) { _ in queueTopToken += 1 }
        .onValueChange(of: externalToggleToken) { _ in queueToggleToken += 1 }
        #if os(iOS)
        .muzikoTrackModals(pal: pal, addToPlaylistTrack: $addToPlaylistTrack, trackInfoTarget: $trackInfoTarget)
        #endif
        .alert(tr("删除曲目", "Delete Track"), isPresented: Binding(get: { deletingTrack != nil }, set: { if !$0 { deletingTrack = nil } }), presenting: deletingTrack) { track in
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("删除", "Delete"), role: .destructive) { Task { await state.deleteLocalTrack(track) } }
        } message: { track in
            Text(tr("确定永久删除「\(track.title)」？此操作不可撤销。", "Permanently delete \"\(track.title)\"? This cannot be undone."))
        }
    }

    // MARK: - Top Bar (.sheet-top)

    @MainActor
    static func queueTabLabel(for player: PlaybackManager) -> String {
        let total = player.queue.count
        let count = (total > 0 && player.currentIndex >= 0 && player.currentIndex < total) ? "\(player.currentIndex + 1)/\(total)" : "\(total)"
        return tr("队列 (\(count))", "Queue (\(count))")
    }

    @MainActor
    static func resolveQueuePodcastFeed(player: PlaybackManager) -> PodcastFeed? {
        let cur = player.currentTrack
        let item = (cur?.kind == "podcast" && !(cur?.feedUrl.isEmpty ?? true))
            ? cur
            : player.queue.first(where: { $0.kind == "podcast" && !$0.feedUrl.isEmpty })
        guard let item else { return nil }
        return PodcastFeed(id: item.feedUrl, name: item.feedName.isEmpty ? (item.artist.isEmpty ? item.title : item.artist) : item.feedName, category: item.category, url: item.feedUrl, pic: item.pic, source: item.source)
    }

    @MainActor
    static func makeQueueMenuItems(
        state: AppState,
        player: PlaybackManager,
        podcastUnplayedOnly: Bool,
        onToggleUnplayed: @escaping () -> Void,
        onSavePlaylist: @escaping () -> Void,
        onLocate: @escaping () -> Void,
        onScrollTop: @escaping () -> Void
    ) -> [MuzikoContextItem] {
        guard !player.queue.isEmpty else { return [] }
        var items: [MuzikoContextItem] = []
        if let podFeed = resolveQueuePodcastFeed(player: player) {
            let playedKeys = state.playedEpisodeKeys()
            let hasMix = podcastUnplayedOnly || (player.queue.contains(where: { $0.kind == "podcast" && playedKeys.contains($0.key) }) && player.queue.contains(where: { $0.kind == "podcast" && !playedKeys.contains($0.key) }))
            if hasMix {
                items.append(MuzikoContextItem(title: podcastUnplayedOnly ? tr("显示全部", "Show") : tr("只看未听", "Unheard"), symbol: "mic", action: onToggleUnplayed))
            }
            let subbed = state.isPodcastSubscribed(podFeed)
            items.append(MuzikoContextItem(title: subbed ? tr("取消订阅", "Unfollow") : tr("订阅频道", "Follow"), symbol: subbed ? "heart.fill" : "heart") {
                _ = state.togglePodcastSub(podFeed)
            })
        } else if player.queue.contains(where: { $0.kind != "radio" && $0.kind != "podcast" }) {
            items.append(MuzikoContextItem(title: tr("存为歌单", "Save"), symbol: "text.badge.plus", action: onSavePlaylist))
        }
        if state.features.canWriteLibrary && player.queue.contains(where: \.isDownloadable) {
            items.append(MuzikoContextItem(title: tr("下载全部", "Download"), symbol: "arrow.down.to.line") {
                state.enqueueDownloads(player.queue)
            })
        }
        if !items.isEmpty && (player.currentIndex >= 0 || player.queue.count >= 2) { items.append(.divider()) }
        if player.currentIndex >= 0 {
            items.append(MuzikoContextItem(title: tr("定位当前", "Locate"), symbol: "play.fill", action: onLocate))
        }
        if player.queue.count >= 2 {
            items.append(MuzikoContextItem(title: tr("打乱队列", "Shuffle"), symbol: "shuffle") {
                if player.shuffleQueue() {
                    state.queueSortMode = ""
                    state.showToast(tr("已随机打乱待播队列", "Queue shuffled"))
                    onScrollTop()
                }
            })
            items.append(MuzikoContextItem(title: state.sortLabel(for: state.queueSortMode), symbol: "arrow.up.arrow.down") {
                if state.cycleQueueSort() {
                    state.showToast(state.sortLabel(for: state.queueSortMode))
                    onLocate()
                }
            })
        }
        if !items.isEmpty { items.append(.divider()) }
        items.append(MuzikoContextItem(title: tr("清空队列", "Clear"), symbol: "trash", isDestructive: true) {
            state.activeQueueTitle = ""; state.queueSortMode = ""; player.clearQueue()
            state.showToast(tr("已清空播放队列", "Queue cleared"))
        })
        return items
    }

    static func columnCount(for width: CGFloat) -> Int {
        width >= 1000 ? 3 : (width >= 720 ? 2 : 1)
    }

    @MainActor @ViewBuilder
    static func segmentBar(
        cols: Int,
        selectedPanel: Int,
        player: PlaybackManager,
        pal: WebPalette,
        reduceMotion: Bool = false,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        let qLabel = queueTabLabel(for: player)
        let anim: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.16)
        if cols == 2 {
            let rightIsQueue = (selectedPanel == 1)
            MuzikoSegmentBar(items: [
                (tr("歌词", "Lyrics"), !rightIsQueue, { withAnimation(anim) { onSelect(2) } }),
                (qLabel, rightIsQueue, { withAnimation(anim) { onSelect(1) } })
            ], pal: pal)
        } else {
            let locked = (cols >= 3)
            MuzikoSegmentBar(items: [
                (tr("封面", "Cover"), !locked && selectedPanel == 0, { withAnimation(anim) { onSelect(0) } }),
                (tr("歌词", "Lyrics"), !locked && selectedPanel == 2, { withAnimation(anim) { onSelect(2) } }),
                (qLabel, !locked && selectedPanel == 1, { withAnimation(anim) { onSelect(1) } })
            ], pal: pal, locked: locked)
        }
    }

    // MARK: - Responsive 3 / 2 / 1 Column Layout

    private var embeddedDockTools: Set<DockPlayerConsole.Tool> {
        let canFav = player.currentTrack.map { state.canFavorite($0) } ?? true
        return DockPlayerConsole.visibleTools(for: dockPlayerWidth, canFavorite: canFav)
    }

    private var overflowToolCount: Int {
        let tools = embeddedDockTools
        #if os(iOS)
        return [!tools.contains(.loop), !tools.contains(.speed), !tools.contains(.sleep), true].filter { $0 }.count
        #else
        return [!tools.contains(.loop), !tools.contains(.speed), !tools.contains(.sleep)].filter { $0 }.count
        #endif
    }

    private var infoHeightReserve: CGFloat {
        let tools = embeddedDockTools
        #if os(iOS)
        let volRow: CGFloat = 0
        #else
        let volRow: CGFloat = !tools.contains(.volumeSlider) ? 34 : 0
        #endif
        let extraRow: CGFloat = overflowToolCount >= 2 ? 56 : 0
        let progressRow: CGFloat = dockHasProgress ? 0 : 54
        return 192 + extraRow + volRow + progressRow
    }

    private var deckMaxWidth: CGFloat { dockHasProgress ? 320 : 340 }

    private func compactCoverSide(usableH: CGFloat, availW: CGFloat) -> CGFloat {
        #if os(iOS)
        let volRow: CGFloat = 0
        #else
        let volRow: CGFloat = !embeddedDockTools.contains(.volumeSlider) ? 30 : 0
        #endif
        let vertBudget = usableH - (dockHasProgress ? 0 : 46) - (overflowToolCount >= 2 ? 90 : 44) - volRow - 26
        return min(124, availW * 0.36, max(84, vertBudget))
    }

    @ViewBuilder
    private func responsiveBody(cols: Int, size: CGSize) -> some View {
        let usableH = max(0, size.height - bottomInset)
        let reserve = infoHeightReserve
        let tightH = usableH < 340
        if cols >= 2 {
            let rightIsQueue = (selectedPanel == 1)
            let colW = max(240, (size.width - hPad * 2 - CGFloat(cols - 1) * muzikoColumnGap) / CGFloat(cols))
            let coverSide = tightH
                ? compactCoverSide(usableH: usableH, availW: colW)
                : min(colW - (cols == 3 ? 16 : 24), 300, max(140, usableH - reserve))
            let coverTap: (() -> Void)? = cols == 2 ? { setPanel(rightIsQueue ? 2 : 1) } : nil
            HStack(alignment: .center, spacing: muzikoColumnGap) {
                scrollableInfoColumn(coverSize: coverSide, usableH: usableH, compactHeight: tightH, onCoverTap: coverTap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if cols == 3 {
                    NowPlayingLyricsPanel(pal: pal, centered: false, bottomInset: bottomInset, locateToken: externalLyricLocateToken)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    queueBody(cols: cols, inColumn: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ZStack {
                        if rightIsQueue {
                            queueBody(cols: cols, inColumn: true)
                                .transition(.opacity)
                        } else {
                            NowPlayingLyricsPanel(pal: pal, centered: false, bottomInset: bottomInset, locateToken: externalLyricLocateToken)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, hPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                if selectedPanel == 1 {
                    queueBody(cols: cols, inColumn: false)
                        .transition(.opacity)
                } else if selectedPanel == 2 {
                    NowPlayingLyricsPanel(pal: pal, centered: true, bottomInset: bottomInset, locateToken: externalLyricLocateToken) {
                        setPanel(0)
                    }
                    .padding(.horizontal, hPad)
                    .transition(.opacity)
                } else {
                    let availW = min(380, size.width - hPad * 2)
                    let coverSide = tightH
                        ? compactCoverSide(usableH: usableH, availW: availW)
                        : min(296, (size.width - hPad * 2) * 0.78, max(120, usableH - reserve))
                    scrollableInfoColumn(coverSize: coverSide, usableH: usableH, compactHeight: tightH, maxWidth: 380, hPadding: hPad, onCoverTap: { setPanel(2) })
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func scrollableInfoColumn(coverSize: CGFloat, usableH: CGFloat, compactHeight: Bool, maxWidth: CGFloat? = nil, hPadding: CGFloat = 0, onCoverTap: (() -> Void)? = nil) -> some View {
        let topPad: CGFloat = compactHeight ? 6 : 12
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                npInfoColumn(coverSize: coverSize, compactHeight: compactHeight, onCoverTap: onCoverTap)
                    .frame(maxWidth: maxWidth ?? .infinity)
                    .frame(maxWidth: .infinity, minHeight: max(0, usableH - topPad))
                    .padding(.top, topPad)
                    .padding(.horizontal, hPadding)
                    .padding(.bottom, bottomInset)
                    .id("__info_top__")
            }
            .muzikoScrollBounceBasedOnSize()
            .muzikoScrollEdgeSoft([.top, .bottom])
            .onValueChange(of: externalCoverTopToken) { _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    proxy.scrollTo("__info_top__", anchor: .top)
                }
            }
        }
    }

    private func npInfoColumn(coverSize: CGFloat, compactHeight: Bool = false, onCoverTap: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: compactHeight ? 0 : 4)
            if compactHeight {
                HStack(alignment: .center, spacing: 14) {
                    largeArtwork(size: coverSize, onTap: onCoverTap)
                    trackHeaderBlock(aligned: .leading)
                }
                .frame(maxWidth: deckMaxWidth)
            } else {
                largeArtwork(size: coverSize, onTap: onCoverTap)
                trackHeaderBlock(aligned: .center)
                    .padding(.top, dockHasProgress ? 18 : 14)
            }
            if !dockHasProgress {
                NowPlayingProgressSection(pal: pal)
                    .frame(maxWidth: 340)
                    .padding(.top, compactHeight ? 6 : 10)
            }
            actionDeck(compactHeight: compactHeight)
                .padding(.top, compactHeight ? 8 : 12)
            Spacer(minLength: compactHeight ? 0 : 4)
        }
    }

    @ViewBuilder
    private func largeArtwork(size: CGFloat, onTap: (() -> Void)? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(22, max(12, size * 0.16)), style: .continuous)
        let art = ZStack {
            if let pic = player.currentTrack?.pic, let url = URL(string: pic), !pic.isEmpty {
                CoverImage(url: url, maxPixelSize: 768) { phase in
                    if case .success(let img) = phase {
                        img.resizable().scaledToFill()
                    } else {
                        artworkFallback
                    }
                }
            } else {
                artworkFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.stroke(pal.line, lineWidth: 1))
        .shadow(color: pal.dockShadow, radius: size < 140 ? 14 : 22, y: size < 140 ? 6 : 10)
        .shadow(color: pal.accent.opacity(pal.theme.isDark ? 0.16 : 0.08), radius: size < 140 ? 18 : 32, y: 6)
        .scaleEffect(player.isPlayingOrLoading ? 1.0 : 0.94)
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.36), value: player.isPlayingOrLoading)
        if let onTap { art.contentShape(shape).onTapGesture(perform: onTap) } else { art }
    }

    private var artworkFallback: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(player.currentTrack?.placeholderSymbol ?? "muziko.music", size: 56, weight: .light)
                .foregroundStyle(pal.text3)
        }
    }

    // MARK: - Head Info + Meta Tags + Unified Action Deck

    @ViewBuilder
    private func actionDeck(compactHeight: Bool) -> some View {
        let track = player.currentTrack
        let isFav = track.map { state.isFavorite($0) } ?? false
        let isLive = track?.isLive ?? false
        let canDownload = state.features.canWriteLibrary && (track?.isDownloadable ?? false)
        let canDeleteLocal = !canDownload && state.features.canWriteLibrary && track?.kind == "library" && !(track?.localFile.isEmpty ?? true)
        let canAddPl = track.map { $0.kind != "radio" } ?? false
        let tools = embeddedDockTools
        let missLoop = !tools.contains(.loop)
        let missSpeed = !tools.contains(.speed)
        let missSleep = !tools.contains(.sleep)
        let overflowCount = overflowToolCount
        let mergeSingleOverflow = (overflowCount == 1)
        let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
        let speedLabel = DockPlayerConsole.speedText(rate: player.playbackRate, isLive: isLive)
        let tileH: CGFloat = compactHeight ? 40 : 48
        let rowGap: CGFloat = compactHeight ? 6 : 8

        VStack(spacing: rowGap) {
            HStack(spacing: rowGap) {
                if track == nil || state.canFavorite(track!) {
                    toolTileButton(symbol: isFav ? "heart.fill" : "heart", label: tr("收藏", isFav ? "Unlike" : "Like"), active: isFav, disabled: track == nil, height: tileH, helpText: isFav ? tr("取消收藏", "Remove favorite") : tr("收藏", "Favorite")) {
                        if let track { Task { await state.toggleFavorite(track) } }
                    }
                }
                if track == nil || canAddPl {
                    toolTileButton(symbol: "text.badge.plus", label: tr("歌单", "Playlist"), active: false, disabled: !canAddPl, height: tileH, helpText: tr("添加到自定义歌单", "Add to playlist")) {
                        if let track { presentAddToPlaylist(track) }
                    }
                }
                if let track, canDownload {
                    toolTileButton(symbol: "arrow.down.to.line", label: tr("下载", "Download"), active: false, height: tileH, helpText: tr("下载当前曲目到曲库", "Download current track to library")) {
                        state.enqueueDownloads([track])
                    }
                } else if let track, canDeleteLocal {
                    toolTileButton(symbol: "trash", label: tr("删除", "Delete"), active: false, height: tileH, helpText: tr("从曲库删除", "Delete from library")) {
                        deletingTrack = track
                    }
                }
                toolTileButton(symbol: "info.circle", label: tr("详情", "Info"), active: false, disabled: track == nil, height: tileH, helpText: tr("曲目详情与链接", "Track Info & Links")) {
                    if let track { presentTrackInfo(track) }
                }
                if mergeSingleOverflow {
                    overflowControlTiles(missLoop: missLoop, missSpeed: missSpeed, missSleep: missSleep, isLive: isLive, speedActive: speedActive, speedLabel: speedLabel, tileHeight: tileH)
                    #if os(iOS)
                    airPlayTile(height: tileH)
                    #endif
                }
            }

            if overflowCount >= 2 {
                HStack(spacing: rowGap) {
                    overflowControlTiles(missLoop: missLoop, missSpeed: missSpeed, missSleep: missSleep, isLive: isLive, speedActive: speedActive, speedLabel: speedLabel, tileHeight: tileH)
                    #if os(iOS)
                    airPlayTile(height: tileH)
                    #endif
                }
            }

            #if os(macOS)
            if !tools.contains(.volumeSlider) {
                HStack(spacing: 8) {
                    MuzikoIconBtn(player.volume <= 0.01 ? "speaker.slash" : "speaker.wave.2", pal: pal, size: 28, iconSize: 13, active: player.volume <= 0.01, tint: pal.text3) {
                        player.toggleMute()
                    }
                    .help(player.volume <= 0.01 ? tr("取消静音", "Unmute") : tr("静音", "Mute"))
                    Slider(value: $player.volume, in: 0...1)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 4)
                .frame(height: 26)
            }
            #endif
        }
        .frame(maxWidth: deckMaxWidth)
    }

    @ViewBuilder
    private func overflowControlTiles(missLoop: Bool, missSpeed: Bool, missSleep: Bool, isLive: Bool, speedActive: Bool, speedLabel: String, tileHeight: CGFloat) -> some View {
        if missLoop {
            toolTileButton(symbol: player.playMode.sfSymbol, label: player.playMode.label, active: player.playMode != .list, height: tileHeight, helpText: tr("切换播放模式", "Switch playback mode")) {
                let m = player.cyclePlayMode()
                state.showToast(m.label)
            }
        }
        if missSpeed {
            toolTileButton(symbol: "gauge.with.needle", label: speedLabel, active: speedActive, disabled: isLive, height: tileHeight, helpText: isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("切换播放倍速", "Switch playback speed")) {
                guard !isLive else { return }
                let r = player.cyclePlaybackRate()
                state.showToast(tr("倍速 \(DockPlayerConsole.speedText(rate: r, isLive: false))", "Speed \(DockPlayerConsole.speedText(rate: r, isLive: false))"))
            }
        }
        if missSleep {
            sleepTimerTileView(defaultLabel: tr("定时", "Sleep"), height: tileHeight)
        }
    }

    #if os(iOS)
    private func airPlayTile(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            VStack(spacing: height < 44 ? 2 : 4) {
                MuzikoSymbolView("airplayaudio", size: 15, weight: .regular)
                    .frame(width: 18, height: 18)
                Text(tr("投播", "AirPlay"))
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(pal.text2)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(pal.card, in: shape)
            .overlay(shape.stroke(pal.line, lineWidth: 1))
            .allowsHitTesting(false)

            iOSAirPlayRoutePicker(tint: pal.text2, activeTint: pal.accent)
                .opacity(0.015)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .clipShape(shape)
        }
        .contentShape(shape)
    }
    #endif

    private func trackHeaderBlock(aligned: HorizontalAlignment = .center) -> some View {
        let track = player.currentTrack
        let tags = metaTags(for: track)
        let boxAlign = Alignment(horizontal: aligned, vertical: .center)
        return VStack(alignment: aligned, spacing: aligned == .leading ? 3 : 4) {
            Text(track?.title ?? tr("未在播放", "Not Playing"))
                .font(.system(size: aligned == .leading ? 17 : 19, weight: .bold))
                .foregroundStyle(pal.text)
                .lineLimit(1)
            Text(track.map { $0.playerSubtitle + (player.isProxied ? " · " + tr("代理", "Proxy") : "") } ?? tr("选择曲目、播客或电台开始聆听", "Pick a track, podcast, or radio station"))
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .lineLimit(1)
                .frame(height: 18, alignment: boxAlign)
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.text2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(pal.line, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.top, aligned == .leading ? 2 : 4)
            .frame(minHeight: 20, alignment: boxAlign)
        }
        .frame(maxWidth: .infinity, alignment: boxAlign)
    }

    private func metaTags(for item: TrackItem?) -> [String] {
        guard let item else { return [] }
        var tags: [String] = []
        if item.kind == "radio" {
            tags.append(tr("网络电台", "Radio"))
            if !item.category.isEmpty { tags.append(item.category) }
            tags.append(tr("实时直播", "Live"))
        } else if item.kind == "podcast" {
            tags.append(tr("播客节目", "Podcast"))
            if !item.duration.isEmpty { tags.append(item.duration) }
        } else if item.kind == "library" {
            tags.append(tr("曲库", "Library"))
            if !item.dir.isEmpty { tags.append(item.dir) }
        } else {
            let src = !item.source.isEmpty ? TrackItem.providerName(item.source) : tr("音乐", "Music")
            tags.append(src)
            tags.append(player.audioQuality.label)
            if !item.vipTag.isEmpty { tags.append(item.vipTag) }
        }
        return Array(tags.prefix(3))
    }



    @ViewBuilder
    private func sleepTimerTileView(defaultLabel: String, height: CGFloat) -> some View {
        if player.sleepTimerMinutes > 0, let end = player.sleepTimerEndDate {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                sleepTimerTile(label: remaining > 0 ? AppState.formatTime(TimeInterval(remaining)) : defaultLabel, active: remaining > 0, height: height)
            }
        } else {
            sleepTimerTile(label: defaultLabel, active: false, height: height)
        }
    }

    private func sleepTimerTile(label: String, active: Bool, height: CGFloat) -> some View {
        toolTileButton(symbol: "moon.zzz", label: label, active: active, height: height, helpText: tr("设置睡眠定时", "Sleep timer")) {
            let mins = player.cycleSleepTimer()
            state.showToast(mins == 0 ? tr("已关闭睡眠定时", "Sleep timer off") : tr("\(mins) 分钟后自动暂停", "Pause in \(mins) min"))
        }
    }

    private func toolTileButton(
        symbol: String,
        label: String,
        active: Bool,
        disabled: Bool = false,
        height: CGFloat = 48,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        NowPlayingToolTile(pal: pal, symbol: symbol, label: label, active: active, height: height, action: action)
            .disabled(disabled)
            .transaction { $0.animation = nil }
            #if os(macOS)
            .help(helpText)
            #endif
    }


    // MARK: - Tab 1: 播放队列 (#sheetQueue)

    private func queueBody(cols: Int, inColumn: Bool = false) -> some View {
        let podFeed = Self.resolveQueuePodcastFeed(player: player)
        let playedKeys: Set<String> = podFeed != nil ? state.playedEpisodeKeys() : []
        let hidePlayed = podFeed != nil && activeUnplayedOnly
        let visibleIndices: [Int] = hidePlayed
            ? player.queue.indices.filter { idx in
                let item = player.queue[idx]
                return idx == player.currentIndex || item.kind != "podcast" || !playedKeys.contains(item.key)
            }
            : Array(player.queue.indices)
        return ScrollViewReader { proxy in
            GeometryReader { geo in
                ScrollView {
                    Group {
                        if player.queue.isEmpty {
                            Text(tr("播放队列为空，点击任意曲目即可加入", "Queue is empty — click any track to play"))
                                .font(.system(size: 15))
                                .foregroundStyle(pal.text3)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 20)
                        } else {
                            LazyVStack(spacing: 4) {
                                ForEach(Array(visibleIndices.enumerated()), id: \.element) { visIdx, idx in
                                    let item = player.queue[idx]
                                    queueRow(item: item, idx: idx, visIdx: visIdx, visibleIndices: visibleIndices, cols: cols, isPlayed: playedKeys.contains(item.key), proxy: proxy, viewportSize: geo.size)
                                        .onAppear { visibleQueueIndices.insert(idx) }
                                        .onDisappear {
                                            visibleQueueIndices.remove(idx)
                                            #if os(macOS)
                                            if postDragHoveredIndex == idx { postDragHoveredIndex = nil }
                                            #endif
                                        }
                                }
                            }
                        }
                    }
                    .muzikoSurfaceCard(pal: pal, minHeight: max(0, geo.size.height - 12 - bottomInset), alignment: player.queue.isEmpty ? .center : .topLeading)
                    .padding(.top, 12)
                    .padding(.leading, inColumn ? 0 : hPad)
                    .padding(.trailing, hPad)
                    .padding(.bottom, bottomInset)
                    .id("__top__")
                }
                .scrollIndicators(.automatic)
                .muzikoScrollBounceBasedOnSize()
                .muzikoScrollEdgeSoft([.top, .bottom])
                .padding(.trailing, inColumn ? -hPad : 0)
                .coordinateSpace(name: "queueViewport")
            }
            .onDisappear {
                resetQueueDrag()
                visibleQueueIndices.removeAll()
                #if os(macOS)
                postDragHoveredIndex = nil
                #endif
            }
            .onValueChange(of: visibleIndices.count) { _ in
                if draggingQueueIndex != nil { resetQueueDrag() }
                #if os(macOS)
                postDragHoveredIndex = nil
                #endif
            }
            .onAppear {
                if player.currentIndex >= 0 && player.currentIndex < player.queue.count {
                    proxy.scrollTo(player.currentIndex, anchor: .center)
                }
            }
            .onValueChange(of: queueLocateToken) { _ in
                if player.currentIndex >= 0 && player.currentIndex < player.queue.count {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(player.currentIndex, anchor: .center) }
                }
            }
            .onValueChange(of: queueTopToken) { _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo("__top__", anchor: .top) }
            }
            .onValueChange(of: queueToggleToken) { _ in
                if visibleIndices.contains(player.currentIndex) && !visibleQueueIndices.contains(player.currentIndex) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(player.currentIndex, anchor: .center) }
                } else {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo("__top__", anchor: .top) }
                }
            }
        }
    }

    private func resetQueueDrag() {
        dragAutoScrollTask?.cancel()
        dragAutoScrollTask = nil
        dragAutoScrollDir = 0
        dragScrollDelta = 0
        draggingQueueIndex = nil
        dragTargetIndex = nil
        dragOffsetY = 0
    }

    private func queueRow(item: TrackItem, idx: Int, visIdx: Int, visibleIndices: [Int], cols: Int, isPlayed: Bool, proxy: ScrollViewProxy, viewportSize: CGSize) -> some View {
        let active = (idx == player.currentIndex)
        let isDragging = (draggingQueueIndex == idx)
        let dropEdge: Alignment? = dragTargetIndex == idx ? draggingQueueIndex.flatMap { $0 > idx ? .top : ($0 < idx ? .bottom : nil) } : nil
        let rowStep: CGFloat = 74
        let playedSuffix = (item.kind == "podcast" && isPlayed) ? tr("已听", "Played") : ""
        let canReorder = visibleIndices.count > 1
        let menuItems: @MainActor () -> [MuzikoContextItem] = {
            trackContextMenuItems(
                state: state,
                track: item,
                onPlay: { player.playIndex(idx) },
                onShowAddToPlaylist: { presentAddToPlaylist(item) },
                onShowTrackInfo: { presentTrackInfo(item) },
                destructiveTitle: tr("移出队列", "Remove"),
                destructiveSymbol: "minus.circle",
                onDestructive: { state.removeTrackFromQueue(at: idx) }
            )
        }
        let dragGesture = DragGesture(minimumDistance: 2, coordinateSpace: .named("queueViewport"))
            .onChanged { val in
                if draggingQueueIndex == nil {
                    draggingQueueIndex = idx
                    #if os(macOS)
                    postDragHoveredIndex = nil
                    #endif
                    muzikoHaptic(.light)
                }
                let maxVis = max(0, visibleIndices.count - 1)
                let delta = Int((val.translation.height / rowStep).rounded())
                let edgeDir = val.location.y < 36 ? -1 : (val.location.y > viewportSize.height - 36 ? 1 : 0)
                dragOffsetY = val.translation.height + CGFloat(dragScrollDelta) * rowStep
                if edgeDir != dragAutoScrollDir {
                    dragAutoScrollTask?.cancel()
                    dragAutoScrollTask = nil
                    dragAutoScrollDir = edgeDir
                    if edgeDir != 0 {
                        if dragTargetIndex == nil {
                            let targetVis = min(max(0, visIdx + delta + dragScrollDelta), maxVis)
                            dragTargetIndex = visibleIndices[targetVis]
                        }
                        dragAutoScrollTask = Task { @MainActor in
                            while !Task.isCancelled && draggingQueueIndex != nil {
                                let curVis = dragTargetIndex.flatMap { visibleIndices.firstIndex(of: $0) } ?? visIdx
                                let nextVis = min(max(0, curVis + edgeDir), maxVis)
                                if nextVis != curVis {
                                    let nextIdx = visibleIndices[nextVis]
                                    dragScrollDelta += nextVis - curVis
                                    dragTargetIndex = nextIdx
                                    dragOffsetY += CGFloat(nextVis - curVis) * rowStep
                                    withAnimation(.linear(duration: 0.12)) { proxy.scrollTo(nextIdx, anchor: edgeDir < 0 ? .top : .bottom) }
                                }
                                try? await Task.sleep(nanoseconds: 140_000_000)
                            }
                        }
                    }
                }
                if edgeDir == 0 {
                    let targetVis = min(max(0, visIdx + delta + dragScrollDelta), maxVis)
                    dragTargetIndex = visibleIndices[targetVis]
                }
            }
            .onEnded { val in
                let from = draggingQueueIndex, to = dragTargetIndex
                resetQueueDrag()
                var landed = from
                if let from, let to, from != to, from < player.queue.count, to < player.queue.count {
                    landed = to
                    withAnimation(.easeInOut(duration: 0.16)) { player.moveQueueItem(fromIndex: from, toIndex: to) }
                }
                #if os(macOS)
                let inViewport = val.location.x >= 0 && val.location.x <= viewportSize.width
                    && val.location.y >= 0 && val.location.y <= viewportSize.height
                postDragHoveredIndex = inViewport ? landed : nil
                #endif
            }

        let cardShape = RoundedRectangle(cornerRadius: muzikoRowCornerRadius, style: .continuous)
        let gripIcon = MuzikoSymbolView("muziko.grip", size: 15, weight: .medium).foregroundStyle(isDragging ? pal.accent : pal.text3).frame(width: 36, height: 36)
        return queueTrackRow(item: item, idx: idx, cols: cols, active: active, isDragging: isDragging, playedSuffix: playedSuffix, menuItems: menuItems) {
            canReorder ? { rowHovered in
                AnyView(
                    gripIcon
                        .contentShape(Rectangle())
                        .highPriorityGesture(dragGesture)
                        #if os(macOS)
                        .opacity(rowHovered || isDragging ? 0.92 : 0.0)
                        .animation(.easeOut(duration: 0.15), value: rowHovered)
                        .help(tr("拖拽排序", "Drag to reorder"))
                        #else
                        .opacity(isDragging ? 1.0 : 0.72)
                        #endif
                )
            } : nil
        }
        .opacity(isDragging ? 0.28 : 1.0)
        .overlay {
            if isDragging {
                queueTrackRow(item: item, idx: idx, cols: cols, active: active, isDragging: false, playedSuffix: playedSuffix, menuItems: nil, isOverlay: true) {
                    canReorder ? { _ in AnyView(gripIcon) } : nil
                }
                .background(cardShape.fill(pal.card))
                .overlay(cardShape.stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor, radius: 12, y: 6)
                .scaleEffect(1.01)
                .opacity(0.94)
                .offset(y: dragOffsetY)
                .allowsHitTesting(false)
            }
        }
        .zIndex(isDragging ? 1 : 0)
        .overlay(alignment: dropEdge ?? .top) {
            if dropEdge != nil { Capsule().fill(pal.accent).frame(height: 2.5).padding(.horizontal, 12) }
        }
    }

    private func queueTrackRow(
        item: TrackItem, idx: Int, cols: Int, active: Bool, isDragging: Bool,
        playedSuffix: String, menuItems: (@MainActor () -> [MuzikoContextItem])?, isOverlay: Bool = false,
        trailing: () -> ((Bool) -> AnyView)?
    ) -> WebStyleTrackRow {
        #if os(macOS)
        let forcedHover = !isOverlay && !isDragging && postDragHoveredIndex == idx
        #else
        let forcedHover = false
        #endif
        return WebStyleTrackRow(
            pal: pal,
            track: item,
            badgeText: "",
            onPlay: isOverlay ? {} : { player.playIndex(idx) },
            onCoverPlay: isOverlay ? nil : {
                guard draggingQueueIndex == nil else { return }
                if active { player.togglePlayPause() } else { player.playIndex(idx) }
            },
            customMenu: menuItems,
            isCompact: isCompact,
            isActiveOverride: active,
            subtitleSuffix: playedSuffix,
            isDragging: isDragging,
            forceHovered: forcedHover,
            onTapOverride: isOverlay ? nil : {
                guard draggingQueueIndex == nil else { return }
                dismissMuzikoKeyboard()
                if active && player.isPlayingOrLoading {
                    if cols == 1 { setPanel(0) }
                    else if cols == 2 { setPanel(2) }
                    else { player.togglePlayPause() }
                } else if active {
                    player.togglePlayPause()
                } else {
                    player.playIndex(idx)
                }
            },
            onHoverChange: isOverlay ? nil : { _ in
                #if os(macOS)
                if postDragHoveredIndex != nil { postDragHoveredIndex = nil }
                #endif
            },
            trailingAccessory: trailing()
        )
    }
}

private struct NowPlayingProgressSection: View {
    @EnvironmentObject private var player: PlaybackManager
    @EnvironmentObject private var timeState: PlaybackTimeState
    let pal: WebPalette
    @State private var isDraggingSlider: Bool = false
    @State private var dragTime: TimeInterval = 0

    var body: some View {
        let isLive = player.currentTrack?.isLive ?? false
        let hasDuration = timeState.duration > 0
        let maxDur = hasDuration ? timeState.duration : 1
        let shownTime = isDraggingSlider ? dragTime : timeState.currentTime
        let sliderValue = hasDuration ? min(max(shownTime, 0), maxDur) : 0

        VStack(spacing: 4) {
            if isLive {
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text(tr("LIVE 实时直播", "LIVE"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(pal.accent)
                .frame(maxWidth: .infinity, minHeight: 28)
            } else {
                Slider(
                    value: Binding(
                        get: { sliderValue },
                        set: { val in
                            isDraggingSlider = true
                            dragTime = val
                        }
                    ),
                    in: 0...maxDur,
                    onEditingChanged: { editing in
                        if !editing {
                            if hasDuration { player.seek(to: dragTime) }
                            isDraggingSlider = false
                        }
                    }
                )
                .controlSize(.small)
                .tint(pal.accent)
                .disabled(player.currentTrack == nil || !hasDuration)
                .opacity(player.currentTrack == nil ? 0.5 : 1.0)

                HStack {
                    Text(AppState.formatTime(shownTime))
                    Spacer()
                    Text(AppState.formatTime(timeState.duration))
                }
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(pal.text3)
            }
        }
    }
}

private struct NowPlayingLyricsPanel: View {
    @EnvironmentObject private var player: PlaybackManager
    @EnvironmentObject private var timeState: PlaybackTimeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pal: WebPalette
    let centered: Bool
    var bottomInset: CGFloat = 0
    var locateToken: Int = 0
    var onBackgroundTap: (() -> Void)? = nil
    @State private var lrcPauseAutoUntil: Date = .distantPast
    @State private var hoveredLyricID: Int? = nil

    var body: some View {
        let activeIdx = player.activeLyricIndex(at: timeState.currentTime)
        Group {
            if player.lyrics.isEmpty {
                lyricEmptyState
                    .padding(.bottom, bottomInset)
                    .contentShape(Rectangle())
                    .onTapGesture { onBackgroundTap?() }
            } else {
                GeometryReader { geo in
                    let vPad = min(centered ? 80 : 120, max(24, geo.size.height * 0.28))
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: centered ? .center : .leading, spacing: 14) {
                                ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { idx, line in
                                    let active = (idx == activeIdx)
                                    let near = activeIdx.map { abs(idx - $0) == 1 } ?? false
                                    let hovered = (hoveredLyricID == line.id)
                                    Text(line.text)
                                        .font(.system(size: 21, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? pal.lyricActive : (hovered ? pal.text2 : pal.text3))
                                        .opacity(active ? 1.0 : (hovered ? 0.9 : (near ? 0.7 : 0.4)))
                                        .multilineTextAlignment(centered ? .center : .leading)
                                        .frame(maxWidth: onBackgroundTap == nil ? .infinity : nil, alignment: centered ? .center : .leading)
                                        .scaleEffect(active ? 1.0 : (19.0 / 21.0), anchor: centered ? .center : .leading)
                                        .padding(.vertical, 5)
                                        .padding(.horizontal, 12)
                                        .background(hovered && !active ? pal.line : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            lrcPauseAutoUntil = .distantPast
                                            player.seek(to: line.time)
                                        }
                                        #if os(macOS)
                                        .onHover { inside in
                                            hoveredLyricID = inside ? line.id : (hoveredLyricID == line.id ? nil : hoveredLyricID)
                                        }
                                        #endif
                                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: activeIdx)
                                        .id(line.id)
                                }
                            }
                            .padding(.top, vPad)
                            .padding(.bottom, vPad + bottomInset)
                            .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .center)
                            .contentShape(Rectangle())
                            .onTapGesture { onBackgroundTap?() }
                        }
                        .muzikoScrollEdgeSoft([.top, .bottom])
                        .modifier(LyricScrollPauseModifier {
                            lrcPauseAutoUntil = Date().addingTimeInterval(4.5)
                        })
                        .onAppear {
                            if let i = activeIdx, i < player.lyrics.count {
                                proxy.scrollTo(player.lyrics[i].id, anchor: .center)
                            }
                        }
                        .onValueChange(of: player.currentTrack?.key) { _ in
                            lrcPauseAutoUntil = .distantPast
                            hoveredLyricID = nil
                        }
                        .onValueChange(of: activeIdx) { newIdx in
                            if let i = newIdx, i < player.lyrics.count, Date() >= lrcPauseAutoUntil {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                                    proxy.scrollTo(player.lyrics[i].id, anchor: .center)
                                }
                            }
                        }
                        .onValueChange(of: locateToken) { _ in
                            lrcPauseAutoUntil = .distantPast
                            if let i = activeIdx, i < player.lyrics.count {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                                    proxy.scrollTo(player.lyrics[i].id, anchor: .center)
                                }
                            } else if !player.lyrics.isEmpty {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                                    proxy.scrollTo(player.lyrics[0].id, anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var lyricEmptyState: some View {
        let cur = player.currentTrack
        let (icon, title, sub): (String, String, String) = {
            guard let cur else {
                return ("muziko.music", tr("未在播放", "Not Playing"), tr("从曲库、发现、播客或电台挑选内容开始聆听", "Pick a track, podcast, or radio station to start"))
            }
            if cur.kind == "radio" {
                let s = cur.category.isEmpty ? tr("实时音频流，无需歌词同步", "Live audio stream") : "\(cur.category) · " + tr("实时音频流，无需歌词同步", "Live audio stream")
                return ("dot.radiowaves.left.and.right", tr("网络电台直播中", "Live Radio Stream"), s)
            }
            if cur.kind == "podcast" {
                return ("mic", tr("播客收听中", "Listening to Podcast"), tr("自动记录收听进度，下次打开可断点续播", "Progress is saved automatically for resume"))
            }
            if !cur.album.isEmpty {
                return ("muziko.music", tr("暂无同步歌词", "No Synced Lyrics"), tr("专辑：\(cur.album)", "Album: \(cur.album)"))
            }
            return ("muziko.music", tr("暂无同步歌词", "No Synced Lyrics"), tr("纯音乐或当前曲目暂未收录歌词", "Instrumental or lyrics unavailable"))
        }()

        return VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(pal.card)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(pal.line, lineWidth: 1))
                MuzikoSymbolView(icon, size: 22, weight: .regular)
                    .foregroundStyle(pal.text3)
            }
            .frame(width: 56, height: 56)

            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(pal.text2)

            Text(sub)
                .font(.system(size: 13))
                .foregroundStyle(pal.text3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NowPlayingToolTile: View {
    let pal: WebPalette; let symbol: String; let label: String; let active: Bool; var height: CGFloat = 48; let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(spacing: height < 44 ? 2 : 4) {
                MuzikoSymbolView(symbol, size: 15, weight: active ? .semibold : .regular).frame(width: 18, height: 18)
                Text(label).font(.system(size: 11.5, weight: .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? pal.accent : (hovered && isEnabled ? pal.text : pal.text2))
            .frame(maxWidth: .infinity).frame(height: height)
            .background(active ? pal.accentSoft : (hovered && isEnabled ? pal.cardHover : pal.card), in: shape)
            .overlay(shape.stroke(active ? pal.accent.opacity(0.32) : (hovered && isEnabled ? pal.lineStrong : pal.line), lineWidth: 1))
            .opacity(isEnabled ? 1.0 : 0.38)
            .contentShape(shape)
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

internal struct PlayPulseModifier: ViewModifier {
    let active: Bool
    let color: Color

    func body(content: Content) -> some View {
        content.background { if active { PlayPulseRing(color: color) } }
    }

    private struct PlayPulseRing: View {
        let color: Color
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var pulse = false
        var body: some View {
            Circle()
                .stroke(color, lineWidth: 2.5)
                .scaleEffect(reduceMotion ? 1.12 : (pulse ? 1.42 : 1.0))
                .opacity(reduceMotion ? 0.45 : (pulse ? 0 : 0.6))
                .allowsHitTesting(false)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeOut(duration: 0.95).repeatForever(autoreverses: false)) { pulse = true }
                }
        }
    }
}


private struct LyricScrollPauseModifier: ViewModifier {
    let onManualScroll: () -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .background(MacLyricScrollWheelObserver(onScroll: onManualScroll))
            .simultaneousGesture(
                DragGesture(minimumDistance: 4).onChanged { _ in onManualScroll() }
            )
        #else
        content.simultaneousGesture(
            DragGesture(minimumDistance: 4).onChanged { _ in onManualScroll() }
        )
        #endif
    }
}

#if os(macOS)
private struct MacLyricScrollWheelObserver: NSViewRepresentable {
    let onScroll: () -> Void

    @MainActor
    final class Coordinator {
        var onScroll: () -> Void
        private nonisolated(unsafe) var monitor: Any? = nil
        weak var hostView: NSView?
        init(onScroll: @escaping () -> Void) { self.onScroll = onScroll }
        deinit {
            if let m = monitor { NSEvent.removeMonitor(m) }
        }
        func start(for view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let v = self.hostView, let w = v.window, event.window === w else { return }
                    let pt = v.convert(event.locationInWindow, from: nil)
                    if v.bounds.contains(pt) {
                        self.onScroll()
                    }
                }
                return event
            }
        }
        func stop() {
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScroll: onScroll) }
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.start(for: v)
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onScroll = onScroll
        context.coordinator.start(for: nsView)
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }
}
#endif

@MainActor
func trackContextMenuItems(
    state: AppState,
    track: TrackItem,
    onPlay: @escaping () -> Void,
    onPlayNext: (() -> Void)? = nil,
    onShowAddToPlaylist: @escaping () -> Void,
    onShowTrackInfo: @escaping () -> Void,
    destructiveTitle: String? = nil,
    destructiveSymbol: String = "trash",
    onDestructive: (() -> Void)? = nil
) -> [MuzikoContextItem] {
    let isFav = state.isFavorite(track)
    let favLabel = track.kind == "radio" ? tr("收藏电台", "Like") : tr("加入收藏", "Like")
    var items: [MuzikoContextItem] = [
        MuzikoContextItem(title: tr("立即播放", "Play"), symbol: "play.fill", action: onPlay)
    ]
    if let onPlayNext {
        items.append(MuzikoContextItem(title: tr("下一首播", "Next"), symbol: "plus", action: onPlayNext))
    }
    items.append(MuzikoContextItem(title: isFav ? tr("取消收藏", "Unlike") : favLabel, symbol: isFav ? "heart.fill" : "heart") {
        Task { await state.toggleFavorite(track) }
    })
    if track.kind != "radio" {
        items.append(MuzikoContextItem(title: tr("加入歌单", "Playlist"), symbol: "text.badge.plus", action: onShowAddToPlaylist))
    }
    if state.features.canWriteLibrary && track.isDownloadable {
        items.append(MuzikoContextItem(title: track.kind == "podcast" ? tr("下载单集", "Download") : tr("下载歌曲", "Download"), symbol: "arrow.down.to.line") {
            state.enqueueDownloads([track])
        })
    }
    items.append(.divider())
    items.append(MuzikoContextItem(title: tr("曲目详情", "Info"), symbol: "info.circle", action: onShowTrackInfo))
    #if os(macOS)
    let localURL: URL? = track.key.hasPrefix("localfile:")
        ? URL(fileURLWithPath: String(track.key.dropFirst(10)))
        : (!track.localFile.isEmpty && !state.config.localMusicDir.isEmpty ? URL(fileURLWithPath: state.config.localMusicDir).appendingPathComponent(track.localFile) : nil)
    if let url = localURL, FileManager.default.fileExists(atPath: url.path) {
        items.append(MuzikoContextItem(title: tr("访达显示", "Finder"), symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        })
    }
    #endif
    if let destructiveTitle, let onDestructive {
        items.append(.divider())
        items.append(MuzikoContextItem(title: destructiveTitle, symbol: destructiveSymbol, isDestructive: true, action: onDestructive))
    }
    return items
}

#if os(iOS)
extension View {
    func muzikoTrackModals(pal: WebPalette, addToPlaylistTrack: Binding<TrackItem?>, trackInfoTarget: Binding<TrackItem?>) -> some View {
        modifier(MuzikoTrackModalsModifier(pal: pal, addToPlaylistTrack: addToPlaylistTrack, trackInfoTarget: trackInfoTarget))
    }
}

private struct MuzikoTrackModalsModifier: ViewModifier {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    let pal: WebPalette
    @Binding var addToPlaylistTrack: TrackItem?
    @Binding var trackInfoTarget: TrackItem?

    func body(content: Content) -> some View {
        content
            .sheet(item: $addToPlaylistTrack) { track in
                AddToPlaylistModal(pal: pal, track: track, onClose: { addToPlaylistTrack = nil })
                    .environmentObject(state)
            }
            .sheet(item: $trackInfoTarget) { track in
                TrackInfoSheet(
                    pal: pal,
                    track: track,
                    playbackURL: player.currentTrack?.key == track.key ? player.currentPlaybackURL : "",
                    isProxied: player.currentTrack?.key == track.key && player.isProxied,
                    quality: player.currentTrack?.key == track.key ? player.audioQuality : nil,
                    onCopy: { state.showToast(tr("已复制", "Copied")) },
                    onClose: { trackInfoTarget = nil }
                )
                .environmentObject(state)
                .preferredColorScheme(state.resolvedPreferredColorScheme)
                .tint(pal.accent)
            }
    }
}
#endif

// MARK: - Add To Playlist Modal (Web #playlistModal add-mode counterpart)

struct AddToPlaylistModal: View {
    @EnvironmentObject private var state: AppState

    let pal: WebPalette
    let track: TrackItem?
    var onBusyChange: ((Bool) -> Void)? = nil
    var onCreated: ((PlaylistInfo) -> Void)? = nil
    let onClose: () -> Void

    @State private var newName: String = ""
    @State private var isSubmitting: Bool = false
    @FocusState private var isNameFocused: Bool
    #if os(macOS)
    @State private var hoveredPlaylistID: String? = nil
    #endif

    private var promptText: String {
        guard let track else {
            return tr("输入新歌单名称", "Enter a new playlist name")
        }
        return state.playlists.isEmpty
            ? tr("输入新歌单名称，创建并将「\(track.title)」加入", "Enter a playlist name to create and add \"\(track.title)\"")
            : tr("选择已有歌单，或输入新名称创建并将「\(track.title)」加入", "Pick a playlist or enter a name to add \"\(track.title)\"")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            MuzikoModalHeader(title: track == nil ? tr("新建歌单", "New Playlist") : tr("加入歌单", "Add to Playlist"), pal: pal, closeDisabled: isSubmitting, onClose: { if !isSubmitting { onClose() } })
            #endif

            Text(promptText)
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            if let track, !state.playlists.isEmpty {
                MuzikoAutoScroll(bleed: 22) {
                    VStack(spacing: 6) {
                        ForEach(state.playlists) { pl in
                            #if os(macOS)
                            let isHovered = (hoveredPlaylistID == pl.id)
                            let rowBg = isHovered ? pal.cardHover : pal.bg
                            let rowBorder = isHovered ? pal.lineStrong : pal.line
                            #else
                            let rowBg = pal.bg
                            let rowBorder = pal.line
                            #endif
                            Button {
                                isSubmitting = true
                                Task {
                                    await state.addToPlaylist(playlistID: pl.id, track: track)
                                    isSubmitting = false
                                    onClose()
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.name)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(pal.text)
                                            .lineLimit(1)
                                        Text(tr("\(pl.items.count) 首曲目", "\(pl.items.count) tracks"))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(pal.text3)
                                    }
                                    Spacer()
                                    Text(tr("加入", "Add"))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(pal.accent)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(rowBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(rowBorder, lineWidth: 1))
                                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isSubmitting)
                            #if os(macOS)
                            .onHover { hoveredPlaylistID = $0 ? pl.id : (hoveredPlaylistID == pl.id ? nil : hoveredPlaylistID) }
                            #endif
                        }
                    }
                }
                #if os(iOS)
                .frame(maxHeight: 200)
                #endif
            }

            let canCreate = !isSubmitting && !newName.isEmpty
            TextField(track == nil ? tr("歌单名称", "Playlist name") : tr("新歌单名称", "New playlist name"), text: $newName)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(pal.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .allowsHitTesting(!isSubmitting)
                .simultaneousGesture(TapGesture().onEnded { if !isSubmitting { isNameFocused = true } })
                .focused($isNameFocused)
                .onSubmit { createAndAdd() }

            HStack(spacing: 8) {
                Spacer()
                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md) {
                    if !isSubmitting { onClose() }
                }
                .disabled(isSubmitting)
                MuzikoBtn(track == nil ? tr("创建", "Create") : tr("新建并加入", "Create & Add"), pal: pal, variant: .primary, size: .md) { createAndAdd() }
                    .disabled(!canCreate)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .muzikoModalCard(pal: pal, state: state)
        .interactiveDismissDisabled(isSubmitting)
        .onValueChange(of: isSubmitting) { onBusyChange?($0) }
        .onAppear {
            #if os(macOS)
            DispatchQueue.main.async { isNameFocused = true }
            #else
            if track == nil || state.playlists.isEmpty {
                DispatchQueue.main.async { isNameFocused = true }
            }
            #endif
        }
    }

    private func createAndAdd() {
        let name = newName
        guard !name.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        Task {
            if let created = await state.createPlaylist(name: name) {
                if let track {
                    await state.addToPlaylist(playlistID: created.id, track: track)
                }
                onCreated?(created)
            }
            isSubmitting = false
            onClose()
        }
    }
}

#if os(iOS)
private struct iOSAirPlayRoutePicker: UIViewRepresentable {
    let tint: Color
    let activeTint: Color

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.backgroundColor = .clear
        view.tintColor = UIColor(tint)
        view.activeTintColor = UIColor(activeTint)
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = UIColor(tint)
        uiView.activeTintColor = UIColor(activeTint)
    }
}
#endif

struct TrackInfoSheet: View {
    let pal: WebPalette
    let track: TrackItem
    var playbackURL: String = ""
    var isProxied: Bool = false
    var quality: AudioQuality? = nil
    let onCopy: () -> Void
    let onClose: () -> Void

    @State private var resolvedOriginURL: String = ""

    private var rows: [(label: String, value: String, copyable: Bool, middleTruncate: Bool)] {
        var out: [(String, String, Bool, Bool)] = [(tr("曲目标题", "Title"), track.title, true, false)]
        if !track.artist.isEmpty { out.append((tr("歌手频道", "Artist"), track.artist, true, false)) }
        if !track.album.isEmpty { out.append((tr("所属专辑", "Album"), track.album, true, false)) }
        let kindLabel: String = {
            switch track.kind {
            case "library": return tr("曲库", "Library")
            case "online": return tr("发现", "Discover")
            case "podcast": return tr("播客", "Podcast")
            case "radio": return tr("电台", "Radio")
            default: return track.kind
            }
        }()
        let srcLabel = track.source.isEmpty ? "" : "\(TrackItem.providerName(track.source)) (\(track.source))"
        out.append((tr("来源类型", "Source"), srcLabel.isEmpty ? kindLabel : "\(kindLabel) · \(srcLabel)", false, false))
        if !track.rid.isEmpty { out.append((tr("曲目编号", "Item ID"), track.rid, true, false)) }
        if !track.dir.isEmpty { out.append((tr("曲库目录", "Folder"), track.dir, true, true)) }
        if !track.vipTag.isEmpty { out.append((tr("会员标识", "Access"), track.vipTag, false, false)) }
        var tech: [String] = []
        if let quality, track.kind == "online" { tech.append(quality.label) }
        if !track.codec.isEmpty { tech.append(track.codec.uppercased()) }
        if track.bitrate > 0 { tech.append("\(track.bitrate) kbps") }
        if isProxied { tech.append(tr("代理", "Proxy")) }
        if !tech.isEmpty { out.append((tr("音频参数", "Audio"), tech.joined(separator: " · "), false, false)) }
        if !track.duration.isEmpty { out.append((tr("曲目时长", "Length"), track.duration, false, false)) }
        if !track.pubDate.isEmpty { out.append((tr("发布时间", "Date"), track.pubDate, false, false)) }
        if !track.country.isEmpty {
            let region = TrackItem.regionDisplayName(track.country, isRadio: track.kind == "radio")
            let display = region == track.country ? region : "\(region) (\(track.country.uppercased()))"
            out.append((tr("国家地区", "Region"), display, false, false))
        }
        if !track.category.isEmpty { out.append((tr("所属分类", "Genre"), track.category, false, false)) }
        if !track.tags.isEmpty { out.append((tr("曲目标签", "Tags"), track.tags, false, false)) }
        if !track.localFile.isEmpty { out.append((tr("本地路径", "File"), track.localFile, true, true)) }
        var seenURLs = Set<String>()
        if !playbackURL.isEmpty {
            seenURLs.insert(playbackURL)
            out.append((isProxied ? tr("代理地址", "Proxy") : tr("播放地址", "Stream"), playbackURL, true, true))
        }
        let resolvedOrigin = !resolvedOriginURL.isEmpty ? resolvedOriginURL : track.url
        if !resolvedOrigin.isEmpty && seenURLs.insert(resolvedOrigin).inserted {
            out.append((tr("原始地址", "Origin"), resolvedOrigin, true, true))
        }
        if !track.url.isEmpty && seenURLs.insert(track.url).inserted {
            out.append((tr("曲目地址", "Track"), track.url, true, true))
        }
        if !track.directUrl.isEmpty && seenURLs.insert(track.directUrl).inserted {
            out.append((tr("直链地址", "Direct"), track.directUrl, true, true))
        }
        if !track.rawUrl.isEmpty && seenURLs.insert(track.rawUrl).inserted {
            out.append((tr("来源地址", "Link"), track.rawUrl, true, true))
        }
        if !track.pic.isEmpty { out.append((tr("封面链接", "Cover"), track.pic, true, true)) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            MuzikoModalHeader(title: tr("曲目详情", "Track Info"), pal: pal, onClose: onClose)
            #endif
            MuzikoAutoScroll {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        if idx > 0 { Rectangle().fill(pal.line).frame(height: 0.75) }
                        HStack(alignment: .center, spacing: 10) {
                            Text(row.label)
                                .font(.system(size: 12.5))
                                .foregroundStyle(pal.text3)
                                .fixedSize()
                            Spacer(minLength: 8)
                            let valText = Text(row.value)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(pal.text)
                                .lineLimit(1)
                                .truncationMode(row.middleTruncate ? .middle : .tail)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            if row.copyable {
                                Button { copyText(row.value) } label: { valText }
                                    .buttonStyle(.plain)
                                    #if os(macOS)
                                    .help(tr("点击复制：", "Click to copy: ") + row.value)
                                    #endif
                            } else {
                                valText
                                    #if os(macOS)
                                    .help(row.value)
                                    #endif
                            }
                        }
                        .frame(minHeight: 36)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack {
                Spacer()
                MuzikoBtn(tr("复制全部", "Copy All"), pal: pal, variant: .secondary, size: .md, icon: "doc.on.doc") {
                    copyText(rows.map { "\($0.label): \($0.value)" }.joined(separator: "\n"))
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(pal.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card.ignoresSafeArea())
        #endif
        .task(id: track.key) {
            guard isProxied, track.kind == "online", !track.source.isEmpty, !track.rid.isEmpty, resolvedOriginURL.isEmpty else { return }
            let args: [String: Any] = [
                "kind": "online",
                "source": track.source,
                "rid": track.rid,
                "quality": (quality ?? .high).rawValue
            ]
            if let obj = try? await EmbeddedCoreManager.shared.invokeAsync("url", args),
               let raw = obj["url"] as? String, !raw.isEmpty, raw != playbackURL {
                resolvedOriginURL = raw
            }
        }
    }

    private func copyText(_ text: String) {
        copyToClipboard(text)
        onCopy()
    }
}


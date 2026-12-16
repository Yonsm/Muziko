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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedPanel: Int
    @State private var showLyricsInCover: Bool
    @State private var addToPlaylistTrack: TrackItem? = nil
    @State private var trackInfoTarget: TrackItem? = nil
    @State private var deletingTrack: TrackItem? = nil
    @State private var showSaveQueueAlert: Bool = false
    @State private var saveQueueName: String = ""
    @State private var podcastUnplayedOnly: Bool = false
    @State private var draggingQueueIndex: Int? = nil
    @State private var hoveredQueueIndex: Int? = nil
    @State private var dragTargetIndex: Int? = nil
    @State private var dragOffsetY: CGFloat = 0
    @State private var dragScrollDelta: Int = 0
    @State private var dragAutoScrollDir: Int = 0
    @State private var dragAutoScrollTask: Task<Void, Never>? = nil
    #if os(macOS)
    @State private var playBtnHovered: Bool = false
    #endif

    private let initialPanel: Int
    @State private var queueLocateToken: Int = 0
    @State private var queueTopToken: Int = 0
    private let onClose: (() -> Void)?
    private let onPanelChange: ((Int) -> Void)?

    public init(initialPanel: Int = 0, onClose: (() -> Void)? = nil, onPanelChange: ((Int) -> Void)? = nil) {
        self.initialPanel = initialPanel
        _selectedPanel = State(initialValue: initialPanel == 1 ? 1 : 0)
        _showLyricsInCover = State(initialValue: initialPanel == 2)
        self.onClose = onClose
        self.onPanelChange = onPanelChange
    }

    private func closeSheet() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var pal: WebPalette {
        state.palette(for: colorScheme)
    }

    private var sheetBackground: LinearGradient {
        LinearGradient(
            colors: [pal.card, pal.bg],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func sheetContent(size: CGSize) -> some View {
        let isNarrow = size.width < 720
        VStack(spacing: 0) {
            sheetTopBar
                .layoutPriority(1)
            if selectedPanel == 1 {
                queueBody(isNarrow: isNarrow).clipped()
            } else {
                nowPlayingBody(isNarrow: isNarrow, size: size).clipped()
            }
        }
    }

    public var body: some View {
        ZStack {
            sheetBackground.ignoresSafeArea()
            GeometryReader { geo in
                sheetContent(size: geo.size)
            }
        }
        #if os(iOS)
        .overlay(alignment: .top) {
            MuzikoDownloadOverlay(pal: pal, topPadding: 54)
        }
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            if !(player.currentTrack?.supportsLyrics ?? false) { showLyricsInCover = false }
        }
        .onValueChange(of: initialPanel) { next in
            let p = next == 1 ? 1 : 0
            if selectedPanel != p { selectedPanel = p }
            if next == 2 { showLyricsInCover = player.currentTrack?.supportsLyrics ?? false }
        }
        .onValueChange(of: selectedPanel) { onPanelChange?($0) }
        .onValueChange(of: player.currentTrack?.key) { _ in
            if !(player.currentTrack?.supportsLyrics ?? false) { showLyricsInCover = false }
        }
        #if os(iOS)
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
        #else
        .onValueChange(of: addToPlaylistTrack?.id) { _ in
            guard let track = addToPlaylistTrack else { return }
            addToPlaylistTrack = nil
            let h: CGFloat = state.playlists.isEmpty ? 200 : min(420, 210 + CGFloat(state.playlists.count) * 58)
            MacDialogHost.shared.present(id: "add_playlist", title: tr("加入歌单", "Add to Playlist"), width: 420, height: h, centered: true) { close in
                AddToPlaylistModal(pal: pal, track: track, onClose: close).environmentObject(state)
            }
        }
        .onValueChange(of: trackInfoTarget?.id) { _ in
            guard let track = trackInfoTarget else { return }
            trackInfoTarget = nil
            MacDialogHost.shared.present(id: "track_info", title: tr("曲目详情", "Track Info"), width: 500, height: 520, centered: true) { close in
                TrackInfoSheet(
                    pal: pal,
                    track: track,
                    playbackURL: player.currentTrack?.key == track.key ? player.currentPlaybackURL : "",
                    isProxied: player.currentTrack?.key == track.key && player.isProxied,
                    quality: player.currentTrack?.key == track.key ? player.audioQuality : nil,
                    onCopy: { state.showToast(tr("已复制", "Copied")) },
                    onClose: close
                )
                .environmentObject(state)
                .preferredColorScheme(state.resolvedPreferredColorScheme)
                .tint(pal.accent)
            }
        }
        #endif
        .alert(tr("删除曲目", "Delete Track"), isPresented: Binding(get: { deletingTrack != nil }, set: { if !$0 { deletingTrack = nil } }), presenting: deletingTrack) { track in
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("删除", "Delete"), role: .destructive) { Task { await state.deleteLocalTrack(track) } }
        } message: { track in
            Text(tr("确定永久删除「\(track.title)」？此操作不可撤销。", "Permanently delete \"\(track.title)\"? This cannot be undone."))
        }
        .alert(tr("存为歌单", "Save as Playlist"), isPresented: $showSaveQueueAlert) {
            TextField(tr("歌单名称", "Playlist name"), text: $saveQueueName)
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("保存", "Save")) {
                let name = saveQueueName
                let tracks = player.queue.filter { $0.kind != "radio" && $0.kind != "podcast" }
                Task { await state.saveTracksAsPlaylist(name: name, tracks: tracks) }
            }
        } message: {
            Text(tr("将当前队列中的音乐曲目存为新歌单", "Save music tracks from the current queue as a new playlist"))
        }
    }

    // MARK: - Top Bar (.sheet-top)

    private var queueTabLabel: String {
        let total = player.queue.count
        let count = (total > 0 && player.currentIndex >= 0 && player.currentIndex < total) ? "\(player.currentIndex + 1)/\(total)" : "\(total)"
        return tr("队列 (\(count))", "Queue (\(count))")
    }

    private func queueMenuItems() -> [MuzikoContextItem] {
        guard !player.queue.isEmpty else { return [] }
        var items: [MuzikoContextItem] = []
        let podFeed = queuePodcastFeed
        if let podFeed {
            let playedKeys = state.playedEpisodeKeys()
            let hasMix = podcastUnplayedOnly || (player.queue.contains(where: { $0.kind == "podcast" && playedKeys.contains($0.key) }) && player.queue.contains(where: { $0.kind == "podcast" && !playedKeys.contains($0.key) }))
            if hasMix {
                items.append(MuzikoContextItem(title: podcastUnplayedOnly ? tr("显示全部", "Show All") : tr("只看未听", "Unheard Only"), symbol: "mic") {
                    podcastUnplayedOnly.toggle()
                })
            }
            let subbed = state.isPodcastSubscribed(podFeed)
            items.append(MuzikoContextItem(title: subbed ? tr("取消订阅", "Unfollow") : tr("订阅频道", "Follow Show"), symbol: subbed ? "heart.fill" : "heart") {
                _ = state.togglePodcastSub(podFeed)
            })
        } else if player.queue.contains(where: { $0.kind != "radio" && $0.kind != "podcast" }) {
            items.append(MuzikoContextItem(title: tr("存为歌单", "Save Playlist"), symbol: "text.badge.plus") {
                saveQueueName = state.suggestedQueuePlaylistName
                showSaveQueueAlert = true
            })
        }
        if state.features.canWriteLibrary && player.queue.contains(where: \.isDownloadable) {
            items.append(MuzikoContextItem(title: tr("下载全部", "Download"), symbol: "arrow.down.to.line") {
                state.enqueueDownloads(player.queue)
            })
        }
        if !items.isEmpty && (player.currentIndex >= 0 || player.queue.count >= 2) { items.append(.divider()) }
        if player.currentIndex >= 0 {
            items.append(MuzikoContextItem(title: tr("定位当前", "Locate Track"), symbol: "play.fill") {
                queueLocateToken += 1
            })
        }
        if player.queue.count >= 2 {
            items.append(MuzikoContextItem(title: tr("打乱队列", "Shuffle Queue"), symbol: "shuffle") {
                if player.shuffleQueue() {
                    state.queueSortMode = ""
                    state.showToast(tr("已随机打乱待播队列", "Queue shuffled"))
                    queueTopToken += 1
                }
            })
            items.append(MuzikoContextItem(title: state.sortLabel(for: state.queueSortMode), symbol: "arrow.up.arrow.down") {
                if state.cycleQueueSort() {
                    state.showToast(state.sortLabel(for: state.queueSortMode))
                    queueLocateToken += 1
                }
            })
        }
        if !items.isEmpty { items.append(.divider()) }
        items.append(MuzikoContextItem(title: tr("清空队列", "Clear Queue"), symbol: "trash", isDestructive: true) {
            state.activeQueueTitle = ""; state.queueSortMode = ""; player.clearQueue()
            state.showToast(tr("已清空播放队列", "Queue cleared"))
        })
        return items
    }

    private var sheetTopBar: some View {
        MuzikoModalHeader(pal: pal, backLabel: tr("返回", "Back"), onClose: { closeSheet() }) {
            MuzikoSegmentBar(items: [
                (tr("播放中", "Playing"), selectedPanel == 0, {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if selectedPanel == 0 { showLyricsInCover = false }
                        selectedPanel = 0
                    }
                }),
                (queueTabLabel, selectedPanel == 1, {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 1 }
                })
            ], pal: pal)
        } trailing: {
            if selectedPanel == 1 && !player.queue.isEmpty {
                MuzikoMenuButton(pal: pal, help: tr("队列操作", "Queue actions")) { queueMenuItems() }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .zIndex(10)
    }

    // MARK: - Tab 0: 播放 (.np-grid)

    @ViewBuilder
    private func nowPlayingBody(isNarrow: Bool, size: CGSize) -> some View {
        #if os(macOS)
        let showVol = !isNarrow
        let heightReserve: CGFloat = isNarrow ? 340 : 380
        #else
        let showVol = false
        let heightReserve: CGFloat = size.height < 700 ? 305 : 340
        #endif
        let canLyric = player.currentTrack?.supportsLyrics ?? false
        let toggleLyrics: (() -> Void)? = canLyric ? { withAnimation(.easeInOut(duration: 0.16)) { showLyricsInCover.toggle() } } : nil
        let isShortLandscape = !isNarrow && size.height < 480
        if isShortLandscape {
            let leftW = min(340, max(260, size.width * 0.46))
            let coverSide = min(240, max(130, size.height - 84), max(130, size.width - leftW - 76))
            HStack(alignment: .center, spacing: 24) {
                npControlsColumn(showVolume: showVol, topPad: 0)
                    .frame(width: leftW)
                coverLyricsStage(coverSize: coverSide, lyricsInCover: canLyric && showLyricsInCover, onToggleLyrics: toggleLyrics)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !isNarrow {
            let wideCover = min(276, max(148, size.height - heightReserve))
            let wideFallback = HStack(alignment: .center, spacing: 28) {
                npLeftColumn(coverSize: wideCover, showVolume: showVol, lyricsInCover: false)
                    .frame(width: min(340, max(270, size.width * 0.44)))
                NowPlayingLyricsPanel(pal: pal, centered: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(iOS) && compiler(>=6.4)
            if #available(iOS 27.1, *) {
                ArrangementView {
                    npLeftColumn(coverSize: wideCover, showVolume: showVol, lyricsInCover: false)
                        .frame(maxWidth: 360, maxHeight: .infinity)
                        .padding(.horizontal, 16)
                } secondary: {
                    NowPlayingLyricsPanel(pal: pal, centered: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 12)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                wideFallback
            }
            #else
            wideFallback
            #endif
        } else {
            let coverSide = min(304, size.width * 0.76, max(120, size.height - heightReserve))
            npLeftColumn(
                coverSize: coverSide,
                showVolume: showVol,
                lyricsInCover: canLyric && showLyricsInCover,
                onToggleLyrics: toggleLyrics
            )
            .frame(maxWidth: 380, maxHeight: .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func coverLyricsStage(coverSize: CGFloat, lyricsInCover: Bool, onToggleLyrics: (() -> Void)? = nil) -> some View {
        ZStack {
            if lyricsInCover {
                NowPlayingLyricsPanel(pal: pal, centered: true, onBackgroundTap: onToggleLyrics)
            } else {
                let art = largeArtwork(size: coverSize)
                if let onToggleLyrics {
                    art.onTapGesture(perform: onToggleLyrics)
                } else {
                    art
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func npControlsColumn(showVolume: Bool, topPad: CGFloat = 12) -> some View {
        VStack(spacing: 0) {
            trackHeaderBlock
                .padding(.top, topPad)
            NowPlayingProgressSection(pal: pal)
                .padding(.top, 8)
            transportControls
                .padding(.top, 6)
            toolTilesGrid
                .padding(.top, 10)
            if showVolume {
                volumeBar
                    .padding(.top, 8)
            }
        }
    }

    private func npLeftColumn(coverSize: CGFloat, showVolume: Bool, lyricsInCover: Bool, onToggleLyrics: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            coverLyricsStage(coverSize: coverSize, lyricsInCover: lyricsInCover, onToggleLyrics: onToggleLyrics)
            npControlsColumn(showVolume: showVolume)
        }
    }

    private func largeArtwork(size: CGFloat) -> some View {
        ZStack {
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
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(pal.line, lineWidth: 1)
        )
        .shadow(color: pal.dockShadow, radius: 22, y: 10)
        .shadow(color: pal.accent.opacity(pal.theme.isDark ? 0.16 : 0.08), radius: 32, y: 6)
        .scaleEffect(player.isPlayingOrLoading ? 1.0 : 0.94)
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.36), value: player.isPlayingOrLoading)
    }

    private var artworkFallback: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(player.currentTrack?.placeholderSymbol ?? "muziko.music", size: 56, weight: .light)
                .foregroundStyle(pal.text3)
        }
    }

    // MARK: - Head Info + Meta Tags + Download & Favorite (.np-head)

    private var trackHeaderBlock: some View {
        let track = player.currentTrack
        let isFav = track.map { state.isFavorite($0) } ?? false
        let canDownload = state.features.canWriteLibrary && (track?.isDownloadable ?? false)
        let canDeleteLocal = !canDownload && state.features.canWriteLibrary && track?.kind == "library" && !(track?.localFile.isEmpty ?? true)
        let tags = metaTags(for: track)

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track?.title ?? tr("未在播放", "Not Playing"))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)

                Text(track.map { $0.playerSubtitle + (player.isProxied ? " · " + tr("代理", "Proxy") : "") } ?? tr("选择曲目、播客或电台开始聆听", "Pick a track, podcast, or radio station"))
                    .font(.system(size: 13))
                    .foregroundStyle(pal.text2)
                    .lineLimit(1)
                    .frame(height: 18, alignment: .leading)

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
                .padding(.top, 5)
                .frame(minHeight: 20, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                #if os(iOS)
                iOSAirPlayRoutePicker(tint: pal.text3, activeTint: pal.accent)
                    .frame(width: 34, height: 34)
                #endif

                if let track, canDownload {
                    MuzikoIconBtn("arrow.down.to.line", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                        state.enqueueDownloads([track])
                    }
                    #if os(macOS)
                    .help(tr("下载当前曲目到曲库", "Download current track to library"))
                    #endif
                } else if let track, canDeleteLocal {
                    MuzikoIconBtn("trash", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                        deletingTrack = track
                    }
                    #if os(macOS)
                    .help(tr("从曲库删除", "Delete from library"))
                    #endif
                }

                MuzikoIconBtn("info.circle", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                    if let track { trackInfoTarget = track }
                }
                .disabled(track == nil)
                #if os(macOS)
                .help(tr("曲目详情与链接", "Track Info & Links"))
                #endif

                if track == nil || state.canFavorite(track!) {
                    MuzikoIconBtn(isFav ? "heart.fill" : "heart", pal: pal, size: 38, iconSize: 17, active: isFav, tint: pal.text3) {
                        if let track { Task { await state.toggleFavorite(track) } }
                    }
                    .disabled(track == nil)
                    #if os(macOS)
                    .help(isFav ? tr("取消收藏", "Remove favorite") : tr("收藏", "Favorite"))
                    #endif
                }
            }
        }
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
            tags.append(tr("本地曲库", "Local"))
            if !item.dir.isEmpty { tags.append(item.dir) }
        } else {
            let src = !item.source.isEmpty ? TrackItem.providerName(item.source) : tr("音乐", "Music")
            tags.append(src)
            tags.append(player.audioQuality.label)
            if !item.vipTag.isEmpty { tags.append(item.vipTag) }
        }
        return Array(tags.prefix(3))
    }


    // MARK: - Primary Transport Controls (.np-controls)

    private var transportControls: some View {
        let hasQueue = !player.queue.isEmpty
        let hasTrack = player.currentTrack != nil
        return HStack(spacing: 24) {
            MuzikoIconBtn("backward.end.fill", pal: pal, size: 38, iconSize: 20, weight: .semibold) {
                player.previous()
            }
            .disabled(!hasQueue)
            #if os(macOS)
            .help(tr("上一首", "Previous"))
            #endif

            Button {
                player.togglePlayPause()
            } label: {
                let activePlay = player.isPlayingOrLoading
                #if os(macOS)
                let pHov = (hasTrack && playBtnHovered)
                #endif
                ZStack {
                    Circle()
                        .fill(pal.accent)
                        #if os(macOS)
                        .overlay(Circle().fill(Color.white.opacity(pHov ? 0.16 : 0)))
                        #endif
                        .frame(width: 52, height: 52)
                        #if os(macOS)
                        .shadow(color: pal.accent.opacity(hasTrack ? (pHov ? 0.40 : 0.28) : 0.0), radius: pHov ? 13 : 10, y: 4)
                        #else
                        .shadow(color: pal.accent.opacity(hasTrack ? 0.28 : 0.0), radius: 10, y: 4)
                        #endif
                        .modifier(PlayPulseModifier(active: player.isBuffering, color: pal.accent))
                    MuzikoSymbolView(activePlay ? "pause.fill" : "play.fill", size: 24)
                        .foregroundStyle(pal.accentFg)
                }
                .frame(width: 54, height: 54)
            }
            .buttonStyle(.muzikoIcon)
            .opacity(hasTrack ? 1.0 : 0.38)
            .disabled(!hasTrack)
            #if os(macOS)
            .focusEffectDisabled()
            .onHover { playBtnHovered = $0 }
            .help(tr("播放 / 暂停", "Play / Pause"))
            #endif

            MuzikoIconBtn("forward.end.fill", pal: pal, size: 38, iconSize: 20, weight: .semibold) {
                player.next(userInitiated: true)
            }
            .disabled(!hasQueue)
            #if os(macOS)
            .help(tr("下一首", "Next"))
            #endif
        }
    }

    // MARK: - 4-Tile Tool Grid (.np-tools: 循环模式 / 播放倍速 / 睡眠定时 / 加入歌单)

    private var toolTilesGrid: some View {
        let isLive = player.currentTrack?.isLive ?? false
        let modeActive = (player.playMode != .list)
        let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
        let speedLabel = isLive
            ? "1.0x"
            : ((player.playbackRate.truncatingRemainder(dividingBy: 1) == 0)
                ? String(format: "%.1fx", player.playbackRate)
                : String(format: "%gx", player.playbackRate))

        return HStack(spacing: 8) {
            toolTileButton(
                symbol: player.playMode.sfSymbol,
                label: player.playMode.label,
                active: modeActive,
                helpText: tr("切换播放模式", "Switch playback mode")
            ) {
                _ = player.cyclePlayMode()
            }

            toolTileButton(
                symbol: "gauge.with.needle",
                label: speedLabel,
                active: speedActive,
                disabled: isLive,
                helpText: isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("切换播放倍速", "Switch playback speed")
            ) {
                guard !isLive else { return }
                _ = player.cyclePlaybackRate()
            }

            if player.sleepTimerMinutes > 0, let end = player.sleepTimerEndDate {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                    sleepTimerTile(label: remaining > 0 ? AppState.formatTime(TimeInterval(remaining)) : tr("睡眠定时", "Sleep"), active: remaining > 0)
                }
            } else {
                sleepTimerTile(label: tr("睡眠定时", "Sleep"), active: false)
            }

            let canAddPl = player.currentTrack.map { $0.kind != "radio" } ?? false
            if player.currentTrack == nil || canAddPl {
                toolTileButton(
                    symbol: "playlist.add",
                    label: tr("加入歌单", "Playlist"),
                    active: false,
                    disabled: !canAddPl,
                    helpText: tr("添加到自定义歌单", "Add to playlist")
                ) {
                    if let cur = player.currentTrack { addToPlaylistTrack = cur }
                    else { state.showToast(tr("当前未在播放", "Not playing")) }
                }
            }
        }
    }

    private func sleepTimerTile(label: String, active: Bool) -> some View {
        toolTileButton(symbol: "moon.zzz", label: label, active: active, helpText: tr("设置睡眠定时", "Sleep timer")) {
            _ = player.cycleSleepTimer()
        }
    }

    private func toolTileButton(
        symbol: String,
        label: String,
        active: Bool,
        disabled: Bool = false,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        NowPlayingToolTile(pal: pal, symbol: symbol, label: label, active: active, action: action)
            .disabled(disabled)
            .transaction { $0.animation = nil }
            #if os(macOS)
            .help(helpText)
            #endif
    }

    // MARK: - Volume Bar (.np-vol)

    private var volumeBar: some View {
        let muted = player.volume <= 0.01
        return HStack(spacing: 8) {
            MuzikoIconBtn(muted ? "speaker.slash" : "speaker.wave.2", pal: pal, size: 28, iconSize: 14, active: muted, tint: pal.text3) {
                player.toggleMute()
            }
            #if os(macOS)
            .help(muted ? tr("取消静音", "Unmute") : tr("静音", "Mute"))
            #endif

            Slider(value: $player.volume, in: 0...1)
                .controlSize(.mini)
                .tint(pal.accent)
        }
        .padding(.horizontal, 2)
    }


    // MARK: - Tab 1: 播放队列 (#sheetQueue)

    private var queuePodcastFeed: PodcastFeed? {
        let cur = player.currentTrack
        let item = (cur?.kind == "podcast" && !(cur?.feedUrl.isEmpty ?? true))
            ? cur
            : player.queue.first(where: { $0.kind == "podcast" && !$0.feedUrl.isEmpty })
        guard let item else { return nil }
        return PodcastFeed(id: item.feedUrl, name: item.feedName.isEmpty ? (item.artist.isEmpty ? item.title : item.artist) : item.feedName, category: item.category, url: item.feedUrl, pic: item.pic, source: item.source)
    }

    private func queueBody(isNarrow: Bool) -> some View {
        let podFeed = queuePodcastFeed
        let playedKeys: Set<String> = podFeed != nil ? state.playedEpisodeKeys() : []
        return ScrollViewReader { proxy in
            Group {
                if player.queue.isEmpty {
                    Text(tr("播放队列为空，点击任意曲目即可加入", "Queue is empty — click any track to play"))
                        .font(.system(size: 15))
                        .foregroundStyle(pal.text3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.vertical, 60)
                } else {
                    GeometryReader { listGeo in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                let hidePlayed = podFeed != nil && podcastUnplayedOnly
                                ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, item in
                                    if !hidePlayed || idx == player.currentIndex || item.kind != "podcast" || !playedKeys.contains(item.key) {
                                        queueRow(item: item, idx: idx, isNarrow: isNarrow, isPlayed: playedKeys.contains(item.key), proxy: proxy, viewportH: listGeo.size.height)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .coordinateSpace(name: "queueViewport")
                    }
                    .onDisappear { resetQueueDrag() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, isNarrow ? 16 : 28)
            .padding(.top, isNarrow ? 6 : 8)
            .padding(.bottom, isNarrow ? 16 : 22)
            .onAppear {
                if player.currentIndex >= 0 && player.currentIndex < player.queue.count {
                    proxy.scrollTo(player.currentIndex, anchor: .center)
                }
            }
            .onValueChange(of: queueLocateToken) { _ in
                if player.currentIndex >= 0 && player.currentIndex < player.queue.count {
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(player.currentIndex, anchor: .center) }
                }
            }
            .onValueChange(of: queueTopToken) { _ in
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(0, anchor: .top) }
            }
        }
    }

    private func resetQueueDrag() {
        dragAutoScrollTask?.cancel()
        dragAutoScrollTask = nil
        dragAutoScrollDir = 0
        dragScrollDelta = 0
        draggingQueueIndex = nil
        hoveredQueueIndex = nil
        dragTargetIndex = nil
        dragOffsetY = 0
    }

    @ViewBuilder
    private func queueRow(item: TrackItem, idx: Int, isNarrow: Bool, isPlayed: Bool, proxy: ScrollViewProxy, viewportH: CGFloat) -> some View {
        let active = (idx == player.currentIndex)
        let badge = item.sourceLabel
        let titleFont: Font = .system(size: 15, weight: active ? .medium : .regular)
        let subFont: Font = .system(size: 12.5)
        let badgeFont: Font = .system(size: 11.5, weight: .semibold)
        let btnSide: CGFloat = isNarrow ? 30 : 34
        let isDragging = (draggingQueueIndex == idx)
        let dropEdge: Alignment? = dragTargetIndex == idx ? draggingQueueIndex.flatMap { $0 > idx ? .top : ($0 < idx ? .bottom : nil) } : nil
        let rowStep: CGFloat = (isNarrow ? 40 : 44) + 18
        let dragGesture = DragGesture(minimumDistance: 5, coordinateSpace: .named("queueViewport"))
            .onChanged { val in
                if draggingQueueIndex == nil { draggingQueueIndex = idx }
                let maxIdx = max(0, player.queue.count - 1)
                let delta = Int((val.translation.height / rowStep).rounded())
                let edgeDir = val.location.y < 36 ? -1 : (val.location.y > viewportH - 36 ? 1 : 0)
                dragOffsetY = val.translation.height + CGFloat(dragScrollDelta) * rowStep
                if edgeDir != dragAutoScrollDir {
                    dragAutoScrollTask?.cancel()
                    dragAutoScrollTask = nil
                    dragAutoScrollDir = edgeDir
                    if edgeDir != 0 {
                        if dragTargetIndex == nil { dragTargetIndex = min(max(0, idx + delta + dragScrollDelta), maxIdx) }
                        dragAutoScrollTask = Task { @MainActor in
                            while !Task.isCancelled && draggingQueueIndex != nil {
                                let cur = dragTargetIndex ?? idx
                                let next = min(max(0, cur + edgeDir), max(0, player.queue.count - 1))
                                if next != cur {
                                    dragScrollDelta += next - cur
                                    dragTargetIndex = next
                                    dragOffsetY += CGFloat(next - cur) * rowStep
                                    withAnimation(.linear(duration: 0.12)) { proxy.scrollTo(next, anchor: edgeDir < 0 ? .top : .bottom) }
                                }
                                try? await Task.sleep(nanoseconds: 140_000_000)
                            }
                        }
                    }
                }
                if edgeDir == 0 {
                    dragTargetIndex = min(max(0, idx + delta + dragScrollDelta), maxIdx)
                }
            }
            .onEnded { _ in
                let from = draggingQueueIndex, to = dragTargetIndex
                resetQueueDrag()
                if let from, let to, from != to {
                    withAnimation(.easeInOut(duration: 0.16)) { player.moveQueueItem(fromIndex: from, toIndex: to) }
                }
            }

        let rowContent = HStack(spacing: isNarrow ? 8 : 12) {
            MuzikoSymbolView("line.3.horizontal", size: 16)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pal.text3)
                .frame(width: isNarrow ? 26 : 22, height: 34)
                .contentShape(Rectangle())
                .help(tr("拖拽排序", "Drag to reorder"))
                .highPriorityGesture(dragGesture)

            Button {
                guard draggingQueueIndex == nil else { return }
                if active {
                    if player.isPlayingOrLoading { selectedPanel = 0 }
                    else { player.togglePlayPause() }
                } else {
                    player.playIndex(idx)
                }
            } label: {
                HStack(spacing: isNarrow ? 8 : 12) {
                    ZStack {
                        if !item.pic.isEmpty, let url = URL(string: item.pic) {
                            CoverImage(url: url) { phase in
                                if case .success(let img) = phase {
                                    img.resizable().scaledToFill()
                                } else {
                                    queueArtFallback(track: item)
                                }
                            }
                        } else {
                            queueArtFallback(track: item)
                        }

                        if active {
                            Color.black.opacity(0.42)
                            Image(systemName: player.isPlayingOrLoading ? "waveform" : "pause.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: isNarrow ? 40 : 44, height: isNarrow ? 40 : 44)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(active ? pal.accent : pal.line, lineWidth: active ? 1.25 : 0.75)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(titleFont)
                            .foregroundStyle(active ? pal.accent : pal.text)
                            .lineLimit(1)
                        Text(item.kind == "podcast" ? ([item.artist, item.duration, isPlayed ? tr("已听", "Played") : ""].filter { !$0.isEmpty }.joined(separator: " · ")) : (item.artist.isEmpty ? (item.kind == "radio" ? tr("网络电台", "Radio") : tr("曲库", "Lib")) : item.artist))
                            .font(subFont)
                            .foregroundStyle(pal.text2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !isNarrow {
                        Text(badge)
                            .font(badgeFont)
                            .foregroundStyle(pal.text2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(pal.cardHover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MuzikoPlainButtonStyle(scale: 0.99))

            MuzikoIconBtn("xmark", pal: pal, size: btnSide, iconSize: 12, weight: .semibold, tint: pal.text3) {
                state.removeTrackFromQueue(at: idx)
            }
            #if os(macOS)
            .help(tr("移出队列", "Remove from queue"))
            #endif
        }
        .padding(.horizontal, isNarrow ? 8 : 12)
        .padding(.vertical, 8)

        let isHovered = (hoveredQueueIndex == idx && draggingQueueIndex == nil)
        let row = rowContent
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isDragging || (isHovered && !active) ? pal.cardHover : (active ? pal.accentSoft : Color.clear))
            )
            .opacity(isDragging ? 0.28 : 1.0)
            .overlay {
                if isDragging {
                    rowContent
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(pal.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(pal.lineStrong, lineWidth: 1)
                        )
                        .shadow(color: pal.shadowColor, radius: 12, y: 6)
                        .scaleEffect(1.01)
                        .opacity(0.94)
                        .offset(y: dragOffsetY)
                        .allowsHitTesting(false)
                }
            }
            .zIndex(isDragging ? 1 : 0)
            .overlay(alignment: dropEdge ?? .top) {
                if dropEdge != nil { RoundedRectangle(cornerRadius: 1.5).fill(pal.accent).frame(height: 2.5) }
            }
            .contentShape(Rectangle())
            #if os(macOS)
            .onHover { inside in hoveredQueueIndex = inside ? idx : (hoveredQueueIndex == idx ? nil : hoveredQueueIndex) }
            #endif
            .muzikoContextMenu(pal: pal) {
                trackContextMenuItems(
                    state: state,
                    track: item,
                    onPlay: { player.playIndex(idx) },
                    onShowAddToPlaylist: { addToPlaylistTrack = item },
                    onShowTrackInfo: { trackInfoTarget = item },
                    destructiveTitle: tr("移出队列", "Remove"),
                    onDestructive: { state.removeTrackFromQueue(at: idx) }
                )
            }

        row
    }

    private func queueArtFallback(track: TrackItem) -> some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(track.placeholderSymbol, size: 16, weight: .medium)
                .foregroundStyle(pal.text3)
        }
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
                    Spacer()
                }
                .foregroundStyle(pal.accent)
                .frame(height: 28)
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
    let pal: WebPalette
    let centered: Bool
    var onBackgroundTap: (() -> Void)? = nil
    @State private var lrcPauseAutoUntil: Date = .distantPast
    @State private var hoveredLyricID: Int? = nil

    var body: some View {
        let activeIdx = player.activeLyricIndex(at: timeState.currentTime)
        Group {
            if player.lyrics.isEmpty {
                if let onBackgroundTap {
                    lyricEmptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onBackgroundTap)
                } else {
                    lyricEmptyState
                }
            } else {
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
                                    .animation(.easeInOut(duration: 0.24), value: activeIdx)
                                    .id(line.id)
                            }
                        }
                        .padding(.top, centered ? 80 : 140)
                        .padding(.bottom, centered ? 90 : 180)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { onBackgroundTap?() }
                    }
                    .modifier(LyricScrollPauseModifier {
                        lrcPauseAutoUntil = Date().addingTimeInterval(4.5)
                    })
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.12),
                                .init(color: .black, location: 0.86),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onAppear {
                        if let i = activeIdx, i < player.lyrics.count {
                            proxy.scrollTo(player.lyrics[i].id, anchor: .center)
                        }
                    }
                    .onValueChange(of: activeIdx) { newIdx in
                        if let i = newIdx, i < player.lyrics.count, Date() >= lrcPauseAutoUntil {
                            withAnimation(.easeInOut(duration: 0.28)) {
                                proxy.scrollTo(player.lyrics[i].id, anchor: .center)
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
                return ("muziko.music", tr("暂无同步歌词", "No lyrics"), tr("专辑：\(cur.album)", "Album: \(cur.album)"))
            }
            return ("muziko.music", tr("暂无同步歌词", "No lyrics"), tr("纯音乐或当前曲目暂未收录歌词", "Instrumental or lyrics unavailable"))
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
    let pal: WebPalette; let symbol: String; let label: String; let active: Bool; let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(spacing: 5) {
                MuzikoSymbolView(symbol, size: 16, weight: active ? .semibold : .regular).frame(width: 18, height: 18)
                Text(label).font(.system(size: 11.5, weight: .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(active ? pal.accent : (hovered && isEnabled ? pal.text : pal.text2))
            .frame(maxWidth: .infinity).frame(height: 54)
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
        @State private var pulse = false
        var body: some View {
            Circle()
                .stroke(color, lineWidth: 2.5)
                .scaleEffect(pulse ? 1.42 : 1.0)
                .opacity(pulse ? 0 : 0.6)
                .allowsHitTesting(false)
                .onAppear {
                    withAnimation(.easeOut(duration: 0.95).repeatForever(autoreverses: false)) { pulse = true }
                }
        }
    }
}

private struct LyricScrollPauseModifier: ViewModifier {
    let onManualScroll: () -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 4).onChanged { _ in onManualScroll() }
        )
    }
}

@MainActor
func trackContextMenuItems(
    state: AppState,
    track: TrackItem,
    onPlay: @escaping () -> Void,
    onPlayNext: (() -> Void)? = nil,
    onShowAddToPlaylist: @escaping () -> Void,
    onShowTrackInfo: @escaping () -> Void,
    destructiveTitle: String? = nil,
    onDestructive: (() -> Void)? = nil
) -> [MuzikoContextItem] {
    let isFav = state.isFavorite(track)
    let favLabel = track.kind == "radio" ? tr("收藏电台", "Favorite") : tr("加入收藏", "Favorite")
    var items: [MuzikoContextItem] = [
        MuzikoContextItem(title: tr("立即播放", "Play Now"), symbol: "play.fill", action: onPlay)
    ]
    if let onPlayNext {
        items.append(MuzikoContextItem(title: tr("下一首播", "Play Next"), symbol: "plus", action: onPlayNext))
    }
    items.append(MuzikoContextItem(title: isFav ? tr("取消收藏", "Unfavorite") : favLabel, symbol: isFav ? "heart.fill" : "heart") {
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
    items.append(MuzikoContextItem(title: tr("曲目详情", "Track Info"), symbol: "info.circle", action: onShowTrackInfo))
    #if os(macOS)
    let localURL: URL? = track.key.hasPrefix("localfile:")
        ? URL(fileURLWithPath: String(track.key.dropFirst(10)))
        : (!track.localFile.isEmpty && !state.config.localMusicDir.isEmpty ? URL(fileURLWithPath: state.config.localMusicDir).appendingPathComponent(track.localFile) : nil)
    if let url = localURL, FileManager.default.fileExists(atPath: url.path) {
        items.append(MuzikoContextItem(title: tr("访达显示", "In Finder"), symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        })
    }
    #endif
    if let destructiveTitle, let onDestructive {
        items.append(.divider())
        items.append(MuzikoContextItem(title: destructiveTitle, symbol: "trash", isDestructive: true, action: onDestructive))
    }
    return items
}

// MARK: - Add To Playlist Modal (Web #playlistModal add-mode counterpart)

struct AddToPlaylistModal: View {
    @EnvironmentObject private var state: AppState
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let pal: WebPalette
    let track: TrackItem
    let onClose: () -> Void

    @State private var newName: String = ""
    @State private var isSubmitting: Bool = false
    @FocusState private var isNameFocused: Bool
    #if os(macOS)
    @State private var hoveredPlaylistID: String? = nil
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            MuzikoModalHeader(title: tr("加入歌单", "Add to Playlist"), pal: pal)
            #endif

            Text(state.playlists.isEmpty
                 ? tr("输入新歌单名称，创建并将「\(track.title)」加入", "Enter a playlist name to create and add \"\(track.title)\"")
                 : tr("选择已有歌单，或输入新名称创建并将「\(track.title)」加入", "Pick a playlist or enter a name to add \"\(track.title)\""))
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            if !state.playlists.isEmpty {
                ScrollView {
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
                #if os(macOS)
                .frame(height: min(CGFloat(state.playlists.count) * 58, 200))
                #else
                .frame(maxHeight: 200)
                #endif
            }

            let canCreate = !isSubmitting && !newName.isEmpty
            TextField(tr("新歌单名称", "New playlist name"), text: $newName)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(pal.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .simultaneousGesture(TapGesture().onEnded { isNameFocused = true })
                .focused($isNameFocused)
                .onSubmit { createAndAdd() }

            HStack(spacing: 8) {
                Spacer()
                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md, action: onClose)
                MuzikoBtn(tr("新建并加入", "Create & Add"), pal: pal, variant: .primary, size: .md) { createAndAdd() }
                    .disabled(!canCreate)
            }
            #if os(iOS)
            if horizontalSizeClass != .regular {
                Spacer(minLength: 0)
            }
            #endif
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        #if os(iOS)
        .presentationDetents([state.playlists.isEmpty ? .height(250) : .medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            #if os(macOS)
            DispatchQueue.main.async { isNameFocused = true }
            #else
            if state.playlists.isEmpty {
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
                await state.addToPlaylist(playlistID: created.id, track: track)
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
    #if os(macOS)
    @State private var listHeight: CGFloat = 320
    #endif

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
            ScrollView {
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
                .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                #if os(macOS)
                .muzikoMeasureHeight($listHeight)
                #endif
            }
            HStack {
                Spacer()
                MuzikoBtn(tr("复制全部", "Copy All"), pal: pal, variant: .secondary, size: .md, icon: "doc.on.doc") {
                    copyText(rows.map { "\($0.label): \($0.value)" }.joined(separator: "\n"))
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #if os(iOS)
        .presentationDragIndicator(.visible)
        #endif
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

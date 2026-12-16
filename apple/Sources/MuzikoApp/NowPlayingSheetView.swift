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
    #if os(iOS)
    @State private var addToPlaylistTrack: TrackItem? = nil
    @State private var trackInfoTarget: TrackItem? = nil
    #endif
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
    private let embeddedInShell: Bool
    private let dockPlayerWidth: CGFloat
    private let dockHasPanelButtons: Bool
    private let externalLocateToken: Int
    private let externalTopToken: Int
    private let externalPodcastUnplayedOnly: Binding<Bool>?
    @State private var queueLocateToken: Int = 0
    @State private var queueTopToken: Int = 0
    private let onClose: (() -> Void)?
    private let onPanelChange: ((Int) -> Void)?

    public init(
        initialPanel: Int = 0,
        embeddedInShell: Bool = false,
        dockPlayerWidth: CGFloat = 0,
        dockHasPanelButtons: Bool = true,
        externalLocateToken: Int = 0,
        externalTopToken: Int = 0,
        externalPodcastUnplayedOnly: Binding<Bool>? = nil,
        onClose: (() -> Void)? = nil,
        onPanelChange: ((Int) -> Void)? = nil
    ) {
        self.initialPanel = initialPanel
        self.embeddedInShell = embeddedInShell
        self.dockPlayerWidth = dockPlayerWidth
        self.dockHasPanelButtons = dockHasPanelButtons
        self.externalLocateToken = externalLocateToken
        self.externalTopToken = externalTopToken
        self.externalPodcastUnplayedOnly = externalPodcastUnplayedOnly
        _selectedPanel = State(initialValue: initialPanel)
        self.onClose = onClose
        self.onPanelChange = onPanelChange
    }

    private func closeSheet() {
        if let onClose { onClose() } else { dismiss() }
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

    private var hasDock: Bool { embeddedInShell && dockPlayerWidth > 0 }
    private var activeUnplayedOnly: Bool { externalPodcastUnplayedOnly?.wrappedValue ?? podcastUnplayedOnly }

    private var sheetBackground: LinearGradient {
        LinearGradient(
            colors: [pal.card, pal.bg],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func sheetContent(size: CGSize) -> some View {
        let cols = Self.columnCount(for: size.width)
        VStack(spacing: 0) {
            if !embeddedInShell {
                sheetTopBar(cols: cols)
                    .layoutPriority(1)
            } else if cols < 3 {
                Group {
                    if cols == 1 { singleColSegmentBar } else { twoColSegmentBar }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 14)
                .padding(.bottom, 6)
            }
            responsiveBody(cols: cols, size: size).clipped()
        }
    }

    public var body: some View {
        Group {
            if embeddedInShell {
                GeometryReader { geo in
                    sheetContent(size: geo.size)
                }
                .background(pal.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(pal.line, lineWidth: 1))
                .shadow(color: pal.shadowColor, radius: 10, y: 3)
            } else {
                ZStack {
                    sheetBackground.ignoresSafeArea()
                    GeometryReader { geo in
                        sheetContent(size: geo.size)
                    }
                }
            }
        }
        #if os(iOS)
        .overlay(alignment: .top) {
            if !embeddedInShell {
                MuzikoDownloadOverlay(pal: pal, topPadding: 54)
            }
        }
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onValueChange(of: initialPanel) { next in
            if selectedPanel != next { selectedPanel = next }
        }
        .onValueChange(of: selectedPanel) { onPanelChange?($0) }
        .onValueChange(of: externalLocateToken) { _ in queueLocateToken += 1 }
        .onValueChange(of: externalTopToken) { _ in queueTopToken += 1 }
        #if os(iOS)
        .fullScreenCover(item: $addToPlaylistTrack) { track in
            AddToPlaylistModal(pal: pal, track: track, onClose: { addToPlaylistTrack = nil })
                .environmentObject(state)
        }
        .fullScreenCover(item: $trackInfoTarget) { track in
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
                items.append(MuzikoContextItem(title: podcastUnplayedOnly ? tr("显示全部", "Show All") : tr("只看未听", "Unheard Only"), symbol: "mic", action: onToggleUnplayed))
            }
            let subbed = state.isPodcastSubscribed(podFeed)
            items.append(MuzikoContextItem(title: subbed ? tr("取消订阅", "Unfollow") : tr("订阅频道", "Follow Show"), symbol: subbed ? "heart.fill" : "heart") {
                _ = state.togglePodcastSub(podFeed)
            })
        } else if player.queue.contains(where: { $0.kind != "radio" && $0.kind != "podcast" }) {
            items.append(MuzikoContextItem(title: tr("存为歌单", "Save Playlist"), symbol: "text.badge.plus", action: onSavePlaylist))
        }
        if state.features.canWriteLibrary && player.queue.contains(where: \.isDownloadable) {
            items.append(MuzikoContextItem(title: tr("下载全部", "Download"), symbol: "arrow.down.to.line") {
                state.enqueueDownloads(player.queue)
            })
        }
        if !items.isEmpty && (player.currentIndex >= 0 || player.queue.count >= 2) { items.append(.divider()) }
        if player.currentIndex >= 0 {
            items.append(MuzikoContextItem(title: tr("定位当前", "Locate Track"), symbol: "play.fill", action: onLocate))
        }
        if player.queue.count >= 2 {
            items.append(MuzikoContextItem(title: tr("打乱队列", "Shuffle Queue"), symbol: "shuffle") {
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
        items.append(MuzikoContextItem(title: tr("清空队列", "Clear Queue"), symbol: "trash", isDestructive: true) {
            state.activeQueueTitle = ""; state.queueSortMode = ""; player.clearQueue()
            state.showToast(tr("已清空播放队列", "Queue cleared"))
        })
        return items
    }

    private func queueMenuItems() -> [MuzikoContextItem] {
        Self.makeQueueMenuItems(
            state: state,
            player: player,
            podcastUnplayedOnly: activeUnplayedOnly,
            onToggleUnplayed: {
                if let ext = externalPodcastUnplayedOnly { ext.wrappedValue.toggle() } else { podcastUnplayedOnly.toggle() }
            },
            onSavePlaylist: {
                saveQueueName = state.suggestedQueuePlaylistName
                showSaveQueueAlert = true
            },
            onLocate: { queueLocateToken += 1 },
            onScrollTop: { queueTopToken += 1 }
        )
    }

    static func columnCount(for width: CGFloat) -> Int {
        width >= 1000 ? 3 : (width >= 720 ? 2 : 1)
    }

    private var singleColSegmentBar: some View {
        MuzikoSegmentBar(items: [
            (tr("播放", "Play"), selectedPanel == 0, { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 0 } }),
            (tr("歌词", "Lyrics"), selectedPanel == 2, { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 2 } }),
            (queueTabLabel, selectedPanel == 1, { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 1 } })
        ], pal: pal)
    }

    private var twoColSegmentBar: some View {
        let rightIsQueue = (selectedPanel == 1)
        return MuzikoSegmentBar(items: [
            (tr("歌词", "Lyrics"), !rightIsQueue, { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 2 } }),
            (queueTabLabel, rightIsQueue, { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 1 } })
        ], pal: pal)
    }

    private func sheetTopBar(cols: Int) -> some View {
        MuzikoModalHeader(pal: pal, onClose: { closeSheet() }) {
            if cols == 1 {
                singleColSegmentBar
            } else if cols == 2 {
                twoColSegmentBar
            } else {
                Text(tr("正在播放", "Now Playing"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
            }
        } trailing: {
            if !player.queue.isEmpty && (cols == 3 || selectedPanel == 1) {
                MuzikoMenuButton(pal: pal, help: tr("队列操作", "Queue actions")) { queueMenuItems() }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .zIndex(10)
    }

    // MARK: - Responsive 3 / 2 / 1 Column Layout

    private var dockTools: Set<DockPlayerConsole.Tool> {
        guard hasDock else { return [] }
        let canFav = player.currentTrack == nil || state.canFavorite(player.currentTrack!)
        return DockPlayerConsole.visibleTools(
            for: dockPlayerWidth,
            canWriteLibrary: state.features.canWriteLibrary,
            canFavorite: canFav,
            track: player.currentTrack,
            hasPanelButtons: dockHasPanelButtons
        )
    }
    private func needsOverflow(_ tool: DockPlayerConsole.Tool) -> Bool {
        !hasDock || !dockTools.contains(tool)
    }
    private var showOverflowTools: Bool {
        guard hasDock else { return true }
        let track = player.currentTrack
        let canFav = track == nil || state.canFavorite(track!)
        let canAddPl = track == nil || track?.kind != "radio"
        let canDownload = state.features.canWriteLibrary && (track?.isDownloadable ?? false)
        let canDeleteLocal = !canDownload && state.features.canWriteLibrary && track?.kind == "library" && !(track?.localFile.isEmpty ?? true)
        return (canFav && !dockTools.contains(.fav)) || needsOverflow(.loop) || (canAddPl && needsOverflow(.playlist)) || ((canDownload || canDeleteLocal) && needsOverflow(.download)) || needsOverflow(.info) || needsOverflow(.speed) || needsOverflow(.sleep)
    }
    private var showOverflowVolume: Bool {
        #if os(macOS)
        return needsOverflow(.volumeSlider)
        #else
        return false
        #endif
    }

    private func infoHeightReserve(size: CGSize) -> CGFloat {
        if !hasDock { return size.height < 700 ? 305 : 340 }
        var r: CGFloat = 112
        if showOverflowTools { r += 48 }
        if showOverflowVolume { r += 36 }
        return r
    }

    @ViewBuilder
    private func responsiveBody(cols: Int, size: CGSize) -> some View {
        let reserve = infoHeightReserve(size: size)
        let canLyric = (player.currentTrack?.supportsLyrics ?? false) && !player.lyrics.isEmpty
        let toLyrics: (() -> Void)? = canLyric ? { withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 2 } } : nil
        if cols == 3 {
            let colW = max(240, (size.width - 44 - 48) / 3)
            let coverSide = min(colW - 16, 300, max(140, size.height - reserve))
            HStack(alignment: .center, spacing: 24) {
                npInfoColumn(coverSize: coverSide)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                NowPlayingLyricsPanel(pal: pal, centered: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                queueBody(isNarrow: true, inColumn: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if cols == 2 {
            let rightIsQueue = (selectedPanel == 1)
            let colW = max(240, (size.width - 44 - 24) / 2)
            let coverSide = min(colW - 24, 300, max(140, size.height - reserve))
            HStack(alignment: .center, spacing: 24) {
                npInfoColumn(coverSize: coverSide, onCoverTap: rightIsQueue ? toLyrics : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Group {
                    if rightIsQueue {
                        queueBody(isNarrow: true, inColumn: true)
                    } else {
                        NowPlayingLyricsPanel(pal: pal, centered: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if selectedPanel == 1 {
                queueBody(isNarrow: true, inColumn: false)
            } else if selectedPanel == 2 {
                NowPlayingLyricsPanel(pal: pal, centered: true) {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedPanel = 0 }
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let coverSide = min(296, size.width * 0.74, max(120, size.height - reserve))
                npInfoColumn(coverSize: coverSide, onCoverTap: toLyrics)
                    .frame(maxWidth: 380, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func npInfoColumn(coverSize: CGFloat, onCoverTap: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)
            let art = largeArtwork(size: coverSize)
            if let onCoverTap {
                art
                    .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .onTapGesture(perform: onCoverTap)
            } else {
                art
            }
            Spacer(minLength: hasDock ? 14 : 8)
            trackHeaderBlock
            if !hasDock {
                NowPlayingProgressSection(pal: pal)
                    .padding(.top, 8)
                transportControls
                    .padding(.top, 6)
                toolTilesGrid
                    .padding(.top, 10)
            } else if showOverflowTools {
                dockOverflowBar
                    .padding(.top, 12)
            }
            if showOverflowVolume {
                volumeBar
                    .padding(.top, 10)
            }
            Spacer(minLength: 4)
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
        let align: HorizontalAlignment = hasDock ? .center : .leading
        let boxAlign: Alignment = hasDock ? .center : .leading
        let infoBlock = VStack(alignment: align, spacing: hasDock ? 4 : 3) {
            Text(track?.title ?? tr("未在播放", "Not Playing"))
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(pal.text)
                .lineLimit(1)
            Text(track.map { $0.playerSubtitle + (player.isProxied ? " · " + tr("代理", "Proxy") : "") } ?? tr("选择曲目、播客或电台开始聆听", "Pick a track, podcast, or radio station"))
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .lineLimit(1)
                .frame(height: 18, alignment: boxAlign)
            if !hasDock || !tags.isEmpty {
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
                .padding(.top, hasDock ? 4 : 5)
                .frame(minHeight: hasDock ? nil : 20, alignment: boxAlign)
            }
        }
        .frame(maxWidth: .infinity, alignment: boxAlign)

        return Group {
            if hasDock {
                infoBlock
            } else {
                HStack(alignment: .top, spacing: 10) {
                    infoBlock
                    HStack(spacing: 4) {
                        #if os(iOS)
                        iOSAirPlayRoutePicker(tint: pal.text3, activeTint: pal.accent)
                            .frame(width: 34, height: 34)
                        #endif
                        if let track, canDownload {
                            MuzikoIconBtn("arrow.down.to.line", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                                state.enqueueDownloads([track])
                            }
                        } else if let track, canDeleteLocal {
                            MuzikoIconBtn("trash", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                                deletingTrack = track
                            }
                        }
                        MuzikoIconBtn("info.circle", pal: pal, size: 38, iconSize: 16, tint: pal.text3) {
                            if let track { presentTrackInfo(track) }
                        }
                        .disabled(track == nil)
                        if track == nil || state.canFavorite(track!) {
                            MuzikoIconBtn(isFav ? "heart.fill" : "heart", pal: pal, size: 38, iconSize: 17, active: isFav, tint: pal.text3) {
                                if let track { Task { await state.toggleFavorite(track) } }
                            }
                            .disabled(track == nil)
                        }
                    }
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
        let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
        let speedLabel = DockPlayerConsole.speedText(rate: player.playbackRate, isLive: isLive)

        return HStack(spacing: 8) {
            if needsOverflow(.loop) {
                toolTileButton(symbol: player.playMode.sfSymbol, label: player.playMode.label, active: player.playMode != .list, helpText: tr("切换播放模式", "Switch playback mode")) {
                    _ = player.cyclePlayMode()
                }
            }
            if needsOverflow(.speed) {
                toolTileButton(symbol: "gauge.with.needle", label: speedLabel, active: speedActive, disabled: isLive, helpText: isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("切换播放倍速", "Switch playback speed")) {
                    guard !isLive else { return }
                    _ = player.cyclePlaybackRate()
                }
            }
            if needsOverflow(.sleep) {
                if player.sleepTimerMinutes > 0, let end = player.sleepTimerEndDate {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                        sleepTimerTile(label: remaining > 0 ? AppState.formatTime(TimeInterval(remaining)) : tr("睡眠定时", "Sleep"), active: remaining > 0)
                    }
                } else {
                    sleepTimerTile(label: tr("睡眠定时", "Sleep"), active: false)
                }
            }
            let canAddPl = player.currentTrack.map { $0.kind != "radio" } ?? false
            if player.currentTrack == nil || canAddPl {
                toolTileButton(symbol: "text.badge.plus", label: tr("加入歌单", "Playlist"), active: false, disabled: !canAddPl, helpText: tr("添加到自定义歌单", "Add to playlist")) {
                    if let cur = player.currentTrack { presentAddToPlaylist(cur) }
                    else { state.showToast(tr("当前未在播放", "Not playing")) }
                }
            }
        }
    }

    private var dockOverflowBar: some View {
        let track = player.currentTrack
        let isLive = track?.isLive ?? false
        let canDownload = state.features.canWriteLibrary && (track?.isDownloadable ?? false)
        let canDeleteLocal = !canDownload && state.features.canWriteLibrary && track?.kind == "library" && !(track?.localFile.isEmpty ?? true)
        let canAddPl = track.map { $0.kind != "radio" } ?? false
        return HStack(spacing: 8) {
            if !dockTools.contains(.fav), track == nil || state.canFavorite(track!) {
                let isFav = track.map { state.isFavorite($0) } ?? false
                MuzikoIconBtn(isFav ? "heart.fill" : "heart", pal: pal, size: 36, iconSize: 15, active: isFav, tint: pal.text2) {
                    if let track { Task { await state.toggleFavorite(track) } }
                }
                .disabled(track == nil)
                #if os(macOS)
                .help(isFav ? tr("取消收藏", "Remove favorite") : tr("收藏", "Favorite"))
                #endif
            }
            if needsOverflow(.loop) {
                MuzikoIconBtn(player.playMode.sfSymbol, pal: pal, size: 36, iconSize: 15, active: player.playMode != .list, tint: pal.text2) {
                    state.showToast(player.cyclePlayMode().label)
                }
                #if os(macOS)
                .help(tr("播放模式：\(player.playMode.label)", "Loop mode: \(player.playMode.label)"))
                #endif
            }
            if needsOverflow(.speed) {
                let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
                Button {
                    guard !isLive else { return }
                    let r = player.cyclePlaybackRate()
                    state.showToast(String(format: tr("倍速 %.2gx", "Speed %.2gx"), r))
                } label: {
                    Text(DockPlayerConsole.speedText(rate: player.playbackRate, isLive: isLive))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(speedActive ? pal.accent : pal.text2)
                        .frame(width: 40, height: 36)
                        .contentShape(Capsule())
                }
                .buttonStyle(.muzikoIcon)
                .disabled(isLive)
                .opacity(isLive ? 0.38 : 1)
                #if os(macOS)
                .help(isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("播放倍速", "Playback speed"))
                #endif
            }
            if needsOverflow(.sleep) {
                MuzikoIconBtn("moon.zzz", pal: pal, size: 36, iconSize: 15, active: player.sleepTimerMinutes > 0, tint: pal.text2) {
                    let mins = player.cycleSleepTimer()
                    state.showToast(mins == 0 ? tr("已关闭睡眠定时", "Sleep timer off") : tr("\(mins) 分钟后自动暂停", "Sleep in \(mins)m"))
                }
                #if os(macOS)
                .help(tr("睡眠定时", "Sleep timer"))
                #endif
            }
            if needsOverflow(.playlist), track == nil || canAddPl {
                MuzikoIconBtn("text.badge.plus", pal: pal, size: 36, iconSize: 15, tint: pal.text2) {
                    if let track { presentAddToPlaylist(track) }
                }
                .disabled(!canAddPl)
                #if os(macOS)
                .help(tr("添加到自定义歌单", "Add to playlist"))
                #endif
            }
            if needsOverflow(.download) {
                if let track, canDownload {
                    MuzikoIconBtn("arrow.down.to.line", pal: pal, size: 36, iconSize: 15, tint: pal.text2) {
                        state.enqueueDownloads([track])
                    }
                    #if os(macOS)
                    .help(tr("下载当前曲目到曲库", "Download current track to library"))
                    #endif
                } else if let track, canDeleteLocal {
                    MuzikoIconBtn("trash", pal: pal, size: 36, iconSize: 15, tint: pal.text2) {
                        deletingTrack = track
                    }
                    #if os(macOS)
                    .help(tr("从曲库删除", "Delete from library"))
                    #endif
                }
            }
            if needsOverflow(.info) {
                MuzikoIconBtn("info.circle", pal: pal, size: 36, iconSize: 15, tint: pal.text2) {
                    if let track { presentTrackInfo(track) }
                }
                .disabled(track == nil)
                #if os(macOS)
                .help(tr("曲目详情与链接", "Track Info & Links"))
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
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

    private func queueBody(isNarrow: Bool, inColumn: Bool = false) -> some View {
        let podFeed = Self.resolveQueuePodcastFeed(player: player)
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
                                let hidePlayed = podFeed != nil && activeUnplayedOnly
                                ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, item in
                                    if !hidePlayed || idx == player.currentIndex || item.kind != "podcast" || !playedKeys.contains(item.key) {
                                        queueRow(item: item, idx: idx, isNarrow: isNarrow, isPlayed: playedKeys.contains(item.key), proxy: proxy, viewportH: listGeo.size.height)
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                        }
                        .coordinateSpace(name: "queueViewport")
                    }
                    .onDisappear { resetQueueDrag() }
                }
            }
            #if os(macOS)
            .frame(maxWidth: inColumn ? .infinity : 820, maxHeight: .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #else
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
            .padding(.horizontal, inColumn ? 0 : (isNarrow ? 10 : 22))
            .padding(.top, inColumn ? 0 : (isNarrow ? 2 : 4))
            .padding(.bottom, inColumn ? 0 : (isNarrow ? 12 : 18))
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
                    onShowAddToPlaylist: { presentAddToPlaylist(item) },
                    onShowTrackInfo: { presentTrackInfo(item) },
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
    let track: TrackItem?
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
            MuzikoModalHeader(title: track == nil ? tr("新建歌单", "New Playlist") : tr("加入歌单", "Add to Playlist"), pal: pal, onClose: onClose)
            #endif

            Text(promptText)
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            if let track, !state.playlists.isEmpty {
                MuzikoAutoScroll {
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
                .simultaneousGesture(TapGesture().onEnded { isNameFocused = true })
                .focused($isNameFocused)
                .onSubmit { createAndAdd() }

            HStack(spacing: 8) {
                Spacer()
                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md, action: onClose)
                MuzikoBtn(track == nil ? tr("创建", "Create") : tr("新建并加入", "Create & Add"), pal: pal, variant: .primary, size: .md) { createAndAdd() }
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
        .muzikoModalCard(pal: pal, state: state)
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

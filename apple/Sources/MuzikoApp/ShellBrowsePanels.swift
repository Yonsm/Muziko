#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

func copyToClipboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    #elseif os(iOS)
    UIPasteboard.general.string = text
    #endif
}

import SwiftUI
import MuzikoCore

private struct ShellSegButton: View {
    let title: String
    let active: Bool
    let pal: WebPalette
    let action: () -> Void
    #if os(macOS)
    @State private var isHovered: Bool = false
    #endif

    var body: some View {
        #if os(macOS)
        let hov = (!active && isHovered)
        let fg = active ? pal.chipActiveFg : (hov ? pal.text : pal.text2)
        let bg = active ? pal.chipActiveBg : (hov ? pal.cardHover : Color.clear)
        #else
        let fg = active ? pal.chipActiveFg : pal.text2
        let bg = active ? pal.chipActiveBg : Color.clear
        #endif
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(fg)
                .padding(.horizontal, 12)
                .frame(height: muzikoSearchH - 10)
                .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
    }
}

extension MainShellView {
    // MARK: - Panel 1: 发现 (Discover)

    func shouldCollapsePlainSources(winW: CGFloat, hPad: CGFloat, plainLabels: [String], regionLabels: [String]) -> Bool {
        guard plainLabels.count > 1 else { return false }
        func estW(_ s: String) -> CGFloat { s.reduce(0) { $0 + ($1.isASCII ? 8.5 : 15.0) } }
        let plainW = plainLabels.reduce(CGFloat(0)) { $0 + estW($1) + 24 }
        let regionW = regionLabels.reduce(CGFloat(0)) { $0 + estW($1) + 38 }
        let gaps = CGFloat(max(0, plainLabels.count + regionLabels.count - 1)) * 3
        let expandedW = plainW + regionW + gaps + 12
        let avail = winW - hPad * 2 - 180
        return expandedW > avail
    }

    func segButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        ShellSegButton(title: title, active: active, pal: pal, action: action)
    }

    func segBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .padding(4)
            .frame(height: muzikoSearchH)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(pal.line, lineWidth: 1))
            .shadow(color: pal.shadowColor, radius: 8, y: 2)
    }

    func loadMoreButton(_ title: String, isLoading: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            MuzikoBtn(title, pal: pal, variant: .secondary, size: .lg, loading: isLoading, action: action)
            Spacer()
        }
    }

    var chipSkeletonRow: some View {
        let widths: [CGFloat] = [64, 82, 68, 76, 60]
        return Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .overlay(alignment: .leading) {
                HStack(spacing: 9) {
                    ForEach(0..<32, id: \.self) { i in
                        Capsule()
                            .fill(pal.card.opacity(0.65))
                            .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                            .frame(width: widths[i % widths.count], height: 36)
                    }
                }
            }
            .clipped()
            .mask(HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
            })
            .allowsHitTesting(false)
            .padding(.vertical, -2)
    }

    @ViewBuilder
    func discoverPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let entries: [(id: String, name: String)] = [("", tr("全部", "All"))] + state.features.onlineSources.map { ($0, state.features.sourceShortName($0)) }
        let collapse = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: entries.map(\.name), regionLabels: [])
            browseTopBar(hasLeft: state.features.onlineSources.count > 1) {
                if collapse {
                    let curName = entries.first(where: { $0.id == state.selectedOnlineSource })?.name ?? entries[0].name
                    dropMenuButton(curName, options: entries.map { e in
                        DropOption(id: e.id.isEmpty ? "__all__" : e.id, title: e.name, active: state.selectedOnlineSource == e.id) {
                            applyOnlineSource(e.id)
                        }
                    })
                } else {
                    segBar {
                        ForEach(entries, id: \.id) { e in
                            segButton(e.name, active: state.selectedOnlineSource == e.id) { applyOnlineSource(e.id) }
                        }
                    }
                }
            } search: {
                webSearchField(
                    placeholder: tr("歌曲、歌手或链接", "Song, artist, or link"),
                    text: $onlineQuery,
                    history: state.searchHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { Task { await state.searchOnline(query: onlineQuery) } },
                    onClear: {
                        onlineQuery = ""
                        Task { await state.searchOnline(query: "") }
                    },
                    onSelectHistory: { kw in onlineQuery = kw; Task { await state.searchOnline(query: kw) } },
                    onClearHistory: { state.clearSearchHistory() }
                )
            }
            .animation(.snappy(duration: 0.2), value: collapse)

            boardTabsBar

            let hasOnlineContent = !activeOnlineTracks.isEmpty
            listSurface(isLoading: state.onlineLoading || (state.isLoading && !state.isConnected), hasContent: hasOnlineContent, colCount: colCount) {
                if let err = resolvedTabError(state.onlineError), !hasOnlineContent {
                    tabErrorSurface(err) { refreshCurrentTab() }
                } else if activeOnlineTracks.isEmpty {
                    let emptyMsg = state.onlineSearchMode ? tr("未找到匹配结果", "No matching results")
                        : state.isPlaylistBoardActive ? (state.boardQuery.isEmpty ? tr("暂无推荐歌单", "No playlists available") : tr("没有匹配的歌单", "No matching playlists"))
                        : state.filteredBoards.isEmpty ? tr("输入歌名或歌手搜索", "Search by song or artist")
                        : tr("选择榜单或输入歌名搜索", "Pick a chart or search")
                    emptySurfaceText(emptyMsg)
                } else {
                    responsiveTrackGrid(
                        tracks: activeOnlineTracks,
                        colCount: colCount,
                        isCompact: isCompact,
                        badge: { state.onlineSearchMode && state.selectedOnlineSource.isEmpty && state.features.onlineSources.count > 1 ? TrackItem.providerName($0.source) : "" },
                        onPlay: { idx in
                            if state.onlineSearchMode { state.playInsertNext(activeOnlineTracks[idx]) }
                            else { state.playTracks(activeOnlineTracks, startIndex: idx) }
                        },
                        onAppearIndex: { idx in
                            if state.onlineHasMore && !state.onlineLoadingMore && idx >= activeOnlineTracks.count - 6 {
                                Task { await state.loadMoreOnline() }
                            }
                        }
                    )
                    if state.onlineHasMore {
                        loadMoreButton(tr("加载更多", "Load more"), isLoading: state.onlineLoadingMore) {
                            Task { await state.loadMoreOnline() }
                        }
                        .padding(.top, 4)
                    }
                }
            }
    }

    @ViewBuilder
    var boardTabsBar: some View {
        let boards = state.filteredBoards
        let busy = state.onlineLoading || (state.isLoading && !state.isConnected)
        if boards.isEmpty && busy && !state.onlineSearchMode {
            chipSkeletonRow
                .transition(.opacity)
        } else if state.onlineSearchMode || !boards.isEmpty {
            ShellHScrollChips(pal: pal) {
                if state.onlineSearchMode {
                    webChip(tr("搜索结果 · \(state.searchTracks.count)", "Results · \(state.searchTracks.count)"), active: true) {}
                }
                ForEach(boards) { board in
                    let active = !state.onlineSearchMode && state.activeBoardID == board.id
                    webChip(board.name, active: active) {
                        guard !active || activeOnlineTracks.isEmpty || state.onlineError != nil else { return }
                        state.onlineSearchMode = false
                        Task { await state.loadBoard(board.id) }
                    }
                }
            }
            .transition(.opacity)
        }
    }

    func applyOnlineSource(_ value: String) {
        guard state.selectedOnlineSource != value || state.onlineSearchMode || activeOnlineTracks.isEmpty || state.onlineError != nil else { return }
        let switching = state.selectedOnlineSource != value
        state.setOnlineSource(value)
        if state.onlineSearchMode && !onlineQuery.isEmpty {
            Task { await state.searchOnline(query: onlineQuery) }
            return
        }
        let boards = state.filteredBoards
        if let target = boards.first(where: { $0.id == state.activeBoardID }) ?? boards.first {
            if switching { state.boardTracks = [] }
            Task { await state.loadBoard(target.id) }
        } else {
            state.clearOnlineBoardSelection()
        }
    }


    // MARK: - Panel 2: 曲库 (Library)

    @ViewBuilder
    func libraryPanel(colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
            #if os(iOS)
            if isImportingAudio {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(tr("正在从「文件」安全导入音频…", "Importing audio from Files…"))
                        .font(.system(size: 13))
                        .foregroundStyle(pal.text2)
                    Spacer()
                    Button { audioImportTask?.cancel() } label: {
                        Text(tr("取消", "Cancel"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(pal.accent)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.muzikoPlain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(pal.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            #endif

            webSearchField(
                placeholder: tr("歌曲、歌手或天书", "Song, artist, or Tianshu"),
                text: $localQueryInput,
                maxPopoverHeight: popMaxH,
                onSubmit: {
                    dismissKeyboard()
                    Task { if let tab = await state.loadLocalPage(reset: true, query: localQueryInput) { localQueryInput = ""; if let t = MuzikoTab(rawValue: tab) { selectedTab = t } } }
                },
                onClear: {
                    localQueryInput = ""
                    Task { await state.loadLocalPage(reset: true, query: "") }
                }
            )

            if !state.localDirs.isEmpty {
                let allTotal = state.localDirCounts[""] ?? state.localTotal
                ShellHScrollChips(pal: pal) {
                    webChip(tr("全部 (\(allTotal))", "All (\(allTotal))"), active: state.selectedLocalDir.isEmpty) {
                        if !state.selectedLocalDir.isEmpty { Task { await state.loadLocalPage(reset: true, dir: "") } }
                    }
                    ForEach(state.localDirs, id: \.self) { dir in
                        let name = dir == "." ? MuzikoTab.library.title : dir
                        let label = state.localDirCounts[dir].map { "\(name) (\($0))" } ?? name
                        webChip(label, active: state.selectedLocalDir == dir) {
                            if state.selectedLocalDir != dir { Task { await state.loadLocalPage(reset: true, dir: dir) } }
                        }
                    }
                }
            }

            let subDirItems = state.localTracks.filter { $0.kind == "playlist" }
            let playableTracks = state.localTracks.filter { $0.kind != "playlist" }

            listSurface(isLoading: (state.localScanning || state.isLoading) && state.localTracks.isEmpty, hasContent: !state.localTracks.isEmpty, colCount: colCount) {
                if let err = resolvedTabError(state.localError), state.localTracks.isEmpty {
                    tabErrorSurface(err) { Task { await state.loadLocalPage(reset: true) } }
                } else if state.localTracks.isEmpty {
                    if !state.features.isRemote && state.localQuery.isEmpty && state.selectedLocalDir.isEmpty {
                        VStack(spacing: 12) {
                            Text(tr("暂无本地音频", "No local audio"))
                                .font(.system(size: 15))
                                .foregroundStyle(pal.text3)
                            #if os(macOS)
                            MuzikoBtn(tr("选择目录", "Choose Folder"), pal: pal, variant: .primary, size: .md) { pickMusicFolder() }
                            #else
                            if !isImportingAudio {
                                MuzikoBtn(tr("导入音频", "Import Audio"), pal: pal, variant: .primary, size: .md) {
                                    showFileImporter = true
                                }
                            }
                            #endif
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        emptySurfaceText(state.features.isRemote ? tr("远程曲库暂无音频", "No tracks in remote library") : tr("没有匹配的曲目", "No matching tracks"))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if !subDirItems.isEmpty {
                            responsiveTrackGrid(tracks: subDirItems, colCount: colCount, isCompact: isCompact)
                        }
                        if !playableTracks.isEmpty {
                            responsiveTrackGrid(
                                tracks: playableTracks,
                                colCount: colCount,
                                isCompact: isCompact,
                                badge: { _ in "" },
                                onPlay: { idx in state.playTracks(playableTracks, startIndex: idx) },
                                onAppearIndex: { idx in
                                    if idx >= playableTracks.count - 15 && state.localTracks.count < state.localTotal {
                                        Task { await state.loadLocalPage(reset: false) }
                                    }
                                }
                            )
                        }
                        if state.localRemaining > 0 {
                            loadMoreButton(tr("加载更多（剩余 \(state.localRemaining) 首）", "Load more (\(state.localRemaining) left)"), isLoading: state.localLoadingMore) {
                                Task { await state.loadLocalPage(reset: false) }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
    }


    // MARK: - Panel 3: 播客 (Podcast)

    @ViewBuilder
    func podcastPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        podcastChannelsView(winW: winW, hPad: hPad, colCount: colCount, popMaxH: popMaxH)
    }

    /// 播客二级结构 · 第一层：频道浏览（源/地区 + 分类胶囊 + 双列频道卡片）
    @ViewBuilder
    func podcastChannelsView(winW: CGFloat, hPad: CGFloat, colCount: Int, popMaxH: CGFloat) -> some View {
        let enabledPod = state.features.podcastSources
        let plainPods = enabledPod.filter { !(state.features.sourceMeta(for: $0, kind: "podcast")?.region ?? false) }
        let regionPods = enabledPod.filter { state.features.sourceMeta(for: $0, kind: "podcast")?.region ?? false }
        let isPodRemote = state.features.feedIsRemote(kind: "podcast", id: state.podcastSource)
        let currentPodRegion = TrackItem.regionDisplayName(state.podcastCountry, isRadio: false)
        let presetCats: [String] = {
            var seen = Set<String>()
            var out: [String] = []
            for f in state.podcastFeeds {
                let c = f.category
                if !c.isEmpty && seen.insert(c).inserted { out.append(c) }
            }
            return out
        }()
        let visibleFeeds = visiblePodcastFeeds
        let showPodSourceSeg = enabledPod.count > 1 || !regionPods.isEmpty
        let regionLabels = regionPods.map { rid in regionPods.count > 1 ? "\(state.features.podcastSourceLabel(rid))·\(currentPodRegion)" : currentPodRegion }
        let collapsePlainPod = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: plainPods.map { state.features.podcastSourceLabel($0) }, regionLabels: regionLabels)
        let multiPodSeg = (collapsePlainPod ? 1 : plainPods.count) + regionPods.count > 1
        let selectPodSource: (String) -> Void = { src in
            guard state.podcastSource != src || state.podcastSearchMode || state.podcastFeeds.isEmpty || state.podcastError != nil else { return }
            podcastPresetCat = ""
            Task { await state.loadPodcastSource(src, autoLoadFirst: false) }
        }
        let podcastSourceSegment = segBar {
            if collapsePlainPod {
                let activePlain = plainPods.first(where: { state.podcastSource == $0 })
                let curLabel = state.features.podcastSourceLabel(activePlain ?? plainPods[0])
                regionSegMenu(curLabel, active: activePlain != nil, multi: multiPodSeg, options: plainPods.map { src in
                    DropOption(id: src, title: state.features.podcastSourceLabel(src), active: state.podcastSource == src) { selectPodSource(src) }
                }, onActivate: { selectPodSource(plainPods[0]) })
            } else {
                ForEach(plainPods, id: \.self) { src in
                    segButton(state.features.podcastSourceLabel(src), active: multiPodSeg && state.podcastSource == src) {
                        selectPodSource(src)
                    }
                }
            }
            ForEach(Array(regionPods.enumerated()), id: \.element) { idx, rid in
                let opts = state.features.feedRegions(kind: "podcast", id: rid).map { ($0, TrackItem.regionDisplayName($0, isRadio: false)) }
                regionSegMenu(regionLabels[idx], active: state.podcastSource == rid, multi: multiPodSeg, options: opts.map { c in
                    DropOption(id: c.0, title: c.1, active: state.podcastSource == rid && state.podcastCountry == c.0, flagCode: c.0) {
                        podcastPresetCat = ""
                        Task { if state.podcastSource != rid { await state.loadPodcastSource(rid, country: c.0, autoLoadFirst: false) } else { await state.setPodcastCountry(c.0, autoLoadFirst: false) } }
                    }
                }, onActivate: { selectPodSource(rid) })
            }
        }

        browseTopBar(hasLeft: showPodSourceSeg) {
                podcastSourceSegment
            } search: {
                webSearchField(
                    placeholder: tr("播客或链接", "Podcast or link"),
                    text: $podcastQuery,
                    history: state.podcastHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { submitPodcastQuery() },
                    onClear: { podcastQuery = ""; state.exitPodcastSearch() },
                    onSelectHistory: { kw in podcastQuery = kw; submitPodcastQuery() },
                    onClearHistory: { state.clearPodcastHistory() }
                )
            }
            .animation(.snappy(duration: 0.2), value: collapsePlainPod)

            let podBusy = state.podcastLoading || (state.isLoading && !state.isConnected)
            if isPodRemote && state.podcastBoards.isEmpty && podBusy && !state.podcastSearchMode {
                chipSkeletonRow
                    .transition(.opacity)
            } else if state.podcastSearchMode || (isPodRemote && !state.podcastBoards.isEmpty) {
                ShellHScrollChips(pal: pal) {
                    if state.podcastSearchMode {
                        webChip(tr("搜索结果 · \(state.podcastSearchResults.count)", "Results · \(state.podcastSearchResults.count)"), active: true) {}
                    }
                    if isPodRemote {
                        ForEach(state.podcastBoards) { board in
                            let active = !state.podcastSearchMode && state.activePodcastGenre == board.id
                            webChip(board.name, active: active) {
                                guard !active || state.podcastFeeds.isEmpty || state.podcastError != nil else { return }
                                Task { await state.loadPodcastBoard(genre: board.id, autoLoadFirst: false) }
                            }
                        }
                    }
                }
            } else if !isPodRemote && presetCats.count >= 2 {
                ShellHScrollChips(pal: pal) {
                    webChip(tr("全部 (\(state.podcastFeeds.count))", "All (\(state.podcastFeeds.count))"), active: podcastPresetCat.isEmpty) {
                        podcastPresetCat = ""
                    }
                    ForEach(presetCats, id: \.self) { cat in
                        let count = state.podcastFeeds.filter { $0.category == cat }.count
                        webChip("\(cat) (\(count))", active: podcastPresetCat == cat) {
                            podcastPresetCat = cat
                        }
                    }
                }
                .transition(.opacity)
            }

            listSurface(isLoading: state.podcastLoading || (state.isLoading && !state.isConnected), hasContent: !visibleFeeds.isEmpty, colCount: colCount) {
                if let err = resolvedTabError(state.podcastError), visibleFeeds.isEmpty {
                    tabErrorSurface(err) { refreshCurrentTab() }
                } else if visibleFeeds.isEmpty {
                    emptySurfaceText(tr("暂无播客频道，试试搜索或在搜索框粘贴订阅地址", "No podcast channels — search or paste feed URL"))
                } else {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: max(1, colCount))
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(visibleFeeds) { feed in
                            podcastFeedRow(
                                feed: feed,
                                onOpen: {
                                    playPodcastFeed(feed, openQueue: true)
                                },
                                onPlayLatest: { playPodcastFeed(feed, openQueue: false) }
                            )
                        }
                    }
                }
            }
    }

    func podcastFeedRow(feed: PodcastFeed, badge: String = "", onOpen: @escaping () -> Void, onPlayLatest: @escaping () -> Void) -> some View {
        let item = TrackItem(key: "feed:\(feed.url)", kind: "podcast_feed", title: feed.name, artist: feed.category.isEmpty ? tr("播客频道", "Podcast channel") : feed.category, source: feed.source, rid: feed.id, pic: feed.pic, url: feed.url)
        return WebStyleTrackRow(pal: pal, track: item, badgeText: badge, onPlay: onOpen, onCoverPlay: onPlayLatest, customMenu: {
            let subbed = state.isPodcastSubscribed(feed)
            var items = [
                MuzikoContextItem(title: tr("立即播放", "Play"), symbol: "play.fill", action: onPlayLatest),
            ]
            if state.features.canWriteLibrary {
                items.append(MuzikoContextItem(title: tr("下载频道", "Download"), symbol: "arrow.down.to.line") {
                    Task { if let eps = await state.fetchPodcastForQueue(feed) { state.enqueueDownloads(eps) } }
                })
            }
            items.append(MuzikoContextItem(title: subbed ? tr("取消订阅", "Unfollow") : tr("订阅频道", "Follow"), symbol: subbed ? "heart.fill" : "heart") { _ = state.togglePodcastSub(feed) })
            if !feed.url.isEmpty {
                items.append(MuzikoContextItem(title: tr("复制链接", "Copy"), symbol: "arrow.up.right") { copyToClipboard(feed.url); state.showToast(tr("已复制", "Copied")) })
            }
            return items
        })
    }

    func submitPodcastQuery() {
        let raw = podcastQuery
        guard !raw.isEmpty else { return }
        Task {
            let res = await state.submitPodcastQuery(raw, autoLoadFirst: false)
            if res.isURL { podcastQuery = "" }
            if res.openedFeed, !state.podcastEpisodes.isEmpty {
                let start = state.pickPodcastResumeIndex(state.podcastEpisodes)
                state.playTracks(state.podcastEpisodes, startIndex: start)
                nowPlayingInitialPanel = 1
                showNowPlaying = true
            }
        }
    }

    func submitRadioQuery() {
        let raw = radioQuery
        guard !raw.isEmpty else { return }
        Task {
            if await state.submitRadioQuery(raw) { radioQuery = "" }
        }
    }


    // MARK: - Panel 4: 电台 (Radio)

    @ViewBuilder
    func radioPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let enabledRadio = state.features.radioSources
        let plainRadios = enabledRadio.filter { !(state.features.sourceMeta(for: $0, kind: "radio")?.region ?? false) }
        let regionRadios = enabledRadio.filter { state.features.sourceMeta(for: $0, kind: "radio")?.region ?? false }
        let currentRadioRegion = TrackItem.regionDisplayName(state.radioCountry, isRadio: true)
        let regionLabels = regionRadios.map { rid in regionRadios.count > 1 ? "\(state.features.radioSourceLabel(rid))·\(currentRadioRegion)" : currentRadioRegion }
        let collapsePlainRadio = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: plainRadios.map { state.features.radioSourceLabel($0) }, regionLabels: regionLabels)
        let multiRadioSeg = (collapsePlainRadio ? 1 : plainRadios.count) + regionRadios.count > 1
        let selectRadioSource: (String) -> Void = { src in
            guard state.radioSource != src || state.radioSearchMode || state.radios.isEmpty || state.radioError != nil else { return }
            radioCategory = ""
            Task { await state.loadRadioSource(src) }
        }
        let radioSourceSegment = segBar {
            if collapsePlainRadio {
                let activePlain = plainRadios.first(where: { state.radioSource == $0 })
                let curLabel = state.features.radioSourceLabel(activePlain ?? plainRadios[0])
                regionSegMenu(curLabel, active: activePlain != nil, multi: multiRadioSeg, options: plainRadios.map { src in
                    DropOption(id: src, title: state.features.radioSourceLabel(src), active: state.radioSource == src) { selectRadioSource(src) }
                }, onActivate: { selectRadioSource(plainRadios[0]) })
            } else {
                ForEach(plainRadios, id: \.self) { src in
                    segButton(state.features.radioSourceLabel(src), active: multiRadioSeg && state.radioSource == src) {
                        selectRadioSource(src)
                    }
                }
            }
            ForEach(Array(regionRadios.enumerated()), id: \.element) { idx, rid in
                let statics = state.features.feedRegions(kind: "radio", id: rid)
                let opts: [(id: String, name: String)] = statics.isEmpty ? state.radioRegionOptions : ([("", tr("全球", "Global"))] + statics.map { ($0.uppercased(), TrackItem.regionDisplayName($0, isRadio: true)) })
                regionSegMenu(regionLabels[idx], active: state.radioSource == rid, multi: multiRadioSeg, options: opts.map { c in
                    DropOption(id: c.id, title: c.name, active: state.radioSource == rid && state.radioCountry.uppercased() == c.id, flagCode: c.id) {
                        radioCategory = ""
                        Task { if state.radioSource != rid { await state.loadRadioSource(rid, country: c.id) } else { await state.setRadioCountry(c.id) } }
                    }
                }, onActivate: { selectRadioSource(rid) })
            }
        }

        browseTopBar(hasLeft: enabledRadio.count > 1 || !regionRadios.isEmpty) {
                radioSourceSegment
            } search: {
                webSearchField(
                    placeholder: tr("电台或链接", "Radio or link"),
                    text: $radioQuery,
                    history: state.radioHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { submitRadioQuery() },
                    onClear: { radioQuery = ""; state.exitRadioSearch() },
                    onSelectHistory: { kw in radioQuery = kw; submitRadioQuery() },
                    onClearHistory: { state.clearRadioHistory() }
                )
            }
            .animation(.snappy(duration: 0.2), value: collapsePlainRadio)

            let isRadioRemote = state.features.feedIsRemote(kind: "radio", id: state.radioSource)
            let radioBusy = state.radioLoading || (state.isLoading && !state.isConnected)
            if isRadioRemote && state.radioBoards.isEmpty && radioBusy && !state.radioSearchMode {
                chipSkeletonRow
                    .transition(.opacity)
            } else if state.radioSearchMode || (isRadioRemote && !state.radioBoards.isEmpty) || (!isRadioRemote && !state.radios.isEmpty) {
                ShellHScrollChips(pal: pal) {
                    if state.radioSearchMode {
                        webChip(tr("搜索结果 · \(state.radioSearchResults.count)", "Results · \(state.radioSearchResults.count)"), active: true) {}
                    }
                    if isRadioRemote {
                        ForEach(state.radioBoards) { b in
                            let active = !state.radioSearchMode && state.activeRadioBoard == b.id
                            webChip(b.name, active: active) {
                                guard !active || state.radios.isEmpty || state.radioError != nil else { return }
                                Task { await state.loadRadioBoard(b.id) }
                            }
                        }
                    } else if !state.radioSearchMode {
                        webChip(tr("全部 (\(state.radios.count))", "All (\(state.radios.count))"), active: radioCategory.isEmpty) {
                            radioCategory = ""
                        }
                        ForEach(state.radioCategories, id: \.self) { cat in
                            let count = state.radios.filter { $0.displayCategory == cat }.count
                            webChip("\(cat) (\(count))", active: radioCategory == cat) {
                                radioCategory = cat
                            }
                        }
                    }
                }
                .transition(.opacity)
            }

            listSurface(isLoading: state.radioLoading || (state.isLoading && !state.isConnected), hasContent: !filteredRadios.isEmpty, colCount: colCount) {
                if let err = resolvedTabError(state.radioError), filteredRadios.isEmpty {
                    tabErrorSurface(err) { refreshCurrentTab() }
                } else if filteredRadios.isEmpty {
                    emptySurfaceText(state.radioSearchMode ? tr("没有匹配的电台", "No matching stations") : tr("没有匹配的电台", "No matching stations"))
                } else {
                    responsiveTrackGrid(
                        tracks: filteredRadios,
                        colCount: colCount,
                        isCompact: isCompact,
                        badge: { _ in "" },
                        onPlay: { idx in state.playTracks([filteredRadios[idx]], startIndex: 0) }
                    )
                }
            }
    }

    // MARK: - Panel 5: 我的 (Mine)

    func onlinePlaylistRow(pl: TrackItem, badge: String = "", onOpen: @escaping () -> Void, onPlayNow: @escaping () -> Void) -> some View {
        let isLibDir = pl.source == "_libdir", isLocal = pl.source == "_local"
        let sub = pl.artist.isEmpty ? (isLibDir ? tr("目录", "Folder") : tr("在线歌单", "Playlist")) : pl.artist
        let item = TrackItem(key: pl.key, kind: "playlist", title: pl.title, artist: sub, source: pl.source, rid: pl.rid, pic: pl.pic, url: "")
        return WebStyleTrackRow(pal: pal, track: item, badgeText: badge, onPlay: onOpen, onCoverPlay: onPlayNow, customMenu: {
            var items = [MuzikoContextItem(title: tr("立即播放", "Play"), symbol: "play.fill", action: onPlayNow)]
            let localPl = isLocal ? state.playlists.first(where: { $0.id == pl.rid }) : nil
            if !isLibDir && state.features.canWriteLibrary && (!isLocal || (localPl?.items.contains(where: \.isDownloadable) == true)) {
                items.append(MuzikoContextItem(title: tr("下载歌单", "Download"), symbol: "arrow.down.to.line") {
                    let dlDir = tr("歌单", "Playlists") + "/" + (localPl?.name ?? pl.title)
                    if let localPl { state.enqueueDownloads(localPl.items, dir: dlDir) }
                    else { Task { if let tracks = await state.fetchOnlinePlaylistForQueue(pl) { state.enqueueDownloads(tracks, dir: dlDir) } } }
                })
            }
            if let localPl {
                if localPl.items.contains(where: { $0.kind != "radio" && $0.kind != "podcast" }) {
                    let push = pushMenuItems(name: localPl.name, items: localPl.items)
                    if !push.isEmpty { items.append(.divider()); items.append(contentsOf: push) }
                }
                items.append(.divider())
                items.append(MuzikoContextItem(title: tr("重新命名", "Rename"), symbol: "pencil") { renamePlaylistName = localPl.name; renamePlaylistTarget = localPl })
                items.append(MuzikoContextItem(title: tr("删除歌单", "Delete"), symbol: "trash", isDestructive: true) { deletePlaylistTarget = localPl })
            } else if isLibDir {
                #if os(macOS)
                if !state.features.isRemote {
                    items.append(MuzikoContextItem(title: tr("打开目录", "Folder"), symbol: "folder") {
                        let root = state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir
                        let path = pl.rid == "." ? root : (root as NSString).appendingPathComponent(pl.rid)
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    })
                }
                #endif
                if !AppState.isPodcastDir(pl.rid) {
                    let push = pushMenuItems(dir: pl.rid)
                    if !push.isEmpty { items.append(.divider()); items.append(contentsOf: push) }
                }
            } else {
                items.append(MuzikoContextItem(title: tr("存为歌单", "Save"), symbol: "text.badge.plus") {
                    Task { await state.importOnlinePlaylistAsLocal(pl) }
                })
                let push = pushMenuItems(name: pl.title, fromSource: pl.source, fromId: pl.rid)
                if !push.isEmpty { items.append(.divider()); items.append(contentsOf: push) }
            }
            return items
        })
    }

    func pushMenuItems(dir: String = "", name: String? = nil, items: [TrackItem]? = nil, fromSource: String = "", fromId: String = "") -> [MuzikoContextItem] {
        guard !state.libraryPushing else { return [] }
        return state.exportablePlaylistSources.filter { $0 != fromSource }.map { s in
            let sl = state.features.sourceShortName(s)
            return MuzikoContextItem(title: tr("推至\(sl)", "→\(sl)"), symbol: "arrow.up.right") {
                Task { await state.pushPlaylist(source: s, name: name, items: items, dir: dir, fromSource: fromSource, fromId: fromId) }
            }
        }
    }

    func syncMineMode() {
        mineMode = state.resolvedMineMode(preserving: mineMode)
        if case .cloudPlaylists(let src) = mineMode, state.vipsLoaded, state.cloudPlaylists[src] == nil {
            Task { await state.loadCloudPlaylists(source: src) }
        }
    }

    @ViewBuilder
    func minePanel(colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let q = mineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cloudSrcs = state.loggedInUserPlaylistSources
            webSearchField(
                placeholder: tr("名称、歌手或天书", "Name, artist, or Tianshu"),
                text: $mineQuery,
                maxPopoverHeight: popMaxH,
                onSubmit: {
                    dismissKeyboard()
                    let raw = mineQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    let empty: Bool = {
                        switch mineMode {
                        case .localPlaylists: return !state.playlists.contains { $0.name.lowercased().contains(q) }
                        case .cloudPlaylists(let s): return !(state.cloudPlaylists[s] ?? []).contains { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) }
                        case .podcast: return !state.podcastSubs.contains { $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) } && !state.podcastFavEpisodes.contains { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) }
                        default: return activeMineTracks.isEmpty
                        }
                    }()
                    if !raw.isEmpty && empty {
                        Task {
                            do { if try await state.transferImport(kind: "", text: raw, probe: true) { mineQuery = "" } }
                            catch { state.showToast(error.localizedDescription, isError: true) }
                        }
                    }
                },
                onClear: { mineQuery = "" }
            )

            ShellHScrollChips(pal: pal) {
                webChip(state.mineSegmentTitle(for: .history), active: mineMode == .history) {
                    mineMode = .history
                    state.setMineTab("hist")
                }
                webChip(state.mineSegmentTitle(for: .favorites), active: mineMode == .favorites) {
                    mineMode = .favorites
                    state.setMineTab("fav")
                }
                if state.features.podcast && state.hasPodcastCollections {
                    webChip(state.mineSegmentTitle(for: .podcast), active: mineMode == .podcast) {
                        mineMode = .podcast
                        state.setMineTab("podcast")
                    }
                }
                if state.features.radio && !state.radioSubs.isEmpty {
                    webChip(state.mineSegmentTitle(for: .radio), active: mineMode == .radio) {
                        mineMode = .radio
                        state.setMineTab("radio")
                    }
                }
                webChip(state.mineSegmentTitle(for: .localPlaylists), active: mineMode == .localPlaylists) {
                    mineMode = .localPlaylists
                    state.setMineTab("localpls")
                }
                if state.features.online {
                    ForEach(cloudSrcs, id: \.self) { src in
                        webChip(state.mineSegmentTitle(for: .cloudPlaylists(src)), active: mineMode == .cloudPlaylists(src)) {
                            mineMode = .cloudPlaylists(src)
                            state.setMineTab("cloud:\(src)")
                            if state.cloudPlaylists[src] == nil {
                                Task { await state.loadCloudPlaylists(source: src) }
                            }
                        }
                    }
                }
            }

            let mineHasContent: Bool = {
                switch mineMode {
                case .localPlaylists:
                    return !(q.isEmpty ? state.playlists : state.playlists.filter { $0.name.lowercased().contains(q) }).isEmpty
                case .cloudPlaylists(let src):
                    let allPls = state.cloudPlaylists[src] ?? []
                    return !(q.isEmpty ? allPls : allPls.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) }).isEmpty
                case .podcast:
                    let hasSubs = !(q.isEmpty ? state.podcastSubs : state.podcastSubs.filter { $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) }).isEmpty
                    let hasEps = !(q.isEmpty ? state.podcastFavEpisodes : state.podcastFavEpisodes.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) }).isEmpty
                    return hasSubs || hasEps
                default:
                    return !activeMineTracks.isEmpty
                }
            }()
            listSurface(hasContent: mineHasContent, colCount: colCount) {
                if mineMode == .localPlaylists {
                    let filteredPls = state.sorted(q.isEmpty ? state.playlists : state.playlists.filter { $0.name.lowercased().contains(q) }, title: \.name)
                    if filteredPls.isEmpty {
                        emptySurfaceText(q.isEmpty ? mineMode.emptyMessage : tr("没有匹配的歌单", "No matching playlists"))
                    } else {
                        let localItems = filteredPls.map { pl in
                            TrackItem(
                                key: "_local:\(pl.id)", kind: "playlist", title: pl.name,
                                artist: pl.items.isEmpty ? tr("空歌单", "Empty") : tr("\(pl.items.count) 首", "\(pl.items.count) tracks"),
                                source: "_local", rid: pl.id, pic: pl.items.first(where: { !$0.pic.isEmpty })?.pic ?? "", url: ""
                            )
                        }
                        responsiveTrackGrid(tracks: localItems, colCount: colCount, isCompact: isCompact)
                    }
                } else if case .cloudPlaylists(let src) = mineMode {
                    let allPls = state.cloudPlaylists[src] ?? []
                    let filteredPls = state.sorted(q.isEmpty ? allPls : allPls.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) })
                    if let err = resolvedTabError(state.cloudPlErrors[src]), allPls.isEmpty, !state.cloudPlLoading.contains(src) {
                        tabErrorSurface(err) { Task { await state.loadCloudPlaylists(source: src, refresh: true) } }
                    } else if filteredPls.isEmpty {
                        let cloudBusy = !state.vipsLoaded || state.cloudPlLoading.contains(src)
                        VStack(spacing: 10) {
                            emptySurfaceText(cloudBusy ? tr("正在加载云端歌单…", "Loading cloud playlists…") : (q.isEmpty ? mineMode.emptyMessage : tr("没有匹配的歌单", "No matching playlists")))
                            if q.isEmpty && !cloudBusy {
                                MuzikoBtn(tr("重新加载", "Reload"), pal: pal, variant: .secondary, size: .sm) {
                                    Task { await state.loadCloudPlaylists(source: src, refresh: true) }
                                }
                            }
                        }
                        .task(id: src) { if state.vipsLoaded && state.cloudPlaylists[src] == nil && state.cloudPlErrors[src] == nil { await state.loadCloudPlaylists(source: src) } }
                    } else {
                        responsiveTrackGrid(tracks: filteredPls, colCount: colCount, isCompact: isCompact)
                    }
                } else if mineMode == .podcast {
                    let filteredSubs = state.sorted(q.isEmpty ? state.podcastSubs : state.podcastSubs.filter { $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) }, title: \.name)
                    let filteredEps = state.sorted(q.isEmpty ? state.podcastFavEpisodes : state.podcastFavEpisodes.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) })
                    if filteredSubs.isEmpty && filteredEps.isEmpty {
                        emptySurfaceText(q.isEmpty ? mineMode.emptyMessage : tr("没有匹配的曲目", "No matching tracks"))
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            if !filteredSubs.isEmpty {
                                let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: max(1, colCount))
                                LazyVGrid(columns: columns, spacing: 4) {
                                    ForEach(filteredSubs) { feed in
                                        podcastFeedRow(
                                            feed: feed,
                                            badge: tr("订阅", "Show"),
                                            onOpen: { playPodcastFeed(feed, openQueue: true) },
                                            onPlayLatest: { playPodcastFeed(feed, openQueue: false) }
                                        )
                                    }
                                }
                            }
                            if !filteredEps.isEmpty {
                                responsiveTrackGrid(
                                    tracks: filteredEps,
                                    colCount: colCount,
                                    isCompact: isCompact,
                                    badge: { $0.sourceLabel },
                                    onPlay: { idx in state.playTracks(filteredEps, startIndex: idx) }
                                )
                            }
                        }
                    }
                } else {
                    let tracks = activeMineTracks
                    if tracks.isEmpty {
                        emptySurfaceText(q.isEmpty ? mineMode.emptyMessage : tr("没有匹配的曲目", "No matching tracks"))
                    } else {
                        responsiveTrackGrid(
                            tracks: tracks,
                            colCount: colCount,
                            isCompact: isCompact,
                            badge: { $0.sourceLabel },
                            onPlay: { idx in state.playMineTrack(mode: mineMode, index: idx, tracks: tracks) }
                        )
                    }
                }
            }
    }
}

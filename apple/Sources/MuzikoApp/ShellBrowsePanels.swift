#if os(macOS) || os(iOS)
import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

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
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(active ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.muzikoPlain)
    }

    func segBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .padding(4)
            .frame(height: 46)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(pal.line, lineWidth: 1))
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
        ForEach([64, 82, 68, 76, 60], id: \.self) { w in
            Capsule()
                .fill(pal.card.opacity(0.65))
                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                .frame(width: CGFloat(w), height: 40)
        }
    }

    func discoverPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let entries: [(id: String, name: String)] = [("", tr("全部", "All"))] + state.features.onlineSources.map { ($0, state.features.sourceShortName($0)) }
        let collapse = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: entries.map(\.name), regionLabels: [])
        return VStack(alignment: .leading, spacing: 14) {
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
                    placeholder: tr("歌曲或歌手", "Song or artist"),
                    text: $onlineQuery,
                    history: state.searchHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { Task { await state.searchOnline(query: onlineQuery) } },
                    onClear: { onlineQuery = ""; state.onlineSearchMode = false },
                    onSelectHistory: { kw in onlineQuery = kw; Task { await state.searchOnline(query: kw) } },
                    onClearHistory: { state.clearSearchHistory() }
                )
            }
            .animation(.snappy(duration: 0.2), value: collapse)

            boardTabsBar

            listSurface(isLoading: state.onlineLoading || (state.isLoading && !state.isConnected), hasContent: !activeOnlineTracks.isEmpty, colCount: colCount) {
                if let err = state.onlineError, activeOnlineTracks.isEmpty {
                    errorSurfaceView(tr("加载失败：\(err)", "Failed to load: \(err)"))
                } else if activeOnlineTracks.isEmpty {
                    emptySurfaceText(state.onlineSearchMode ? tr("未找到匹配结果", "No matching results") : tr("选择榜单或输入歌名搜索", "Pick a chart or search songs"))
                } else {
                    responsiveTrackGrid(
                        tracks: activeOnlineTracks,
                        colCount: colCount,
                        isCompact: isCompact,
                        badge: { state.onlineSearchMode && state.selectedOnlineSource.isEmpty ? TrackItem.providerName($0.source) : "" },
                        onPlay: { idx in
                            if state.onlineSearchMode { state.playInsertNext(activeOnlineTracks[idx]) }
                            else { state.playTracks(activeOnlineTracks, startIndex: idx) }
                        },
                        onAppearIndex: { idx in
                            if !state.onlineSearchMode && state.boardHasMore && idx >= activeOnlineTracks.count - 6 {
                                Task { await state.loadMoreBoard() }
                            }
                        }
                    )
                }
            }

            if !state.onlineSearchMode && state.boardHasMore {
                loadMoreButton(tr("加载更多", "Load more"), isLoading: state.boardLoadingMore) {
                    Task { await state.loadMoreBoard() }
                }
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    var boardTabsBar: some View {
        let boards = state.filteredBoards
        let busy = state.onlineLoading || (state.isLoading && !state.isConnected)
        if state.onlineSearchMode || !boards.isEmpty || busy {
            let target: String? = state.onlineSearchMode ? "__search__" : (state.activeBoardID.isEmpty ? nil : state.activeBoardID)
            ShellHScrollChips(pal: pal, scrollTarget: target) {
                if state.onlineSearchMode {
                    webChip(tr("搜索结果 · \(state.searchTracks.count)", "Results · \(state.searchTracks.count)"), active: true) {}
                        .id("__search__")
                }
                if boards.isEmpty && busy && !state.onlineSearchMode {
                    chipSkeletonRow
                } else {
                    ForEach(boards) { board in
                        let active = !state.onlineSearchMode && state.activeBoardID == board.id
                        webChip(board.name, active: active) {
                            guard !active || activeOnlineTracks.isEmpty || state.onlineError != nil else { return }
                            state.onlineSearchMode = false
                            Task { await state.loadBoard(board.id) }
                        }
                        .id(board.id)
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
            state.activeBoardID = ""
            state.boardTracks = []
            state.boardHasMore = false
        }
    }


    // MARK: - Panel 2: 曲库 (Library)

    func libraryPanel(colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            if isImportingAudio {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(tr("正在从「文件」安全导入音频...", "Importing audio from Files..."))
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

            let hasDirs = !state.localDirs.isEmpty || (!state.localDirsLoaded && state.lastHasLocalDirs)
            browseTopBar(hasLeft: hasDirs) {
                let opts: [DropOption] = [DropOption(id: "", title: tr("全部 (\(state.localTotal > 0 ? state.localTotal : state.localTracks.count))", "All (\(state.localTotal > 0 ? state.localTotal : state.localTracks.count))"), active: state.selectedLocalDir.isEmpty) { Task { await state.loadLocalPage(reset: true, dir: "") } }]
                    + [.divider("__dirs__")] + state.localDirs.map { dir in
                        let label = state.localDirCounts[dir].map { "\(dir) (\($0))" } ?? dir
                        return DropOption(id: dir, title: label, active: state.selectedLocalDir == dir) { Task { await state.loadLocalPage(reset: true, dir: dir) } }
                    }
                dropMenuButton(state.selectedLocalDir.isEmpty ? tr("全部", "All") : state.selectedLocalDir, options: opts)
                    .disabled(state.localDirs.isEmpty)
            } search: {
                webSearchField(
                    placeholder: tr("歌曲、歌手或音源", "Song, artist, or source"),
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
            }

            listSurface(isLoading: (state.localScanning || state.isLoading) && state.localTracks.isEmpty, hasContent: !state.localTracks.isEmpty, colCount: colCount) {
                if let err = state.localError {
                    errorSurfaceView(tr("本地曲库加载失败：\(err)", "Failed to load library: \(err)"))
                } else if state.localTracks.isEmpty {
                    if !state.features.isRemote && state.localQuery.isEmpty && state.selectedLocalDir.isEmpty {
                        VStack(spacing: 12) {
                            Text(tr("暂无本地音频", "No local tracks"))
                                .font(.system(size: 15))
                                .foregroundStyle(pal.text3)
                            #if os(macOS)
                            MuzikoBtn(tr("选择目录", "Choose Folder"), pal: pal, variant: .primary, size: .md) { pickMusicFolder() }
                            #else
                            if !isImportingAudio {
                                MuzikoBtn(tr("导入音频", "Import Audio"), pal: pal, variant: .primary, size: .md) {
                                    fileImportMode = .audio
                                    showFileImporter = true
                                }
                            }
                            #endif
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                    } else {
                        emptySurfaceText(state.features.isRemote ? tr("远程曲库暂无音频", "No tracks in remote library") : tr("没有匹配的曲目", "No matching tracks"))
                    }
                } else {
                    responsiveTrackGrid(
                        tracks: state.localTracks,
                        colCount: colCount,
                        isCompact: isCompact,
                        badge: { _ in "" },
                        onPlay: { idx in state.playTracks(state.localTracks, startIndex: idx) },
                        onAppearIndex: { idx in
                            if idx >= state.localTracks.count - 15 && state.localTracks.count < state.localTotal {
                                Task { await state.loadLocalPage(reset: false) }
                            }
                        }
                    )
                }
            }

            if state.localRemaining > 0 {
                loadMoreButton(tr("加载更多（剩余 \(state.localRemaining) 首）", "Load more (\(state.localRemaining) left)"), isLoading: state.localLoadingMore) {
                    Task { await state.loadLocalPage(reset: false) }
                }
            }
        }
    }


    // MARK: - Panel 3: 播客 (Podcast)

    func podcastPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        podcastChannelsView(winW: winW, hPad: hPad, colCount: colCount, popMaxH: popMaxH)
    }

    /// 播客二级结构 · 第一层：频道浏览（源/地区 + 分类胶囊 + 双列频道卡片）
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

        return VStack(alignment: .leading, spacing: 14) {
            browseTopBar(hasLeft: showPodSourceSeg) {
                podcastSourceSegment
            } search: {
                webSearchField(
                    placeholder: tr("播客或网址", "Podcast or URL"),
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
            if state.podcastSearchMode || (isPodRemote && (!state.podcastBoards.isEmpty || podBusy)) {
                let podTarget: String? = state.podcastSearchMode ? "__search__" : state.activePodcastGenre
                ShellHScrollChips(pal: pal, scrollTarget: podTarget) {
                    if state.podcastSearchMode {
                        webChip(tr("搜索结果 · \(state.podcastSearchResults.count)", "Results · \(state.podcastSearchResults.count)"), active: true) {}
                            .id("__search__")
                    }
                    if isPodRemote {
                        if state.podcastBoards.isEmpty && podBusy && !state.podcastSearchMode {
                            chipSkeletonRow
                        } else {
                            ForEach(state.podcastBoards) { board in
                                let active = !state.podcastSearchMode && state.activePodcastGenre == board.id
                                webChip(board.name, active: active) {
                                    guard !active || state.podcastFeeds.isEmpty || state.podcastError != nil else { return }
                                    Task { await state.loadPodcastBoard(genre: board.id, autoLoadFirst: false) }
                                }
                                .id(board.id)
                            }
                        }
                    }
                }
            } else if !isPodRemote && presetCats.count >= 2 {
                ShellHScrollChips(pal: pal, scrollTarget: podcastPresetCat.isEmpty ? "__all__" : podcastPresetCat) {
                    webChip(tr("全部 (\(state.podcastFeeds.count))", "All (\(state.podcastFeeds.count))"), active: podcastPresetCat.isEmpty) {
                        podcastPresetCat = ""
                    }
                    .id("__all__")
                    ForEach(presetCats, id: \.self) { cat in
                        let count = state.podcastFeeds.filter { $0.category == cat }.count
                        webChip("\(cat) (\(count))", active: podcastPresetCat == cat) {
                            podcastPresetCat = cat
                        }
                        .id(cat)
                    }
                }
                .transition(.opacity)
            }

            listSurface(isLoading: state.podcastLoading || (state.isLoading && !state.isConnected), hasContent: !visibleFeeds.isEmpty, colCount: colCount) {
                if let err = state.podcastError, visibleFeeds.isEmpty {
                    errorSurfaceView(tr("加载失败：\(err)", "Failed to load: \(err)"))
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
    }

    func podcastFeedRow(feed: PodcastFeed, badge: String = "", onOpen: @escaping () -> Void, onPlayLatest: @escaping () -> Void) -> some View {
        let isPlaying = player.currentTrack?.kind == "podcast" && !feed.url.isEmpty && player.currentTrack?.feedUrl == feed.url
        let isLoading = state.loadingPodcastURL == feed.url
        let isHovered = hoveredFeedID == feed.id
        return HStack(spacing: 12) {
            ZStack {
                pal.artBg
                if let url = URL(string: feed.pic), !feed.pic.isEmpty {
                    CoverImage(url: url) { phase in
                        if case .success(let img) = phase {
                            img.resizable().scaledToFill()
                        } else {
                            Image(systemName: "mic")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(pal.text3)
                        }
                    }
                } else {
                    Image(systemName: "mic")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(pal.text3)
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(isPlaying ? pal.accent : Color.clear, lineWidth: isPlaying ? 1.25 : 0))

            VStack(alignment: .leading, spacing: 2) {
                Text(feed.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isPlaying ? pal.accent : pal.text)
                    .lineLimit(1)
                Text(feed.category.isEmpty ? tr("播客", "Podcast") : feed.category)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if !badge.isEmpty {
                Text(badge)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(pal.text2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(pal.cardHover, in: Capsule())
                    .overlay(Capsule().stroke(pal.line, lineWidth: 0.75))
            }

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 34, height: 34)
            } else {
                MuzikoIconBtn("play.fill", pal: pal, size: 34, iconSize: 12.5, weight: .semibold, tint: isPlaying ? pal.accent : pal.text3, action: onPlayLatest)
                    .help(tr("播放播客", "Play podcast"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(isPlaying ? pal.accentSoft : (isHovered ? pal.cardHover : Color.clear)))
        .contentShape(Rectangle())
        .onHover { hoveredFeedID = $0 ? feed.id : (hoveredFeedID == feed.id ? nil : hoveredFeedID) }
        .onTapGesture(perform: onOpen)
        .muzikoContextMenu(accent: pal.accent) {
            let subbed = state.isPodcastSubscribed(feed)
            return [
                MuzikoContextItem(title: tr("立即播放", "Play Now"), symbol: "play.fill", action: onPlayLatest),
                MuzikoContextItem(title: subbed ? tr("取消订阅", "Unfollow") : tr("订阅频道", "Follow Show"), symbol: subbed ? "heart.slash" : "heart") {
                    _ = state.togglePodcastSub(feed)
                }
            ]
        }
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
                        Task { if state.radioSource != rid { await state.loadRadioSource(rid, country: c.id) } else { await state.setRadioCountry(c.id) } }
                    }
                }, onActivate: { selectRadioSource(rid) })
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            browseTopBar(hasLeft: enabledRadio.count > 1 || !regionRadios.isEmpty) {
                radioSourceSegment
            } search: {
                webSearchField(
                    placeholder: tr("电台或网址", "Radio or URL"),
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
            if state.radioSearchMode || (isRadioRemote && (!state.radioBoards.isEmpty || radioBusy)) || (!isRadioRemote && !state.radios.isEmpty) {
                let radioTarget: String? = state.radioSearchMode ? "__search__" : (isRadioRemote ? state.activeRadioBoard : (radioCategory.isEmpty ? "__all__" : radioCategory))
                ShellHScrollChips(pal: pal, scrollTarget: radioTarget) {
                    if state.radioSearchMode {
                        webChip(tr("搜索结果 · \(state.radioSearchResults.count)", "Results · \(state.radioSearchResults.count)"), active: true) {}
                            .id("__search__")
                    }
                    if isRadioRemote {
                        if state.radioBoards.isEmpty && radioBusy && !state.radioSearchMode {
                            chipSkeletonRow
                        } else {
                            ForEach(state.radioBoards) { b in
                                let active = !state.radioSearchMode && state.activeRadioBoard == b.id
                                webChip(b.name, active: active) {
                                    guard !active || state.radios.isEmpty || state.radioError != nil else { return }
                                    Task { await state.loadRadioBoard(b.id) }
                                }
                                .id(b.id)
                            }
                        }
                    } else if !state.radioSearchMode {
                        webChip(tr("全部 (\(state.radios.count))", "All (\(state.radios.count))"), active: radioCategory.isEmpty) {
                            radioCategory = ""
                        }
                        .id("__all__")
                        ForEach(state.radioCategories, id: \.self) { cat in
                            let count = state.radios.filter { $0.displayCategory == cat }.count
                            webChip("\(cat) (\(count))", active: radioCategory == cat) {
                                radioCategory = cat
                            }
                            .id(cat)
                        }
                    }
                }
                .transition(.opacity)
            }

            listSurface(isLoading: state.radioLoading || (state.isLoading && !state.isConnected), hasContent: !filteredRadios.isEmpty, colCount: colCount) {
                if let err = state.radioError, filteredRadios.isEmpty {
                    errorSurfaceView(tr("加载失败：\(err)", "Failed to load: \(err)"))
                } else if filteredRadios.isEmpty {
                    emptySurfaceText(state.radioSearchMode ? tr("未找到匹配电台", "No matching stations") : tr("没有匹配的电台", "No matching stations"))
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
    }

    // MARK: - Panel 5: 我的 (Mine)

    func playlistMenuItems(for pl: PlaylistInfo) -> [MuzikoContextItem] {
        var items: [MuzikoContextItem] = [
            MuzikoContextItem(title: tr("新建歌单", "New Playlist"), symbol: "text.badge.plus") { playlistDialog = .create },
            MuzikoContextItem(title: tr("重新命名", "Rename"), symbol: "pencil") { playlistDialog = .rename(pl) }
        ]
        let pls = state.playlists
        if pls.count > 1, let idx = pls.firstIndex(where: { $0.id == pl.id }) {
            items.append(.divider())
            if idx > 0 { items.append(MuzikoContextItem(title: tr("向前移动", "Move Left"), symbol: "chevron.left") { Task { await state.movePlaylist(id: pl.id, to: idx - 1) } }) }
            if idx < pls.count - 1 { items.append(MuzikoContextItem(title: tr("向后移动", "Move Right"), symbol: "chevron.right") { Task { await state.movePlaylist(id: pl.id, to: idx + 1) } }) }
            if pls.count >= 5 && idx > 1 { items.append(MuzikoContextItem(title: tr("移到最前", "Move to Front"), symbol: "chevron.left.to.line") { Task { await state.movePlaylist(id: pl.id, to: 0) } }) }
        }
        items.append(.divider())
        items.append(MuzikoContextItem(title: tr("删除歌单", "Delete"), symbol: "trash", isDestructive: true) { playlistDialog = .delete(pl) })
        return items
    }

    func syncMineMode() {
        mineMode = state.resolvedMineMode(preserving: mineMode)
    }

    func minePanel(colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let q = mineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return VStack(alignment: .leading, spacing: 14) {
            webSearchField(
                placeholder: tr("筛选当前列表", "Filter current list"),
                text: $mineQuery,
                maxPopoverHeight: popMaxH,
                onSubmit: { dismissKeyboard() },
                onClear: { mineQuery = "" }
            )

            ShellHScrollChips(pal: pal, scrollTarget: mineMode.scrollID) {
                webChip(state.mineSegmentTitle(for: .history), active: mineMode == .history) {
                    mineMode = .history
                    state.setMineTab("hist")
                }.id("hist")
                webChip(state.mineSegmentTitle(for: .favorites), active: mineMode == .favorites) {
                    mineMode = .favorites
                    state.setMineTab("fav")
                }.id("fav")
                if state.features.podcast && state.hasPodcastCollections {
                    webChip(state.mineSegmentTitle(for: .podcast), active: mineMode == .podcast) {
                        mineMode = .podcast
                        state.setMineTab("podcast")
                    }.id("podcast")
                }
                if state.features.radio && !state.radioSubs.isEmpty {
                    webChip(state.mineSegmentTitle(for: .radio), active: mineMode == .radio) {
                        mineMode = .radio
                        state.setMineTab("radio")
                    }.id("radio")
                }
                ForEach(state.playlists) { pl in
                    webChip(state.mineSegmentTitle(for: .playlist(pl.id)), active: mineMode == .playlist(pl.id)) {
                        mineMode = .playlist(pl.id)
                    }
                    .muzikoContextMenu(accent: pal.accent) { playlistMenuItems(for: pl) }
                    .id("pl:\(pl.id)")
                }
            }

            listSurface {
                if mineMode == .podcast {
                    let filteredSubs = q.isEmpty ? state.podcastSubs : state.podcastSubs.filter { $0.name.lowercased().contains(q) || $0.category.lowercased().contains(q) }
                    let filteredEps = q.isEmpty ? state.podcastFavEpisodes : state.podcastFavEpisodes.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) }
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
                        let plID = activePlaylist?.id
                        responsiveTrackGrid(
                            tracks: tracks,
                            colCount: colCount,
                            isCompact: isCompact,
                            badge: { $0.sourceLabel },
                            onPlay: { idx in state.playMineTrack(mode: mineMode, index: idx, tracks: tracks) },
                            onRemoveFromPlaylist: plID.map { pid in
                                { item in
                                    Task { await state.removeFromPlaylist(playlistID: pid, trackKey: item.key) }
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}
#endif

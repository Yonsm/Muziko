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
        func estW(_ s: String) -> CGFloat { s.reduce(0) { $0 + ($1.isASCII ? 8.0 : 14.0) } }
        let plainW = plainLabels.reduce(CGFloat(0)) { $0 + estW($1) + 24 }
        let regionW = regionLabels.reduce(CGFloat(0)) { $0 + estW($1) + 36 }
        let gaps = CGFloat(max(0, plainLabels.count + regionLabels.count - 1)) * 3
        let expandedW = plainW + regionW + gaps + 12
        let avail = winW - hPad * 2 - 76 - 20 - 170
        return expandedW > avail
    }

    func segButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(active ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.muzikoPlain)
    }

    func segBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .padding(5)
            .frame(height: 52)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(pal.line, lineWidth: 1))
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
            HStack(spacing: 10) {
                if state.features.onlineSources.count > 1 {
                    segBar {
                        if collapse {
                            let curName = entries.first(where: { $0.id == state.selectedOnlineSource })?.name ?? entries[0].name
                            regionSegButton(curName, active: true, multi: false, onActivate: {}, onToggleDrop: { showOnlineSourcePop.toggle() })
                                .popover(isPresented: $showOnlineSourcePop, arrowEdge: muzikoPopoverArrowEdge) {
                                    selectionPopover(entries.map { e in
                                        DropOption(id: e.id.isEmpty ? "__all__" : e.id, title: e.name, active: state.selectedOnlineSource == e.id) {
                                            showOnlineSourcePop = false
                                            applyOnlineSource(e.id)
                                        }
                                    }, maxHeight: popMaxH)
                                }
                        } else {
                            ForEach(entries, id: \.id) { e in
                                segButton(e.name, active: state.selectedOnlineSource == e.id) { applyOnlineSource(e.id) }
                            }
                        }
                    }
                    .transition(.opacity)
                }

                webSearchField(
                    placeholder: tr("歌曲或歌手", "Song or artist"),
                    text: $onlineQuery,
                    history: state.searchHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: {
                        Task { await state.searchOnline(query: onlineQuery) }
                    },
                    onClear: {
                        onlineQuery = ""
                        state.onlineSearchMode = false
                    },
                    onSelectHistory: { kw in
                        onlineQuery = kw
                        Task { await state.searchOnline(query: kw) }
                    },
                    onClearHistory: {
                        state.clearSearchHistory()
                    }
                )

                webAccentButton(tr("搜索", "Search")) {
                    dismissKeyboard()
                    Task { await state.searchOnline(query: onlineQuery) }
                }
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
            ShellHScrollChips(pal: pal) {
                if state.onlineSearchMode {
                    webChip(tr("搜索结果 · \(state.searchTracks.count)", "Results · \(state.searchTracks.count)"), active: true) {}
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

            HStack(spacing: 12) {
                if !state.localDirs.isEmpty || (!state.localDirsLoaded && state.lastHasLocalDirs) {
                    dropTriggerButton(state.selectedLocalDir.isEmpty ? tr("全部", "All") : state.selectedLocalDir, isPresented: $showLocalDirMenu)
                        .disabled(state.localDirs.isEmpty)
                        .popover(isPresented: $showLocalDirMenu, arrowEdge: muzikoPopoverArrowEdge) {
                            let opts: [DropOption] = [DropOption(id: "", title: tr("全部 (\(state.localTotal > 0 ? state.localTotal : state.localTracks.count))", "All (\(state.localTotal > 0 ? state.localTotal : state.localTracks.count))"), active: state.selectedLocalDir.isEmpty) { showLocalDirMenu = false; Task { await state.loadLocalPage(reset: true, dir: "") } }]
                                + [.divider("__dirs__")] + state.localDirs.map { dir in
                                    let label = state.localDirCounts[dir].map { "\(dir) (\($0))" } ?? dir
                                    return DropOption(id: dir, title: label, active: state.selectedLocalDir == dir) { showLocalDirMenu = false; Task { await state.loadLocalPage(reset: true, dir: dir) } }
                                }
                            selectionPopover(opts, minWidth: 196, maxWidth: 290, maxHeight: popMaxH)
                        }
                }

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

                webAccentButton(tr("搜索", "Search")) {
                    dismissKeyboard()
                    Task { if let tab = await state.loadLocalPage(reset: true, query: localQueryInput) { localQueryInput = ""; if let t = MuzikoTab(rawValue: tab) { selectedTab = t } } }
                }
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
        let inEpisodes = podcastInEpisodes && state.selectedPodcastFeed != nil
        return VStack(spacing: 0) {
            if inEpisodes, let feed = state.selectedPodcastFeed {
                #if os(iOS)
                podcastEpisodesView(feed: feed, colCount: colCount, isCompact: isCompact)
                    .offset(x: podcastSwipeOffset)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 20, coordinateSpace: .global)
                            .onChanged { v in
                                if v.translation.width > 12 && v.translation.width > abs(v.translation.height) * 1.5 {
                                    podcastSwipeOffset = min((v.translation.width - 12) * 0.45, 96)
                                } else if podcastSwipeOffset != 0 {
                                    podcastSwipeOffset = 0
                                }
                            }
                            .onEnded { v in
                                let horizontal = v.translation.width > abs(v.translation.height) * 1.4
                                let shouldPop = horizontal && (v.translation.width > 72 || (v.predictedEndTranslation.width > 130 && v.translation.width > 36))
                                if shouldPop {
                                    podcastSwipeOffset = 0
                                    withAnimation(.easeOut(duration: 0.18)) { podcastInEpisodes = false }
                                } else if podcastSwipeOffset != 0 {
                                    withAnimation(.easeOut(duration: 0.16)) { podcastSwipeOffset = 0 }
                                }
                            }
                    )
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                #else
                podcastEpisodesView(feed: feed, colCount: colCount, isCompact: isCompact)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                #endif
            } else {
                podcastChannelsView(winW: winW, hPad: hPad, colCount: colCount, popMaxH: popMaxH)
                    .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: inEpisodes)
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
        let collapsePlain = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: plainPods.map { state.features.podcastSourceLabel($0) }, regionLabels: regionLabels)
        let multiPodSeg = (collapsePlain ? 1 : plainPods.count) + regionPods.count > 1
        let selectPodSource: (String) -> Void = { src in
            guard state.podcastSource != src || state.podcastSearchMode || state.podcastFeeds.isEmpty || state.podcastError != nil else { return }
            podcastPresetCat = ""
            Task { await state.loadPodcastSource(src, autoLoadFirst: false) }
        }
        let podcastSourceSegment = segBar {
            if collapsePlain, let firstPlain = plainPods.first {
                let activePlain = plainPods.first(where: { state.podcastSource == $0 })
                regionSegButton(state.features.podcastSourceLabel(activePlain ?? firstPlain), active: activePlain != nil, multi: multiPodSeg, onActivate: {
                    selectPodSource(activePlain ?? firstPlain)
                }, onToggleDrop: { showPodcastSourcePop.toggle() })
                    .popover(isPresented: $showPodcastSourcePop, arrowEdge: muzikoPopoverArrowEdge) {
                        selectionPopover(plainPods.map { src in
                            DropOption(id: src, title: state.features.podcastSourceLabel(src), active: state.podcastSource == src) {
                                showPodcastSourcePop = false
                                selectPodSource(src)
                            }
                        }, maxHeight: popMaxH)
                    }
            } else {
                ForEach(plainPods, id: \.self) { src in
                    segButton(state.features.podcastSourceLabel(src), active: multiPodSeg && state.podcastSource == src) {
                        selectPodSource(src)
                    }
                }
            }
            ForEach(Array(regionPods.enumerated()), id: \.element) { idx, rid in
                let popKey = "pod:\(rid)"
                let isPop = Binding<Bool>(get: { activeRegionPopID == popKey }, set: { activeRegionPopID = $0 ? popKey : nil })
                let opts = state.features.feedRegions(kind: "podcast", id: rid).map { ($0, TrackItem.regionDisplayName($0, isRadio: false)) }
                regionSegButton(regionLabels[idx], active: state.podcastSource == rid, multi: multiPodSeg, onActivate: {
                    selectPodSource(rid)
                }, onToggleDrop: { activeRegionPopID = (activeRegionPopID == popKey) ? nil : popKey })
                .popover(isPresented: isPop, arrowEdge: muzikoPopoverArrowEdge) {
                    selectionPopover(opts.map { c in
                        DropOption(id: c.0, title: c.1, active: state.podcastSource == rid && state.podcastCountry == c.0) {
                            activeRegionPopID = nil; podcastPresetCat = ""
                            Task { if state.podcastSource != rid { await state.loadPodcastSource(rid, country: c.0, autoLoadFirst: false) } else { await state.setPodcastCountry(c.0, autoLoadFirst: false) } }
                        }
                    }, minWidth: 148, maxHeight: popMaxH)
                }
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if showPodSourceSeg {
                    podcastSourceSegment
                        .transition(.opacity)
                }

                webSearchField(
                    placeholder: tr("播客或网址", "Podcast or URL"),
                    text: $podcastQuery,
                    history: state.podcastHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { submitPodcastQuery() },
                    onClear: {
                        podcastQuery = ""
                        state.exitPodcastSearch()
                    },
                    onSelectHistory: { kw in
                        podcastQuery = kw
                        submitPodcastQuery()
                    },
                    onClearHistory: {
                        state.clearPodcastHistory()
                    }
                )

                webAccentButton(tr("搜索", "Search")) {
                    dismissKeyboard()
                    submitPodcastQuery()
                }
            }
            .animation(.snappy(duration: 0.2), value: collapsePlain)

            let podBusy = state.podcastLoading || (state.isLoading && !state.isConnected)
            if state.podcastSearchMode || (isPodRemote && (!state.podcastBoards.isEmpty || podBusy)) {
                ShellHScrollChips(pal: pal) {
                    if state.podcastSearchMode {
                        webChip(tr("搜索结果 · \(state.podcastSearchResults.count)", "Results · \(state.podcastSearchResults.count)"), active: true) {}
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
                                    openPodcastFeed(feed)
                                },
                                onPlayLatest: { playPodcastFeed(feed) }
                            )
                        }
                    }
                }
            }
        }
    }

    /// 播客二级结构 · 第二层：单集详情页（返回与操作按钮已收拢至顶栏，对标 Web）
    func podcastEpisodesView(feed: PodcastFeed, colCount: Int, isCompact: Bool) -> some View {
        let episodes = visiblePodcastEpisodes
        return listSurface(isLoading: state.podcastLoading, hasContent: !episodes.isEmpty, colCount: colCount) {
            if let err = state.podcastError, episodes.isEmpty {
                errorSurfaceView(tr("加载失败：\(err)", "Failed to load: \(err)"))
            } else if episodes.isEmpty {
                emptySurfaceText(podcastUnplayedOnly ? tr("暂无未听节目", "No unheard episodes") : tr("暂无节目", "No episodes"))
            } else {
                responsiveTrackGrid(
                    tracks: episodes,
                    colCount: colCount,
                    isCompact: isCompact,
                    badge: { ep in state.isEpisodeFinished(ep) ? tr("已听", "Played") : "" },
                    onPlay: { idx in state.playTracks(episodes, startIndex: idx) }
                )
            }
        }
    }

    func podcastFeedRow(feed: PodcastFeed, onOpen: @escaping () -> Void, onPlayLatest: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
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

            VStack(alignment: .leading, spacing: 2) {
                Text(feed.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                Text(feed.category.isEmpty ? tr("播客", "Podcast") : feed.category)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            MuzikoIconBtn("play.fill", pal: pal, size: 34, iconSize: 12.5, weight: .semibold, tint: pal.text3, action: onPlayLatest)
                .help(tr("播放播客", "Play podcast"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .contextMenu {
            let subbed = state.isPodcastSubscribed(feed)
            Button(action: onPlayLatest) {
                Label(tr("立即播放", "Play Now"), systemImage: "play.fill")
            }
            Button {
                _ = state.togglePodcastSub(feed)
            } label: {
                Label(subbed ? tr("取消收藏", "Unfavorite") : tr("收藏频道", "Favorite"), systemImage: subbed ? "heart.slash" : "heart")
            }
        }
    }

    func submitPodcastQuery() {
        let raw = podcastQuery
        guard !raw.isEmpty else { return }
        Task {
            let res = await state.submitPodcastQuery(raw, autoLoadFirst: false)
            if res.isURL { podcastQuery = "" }
            if res.openedFeed { podcastInEpisodes = true }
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
        let collapsePlain = shouldCollapsePlainSources(winW: winW, hPad: hPad, plainLabels: plainRadios.map { state.features.radioSourceLabel($0) }, regionLabels: regionLabels)
        let multiRadioSeg = (collapsePlain ? 1 : plainRadios.count) + regionRadios.count > 1
        let selectRadioSource: (String) -> Void = { src in
            guard state.radioSource != src || state.radioSearchMode || state.radios.isEmpty || state.radioError != nil else { return }
            Task { await state.loadRadioSource(src) }
        }
        let radioSourceSegment = segBar {
            if collapsePlain, let firstPlain = plainRadios.first {
                let activePlain = plainRadios.first(where: { state.radioSource == $0 })
                regionSegButton(state.features.radioSourceLabel(activePlain ?? firstPlain), active: activePlain != nil, multi: multiRadioSeg, onActivate: {
                    selectRadioSource(activePlain ?? firstPlain)
                }, onToggleDrop: { showRadioSourcePop.toggle() })
                    .popover(isPresented: $showRadioSourcePop, arrowEdge: muzikoPopoverArrowEdge) {
                        selectionPopover(plainRadios.map { src in
                            DropOption(id: src, title: state.features.radioSourceLabel(src), active: state.radioSource == src) {
                                showRadioSourcePop = false
                                selectRadioSource(src)
                            }
                        }, maxHeight: popMaxH)
                    }
            } else {
                ForEach(plainRadios, id: \.self) { src in
                    segButton(state.features.radioSourceLabel(src), active: multiRadioSeg && state.radioSource == src) {
                        selectRadioSource(src)
                    }
                }
            }
            ForEach(Array(regionRadios.enumerated()), id: \.element) { idx, rid in
                let popKey = "rad:\(rid)"
                let isPop = Binding<Bool>(get: { activeRegionPopID == popKey }, set: { activeRegionPopID = $0 ? popKey : nil })
                let statics = state.features.feedRegions(kind: "radio", id: rid)
                let opts: [(id: String, name: String)] = statics.isEmpty ? state.radioRegionOptions : ([("", tr("全球", "Global"))] + statics.map { ($0.uppercased(), TrackItem.regionDisplayName($0, isRadio: true)) })
                regionSegButton(regionLabels[idx], active: state.radioSource == rid, multi: multiRadioSeg, onActivate: {
                    selectRadioSource(rid)
                }, onToggleDrop: { activeRegionPopID = (activeRegionPopID == popKey) ? nil : popKey })
                .popover(isPresented: isPop, arrowEdge: muzikoPopoverArrowEdge) {
                    selectionPopover(opts.map { c in
                        DropOption(id: c.id, title: c.name, active: state.radioSource == rid && state.radioCountry.uppercased() == c.id) {
                            activeRegionPopID = nil
                            Task { if state.radioSource != rid { await state.loadRadioSource(rid, country: c.id) } else { await state.setRadioCountry(c.id) } }
                        }
                    }, maxHeight: popMaxH)
                }
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if enabledRadio.count > 1 || !regionRadios.isEmpty {
                    radioSourceSegment
                        .transition(.opacity)
                }

                webSearchField(
                    placeholder: tr("电台或网址", "Radio or URL"),
                    text: $radioQuery,
                    history: state.radioHistory,
                    maxPopoverHeight: popMaxH,
                    onSubmit: { submitRadioQuery() },
                    onClear: {
                        radioQuery = ""
                        state.exitRadioSearch()
                    },
                    onSelectHistory: { kw in
                        radioQuery = kw
                        submitRadioQuery()
                    },
                    onClearHistory: {
                        state.clearRadioHistory()
                    }
                )

                webAccentButton(tr("搜索", "Search")) {
                    dismissKeyboard()
                    submitRadioQuery()
                }
            }
            .animation(.snappy(duration: 0.2), value: collapsePlain)

            let isRadioRemote = state.features.feedIsRemote(kind: "radio", id: state.radioSource)
            let radioBusy = state.radioLoading || (state.isLoading && !state.isConnected)
            if state.radioSearchMode || (isRadioRemote && (!state.radioBoards.isEmpty || radioBusy)) || (!isRadioRemote && !state.radios.isEmpty) {
                ShellHScrollChips(pal: pal) {
                    if state.radioSearchMode {
                        webChip(tr("搜索结果 · \(state.radioSearchResults.count)", "Results · \(state.radioSearchResults.count)"), active: true) {}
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

    func syncMineMode() {
        if case .playlist(let pid) = mineMode, state.playlists.contains(where: { $0.id == pid }) { return }
        let t = state.resolvedMineTab()
        mineMode = t == "hist" ? .history : (t == "podcast" ? .podcast : (t == "radio" ? .radio : .favorites))
    }

    var activeMineScrollID: String {
        switch mineMode {
        case .history: return "hist"
        case .favorites: return "fav"
        case .podcast: return "podcast"
        case .radio: return "radio"
        case .playlist(let id): return "pl:\(id)"
        }
    }

    func minePanel(colCount: Int, isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ShellHScrollChips(pal: pal, scrollTarget: activeMineScrollID) {
                segBar {
                    segButton(tr("最近播放", "Recent"), active: mineMode == .history) {
                        mineMode = .history
                        state.setMineTab("hist")
                    }.id("hist")
                    let favLabel = state.favorites.isEmpty ? tr("音乐收藏", "Music") : tr("音乐收藏 (\(state.favorites.count))", "Music (\(state.favorites.count))")
                    segButton(favLabel, active: mineMode == .favorites) {
                        mineMode = .favorites
                        state.setMineTab("fav")
                    }.id("fav")
                    if state.features.podcast {
                        let podCount = state.podcastSubs.count + state.podcastFavEpisodes.count
                        let podLabel = podCount == 0 ? tr("播客收藏", "Podcast") : tr("播客收藏 (\(podCount))", "Podcast (\(podCount))")
                        segButton(podLabel, active: mineMode == .podcast) {
                            mineMode = .podcast
                            state.setMineTab("podcast")
                        }.id("podcast")
                    }
                    if state.features.radio {
                        let radLabel = state.radioSubs.isEmpty ? tr("电台收藏", "Radio") : tr("电台收藏 (\(state.radioSubs.count))", "Radio (\(state.radioSubs.count))")
                        segButton(radLabel, active: mineMode == .radio) {
                            mineMode = .radio
                            state.setMineTab("radio")
                        }.id("radio")
                    }
                    ForEach(state.playlists) { pl in
                        let lbl = pl.items.isEmpty ? pl.name : "\(pl.name) (\(pl.items.count))"
                        segButton(lbl, active: mineMode == .playlist(pl.id)) {
                            mineMode = .playlist(pl.id)
                        }
                        .id("pl:\(pl.id)")
                        .contextMenu {
                            Button { playlistDialog = .rename(pl) } label: {
                                Label(tr("重新命名", "Rename"), systemImage: "pencil")
                            }
                            Button(role: .destructive) { playlistDialog = .delete(pl) } label: {
                                Label(tr("删除歌单", "Delete"), systemImage: "trash")
                            }
                        }
                    }
                }
            }

            listSurface {
                if mineMode == .podcast {
                    if state.podcastSubs.isEmpty && state.podcastFavEpisodes.isEmpty {
                        emptySurfaceText(tr("暂无播客收藏，在播客页或播放条点击爱心即可收藏", "No favorite podcasts yet"))
                    } else {
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: max(1, colCount))
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(Array(state.podcastFavEpisodes.enumerated()), id: \.element.id) { idx, ep in
                                WebStyleTrackRow(
                                    pal: pal,
                                    track: ep,
                                    badgeText: ep.sourceLabel,
                                    onPlay: { state.playTracks(state.podcastFavEpisodes, startIndex: idx) },
                                    onAddToPlaylist: { addToPlaylistTrack = ep },
                                    onShowTrackInfo: { trackInfoTarget = ep },
                                    isCompact: isCompact
                                )
                            }
                            ForEach(state.podcastSubs) { feed in
                                podcastFeedRow(
                                    feed: feed,
                                    onOpen: {
                                        openPodcastFeed(feed, switchTab: true)
                                    },
                                    onPlayLatest: { playPodcastFeed(feed) }
                                )
                            }
                        }
                    }
                } else if activeMineTracks.isEmpty {
                    let emptyMsg: String = {
                        switch mineMode {
                        case .favorites: return tr("暂无收藏，在播放条或播放页点击爱心即可收藏", "No favorite music yet")
                        case .radio: return tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet")
                        case .history: return tr("暂无最近播放记录", "No recent plays")
                        case .playlist: return tr("歌单为空，在正在播放页点击「加入歌单」即可收录", "Playlist is empty — add tracks from Now Playing")
                        case .podcast: return ""
                        }
                    }()
                    emptySurfaceText(emptyMsg)
                } else {
                    let plID = activePlaylist?.id
                    responsiveTrackGrid(
                        tracks: activeMineTracks,
                        colCount: colCount,
                        isCompact: isCompact,
                        badge: { $0.sourceLabel },
                        onPlay: { idx in
                            if mineMode == .radio { state.playTracks([activeMineTracks[idx]], startIndex: 0) }
                            else { state.playTracks(activeMineTracks, startIndex: idx) }
                        },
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
#endif

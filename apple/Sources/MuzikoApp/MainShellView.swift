import SwiftUI
import MuzikoCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif



/// macOS / iPadOS / iOS 统一原生主界面壳。
struct MainShellView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlaybackManager
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let activeTabs: [MuzikoTab]
    @Binding var selectedTab: MuzikoTab
    @Binding var showNowPlaying: Bool
    @State private var showSlowHint: Bool = false
    @State private var showSweepBar: Bool = false
    @State private var sweepShownAt: Date? = nil
    @Binding var nowPlayingInitialPanel: Int

    #if os(iOS)
    @State private var showAboutSheet: Bool = false
    @State private var showSourcesSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    @State var showNewPlaylistAlert: Bool = false
    @State var addToPlaylistTrack: TrackItem? = nil
    @State var trackInfoTarget: TrackItem? = nil
    #endif
    @State var onlineQuery: String = ""
    @State var localQueryInput: String = ""
    @State var podcastQuery: String = ""
    @State var radioQuery: String = ""
    @State var radioCategory: String = ""
    @State var mineQuery: String = ""
    @State var mineMode: MineTabMode = .favorites

    @State var renamePlaylistTarget: PlaylistInfo? = nil
    @State var renamePlaylistName: String = ""
    @State var deletePlaylistTarget: PlaylistInfo? = nil
    @State var deletingLocalTrack: TrackItem? = nil
    @State var confirmClearHistory: Bool = false
    @State private var refreshSeq: Int = 0
    @State var podcastPresetCat: String = ""
    @State private var npQueueLocateToken: Int = 0
    @State private var npQueueTopToken: Int = 0
    @State private var npPodcastUnplayedOnly: Bool = false
    @State private var showSaveQueueAlert: Bool = false
    @State private var saveQueueName: String = ""
    #if os(macOS)
    @State private var keyMonitor: Any? = nil
    @State private var mouseMonitor: Any? = nil
    @State private var macEntered: Bool = false
    @State private var brandHovered: Bool = false
    @State private var dropMenuHovered: String? = nil
    #endif
    @State private var searchFocusSeq: Int = 0
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State var showFileImporter: Bool = false
    @State var isImportingAudio: Bool = false
    @State var audioImportTask: Task<Void, Never>? = nil
    @State private var pendingImportAudio: Bool = false
    @State private var ios26TabSize: CGSize = .zero
    #endif


    var visiblePodcastFeeds: [PodcastFeed] {
        if state.podcastSearchMode { return state.podcastSearchResults }
        let isPodRemote = state.features.feedIsRemote(kind: "podcast", id: state.podcastSource)
        let kw = podcastQuery.lowercased()
        return state.podcastFeeds.filter { f in
            if !isPodRemote && !podcastPresetCat.isEmpty && f.category != podcastPresetCat { return false }
            if !isPodRemote && !kw.isEmpty { return f.name.lowercased().contains(kw) || f.category.lowercased().contains(kw) }
            return true
        }
    }

    var pal: WebPalette { state.palette(for: colorScheme) }

    var activeOnlineTracks: [TrackItem] {
        state.onlineSearchMode ? state.searchTracks : state.boardTracks
    }

    var currentTabPlayableTracks: [TrackItem] {
        switch selectedTab {
        case .online: return activeOnlineTracks.filter { $0.kind != "playlist" }
        case .library: return state.localTracks.filter { $0.kind != "playlist" }
        case .podcast: return []
        case .radio: return filteredRadios
        case .mine: return activeMineTracks
        }
    }

    var filteredRadios: [TrackItem] {
        if state.radioSearchMode {
            return state.radioSearchResults
        }
        let q = radioQuery.lowercased()
        if state.features.feedIsRemote(kind: "radio", id: state.radioSource) {
            guard !q.isEmpty else { return state.radios }
            return state.radios.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) || $0.tags.lowercased().contains(q) }
        }
        return state.radios.filter { r in
            let cat = r.displayCategory
            if !radioCategory.isEmpty && cat != radioCategory { return false }
            if !q.isEmpty {
                return r.title.lowercased().contains(q) || cat.lowercased().contains(q)
            }
            return true
        }
    }

    var activeMineTracks: [TrackItem] {
        let list = state.mineTracks(for: mineMode)
        let q = mineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) }
    }

    var body: some View {
        Group {
            #if os(iOS)
            if #available(iOS 26.0, *),
               UIDevice.current.userInterfaceIdiom == .phone,
               verticalSizeClass != .compact {
                ios26LiquidGlassShell
            } else {
                classicDockShell
            }
            #else
            classicDockShell
                .opacity(macEntered ? 1 : 0)
                .scaleEffect(macEntered ? 1 : 0.988)
            #endif
        }
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            syncMineMode()
            #if os(iOS)
            state.activeTheme.applySystemAppearance()
            #elseif os(macOS)
            installKeyMonitor()
            syncMacWindowBackground()
            DispatchQueue.main.async {
                syncMacWindowBackground()
                NSApp.keyWindow?.makeFirstResponder(nil)
                if !macEntered {
                    withAnimation(.easeOut(duration: 0.28)) { macEntered = true }
                }
            }
            #endif
        }
        #if os(macOS)
        .onValueChange(of: state.activeTheme) { _ in syncMacWindowBackground() }
        .onValueChange(of: colorScheme) { _ in syncMacWindowBackground() }
        #endif
        #if os(macOS)
        .onDisappear {
            if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
            if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        }
        #endif
        .onValueChange(of: selectedTab) { tab in
            if tab == .mine { syncMineMode() }
        }
        .onValueChange(of: localQueryInput) { val in
            if val.isEmpty && !state.localQuery.isEmpty {
                Task { await state.loadLocalPage(reset: true, query: "") }
            }
        }
        .onValueChange(of: onlineQuery) { val in
            if val.isEmpty && state.onlineSearchMode {
                state.onlineSearchMode = false
                state.onlineError = nil
            }
        }
        .onValueChange(of: podcastQuery) { val in
            if val.isEmpty && state.podcastSearchMode {
                state.exitPodcastSearch()
            }
        }
        .onValueChange(of: radioQuery) { val in
            if val.isEmpty && state.radioSearchMode {
                state.exitRadioSearch()
            }
        }
        .onValueChange(of: state.onlineSearchMode) { if !$0 { onlineQuery = "" } }
        .onValueChange(of: state.podcastSearchMode) { if !$0 { podcastQuery = "" } }
        .onValueChange(of: state.radioSearchMode) { if !$0 { radioQuery = "" } }
        .onValueChange(of: state.features.podcast) { if !$0 && mineMode == .podcast { mineMode = .history } }
        .onValueChange(of: state.features.radio) { if !$0 && mineMode == .radio { mineMode = .history } }
        .onValueChange(of: state.features.remoteURL) { _ in
            podcastPresetCat = ""
            radioCategory = ""
            localQueryInput = ""
        }
        .onValueChange(of: state.radios) { _ in
            if !radioCategory.isEmpty && !state.radioCategories.contains(radioCategory) { radioCategory = "" }
        }
        .onValueChange(of: state.podcastFeeds) { feeds in
            if !podcastPresetCat.isEmpty && !feeds.contains(where: { $0.category == podcastPresetCat }) { podcastPresetCat = "" }
        }

        .onValueChange(of: !state.hasPodcastCollections) { if $0 && mineMode == .podcast { mineMode = .history; state.setMineTab("hist") } }
        .onValueChange(of: state.radioSubs.isEmpty) { if $0 && mineMode == .radio { mineMode = .history; state.setMineTab("hist") } }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .muzikoShowAbout)) { _ in
            openSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoPickMusicFolder)) { _ in
            guard !state.features.isRemote else { return }
            pickMusicFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoRefreshCurrent)) { _ in
            refreshCurrentTab()
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoPlayFallback)) { _ in
            dockFallbackAction?()
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoFocusSearch)) { _ in
            guard !hasBlockingModal, !showNowPlaying else { return }
            searchFocusSeq += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoSelectTab)) { note in
            guard !hasBlockingModal, let tab = note.object as? MuzikoTab, activeTabs.contains(tab) else { return }
            if showNowPlaying { showNowPlaying = false }
            selectedTab = tab
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoShowTrackInfo)) { _ in
            guard !hasBlockingModal, let cur = player.currentTrack else { return }
            openTrackInfo(cur)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleFavorite)) { _ in
            guard !hasBlockingModal, let cur = player.currentTrack else { return }
            Task { await state.toggleFavorite(cur) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleLyrics)) { _ in
            guard !hasBlockingModal else { return }
            toggleLyricsPanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleQueue)) { _ in
            guard !hasBlockingModal else { return }
            toggleNowPlayingPanel(1, cols: currentNowPlayingCols)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoDownloadCurrent)) { _ in
            guard !hasBlockingModal, state.features.canWriteLibrary, let cur = player.currentTrack, cur.isDownloadable else { return }
            state.enqueueDownloads([cur])
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoDownloadAll)) { _ in
            guard !hasBlockingModal, state.features.canWriteLibrary else { return }
            let list: [TrackItem]
            if showNowPlaying {
                list = player.queue
            } else if selectedTab == .online {
                list = activeOnlineTracks
            } else if selectedTab == .mine && mineMode != .radio {
                list = mineMode == .podcast ? state.podcastFavEpisodes : activeMineTracks
            } else {
                list = []
            }
            if list.contains(where: \.isDownloadable) {
                state.enqueueDownloads(list)
            } else {
                state.showToast(tr("当前列表无可下载曲目", "No downloadable tracks in current list"))
            }
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showAboutSheet, onDismiss: {
            guard pendingImportAudio else { return }
            pendingImportAudio = false
            guard !isImportingAudio else { return }
            showFileImporter = true
        }) {
            SettingsView(
                onClose: { showAboutSheet = false },
                onPickMusicFolder: {
                    pendingImportAudio = true
                    showAboutSheet = false
                }
            )
                .environmentObject(state)
                .environmentObject(player)
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showSourcesSheet) {
            SourcesManageSheet { showSourcesSheet = false }.environmentObject(state)
        }
        .fullScreenCover(isPresented: $showVIPSheet) {
            AppleVIPSheet(onClose: { showVIPSheet = false }).environmentObject(state)
        }
        .fullScreenCover(isPresented: $showNewPlaylistAlert) {
            AddToPlaylistModal(pal: pal, track: nil, onCreated: { _ in
                mineMode = .localPlaylists
                state.setMineTab("localpls")
            }, onClose: { showNewPlaylistAlert = false })
                .environmentObject(state)
        }
        #endif
        .alert(tr("重命名歌单", "Rename Playlist"), isPresented: Binding(get: { renamePlaylistTarget != nil }, set: { if !$0 { renamePlaylistTarget = nil } }), presenting: renamePlaylistTarget) { pl in
            TextField(tr("新歌单名称", "New playlist name"), text: $renamePlaylistName)
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("保存", "Save")) {
                let next = renamePlaylistName
                if !next.isEmpty && next != pl.name { Task { await state.renamePlaylist(id: pl.id, name: next) } }
            }
        }
        .alert(tr("删除歌单", "Delete Playlist"), isPresented: Binding(get: { deletePlaylistTarget != nil }, set: { if !$0 { deletePlaylistTarget = nil } }), presenting: deletePlaylistTarget) { pl in
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("删除", "Delete"), role: .destructive) {
                Task {
                    await state.deletePlaylist(pl)
                    if state.playlists.isEmpty && mineMode == .localPlaylists { mineMode = .favorites; state.setMineTab("fav") }
                }
            }
        } message: { pl in
            Text(tr("确定删除歌单「\(pl.name)」？此操作不可撤销。", "Delete playlist \"\(pl.name)\"? This cannot be undone."))
        }
        .alert(tr("删除曲目", "Delete Track"), isPresented: Binding(get: { deletingLocalTrack != nil }, set: { if !$0 { deletingLocalTrack = nil } }), presenting: deletingLocalTrack) { track in
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("删除", "Delete"), role: .destructive) { Task { await state.deleteLocalTrack(track) } }
        } message: { track in
            Text(tr("确定永久删除「\(track.title)」？此操作不可撤销。", "Permanently delete \"\(track.title)\"? This cannot be undone."))
        }
        .alert(tr("清空最近播放", "Clear History"), isPresented: $confirmClearHistory) {
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("清空", "Clear"), role: .destructive) { Task { await state.clearHistory() } }
        } message: {
            Text(tr("确定清空最近播放记录？此操作不可撤销。", "Clear play history? This cannot be undone."))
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

        #if os(iOS)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: iOSAudioImportService.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                let targetDir = EmbeddedCoreManager.shared.currentMusicDir.isEmpty
                    ? EmbeddedCoreManager.defaultMusicDir()
                    : EmbeddedCoreManager.shared.currentMusicDir
                selectedTab = .library
                isImportingAudio = true
                audioImportTask?.cancel()
                audioImportTask = Task {
                    let summary = await iOSAudioImportService.importAudioFiles(urls, into: targetDir)
                    await MainActor.run {
                        isImportingAudio = false
                        audioImportTask = nil
                    }
                    if summary.importedCount > 0 {
                        await state.rescanLocal()
                    }
                    await MainActor.run {
                        state.showToast(summary.toastMessage)
                    }
                }
            case .failure(let err):
                let nsErr = err as NSError
                if !(nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError) {
                    state.showToast(err.localizedDescription.isEmpty ? tr("选择音频失败", "Failed to pick audio") : err.localizedDescription, isError: true)
                }
            }
        }
        #endif
    }

    // MARK: - Top Brand & Contextual Action Header

    private func topHeader(winW: CGFloat) -> some View {
        let npCols = showNowPlaying ? nowPlayingColumnCount(winW: winW) : 3
        let showNpSeg = showNowPlaying
        let showBrandTitle = !showNpSeg || winW >= 580
        let showTagline = winW >= 800 && !showNpSeg
        return ZStack {
            HStack(spacing: 12) {
                let isBrandHover: Bool = {
                    #if os(macOS)
                    return brandHovered
                    #else
                    return false
                    #endif
                }()
                Button {
                    openSettings()
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(isBrandHover ? pal.cardHover : pal.card)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(isBrandHover ? pal.lineStrong : pal.line, lineWidth: 1)
                                )
                                .shadow(color: pal.shadowColor, radius: 6, y: 2)
                            MuzikoBrandGlyph(color: pal.accent, size: muzikoNavSide == 40 ? 26 : 24)
                        }
                        .frame(width: muzikoNavSide, height: muzikoNavSide)
                        .overlay(alignment: .topTrailing) {
                            if state.hasAvailableUpdate {
                                Circle().fill(pal.accent).frame(width: 8, height: 8).overlay(Circle().stroke(pal.bg, lineWidth: 1.5)).offset(x: 2, y: -2).allowsHitTesting(false)
                            }
                        }

                        if showBrandTitle {
                            Text(tr("众乐乐", "Muziko"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(isBrandHover ? pal.accent : pal.text)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.trailing, showBrandTitle ? 6 : 0)
                    .background(isBrandHover ? pal.cardHover.opacity(0.65) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.muzikoPlain)
                #if os(macOS)
                .onHover { brandHovered = $0 }
                #endif
                .help(tr("偏好设置", "Settings"))

                if showTagline {
                    Text(tr("独乐乐 · 不如众乐乐", "One World · One Rhythm"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(pal.text3)
                        .lineLimit(1)
                        .layoutPriority(-1)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }

                Spacer(minLength: winW <= 430 ? 6 : 12)

                MuzikoMenuButton(pal: pal) { headerMenuItems(winW: winW) }
            }

            if showNpSeg {
                NowPlayingSheetView.segmentBar(cols: npCols, selectedPanel: nowPlayingInitialPanel, player: player, pal: pal, reduceMotion: reduceMotion) { panel in
                    if panel == nowPlayingInitialPanel && panel == 1 {
                        npQueueLocateToken += 1
                    } else {
                        nowPlayingInitialPanel = panel
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.18), value: showTagline)
        .frame(maxWidth: .infinity, minHeight: muzikoNavSide, maxHeight: muzikoNavSide)
        .background {
            #if os(macOS)
            MacOSTitlebarDragZoomView()
            #else
            Color.clear.contentShape(Rectangle()).onTapGesture { dismissKeyboard() }
            #endif
        }
    }

    private var topStatusOverlay: some View {
        let showPill = state.toastMessage == nil && !state.isDownloading && showSlowHint && activeNetworkLoading
        return ZStack(alignment: .top) {
            #if os(macOS)
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 0)
                .background(MacOSTitlebarDragZoomView().ignoresSafeArea(edges: .top))
            #endif

            if showSweepBar {
                MuzikoSweepBar(accent: pal.accent)
                    #if os(macOS)
                    .ignoresSafeArea(edges: .top)
                    #endif
                    .allowsHitTesting(false)
            }

            if showPill {
                HStack(spacing: 8) {
                    Text(tr("网络较慢", "Slow"))
                        .font(.system(size: 12.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(pal.text2)
                        .lineLimit(1)
                    MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .sm) {
                        state.cancelTabLoading(selectedTab.rawValue)
                    }
                    .fixedSize()
                }
                .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 5)
                .background(pal.card)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor, radius: 12, y: 4)
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: showPill)
        .task(id: "\(selectedTab.rawValue)|\(activeNetworkLoading)") {
            showSlowHint = false
            guard activeNetworkLoading else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled && activeNetworkLoading { showSlowHint = true }
        }
        .onValueChange(of: selectedTab) { _ in showSweepBar = false; sweepShownAt = nil }
        .task(id: "\(selectedTab.rawValue)|\(activeTabBusy)") {
            if activeTabBusy {
                if showSweepBar { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled && activeTabBusy { sweepShownAt = Date(); showSweepBar = true }
            } else if showSweepBar {
                let wait = max(0, 1.0 - Date().timeIntervalSince(sweepShownAt ?? .distantPast))
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                if !Task.isCancelled && !activeTabBusy { showSweepBar = false; sweepShownAt = nil }
            }
        }
    }

    private var activeNetworkLoading: Bool {
        switch selectedTab {
        case .online: return state.onlineLoading && state.onlineError == nil
        case .podcast: return state.podcastLoading && state.podcastError == nil
        case .radio: return state.radioLoading && state.radioError == nil
        default: return false
        }
    }
    private var activeTabBusy: Bool { activeNetworkLoading || (selectedTab == .library && state.localScanning) }



    private func headerMenuItems(winW: CGFloat) -> [MuzikoContextItem] {
        if showNowPlaying {
            let queueVisible = (nowPlayingColumnCount(winW: winW) == 3) || (nowPlayingInitialPanel == 1)
            var items: [MuzikoContextItem] = queueVisible ? NowPlayingSheetView.makeQueueMenuItems(
                state: state,
                player: player,
                podcastUnplayedOnly: npPodcastUnplayedOnly,
                onToggleUnplayed: { npPodcastUnplayedOnly.toggle() },
                onSavePlaylist: { saveQueueName = state.suggestedQueuePlaylistName; showSaveQueueAlert = true },
                onLocate: { npQueueLocateToken += 1 },
                onScrollTop: { npQueueTopToken += 1 }
            ) : []
            if !items.isEmpty { items.append(.divider()) }
            items.append(contentsOf: globalHeaderMenuItems())
            return items
        }
        var items: [MuzikoContextItem] = []
        let playable: [TrackItem] = {
            switch selectedTab {
            case .online: return activeOnlineTracks
            case .library: return state.localTracks
            case .mine:
                switch mineMode {
                case .favorites: return activeMineTracks
                case .history: return activeMineTracks
                case .podcast:
                    guard state.podcastSubs.isEmpty else { return [] }
                    let q = mineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return state.sorted(q.isEmpty ? state.podcastFavEpisodes : state.podcastFavEpisodes.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q) })
                default: return []
                }
            case .podcast, .radio: return []
            }
        }().filter { $0.kind != "playlist" && $0.kind != "podcast_feed" && $0.kind != "radio" }

        var isCloud = false; if selectedTab == .mine, case .cloudPlaylists = mineMode { isCloud = true }
        let curDir = state.selectedLocalDir.isEmpty ? "*" : state.selectedLocalDir
        let hasAllLib = selectedTab == .library && curDir == "*" && state.localTotal > 0
        if !playable.isEmpty || hasAllLib {
            items.append(MuzikoContextItem(title: tr("播放全部", "Play"), symbol: "play.square.stack") {
                if playable.isEmpty && hasAllLib {
                    playOnlinePlaylist(TrackItem(key: "_libdir:*", kind: "playlist", title: tr("曲库", "Library"), source: "_libdir", rid: "*", url: ""), openQueue: false)
                } else if selectedTab == .mine && mineMode == .history {
                    let first = playable[0]
                    let list = first.kind == "podcast" ? [first] : playable.filter { $0.kind != "podcast" }
                    state.playTracks(list, startIndex: 0)
                } else {
                    state.playTracks(playable, startIndex: 0)
                }
            })
        } else if selectedTab == .podcast, visiblePodcastFeeds.count > 1 {
            items.append(MuzikoContextItem(title: tr("随机播放", "Shuffle"), symbol: "shuffle") {
                if let f = visiblePodcastFeeds.randomElement() { playPodcastFeed(f, openQueue: false) }
            })
        } else if selectedTab == .radio, filteredRadios.count > 1 {
            items.append(MuzikoContextItem(title: tr("随机播放", "Shuffle"), symbol: "shuffle") {
                if let r = filteredRadios.randomElement() { state.playTracks([r], startIndex: 0) }
            })
        }

        let dlTracks: [TrackItem] = {
            if selectedTab == .online { return activeOnlineTracks }
            if selectedTab == .mine && (mineMode == .favorites || mineMode == .history || mineMode == .podcast) {
                return mineMode == .podcast ? state.podcastFavEpisodes : activeMineTracks
            }
            return []
        }()
        if state.features.canWriteLibrary && dlTracks.contains(where: \.isDownloadable) {
            items.append(MuzikoContextItem(title: tr("下载全部", "Download"), symbol: "arrow.down.to.line") {
                let dir: String
                if selectedTab == .online {
                    dir = (!state.onlineSearchMode && state.activeBoard != nil) ? tr("榜单", "Charts") + "/" + (state.activeBoard?.name ?? "") : ""
                } else {
                    dir = mineMode == .favorites ? tr("歌单", "Playlists") + "/" + tr("音乐收藏", "Favorites") : ""
                }
                state.enqueueDownloads(dlTracks, dir: dir)
            })
        }

        if selectedTab != .mine || isCloud {
            items.append(MuzikoContextItem(title: tr("刷新列表", "Refresh"), symbol: "repeat") { refreshCurrentTab() })
        }
        #if os(macOS)
        if selectedTab == .library && !state.features.isRemote {
            items.append(MuzikoContextItem(title: tr("打开目录", "Folder"), symbol: "folder") {
                let root = state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir
                let cur = state.selectedLocalDir
                let path = (cur.isEmpty || cur == ".") ? root : (root as NSString).appendingPathComponent(cur)
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            })
        }
        #endif
        if selectedTab == .mine, mineMode == .localPlaylists {
            items.append(MuzikoContextItem(title: tr("新建歌单", "Create"), symbol: "text.badge.plus") {
                openNewPlaylist()
            })
        }

        if selectedTab == .library || selectedTab == .mine {
            items.append(MuzikoContextItem(title: state.sortModeLabel, symbol: "arrow.up.arrow.down") {
                state.cycleSortMode()
            })
        }

        if selectedTab == .mine, mineMode == .history, !state.history.isEmpty {
            if !items.isEmpty { items.append(.divider()) }
            items.append(MuzikoContextItem(title: tr("清空历史", "Clear"), symbol: "trash", isDestructive: true) {
                confirmClearHistory = true
            })
        }

        let pushItems: [MuzikoContextItem]
        if selectedTab == .library && (!playable.isEmpty || hasAllLib) && !AppState.isPodcastDir(curDir) {
            pushItems = pushMenuItems(dir: curDir)
        } else if selectedTab == .mine && mineMode == .favorites && state.favorites.contains(where: { $0.kind != "radio" && $0.kind != "podcast" }) {
            pushItems = pushMenuItems(name: tr("音乐收藏", "Favorites"), items: state.favorites)
        } else {
            pushItems = []
        }
        if !pushItems.isEmpty {
            if !items.isEmpty { items.append(.divider()) }
            items.append(contentsOf: pushItems)
        }

        if !items.isEmpty { items.append(.divider()) }
        items.append(contentsOf: globalHeaderMenuItems())
        return items
    }

    private func globalHeaderMenuItems() -> [MuzikoContextItem] {
        var out: [MuzikoContextItem] = []
        if !state.features.readOnly {
            out.append(MuzikoContextItem(title: tr("动态音源", "Sources"), symbol: "slider.horizontal.3") { openSources() })
        }
        if !state.features.vipSourceMetas.isEmpty {
            out.append(MuzikoContextItem(title: tr("平台账号", "Accounts"), symbol: "person") { openVIP() })
        }
        out.append(MuzikoContextItem(title: tr("偏好设置", "Settings"), symbol: "gearshape") {
            openSettings()
        })
        return out
    }

    private func openSettings() {
        #if os(macOS)
        MacDialogRouter.presentSettings(state: state, player: player, onPickMusicFolder: { pickMusicFolder() })
        #else
        showAboutSheet = true
        #endif
    }
    private func openSources() {
        #if os(macOS)
        MacDialogRouter.presentSources(state: state)
        #else
        showSourcesSheet = true
        #endif
    }
    private func openVIP() {
        #if os(macOS)
        MacDialogRouter.presentVIP(state: state, player: player)
        #else
        showVIPSheet = true
        #endif
    }
    private func openNewPlaylist() {
        #if os(macOS)
        MacDialogRouter.presentAddToPlaylist(track: nil, pal: pal, state: state) { _ in
            mineMode = .localPlaylists
            state.setMineTab("localpls")
        }
        #else
        showNewPlaylistAlert = true
        #endif
    }
    private func openAddToPlaylist(_ track: TrackItem) {
        #if os(macOS)
        MacDialogRouter.presentAddToPlaylist(track: track, pal: pal, state: state)
        #else
        addToPlaylistTrack = track
        #endif
    }
    private func openTrackInfo(_ track: TrackItem) {
        #if os(macOS)
        MacDialogRouter.presentTrackInfo(track: track, pal: pal, state: state, player: player)
        #else
        trackInfoTarget = track
        #endif
    }

    #if os(macOS)
    /// 统一 8 组快捷键（输入框聚焦或弹窗打开时不拦截），并在点击输入框外部区域时自动失焦。
    private func syncMacWindowBackground() {
        let bg = NSColor(pal.bg)
        for w in NSApp.windows where w.styleMask.contains(.titled) {
            w.backgroundColor = bg
        }
    }

    private var hasBlockingModal: Bool {
        MacDialogHost.shared.hasOpenDialog || NSApp.keyWindow?.sheetParent != nil || renamePlaylistTarget != nil || deletePlaylistTarget != nil || deletingLocalTrack != nil || confirmClearHistory || showSaveQueueAlert
    }

    private func toggleLyricsPanel() {
        let cols = currentNowPlayingCols
        let curPanel = (cols == 2 && nowPlayingInitialPanel != 1) ? 2 : nowPlayingInitialPanel
        if showNowPlaying && (cols == 3 || curPanel == 2) { showNowPlaying = false; return }
        guard player.currentTrack?.supportsLyrics == true else { return }
        toggleNowPlayingPanel(2, cols: cols)
    }

    private func installKeyMonitor() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window?.sheetParent == nil else { return event }
                let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if mods == .command && !event.isARepeat && event.charactersIgnoringModifiers?.lowercased() == "w" {
                    if MacDialogHost.shared.hasOpenDialog {
                        MacDialogHost.shared.closeTopDialog()
                    } else if !hasBlockingModal {
                        event.window?.performClose(nil)
                    }
                    return nil
                }
                guard !hasBlockingModal else { return event }
                let canSearch = !showNowPlaying
                if mods == .shift && !(NSApp.keyWindow?.firstResponder is NSTextView) && (event.keyCode == 123 || event.keyCode == 124) {
                    if let cur = player.currentTrack, !cur.isLive, player.timeState.duration > 0 {
                        let step: TimeInterval = cur.kind == "podcast" ? 15 : 5
                        player.seek(to: min(player.timeState.duration, max(0, player.timeState.currentTime + (event.keyCode == 124 ? step : -step))))
                    }
                    return nil
                }
                guard mods.isEmpty, !event.isARepeat else { return event }
                if event.keyCode == 53 {
                    if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() { return event }
                    if showNowPlaying { showNowPlaying = false; return nil }
                    var cleared = false
                    switch selectedTab {
                    case .online where state.onlineSearchMode: onlineQuery = ""; state.onlineSearchMode = false; state.onlineError = nil; cleared = true
                    case .library where !localQueryInput.isEmpty: localQueryInput = ""; cleared = true
                    case .podcast where state.podcastSearchMode: podcastQuery = ""; state.exitPodcastSearch(); cleared = true
                    case .radio where state.radioSearchMode: radioQuery = ""; state.exitRadioSearch(); cleared = true
                    case .mine where !mineQuery.isEmpty: mineQuery = ""; cleared = true
                    default: break
                    }
                    if cleared { NSApp.keyWindow?.makeFirstResponder(nil); return nil }
                    return event
                }
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return event }
                switch event.keyCode {
                case 49:
                    if player.currentTrack != nil { player.togglePlayPause() } else { dockFallbackAction?() }
                    return nil
                case 123: player.previous(); return nil
                case 124: player.next(userInitiated: true); return nil
                default: break
                }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "m": player.toggleMute(); return nil
                case "f": if let cur = player.currentTrack { Task { await state.toggleFavorite(cur) } }; return nil
                case "l": toggleLyricsPanel(); return nil
                case "q": toggleNowPlayingPanel(1, cols: currentNowPlayingCols); return nil
                case "/": if canSearch { searchFocusSeq += 1; return nil }; return event
                default: return event
                }
            }
        }
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .otherMouseUp]) { event in
                if event.type == .otherMouseUp {
                    if event.buttonNumber == 3 {
                        if MacDialogHost.shared.hasOpenDialog {
                            MacDialogHost.shared.closeTopDialog()
                            return nil
                        }
                        if event.window?.sheetParent == nil, !hasBlockingModal, showNowPlaying {
                            showNowPlaying = false
                            return nil
                        }
                    }
                    return event
                }
                if let win = event.window, win.sheetParent == nil, let editor = win.firstResponder as? NSTextView {
                    let fieldView: NSView = (editor.delegate as? NSView) ?? editor
                    let fieldRect = fieldView.convert(fieldView.bounds, to: nil).insetBy(dx: -36, dy: -16)
                    if !fieldRect.contains(event.locationInWindow) && !isClickInSearchHistory(event) {
                        win.makeFirstResponder(nil)
                    }
                }
                return event
            }
        }
    }
    #endif

    /// 按当前可见标签与当前筛选条件定向刷新；始终不重启当前播放，过期刷新任务不覆盖新选项。
    func refreshCurrentTab() {
        Task { @MainActor in
            await refreshCurrentTabAsync()
        }
    }

    @MainActor
    func refreshCurrentTabAsync() async {
        refreshSeq += 1
        let seq = refreshSeq
        let tabSnap = selectedTab

        switch tabSnap {
        case .library:
            let qSnap = localQueryInput
            if state.localQuery != qSnap { state.localQuery = qSnap }
            if state.features.canWriteLibrary { await state.rescanLocal() } else { _ = await state.loadLocalPage(reset: true) }

        case .online:
            let inSearch = state.onlineSearchMode
            let qSnap = onlineQuery
            let srcSnap = state.selectedOnlineSource
            let boardSnap = state.activeBoardID
            if inSearch && !qSnap.isEmpty {
                await state.searchOnline(query: qSnap)
            } else if !boardSnap.isEmpty {
                // 主动刷新已选榜单时强制发起新请求，loadBoard 内部递增 onlineQuerySeq 拦截旧回调
                await state.loadBoard(boardSnap)
            } else {
                await state.ensureTabLoaded("online", force: true)
                guard refreshSeq == seq, selectedTab == .online, state.selectedOnlineSource == srcSnap else { return }
                if state.activeBoardID.isEmpty, let first = state.filteredBoards.first {
                    await state.loadBoard(first.id)
                }
            }

        case .podcast:
            if state.podcastSearchMode && !podcastQuery.isEmpty {
                _ = await state.submitPodcastQuery(podcastQuery, autoLoadFirst: false)
            } else {
                await state.ensureTabLoaded("podcast", force: true)
            }

        case .radio:
            if state.radioSearchMode && !radioQuery.isEmpty {
                _ = await state.submitRadioQuery(radioQuery)
            } else {
                await state.ensureTabLoaded("radio", force: true)
            }

        case .mine:
            if case .cloudPlaylists(let src) = mineMode {
                await state.loadCloudPlaylists(source: src, refresh: true)
            } else {
                await state.ensureTabLoaded("mine", force: true)
            }
        }
    }


    struct DropOption: Identifiable {
        let id: String
        let title: String
        let active: Bool
        let isDivider: Bool
        let flagCode: String?
        let action: () -> Void
        init(id: String, title: String, active: Bool, flagCode: String? = nil, action: @escaping () -> Void) {
            self.id = id; self.title = title; self.active = active; self.isDivider = false; self.flagCode = flagCode; self.action = action
        }
        static func divider(_ id: String = "__sep__") -> DropOption { DropOption(dividerID: id) }
        private init(dividerID: String) { self.id = dividerID; self.title = ""; self.active = false; self.isDivider = true; self.flagCode = nil; self.action = {} }
    }

    private func styledDropMenu<ButtonLabel: View>(_ options: [DropOption], xOffset: CGFloat = 0, yGap: CGFloat = 6, @ViewBuilder label: @escaping () -> ButtonLabel) -> some View {
        ShellDropdownButton(
            items: options.map { ShellDropdownItem(id: $0.id, title: $0.title, active: $0.active, isDivider: $0.isDivider, flagCode: $0.flagCode, action: $0.action) },
            pal: pal, xOffset: xOffset, yGap: yGap, label: label
        )
        #if !os(macOS)
        .fixedSize(horizontal: true, vertical: false)
        #endif
    }

    func dropMenuButton(_ title: String, options: [DropOption]) -> some View {
        let hoverKey = "drop:\(title)"
        let isHover: Bool = {
            #if os(macOS)
            return dropMenuHovered == hoverKey
            #else
            return false
            #endif
        }()
        return styledDropMenu(options) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 14.5, weight: .medium)).foregroundStyle(pal.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(isHover ? pal.text2 : pal.text3)
            }
            .padding(.horizontal, 14).frame(height: muzikoSearchH)
            .background(isHover ? pal.cardHover : pal.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(isHover ? pal.lineStrong : pal.line, lineWidth: 1))
            .shadow(color: pal.shadowColor, radius: 8, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        #if os(macOS)
        .onHover { dropMenuHovered = $0 ? hoverKey : (dropMenuHovered == hoverKey ? nil : dropMenuHovered) }
        #endif
    }

    @ViewBuilder
    func regionSegMenu(_ title: String, active: Bool, multi: Bool = true, options: [DropOption], onActivate: @escaping () -> Void) -> some View {
        let lit = active && multi
        let hoverKey = "reg:\(title)"
        let isHover: Bool = {
            #if os(macOS)
            return dropMenuHovered == hoverKey
            #else
            return false
            #endif
        }()
        if active || !multi {
            styledDropMenu(options, xOffset: multi ? 0 : -4, yGap: 11) {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.leading, 12).padding(.trailing, 10).frame(height: muzikoSearchH - 10)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(lit ? pal.chipActiveFg : (isHover ? pal.text : pal.text2))
                .background(lit ? pal.chipActiveBg : (isHover ? pal.cardHover : Color.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            #if os(macOS)
            .onHover { dropMenuHovered = $0 ? hoverKey : (dropMenuHovered == hoverKey ? nil : dropMenuHovered) }
            #endif
        } else {
            HStack(spacing: 0) {
                Button(action: onActivate) {
                    Text(title).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.leading, 12).padding(.trailing, 3).frame(height: muzikoSearchH - 10).contentShape(Rectangle())
                }
                .buttonStyle(.muzikoPlain)
                styledDropMenu(options, yGap: 11) {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .padding(.leading, 3).padding(.trailing, 10).frame(height: muzikoSearchH - 10).contentShape(Rectangle())
                }
            }
            .font(.system(size: 14.5, weight: .medium))
            .foregroundStyle(isHover ? pal.text : pal.text2)
            .background(isHover ? pal.cardHover : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            #if os(macOS)
            .onHover { dropMenuHovered = $0 ? hoverKey : (dropMenuHovered == hoverKey ? nil : dropMenuHovered) }
            #endif
        }
    }

    private var npTransitionAnimation: Animation {
        showNowPlaying ? .easeOut(duration: 0.24) : .easeInOut(duration: 0.17)
    }

    private var npBodyTransition: AnyTransition {
        #if os(macOS)
        let y: CGFloat = 10
        let scale: CGFloat = 0.988
        #else
        let y: CGFloat = 16
        let scale: CGFloat = 0.985
        #endif
        return reduceMotion ? .identity : .offset(y: y).combined(with: .scale(scale: scale, anchor: .bottom))
    }

    private func embeddedNowPlayingContainer(
        winW: CGFloat,
        hPad: CGFloat,
        isCompact: Bool,
        topPad: CGFloat,
        bottomPad: CGFloat,
        dockPlayerWidth: CGFloat,
        dockHasProgress: Bool,
        usesSystemBottomInset: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: muzikoContentGap) {
            topHeader(winW: winW)
                .padding(.horizontal, hPad)
                .padding(.top, topPad)
            NowPlayingSheetView(
                initialPanel: nowPlayingInitialPanel,
                windowWidth: winW,
                hPad: hPad,
                isCompact: isCompact,
                dockPlayerWidth: dockPlayerWidth,
                dockHasProgress: dockHasProgress,
                bottomInset: bottomPad,
                usesSystemBottomInset: usesSystemBottomInset,
                externalLocateToken: npQueueLocateToken,
                externalTopToken: npQueueTopToken,
                externalPodcastUnplayedOnly: $npPodcastUnplayedOnly,
                onPanelChange: { nowPlayingInitialPanel = $0 }
            )
            .environmentObject(player.timeState)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(npBodyTransition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.bg.ignoresSafeArea())
        .transition(.opacity)
    }

    #if os(iOS)
    @available(iOS 26.0, *)
    private var ios26LiquidGlassShell: some View {
        let tabSelection = Binding<MuzikoTab>(
            get: { selectedTab },
            set: { next in
                if showNowPlaying { showNowPlaying = false }
                selectedTab = next
            }
        )
        return TabView(selection: tabSelection) {
            ForEach(activeTabs) { tab in
                Tab(value: tab) {
                    let m = shellMetrics(ios26TabSize)
                    ZStack {
                        shellScrollContent(tab: tab, winW: ios26TabSize.width, winH: ios26TabSize.height, m: m, bottomPad: muzikoContentGap, sharedScroll: false)
                            .opacity(showNowPlaying ? 0 : 1)
                            .allowsHitTesting(!showNowPlaying)
                            .accessibilityHidden(showNowPlaying)

                        if showNowPlaying {
                            embeddedNowPlayingContainer(
                                winW: ios26TabSize.width,
                                hPad: m.hPad,
                                isCompact: m.isCompact,
                                topPad: 8,
                                bottomPad: muzikoContentGap,
                                dockPlayerWidth: 0,
                                dockHasProgress: false,
                                usesSystemBottomInset: true
                            )
                            .tint(pal.accent)
                            .zIndex(1)
                        }
                    }
                    .animation(npTransitionAnimation, value: showNowPlaying)
                    .background(pal.bg.ignoresSafeArea())
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in
                        guard sz.width > 0, sz.height > 0 else { return }
                        if abs(sz.width - ios26TabSize.width) > 1 || abs(sz.height - ios26TabSize.height) > 1 {
                            ios26TabSize = sz
                        }
                    }
                    .ignoresSafeArea(.keyboard)
                } label: {
                    Label {
                        Text(tab.title)
                    } icon: {
                        Image(uiImage: MuzikoSymbolView.tabBarTemplateImage(for: tab == .library ? "muziko.music" : tab.sfSymbol))
                    }
                }
            }
        }
        .tint(showNowPlaying ? pal.text3 : pal.accent)
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(.never)
        .tabViewBottomAccessory {
            IOS26PlayerAccessoryHost(
                pal: pal,
                isLoadingFallback: state.loadingPodcastURL != nil || state.loadingPlaylistKey != nil,
                onPlayFallback: player.currentTrack == nil ? dockFallbackAction : nil,
                isNowPlayingOpen: showNowPlaying,
                activeNowPlayingPanel: showNowPlaying ? nowPlayingInitialPanel : -1,
                onOpenNowPlaying: { panel, fromMini in
                    toggleNowPlayingPanel(panel, fromMiniInfo: fromMini, cols: 1)
                }
            )
            .tint(pal.accent)
        }
        .ignoresSafeArea(.keyboard)
        .onValueChange(of: selectedTab) { _ in
            if showNowPlaying { showNowPlaying = false }
            dismissKeyboard()
        }
    }
    #endif

    private var classicDockShell: some View {
        GeometryReader { proxy in
            let winW = proxy.size.width, winH = proxy.size.height
            let m = shellMetrics(proxy.size)
            #if os(iOS)
            let isUnifiedDock = winW >= 720 || (winW > winH && winH < 500)
            let dockH: CGFloat = isUnifiedDock ? 66 : 120
            let dockBottomInset: CGFloat = max(8, proxy.safeAreaInsets.bottom - 14)
            let contentH = winH + proxy.safeAreaInsets.bottom
            let topPad: CGFloat = 8
            #else
            let isUnifiedDock = winW >= 720
            let dockH: CGFloat = isUnifiedDock ? 84 : 160
            let dockBottomInset: CGFloat = 12
            let contentH = winH
            let topPad: CGFloat = 6
            #endif
            let bottomPad: CGFloat = dockH + dockBottomInset + muzikoContentGap

            ScrollViewReader { scrollProxy in
                ZStack(alignment: .bottom) {
                    pal.bg.ignoresSafeArea()

                    ZStack {
                        shellScrollContent(tab: selectedTab, winW: winW, winH: contentH, m: m, bottomPad: bottomPad, sharedScroll: true)
                            #if os(iOS)
                            .ignoresSafeArea(.container, edges: .bottom)
                            #endif
                            .muzikoTabScrollMemory(selectedTab: selectedTab)
                            .opacity(showNowPlaying ? 0 : 1)
                            .allowsHitTesting(!showNowPlaying)
                            .accessibilityHidden(showNowPlaying)

                        if showNowPlaying {
                            embeddedNowPlayingContainer(
                                winW: winW,
                                hPad: m.hPad,
                                isCompact: m.isCompact,
                                topPad: topPad,
                                bottomPad: bottomPad,
                                dockPlayerWidth: dockPlayerWidth(winW: winW, isUnified: isUnifiedDock),
                                dockHasProgress: true,
                                usesSystemBottomInset: false
                            )
                            #if os(iOS)
                            .ignoresSafeArea(.container, edges: .bottom)
                            #endif
                            .zIndex(1)
                        }
                    }
                    .animation(npTransitionAnimation, value: showNowPlaying)

                    floatingDock(winW: winW, isUnified: isUnifiedDock) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo("__top__", anchor: .top)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, m.hPad)
                    .padding(.bottom, dockBottomInset)
                    #if os(iOS)
                    .ignoresSafeArea(.container, edges: .bottom)
                    #endif
                    .animation(.snappy(duration: 0.22), value: isUnifiedDock)
                    .animation(.snappy(duration: 0.2), value: winW < 1024)
                }
                .onValueChange(of: selectedTab) { _ in
                    #if os(iOS)
                    dismissKeyboard()
                    #elseif os(macOS)
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    #endif
                    if #unavailable(iOS 18.0, macOS 15.0) {
                        scrollProxy.scrollTo("__top__", anchor: .top)
                    }
                }
            }
        }
        #if os(iOS)
        .ignoresSafeArea(.keyboard)
        #endif
    }

    private func hasChipsRow(for tab: MuzikoTab) -> Bool {
        switch tab {
        case .mine: return true
        case .library: return !state.localDirs.isEmpty
        case .online: return state.onlineSearchMode || !state.filteredBoards.isEmpty || state.onlineLoading || (state.isLoading && !state.isConnected)
        case .podcast:
            let remote = state.features.feedIsRemote(kind: "podcast", id: state.podcastSource)
            let busy = state.podcastLoading || (state.isLoading && !state.isConnected)
            return state.podcastSearchMode || (remote && (!state.podcastBoards.isEmpty || busy)) || (!remote && Set(state.podcastFeeds.compactMap { $0.category.isEmpty ? nil : $0.category }).count >= 2)
        case .radio:
            let remote = state.features.feedIsRemote(kind: "radio", id: state.radioSource)
            let busy = state.radioLoading || (state.isLoading && !state.isConnected)
            return state.radioSearchMode || (remote && (!state.radioBoards.isEmpty || busy)) || (!remote && !state.radios.isEmpty)
        }
    }

    @ViewBuilder
    private func shellScrollContent(tab: MuzikoTab, winW: CGFloat, winH: CGFloat, m: (popMaxH: CGFloat, colCount: Int, isCompact: Bool, hPad: CGFloat), bottomPad: CGFloat, sharedScroll: Bool) -> some View {
        #if os(macOS)
        let topChrome: CGFloat = hasChipsRow(for: tab) ? 162 : 112
        #else
        let topChrome: CGFloat = hasChipsRow(for: tab) ? 170 : 120
        #endif
        let surfaceMinH = max(240, winH - bottomPad - topChrome)
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: muzikoContentGap) {
                topHeader(winW: winW)
                switch tab {
                case .online: discoverPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .library: libraryPanel(colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .podcast: podcastPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .radio: radioPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .mine: minePanel(colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                }
            }
            .environment(\.muzikoListSurfaceMinHeight, surfaceMinH)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, m.hPad)
            #if os(macOS)
            .padding(.top, 6)
            #else
            .padding(.top, 8)
            #endif
            .padding(.bottom, sharedScroll ? bottomPad : 0)
            #if os(iOS)
            .background(Color.clear.contentShape(Rectangle()).onTapGesture { dismissKeyboard() })
            #endif
            .id("__top__")
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await refreshCurrentTabAsync() }
        #endif
        .scrollIndicators(.automatic)
        .overlay(alignment: .top) { if sharedScroll || tab == selectedTab { topStatusOverlay } }
        .muzikoScrollBottomMargin(bottomPad, usesSystemSafeArea: !sharedScroll)
        #if os(iOS)
        if #available(iOS 26.0, *) {
            scroll.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            scroll
        }
        #else
        scroll
        #endif
    }

    // MARK: - Shared Web-Style Building Blocks

    func webSearchField(
        placeholder: String,
        text: Binding<String>,
        history: [String] = [],
        maxPopoverHeight: CGFloat = 480,
        onSubmit: @escaping () -> Void,
        onClear: @escaping () -> Void,
        onSelectHistory: ((String) -> Void)? = nil,
        onClearHistory: (() -> Void)? = nil
    ) -> some View {
        ShellSearchFieldView(
            placeholder: placeholder,
            text: text,
            history: history,
            pal: pal,
            focusSeq: searchFocusSeq,
            maxPopoverHeight: maxPopoverHeight,
            preferredColorScheme: state.resolvedPreferredColorScheme,
            onSubmit: onSubmit,
            onClear: onClear,
            onSelectHistory: onSelectHistory,
            onClearHistory: onClearHistory
        )
    }

    @ViewBuilder
    func browseTopBar<Left: View, Search: View>(
        hasLeft: Bool,
        @ViewBuilder left: () -> Left,
        @ViewBuilder search: () -> Search
    ) -> some View {
        HStack(spacing: 10) {
            if hasLeft {
                left()
                    .transition(.opacity)
            }
            search()
        }
        .zIndex(20)
    }

    func webChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        ShellChipButton(title: title, active: active, pal: pal, action: action)
    }

    func listSurface<Content: View>(isLoading: Bool = false, hasContent: Bool = true, colCount: Int = 2, @ViewBuilder content: @escaping () -> Content) -> some View {
        ShellListSurfaceContainer(pal: pal, tabKey: selectedTab.rawValue, isLoading: isLoading, hasContent: hasContent, colCount: colCount, content: content)
    }

    func resolvedTabError(_ tabError: String?) -> String? {
        !state.features.remoteError.isEmpty ? state.features.remoteError : tabError
    }

    func tabErrorSurface(_ message: String, retry: @escaping () -> Void) -> some View {
        errorSurfaceView(message) {
            if !state.features.remoteError.isEmpty { Task { await state.refreshAll() } } else { retry() }
        }
    }

    func errorSurfaceView(_ message: String, onRetry: (() -> Void)? = nil) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(pal.accentSoft).frame(width: 40, height: 40)
                Image(systemName: "exclamationmark.circle").font(.system(size: 18, weight: .semibold)).foregroundStyle(pal.danger)
            }
            Text(message).font(.system(size: 14.5)).foregroundStyle(pal.text2).multilineTextAlignment(.center)
            if let onRetry {
                MuzikoBtn(tr("重试", "Retry"), pal: pal, variant: .primary, size: .md, action: onRetry)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 52)
    }

    func emptySurfaceText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(pal.text3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
    }

    func responsiveTrackGrid(
        tracks: [TrackItem],
        colCount: Int,
        isCompact: Bool = false,
        badge: @escaping (TrackItem) -> String = { _ in "" },
        onPlay: @escaping (Int) -> Void = { _ in },
        onRemoveFromPlaylist: ((TrackItem) -> Void)? = nil,
        onAppearIndex: ((Int) -> Void)? = nil
    ) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: muzikoColumnGap, alignment: .top), count: max(1, colCount))
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, item in
                Group {
                    if item.kind == "playlist" {
                        onlinePlaylistRow(pl: item, onOpen: { playOnlinePlaylist(item, openQueue: true) }, onPlayNow: { playOnlinePlaylist(item, openQueue: false) })
                    } else {
                        WebStyleTrackRow(
                            pal: pal,
                            track: item,
                            badgeText: badge(item),
                            onPlay: { onPlay(idx) },
                            onRemoveFromPlaylist: onRemoveFromPlaylist.map { fn in { fn(item) } },
                            onDeleteLocal: (state.features.canWriteLibrary && item.kind == "library" && !item.localFile.isEmpty) ? { deletingLocalTrack = item } : nil,
                            onAddToPlaylist: { openAddToPlaylist(item) },
                            onShowTrackInfo: { openTrackInfo(item) },
                            isCompact: isCompact
                        )
                    }
                }
                .onAppear { onAppearIndex?(idx) }
            }
        }
    }

    func dismissKeyboard() { dismissMuzikoKeyboard() }

    // MARK: - File Panels & Backup

    #if os(macOS)
    func pickMusicFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = tr("选择目录", "Choose Folder")
        let curDir = state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir
        if FileManager.default.fileExists(atPath: curDir) {
            panel.directoryURL = URL(fileURLWithPath: curDir, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let target = url.standardizedFileURL.path
        guard target != curDir else {
            state.showToast(tr("当前已在使用该曲库目录", "Already using this folder"))
            return
        }
        localQueryInput = ""
        Task { await state.updateLocalMusicDir(target) }
    }
    #endif
}

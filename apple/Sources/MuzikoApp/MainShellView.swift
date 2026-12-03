#if os(macOS) || os(iOS)
import SwiftUI
import MuzikoCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit

enum iOSFileImportMode {
    case audio
    case backup
}

private enum iOSPendingAboutAction {
    case exportBackup
    case importBackup
    case importAudio
}
#endif

enum MineFilterMode: Equatable {
    case favorites
    case podcast
    case radio
    case history
    case playlist(String)
}

/// macOS / iPadOS / iOS 统一原生主界面壳。
struct MainShellView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlaybackManager
    @Environment(\.colorScheme) var colorScheme

    let activeTabs: [MuzikoTab]
    @Binding var selectedTab: MuzikoTab
    @Binding var showNowPlaying: Bool
    @State private var showSlowHint: Bool = false
    @State private var showSweepBar: Bool = false
    @State private var sweepShownAt: Date? = nil
    @Binding var nowPlayingInitialPanel: Int

    @State private var showAboutSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    @State var onlineQuery: String = ""
    @State var localQueryInput: String = ""
    @State var podcastQuery: String = ""
    @State var radioQuery: String = ""
    @State var radioCategory: String = ""
    @State var mineMode: MineFilterMode = .favorites

    @State var playlistDialog: PlaylistDialogMode? = nil
    @State var addToPlaylistTrack: TrackItem? = nil
    @State var trackInfoTarget: TrackItem? = nil
    @State var showLocalDirMenu: Bool = false
    @State var showOnlineSourcePop: Bool = false
    @State var showPodcastSourcePop: Bool = false
    @State var showRadioSourcePop: Bool = false
    @State var activeRegionPopID: String? = nil
    @State private var refreshSeq: Int = 0
    @State var podcastUnplayedOnly: Bool = false
    @State var podcastInEpisodes: Bool = false
    #if os(iOS)
    @State var podcastSwipeOffset: CGFloat = 0
    #endif
    @State var dockPodcastLoading: Int = 0
    @State var podcastPresetCat: String = ""
    #if os(macOS)
    @State private var keyMonitor: Any? = nil
    @State private var mouseMonitor: Any? = nil
    @State private var macEntered: Bool = false
    #endif
    @State private var searchFocusSeq: Int = 0
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State var fileImportMode: iOSFileImportMode = .audio
    @State var showFileImporter: Bool = false
    @State var isImportingAudio: Bool = false
    @State var audioImportTask: Task<Void, Never>? = nil
    @State private var showBackupExporter: Bool = false
    @State private var exportBackupDoc: MuzikoBackupDocument = MuzikoBackupDocument()
    @State private var pendingAboutAction: iOSPendingAboutAction? = nil
    #endif
    @State var isHeaderScrolled: Bool = false

    var visiblePodcastEpisodes: [TrackItem] {
        if !podcastUnplayedOnly { return state.podcastEpisodes }
        return state.podcastEpisodes.filter { !state.isEpisodeFinished($0) }
    }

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
        case .online: return activeOnlineTracks
        case .library: return state.localTracks
        case .podcast: return podcastInEpisodes ? visiblePodcastEpisodes : []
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
        switch mineMode {
        case .favorites: return state.favorites
        case .podcast: return state.podcastFavEpisodes
        case .radio: return state.radioSubs
        case .history: return state.history
        case .playlist(let pid):
            return state.playlists.first(where: { $0.id == pid })?.items ?? []
        }
    }

    var activePlaylist: PlaylistInfo? {
        if case .playlist(let pid) = mineMode {
            return state.playlists.first(where: { $0.id == pid })
        }
        return nil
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
            #if os(macOS)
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
        .onValueChange(of: state.selectedPodcastFeed?.id) { id in
            if id == nil { podcastInEpisodes = false }
        }
        .onValueChange(of: podcastInEpisodes) { inEpisodes in
            if !inEpisodes { podcastUnplayedOnly = false }
        }
        .onValueChange(of: state.features.podcast) { if !$0 && mineMode == .podcast { mineMode = .history } }
        .onValueChange(of: state.features.radio) { if !$0 && mineMode == .radio { mineMode = .history } }
        .onValueChange(of: state.features.remoteURL) { _ in
            podcastInEpisodes = false
            podcastPresetCat = ""
            radioCategory = ""
            localQueryInput = ""
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .muzikoShowAbout)) { _ in
            showAboutSheet = true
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
            guard !hasBlockingModal, !showNowPlaying, selectedTab != .mine, !(selectedTab == .podcast && podcastInEpisodes) else { return }
            searchFocusSeq += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoSelectTab)) { note in
            guard !hasBlockingModal, let tab = note.object as? MuzikoTab, activeTabs.contains(tab) else { return }
            if showNowPlaying { showNowPlaying = false }
            selectedTab = tab
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoShowTrackInfo)) { _ in
            guard !hasBlockingModal, let cur = player.currentTrack else { return }
            trackInfoTarget = cur
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleFavorite)) { _ in
            guard !hasBlockingModal, let cur = player.currentTrack else { return }
            Task { await state.toggleFavorite(cur) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleLyrics)) { _ in
            guard !hasBlockingModal else { return }
            if showNowPlaying && nowPlayingInitialPanel != 1 { showNowPlaying = false } else { nowPlayingInitialPanel = 2; showNowPlaying = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .muzikoToggleQueue)) { _ in
            guard !hasBlockingModal else { return }
            if showNowPlaying && nowPlayingInitialPanel == 1 { showNowPlaying = false } else { nowPlayingInitialPanel = 1; showNowPlaying = true }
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
            } else if selectedTab == .mine && mineMode != .podcast && mineMode != .radio {
                list = activeMineTracks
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
        .sheet(isPresented: $showAboutSheet, onDismiss: {
            #if os(iOS)
            guard let action = pendingAboutAction else { return }
            pendingAboutAction = nil
            switch action {
            case .exportBackup:
                exportBackupForiOS()
            case .importBackup:
                fileImportMode = .backup
                showFileImporter = true
            case .importAudio:
                guard !isImportingAudio else { return }
                fileImportMode = .audio
                showFileImporter = true
            }
            #endif
        }) {
            SettingsView(
                onClose: { showAboutSheet = false },
                onExportData: {
                    #if os(macOS)
                    exportBackupToPanel()
                    #else
                    pendingAboutAction = .exportBackup
                    showAboutSheet = false
                    #endif
                },
                onImportData: {
                    #if os(macOS)
                    importBackupFromPanel()
                    #else
                    pendingAboutAction = .importBackup
                    showAboutSheet = false
                    #endif
                },
                onPickMusicFolder: {
                    #if os(macOS)
                    pickMusicFolder()
                    #else
                    pendingAboutAction = .importAudio
                    showAboutSheet = false
                    #endif
                }
            )
                .environmentObject(state)
                .environmentObject(player)
        }
        .sheet(isPresented: $showVIPSheet) {
            AppleVIPSheet(onClose: { showVIPSheet = false })
                .environmentObject(state)
                .environmentObject(player)
        }
        .sheet(item: $playlistDialog) { mode in
            PlaylistDialogSheet(
                mode: mode,
                onClose: { playlistDialog = nil },
                onCreated: { created in mineMode = .playlist(created.id) },
                onDeleted: {
                    mineMode = .favorites
                    state.setMineTab("fav")
                }
            )
            .environmentObject(state)
        }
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

        #if os(iOS)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: fileImportMode == .audio ? iOSAudioImportService.allowedContentTypes : [.json],
            allowsMultipleSelection: fileImportMode == .audio
        ) { result in
            switch fileImportMode {
            case .audio:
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
                        state.showToast(tr("选择音频失败：\(err.localizedDescription)", "Failed to pick audio: \(err.localizedDescription)"), isError: true)
                    }
                }
            case .backup:
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let data = try Data(contentsOf: url)
                            await state.importBackupData(data)
                        } catch {
                            state.showToast(tr("读取备份失败：\(error.localizedDescription)", "Failed to read backup: \(error.localizedDescription)"), isError: true)
                        }
                    }
                case .failure(let err):
                    let nsErr = err as NSError
                    if !(nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError) {
                        state.showToast(tr("选择文件失败：\(err.localizedDescription)", "Failed to pick file: \(err.localizedDescription)"), isError: true)
                    }
                }
            }
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: exportBackupDoc,
            contentType: .json,
            defaultFilename: "muziko"
        ) { result in
            switch result {
            case .success:
                state.showToast(tr("已导出 muziko.json", "Exported muziko.json"))
            case .failure(let err):
                state.showToast(tr("导出失败：\(err.localizedDescription)", "Export failed: \(err.localizedDescription)"), isError: true)
            }
        }
        #endif
    }

    // MARK: - Top Brand & Contextual Action Header

    private func topHeader(winW: CGFloat, hPad: CGFloat) -> some View {
        let showTagline = winW >= 800
        return HStack(spacing: 12) {
            if selectedTab == .podcast, podcastInEpisodes, let feed = state.selectedPodcastFeed {
                Button {
                    podcastInEpisodes = false
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(pal.card)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(pal.line, lineWidth: 1)
                                )
                                .shadow(color: pal.shadowColor, radius: 6, y: 2)
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(pal.accent)
                        }
                        .frame(width: 38, height: 38)

                        Text(feed.name)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(pal.text)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr("返回频道列表", "Back to channels"))
            } else {
                Button {
                    showAboutSheet = true
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(pal.card)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(pal.line, lineWidth: 1)
                                )
                                .shadow(color: pal.shadowColor, radius: 6, y: 2)
                            MuzikoBrandGlyph(color: pal.accent, size: 26)
                        }
                        .frame(width: 38, height: 38)

                        Text(tr("众乐乐", "Muziko"))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(pal.text)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            }

            Spacer(minLength: winW <= 430 ? 6 : 12)

            headerActions(winW: winW)
                .fixedSize(horizontal: true, vertical: false)
        }
        .animation(.easeInOut(duration: 0.18), value: showTagline)
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
        .padding(.horizontal, hPad)
        #if os(macOS)
        .padding(.top, 6)
        #else
        .padding(.top, 8)
        #endif
        .padding(.bottom, 10)
        .background {
            #if os(macOS)
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(isHeaderScrolled ? 0.75 : 0)
                .overlay(pal.bg.opacity(isHeaderScrolled ? 0.55 : 0))
                .ignoresSafeArea(edges: .top)
            MacOSTitlebarDragZoomView()
                .ignoresSafeArea(edges: .top)
            #else
            pal.bg.opacity(0.7)
                .ignoresSafeArea(edges: .top)
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyboard() }
            #endif
        }
        .overlay(alignment: .center) {
            let showPill = state.toastMessage == nil && (state.isDownloading || (showSlowHint && activeNetworkLoading))
            ZStack {
                if showPill {
                    let isDl = state.isDownloading
                    HStack(spacing: 8) {
                        if isDl { ProgressView().controlSize(.mini).tint(pal.accent).fixedSize() }
                        Text(isDl ? state.downloadStatusText : tr("网络较慢", "Slow"))
                            .font(.system(size: 12.5, weight: isDl ? .medium : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isDl ? pal.text : pal.text2)
                            .lineLimit(1)
                            .frame(minWidth: isDl ? (MuzikoL10n.isZh ? 82 : 114) : nil, alignment: .leading)
                        MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: isDl ? .danger : .secondary, size: .sm) {
                            if isDl { state.cancelDownloads() } else { state.cancelTabLoading(selectedTab.rawValue) }
                        }
                        .fixedSize()
                    }
                    .padding(.leading, isDl ? 12 : 14).padding(.trailing, 8).padding(.vertical, 5)
                    .background(pal.card)
                    .overlay(alignment: .bottomLeading) {
                        if isDl {
                            Rectangle()
                                .fill(pal.accent)
                                .frame(height: 2.5)
                                .scaleEffect(x: max(0.06, min(1, state.downloadProgress)), y: 1, anchor: .leading)
                                .animation(.easeOut(duration: 0.22), value: state.downloadProgress)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(pal.lineStrong, lineWidth: 1))
                    .shadow(color: pal.shadowColor, radius: 12, y: 4)
                    .help(isDl ? state.downloadHoverTitle : "")
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showPill)
        }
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
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(pal.line)
                    .frame(height: 0.5)
                    #if os(macOS)
                    .opacity(isHeaderScrolled ? 1 : 0)
                    #else
                    .opacity(0.65)
                    #endif
                if showSweepBar { MuzikoSweepBar(accent: pal.accent) }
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



    @ViewBuilder
    private func headerActions(winW: CGFloat) -> some View {
        let iconOnly = winW < 560
        HStack(spacing: iconOnly ? 6 : 8) {
            switch selectedTab {
            case .online:
                if state.features.canWriteLibrary && activeOnlineTracks.contains(where: \.isDownloadable) {
                    softActionButton(tr("下载", "Download"), leadingSymbol: "arrow.down.to.line", iconOnly: iconOnly) {
                        state.enqueueDownloads(activeOnlineTracks)
                    }
                }
                if !state.features.vipSourceMetas.isEmpty {
                    let loggedCount = state.vips.filter(\.isUsable).count
                    softActionButton(tr("会员", "VIP"), tinted: loggedCount > 0, leadingSymbol: "crown", iconOnly: iconOnly) {
                        showVIPSheet = true
                    }
                    .help(loggedCount > 0 ? tr("会员已登录 \(loggedCount)", "VIP signed in (\(loggedCount))") : tr("会员与音质", "VIP & Audio Quality"))
                }
            case .library:
                EmptyView()

            case .podcast:
                if let feed = podcastInEpisodes ? state.selectedPodcastFeed : nil {
                    let canFilterUnheard = podcastUnplayedOnly || (state.podcastEpisodes.contains(where: state.isEpisodeFinished) && state.podcastEpisodes.contains(where: { !state.isEpisodeFinished($0) }))
                    let subbed = state.isPodcastSubscribed(feed)
                    if canFilterUnheard {
                        softActionButton(tr("未听", "Unheard"), active: podcastUnplayedOnly, leadingSymbol: "line.3.horizontal.decrease", iconOnly: iconOnly) {
                            podcastUnplayedOnly.toggle()
                        }
                        .help(tr("只看未听", "Unheard only"))
                    }
                    softActionButton(subbed ? tr("已收藏", "Saved") : tr("收藏", "Favorite"), active: subbed, leadingSymbol: subbed ? "heart.fill" : "heart", iconOnly: iconOnly) {
                        _ = state.togglePodcastSub(feed)
                    }
                    .help(subbed ? tr("取消收藏频道", "Remove channel from favorites") : tr("收藏频道", "Favorite channel"))
                }

            case .radio:
                EmptyView()

            case .mine:
                if state.features.canWriteLibrary && mineMode != .podcast && mineMode != .radio && activeMineTracks.contains(where: \.isDownloadable) {
                    softActionButton(tr("下载", "Download"), leadingSymbol: "arrow.down.to.line", iconOnly: iconOnly) {
                        state.enqueueDownloads(activeMineTracks)
                    }
                }
                if let pl = activePlaylist {
                    Menu {
                        Button(tr("新建歌单", "New Playlist")) { playlistDialog = .create }
                        Button(tr("重新命名", "Rename")) { playlistDialog = .rename(pl) }
                        Button(tr("删除歌单", "Delete"), role: .destructive) { playlistDialog = .delete(pl) }
                    } label: {
                        softActionLabel(tr("歌单", "Playlist"), leadingSymbol: "playlist.add", iconOnly: iconOnly)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("管理歌单", "Manage Playlist"))
                } else {
                    softActionButton(tr("歌单", "Playlist"), leadingSymbol: "playlist.add", iconOnly: iconOnly) {
                        playlistDialog = .create
                    }
                }
                softActionButton(tr("设置", "Settings"), leadingSymbol: "gearshape", iconOnly: iconOnly) {
                    showAboutSheet = true
                }
            }
        }
        .animation(.easeInOut(duration: 0.18), value: iconOnly)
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
        NSApp.keyWindow?.sheetParent != nil || showAboutSheet || showVIPSheet || playlistDialog != nil || addToPlaylistTrack != nil || trackInfoTarget != nil
    }

    private func installKeyMonitor() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window?.sheetParent == nil, !hasBlockingModal else { return event }
                let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if mods == .command && !event.isARepeat && event.charactersIgnoringModifiers?.lowercased() == "w" {
                    event.window?.performClose(nil)
                    return nil
                }
                let canSearch = !showNowPlaying && selectedTab != .mine && !(selectedTab == .podcast && podcastInEpisodes)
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
                    if selectedTab == .podcast && podcastInEpisodes { podcastInEpisodes = false; return nil }
                    var cleared = false
                    switch selectedTab {
                    case .online where state.onlineSearchMode: onlineQuery = ""; state.onlineSearchMode = false; state.onlineError = nil; cleared = true
                    case .library where !localQueryInput.isEmpty: localQueryInput = ""; cleared = true
                    case .podcast where state.podcastSearchMode: podcastQuery = ""; state.exitPodcastSearch(); cleared = true
                    case .radio where state.radioSearchMode: radioQuery = ""; state.exitRadioSearch(); cleared = true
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
                case "l": if showNowPlaying && nowPlayingInitialPanel != 1 { showNowPlaying = false } else { nowPlayingInitialPanel = 2; showNowPlaying = true }; return nil
                case "q": if showNowPlaying && nowPlayingInitialPanel == 1 { showNowPlaying = false } else { nowPlayingInitialPanel = 1; showNowPlaying = true }; return nil
                case "/": if canSearch { searchFocusSeq += 1; return nil }; return event
                default: return event
                }
            }
        }
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if let win = event.window, win.sheetParent == nil, let editor = win.firstResponder as? NSTextView {
                    let fieldView: NSView = (editor.delegate as? NSView) ?? editor
                    let fieldRect = fieldView.convert(fieldView.bounds, to: nil).insetBy(dx: -36, dy: -16)
                    if !fieldRect.contains(event.locationInWindow) {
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
            await state.rescanLocal()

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
            if podcastInEpisodes, let feed = state.selectedPodcastFeed {
                await state.loadPodcast(feed)
            } else if state.podcastSearchMode && !podcastQuery.isEmpty {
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
            await state.ensureTabLoaded("mine", force: true)
        }
    }

    private func softActionLabel(_ title: String, active: Bool = false, tinted: Bool = false, leadingSymbol: String? = nil, disabled: Bool = false, iconOnly: Bool = false) -> some View {
        MuzikoBtnLabel(title, pal: pal, variant: .secondary, size: .md, icon: leadingSymbol, iconOnly: iconOnly, active: active, tinted: tinted)
    }

    private func softActionButton(_ title: String, active: Bool = false, tinted: Bool = false, leadingSymbol: String? = nil, disabled: Bool = false, iconOnly: Bool = false, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: .secondary, size: .md, icon: leadingSymbol, iconOnly: iconOnly, active: active, tinted: tinted, action: action)
            .disabled(disabled)
    }

    struct DropOption: Identifiable {
        let id: String
        let title: String
        let active: Bool
        let isDivider: Bool
        let action: () -> Void
        init(id: String, title: String, active: Bool, action: @escaping () -> Void) {
            self.id = id; self.title = title; self.active = active; self.isDivider = false; self.action = action
        }
        static func divider(_ id: String = "__sep__") -> DropOption { DropOption(dividerID: id) }
        private init(dividerID: String) { self.id = dividerID; self.title = ""; self.active = false; self.isDivider = true; self.action = {} }
    }

    func dropTriggerButton(_ title: String, isPresented: Binding<Bool>) -> some View {
        Button { isPresented.wrappedValue.toggle() } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(pal.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(pal.text3)
            }
            .padding(.horizontal, 14).frame(height: 52)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(pal.line, lineWidth: 1))
            .shadow(color: pal.shadowColor, radius: 8, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.muzikoPlain)
    }

    func regionSegButton(_ title: String, active: Bool, multi: Bool = true, onActivate: @escaping () -> Void, onToggleDrop: @escaping () -> Void) -> some View {
        let lit = active && multi
        return HStack(spacing: 0) {
            Button { if active { onToggleDrop() } else { onActivate() } } label: {
                Text(title).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.leading, 12).padding(.trailing, 3).frame(height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.muzikoPlain)
            Button(action: onToggleDrop) {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .padding(.leading, 3).padding(.trailing, 10).frame(height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.muzikoPlain)
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(lit ? pal.chipActiveFg : pal.text2)
        .background(lit ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func selectionPopover(_ items: [DropOption], minWidth: CGFloat = 152, maxWidth: CGFloat? = nil, maxHeight: CGFloat = 560) -> some View {
        #if os(iOS)
        let rowH: CGFloat = 38
        let minPopH: CGFloat = 160
        let targetW = min(maxWidth ?? 260, max(minWidth, ceil(items.filter { !$0.isDivider }.map {
            $0.title.reduce(CGFloat(58)) { $0 + ($1.isASCII ? 8.0 : 14.0) }
        }.max() ?? minWidth)))
        #else
        let rowH: CGFloat = 34
        let minPopH: CGFloat = 240
        #endif
        let contentH = items.reduce(CGFloat(12)) { $0 + ($1.isDivider ? 7 : rowH + 2) }
        let targetH = min(contentH, max(minPopH, maxHeight))
        let needsScroll = contentH > targetH
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: needsScroll) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        if item.isDivider {
                            Divider().padding(.vertical, 3)
                        } else {
                            Button(action: item.action) {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(item.active ? pal.accent : pal.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if item.active {
                                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(pal.accent)
                                    }
                                }
                                .padding(.horizontal, 10).frame(height: rowH)
                                .background(item.active ? pal.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.muzikoPlain)
                            .id(item.id)
                        }
                    }
                }
                .padding(6)
            }
            .scrollDisabled(!needsScroll)
            .onAppear {
                if needsScroll, let cur = items.first(where: \.active)?.id {
                    DispatchQueue.main.async { proxy.scrollTo(cur, anchor: .center) }
                }
            }
        }
        #if os(iOS)
        .frame(width: targetW, height: targetH)
        #else
        .frame(minWidth: minWidth, maxWidth: maxWidth)
        .frame(height: targetH)
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .muzikoCompactPopover(background: pal.card)
    }

    #if os(iOS)
    @available(iOS 26.0, *)
    private var ios26LiquidGlassShell: some View {
        TabView(selection: $selectedTab) {
            ForEach(activeTabs) { tab in
                Tab(value: tab) {
                    GeometryReader { proxy in
                        let m = shellMetrics(proxy.size)
                        ZStack {
                            pal.bg.ignoresSafeArea()
                            shellScrollContent(tab: tab, winW: proxy.size.width, winH: proxy.size.height, m: m, bottomPad: 24, sharedScroll: false)
                                .muzikoTabScrollMemory(selectedTab: nil, podcastInEpisodes: tab == .podcast ? podcastInEpisodes : false, isHeaderScrolled: $isHeaderScrolled)
                        }
                    }
                } label: {
                    Label {
                        Text(tab.title)
                    } icon: {
                        Image(uiImage: MuzikoSymbolView.tabBarTemplateImage(for: tab == .library ? "muziko.music" : tab.sfSymbol))
                    }
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            IOS26PlayerAccessoryHost(
                pal: pal,
                isLoadingFallback: dockPodcastLoading > 0,
                onPlayFallback: player.currentTrack == nil ? dockFallbackAction : nil,
                onOpenNowPlaying: { panel in
                    nowPlayingInitialPanel = panel
                    showNowPlaying = true
                }
            )
        }
        .onValueChange(of: selectedTab) { _ in dismissKeyboard() }
    }
    #endif

    private var classicDockShell: some View {
        GeometryReader { proxy in
            let winW = proxy.size.width, winH = proxy.size.height
            let m = shellMetrics(proxy.size)
            #if os(iOS)
            let isUnifiedDock = winW >= 720 || (winW > winH && winH < 500)
            let bottomPad: CGFloat = isUnifiedDock ? 84 : 132
            let dockBottomInset: CGFloat = max(8, proxy.safeAreaInsets.bottom - 14)
            #else
            let isUnifiedDock = winW >= 720
            let bottomPad: CGFloat = isUnifiedDock ? 120 : 186
            let dockBottomInset: CGFloat = 12
            #endif

            ScrollViewReader { scrollProxy in
                ZStack(alignment: .bottom) {
                    pal.bg.ignoresSafeArea()

                    shellScrollContent(tab: selectedTab, winW: winW, winH: winH, m: m, bottomPad: bottomPad, sharedScroll: true)
                        .muzikoTabScrollMemory(selectedTab: selectedTab, podcastInEpisodes: podcastInEpisodes, isHeaderScrolled: $isHeaderScrolled)

                    floatingDock(winW: winW, isUnified: isUnifiedDock) {
                        if isHeaderScrolled {
                            withAnimation(.easeOut(duration: 0.25)) {
                                scrollProxy.scrollTo("__top__", anchor: .top)
                            }
                        } else if selectedTab == .podcast && podcastInEpisodes {
                            podcastInEpisodes = false
                        } else {
                            refreshCurrentTab()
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
                        isHeaderScrolled = false
                    }
                }
                .onValueChange(of: podcastInEpisodes) { inEpisodes in
                    if #unavailable(iOS 18.0, macOS 15.0), inEpisodes {
                        scrollProxy.scrollTo("__top__", anchor: .top)
                    }
                }
            }
        }
    }

    private func shellScrollContent(tab: MuzikoTab, winW: CGFloat, winH: CGFloat, m: (popMaxH: CGFloat, colCount: Int, isCompact: Bool, hPad: CGFloat), bottomPad: CGFloat, sharedScroll: Bool) -> some View {
        let topChrome: CGFloat = (tab == .podcast && podcastInEpisodes) ? 0 : ((tab == .library || tab == .mine) ? 64 : 112)
        let surfaceMinH = max(240, winH - 58 - 8 - bottomPad - topChrome)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch tab {
                case .online: discoverPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .library: libraryPanel(colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .podcast: podcastPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .radio: radioPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .mine: minePanel(colCount: m.colCount, isCompact: m.isCompact)
                }
            }
            .environment(\.muzikoListSurfaceMinHeight, surfaceMinH)
            .animation(sharedScroll ? .easeOut(duration: 0.14) : nil, value: selectedTab)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, m.hPad)
            .padding(.top, 8)
            .padding(.bottom, bottomPad)
            .id("__top__")
            #if os(macOS)
            .background(MacOSVScrollObserver(isScrolled: $isHeaderScrolled))
            #elseif os(iOS)
            .background {
                if sharedScroll, #unavailable(iOS 18.0) {
                    GeometryReader { g in
                        Color.clear.preference(key: MainScrollOffsetKey.self, value: g.frame(in: .named("mainScroll")).minY)
                    }
                }
            }
            #endif
        }
        #if os(iOS)
        .coordinateSpace(name: "mainScroll")
        .onPreferenceChange(MainScrollOffsetKey.self) { minY in
            if sharedScroll, #unavailable(iOS 18.0) {
                let scrolled = minY < -4
                if scrolled != isHeaderScrolled { isHeaderScrolled = scrolled }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refreshCurrentTabAsync() }
        #endif
        .scrollIndicators(.automatic)
        .safeAreaInset(edge: .top, spacing: 0) {
            topHeader(winW: winW, hPad: m.hPad)
        }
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

    func webAccentButton(_ title: String, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: .primary, size: .lg, action: action)
    }

    func webChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                .padding(.horizontal, 18)
                .frame(height: 40)
                .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
                .shadow(color: active ? .clear : pal.shadowColor, radius: 5, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.muzikoPlain)
    }

    func listSurface<Content: View>(isLoading: Bool = false, hasContent: Bool = true, colCount: Int = 2, @ViewBuilder content: @escaping () -> Content) -> some View {
        ShellListSurfaceContainer(pal: pal, tabKey: selectedTab.rawValue, isLoading: isLoading, hasContent: hasContent, colCount: colCount, content: content)
    }

    func errorSurfaceView(_ message: String) -> some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(pal.accentSoft).frame(width: 38, height: 38)
                Image(systemName: "exclamationmark.circle").font(.system(size: 17, weight: .semibold)).foregroundStyle(pal.accent)
            }
            Text(message).font(.system(size: 14.5)).foregroundStyle(pal.text3).multilineTextAlignment(.center)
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
        badge: @escaping (TrackItem) -> String,
        onPlay: @escaping (Int) -> Void,
        onRemoveFromPlaylist: ((TrackItem) -> Void)? = nil,
        onAppearIndex: ((Int) -> Void)? = nil
    ) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: max(1, colCount))
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, item in
                WebStyleTrackRow(
                    pal: pal,
                    track: item,
                    badgeText: badge(item),
                    onPlay: { onPlay(idx) },
                    onRemoveFromPlaylist: onRemoveFromPlaylist.map { fn in { fn(item) } },
                    onAddToPlaylist: { addToPlaylistTrack = item },
                    onShowTrackInfo: { trackInfoTarget = item },
                    isCompact: isCompact
                )
                .onAppear { onAppearIndex?(idx) }
            }
        }
    }

    func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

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

    func exportBackupToPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "muziko.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let data = try await state.exportBackupData()
                    try data.write(to: url, options: .atomic)
                    state.showToast(tr("已导出 muziko.json", "Exported muziko.json"))
                } catch {
                    state.showToast(tr("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), isError: true)
                }
            }
        }
    }

    func importBackupFromPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let data = try Data(contentsOf: url)
                    await state.importBackupData(data)
                } catch {
                    state.showToast(tr("读取备份失败：\(error.localizedDescription)", "Failed to read backup: \(error.localizedDescription)"), isError: true)
                }
            }
        }
    }
    #else
    func exportBackupForiOS() {
        Task {
            do {
                let data = try await state.exportBackupData()
                exportBackupDoc = MuzikoBackupDocument(data: data)
                showBackupExporter = true
            } catch {
                state.showToast(tr("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), isError: true)
            }
        }
    }
    #endif
}
#endif

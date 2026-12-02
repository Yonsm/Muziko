#if os(macOS) || os(iOS)
import SwiftUI
import MuzikoCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit

private enum iOSFileImportMode {
    case audio
    case backup
}

private enum iOSPendingAboutAction {
    case exportBackup
    case importBackup
    case importAudio
}
#endif

private enum MineFilterMode: Equatable {
    case favorites
    case podcast
    case radio
    case history
    case playlist(String)
}

private enum PlaylistDialogMode: Identifiable {
    case create
    case rename(PlaylistInfo)
    case delete(PlaylistInfo)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let pl): return "rename-\(pl.id)"
        case .delete(let pl): return "delete-\(pl.id)"
        }
    }
}

/// macOS / iPadOS / iOS 统一原生主界面壳。
struct MainShellView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme

    let activeTabs: [MuzikoTab]
    @Binding var selectedTab: MuzikoTab
    @Binding var showNowPlaying: Bool
    @State private var showSlowHint: Bool = false
    @State private var showSweepBar: Bool = false
    @State private var sweepShownAt: Date? = nil
    @Binding var nowPlayingInitialPanel: Int

    @State private var showAboutSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    @State private var onlineQuery: String = ""
    @State private var localQueryInput: String = ""
    @State private var podcastQuery: String = ""
    @State private var radioQuery: String = ""
    @State private var radioCategory: String = ""
    @State private var mineMode: MineFilterMode = .favorites

    @State private var playlistDialog: PlaylistDialogMode? = nil
    @State private var addToPlaylistTrack: TrackItem? = nil
    @State private var trackInfoTarget: TrackItem? = nil
    @State private var showLocalDirMenu: Bool = false
    @State private var showOnlineSourcePop: Bool = false
    @State private var showPodcastSourcePop: Bool = false
    @State private var showRadioSourcePop: Bool = false
    @State private var activeRegionPopID: String? = nil
    @State private var refreshSeq: Int = 0
    @State private var podcastUnplayedOnly: Bool = false
    @State private var podcastInEpisodes: Bool = false
    @State private var dockPodcastLoading: Int = 0
    @State private var podcastPresetCat: String = ""
    #if os(macOS)
    @State private var keyMonitor: Any? = nil
    @State private var mouseMonitor: Any? = nil
    @State private var macEntered: Bool = false
    @State private var showSwitchCoreSheet: Bool = false
    #endif
    @State private var searchFocusSeq: Int = 0
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var fileImportMode: iOSFileImportMode = .audio
    @State private var showFileImporter: Bool = false
    @State private var isImportingAudio: Bool = false
    @State private var audioImportTask: Task<Void, Never>? = nil
    @State private var showBackupExporter: Bool = false
    @State private var exportBackupDoc: MuzikoBackupDocument = MuzikoBackupDocument()
    @State private var pendingAboutAction: iOSPendingAboutAction? = nil
    #endif
    @State private var isHeaderScrolled: Bool = false

    private var visiblePodcastEpisodes: [TrackItem] {
        if !podcastUnplayedOnly { return state.podcastEpisodes }
        return state.podcastEpisodes.filter { !state.isEpisodeFinished($0) }
    }

    private var visiblePodcastFeeds: [PodcastFeed] {
        if state.podcastSearchMode { return state.podcastSearchResults }
        let isPodRemote = state.features.feedIsRemote(kind: "podcast", id: state.podcastSource)
        let kw = podcastQuery.lowercased()
        return state.podcastFeeds.filter { f in
            if !isPodRemote && !podcastPresetCat.isEmpty && f.category != podcastPresetCat { return false }
            if !isPodRemote && !kw.isEmpty { return f.name.lowercased().contains(kw) || f.category.lowercased().contains(kw) }
            return true
        }
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    private var activeOnlineTracks: [TrackItem] {
        state.onlineSearchMode ? state.searchTracks : state.boardTracks
    }

    private var currentTabPlayableTracks: [TrackItem] {
        switch selectedTab {
        case .online: return activeOnlineTracks
        case .library: return state.localTracks
        case .podcast: return podcastInEpisodes ? visiblePodcastEpisodes : []
        case .radio: return filteredRadios
        case .mine: return activeMineTracks
        }
    }

    private var filteredRadios: [TrackItem] {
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

    private var activeMineTracks: [TrackItem] {
        switch mineMode {
        case .favorites: return state.favorites
        case .podcast: return state.podcastFavEpisodes
        case .radio: return state.radioSubs
        case .history: return state.history
        case .playlist(let pid):
            return state.playlists.first(where: { $0.id == pid })?.items ?? []
        }
    }

    private var activePlaylist: PlaylistInfo? {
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
        .onReceive(NotificationCenter.default.publisher(for: .muzikoShowCore)) { _ in
            showSwitchCoreSheet = true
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
        .sheet(isPresented: $showSwitchCoreSheet) {
            SwitchRemoteCoreSheet(
                initialURL: state.features.remoteURL,
                onSuccess: { showSwitchCoreSheet = false },
                onClose: { showSwitchCoreSheet = false }
            )
            .environmentObject(state)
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
                .overlay(alignment: .top) { MuzikoToastOverlay(pal: pal, inSheet: true) }
                .animation(.easeInOut(duration: 0.2), value: state.toastMessage)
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
                .help(tr("关于与设置", "About & Settings"))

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
            if state.toastMessage == nil, state.isDownloading || (showSlowHint && activeNetworkLoading) {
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
        .task(id: "\(selectedTab.rawValue)|\(activeNetworkLoading)") {
            showSlowHint = false
            guard activeNetworkLoading else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled && activeNetworkLoading { withAnimation(.easeOut(duration: 0.16)) { showSlowHint = true } }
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

    private func installKeyMonitor() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard !showAboutSheet, !showVIPSheet, playlistDialog == nil, addToPlaylistTrack == nil, trackInfoTarget == nil else { return event }
                let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
                let canSearch = !showNowPlaying && selectedTab != .mine && !(selectedTab == .podcast && podcastInEpisodes)
                if mods == .command && !event.isARepeat && event.charactersIgnoringModifiers?.lowercased() == "f" {
                    if canSearch { searchFocusSeq += 1; return nil }
                    return event
                }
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
    private func refreshCurrentTab() {
        Task { @MainActor in
            await refreshCurrentTabAsync()
        }
    }

    @MainActor
    private func refreshCurrentTabAsync() async {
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
                // 主动刷新已选播客时强制拉取单集，loadPodcast 内部递增 podcastQuerySeq 拦截旧回调
                await state.loadPodcast(feed)
            } else {
                await state.ensureTabLoaded("podcast", force: true)
            }

        case .radio:
            await state.ensureTabLoaded("radio", force: true)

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

    private struct DropOption: Identifiable {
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

    private func dropTriggerButton(_ title: String, isPresented: Binding<Bool>) -> some View {
        Button { isPresented.wrappedValue.toggle() } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(pal.text).lineLimit(1)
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

    private func regionSegButton(_ title: String, active: Bool, multi: Bool = true, onActivate: @escaping () -> Void, onToggleDrop: @escaping () -> Void) -> some View {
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
        .font(.system(size: 13.5, weight: lit ? .semibold : .medium))
        .foregroundStyle(lit ? pal.chipActiveFg : pal.text2)
        .background(lit ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func selectionPopover(_ items: [DropOption], minWidth: CGFloat = 152, maxWidth: CGFloat? = nil, maxHeight: CGFloat = 560) -> some View {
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
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        if item.isDivider {
                            Divider().padding(.vertical, 3)
                        } else {
                            Button(action: item.action) {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .font(.system(size: 13, weight: item.active ? .semibold : .medium))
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
            .onAppear {
                if let cur = items.first(where: \.active)?.id {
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
        .background(pal.card)
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .muzikoCompactPopover(background: pal.card)
    }

    // MARK: - Panel 1: 发现 (Discover)

    private func shouldCollapsePlainSources(winW: CGFloat, hPad: CGFloat, plainLabels: [String], regionLabels: [String]) -> Bool {
        guard plainLabels.count > 1 else { return false }
        func estW(_ s: String) -> CGFloat { s.reduce(0) { $0 + ($1.isASCII ? 8.0 : 14.0) } }
        let plainW = plainLabels.reduce(CGFloat(0)) { $0 + estW($1) + 24 }
        let regionW = regionLabels.reduce(CGFloat(0)) { $0 + estW($1) + 36 }
        let gaps = CGFloat(max(0, plainLabels.count + regionLabels.count - 1)) * 3
        let expandedW = plainW + regionW + gaps + 12
        let avail = winW - hPad * 2 - 76 - 20 - 170
        return expandedW > avail
    }

    private func segButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(active ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.muzikoPlain)
    }

    private func segBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .padding(5)
            .frame(height: 52)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(pal.line, lineWidth: 1))
            .shadow(color: pal.shadowColor, radius: 8, y: 2)
    }

    private func loadMoreButton(_ title: String, isLoading: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            MuzikoBtn(title, pal: pal, variant: .secondary, size: .lg, loading: isLoading, action: action)
            Spacer()
        }
    }

    private var chipSkeletonRow: some View {
        ForEach([64, 82, 68, 76, 60], id: \.self) { w in
            Capsule()
                .fill(pal.card.opacity(0.65))
                .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                .frame(width: CGFloat(w), height: 40)
        }
    }

    private func discoverPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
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
                                    }, minWidth: 132, maxHeight: popMaxH)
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
    private var boardTabsBar: some View {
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

    private func applyOnlineSource(_ value: String) {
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

    private func libraryPanel(colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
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
                        Task { if await state.loadLocalPage(reset: true, query: localQueryInput) { localQueryInput = "" } }
                    },
                    onClear: {
                        localQueryInput = ""
                        Task { await state.loadLocalPage(reset: true, query: "") }
                    }
                )

                webAccentButton(tr("搜索", "Search")) {
                    dismissKeyboard()
                    Task { if await state.loadLocalPage(reset: true, query: localQueryInput) { localQueryInput = "" } }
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

    private func podcastPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
        let inEpisodes = podcastInEpisodes && state.selectedPodcastFeed != nil
        return VStack(spacing: 0) {
            if inEpisodes, let feed = state.selectedPodcastFeed {
                podcastEpisodesView(feed: feed, colCount: colCount, isCompact: isCompact)
            } else {
                podcastChannelsView(winW: winW, hPad: hPad, colCount: colCount, popMaxH: popMaxH)
            }
        }
        .animation(.easeOut(duration: 0.14), value: inEpisodes)
    }

    /// 播客二级结构 · 第一层：频道浏览（源/地区 + 分类胶囊 + 双列频道卡片）
    private func podcastChannelsView(winW: CGFloat, hPad: CGFloat, colCount: Int, popMaxH: CGFloat) -> some View {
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
                        }, minWidth: 132, maxHeight: popMaxH)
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
    private func podcastEpisodesView(feed: PodcastFeed, colCount: Int, isCompact: Bool) -> some View {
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

    private func podcastFeedRow(feed: PodcastFeed, onOpen: @escaping () -> Void, onPlayLatest: @escaping () -> Void) -> some View {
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
                    .font(.system(size: 15, weight: .semibold))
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

    private func submitPodcastQuery() {
        let raw = podcastQuery
        guard !raw.isEmpty else { return }
        Task {
            let res = await state.submitPodcastQuery(raw, autoLoadFirst: false)
            if res.isURL { podcastQuery = "" }
            if res.openedFeed { podcastInEpisodes = true }
        }
    }

    private func submitRadioQuery() {
        let raw = radioQuery
        guard !raw.isEmpty else { return }
        Task {
            if await state.submitRadioQuery(raw) { radioQuery = "" }
        }
    }


    // MARK: - Panel 4: 电台 (Radio)

    private func radioPanel(winW: CGFloat, hPad: CGFloat, colCount: Int, isCompact: Bool, popMaxH: CGFloat) -> some View {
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
                        }, minWidth: 132, maxHeight: popMaxH)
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

    private func syncMineMode() {
        if case .playlist(let pid) = mineMode, state.playlists.contains(where: { $0.id == pid }) { return }
        let t = state.resolvedMineTab()
        mineMode = t == "hist" ? .history : (t == "podcast" ? .podcast : (t == "radio" ? .radio : .favorites))
    }

    private var activeMineScrollID: String {
        switch mineMode {
        case .history: return "hist"
        case .favorites: return "fav"
        case .podcast: return "podcast"
        case .radio: return "radio"
        case .playlist(let id): return "pl:\(id)"
        }
    }

    private func minePanel(colCount: Int, isCompact: Bool) -> some View {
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

    // MARK: - Bottom Floating Dock（宽窗单条合一并随窗宽伸展，窄窗 <760pt 自动拆为上下同宽双条）

    private func preparePodcastFeed(_ feed: PodcastFeed) {
        let sameFeed = state.selectedPodcastFeed?.id == feed.id && state.selectedPodcastFeed?.url == feed.url
        state.selectedPodcastFeed = feed
        if !sameFeed {
            state.podcastEpisodes = []
            state.podcastError = nil
            state.podcastLoading = true
        } else if state.podcastEpisodes.isEmpty {
            state.podcastLoading = true
        }
    }

    private func openPodcastFeed(_ feed: PodcastFeed, switchTab: Bool = false) {
        preparePodcastFeed(feed)
        if switchTab { selectedTab = .podcast }
        podcastInEpisodes = true
        Task { await state.loadPodcast(feed) }
    }

    private func playPodcastFeed(_ feed: PodcastFeed, enter: Bool = true) {
        if enter {
            preparePodcastFeed(feed)
            selectedTab = .podcast
            podcastInEpisodes = true
        } else {
            dockPodcastLoading += 1
        }
        Task {
            defer { if !enter { dockPodcastLoading = max(0, dockPodcastLoading - 1) } }
            await state.loadPodcast(feed)
            if !state.podcastEpisodes.isEmpty {
                let start = state.pickPodcastResumeIndex(state.podcastEpisodes)
                state.playTracks(state.podcastEpisodes, startIndex: start)
            } else if !enter, let err = state.podcastError {
                state.showToast(err, isError: true)
            }
        }
    }

    private var dockFallbackAction: (() -> Void)? {
        let list = currentTabPlayableTracks
        if !list.isEmpty {
            if list[0].kind == "radio" { return { state.playTracks([list[0]], startIndex: 0) } }
            return { state.playTracks(list, startIndex: 0) }
        }
        if selectedTab == .podcast && !podcastInEpisodes {
            if let first = visiblePodcastFeeds.first { return { playPodcastFeed(first, enter: false) } }
        } else if selectedTab == .mine && mineMode == .podcast, let first = state.podcastSubs.first {
            return { playPodcastFeed(first, enter: false) }
        }
        return { state.showToast(tr("暂无可播放内容", "Nothing to play")) }
    }

    private func shellMetrics(_ size: CGSize) -> (popMaxH: CGFloat, colCount: Int, isCompact: Bool, hPad: CGFloat) {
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

    #if os(iOS)
    @available(iOS 26.0, *)
    private var ios26LiquidGlassShell: some View {
        TabView(selection: $selectedTab) {
            ForEach(activeTabs) { tab in
                Tab(value: tab) {
                    GeometryReader { proxy in
                        let m = shellMetrics(proxy.size)
                        ScrollViewReader { scrollProxy in
                            ZStack {
                                pal.bg.ignoresSafeArea()
                                shellScrollContent(tab: tab, winW: proxy.size.width, m: m, bottomPad: 24, sharedScroll: false)
                                    .muzikoTabScrollMemory(selectedTab: nil, podcastInEpisodes: tab == .podcast ? podcastInEpisodes : false, isHeaderScrolled: $isHeaderScrolled)
                            }
                            .onValueChange(of: podcastInEpisodes) { inEpisodes in
                                if tab == .podcast && inEpisodes {
                                    if #unavailable(iOS 18.0) { scrollProxy.scrollTo("__top__", anchor: .top) }
                                }
                            }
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

                    shellScrollContent(tab: selectedTab, winW: winW, m: m, bottomPad: bottomPad, sharedScroll: true)
                        .muzikoTabScrollMemory(selectedTab: selectedTab, podcastInEpisodes: podcastInEpisodes, isHeaderScrolled: $isHeaderScrolled)

                    floatingDock(winW: winW, isUnified: isUnifiedDock) {
                        if isHeaderScrolled {
                            withAnimation(.easeOut(duration: 0.25)) {
                                scrollProxy.scrollTo("__top__", anchor: .top)
                            }
                        } else if selectedTab == .podcast && podcastInEpisodes {
                            podcastInEpisodes = false
                        } else if selectedTab == .library {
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

    private func shellScrollContent(tab: MuzikoTab, winW: CGFloat, m: (popMaxH: CGFloat, colCount: Int, isCompact: Bool, hPad: CGFloat), bottomPad: CGFloat, sharedScroll: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch tab {
                case .online: discoverPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .library: libraryPanel(colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .podcast: podcastPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .radio: radioPanel(winW: winW, hPad: m.hPad, colCount: m.colCount, isCompact: m.isCompact, popMaxH: m.popMaxH)
                case .mine: minePanel(colCount: m.colCount, isCompact: m.isCompact)
                }
            }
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

    @ViewBuilder
    private func floatingDock(winW: CGFloat, isUnified: Bool, onReselectTab: @escaping () -> Void) -> some View {
        let isLive = player.currentTrack?.isLive ?? false
        let fallbackPlay = player.currentTrack == nil ? dockFallbackAction : nil
        let isCompactDock = winW <= 430
        let isCompactWide = winW < 1024
        let dockShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if !isUnified {
            let playerW = winW - (isCompactDock ? 44 : 60)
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
                    isLoadingFallback: dockPodcastLoading > 0,
                    onPlayFallback: fallbackPlay,
                    playerWidth: playerW,
                    isCompact: isCompactDock,
                    onOpenNowPlaying: { panel in
                        nowPlayingInitialPanel = panel
                        showNowPlaying = true
                    }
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

                let tabsW = CGFloat(activeTabs.count) * (isCompactWide ? 52 : 66)
                    + CGFloat(max(0, activeTabs.count - 1)) * 4
                    + (isCompactWide ? 45 : 65)
                DockPlayerConsole(
                    pal: pal,
                    isLive: isLive,
                    isLoadingFallback: dockPodcastLoading > 0,
                    onPlayFallback: fallbackPlay,
                    playerWidth: winW - 32 - tabsW,
                    onOpenNowPlaying: { panel in
                        nowPlayingInitialPanel = panel
                        showNowPlaying = true
                    }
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

    private func dockTabButton(_ tab: MuzikoTab, width: CGFloat?, height: CGFloat, onReselect: @escaping () -> Void) -> some View {
        let active = (selectedTab == tab)
        return Button {
            muzikoHaptic(.light)
            if active {
                onReselect()
            } else {
                selectedTab = tab
            }
        } label: {
            VStack(spacing: 3) {
                MuzikoSymbolView(tab == .library ? "muziko.music" : tab.sfSymbol, size: 20, weight: active ? .semibold : .regular)
                    .frame(height: 22)
                Text(tab.title)
                    #if os(iOS)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    #else
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    #endif
            }
            .foregroundStyle(active ? pal.accent : pal.text3)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(active ? pal.tabLens : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.muzikoPlain)
    }

    // MARK: - Shared Web-Style Building Blocks

    private func webSearchField(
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

    private func webAccentButton(_ title: String, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: .primary, size: .lg, action: action)
    }

    private func webChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: active ? .semibold : .medium))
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

    private func listSurface<Content: View>(isLoading: Bool = false, hasContent: Bool = true, colCount: Int = 2, @ViewBuilder content: @escaping () -> Content) -> some View {
        ShellListSurfaceContainer(pal: pal, tabKey: selectedTab.rawValue, isLoading: isLoading, hasContent: hasContent, colCount: colCount, content: content)
    }

    private func errorSurfaceView(_ message: String) -> some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(pal.accentSoft).frame(width: 38, height: 38)
                Image(systemName: "exclamationmark.circle").font(.system(size: 17, weight: .semibold)).foregroundStyle(pal.accent)
            }
            Text(message).font(.system(size: 14.5)).foregroundStyle(pal.text3).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 52)
    }

    private func emptySurfaceText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(pal.text3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
    }

    private func responsiveTrackGrid(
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

    private func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    // MARK: - File Panels & Backup

    #if os(macOS)
    private func pickMusicFolder() {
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

    private func exportBackupToPanel() {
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

    private func importBackupFromPanel() {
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
    private func exportBackupForiOS() {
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

// MARK: - Dock Right Player Console (2-Row Web .float-player)

private struct DockProgressRow: View {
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

private struct DockPlayerConsole: View {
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
    let onOpenNowPlaying: (Int) -> Void
    private static let optTransition: AnyTransition = .opacity.combined(with: .scale(scale: 0.88))

    // 4→10 通用优先级预算：1=歌词 2=上一首 3=循环 4=倍速 5=定时 6=音量
    private var optLevel: Int {
        #if os(iOS)
        var left = playerWidth - 280
        #else
        var left = playerWidth - 385
        #endif
        var n = 0
        for c: CGFloat in [38, 38, 38, 48, 38, 106] {
            guard left >= c else { break }
            left -= c
            n += 1
        }
        return n
    }

    var body: some View {
        let track = player.currentTrack
        let hasQueue = !player.queue.isEmpty
        let hasTrack = track != nil
        let opt = isInlineAccessory ? 0 : optLevel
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
                    let hasCover = !(track?.pic.isEmpty ?? true)
                    onOpenNowPlaying((hasCover || !(track?.supportsLyrics ?? false)) ? 0 : 2)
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
                        .overlay(RoundedRectangle(cornerRadius: coverRadius, style: .continuous).stroke(pal.line, lineWidth: 1))

                        VStack(alignment: .leading, spacing: 1) {
                            Text(track?.title ?? tr("未在播放", "Not Playing"))
                                .font(.system(size: dense ? 13.5 : 14.5, weight: .semibold))
                                .foregroundStyle(pal.text)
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr("展开正在播放与歌词", "Open Now Playing & Lyrics"))

                HStack(spacing: dense ? 1 : 3) {
                    if !isInlineAccessory {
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
                    }

                    if opt >= 3 {
                        dockIconButton(player.playMode.sfSymbol, active: player.playMode != .list, help: tr("播放模式：\(player.playMode.label)", "Loop mode: \(player.playMode.label)")) {
                            let m = player.cyclePlayMode()
                            state.showToast(m.label)
                        }
                        .transition(Self.optTransition)
                    }

                    if opt >= 2 {
                        dockIconButton("backward.end.fill", disabled: !hasQueue, help: tr("上一首 (←)", "Previous (←)")) {
                            muzikoHaptic(.light)
                            player.previous()
                        }
                        .transition(Self.optTransition)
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
                            .modifier(PlayPulseModifier(active: player.isBuffering || isLoadingFallback, color: pal.accent))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.muzikoIcon)
                    .help(hasTrack ? tr("播放 / 暂停 (Space)", "Play / Pause (Space)") : tr("播放当前列表", "Play current list"))

                    dockIconButton("forward.end.fill", disabled: !hasQueue, help: tr("下一首 (→)", "Next (→)")) {
                        muzikoHaptic(.light)
                        player.next(userInitiated: true)
                    }

                    if opt >= 4 {
                        let speedActive = !isLive && abs(player.playbackRate - 1.0) > 0.05
                        let speedText = isLive
                            ? "1.0x"
                            : ((player.playbackRate.truncatingRemainder(dividingBy: 1) == 0)
                                ? String(format: "%.1fx", player.playbackRate)
                                : String(format: "%gx", player.playbackRate))
                        Button {
                            guard !isLive else { return }
                            let r = player.cyclePlaybackRate()
                            state.showToast(String(format: tr("倍速 %.2gx", "Speed %.2gx"), r))
                        } label: {
                            Text(speedText)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(speedActive ? pal.accent : pal.text2)
                                .frame(width: 40, height: 34)
                                .opacity(isLive ? 0.38 : 1.0)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.muzikoIcon)
                        .disabled(isLive)
                        .help(isLive ? tr("直播流不支持倍速", "Speed unavailable for live stream") : tr("播放倍速", "Playback speed"))
                        .transition(Self.optTransition)
                    }

                    if opt >= 5 {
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

                    if opt >= 1 {
                        let canLyric = track?.supportsLyrics ?? false
                        dockIconButton(
                            "muziko.lyrics",
                            active: canLyric && !player.lyrics.isEmpty,
                            disabled: !canLyric,
                            help: (!hasTrack || canLyric) ? tr("同步歌词", "Lyrics") : tr("播客与电台不支持歌词", "Lyrics unavailable for podcasts & radio")
                        ) {
                            guard canLyric else { return }
                            onOpenNowPlaying(2)
                        }
                        .transition(Self.optTransition)
                    }

                    if !isInlineAccessory {
                        dockIconButton("muziko.queue", help: tr("播放队列 (\(player.queue.count))", "Playback queue (\(player.queue.count))")) {
                            onOpenNowPlaying(1)
                        }
                    }

                    #if os(macOS)
                    if opt >= 6 {
                        HStack(spacing: 5) {
                            MuzikoIconBtn(player.volume <= 0.01 ? "speaker.slash" : "speaker.wave.2", pal: pal, size: 28, iconSize: 13, active: player.volume <= 0.01, tint: pal.text3) {
                                player.toggleMute()
                            }
                            .help(player.volume <= 0.01 ? tr("取消静音", "Unmute") : tr("静音", "Mute"))

                            Slider(value: $player.volume, in: 0...1)
                                .controlSize(.mini)
                                .frame(width: 68)
                        }
                        .padding(.leading, 4)
                        .transition(Self.optTransition)
                    }
                    #endif
                }
                .animation(.snappy(duration: 0.2), value: opt)
            }
            .frame(height: 44)
        }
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

// MARK: - Web-Style Track Row (matches Web .row inside .list.grid-2: ♡ + ▶/bars ⋯)

private struct WebStyleTrackRow: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager

    let pal: WebPalette
    let track: TrackItem
    let badgeText: String
    let onPlay: () -> Void
    var onRemoveFromPlaylist: (() -> Void)? = nil
    let onAddToPlaylist: () -> Void
    let onShowTrackInfo: () -> Void
    var isCompact: Bool = false

    @State private var isHovered: Bool = false

    private var isActive: Bool { player.currentTrack?.key == track.key }
    private var resumeSeconds: TimeInterval {
        state.progressMap[track.key] ?? 0
    }

    var body: some View {
        let actionSide: CGFloat = isCompact ? 30 : 34
        HStack(spacing: isCompact ? 10 : 12) {
            Button {
                muzikoHaptic(.light)
                if isActive { player.togglePlayPause() } else { state.playInsertNext(track) }
            } label: {
                ZStack {
                    if !track.pic.isEmpty, let url = URL(string: track.pic) {
                        CoverImage(url: url) { phase in
                            if case .success(let img) = phase {
                                img.resizable().scaledToFill()
                            } else {
                                artNumberFallback
                            }
                        }
                    } else {
                        artNumberFallback
                    }

                    if isActive || isHovered {
                        let icon = isHovered
                            ? (isActive && player.isPlayingOrLoading ? "pause.fill" : "play.fill")
                            : (player.isPlayingOrLoading ? "waveform" : "pause.fill")
                        Color.black.opacity(0.42)
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(isActive ? pal.accent : pal.line, lineWidth: isActive ? 1.25 : 0.75)
                )
            }
            .buttonStyle(.muzikoIcon)
            .help(isActive && player.isPlayingOrLoading ? tr("暂停", "Pause") : (isActive ? tr("播放", "Play") : tr("插播播放", "Play Next Now")))

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isActive ? pal.accent : pal.text)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(track.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(pal.text2)
                        .lineLimit(1)
                    if resumeSeconds > 5 {
                        Text(tr("· 续播 \(AppState.formatTime(resumeSeconds))", "· Resume \(AppState.formatTime(resumeSeconds))"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(pal.accent)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !track.vipTag.isEmpty {
                let playable = state.isVIPPlayable(for: track)
                Text(track.vipTag)
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        (playable ? Color.orange : pal.text3).opacity(playable ? 0.16 : 0.12),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .foregroundStyle(playable ? Color.orange : pal.text3)
                    .help(playable ? tr("会员已解锁，可播放", "Unlocked & playable") : tr("需对应平台会员或数字专辑，当前可能无法播放", "Requires membership/album"))
            }

            if !badgeText.isEmpty {
                Text(badgeText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(pal.text2)
                    .padding(.horizontal, isCompact ? 6 : 8)
                    .padding(.vertical, 3)
                    .background(pal.cardHover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: isCompact ? 2 : 4) {
                MuzikoIconBtn("plus", pal: pal, size: actionSide, iconSize: 13.5, weight: .semibold, tint: pal.text3, action: enqueueNext)
                    .help(tr("下一首播放", "Play next"))

                if let onRemoveFromPlaylist {
                    MuzikoIconBtn("xmark", pal: pal, size: actionSide, iconSize: 12, weight: .semibold, tint: pal.text3, action: onRemoveFromPlaylist)
                        .help(tr("移出歌单", "Remove from playlist"))
                }
            }
        }
        .padding(.horizontal, isCompact ? 8 : 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isActive ? pal.accentSoft : (isHovered ? pal.cardHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isActive {
                if player.isPlayingOrLoading {
                    state.openNowPlaying()
                } else {
                    player.togglePlayPause()
                }
            } else {
                onPlay()
            }
        }
        .onHover { hovering in isHovered = hovering }
        .contextMenu {
            TrackContextMenu(
                track: track,
                onPlay: onPlay,
                onPlayNext: enqueueNext,
                onShowAddToPlaylist: onAddToPlaylist,
                onShowTrackInfo: onShowTrackInfo,
                destructiveTitle: onRemoveFromPlaylist != nil ? tr("移出歌单", "Remove It") : nil,
                onDestructive: onRemoveFromPlaylist
            )
        }
    }

    private func enqueueNext() {
        muzikoHaptic(.light)
        switch player.enqueueNext(track) {
        case .queuedEmpty: state.showToast(tr("已加入队列：\(track.title)", "Queued: \(track.title)"))
        case .queuedNext: state.showToast(tr("下一首播放：\(track.title)", "Playing next: \(track.title)"))
        case .alreadyPlaying: state.showToast(tr("当前正在播放：\(track.title)", "Already playing: \(track.title)"))
        }
    }

    private var artNumberFallback: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(track.placeholderSymbol, size: 17, weight: .medium)
                .foregroundStyle(pal.text3)
        }
    }
}

/// 对标 Web 端 historyStore 的搜索输入框：空内容聚焦或点击时下拉展示最近 8 条搜索历史与清空入口，输入即自动收起。
private struct ShellSearchFieldView: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    let placeholder: String
    @Binding var text: String
    let history: [String]
    let pal: WebPalette
    var focusSeq: Int = 0
    var maxPopoverHeight: CGFloat = 480
    var preferredColorScheme: ColorScheme? = nil
    let onSubmit: () -> Void
    let onClear: () -> Void
    let onSelectHistory: ((String) -> Void)?
    let onClearHistory: (() -> Void)?

    @FocusState private var isFocused: Bool
    @State private var showHistory: Bool = false
    @State private var hoveredKey: String? = nil

    private var canShowHistory: Bool {
        !history.isEmpty && text.isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(pal.text3)
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(pal.text)
                    .focused($isFocused)
                    .background(alignment: .leading) { if text.isEmpty { Text(placeholder).foregroundStyle(pal.text3).lineLimit(1).allowsHitTesting(false) } }
                    #if os(iOS)
                    .submitLabel(.search)
                    #endif
                    .onSubmit {
                        showHistory = false
                        isFocused = false
                        onSubmit()
                    }
            }
            .padding(.leading, 16)
            .padding(.trailing, text.isEmpty ? 16 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                isFocused = true
                if canShowHistory {
                    showHistory = true
                }
            })
            if !text.isEmpty {
                Button {
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(pal.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.muzikoPlain)
                .padding(.trailing, 16)
            }
        }
        .frame(height: 52)
        .background(pal.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(pal.line, lineWidth: 1))
        .shadow(color: pal.shadowColor, radius: 8, y: 2)

        .onValueChange(of: focusSeq) { _ in
            isFocused = true
            if canShowHistory { showHistory = true }
        }
        .onValueChange(of: text) { newValue in
            if !newValue.isEmpty {
                showHistory = false
            }
        }
        .popover(isPresented: $showHistory, attachmentAnchor: .rect(.bounds), arrowEdge: muzikoPopoverArrowEdge) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(history, id: \.self) { kw in
                        Button {
                            text = kw
                            showHistory = false
                            isFocused = false
                            onSelectHistory?(kw)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 12))
                                    .foregroundStyle(pal.text3)
                                Text(kw)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(pal.text)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hoveredKey == kw ? pal.cardHover : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in hoveredKey = hovering ? kw : (hoveredKey == kw ? nil : hoveredKey) }
                    }
                    Divider().padding(.vertical, 3)
                    Button {
                        showHistory = false
                        onClearHistory?()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(pal.text3)
                            Text(tr("清空历史", "Clear history"))
                                .font(.system(size: 13))
                                .foregroundStyle(pal.text3)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(hoveredKey == "__clear__" ? pal.cardHover : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in hoveredKey = hovering ? "__clear__" : (hoveredKey == "__clear__" ? nil : hoveredKey) }
                }
                .padding(6)
            }
            #if os(iOS)
            .frame(
                width: horizontalSizeClass == .regular ? 300 : 240,
                height: min(CGFloat(history.count) * 34 + 48, min(horizontalSizeClass == .regular ? 320 : 240, maxPopoverHeight))
            )
            #else
            .frame(minWidth: 220, maxWidth: 340)
            .frame(height: min(CGFloat(history.count) * 34 + 48, max(200, maxPopoverHeight)))
            #endif
            .background(pal.card)
            .preferredColorScheme(preferredColorScheme)
            .muzikoCompactPopover(background: pal.card)
        }
    }
}

/// 对标 Web 端 .list-surface：无缓存骨架屏 + 有缓存柔化
private struct ShellListSurfaceContainer<Content: View>: View {
    let pal: WebPalette
    let tabKey: String
    let isLoading: Bool
    let hasContent: Bool
    let colCount: Int
    @ViewBuilder let content: () -> Content

    @State private var showDim: Bool = false
    @State private var pulse: Bool = false

    var body: some View {
        let showSkeleton = isLoading && !hasContent
        VStack(alignment: .leading, spacing: 8) {
            if showSkeleton {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: max(1, colCount))
                LazyVGrid(columns: cols, spacing: 4) {
                    ForEach(0..<6, id: \.self) { _ in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 13).fill(pal.cardHover).frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 8) {
                                RoundedRectangle(cornerRadius: 6).fill(pal.cardHover).frame(maxWidth: 180, minHeight: 12, maxHeight: 12)
                                RoundedRectangle(cornerRadius: 5).fill(pal.cardHover).opacity(0.7).frame(maxWidth: 108, minHeight: 10, maxHeight: 10)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                }
                .opacity(pulse ? 0.5 : 0.92)
            } else {
                content()
                    .opacity(showDim && hasContent ? 0.48 : 1.0)
                    .allowsHitTesting(!(showDim && hasContent))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(pal.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(pal.line, lineWidth: 1))
        .shadow(color: pal.shadowColor, radius: 14, y: 4)
        .task(id: "\(tabKey)|\(isLoading)") {
            guard isLoading else {
                showDim = false
                pulse = false
                return
            }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !Task.isCancelled && isLoading { withAnimation(.easeOut(duration: 0.15)) { showDim = true } }
        }
    }
}

#if os(macOS)
private struct MacOSTitlebarDragZoomView: NSViewRepresentable {
    final class HitView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil); return }
            window?.performDrag(with: event)
        }
    }
    func makeNSView(context: Context) -> HitView { HitView() }
    func updateNSView(_ nsView: HitView, context: Context) {}
}

private func enclosingScrollView(from view: NSView) -> NSScrollView? {
    var cur = view.superview
    while let v = cur {
        if let sv = v as? NSScrollView { return sv }
        cur = v.superview
    }
    return nil
}

private struct MacOSVScrollObserver: NSViewRepresentable {
    @Binding var isScrolled: Bool

    final class Coordinator: NSObject {
        weak var sv: NSScrollView?
        var onSync: ((Bool) -> Void)?
        private var lastScrolled: Bool?

        func attach(_ scrollView: NSScrollView) {
            guard sv !== scrollView else { return }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
            if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
            NotificationCenter.default.removeObserver(self)
            sv = scrollView
            lastScrolled = nil
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(onScrollChange), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            sync()
        }

        @objc private func onScrollChange() { sync() }
        func sync() {
            guard let sv else { return }
            let originY = sv.contentView.bounds.origin.y
            let scrolled: Bool
            if sv.contentView.isFlipped {
                scrolled = (originY + sv.contentInsets.top) > 4
            } else if let doc = sv.documentView {
                scrolled = (max(0, doc.frame.height - sv.contentView.bounds.height) - originY) > 4
            } else {
                scrolled = false
            }
            guard scrolled != lastScrolled else { return }
            lastScrolled = scrolled
            DispatchQueue.main.async { self.onSync?(scrolled) }
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onSync = { next in
            if isScrolled != next {
                withAnimation(.easeOut(duration: 0.18)) { isScrolled = next }
            }
        }
        guard context.coordinator.sv == nil else { return }
        DispatchQueue.main.async {
            if let sv = enclosingScrollView(from: view) { context.coordinator.attach(sv) }
        }
    }
}

#endif

private struct ShellHScrollChips<Content: View>: View {
    let pal: WebPalette
    var scrollTarget: String? = nil
    @ViewBuilder let content: () -> Content
    #if os(macOS)
    @State private var scrollViewRef: NSScrollView? = nil
    @State private var canLeft: Bool = false
    @State private var canRight: Bool = false
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            #if os(macOS)
            ZStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) { content() }
                        .padding(.vertical, 2)
                        .background(MacOSHWheelBridge(scrollViewRef: $scrollViewRef, canLeft: $canLeft, canRight: $canRight))
                }
                .scrollIndicators(.never)
                if canLeft || canRight {
                    HStack {
                        if canLeft { arrowBtn("chevron.left", delta: -220) }
                        Spacer()
                        if canRight { arrowBtn("chevron.right", delta: 220) }
                    }
                    .animation(.easeOut(duration: 0.15), value: canLeft)
                    .animation(.easeOut(duration: 0.15), value: canRight)
                }
            }
            .frame(minHeight: 42)
            .onAppear { if let id = scrollTarget { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } } }
            .onValueChange(of: scrollTarget) { id in if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } } }
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { content() }
                    .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            .frame(minHeight: 42)
            .onAppear { if let id = scrollTarget { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } } }
            .onValueChange(of: scrollTarget) { id in if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } } }
            #endif
        }
    }

    #if os(macOS)
    private func arrowBtn(_ sym: String, delta: CGFloat) -> some View {
        MuzikoIconBtn(sym, pal: pal, size: 32, iconSize: 12, weight: .semibold, bg: pal.card, stroke: pal.lineStrong) {
            guard let sv = scrollViewRef, let doc = sv.documentView else { return }
            let maxX = max(0, doc.frame.width - sv.contentView.bounds.width)
            let nextX = min(maxX, max(0, sv.contentView.bounds.origin.x + delta))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                sv.contentView.animator().setBoundsOrigin(NSPoint(x: nextX, y: sv.contentView.bounds.origin.y))
            }
            sv.reflectScrolledClipView(sv.contentView)
        }
        .shadow(color: pal.shadowColor, radius: 4, y: 1)
    }
    #endif
}

#if os(macOS)

private struct MacOSHWheelBridge: NSViewRepresentable {
    @Binding var scrollViewRef: NSScrollView?
    @Binding var canLeft: Bool
    @Binding var canRight: Bool

    final class Coordinator: NSObject {
        weak var sv: NSScrollView?
        var monitor: Any?
        var onSync: ((Bool, Bool) -> Void)?
        private var lastCanLeft: Bool?
        private var lastCanRight: Bool?

        private func hideScrollers(_ scrollView: NSScrollView) {
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay
            scrollView.horizontalScroller?.isHidden = true
            scrollView.horizontalScroller?.alphaValue = 0
        }

        func attach(_ scrollView: NSScrollView) {
            hideScrollers(scrollView)
            guard sv !== scrollView else { sync(); return }
            detach()
            sv = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            scrollView.documentView?.postsFrameChangedNotifications = true
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(onScrollChange), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            nc.addObserver(self, selector: #selector(onScrollChange), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            if let doc = scrollView.documentView { nc.addObserver(self, selector: #selector(onScrollChange), name: NSView.frameDidChangeNotification, object: doc) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let sv = self.sv, let win = sv.window, event.window === win, let doc = sv.documentView else { return event }
                let maxX = doc.frame.width - sv.contentView.bounds.width
                guard maxX > 2, sv.bounds.contains(sv.convert(event.locationInWindow, from: nil)) else { return event }
                let dy = event.scrollingDeltaY
                guard abs(dy) > abs(event.scrollingDeltaX), abs(dy) > 0.1 else { return event }
                let nextX = min(maxX, max(0, sv.contentView.bounds.origin.x + (event.hasPreciseScrollingDeltas ? -dy : -dy * 12)))
                sv.contentView.scroll(to: NSPoint(x: nextX, y: sv.contentView.bounds.origin.y))
                sv.reflectScrolledClipView(sv.contentView)
                self.sync()
                return nil
            }
            sync()
        }

        @objc private func onScrollChange() { sync() }
        func sync() {
            guard let sv, let doc = sv.documentView else { return }
            if sv.hasHorizontalScroller || !(sv.horizontalScroller?.isHidden ?? true) { hideScrollers(sv) }
            let maxX = doc.frame.width - sv.contentView.bounds.width
            let x = sv.contentView.bounds.origin.x
            let l = maxX > 2 && x > 2, r = maxX > 2 && x < maxX - 2
            guard l != lastCanLeft || r != lastCanRight else { return }
            lastCanLeft = l; lastCanRight = r
            DispatchQueue.main.async { self.onSync?(l, r) }
        }
        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            sv = nil
            lastCanLeft = nil
            lastCanRight = nil
        }
        deinit { detach() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onSync = { l, r in if canLeft != l { canLeft = l }; if canRight != r { canRight = r } }
        guard context.coordinator.sv == nil else { return }
        DispatchQueue.main.async {
            if let sv = enclosingScrollView(from: view) {
                if scrollViewRef !== sv { scrollViewRef = sv }
                context.coordinator.attach(sv)
            }
        }
    }
}
#endif

/// 统一风格的歌单操作对话框（新建 / 重命名 / 删除，与会员、设置、播放中对话框共用同一视觉规范）
private struct PlaylistDialogSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let mode: PlaylistDialogMode
    let onClose: () -> Void
    let onCreated: (PlaylistInfo) -> Void
    let onDeleted: () -> Void

    @State private var nameInput: String
    @State private var isSubmitting: Bool = false
    @FocusState private var isNameFocused: Bool

    init(
        mode: PlaylistDialogMode,
        onClose: @escaping () -> Void,
        onCreated: @escaping (PlaylistInfo) -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.mode = mode
        self.onClose = onClose
        self.onCreated = onCreated
        self.onDeleted = onDeleted
        switch mode {
        case .create: _nameInput = State(initialValue: "")
        case .rename(let pl): _nameInput = State(initialValue: pl.name)
        case .delete: _nameInput = State(initialValue: "")
        }
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    private var titleText: String {
        switch mode {
        case .create: return tr("新建歌单", "New Playlist")
        case .rename: return tr("重命名歌单", "Rename Playlist")
        case .delete: return tr("删除歌单", "Delete Playlist")
        }
    }

    private var hintText: String {
        switch mode {
        case .create, .rename: return ""
        case .delete(let pl): return tr("确定删除歌单「\(pl.name)」？此操作不可撤销。", "Delete playlist \"\(pl.name)\"? This cannot be undone.")
        }
    }

    private var confirmLabel: String {
        switch mode {
        case .create: return tr("创建", "Create")
        case .rename: return tr("保存", "Save")
        case .delete: return tr("删除", "Delete")
        }
    }

    private var isDeleteMode: Bool {
        if case .delete = mode { return true }
        return false
    }

    private var canSubmit: Bool {
        if isSubmitting { return false }
        let trimmed = nameInput
        switch mode {
        case .delete: return true
        case .rename(let pl): return !trimmed.isEmpty && trimmed != pl.name
        case .create: return !trimmed.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MuzikoModalHeader(title: titleText, pal: pal, onClose: onClose)

            if !hintText.isEmpty {
                Text(hintText)
                    .font(.system(size: 13))
                    .foregroundStyle(pal.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isDeleteMode {
                TextField(mode.id == "create" ? tr("歌单名称", "Playlist name") : tr("新歌单名称", "New playlist name"), text: $nameInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .simultaneousGesture(TapGesture().onEnded { isNameFocused = true })
                    .focused($isNameFocused)
                    .onSubmit { submit() }
            }

            HStack(spacing: 8) {
                Spacer()
                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md, action: onClose)
                MuzikoBtn(confirmLabel, pal: pal, variant: isDeleteMode ? .danger : .primary, size: .md) { submit() }
                    .disabled(!canSubmit)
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
        .muzikoSheetFrame(idealWidth: 420)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        #if os(iOS)
        .presentationDetents([.height(isDeleteMode ? 200 : 210)])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(!isDeleteMode)
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .task(id: mode.id) {
            guard !isDeleteMode else { return }
            isNameFocused = true
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled && !isNameFocused { isNameFocused = true }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        isSubmitting = true
        Task {
            switch mode {
            case .create:
                let name = nameInput
                if let created = await state.createPlaylist(name: name) {
                    onCreated(created)
                }
            case .rename(let pl):
                let next = nameInput
                await state.renamePlaylist(id: pl.id, name: next)
            case .delete(let pl):
                onDeleted()
                await state.deletePlaylist(pl)
            }
            isSubmitting = false
            onClose()
        }
    }
}

#if os(iOS)
@available(iOS 26.0, *)
private struct IOS26PlayerAccessoryHost: View {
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
            onOpenNowPlaying: onOpenNowPlaying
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

private struct DockGlassSurfaceModifier: ViewModifier {
    let pal: WebPalette
    let shape: RoundedRectangle
    var wide: Bool = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(pal.card.opacity(0.35)), in: shape)
                .shadow(color: pal.dockShadow, radius: wide ? 18 : 14, y: wide ? 8 : 6)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(pal.card.opacity(0.62), in: shape)
                .overlay(shape.stroke(pal.lineStrong, lineWidth: 0.75))
                .shadow(color: pal.dockShadow, radius: wide ? 18 : 14, y: wide ? 8 : 6)
        }
        #else
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(pal.card.opacity(0.35)), in: shape)
                .shadow(color: pal.dockShadow, radius: wide ? 22 : 18, y: wide ? 10 : 8)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(pal.card.opacity(0.72), in: shape)
                .overlay(shape.stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.dockShadow, radius: wide ? 22 : 18, y: wide ? 10 : 8)
        }
        #endif
    }
}

#if os(iOS)
private struct MainScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private let muzikoPopoverArrowEdge: Edge = .top
#else
private let muzikoPopoverArrowEdge: Edge = .bottom
#endif

private extension View {
    @ViewBuilder
    func muzikoCompactPopover(background: Color) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            self
                .presentationCompactAdaptation(.popover)
                .presentationBackground(background)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private extension View {
    @ViewBuilder
    func muzikoTabScrollMemory(selectedTab: MuzikoTab?, podcastInEpisodes: Bool, isHeaderScrolled: Binding<Bool>) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            modifier(TabScrollPersistence18Modifier(selectedTab: selectedTab, podcastInEpisodes: podcastInEpisodes, isHeaderScrolled: isHeaderScrolled))
        } else {
            self
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct TabScrollPersistence18Modifier: ViewModifier {
    let selectedTab: MuzikoTab?
    let podcastInEpisodes: Bool
    @Binding var isHeaderScrolled: Bool
    @State private var tabScrollY: [MuzikoTab: CGFloat] = [:]
    @State private var podcastChannelsY: CGFloat = 0
    @State private var scrollPos = ScrollPosition(edge: .top)
    @State private var liveY: CGFloat = 0

    private func restoreScrollY(_ target: CGFloat) {
        liveY = target
        let scrolled = target > 4
        if isHeaderScrolled != scrolled { isHeaderScrolled = scrolled }
        if target > 0 {
            DispatchQueue.main.async { scrollPos.scrollTo(y: target) }
        } else {
            scrollPos.scrollTo(y: 0)
        }
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($scrollPos)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, newY in
                liveY = newY
                #if os(iOS)
                let scrolled = newY > 4
                if isHeaderScrolled != scrolled {
                    withAnimation(.easeOut(duration: 0.18)) { isHeaderScrolled = scrolled }
                }
                #endif
            }
            .onChange(of: selectedTab) { oldTab, newTab in
                if let oldTab { tabScrollY[oldTab] = liveY }
                restoreScrollY(newTab.flatMap { tabScrollY[$0] } ?? 0)
            }
            .onChange(of: podcastInEpisodes) { _, inEpisodes in
                if inEpisodes {
                    podcastChannelsY = liveY
                    restoreScrollY(0)
                } else {
                    restoreScrollY(podcastChannelsY)
                }
            }
    }
}
#endif

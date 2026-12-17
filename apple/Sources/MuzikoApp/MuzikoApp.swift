import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit

extension Notification.Name {
    static let muzikoShowAbout = Notification.Name("me.muziko.about")
    static let muzikoPickMusicFolder = Notification.Name("me.muziko.folder")
    static let muzikoRefreshCurrent = Notification.Name("me.muziko.refresh")
    static let muzikoPlayFallback = Notification.Name("me.muziko.play")
    static let muzikoFocusSearch = Notification.Name("me.muziko.focusSearch")
    static let muzikoSelectTab = Notification.Name("me.muziko.selectTab")
    static let muzikoShowTrackInfo = Notification.Name("me.muziko.trackInfo")
    static let muzikoToggleFavorite = Notification.Name("me.muziko.favorite")
    static let muzikoToggleLyrics = Notification.Name("me.muziko.lyrics")
    static let muzikoToggleQueue = Notification.Name("me.muziko.queue")
    static let muzikoDownloadCurrent = Notification.Name("me.muziko.downloadCurrent")
    static let muzikoDownloadAll = Notification.Name("me.muziko.downloadAll")
}

@MainActor
private final class MuzikoMacAppDelegate: NSObject, NSApplicationDelegate {
    var isPlayingProvider: (() -> Bool)?
    var onReopenMainWindow: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        Task { @MainActor in self.pruneMainMenu() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        pruneMainMenu()
    }

    func pruneMainMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let editDrop: Set<String> = [
            "showGuessPanel:", "orderFrontSubstitutionsPanel:",
            "uppercaseWord:", "startSpeaking:"
        ]
        for item in mainMenu.items {
            guard let sub = item.submenu else { continue }
            if sub !== NSApp.windowsMenu && sub.items.contains(where: { $0.action == #selector(NSWindow.performClose(_:)) }) {
                mainMenu.removeItem(item)
            } else if sub.items.contains(where: { $0.action == #selector(NSText.paste(_:)) }) {
                sub.items.filter { $0.submenu?.items.contains { $0.action.map { editDrop.contains(NSStringFromSelector($0)) } ?? false } == true }.forEach(sub.removeItem)
                Self.tidySeparators(in: sub)
            }
        }
        if let appMenu = mainMenu.items.first?.submenu {
            appMenu.items.filter {
                $0.submenu === NSApp.servicesMenu || $0.submenu?.title == "Services" || $0.title == "服务" || $0.title == "Services"
            }.forEach(appMenu.removeItem)
            NSApp.servicesMenu = nil
            Self.tidySeparators(in: appMenu)
        }
    }

    private static func tidySeparators(in menu: NSMenu) {
        var prevSep = true
        for item in menu.items {
            if item.isSeparatorItem && prevSep { menu.removeItem(item); continue }
            prevSep = item.isSeparatorItem
        }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard NSApp.activationPolicy() != .accessory, !(isPlayingProvider?() ?? false) else {
            if DeviceConfig.shared.showMenuBar && NSApp.activationPolicy() != .accessory {
                Task { @MainActor in NSApp.setActivationPolicy(.accessory) }
            }
            return false
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if !flag { onReopenMainWindow?() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
        UserStore.shared.flush()
        EmbeddedCoreManager.shared.close(timeout: 1.5)
    }
}

private struct MuzikoMainWindowHost: View {
    let state: AppState
    let appDelegate: MuzikoMacAppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let playerRef = state.player
        ContentView()
            .environmentObject(state)
            .environmentObject(playerRef)
            .environmentObject(playerRef.timeState)
            .frame(minWidth: 360, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
            .background(state.palette(for: colorScheme).bg.ignoresSafeArea())
            .onAppear { [weak playerRef] in
                appDelegate.isPlayingProvider = { [weak playerRef] in
                    playerRef?.isPlayingOrLoading ?? false
                }
                appDelegate.onReopenMainWindow = {
                    activateMainWindow(openWindow)
                }
                appDelegate.onWillTerminate = { [weak playerRef] in
                    playerRef?.flushBeforeTerminate()
                }
                DispatchQueue.main.async {
                    appDelegate.pruneMainMenu()
                    if let w = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && $0.sheetParent == nil }), w.frameAutosaveName.isEmpty {
                        w.contentMinSize = NSSize(width: 360, height: 480)
                        _ = w.setFrameUsingName("MuzikoMainWindow")
                        let vis = (w.screen ?? NSScreen.main)?.visibleFrame
                        var f = w.frame
                        let clampedW = min(max(360, f.width), vis?.width ?? 4096)
                        let clampedH = min(max(480, f.height), vis?.height ?? 2160)
                        if abs(clampedW - f.width) > 0.5 || abs(clampedH - f.height) > 0.5 {
                            f.size = NSSize(width: clampedW, height: clampedH)
                            if let vis {
                                f.origin.x = min(max(vis.minX, f.origin.x), max(vis.minX, vis.maxX - f.width))
                                f.origin.y = min(max(vis.minY, f.origin.y), max(vis.minY, vis.maxY - f.height))
                            }
                            w.setFrame(f, display: false)
                        }
                        w.setFrameAutosaveName("MuzikoMainWindow")
                    }
                }
            }
            .onOpenURL { url in
                if url.scheme?.lowercased() == "muziko" { activateMainWindow(openWindow) }
                state.handleIncomingAudioURLs([url])
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard !providers.isEmpty else { return false }
                Task { @MainActor in
                    var collected: [URL] = []
                    for provider in providers {
                        let url: URL? = await withCheckedContinuation { cont in
                            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                                cont.resume(returning: (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                            }
                        }
                        if let url { collected.append(url) }
                    }
                    state.handleIncomingAudioURLs(collected)
                }
                return true
            }
    }
}

private struct MuzikoMenuBarContent: View {
    @ObservedObject var player: PlaybackManager
    @Environment(\.openWindow) private var openWindow

    private static func truncateMenuTitle(_ text: String, maxUnits: Double = 10) -> String {
        var units = 0.0
        var out = ""
        for ch in text {
            let w = ch.isASCII ? 0.55 : 1.0
            if units + w > maxUnits { return out + "…" }
            units += w
            out.append(ch)
        }
        return out
    }

    var body: some View {
        if let track = player.currentTrack {
            let full = track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
            Text(Self.truncateMenuTitle(full))
        } else {
            Text(tr("未在播放", "Not Playing"))
        }
        Divider()
        Button(player.isPlayingOrLoading ? tr("暂停", "Pause") : tr("播放", "Play")) {
            if player.currentTrack != nil {
                player.togglePlayPause()
            } else {
                NotificationCenter.default.post(name: .muzikoPlayFallback, object: nil)
            }
        }
        Button(tr("上一首", "Previous")) {
            player.previous()
        }
        .disabled(player.queue.isEmpty)
        Button(tr("下一首", "Next")) {
            player.next(userInitiated: true)
        }
        .disabled(player.queue.isEmpty)
        Divider()
        Button(tr("打开窗口", "Open Window")) {
            activateMainWindow(openWindow)
        }
        Button(tr("退出众乐乐", "Quit Muziko")) { quitApp() }
    }
}

private struct MuzikoPlaybackCommands: Commands {
    @ObservedObject var player: PlaybackManager
    let canWriteLibrary: Bool

    private func seekBy(_ sign: Double) {
        guard let cur = player.currentTrack, !cur.isLive, player.timeState.duration > 0 else { return }
        player.seek(to: min(player.timeState.duration, max(0, player.timeState.currentTime + sign * (cur.kind == "podcast" ? 15 : 5))))
    }

    var body: some Commands {
        CommandMenu(tr("播放", "Playback")) {
            Button(player.isPlayingOrLoading ? tr("暂停", "Pause") : tr("播放", "Play")) {
                if player.currentTrack != nil {
                    player.togglePlayPause()
                } else {
                    NotificationCenter.default.post(name: .muzikoPlayFallback, object: nil)
                }
            }

            let canSeek = player.currentTrack.map { !$0.isLive } ?? false
            Button(tr("快退", "Seek Backward")) { seekBy(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!canSeek)

            Button(tr("快进", "Seek Forward")) { seekBy(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!canSeek)

            Button(tr("上一首", "Previous")) {
                player.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(player.queue.isEmpty)

            Button(tr("下一首", "Next")) {
                player.next(userInitiated: true)
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(player.queue.isEmpty)

            Divider()

            Button(tr("调高音量", "Volume Up")) {
                player.volume = min(1.0, player.volume + 0.05)
            }
            .keyboardShortcut(.upArrow, modifiers: .command)

            Button(tr("调低音量", "Volume Down")) {
                player.volume = max(0.0, player.volume - 0.05)
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Button(player.volume <= 0.01 ? tr("取消静音", "Unmute") : tr("开启静音", "Mute")) {
                player.toggleMute()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Divider()

            Button(tr("收藏曲目", "Toggle Favorite")) {
                NotificationCenter.default.post(name: .muzikoToggleFavorite, object: nil)
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(player.currentTrack == nil)

            Button(tr("曲目信息", "Track Info")) {
                NotificationCenter.default.post(name: .muzikoShowTrackInfo, object: nil)
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(player.currentTrack == nil)

            Button(tr("下载曲目", "Download Track")) {
                NotificationCenter.default.post(name: .muzikoDownloadCurrent, object: nil)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(!canWriteLibrary || !(player.currentTrack?.isDownloadable ?? false))

            Button(tr("下载全部", "Download All")) {
                NotificationCenter.default.post(name: .muzikoDownloadAll, object: nil)
            }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(!canWriteLibrary)
        }
    }
}

private struct MuzikoViewCommands: Commands {
    let activeTabs: [MuzikoTab]
    @Binding var showMenuBar: Bool

    var body: some Commands {
        CommandGroup(replacing: .toolbar) {
            Button(tr("刷新", "Refresh")) {
                NotificationCenter.default.post(name: .muzikoRefreshCurrent, object: nil)
            }
            .keyboardShortcut("r", modifiers: .command)

            Button(tr("歌词", "Lyrics")) {
                NotificationCenter.default.post(name: .muzikoToggleLyrics, object: nil)
            }
            .keyboardShortcut("l", modifiers: .command)

            Button(tr("队列", "Queue")) {
                NotificationCenter.default.post(name: .muzikoToggleQueue, object: nil)
            }
            .keyboardShortcut("u", modifiers: .command)

            Divider()

            ForEach(Array(activeTabs.enumerated()), id: \.element.id) { idx, tab in
                Button(tab.title) {
                    NotificationCenter.default.post(name: .muzikoSelectTab, object: tab)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
            }

            Divider()

            Toggle(tr("菜单栏图标", "Menu Bar Icon"), isOn: $showMenuBar)
        }
    }
}

@MainActor
private func quitApp() {
    NSApp.hide(nil)
    if NSApp.modalWindow != nil { NSApp.abortModal() }
    for w in NSApp.windows.reversed() where w.canBecomeMain || w.sheetParent != nil { w.close() }
    DispatchQueue.main.async { NSApp.terminate(nil) }
}

@MainActor
private func activateMainWindow(_ openWindow: OpenWindowAction) {
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    openWindow(id: "main")
    DispatchQueue.main.async {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.styleMask.contains(.titled) })?.makeKeyAndOrderFront(nil)
    }
}
#endif

@main
struct MuzikoApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MuzikoMacAppDelegate.self) private var appDelegate
    @State private var showMenuBar: Bool = DeviceConfig.shared.showMenuBar
    private var showMenuBarBinding: Binding<Bool> {
        Binding(get: { showMenuBar }, set: { showMenuBar = $0; DeviceConfig.shared.showMenuBar = $0 })
    }
    private static let menuBarIcon: NSImage = {
        let pt = 20, px = pt * 2
        let img = NSImage(size: NSSize(width: pt, height: pt))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return img }
        rep.size = NSSize(width: pt, height: pt)
        if let cg = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
            cg.translateBy(x: 0, y: CGFloat(pt)); cg.scaleBy(x: 1, y: -1)
            cg.setFillColor(CGColor(gray: 0, alpha: 1))
            cg.addPath(MuzikoBrandGlyph.path(in: CGRect(x: 0, y: 0, width: pt, height: pt)).cgPath)
            cg.fillPath()
        }
        img.addRepresentation(rep); img.isTemplate = true
        return img
    }()
    #endif
    @StateObject private var state = AppState()

    init() {
        #if os(macOS)
        UserDefaults.standard.register(defaults: [
            "AppleShowScrollBars": "WhenScrolling",
            "NSDisabledDictationMenuItem": true,
            "NSDisabledCharacterPaletteMenuItem": true,
        ])
        #endif
        URLCache.shared.memoryCapacity = 64 * 1024 * 1024
        URLCache.shared.diskCapacity = 128 * 1024 * 1024
        let dir = UserStore.shared.musicDir
        Task.detached(priority: .userInitiated) {
            EmbeddedCoreManager.shared.open(musicDir: dir)
        }
    }

    var body: some Scene {
        #if os(macOS)
        Window(tr("众乐乐", "Muziko"), id: "main") {
            MuzikoMainWindowHost(state: state, appDelegate: appDelegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(tr("关于众乐乐", "About Muziko")) {
                    NotificationCenter.default.post(name: .muzikoShowAbout, object: nil)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button(tr("偏好设置…", "Settings…")) {
                    NotificationCenter.default.post(name: .muzikoShowAbout, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
                Button(tr("曲库目录…", "Music Folder…")) {
                    NotificationCenter.default.post(name: .muzikoPickMusicFolder, object: nil)
                }
                .disabled(state.features.isRemote)
            }
            CommandGroup(replacing: .appTermination) {
                Button(tr("退出众乐乐", "Quit Muziko")) { quitApp() }
                    .keyboardShortcut("q", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {}
            CommandGroup(replacing: .importExport) {}
            CommandGroup(replacing: .printItem) {}
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .help) {}
            CommandGroup(replacing: .textEditing) {
                Button(tr("搜索", "Search")) {
                    NotificationCenter.default.post(name: .muzikoFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }
        .commands {
            MuzikoPlaybackCommands(player: state.player, canWriteLibrary: state.features.canWriteLibrary)
            MuzikoViewCommands(activeTabs: state.activeTabs, showMenuBar: showMenuBarBinding)
        }

        MenuBarExtra(isInserted: showMenuBarBinding) {
            MuzikoMenuBarContent(player: state.player)
        } label: {
            Image(nsImage: Self.menuBarIcon)
                .renderingMode(.template)
                .accessibilityLabel(tr("众乐乐", "Muziko"))
        }

        #else
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(state.player)
                .environmentObject(state.player.timeState)
                #if os(iOS)
                .onOpenURL { url in
                    Task { await state.handleIncomingAudioURL(url) }
                }
                #endif
        }
        #endif
    }
}



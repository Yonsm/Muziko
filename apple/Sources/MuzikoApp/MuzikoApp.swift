import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit

extension Notification.Name {
    static let muzikoShowAbout = Notification.Name("me.muziko.about")
    static let muzikoShowCore = Notification.Name("me.muziko.core")
    static let muzikoPickMusicFolder = Notification.Name("me.muziko.folder")
    static let muzikoRefreshCurrent = Notification.Name("me.muziko.refresh")
    static let muzikoPlayFallback = Notification.Name("me.muziko.play")
}

private final class MuzikoMacAppDelegate: NSObject, NSApplicationDelegate {
    var isPlayingProvider: (() -> Bool)?
    var onReopenMainWindow: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard isPlayingProvider?() ?? false else { return true }
        if DeviceConfig.shared.showMenuBar {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if !flag { onReopenMainWindow?() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
        UserStore.shared.flush()
        EmbeddedCoreManager.shared.close()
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
            .frame(minWidth: 420, minHeight: 560)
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
            }
            .onOpenURL { url in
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
        Button(tr("退出应用", "Quit Muziko")) {
            NSApp.terminate(nil)
        }
    }
}

private struct MuzikoPlaybackCommands: Commands {
    @ObservedObject var player: PlaybackManager

    var body: some Commands {
        CommandMenu(tr("播放", "Playback")) {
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

            Button(tr("调高音量", "Volume Up")) {
                player.volume = min(1.0, player.volume + 0.05)
            }
            .keyboardShortcut(.upArrow, modifiers: .command)

            Button(tr("调低音量", "Volume Down")) {
                player.volume = max(0.0, player.volume - 0.05)
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Divider()

            Button(tr("刷新内容", "Refresh")) {
                NotificationCenter.default.post(name: .muzikoRefreshCurrent, object: nil)
            }
            .keyboardShortcut("r", modifiers: .command)
        }
    }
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
        let img = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { rect in
            NSColor.black.setFill()
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.addPath(MuzikoBrandGlyph.path(in: rect).cgPath); ctx.fillPath()
            }
            return true
        }
        img.isTemplate = true
        return img
    }()
    #endif
    @StateObject private var state = AppState()

    init() {
        #if os(macOS)
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])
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
                Button(tr("核心服务…", "Core Service…")) {
                    NotificationCenter.default.post(name: .muzikoShowCore, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
                Button(tr("曲库目录…", "Music Folder…")) {
                    NotificationCenter.default.post(name: .muzikoPickMusicFolder, object: nil)
                }
                .disabled(state.features.isRemote)
            }
            CommandGroup(after: .toolbar) {
                Toggle(tr("菜单栏图标", "Menu Bar Icon"), isOn: showMenuBarBinding)
            }
            MuzikoPlaybackCommands(player: state.player)
        }

        MenuBarExtra(isInserted: showMenuBarBinding) {
            MuzikoMenuBarContent(player: state.player)
        } label: {
            Image(nsImage: Self.menuBarIcon)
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



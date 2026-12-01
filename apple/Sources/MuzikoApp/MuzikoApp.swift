import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit

extension Notification.Name {
    static let muzikoShowAbout = Notification.Name("org.muziko.showAbout")
    static let muzikoRefreshCurrent = Notification.Name("org.muziko.refreshCurrent")
    static let muzikoPlayFallback = Notification.Name("org.muziko.playFallback")
}

private final class MuzikoMacAppDelegate: NSObject, NSApplicationDelegate {
    var isPlayingProvider: (() -> Bool)?
    var onReopenMainWindow: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(isPlayingProvider?() ?? false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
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

    var body: some View {
        let playerRef = state.player
        ContentView()
            .environmentObject(state)
            .environmentObject(playerRef)
            .environmentObject(playerRef.timeState)
            .frame(minWidth: 420, minHeight: 560)
            .onAppear { [weak playerRef] in
                appDelegate.isPlayingProvider = { [weak playerRef] in
                    playerRef?.isPlayingOrLoading ?? false
                }
                appDelegate.onReopenMainWindow = {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                appDelegate.onWillTerminate = { [weak playerRef] in
                    playerRef?.flushBeforeTerminate()
                }
            }
    }
}
#endif

@main
struct MuzikoApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MuzikoMacAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var state = AppState()

    init() {
        #if os(macOS)
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        #endif
        URLCache.shared.memoryCapacity = 64 * 1024 * 1024
        URLCache.shared.diskCapacity = 256 * 1024 * 1024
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
                Button(tr("设置与远程服务…", "Settings & Remote Core…")) {
                    NotificationCenter.default.post(name: .muzikoShowAbout, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu(tr("播放", "Playback")) {
                Button(state.player.isPlaying ? tr("暂停", "Pause") : tr("播放", "Play")) {
                    if state.player.currentTrack != nil {
                        state.player.togglePlayPause()
                    } else {
                        NotificationCenter.default.post(name: .muzikoPlayFallback, object: nil)
                    }
                }

                Button(tr("上一首", "Previous")) {
                    state.player.previous()
                }

                Button(tr("下一首", "Next")) {
                    state.player.next(userInitiated: true)
                }

                Divider()

                Button(tr("调高音量", "Volume Up")) {
                    state.player.volume = min(1.0, state.player.volume + 0.05)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button(tr("调低音量", "Volume Down")) {
                    state.player.volume = max(0.0, state.player.volume - 0.05)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)

                Divider()

                Button(tr("刷新当前内容", "Refresh")) {
                    NotificationCenter.default.post(name: .muzikoRefreshCurrent, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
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



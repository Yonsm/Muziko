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
    let store: AppState
    let appDelegate: MuzikoMacAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let playerRef = store.player
        ContentView()
            .environmentObject(store)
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
    @StateObject private var store = AppState()

    init() {
        #if os(macOS)
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        #endif
        URLCache.shared.memoryCapacity = 64 * 1024 * 1024
        URLCache.shared.diskCapacity = 256 * 1024 * 1024
    }

    var body: some Scene {
        #if os(macOS)
        Window(tr("众乐乐", "Muziko"), id: "main") {
            MuzikoMainWindowHost(store: store, appDelegate: appDelegate)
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
                Button(store.player.isPlaying ? tr("暂停", "Pause") : tr("播放", "Play")) {
                    if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
                        tv.insertText(" ", replacementRange: tv.selectedRange())
                    } else if store.player.currentTrack != nil {
                        store.player.togglePlayPause()
                    } else {
                        NotificationCenter.default.post(name: .muzikoPlayFallback, object: nil)
                    }
                }
                .keyboardShortcut(.space, modifiers: [])

                Button(tr("上一首", "Previous")) {
                    store.player.previous()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Button(tr("下一首", "Next")) {
                    store.player.next(userInitiated: true)
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Divider()

                Button(tr("调高音量", "Volume Up")) {
                    store.player.volume = min(1.0, store.player.volume + 0.05)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button(tr("调低音量", "Volume Down")) {
                    store.player.volume = max(0.0, store.player.volume - 0.05)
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
                .environmentObject(store)
                .environmentObject(store.player)
                .environmentObject(store.player.timeState)
                #if os(iOS)
                .onOpenURL { url in
                    Task { await store.handleIncomingAudioURL(url) }
                }
                #endif
        }
        #endif
    }
}



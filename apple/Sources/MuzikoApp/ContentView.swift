import SwiftUI
import MuzikoCore


public enum MuzikoTab: String, Identifiable, Hashable, CaseIterable {
    case online
    case library
    case podcast
    case radio
    case mine

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .library: return tr("曲库", "Library")
        case .online: return tr("发现", "Discover")
        case .podcast: return tr("播客", "Podcast")
        case .radio: return tr("电台", "Radio")
        case .mine: return tr("我的", "Mine")
        }
    }

    public var sfSymbol: String {
        switch self {
        case .library: return "music.note"
        case .online: return "globe"
        case .podcast: return "mic"
        case .radio: return "dot.radiowaves.left.and.right"
        case .mine: return "heart"
        }
    }
}

extension AppState {
    static func activeTabs(for features: ServerFeatures) -> [MuzikoTab] {
        var out: [MuzikoTab] = []
        for src in features.sources {
            switch src {
            case "library":
                if !out.contains(.library) { out.append(.library) }
            case "online":
                if features.online && !features.onlineSources.isEmpty && !out.contains(.online) { out.append(.online) }
            case "radio":
                if features.radio && !out.contains(.radio) { out.append(.radio) }
            case "podcast":
                if features.podcast && !out.contains(.podcast) { out.append(.podcast) }
            default: break
            }
        }
        out.append(.mine)
        return out
    }

    var activeTabs: [MuzikoTab] { Self.activeTabs(for: features) }

    static func initialTab(for rawTab: String = UserStore.shared.tab) -> MuzikoTab {
        let saved = MuzikoTab(rawValue: rawTab) ?? .library
        guard let cached = DeviceConfig.shared.cachedFeatures else { return saved }
        let tabs = activeTabs(for: cached)
        return tabs.contains(saved) ? saved : (tabs.first ?? .mine)
    }
}

/// Apple 原生自适应主界面（macOS / iPadOS / iOS 统一原生主界面壳 MainShellView，宽屏单条合一 Dock，窄屏上下双条 Dock）。
public struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: MuzikoTab
    @State private var fallbackTab: MuzikoTab? = nil
    @State private var showNowPlaying: Bool = false
    @State private var nowPlayingInitialPanel: Int = 0

    private var pal: WebPalette { state.palette(for: colorScheme) }

    public init() {
        _selectedTab = State(initialValue: AppState.initialTab())
    }

    private var activeTabs: [MuzikoTab] { state.activeTabs }

    public var body: some View {
        MainShellView(
            activeTabs: activeTabs,
            selectedTab: $selectedTab,
            showNowPlaying: $showNowPlaying,
            nowPlayingInitialPanel: $nowPlayingInitialPanel
        )
        .overlay(alignment: .top) {
            MuzikoDownloadOverlay(pal: pal, topPadding: 8)
        }
        .onValueChange(of: toastSignature) { _ in syncToast() }
        .onAppear { syncToast() }
        .onDisappear {
            #if os(macOS)
            MacToastHost.shared.hide()
            #elseif os(iOS)
            IOSToastHost.shared.hide()
            #endif
        }
        .tint(pal.accent)
        .alert(tr("确认下载", "Confirm Download"), isPresented: $state.showBatchDownloadConfirm) {
            Button(tr("继续下载", "Download")) {
                let pending = state.pendingBatchDownloadTracks
                let dir = state.pendingBatchDownloadDir
                state.pendingBatchDownloadTracks = []
                state.pendingBatchDownloadDir = ""
                state.pendingBatchDownloadSkipped = 0
                state.enqueueDownloads(pending, dir: dir, confirmed: true)
            }
            Button(tr("取消", "Cancel"), role: .cancel) {
                state.pendingBatchDownloadTracks = []
                state.pendingBatchDownloadDir = ""
                state.pendingBatchDownloadSkipped = 0
            }
        } message: {
            if state.pendingBatchDownloadSkipped > 0 {
                Text(tr("将下载 \(state.pendingBatchDownloadTracks.count) 首到曲库（已跳过 \(state.pendingBatchDownloadSkipped) 首已存在），继续？", "Download \(state.pendingBatchDownloadTracks.count) tracks (\(state.pendingBatchDownloadSkipped) already exist)?"))
            } else {
                Text(tr("将下载 \(state.pendingBatchDownloadTracks.count) 首到曲库，继续？", "Download \(state.pendingBatchDownloadTracks.count) tracks to library?"))
            }
        }
        .task {
            await state.bootstrapIfNeeded()
            if !activeTabs.contains(selectedTab), let first = activeTabs.first {
                fallbackTab = first
                selectedTab = first
            }
        }
        .onValueChange(of: state.openNowPlayingTick) { _ in
            nowPlayingInitialPanel = 0
            showNowPlaying = true
        }
        .onValueChange(of: state.openNowPlayingQueueTick) { _ in
            nowPlayingInitialPanel = 1
            showNowPlaying = true
        }
        .onValueChange(of: state.focusTabTick) { _ in
            if let t = MuzikoTab(rawValue: state.focusTab), activeTabs.contains(t) {
                showNowPlaying = false
                selectedTab = t
            }
        }
        .onValueChange(of: activeTabs) { tabs in
            if !tabs.contains(selectedTab), let first = tabs.first {
                fallbackTab = first
                selectedTab = first
            }
        }
        .onValueChange(of: selectedTab) { newTab in
            let isFallback = (fallbackTab == newTab)
            fallbackTab = nil
            if !isFallback { state.setLastTab(newTab.rawValue) }
            Task { await state.ensureTabLoaded(newTab.rawValue) }
        }
    }

    private var toastSignature: String {
        "\(state.toastMessage ?? "")|\(state.toastIsError)|\(state.toastPersist)|\(state.libraryPushing)|\(state.activeTheme.rawValue)|\(colorScheme == .dark)"
    }

    private func syncToast() {
        #if os(macOS)
        MacToastHost.shared.update(
            message: state.toastMessage,
            isError: state.toastIsError,
            persist: state.toastPersist,
            pushing: state.libraryPushing,
            pal: pal,
            theme: state.activeTheme,
            onDismiss: { if !state.libraryPushing { state.toastMessage = nil } }
        )
        #elseif os(iOS)
        IOSToastHost.shared.update(
            message: state.toastMessage,
            isError: state.toastIsError,
            persist: state.toastPersist,
            pushing: state.libraryPushing,
            pal: pal,
            theme: state.activeTheme,
            onDismiss: { if !state.libraryPushing { state.toastMessage = nil } }
        )
        #endif
    }
}

extension View {
    /// 兼容 macOS 14+ 与 iOS 16 的值变更监听，消除 macOS 14 onChange 弃用警告。
    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, iOS 17.0, *) {
            self.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

struct MuzikoDownloadOverlay: View {
    @EnvironmentObject private var state: AppState
    let pal: WebPalette
    var topPadding: CGFloat = 8

    var body: some View {
        let show = state.toastMessage == nil && state.isDownloading
        ZStack(alignment: .top) {
            if show {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini).tint(pal.accent).fixedSize()
                    Text(state.downloadStatusText)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(pal.text)
                        .lineLimit(1)
                        .frame(minWidth: MuzikoL10n.isZh ? 82 : 114, alignment: .leading)
                    MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .danger, size: .sm) {
                        state.cancelDownloads()
                    }
                    .fixedSize()
                }
                .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 5)
                .background(pal.card)
                .overlay(alignment: .bottomLeading) {
                    Rectangle()
                        .fill(pal.accent)
                        .frame(height: 2.5)
                        .scaleEffect(x: max(0.06, min(1, state.downloadProgress)), y: 1, anchor: .leading)
                        .animation(.easeOut(duration: 0.22), value: state.downloadProgress)
                        .allowsHitTesting(false)
                }
                .clipShape(Capsule())
                .overlay(Capsule().stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor, radius: 12, y: 4)
                #if os(macOS)
                .help(state.downloadHoverTitle)
                #endif
                .padding(.top, topPadding)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: show)
        .animation(.easeInOut(duration: 0.2), value: topPadding)
    }
}

struct MuzikoSweepBar: View {
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var move = false
    var body: some View {
        GeometryReader { geo in
            if reduceMotion {
                LinearGradient(colors: [.clear, accent.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width, height: 2)
            } else {
                let w = max(60, geo.size.width * 0.38)
                LinearGradient(colors: [.clear, accent, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: w, height: 2)
                    .offset(x: move ? geo.size.width : -w)
                    .onAppear {
                        move = false
                        withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) { move = true }
                    }
            }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

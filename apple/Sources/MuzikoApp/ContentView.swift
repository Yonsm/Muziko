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
    var activeTabs: [MuzikoTab] {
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
}

/// Apple 原生自适应主界面（macOS / iPadOS / iOS 统一原生主界面壳 MainShellView，宽屏单条合一 Dock，窄屏上下双条 Dock）。
public struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var selectedTab: MuzikoTab
    @State private var showNowPlaying: Bool = false
    @State private var nowPlayingInitialPanel: Int = 0

    private var pal: WebPalette { state.palette(for: colorScheme) }

    public init() {
        let savedRaw = UserStore.shared.tab
        _selectedTab = State(initialValue: MuzikoTab(rawValue: savedRaw) ?? .library)
    }

    private var activeTabs: [MuzikoTab] { state.activeTabs }

    public var body: some View {
        ZStack {
            MainShellView(
                activeTabs: activeTabs,
                selectedTab: $selectedTab,
                showNowPlaying: $showNowPlaying,
                nowPlayingInitialPanel: $nowPlayingInitialPanel
            )
            #if os(macOS)
            if showNowPlaying {
                NowPlayingSheetView(
                    initialPanel: nowPlayingInitialPanel,
                    onClose: { showNowPlaying = false },
                    onPanelChange: { nowPlayingInitialPanel = $0 }
                )
                .environmentObject(player.timeState)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .zIndex(5)
            }
            #endif
        }
        .animation(.easeOut(duration: 0.18), value: showNowPlaying)
        .overlay(alignment: .top) {
            MuzikoDownloadOverlay(pal: pal, topPadding: showNowPlaying ? 54 : 8)
        }
        .overlay(alignment: .top) {
            MuzikoToastOverlay(pal: pal)
        }
        .tint(pal.accent)
        .onValueChange(of: state.features.sources) { _ in
            if !activeTabs.contains(selectedTab) {
                selectedTab = activeTabs.first ?? .mine
            }
        }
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
        #if os(iOS)
        .sheet(isPresented: Binding(get: { showNowPlaying && horizontalSizeClass != .regular }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        .fullScreenCover(isPresented: Binding(get: { showNowPlaying && horizontalSizeClass == .regular }, set: { if !$0 { showNowPlaying = false } })) {
            NowPlayingSheetView(initialPanel: nowPlayingInitialPanel)
                .environmentObject(state)
                .environmentObject(player)
                .environmentObject(player.timeState)
        }
        #endif
        .task {
            await state.bootstrapIfNeeded()
            if !activeTabs.contains(selectedTab), let first = activeTabs.first {
                selectedTab = first
            }
            await state.ensureTabLoaded(selectedTab.rawValue)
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
                selectedTab = t
            }
        }
        .onValueChange(of: activeTabs) { tabs in
            if !tabs.contains(selectedTab), let first = tabs.first {
                selectedTab = first
            }
        }
        .onValueChange(of: selectedTab) { newTab in
            state.setLastTab(newTab.rawValue)
            Task { await state.ensureTabLoaded(newTab.rawValue) }
        }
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

struct MuzikoToastOverlay: View {
    @EnvironmentObject private var state: AppState
    let pal: WebPalette
    var inSheet: Bool = false
    var topPadding: CGFloat? = nil
    @State private var hostID = UUID()

    private var resolvedTopPadding: CGFloat {
        if let topPadding { return topPadding }
        if inSheet { return 18 }
        #if os(macOS)
        return 6
        #else
        return 8
        #endif
    }

    private var isActiveHost: Bool {
        inSheet ? (state.toastHostStack.last == hostID) : state.toastHostStack.isEmpty
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: 0)
            .overlay(alignment: .top) {
                if isActiveHost, let toast = state.toastMessage {
                    Text(state.toastPersist && !state.libraryPushing ? "\(toast)  ×" : toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(state.toastIsError ? Color.white : pal.bg)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .frame(minWidth: inSheet ? 120 : nil, minHeight: 38)
                        .background(
                            state.toastIsError ? pal.danger : pal.text,
                            in: RoundedRectangle(cornerRadius: 19, style: .continuous)
                        )
                        .shadow(color: pal.shadowColor, radius: 12, y: 4)
                        .padding(.horizontal, topPadding == 0 ? 0 : 16)
                        .padding(.top, resolvedTopPadding)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { if !state.libraryPushing { state.toastMessage = nil } }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: state.toastMessage)
            .allowsHitTesting(state.toastMessage != nil && !state.libraryPushing)
            .onAppear {
                if inSheet && !state.toastHostStack.contains(hostID) {
                    state.toastHostStack.append(hostID)
                }
            }
            .onDisappear {
                if inSheet {
                    state.toastHostStack.removeAll { $0 == hostID }
                }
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
    @State private var move = false
    var body: some View {
        GeometryReader { geo in
            let w = max(60, geo.size.width * 0.38)
            LinearGradient(colors: [.clear, accent, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: w, height: 2)
                .offset(x: move ? geo.size.width : -w)
                .onAppear {
                    move = false
                    withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) { move = true }
                }
        }
        .frame(height: 2)
        .clipped()
        .allowsHitTesting(false)
    }
}

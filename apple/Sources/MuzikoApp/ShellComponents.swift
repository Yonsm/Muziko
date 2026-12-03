#if os(macOS) || os(iOS)
import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Web-Style Track Row (matches Web .row inside .list.grid-2: ♡ + ▶/bars ⋯)

struct WebStyleTrackRow: View {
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
struct ShellSearchFieldView: View {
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
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded {
                    isFocused = true
                    if canShowHistory { showHistory = true }
                })
            if text.isEmpty {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(pal.text3)
                    .padding(.trailing, 16)
                    .allowsHitTesting(false)
            } else {
                HStack(spacing: 4) {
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

                    Button {
                        showHistory = false
                        isFocused = false
                        onSubmit()
                    } label: {
                        Image(systemName: "arrow.return.left")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(pal.accentFg)
                            .frame(width: 30, height: 30)
                            .background(pal.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.muzikoPlain)
                }
                .padding(.trailing, 10)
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
            if !newValue.isEmpty { showHistory = false }
        }
        .onValueChange(of: isFocused) { focused in
            if focused && canShowHistory { showHistory = true } else if !focused { showHistory = false }
        }
        .overlay(alignment: .top) {
            if showHistory && canShowHistory {
                let listH = min(CGFloat(history.count) * 34 + 48, min(280, maxPopoverHeight))
                ScrollView(showsIndicators: CGFloat(history.count) * 34 + 48 > listH) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(history, id: \.self) { kw in
                            Button {
                                text = kw
                                showHistory = false
                                isFocused = false
                                onSelectHistory?(kw)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 12)).foregroundStyle(pal.text3)
                                    Text(kw).font(.system(size: 13.5, weight: .medium)).foregroundStyle(pal.text).lineLimit(1)
                                    Spacer(minLength: 8)
                                }
                                .padding(.horizontal, 10).frame(height: 32)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hoveredKey == kw ? pal.cardHover : Color.clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.muzikoPlain)
                            .onHover { hoveredKey = $0 ? kw : (hoveredKey == kw ? nil : hoveredKey) }
                        }
                        Divider().padding(.vertical, 3)
                        Button {
                            showHistory = false
                            onClearHistory?()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(pal.text3)
                                Text(tr("清空历史", "Clear history")).font(.system(size: 13)).foregroundStyle(pal.text3)
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hoveredKey == "__clear__" ? pal.cardHover : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.muzikoPlain)
                        .onHover { hoveredKey = $0 ? "__clear__" : (hoveredKey == "__clear__" ? nil : hoveredKey) }
                    }
                    .padding(6)
                }
                .frame(maxWidth: .infinity, maxHeight: listH)
                .background(pal.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor.opacity(1.5), radius: 14, y: 6)
                .offset(y: 58)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .zIndex(showHistory && canShowHistory ? 30 : 0)
    }
}

private struct MuzikoListSurfaceMinHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var muzikoListSurfaceMinHeight: CGFloat? {
        get { self[MuzikoListSurfaceMinHeightKey.self] }
        set { self[MuzikoListSurfaceMinHeightKey.self] = newValue }
    }
}

/// 对标 Web 端 .list-surface：无缓存骨架屏 + 有缓存柔化 + 铺满剩余视口高度
struct ShellListSurfaceContainer<Content: View>: View {
    @Environment(\.muzikoListSurfaceMinHeight) private var surfaceMinHeight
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
        .frame(maxWidth: .infinity, minHeight: surfaceMinHeight, alignment: (!showSkeleton && !hasContent) ? .center : .topLeading)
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
struct MacOSTitlebarDragZoomView: NSViewRepresentable {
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

@MainActor
private func enclosingScrollView(from view: NSView) -> NSScrollView? {
    var cur = view.superview
    while let v = cur {
        if let sv = v as? NSScrollView { return sv }
        cur = v.superview
    }
    return nil
}

struct MacOSVScrollObserver: NSViewRepresentable {
    @Binding var isScrolled: Bool

    @MainActor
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
            Task { @MainActor [weak self] in
                guard let self, let s = self.lastScrolled else { return }
                self.onSync?(s)
            }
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

struct ShellHScrollChips<Content: View>: View {
    let pal: WebPalette
    var scrollTarget: String? = nil
    @ViewBuilder let content: () -> Content
    #if os(macOS)
    @State private var scrollViewRef: NSScrollView? = nil
    @State private var isHovered: Bool = false
    #endif
    @State private var canLeft: Bool = false
    @State private var canRight: Bool = false

    private var edgeMask: Int { (canLeft ? 1 : 0) | (canRight ? 2 : 0) }

    private var edgeFadeMask: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(canLeft ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 28)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(canRight ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 28)
        }
        .animation(.easeOut(duration: 0.15), value: edgeMask)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) { content() }
                        .padding(.vertical, 2)
                        #if os(macOS)
                        .background(MacOSHWheelBridge(scrollViewRef: $scrollViewRef, canLeft: $canLeft, canRight: $canRight))
                        #endif
                }
                .scrollIndicators(.never)
                #if os(macOS)
                .mask(edgeFadeMask)
                #else
                .modifier(IOSChipsEdgeFadeModifier(canLeft: $canLeft, canRight: $canRight, mask: edgeFadeMask))
                #endif

                #if os(macOS)
                let showLeft = isHovered && canLeft
                let showRight = isHovered && canRight
                HStack {
                    arrowBtn("chevron.left", delta: -220)
                        .opacity(showLeft ? 1 : 0)
                        .allowsHitTesting(showLeft)
                        .accessibilityHidden(!showLeft)
                    Spacer()
                    arrowBtn("chevron.right", delta: 220)
                        .opacity(showRight ? 1 : 0)
                        .allowsHitTesting(showRight)
                        .accessibilityHidden(!showRight)
                }
                .animation(.easeOut(duration: 0.15), value: (showLeft ? 1 : 0) | (showRight ? 2 : 0))
                #endif
            }
            #if os(macOS)
            .onHover { isHovered = $0 }
            #endif
            .frame(minHeight: 42)
            .onAppear { if let id = scrollTarget { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } } }
            .onValueChange(of: scrollTarget) { id in if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } } }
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

struct MacOSHWheelBridge: NSViewRepresentable {
    @Binding var scrollViewRef: NSScrollView?
    @Binding var canLeft: Bool
    @Binding var canRight: Bool

    @MainActor
    final class Coordinator: NSObject {
        weak var sv: NSScrollView?
        nonisolated(unsafe) var monitor: Any?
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
            Task { @MainActor [weak self] in
                guard let self, let l = self.lastCanLeft, let r = self.lastCanRight else { return }
                self.onSync?(l, r)
            }
        }
        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            sv = nil
            lastCanLeft = nil
            lastCanRight = nil
        }
        deinit {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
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

#if os(iOS)
private struct IOSChipsEdgeFadeModifier<Mask: View>: ViewModifier {
    @Binding var canLeft: Bool
    @Binding var canRight: Bool
    let mask: Mask

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: SIMD2<Int>.self) { geo in
                    let maxX = geo.contentSize.width - geo.containerSize.width
                    let x = geo.contentOffset.x + geo.contentInsets.leading
                    return SIMD2(maxX > 2 && x > 2 ? 1 : 0, maxX > 2 && x < maxX - 2 ? 1 : 0)
                } action: { _, v in
                    let l = v.x != 0, r = v.y != 0
                    if canLeft != l { canLeft = l }
                    if canRight != r { canRight = r }
                }
                .mask(mask)
        } else {
            content
        }
    }
}
#endif

struct MainScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#if os(macOS)
struct MacNativeMenuItem {
    let title: String
    let active: Bool
    let isDivider: Bool
    let action: () -> Void
}

private final class MacMenuActionBox: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

private final class WeakAnchorRef { weak var view: NSView? }

private struct MacNativeMenuAnchor: NSViewRepresentable {
    let ref: WeakAnchorRef
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); ref.view = v; return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { ref.view = nsView }
}

struct MacNativeMenuButton<Label: View>: View {
    let items: [MacNativeMenuItem]
    @ViewBuilder let label: () -> Label
    @State private var anchorRef = WeakAnchorRef()

    var body: some View {
        Button {
            guard let anchor = anchorRef.view else { return }
            let menu = NSMenu()
            for it in items {
                if it.isDivider {
                    menu.addItem(.separator())
                } else {
                    let box = MacMenuActionBox(it.action)
                    let mi = NSMenuItem(title: it.title, action: #selector(MacMenuActionBox.fire), keyEquivalent: "")
                    mi.target = box
                    mi.state = it.active ? .on : .off
                    mi.representedObject = box
                    menu.addItem(mi)
                }
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.height + 4 : -4), in: anchor)
        } label: {
            label()
        }
        .buttonStyle(.muzikoPlain)
        .background(MacNativeMenuAnchor(ref: anchorRef))
    }
}
#endif

extension View {

    @ViewBuilder
    func muzikoTabScrollMemory(selectedTab: MuzikoTab?, isHeaderScrolled: Binding<Bool>) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            modifier(TabScrollPersistence18Modifier(selectedTab: selectedTab, isHeaderScrolled: isHeaderScrolled))
        } else {
            self
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct TabScrollPersistence18Modifier: ViewModifier {
    let selectedTab: MuzikoTab?
    @Binding var isHeaderScrolled: Bool
    @State private var tabScrollY: [MuzikoTab: CGFloat] = [:]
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
    }
}
#endif

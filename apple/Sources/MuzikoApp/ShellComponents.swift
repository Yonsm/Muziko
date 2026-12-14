import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

@MainActor
func dismissMuzikoKeyboard() {
    #if os(iOS)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #endif
}

// MARK: - Web-Style Track Row (matches Web .row inside .list.grid-2: ♡ + ▶/bars ⋯)

struct WebStyleTrackRow: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager

    let pal: WebPalette
    let track: TrackItem
    let badgeText: String
    let onPlay: () -> Void
    var onCoverPlay: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil
    var onDeleteLocal: (() -> Void)? = nil
    var onAddToPlaylist: () -> Void = {}
    var onShowTrackInfo: () -> Void = {}
    var customMenu: (() -> [MuzikoContextItem])? = nil
    var isCompact: Bool = false

    @State private var isHovered: Bool = false

    private var isPl: Bool { track.kind == "playlist" }
    private var isFeed: Bool { track.kind == "podcast_feed" }
    private var isColl: Bool { isPl || isFeed }
    private var plKey: String { "\(track.source):\(track.rid)" }
    private var isActive: Bool {
        if isFeed { return player.currentTrack?.kind == "podcast" && !track.url.isEmpty && player.currentTrack?.feedUrl == track.url }
        return isPl ? (!plKey.isEmpty && state.activePlaylistQueueKey == plKey && !player.queue.isEmpty) : (player.currentTrack?.key == track.key)
    }
    private var isLoadingColl: Bool { (isPl && state.loadingPlaylistKey == plKey) || (isFeed && !track.url.isEmpty && state.loadingPodcastURL == track.url) }
    private var resumeSeconds: TimeInterval { isColl ? 0 : (state.progressMap[track.key] ?? 0) }

    var body: some View {
        let actionSide: CGFloat = 36
        HStack(spacing: isCompact ? 10 : 12) {
            Button {
                muzikoHaptic(.light)
                if let onCoverPlay { onCoverPlay() } else if isActive { player.togglePlayPause() } else { state.playInsertNext(track) }
            } label: {
                ZStack {
                    pal.artBg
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

                    if isLoadingColl {
                        Color.black.opacity(0.44)
                        ProgressView().controlSize(.small).tint(.white)
                    } else if isActive || isHovered {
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
                .background(alignment: .top) {
                    if isColl {
                        ZStack(alignment: .top) {
                            ZStack { rowBaseFill; pal.text2.opacity(0.20) }
                                .frame(width: 34, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .offset(y: -7.5)
                            rowBaseFill
                                .frame(width: 34, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .offset(y: -5.5)
                            ZStack { rowBaseFill; pal.text2.opacity(0.36) }
                                .frame(width: 42, height: 16)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .offset(y: -4.2)
                            rowBaseFill
                                .frame(width: 42, height: 16)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .offset(y: -1.8)
                        }
                    }
                }
            }
            .buttonStyle(.muzikoIcon)
            .help(isActive && player.isPlayingOrLoading ? tr("暂停", "Pause") : (isActive ? tr("播放", "Play") : tr("插播播放", "Play Next Now")))

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15, weight: isActive ? .medium : .regular))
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

            MuzikoRowMoreButton(pal: pal, size: actionSide, rowHovered: isHovered) { rowMenuItems() }
        }
        .padding(.horizontal, isCompact ? 8 : 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isActive ? pal.accentSoft : (isHovered ? pal.cardHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            dismissMuzikoKeyboard()
            if isColl { onPlay(); return }
            if isActive {
                if player.isPlayingOrLoading { state.openNowPlaying() } else { player.togglePlayPause() }
            } else {
                onPlay()
            }
        }
        .onHover { hovering in isHovered = hovering }
        .muzikoContextMenu(accent: pal.accent) { rowMenuItems() }
    }

    @MainActor
    private func rowMenuItems() -> [MuzikoContextItem] {
        if let customMenu { return customMenu() }
        return trackContextMenuItems(
            state: state,
            track: track,
            onPlay: onPlay,
            onPlayNext: enqueueNext,
            onShowAddToPlaylist: onAddToPlaylist,
            onShowTrackInfo: onShowTrackInfo,
            destructiveTitle: onRemoveFromPlaylist != nil ? tr("移出歌单", "Remove It") : (onDeleteLocal != nil ? tr("从曲库删除", "Delete from Library") : nil),
            onDestructive: onRemoveFromPlaylist ?? onDeleteLocal
        )
    }

    private func enqueueNext() {
        muzikoHaptic(.light)
        state.enqueueNext(track)
    }

    @ViewBuilder
    private var rowBaseFill: some View {
        if isActive {
            ZStack { pal.card; pal.accentSoft }
        } else if isHovered {
            pal.cardHover
        } else {
            pal.card
        }
    }

    private var artNumberFallback: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(isFeed ? "mic" : track.placeholderSymbol, size: 17, weight: .medium)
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
    #if os(macOS)
    @State private var clearHovered: Bool = false
    @State private var submitHovered: Bool = false
    #endif

    private var canShowHistory: Bool {
        !history.isEmpty && text.isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 14.5))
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
                        #if os(macOS)
                        let cHov = clearHovered
                        #else
                        let cHov = false
                        #endif
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(cHov ? pal.text : pal.text3)
                            .frame(width: 24, height: 24)
                            .background(cHov ? pal.line : Color.clear, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.muzikoPlain)
                    #if os(macOS)
                    .onHover { clearHovered = $0 }
                    #endif

                    Button {
                        showHistory = false
                        isFocused = false
                        onSubmit()
                    } label: {
                        #if os(macOS)
                        let sHov = submitHovered
                        #else
                        let sHov = false
                        #endif
                        Image(systemName: "return")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(pal.accentFg)
                            .frame(width: 28, height: 28)
                            .background(pal.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(sHov ? 0.16 : 0)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.muzikoPlain)
                    #if os(macOS)
                    .onHover { submitHovered = $0 }
                    #endif
                }
                .padding(.trailing, 8)
            }
        }
        .frame(height: muzikoSearchH)
        .background(pal.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(pal.line, lineWidth: 1))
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
                #if os(macOS)
                .background(ShellDropdownAnchor(ref: searchHistoryHitRef))
                #endif
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor.opacity(1.5), radius: 14, y: 6)
                .offset(y: 52)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .zIndex(showHistory && canShowHistory ? 30 : 0)
    }
}

#if os(macOS)
@MainActor private let searchHistoryHitRef = WeakAnchorRef()

@MainActor
func isClickInSearchHistory(_ event: NSEvent) -> Bool {
    guard let v = searchHistoryHitRef.view, !v.isHiddenOrHasHiddenAncestor,
          let win = v.window, event.window === win else { return false }
    return v.bounds.contains(v.convert(event.locationInWindow, from: nil))
}
#endif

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
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [pal.theme.isDark ? Color.white.opacity(0.14) : pal.line, pal.line],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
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

#endif

private let shellChipsCoordSpace = "MuzikoShellHScrollChips"

extension EnvironmentValues {
    @Entry var shellChipsScroll: ShellChipsScrollController? = nil
}

@MainActor
final class ShellChipsScrollController {
    #if os(macOS)
    typealias NativeScrollView = NSScrollView
    #else
    typealias NativeScrollView = UIScrollView
    #endif

    weak var scrollView: NativeScrollView?
    private var pendingRect: CGRect?

    func attach(_ sv: NativeScrollView) {
        scrollView = sv
        DispatchQueue.main.async { [weak self] in self?.flushIfNeeded() }
    }

    func flushIfNeeded() {
        guard let rect = pendingRect else { return }
        pendingRect = nil
        ensureVisible(rect, animated: false)
    }

    func ensureVisible(_ rect: CGRect, animated: Bool = true) {
        guard rect.width > 0 else { return }
        guard let sv = scrollView, let m = metrics(sv) else { pendingRect = rect; return }
        guard m.maxX - m.minX > 1 else { return }
        let next = rect.minX - m.pad < m.curX ? max(m.minX, rect.minX - m.pad)
            : (rect.maxX + m.pad > m.curX + m.vw ? min(m.maxX, rect.maxX + m.pad - m.vw) : m.curX)
        guard abs(next - m.curX) > 0.5 else { return }
        scrollToX(sv, next, animated: animated)
    }

    #if os(macOS)
    func scrollBy(_ delta: CGFloat) {
        guard let sv = scrollView, let m = metrics(sv) else { return }
        scrollToX(sv, min(m.maxX, max(m.minX, m.curX + delta)), animated: true)
    }

    private func metrics(_ sv: NSScrollView) -> (curX: CGFloat, vw: CGFloat, minX: CGFloat, maxX: CGFloat, pad: CGFloat)? {
        guard let doc = sv.documentView, doc.frame.width > 0, sv.contentView.bounds.width > 0 else { return nil }
        let vw = sv.contentView.bounds.width
        return (sv.contentView.bounds.origin.x, vw, 0, max(0, doc.frame.width - vw), 40)
    }

    private func scrollToX(_ sv: NSScrollView, _ x: CGFloat, animated: Bool) {
        let origin = NSPoint(x: x, y: sv.contentView.bounds.origin.y)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                sv.contentView.animator().setBoundsOrigin(origin)
            }
        } else {
            sv.contentView.setBoundsOrigin(origin)
        }
        sv.reflectScrolledClipView(sv.contentView)
    }
    #else
    private func metrics(_ sv: UIScrollView) -> (curX: CGFloat, vw: CGFloat, minX: CGFloat, maxX: CGFloat, pad: CGFloat)? {
        guard sv.bounds.width > 0, sv.contentSize.width > 0 else { return nil }
        let vw = sv.bounds.width, minX = -sv.adjustedContentInset.left
        return (sv.contentOffset.x, vw, minX, max(minX, sv.contentSize.width - vw + sv.adjustedContentInset.right), 28)
    }

    private func scrollToX(_ sv: UIScrollView, _ x: CGFloat, animated: Bool) {
        sv.setContentOffset(CGPoint(x: x, y: sv.contentOffset.y), animated: animated)
    }
    #endif
}

struct ShellChipButton: View {
    let title: String
    let active: Bool
    let pal: WebPalette
    let action: () -> Void
    @Environment(\.shellChipsScroll) private var chipsScroll
    @State private var chipFrame: CGRect = .zero
    #if os(macOS)
    @State private var isHovered: Bool = false
    #endif

    var body: some View {
        #if os(macOS)
        let hov = (!active && isHovered)
        #else
        let hov = false
        #endif
        Button {
            dismissMuzikoKeyboard()
            chipsScroll?.ensureVisible(chipFrame, animated: true)
            action()
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(active ? pal.chipActiveFg : (hov ? pal.text : pal.text2))
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(active ? pal.chipActiveBg : (hov ? pal.cardHover : pal.card), in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : (hov ? pal.lineStrong : pal.line), lineWidth: 1))
                .shadow(color: active ? .clear : pal.shadowColor, radius: 5, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.muzikoPlain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
        .background(GeometryReader { geo in
            let f = geo.frame(in: .named(shellChipsCoordSpace))
            Color.clear
                .onAppear { chipFrame = f; if active { chipsScroll?.ensureVisible(f, animated: true) } }
                .onValueChange(of: f) { next in
                    let prev = chipFrame; chipFrame = next
                    if active && (prev.width == 0 || abs(next.minX - prev.minX) > 20) {
                        chipsScroll?.ensureVisible(next, animated: prev.width > 0)
                    }
                }
        })
        .onValueChange(of: active) { if $0 { chipsScroll?.ensureVisible(chipFrame, animated: true) } }
    }
}

struct ShellHScrollChips<Content: View>: View {
    let pal: WebPalette
    @ViewBuilder let content: () -> Content
    @State private var scrollController = ShellChipsScrollController()
    #if os(macOS)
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
        ZStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) { content() }
                    .padding(.vertical, 2)
                    .coordinateSpace(name: shellChipsCoordSpace)
                    .environment(\.shellChipsScroll, scrollController)
                    #if os(macOS)
                    .background(MacOSHWheelBridge(controller: scrollController, canLeft: $canLeft, canRight: $canRight))
                    #elseif os(iOS)
                    .background(IOSHScrollBridge(controller: scrollController))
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
        .frame(minHeight: 40)
        .padding(.vertical, -2)
    }

    #if os(macOS)
    private func arrowBtn(_ sym: String, delta: CGFloat) -> some View {
        MuzikoIconBtn(sym, pal: pal, size: 32, iconSize: 12, weight: .semibold, bg: pal.card, stroke: pal.lineStrong) {
            scrollController.scrollBy(delta)
        }
        .shadow(color: pal.shadowColor, radius: 4, y: 1)
    }
    #endif
}

#if os(macOS)

struct MacOSHWheelBridge: NSViewRepresentable {
    let controller: ShellChipsScrollController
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
        context.coordinator.onSync = { l, r in
            if canLeft != l { canLeft = l }
            if canRight != r { canRight = r }
            controller.flushIfNeeded()
        }
        guard context.coordinator.sv == nil else { controller.flushIfNeeded(); return }
        DispatchQueue.main.async {
            if let sv = enclosingScrollView(from: view) {
                controller.attach(sv)
                context.coordinator.attach(sv)
            }
        }
    }
}
#endif

#if os(iOS)
private struct IOSHScrollBridge: UIViewRepresentable {
    let controller: ShellChipsScrollController
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.isUserInteractionEnabled = false; v.backgroundColor = .clear; return v
    }
    func updateUIView(_ view: UIView, context: Context) {
        guard controller.scrollView == nil else { controller.flushIfNeeded(); return }
        DispatchQueue.main.async {
            var cur = view.superview
            while let s = cur {
                if let sv = s as? UIScrollView { controller.attach(sv); break }
                cur = s.superview
            }
        }
    }
}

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

@MainActor private var flagGlyphSupportCache: [String: Bool] = [:]

@MainActor
private func isFlagEmojiRenderable(_ flag: String, code: String) -> Bool {
    if let cached = flagGlyphSupportCache[code] { return cached }
    var ok = false
    #if os(macOS)
    if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAttributedString(string: flag, attributes: [.font: NSFont.systemFont(ofSize: 13)]).draw(at: NSPoint(x: 1, y: 1))
        NSGraphicsContext.restoreGraphicsState()
        if let p = rep.bitmapData {
            for i in stride(from: 0, to: 16 * 16 * 4, by: 4) where p[i + 3] > 10 {
                if abs(Int(p[i]) - Int(p[i + 1])) > 15 || abs(Int(p[i + 1]) - Int(p[i + 2])) > 15 { ok = true; break }
            }
        }
    }
    #elseif os(iOS)
    var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
    if let ctx = CGContext(data: &bytes, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        UIGraphicsPushContext(ctx)
        ctx.translateBy(x: 0, y: 16)
        ctx.scaleBy(x: 1, y: -1)
        NSAttributedString(string: flag, attributes: [.font: UIFont.systemFont(ofSize: 13)]).draw(at: CGPoint(x: 1, y: 1))
        UIGraphicsPopContext()
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 10 {
            if abs(Int(bytes[i]) - Int(bytes[i + 1])) > 15 || abs(Int(bytes[i + 1]) - Int(bytes[i + 2])) > 15 { ok = true; break }
        }
    }
    #endif
    flagGlyphSupportCache[code] = ok
    return ok
}

@MainActor
private func regionFlagEmoji(_ code: String) -> String? {
    let upper = code.uppercased()
    let scalars = upper.unicodeScalars
    guard scalars.count == 2, scalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return nil }
    let flag = String(scalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }.map(Character.init))
    return isFlagEmojiRenderable(flag, code: upper) ? flag : nil
}

struct MuzikoContextItem: Identifiable {
    let id = UUID()
    let title: String
    var symbol: String? = nil
    var isDivider: Bool = false
    var isDestructive: Bool = false
    var action: () -> Void = {}
    static func divider() -> MuzikoContextItem { MuzikoContextItem(title: "", isDivider: true) }
}

struct ShellDropdownItem: Identifiable {
    let id: String
    let title: String
    let active: Bool
    let isDivider: Bool
    var flagCode: String? = nil
    var symbol: String? = nil
    var isDestructive: Bool = false
    let action: () -> Void
    init(id: String? = nil, title: String, active: Bool = false, isDivider: Bool = false, flagCode: String? = nil, symbol: String? = nil, isDestructive: Bool = false, action: @escaping () -> Void = {}) {
        self.id = id ?? UUID().uuidString; self.title = title; self.active = active; self.isDivider = isDivider
        self.flagCode = flagCode; self.symbol = symbol; self.isDestructive = isDestructive; self.action = action
    }
    init(_ c: MuzikoContextItem) {
        self.init(id: c.id.uuidString, title: c.title, isDivider: c.isDivider, symbol: c.symbol, isDestructive: c.isDestructive, action: c.action)
    }
}

#if os(macOS)
private final class MacMenuActionBox: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

private final class WeakAnchorRef { weak var view: NSView? }

private struct ShellDropdownAnchor: NSViewRepresentable {
    let ref: WeakAnchorRef
    func makeNSView(context: Context) -> NSView { let v = NSView(); ref.view = v; return v }
    func updateNSView(_ nsView: NSView, context: Context) { ref.view = nsView }
}

private func macMenuSymbolAttachment(_ sym: String, boxW: CGFloat = 16, font: NSFont, tint: NSColor?) -> NSTextAttachment? {
    let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
    guard let image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
    let boxH: CGFloat = 14
    let img = NSImage(size: NSSize(width: boxW, height: boxH), flipped: false) { r in
        let sz = image.size
        let scale = min(boxW / max(sz.width, 1), boxH / max(sz.height, 1), 1)
        let w = sz.width * scale, h = sz.height * scale
        image.draw(in: NSRect(x: (r.width - w) / 2, y: (r.height - h) / 2, width: w, height: h))
        if let tint { tint.set(); r.fill(using: .sourceAtop) }
        return true
    }
    img.isTemplate = (tint == nil)
    let att = NSTextAttachment()
    att.image = img
    att.bounds = CGRect(x: 0, y: round((font.capHeight - boxH) / 2), width: boxW, height: boxH)
    return att
}

@MainActor
private func buildMacNSMenu(_ items: [MuzikoContextItem]) -> NSMenu? {
    guard !items.isEmpty else { return nil }
    let menu = NSMenu()
    menu.showsStateColumn = false
    let font = NSFont.menuFont(ofSize: 0)
    for it in items {
        if it.isDivider {
            menu.addItem(.separator())
        } else {
            let box = MacMenuActionBox(it.action)
            let mi = NSMenuItem(title: it.title, action: #selector(MacMenuActionBox.fire), keyEquivalent: "")
            mi.target = box
            let color: NSColor? = it.isDestructive ? .systemRed : nil
            let ms = NSMutableAttributedString()
            if let sym = it.symbol, let att = macMenuSymbolAttachment(sym, font: font, tint: color) {
                ms.append(NSAttributedString(attachment: att))
                ms.append(NSAttributedString(string: "  "))
            }
            if ms.length > 0 || color != nil {
                ms.append(NSAttributedString(string: it.title))
                var attrs: [NSAttributedString.Key: Any] = [.font: font]
                if let color { attrs[.foregroundColor] = color }
                ms.addAttributes(attrs, range: NSRange(location: 0, length: ms.length))
                mi.attributedTitle = ms
            }
            mi.representedObject = box
            menu.addItem(mi)
        }
    }
    return menu
}

private struct MacContextMenuOverlay: NSViewRepresentable {
    let build: @MainActor () -> NSMenu?
    final class HostView: NSView {
        var build: (@MainActor () -> NSMenu?)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let ev = NSApp.currentEvent else { return nil }
            let isContext = ev.type == .rightMouseDown || (ev.type == .leftMouseDown && ev.modifierFlags.contains(.control))
            return isContext ? super.hitTest(point) : nil
        }
        override func menu(for event: NSEvent) -> NSMenu? { build?() }
    }
    func makeNSView(context: Context) -> HostView { HostView() }
    func updateNSView(_ v: HostView, context: Context) { v.build = build }
}

private final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ShellDropdownPresenter {
    static let shared = ShellDropdownPresenter()
    private var panel: DropdownPanel?
    private weak var parentWin: NSWindow?
    private weak var activeAnchor: NSView?
    private var eventMonitor: Any?
    private var winObservers: [NSObjectProtocol] = []

    func dismiss() {
        if let m = eventMonitor { NSEvent.removeMonitor(m); eventMonitor = nil }
        for o in winObservers { NotificationCenter.default.removeObserver(o) }
        winObservers.removeAll()
        if let p = panel {
            parentWin?.removeChildWindow(p)
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
        activeAnchor = nil
        parentWin = nil
    }

    func show(anchor: NSView, items: [ShellDropdownItem], pal: WebPalette, xOffset: CGFloat, yGap: CGFloat) {
        if activeAnchor === anchor { dismiss(); return }
        dismiss()
        guard let win = anchor.window, let container = win.contentView else { return }
        let raw = anchor.convert(anchor.bounds, to: container)
        let winH = container.bounds.height
        let topY = container.isFlipped ? raw.minY : (winH - raw.maxY)
        let rect = CGRect(x: raw.minX, y: topY, width: raw.width, height: raw.height)
        let overlay = ShellDropdownOverlayView.make(
            items: items, pal: pal, anchorRect: rect, boundsW: container.bounds.width,
            safeTop: 8, safeBottom: winH - 12, rowHeight: 32, xOffset: xOffset, yGap: yGap,
            onDismiss: { [weak self] in self?.dismiss() }
        )
        let screenRect = win.convertToScreen(container.convert(container.bounds, to: nil))
        let p = DropdownPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.level = .popUpMenu
        let hv = NSHostingView(rootView: AnyView(overlay.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)))
        hv.frame = NSRect(origin: .zero, size: screenRect.size)
        hv.autoresizingMask = [.width, .height]
        p.contentView = hv
        win.addChildWindow(p, ordered: .above)
        p.orderFront(nil)
        panel = p
        parentWin = win
        activeAnchor = anchor
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] ev in
            guard let self else { return ev }
            if ev.type == .keyDown {
                if ev.keyCode == 53 { self.dismiss(); return nil }
                return ev
            }
            if ev.window !== self.panel {
                let hitAnchor = ev.type == .leftMouseDown && self.activeAnchor.map { $0.bounds.contains($0.convert(ev.locationInWindow, from: nil)) } == true
                self.dismiss()
                if hitAnchor { return nil }
            }
            return ev
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            winObservers.append(NotificationCenter.default.addObserver(forName: name, object: win, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dismiss() }
            })
        }
    }
}
#else
private final class WeakAnchorRef { weak var view: UIView? }

private struct ShellDropdownAnchor: UIViewRepresentable {
    let ref: WeakAnchorRef
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.isUserInteractionEnabled = false; ref.view = v; return v
    }
    func updateUIView(_ uiView: UIView, context: Context) { ref.view = uiView }
}

@MainActor
private final class ShellDropdownPresenter {
    static let shared = ShellDropdownPresenter()
    private var hostVC: UIHostingController<AnyView>?

    func dismiss() {
        hostVC?.view.removeFromSuperview()
        hostVC = nil
    }

    func show(anchor: UIView, items: [ShellDropdownItem], pal: WebPalette, xOffset: CGFloat, yGap: CGFloat) {
        dismiss()
        guard let win = anchor.window else { return }
        let rect = anchor.convert(anchor.bounds, to: win)
        let overlay = ShellDropdownOverlayView.make(
            items: items, pal: pal, anchorRect: rect, boundsW: win.bounds.width,
            safeTop: win.safeAreaInsets.top + 8, safeBottom: win.bounds.height - win.safeAreaInsets.bottom - 12,
            rowHeight: 36, xOffset: xOffset, yGap: yGap,
            onDismiss: { [weak self] in self?.dismiss() }
        )
        let vc = UIHostingController(rootView: AnyView(overlay))
        if #available(iOS 16.4, *) { vc.safeAreaRegions = [] }
        vc.view.backgroundColor = .clear
        vc.view.frame = win.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        win.addSubview(vc.view)
        hostVC = vc
    }
}
#endif

struct ShellDropdownButton<ButtonLabel: View>: View {
    let items: [ShellDropdownItem]
    let pal: WebPalette
    var xOffset: CGFloat = 0
    var yGap: CGFloat = 6
    @ViewBuilder let label: () -> ButtonLabel
    @State private var anchorRef = WeakAnchorRef()

    var body: some View {
        Button {
            guard let anchor = anchorRef.view else { return }
            ShellDropdownPresenter.shared.show(anchor: anchor, items: items, pal: pal, xOffset: xOffset, yGap: yGap)
        } label: {
            label()
        }
        .buttonStyle(.muzikoPlain)
        .background(ShellDropdownAnchor(ref: anchorRef))
    }
}

private struct ShellDropdownOverlayView: View {
    let items: [ShellDropdownItem]
    let pal: WebPalette
    let showFlags: Bool
    let showSymbols: Bool
    let menuW: CGFloat
    let menuH: CGFloat
    let scrollable: Bool
    let rowHeight: CGFloat
    let origin: CGPoint
    let openAbove: Bool
    let onDismiss: () -> Void
    @State private var shown: Bool = false

    @MainActor
    static func make(items: [ShellDropdownItem], pal: WebPalette, anchorRect: CGRect, boundsW: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, rowHeight: CGFloat, xOffset: CGFloat, yGap: CGFloat, onDismiss: @escaping () -> Void) -> ShellDropdownOverlayView {
        let rows = items.filter { !$0.isDivider }
        let estH = CGFloat(rows.count) * (rowHeight + 2) + CGFloat(items.count - rows.count) * 9 + 12
        let showFlags = rows.contains { $0.flagCode.flatMap { regionFlagEmoji($0) } != nil }
        let showSymbols = !showFlags && rows.contains { $0.symbol != nil }
        let longest = rows.map { $0.title.reduce(CGFloat(0)) { $0 + ($1.isASCII ? 8.1 : 14.2) } }.max() ?? 100
        let menuW = min(max(longest + (showFlags || showSymbols ? 60 : 34), 152), min(280, boundsW - 20))
        let below = safeBottom - (anchorRect.maxY + yGap)
        let above = (anchorRect.minY - yGap) - safeTop
        let openAbove = below < min(estH, 180) && above > below
        let menuH = min(estH, max(120, openAbove ? above : below))
        let menuX = min(max(10, anchorRect.minX + xOffset), max(10, boundsW - menuW - 10))
        let menuY = openAbove ? max(safeTop, anchorRect.minY - yGap - menuH) : (anchorRect.maxY + yGap)
        return ShellDropdownOverlayView(
            items: items, pal: pal, showFlags: showFlags, showSymbols: showSymbols,
            menuW: menuW, menuH: menuH, scrollable: estH > menuH, rowHeight: rowHeight,
            origin: CGPoint(x: menuX, y: menuY), openAbove: openAbove, onDismiss: onDismiss
        )
    }
    @State private var hoveredID: String? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: scrollable) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { it in
                            if it.isDivider {
                                Divider().padding(.horizontal, 6).padding(.vertical, 3)
                            } else {
                                let fg = it.isDestructive ? Color.red : (it.active ? pal.accent : pal.text)
                                Button {
                                    onDismiss()
                                    it.action()
                                } label: {
                                    HStack(spacing: 8) {
                                        if showFlags, let code = it.flagCode {
                                            Group {
                                                if let flag = regionFlagEmoji(code) {
                                                    Text(flag).font(.system(size: 14))
                                                } else {
                                                    Image(systemName: "globe").font(.system(size: 13.5)).foregroundStyle(it.active ? pal.accent : pal.text3)
                                                }
                                            }
                                            .frame(width: 18, alignment: .center)
                                        } else if showSymbols, let sym = it.symbol {
                                            MuzikoSymbolView(sym, size: 13.5, weight: .medium)
                                                .foregroundStyle(it.isDestructive ? Color.red : (it.active ? pal.accent : pal.text2))
                                                .frame(width: 18, alignment: .center)
                                        }
                                        Text(it.title)
                                            .font(.system(size: 14, weight: it.active ? .semibold : .medium))
                                            .foregroundStyle(fg)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .frame(height: rowHeight)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(it.active ? pal.accentSoft : (hoveredID == it.id ? pal.cardHover : Color.clear))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.muzikoPlain)
                                .onHover { hoveredID = $0 ? it.id : (hoveredID == it.id ? nil : hoveredID) }
                                .id(it.id)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(width: menuW, height: menuH)
                .background(pal.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                .shadow(color: pal.shadowColor.opacity(1.5), radius: 14, y: 6)
                .scaleEffect(shown ? 1 : 0.96, anchor: openAbove ? .bottom : .top)
                .opacity(shown ? 1 : 0)
                .offset(x: origin.x, y: origin.y)
                .onAppear {
                    if let active = items.first(where: { !$0.isDivider && $0.active }) {
                        proxy.scrollTo(active.id, anchor: .center)
                    }
                    withAnimation(.easeOut(duration: 0.14)) { shown = true }
                }
            }
        }
    }
}

struct MuzikoContextMenuBody: View {
    let items: [MuzikoContextItem]
    var body: some View {
        ForEach(items) { it in
            if it.isDivider {
                Divider()
            } else {
                Button(role: it.isDestructive ? .destructive : nil, action: it.action) {
                    if let sym = it.symbol { Label(it.title, systemImage: sym) } else { Text(it.title) }
                }
            }
        }
    }
}

#if os(macOS)
@MainActor
private func popUpMacMenuRightAligned(_ items: [MuzikoContextItem], from anchor: NSView?) {
    guard let anchor, let menu = buildMacNSMenu(items) else { return }
    menu.update()
    let x = anchor.bounds.maxX - (menu.size.width > 1 ? menu.size.width : 140)
    let y = anchor.isFlipped ? (anchor.bounds.maxY + 4) : (anchor.bounds.minY - 4)
    menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: anchor)
}
#endif

/// 顶栏与队列通用的三横（☰）圆钮弹出菜单，与左上角返回按钮视觉完全一致
struct MuzikoMenuButton: View {
    let pal: WebPalette
    let help: String
    let items: @MainActor () -> [MuzikoContextItem]
    #if os(macOS)
    @State private var anchorRef = WeakAnchorRef()
    #endif

    init(pal: WebPalette, help: String = tr("菜单", "Menu"), items: @escaping @MainActor () -> [MuzikoContextItem]) {
        self.pal = pal; self.help = help; self.items = items
    }

    var body: some View {
        #if os(macOS)
        MuzikoIconBtn("line.3.horizontal", pal: pal, size: muzikoNavSide, iconSize: muzikoNavIcon, weight: .semibold, tint: pal.text2, bg: pal.subtleCircle) {
            popUpMacMenuRightAligned(items(), from: anchorRef.view)
        }
        .background(ShellDropdownAnchor(ref: anchorRef))
        .help(help)
        #else
        Menu {
            MuzikoContextMenuBody(items: items())
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: muzikoNavIcon, weight: .semibold))
                .foregroundStyle(pal.text2)
                .frame(width: muzikoNavSide, height: muzikoNavSide)
                .background(pal.subtleCircle, in: Circle())
                .contentShape(Circle())
        }
        .tint(pal.text2)
        .fixedSize()
        #endif
    }
}

/// 列表内容行尾通用更多（…）圆钮，与行右键/长按共用同一份菜单
struct MuzikoRowMoreButton: View {
    let pal: WebPalette
    var size: CGFloat = 36
    var rowHovered: Bool = false
    let items: @MainActor () -> [MuzikoContextItem]
    #if os(macOS)
    @State private var anchorRef = WeakAnchorRef()
    @State private var btnHovered = false
    #endif

    var body: some View {
        #if os(macOS)
        MuzikoIconBtn("ellipsis", pal: pal, size: size, iconSize: 16, weight: .medium, tint: pal.text3, bg: .clear) {
            popUpMacMenuRightAligned(items(), from: anchorRef.view)
        }
        .opacity((rowHovered || btnHovered) ? 1.0 : 0.45)
        .onHover { btnHovered = $0 }
        .background(ShellDropdownAnchor(ref: anchorRef))
        .help(tr("更多操作", "More"))
        #else
        Menu {
            MuzikoContextMenuBody(items: items())
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(pal.text3)
                .opacity(0.75)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .tint(pal.text3)
        .fixedSize()
        #endif
    }
}

extension View {

    @ViewBuilder
    func muzikoContextMenu(accent: Color, _ items: @escaping @MainActor () -> [MuzikoContextItem]) -> some View {
        #if os(macOS)
        overlay(MacContextMenuOverlay { buildMacNSMenu(items()) })
        #else
        contextMenu { MuzikoContextMenuBody(items: items()) }
        #endif
    }

    @ViewBuilder
    func muzikoTabScrollMemory(selectedTab: MuzikoTab) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            modifier(TabScrollPersistence18Modifier(selectedTab: selectedTab))
        } else {
            self
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct TabScrollPersistence18Modifier: ViewModifier {
    let selectedTab: MuzikoTab
    @State private var tabScrollY: [MuzikoTab: CGFloat] = [:]
    @State private var scrollPos = ScrollPosition(edge: .top)
    @State private var liveY: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scrollPosition($scrollPos)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, newY in
                liveY = newY
            }
            .onChange(of: selectedTab) { oldTab, newTab in
                tabScrollY[oldTab] = liveY
                let target = tabScrollY[newTab] ?? 0
                liveY = target
                if target > 0 {
                    DispatchQueue.main.async { scrollPos.scrollTo(y: target) }
                } else {
                    scrollPos.scrollTo(y: 0)
                }
            }
    }
}

extension View {
#if os(macOS)
    func noWrapEditor(_ text: String, size: CGFloat = 13) -> some View { background(NoWrapEditor()) }
#elseif os(iOS)
    func noWrapEditor(_ text: String, size: CGFloat = 13) -> some View {
        GeometryReader { g in
            let line = text.split(separator: "\n").max(by: { $0.unicodeScalars.reduce(0) { $0 + ($1.value > 0x7F ? 2 : 1) } < $1.unicodeScalars.reduce(0) { $0 + ($1.value > 0x7F ? 2 : 1) } }) ?? ""
            let w = (String(line) as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular)]).width
            ScrollView(.horizontal) { self.frame(width: max(g.size.width, ceil(w) + 32), height: g.size.height) }
        }
    }
#endif
}
#if os(macOS)
private struct NoWrapEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) { Task { @MainActor in var p = v.superview; while let r = p { var q = r.subviews; while let c = q.popLast() { if let tv = c as? NSTextView { if tv.textContainer?.widthTracksTextView != false { tv.isHorizontallyResizable = true; tv.maxSize = .init(width: 1e7, height: 1e7); tv.textContainer?.widthTracksTextView = false; tv.textContainer?.containerSize = tv.maxSize; tv.enclosingScrollView?.hasHorizontalScroller = true }; return }; q += c.subviews }; p = r.superview } } }
}
#endif

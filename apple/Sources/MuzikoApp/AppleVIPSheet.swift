import SwiftUI
import MuzikoCore
#if os(iOS)
import WebKit
#elseif os(macOS)
import AppKit
#endif

/// 跨 Apple 端（macOS / iOS / iPadOS）一级融合平台账号弹窗（平台选择 + 状态 + 登录/更新单窗直达）
public struct AppleVIPSheet: View {
    enum Mode: Equatable {
        case qr, manual
        #if os(iOS)
        case web
        #endif
    }

    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    public var isCompact: Bool
    public var tabHeight: CGFloat
    public var onBusyChange: ((Bool) -> Void)?
    public let onClose: () -> Void

    @State private var selectedID: String = ""
    @State private var mode: Mode = .manual
    @State private var qrImageData: Data? = nil
    @State private var qrRefreshing = false
    @State private var qrStatusText = ""
    @State private var qrFailed = false
    @State private var qrExpired = false
    @State private var qrPollTask: Task<Void, Never>? = nil
    @State private var cookieInput = ""
    @State private var isSaving = false
    @State private var isDeleting = false
    #if os(iOS)
    @State private var webManualReadTick = 0
    @State private var webLoading = true
    @State private var webError: String? = nil
    @State private var webReloadTick = 0
    #endif
    @FocusState private var isCookieFocused: Bool

    public init(isCompact: Bool = false, tabHeight: CGFloat = 388, onBusyChange: ((Bool) -> Void)? = nil, onClose: @escaping () -> Void) {
        self.isCompact = isCompact; self.tabHeight = tabHeight; self.onBusyChange = onBusyChange; self.onClose = onClose
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }
    private var isBusy: Bool { isSaving || isDeleting }
    private var activePlatforms: [SourceMeta] { state.features.vipSourceMetas }
    private var vipMap: [String: VIPStatus] { Dictionary(uniqueKeysWithValues: state.vips.map { ($0.platform, $0) }) }
    private var currentPlatform: SourceMeta? { activePlatforms.first(where: { $0.id == selectedID }) ?? activePlatforms.first }

    private func authTabs(for pf: SourceMeta) -> [(title: String, target: Mode)] {
        var items: [(String, Mode)] = pf.supportsQr ? [(tr("扫码", "Scan"), .qr)] : []
        #if os(iOS)
        if pf.supportsWebLogin { items.append((tr("登录", "Web"), .web)) }
        #endif
        items.append((tr("凭据", "Cookie"), .manual))
        return items
    }

    private func stopQrPoll() {
        qrPollTask?.cancel(); qrPollTask = nil
        qrImageData = nil; qrRefreshing = false; qrStatusText = ""; qrFailed = false; qrExpired = false
    }

    private func applyMode(_ next: Mode, for pf: SourceMeta) {
        isCookieFocused = false
        if next != .qr { stopQrPoll() }
        mode = next
        if next == .qr {
            startQrLogin(for: pf)
        } else if next == .manual {
            cookieInput = vipMap[pf.id]?.cookie ?? ""
        } else {
            #if os(iOS)
            webLoading = true; webError = nil
            #endif
        }
    }

    private func selectPlatform(_ pf: SourceMeta, initial: Bool = false) {
        guard initial || selectedID != pf.id else { return }
        stopQrPoll()
        selectedID = pf.id
        let nextMode: Mode
        if initial {
            let v = vipMap[pf.id]
            let needsLogin = !(v?.loggedIn ?? false) || v?.tokenState == .invalid
            nextMode = (needsLogin && pf.supportsQr) ? .qr : .manual
        } else {
            switch mode {
            case .qr: nextMode = pf.supportsQr ? .qr : .manual
            #if os(iOS)
            case .web: nextMode = pf.supportsWebLogin ? .web : .manual
            #endif
            case .manual: nextMode = .manual
            }
        }
        applyMode(nextMode, for: pf)
    }

    private func startQrLogin(for pf: SourceMeta) {
        qrPollTask?.cancel()
        let isRefresh = (qrImageData != nil), targetID = pf.id
        qrRefreshing = isRefresh; qrFailed = false; qrExpired = false
        if !isRefresh { qrStatusText = tr("正在获取二维码…", "Loading QR code…") }
        qrPollTask = Task {
            do {
                let started = try await state.startVipQr(platform: targetID)
                guard !Task.isCancelled, mode == .qr, selectedID == targetID else { return }
                qrImageData = started.imageData; qrRefreshing = false
                if isRefresh { state.showToast(tr("二维码已刷新", "QR refreshed")) }
                qrStatusText = tr("使用 \(pf.name) App 扫码并确认登录", "Scan with the \(pf.name) app and confirm")
                while !Task.isCancelled && mode == .qr && selectedID == targetID {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled, mode == .qr, selectedID == targetID,
                          let res = try? await state.pollVipQr(platform: targetID, id: started.id) else { continue }
                    guard !Task.isCancelled, mode == .qr, selectedID == targetID else { return }
                    switch res.status {
                    case "scanned": qrStatusText = tr("已扫码，请在其他设备上确认登录", "Scanned — confirm on your device")
                    case "expired": qrExpired = true; qrStatusText = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh"); return
                    case "failed":
                        qrFailed = true
                        qrStatusText = res.message.isEmpty ? tr("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") : res.message
                        return
                    case "ok":
                        applyMode(.manual, for: pf)
                        return
                    default: break
                    }
                }
            } catch {
                if !Task.isCancelled && mode == .qr && selectedID == targetID {
                    qrRefreshing = false; qrFailed = true; qrStatusText = error.localizedDescription
                }
            }
        }
    }

    public var body: some View {
        let map = vipMap
        #if os(iOS)
        let compact = isCompact || (horizontalSizeClass == .compact)
        #else
        let compact = isCompact
        #endif
        let hPad: CGFloat = compact ? 16 : 22
        Group {
            if state.features.readOnly {
                VStack(spacing: 0) {
                    #if os(iOS)
                    MuzikoModalHeader(title: tr("平台账号", "Accounts"), pal: pal, closeDisabled: isBusy, onClose: {
                        guard !isBusy else { return }; stopQrPoll(); onClose()
                    })
                    .padding(.horizontal, hPad).padding(.top, 18).padding(.bottom, 12)
                    #endif
                    VStack(alignment: .leading, spacing: 12) {
                        Text(tr("平台账号凭据由主用户统一管理，当前可查看登录状态", "Account cookies are managed by the primary user; view status here"))
                            .font(.system(size: 13)).foregroundStyle(pal.text2).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, hPad)
                        MuzikoAutoScroll {
                            VStack(spacing: 10) {
                                ForEach(activePlatforms, id: \.id) { pf in readOnlyRow(pf: pf, vip: map[pf.id]) }
                            }
                            .padding(.horizontal, hPad).padding(.bottom, 22)
                        }
                    }
                }
                #if os(macOS)
                .padding(.top, 14)
                .muzikoModalCard(pal: pal, state: state, fillHeight: false)
                #else
                .muzikoModalCard(pal: pal, state: state, fillHeight: true)
                #endif
            } else if let pf = currentPlatform {
                let tabs = authTabs(for: pf)
                MuzikoTabbedDialog(
                    tabs: activePlatforms.map { item in
                        let v = map[item.id], ok = v?.loggedIn ?? false
                        return MuzikoSegmentBar.Item(title: item.short, isActive: item.id == pf.id, dot: ok ? statusColor(v?.tokenState ?? .untested) : pal.text3.opacity(0.45), help: item.name) {
                            if !isBusy { selectPlatform(item) }
                        }
                    },
                    fallbackTitle: tr("平台账号", "Accounts"),
                    pal: pal, state: state,
                    tabHeight: tabHeight,
                    scrollPadding: hPad, tabsDisabled: isBusy, closeDisabled: isBusy,
                    onClose: { guard !isBusy else { return }; stopQrPoll(); onClose() }
                ) {
                    VStack(spacing: 12) {
                        statusActionBar(pf: pf, vip: map[pf.id], tabs: tabs)
                            .padding(.horizontal, hPad)
                            .zIndex(1)
                        authStage(pf: pf, hPad: hPad)
                    }
                    .padding(.bottom, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        #if os(iOS)
        .interactiveDismissDisabled(isBusy)
        #endif
        .onValueChange(of: isBusy) { onBusyChange?($0) }
        .onValueChange(of: state.vips) { updated in
            if let pf = currentPlatform, mode == .manual, cookieInput.isEmpty,
               let fresh = updated.first(where: { $0.platform == pf.id })?.cookie, !fresh.isEmpty { cookieInput = fresh }
        }
        .task {
            let hadVips = !state.vips.isEmpty
            if !hadVips { await state.refreshVips() }
            if !state.features.readOnly, selectedID.isEmpty {
                let map = vipMap
                let target = activePlatforms.first { map[$0.id]?.loggedIn == true && map[$0.id]?.tokenState == .invalid }
                    ?? activePlatforms.first { !(map[$0.id]?.loggedIn ?? false) }
                    ?? activePlatforms.first
                if let target { selectPlatform(target, initial: true) }
            }
            if hadVips { await state.refreshVips() }
        }
        .onDisappear { stopQrPoll() }
    }

    @ViewBuilder
    private func readOnlyRow(pf: SourceMeta, vip: VIPStatus?) -> some View {
        let loggedIn = vip?.loggedIn ?? false
        let st = vip?.tokenState ?? (loggedIn ? .untested : .none)
        let tint = statusColor(st)
        HStack(spacing: 10) {
            Circle().fill(loggedIn ? tint : pal.text3.opacity(0.45)).frame(width: 7, height: 7)
            Text(pf.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(pal.text)
            Text(loggedIn ? statusSummary(for: vip!, state: st) : tr("未登录 · 由主用户管理", "Not signed in · Managed by primary user"))
                .font(.system(size: 12.5, weight: loggedIn ? .medium : .regular))
                .foregroundStyle(loggedIn ? tint : pal.text3).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .muzikoInsetCard(pal: pal)
    }

    /// 单行状态条 + 退出按钮 + 偏好设置同款紧凑切换条（始终单行不换行，窄屏仅压缩左侧状态文本）
    @ViewBuilder
    private func statusActionBar(pf: SourceMeta, vip: VIPStatus?, tabs: [(title: String, target: Mode)]) -> some View {
        let loggedIn = vip?.loggedIn ?? false
        let st = vip?.tokenState ?? (loggedIn ? .untested : .none)
        let tint = statusColor(st)
        let text = loggedIn ? statusSummary(for: vip!, state: st) : tr("未登录", "Not signed in")

        HStack(spacing: 8) {
            Circle().fill(loggedIn ? tint : pal.text3.opacity(0.45)).frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 12.5, weight: loggedIn ? .medium : .regular))
                .foregroundStyle(loggedIn ? tint : pal.text3)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)
                #if os(macOS)
                .help(text)
                #endif
            if loggedIn {
                MuzikoBtn(tr("退出", "Sign out"), pal: pal, variant: .danger, size: .sm, loading: isDeleting) {
                    guard !isBusy else { return }
                    isDeleting = true
                    let targetID = pf.id
                    Task {
                        await state.deleteVip(platform: targetID)
                        isDeleting = false
                        if selectedID == targetID, !(vipMap[targetID]?.loggedIn ?? false) { cookieInput = "" }
                    }
                }
                .disabled(isBusy).fixedSize(horizontal: true, vertical: false)
            }
            if tabs.count > 1 {
                MuzikoSegmentBar(
                    items: tabs.map { t in (t.title, mode == t.target, { if !isBusy && mode != t.target { applyMode(t.target, for: pf) } }) },
                    pal: pal, style: .chip
                )
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .muzikoInsetCard(pal: pal)
    }

    @ViewBuilder
    private func authStage(pf: SourceMeta, hPad: CGFloat) -> some View {
        switch mode {
        case .qr:
            MuzikoQRStageView(imageData: qrImageData, refreshing: qrRefreshing, statusText: qrStatusText, failed: qrFailed, expired: qrExpired, cardSize: min(224, max(140, tabHeight - 140)), pal: pal) { startQrLogin(for: pf) }
                .padding(.horizontal, hPad).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        #if os(iOS)
        case .web:
            VStack(spacing: 0) {
                Rectangle().fill(pal.line).frame(height: 0.5)
                ZStack {
                    PlatformWebLoginView(
                        meta: pf, manualReadTick: webManualReadTick, reloadTick: webReloadTick,
                        onState: { webLoading = $0; webError = $1 },
                        onCaptured: { captured in
                            guard mode == .web, selectedID == pf.id else { return }
                            Task {
                                if await state.saveVip(platform: pf.id, cookie: captured, nickname: ""), selectedID == pf.id {
                                    applyMode(.manual, for: pf)
                                }
                            }
                        },
                        onManualNotReady: { state.showToast(tr("尚未检测到登录凭据，请先完成登录或改用输入凭据", "No Cookie detected yet — finish signing in or input Cookie")) }
                    ).id(pf.id)
                    if let err = webError {
                        VStack(spacing: 12) {
                            Text(err).font(.system(size: 13)).foregroundStyle(pal.text2).multilineTextAlignment(.center).padding(.horizontal, 24)
                            MuzikoBtn(tr("重试", "Retry"), pal: pal, variant: .primary, size: .md) { webError = nil; webLoading = true; webReloadTick += 1 }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(pal.card)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { if webLoading { MuzikoSweepBar(accent: pal.accent) } }
                Rectangle().fill(pal.line).frame(height: 0.5)
                HStack { Spacer(); MuzikoBtn(tr("我已登录", "Read Cookie"), pal: pal, variant: .primary, size: .md) { webManualReadTick += 1 } }
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
        #endif
        case .manual:
            VStack(alignment: .leading, spacing: 12) {
                if !pf.manualHint.isEmpty {
                    Text(pf.manualHint).font(.system(size: 12.5)).foregroundStyle(pal.text2).fixedSize(horizontal: false, vertical: true)
                }
                MuzikoTextEditorCard(text: $cookieInput, placeholder: tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL"), pal: pal, minHeight: 64, disabled: isBusy, focused: $isCookieFocused)
                let trimmedCookie = cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
                HStack(alignment: .center, spacing: 8) {
                    if let url = URL(string: pf.loginUrl), !pf.loginUrl.isEmpty {
                        MuzikoBtn(tr("打开官网", "Open Site"), pal: pal, variant: .secondary, size: .md, icon: "safari") { openURL(url) }
                    }
                    Spacer(minLength: 4)
                    MuzikoBtn(tr("保存", "Save"), pal: pal, variant: .primary, size: .md, loading: isSaving) {
                        let raw = trimmedCookie, targetID = pf.id
                        guard !raw.isEmpty, !isBusy else { return }
                        isCookieFocused = false; isSaving = true
                        Task {
                            let ok = await state.saveVip(platform: targetID, cookie: raw, nickname: "")
                            isSaving = false
                            if ok && selectedID == targetID { cookieInput = state.vips.first(where: { $0.platform == targetID })?.cookie ?? raw }
                        }
                    }.disabled(isBusy || trimmedCookie.isEmpty)
                }.padding(.top, 2)
            }
            .padding(.horizontal, hPad).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func statusSummary(for vip: VIPStatus, state: VIPTokenState) -> String {
        let tag = state == .invalid ? tr("已失效", "Expired") : (state == .untested ? tr("待验证", "Unverified") : (vip.nickname.isEmpty && vip.vipLabel.isEmpty ? tr("已登录", "Signed in") : ""))
        return [vip.nickname, vip.vipLabel, tag, vip.tokenReason].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func statusColor(_ st: VIPTokenState) -> Color {
        let dark = pal.theme.isDark
        switch st {
        case .none: return pal.text3
        case .untested: return dark ? Color(red: 0.376, green: 0.647, blue: 0.980) : Color(red: 0.114, green: 0.306, blue: 0.847)
        case .valid:    return dark ? Color(red: 0.290, green: 0.871, blue: 0.502) : Color(red: 0.082, green: 0.502, blue: 0.239)
        case .invalid:  return pal.danger
        }
    }
}

#if os(iOS)
private let muzikoDesktopWebUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"

private final class PlatformWebLoginCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    let meta: SourceMeta
    let onState: (Bool, String?) -> Void
    let onCaptured: (String) -> Void
    let onManualNotReady: () -> Void
    var lastManualTick: Int = 0
    var lastReloadTick: Int = 0
    private let rootDomain: String
    private var captured = false
    private weak var webView: WKWebView?
    private nonisolated(unsafe) var timer: Timer?

    init(meta: SourceMeta, onState: @escaping (Bool, String?) -> Void, onCaptured: @escaping (String) -> Void, onManualNotReady: @escaping () -> Void) {
        self.meta = meta
        self.onState = onState
        self.onCaptured = onCaptured
        self.onManualNotReady = onManualNotReady
        self.rootDomain = Self.extractRootDomain(meta.loginUrl)
    }

    deinit { timer?.invalidate() }
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCookies(manual: false) }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onState(true, nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onState(false, nil)
        checkCookies(manual: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavError(error)
    }

    private func handleNavError(_ error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
        onState(false, error.localizedDescription)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil || !(navigationAction.targetFrame?.isMainFrame ?? true) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let scheme = navigationAction.request.url?.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func checkCookies(manual: Bool) {
        guard !captured, let webView else { return }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.captured else { return }
            var map: [String: String] = [:]
            for c in cookies where !c.value.isEmpty {
                if !self.rootDomain.isEmpty {
                    let dom = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    guard dom == self.rootDomain || dom.hasSuffix("." + self.rootDomain) else { continue }
                }
                map[c.name] = c.value
            }
            // 兼容酷狗复合 Cookie KuGoo=KugooID=...&t=...
            if let kg = map["KuGoo"], !kg.isEmpty, (map["userid"] ?? "").isEmpty || (map["token"] ?? "").isEmpty {
                for part in kg.split(separator: "&") {
                    let kv = part.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let k = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = kv[1].trimmingCharacters(in: .whitespaces)
                    guard !v.isEmpty else { continue }
                    if (k == "kugooid" || k == "userid") && (map["userid"] ?? "").isEmpty { map["userid"] = v }
                    if (k == "t" || k == "token") && (map["token"] ?? "").isEmpty { map["token"] = v }
                }
            }
            let ready: Bool
            if !self.meta.loginNeed.isEmpty {
                ready = self.meta.loginNeed.allSatisfy { expr in
                    expr.split(separator: "|").contains { part in
                        !(map[part.trimmingCharacters(in: .whitespaces)] ?? "").isEmpty
                    }
                }
            } else if !self.meta.loginKeys.isEmpty {
                ready = self.meta.loginKeys.contains { !(map[$0] ?? "").isEmpty }
            } else {
                ready = false
            }
            guard ready else {
                if manual {
                    DispatchQueue.main.async { self.onManualNotReady() }
                }
                return
            }
            let pairs: [String]
            if !self.meta.loginKeys.isEmpty {
                pairs = self.meta.loginKeys.compactMap { k in
                    guard let v = map[k], !v.isEmpty else { return nil }
                    return "\(k)=\(v)"
                }
            } else {
                pairs = map.map { "\($0.key)=\($0.value)" }
            }
            guard !pairs.isEmpty else {
                if manual {
                    DispatchQueue.main.async { self.onManualNotReady() }
                }
                return
            }
            self.captured = true
            DispatchQueue.main.async {
                self.timer?.invalidate()
                self.timer = nil
                self.onCaptured(pairs.joined(separator: "; "))
            }
        }
    }

    private static func extractRootDomain(_ rawURL: String) -> String {
        guard let host = URL(string: rawURL)?.host?.lowercased() else { return "" }
        let parts = host.split(separator: ".")
        guard parts.count >= 2 else { return host }
        return parts.suffix(2).joined(separator: ".")
    }
}

@MainActor
private func makePlatformLoginWebView(meta: SourceMeta, coordinator: PlatformWebLoginCoordinator) -> WKWebView {
    let useMobile = !meta.mobileUrl.isEmpty
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    cfg.defaultWebpagePreferences.preferredContentMode = useMobile ? .mobile : .desktop
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
    let wv = WKWebView(frame: .zero, configuration: cfg)
    if !useMobile {
        wv.customUserAgent = muzikoDesktopWebUA
    }
    coordinator.attach(wv)
    let target = useMobile ? meta.mobileUrl : meta.loginUrl
    if let url = URL(string: target) {
        wv.load(URLRequest(url: url))
    }
    return wv
}

private struct PlatformWebLoginView: UIViewRepresentable {
    let meta: SourceMeta
    let manualReadTick: Int
    let reloadTick: Int
    let onState: (Bool, String?) -> Void
    let onCaptured: (String) -> Void
    let onManualNotReady: () -> Void

    func makeCoordinator() -> PlatformWebLoginCoordinator {
        let c = PlatformWebLoginCoordinator(meta: meta, onState: onState, onCaptured: onCaptured, onManualNotReady: onManualNotReady)
        c.lastManualTick = manualReadTick
        c.lastReloadTick = reloadTick
        return c
    }
    func makeUIView(context: Context) -> WKWebView {
        makePlatformLoginWebView(meta: meta, coordinator: context.coordinator)
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastManualTick != manualReadTick {
            context.coordinator.lastManualTick = manualReadTick
            context.coordinator.checkCookies(manual: true)
        }
        if context.coordinator.lastReloadTick != reloadTick {
            context.coordinator.lastReloadTick = reloadTick
            if uiView.url != nil { uiView.reload() }
            else if let url = URL(string: meta.mobileUrl.isEmpty ? meta.loginUrl : meta.mobileUrl) { uiView.load(URLRequest(url: url)) }
        }
    }
    static func dismantleUIView(_ uiView: WKWebView, coordinator: PlatformWebLoginCoordinator) { coordinator.stop() }
}
#endif



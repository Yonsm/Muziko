import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
import SafariServices
#endif

/// 与网页版 #coreModal 全面对标的纯原生「设置 / 关于」弹窗：
/// - 题头：左侧三音符品牌标 + 众乐乐 + 独乐乐 · 不如众乐乐，右侧关闭钮
/// - 应用设置：界面主题、用户数据（清除 迁移）、核心服务（内置服务 / 远程地址 + 切换）、（远程时）服务代理（开 | 关）
/// - 应用信息：程序版本、构建时间、产品主页、代码仓库
/// - 服务信息：单行 3 项（曲库 / 播客 / 电台、收藏 / 歌单 / 历史、1 分钟刷新的运行时长）
public struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var containerWidth: CGFloat = 0
    #elseif os(macOS)
    @State private var headerHeight: CGFloat = 70
    @State private var contentHeight: CGFloat = 700
    #endif
    @State private var showSwitchCoreSheet: Bool = false
    @State private var showClearDataConfirm: Bool = false
    @State private var showVIPSheet: Bool = false
    @State private var transferTarget: TransferKindTarget? = nil
    @State private var showSourcesSheet: Bool = false

    private let onClose: (() -> Void)?
    private let onPickMusicFolder: (() -> Void)?

    public init(
        onClose: (() -> Void)? = nil,
        onPickMusicFolder: (() -> Void)? = nil
    ) {
        self.onClose = onClose
        self.onPickMusicFolder = onPickMusicFolder
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    private var isCompactWidth: Bool {
        #if os(iOS)
        if containerWidth > 0 { return containerWidth < 500 }
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    private var appVersionText: String {
        if !state.features.version.isEmpty {
            return state.features.version
        }
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !v.isEmpty {
            return v
        }
        return "—"
    }

    private var buildTimeText: String {
        if !state.features.buildTime.isEmpty && state.features.buildTime != "dev" {
            return state.features.buildTime
        }
        if let bt = Bundle.main.object(forInfoDictionaryKey: "MuzikoBuildTime") as? String, !bt.isEmpty {
            return bt
        }
        return "—"
    }

    private func formatUptime(_ sec: Int) -> String {
        let m = max(0, sec) / 60
        if m < 1 { return tr("< 1 分钟", "< 1m") }
        if m < 60 { return "\(m)" + tr(" 分钟", "m") }
        let h = m / 60
        if h < 24 { return "\(h)" + tr(" 小时 ", "h ") + "\(m % 60)" + tr(" 分", "m") }
        return "\(h / 24)" + tr(" 天 ", "d ") + "\(h % 24)" + tr(" 小时", "h")
    }
    private var homepageURL: URL {
        (Bundle.main.object(forInfoDictionaryKey: "MuzikoHomepageURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://muziko.me")!
    }
    private var repoURL: URL {
        (Bundle.main.object(forInfoDictionaryKey: "MuzikoRepoURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/Yonsm/Muziko")!
    }

    public var body: some View {
        let hPad: CGFloat = isCompactWidth ? 16 : 22
        VStack(spacing: 0) {
            MuzikoModalHeader(title: tr("偏好设置", "Settings"), pal: pal, onClose: onClose)
                .padding(.horizontal, hPad)
                .padding(.top, 18)
                .padding(.bottom, 14)
                #if os(macOS)
                .muzikoMeasureHeight($headerHeight)
                #endif
                .zIndex(10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    appSettingsSection
                    aboutInfoSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, hPad)
                .padding(.bottom, 22)
                #if os(macOS)
                .muzikoMeasureHeight($contentHeight)
                #endif
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { containerWidth = geo.size.width }
                    .onValueChange(of: geo.size.width) { newW in
                        if abs(newW - containerWidth) > 1 { containerWidth = newW }
                    }
            }
        )
        #endif
        #if os(macOS)
        .muzikoSheetFrame(idealWidth: 600, idealHeight: ceil(headerHeight + contentHeight))
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            state.activeTheme.applySystemAppearance()
        }
        .sheet(isPresented: $showSwitchCoreSheet) {
            SwitchRemoteCoreSheet(
                initialURL: state.features.remoteURL,
                onSuccess: {
                    showSwitchCoreSheet = false
                },
                onClose: { showSwitchCoreSheet = false }
            )
            .environmentObject(state)
        }
        .sheet(isPresented: $showSourcesSheet) {
            SourcesManageSheet { showSourcesSheet = false }
                .environmentObject(state)
        }
        .sheet(isPresented: $showVIPSheet) {
            AppleVIPSheet(onClose: { showVIPSheet = false })
                .environmentObject(state)
                .environmentObject(player)
        }
        .sheet(item: $transferTarget) { target in
            DataTransferSheet(kind: target.kind, initialTab: .qr) { transferTarget = nil }
                .environmentObject(state)
        }
        .alert(tr("清除数据", "Clear Data"), isPresented: $showClearDataConfirm) {
            Button(tr("清空", "Clear"), role: .destructive) {
                Task { await state.clearAllPersonalData() }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("将清空本机的全部收藏、播放历史、自建歌单、播放进度与设置（不影响会员凭据与本地曲库文件）。是否继续？", "This will clear all local favorites, history, playlists, progress, and settings (VIP credentials and local audio files are kept). Continue?"))
        }
    }

    // MARK: - Section 1: 应用设置

    private var appSettingsSection: some View {
        let vipMetas = state.features.vipSourceMetas
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("应用设置", "Settings"))
            VStack(spacing: 0) {
                kvRow(tr("界面主题", "Theme"), first: true) {
                    MuzikoThemeDotsView(
                        themeRaw: Binding(get: { state.themeRaw }, set: { state.setTheme($0) }),
                        palette: pal
                    )
                }
                kvRow(tr("播放音质", "Quality")) {
                    HStack(spacing: 2) {
                        ForEach(AudioQuality.allCases) { q in
                            let active = (player.audioQuality == q)
                            Button {
                                player.audioQuality = q
                                state.showToast(tr("音质已切换：\(q.label)", "Quality: \(q.label)"))
                            } label: {
                                Text(q.label)
                                    .font(.system(size: MuzikoBtnSize.sm.fontSize, weight: .medium))
                                    .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 11)
                                    .frame(height: MuzikoBtnSize.sm.height - 6)
                                    .background(active ? pal.chipActiveBg : Color.clear, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.muzikoPlain)
                        }
                    }
                    .padding(3)
                    .frame(height: MuzikoBtnSize.sm.height)
                    .background(pal.card, in: Capsule())
                    .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                }
                kvRow(tr("动态音源", "Sources")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("管理", "Manage"), icon: "slider.horizontal.3") { showSourcesSheet = true }
                            .disabled(state.features.readOnly)
                        settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { transferTarget = TransferKindTarget(kind: "sources") }
                            .disabled(state.features.readOnly)
                    }
                }
                if !vipMetas.isEmpty {
                    kvRow(tr("平台账号", "Accounts")) {
                        HStack(spacing: 6) {
                            settingActionPill(state.features.readOnly ? tr("查看", "View") : tr("管理", "Manage"), icon: "person") { showVIPSheet = true }
                            settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { transferTarget = TransferKindTarget(kind: "vip") }
                                .disabled(state.features.readOnly)
                        }
                    }
                }
                kvRow(tr("用户数据", "User Data")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("清除", "Clear"), icon: "trash", destructive: true) { showClearDataConfirm = true }
                        settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { transferTarget = TransferKindTarget(kind: "user") }
                    }
                }
                kvRow(tr("核心服务", "Core Service")) {
                    HStack(spacing: isCompactWidth ? 6 : 8) {
                        if state.features.isRemote {
                            remoteAddressLabel
                                .layoutPriority(-1)
                            if !state.features.remoteError.isEmpty {
                                Text(tr("未连接", "Offline"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(pal.danger)
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                                    .background(pal.danger.opacity(0.1), in: Capsule())
                                    .fixedSize(horizontal: true, vertical: false)
                            } else if state.features.readOnly {
                                Text(tr("只读", "Read-only"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(pal.text2)
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                                    .background(pal.card, in: Capsule())
                                    .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        } else {
                            Text(tr("内置核心", "Built-in"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(pal.text)
                        }
                        settingActionPill(tr("切换", "Switch"), icon: "arrow.left.arrow.right") {
                            showSwitchCoreSheet = true
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                if state.features.isRemote {
                    kvRow(tr("服务代理", "Server Proxy")) {
                        let on = player.forceProxy
                        MuzikoBtn(on ? tr("开启", "On") : tr("关闭", "Off"), pal: pal, variant: .proxy, size: .sm, active: on) {
                            state.setForceProxy(!on)
                        }
                    }
                }
                #if os(macOS) || os(iOS)
                if !state.features.isRemote, let onPickMusicFolder {
                    kvRow(tr("曲库目录", "Music Folder")) {
                        let curDir = state.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : state.config.localMusicDir
                        HStack(spacing: 8) {
                            Text(curDir)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(pal.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .layoutPriority(-1)
                            #if os(macOS)
                            let actionTitle = tr("切换", "Switch")
                            let actionIcon = "folder"
                            #else
                            let actionTitle = tr("导入", "Import")
                            let actionIcon = "square.and.arrow.down"
                            #endif
                            settingActionPill(actionTitle, icon: actionIcon, action: onPickMusicFolder)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
        }
    }

    // MARK: - Section 2: 应用信息 (Web #aboutInfoCard)

    private var aboutInfoSection: some View {
        let localNum = state.localTotal > 0 ? state.localTotal : state.features.libraryCount
        let podNum = max(state.podcastFeeds.count, state.features.podcastCount)
        let radioNum = max(state.radios.count, state.features.radioCount)
        let now = Date()
        let elapsed = state.features.isRemote
            ? state.features.uptimeSec + max(0, Int(now.timeIntervalSince(state.featuresFetchedAt)))
            : max(0, Int(now.timeIntervalSince(state.launchedAt)))
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("应用信息", "App Info"))
            VStack(spacing: 0) {
                kvRow(tr("程序版本", "Version"), first: true) {
                    Text(appVersionText)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("构建时间", "Build Time")) {
                    Text(buildTimeText)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("产品主页", "Homepage")) {
                    #if os(tvOS)
                    Text("muziko.me")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #else
                    Link("muziko.me ↗", destination: homepageURL)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #endif
                }
                kvRow(tr("代码仓库", "Code")) {
                    #if os(tvOS)
                    Text("github.com/Yonsm/Muziko")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #else
                    Link("github.com/Yonsm/Muziko ↗", destination: repoURL)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #endif
                }
                kvRow(tr("曲库 / 播客 / 电台", "Lib / Pod / Radio")) {
                    Text("\(localNum) / \(podNum) / \(radioNum)")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("收藏 / 歌单 / 历史", "Fav / List / Hist")) {
                    Text("\(state.favorites.count) / \(state.playlists.count) / \(state.history.count)")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("运行时长", "Uptime")) {
                    Text(formatUptime(elapsed))
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
        }
    }

    // MARK: - Helpers

    private struct TransferKindTarget: Identifiable {
        let id: String
        var kind: String { id }
        init(kind: String) { self.id = kind }
    }

    private func settingActionPill(_ title: String, icon: String? = nil, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: destructive ? .danger : .secondary, size: .sm, icon: icon, action: action)
    }


    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(pal.text3)
    }

    private func kvRow<Content: View>(_ label: String, first: Bool = false, @ViewBuilder value: () -> Content) -> some View {
        VStack(spacing: 0) {
            if !first {
                Rectangle()
                    .fill(pal.line)
                    .frame(height: 0.75)
            }
            HStack(spacing: 10) {
                Text(label)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                value()
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var remoteAddressLabel: some View {
        let addr = state.features.remoteURL
        #if os(tvOS)
        Text(addr.isEmpty ? tr("远程服务", "Remote") : addr)
            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
            .foregroundStyle(pal.accent)
            .lineLimit(1)
            .truncationMode(.middle)
        #else
        if !addr.isEmpty {
            Button {
                copyToClipboard(addr)
                state.showToast(tr("已复制", "Copied"))
            } label: {
                Text(addr)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(pal.accent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .help(tr("点击复制", "Click to copy"))
            #endif
        } else {
            Text(tr("远程服务", "Remote"))
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        #endif
    }
}

/// 统一风格的切换核心服务弹窗（支持直连远程服务、带账密地址、连接状态反馈与行内报错，留空即切回内置核心）。
struct SwitchRemoteCoreSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    let onSuccess: () -> Void
    let onClose: () -> Void

    @State private var urlInput: String
    @State private var isConnecting: Bool = false
    @State private var showSpinner: Bool = false
    @State private var spinnerTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil
    @FocusState private var isFieldFocused: Bool

    init(
        initialURL: String,
        onSuccess: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onSuccess = onSuccess
        self.onClose = onClose
        _urlInput = State(initialValue: initialURL)
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    var body: some View {
        let isBuiltIn = urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            MuzikoModalHeader(title: tr("切换核心服务", "Switch Core Service"), pal: pal)

            Text(tr("输入远程服务地址；留空切回内置核心", "Enter remote server URL; leave blank for built-in core"))
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("[http://]host:port[/token]", text: $urlInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .focused($isFieldFocused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    #endif
                    .onSubmit { submit(url: urlInput) }

                let showClear = !urlInput.isEmpty
                Button {
                    guard !isConnecting else { return }
                    urlInput = ""
                    errorMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(pal.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.muzikoPlain)
                .opacity(showClear ? 1 : 0)
                .allowsHitTesting(showClear && !isConnecting)
                .accessibilityHidden(!showClear)
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .allowsHitTesting(!isConnecting)
            .simultaneousGesture(TapGesture().onEnded {
                if !isConnecting { isFieldFocused = true }
            })

            HStack(spacing: 12) {
                Group {
                    if showSpinner {
                        Text(isBuiltIn
                             ? tr("正在切回内置核心…", "Switching to built-in…")
                             : tr("正在检查连接…", "Checking connection…"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(pal.text2)
                            .lineLimit(2)
                    } else if let err = errorMessage, !err.isEmpty {
                        HStack(alignment: .center, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(pal.danger)
                            Text(err)
                                .font(.system(size: 12.5))
                                .foregroundStyle(pal.danger)
                                .lineLimit(2)
                                .truncationMode(.tail)
                        }
                        #if os(macOS)
                        .help(err)
                        #endif
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .leading)
                .transaction { $0.animation = nil }

                HStack(spacing: 8) {
                    MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md) {
                        if !isConnecting { onClose() }
                    }

                    MuzikoBtn(
                        isBuiltIn ? tr("使用内置", "Use Built-in") : tr("连接远程", "Connect Remote"),
                        pal: pal, variant: .primary, size: .md, loading: showSpinner
                    ) { submit(url: urlInput) }
                }
                .fixedSize(horizontal: true, vertical: false)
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
        .muzikoSheetFrame(idealWidth: 460)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        #if os(iOS)
        .presentationDetents([.height(235), .medium])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(isConnecting)
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            guard urlInput.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if urlInput.isEmpty { isFieldFocused = true }
            }
        }
        .onDisappear {
            spinnerTask?.cancel()
            spinnerTask = nil
        }
    }

    private func submit(url: String) {
        guard !isConnecting else { return }
        let target = url
        isConnecting = true
        spinnerTask?.cancel()
        spinnerTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, isConnecting else { return }
            errorMessage = nil
            showSpinner = true
        }
        Task {
            let err = await state.applyRemoteServer(url: target)
            spinnerTask?.cancel()
            spinnerTask = nil
            showSpinner = false
            isConnecting = false
            if let err {
                errorMessage = err
            } else {
                errorMessage = nil
                onSuccess()
            }
        }
    }
}

private struct SourcesManageSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    let onClose: () -> Void
    @State private var editMode = false
    @State private var rows: [MuzikoClient.SourceRow] = []
    @State private var jsonText = ""
    @State private var tianshu = ""
    @State private var errText: String? = nil
    @State private var isSaving = false
    private var pal: WebPalette { state.palette(for: colorScheme) }
    private func load() {
        Task {
            do { let r = try await state.manageSources(); rows = r.rows; jsonText = r.json; tianshu = r.tianshu }
            catch { errText = error.localizedDescription }
        }
    }
    private func save() {
        guard !isSaving else { return }
        isSaving = true; errText = nil
        let off: String? = editMode ? nil : rows.filter { !$0.on }.map(\.id).joined(separator: ",")
        Task {
            defer { isSaving = false }
            let raw = editMode ? (jsonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : jsonText) : ""
            do { _ = try await state.manageSources(off: off, raw: raw); onClose() }
            catch { errText = error.localizedDescription }
        }
    }
    var body: some View {
        let offs = rows.filter { !$0.on }.map { $0.id + "." }
        let visible = rows.indices.filter { i in !offs.contains { rows[i].id.hasPrefix($0) } }
        VStack(alignment: .leading, spacing: 12) {
            MuzikoModalHeader(title: tr("动态音源", "Sources"), pal: pal, onClose: onClose)
            if let errText { Text(errText).font(.system(size: 12)).foregroundStyle(pal.danger) }
            Group {
                if editMode {
                    #if os(tvOS)
                    TextField("{}", text: $jsonText).textFieldStyle(.plain)
                    #else
                    TextEditor(text: $jsonText).font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text)
                        .scrollContentBackground(.hidden).padding(6)
                        .background(pal.bg, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(pal.line, lineWidth: 1))
                    #endif
                } else {
                    ScrollView {
                        if !visible.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(visible.enumerated()), id: \.element) { pos, idx in
                                    if pos > 0 { Rectangle().fill(pal.line).frame(height: 0.75) }
                                    HStack(spacing: 10) {
                                        Text(rows[idx].label).font(.system(size: 13)).foregroundStyle(pal.text).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture { rows[idx].on.toggle() }
                                        #if os(tvOS)
                                        Toggle(rows[idx].label, isOn: $rows[idx].on)
                                        #else
                                        Toggle("", isOn: $rows[idx].on).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                        #endif
                                    }.padding(.vertical, 7)
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                        }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            HStack(spacing: 8) {
                #if !os(tvOS)
                MuzikoBtn(tr("复制天书", "Copy Tianshu"), pal: pal, variant: .secondary, size: .sm) {
                    copyToClipboard(tianshu.isEmpty ? "{}" : tianshu); state.showToast(tr("已复制", "Copied"))
                }
                #endif
                Spacer()
                MuzikoBtn(editMode ? tr("开关", "Switches") : tr("编辑", "Edit"), pal: pal, variant: .secondary, size: .sm) { editMode.toggle() }
                MuzikoBtn(tr("保存", "Save"), pal: pal, variant: .primary, size: .sm, loading: isSaving, action: save)
            }
        }
        .padding(18)
        #if os(macOS)
        .muzikoSheetFrame(idealWidth: 580, idealHeight: 560).background(pal.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme).tint(pal.accent)
        .onAppear(perform: load)
    }
}

/// 跨 Apple 端统一数据迁移弹窗（用户数据 / 平台账号 / 动态音源：文本天书 + 局域网双向二维码）
struct DataTransferSheet: View {
    enum Tab: Equatable { case text, qr }

    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    let kind: String
    let onImported: (() -> Void)?
    let onClose: () -> Void

    @State private var tab: Tab
    @State private var inputText: String = ""
    @State private var textError: String? = nil
    @State private var isImporting: Bool = false
    @State private var isCopying: Bool = false

    @State private var sessionID: String = ""
    @State private var qrImageData: Data? = nil
    @State private var qrRefreshing: Bool = false
    @State private var hasLan: Bool = true
    @State private var localUrl: String = ""
    @State private var qrStatusText: String = ""
    @State private var qrFailed: Bool = false
    @State private var pollTask: Task<Void, Never>? = nil
    #if os(iOS)
    @State private var safariItem: IdentifiableURL? = nil
    #endif

    init(kind: String, initialTab: Tab = .qr, onImported: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.kind = kind
        self.onImported = onImported
        self.onClose = onClose
        #if os(tvOS)
        _tab = State(initialValue: .qr)
        #else
        _tab = State(initialValue: initialTab)
        #endif
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    private var kindLabel: String {
        switch kind {
        case "vip": return tr("平台账号", "Platform Accounts")
        case "sources": return tr("动态音源", "Dynamic Sources")
        default: return tr("用户数据", "User Data")
        }
    }

    private var textHint: String {
        switch kind {
        case "vip":
            return tr("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste Tianshu / JSON below (contains login credentials)")
        case "sources":
            return tr("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON below")
        default:
            return tr("复制用户数据天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy user data Tianshu to another device, or paste Tianshu / JSON below")
        }
    }

    private func switchTab(_ next: Tab) {
        guard tab != next else { return }
        tab = next
        if next == .qr {
            startQR()
        } else {
            stopQR()
        }
    }

    private func stopQR() {
        pollTask?.cancel()
        pollTask = nil
        let sid = sessionID
        sessionID = ""
        qrRefreshing = false
        if !sid.isEmpty {
            Task { await state.transferStop(id: sid) }
        }
    }

    private func startQR() {
        pollTask?.cancel()
        pollTask = nil
        let oldID = sessionID
        let isRefresh = (qrImageData != nil)
        qrFailed = false
        if isRefresh {
            qrRefreshing = true
        } else {
            qrStatusText = tr("正在准备局域网传输…", "Starting local transfer…")
        }
        pollTask = Task {
            if !oldID.isEmpty {
                await state.transferStop(id: oldID)
            }
            if Task.isCancelled { return }
            do {
                let res = try await state.transferStart(kind: kind)
                if Task.isCancelled {
                    await state.transferStop(id: res.id)
                    return
                }
                sessionID = res.id
                hasLan = res.hasLan
                localUrl = res.localUrl
                let b64 = res.qrPng.components(separatedBy: ",").last ?? res.qrPng
                qrImageData = b64.isEmpty ? nil : Data(base64Encoded: b64)
                qrRefreshing = false
                if isRefresh { state.showToast(tr("二维码已刷新", "QR refreshed")) }
                qrStatusText = res.hasLan
                    ? tr("其他设备扫码，可导出或导入「\(kindLabel)」", "Scan on another device to transfer \(kindLabel)")
                    : tr("未检测到局域网，可点击下方浏览器打开", "No LAN detected — open in browser below")

                while !Task.isCancelled && tab == .qr && sessionID == res.id {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled || tab != .qr || sessionID != res.id { return }
                    guard let st = try? await state.transferPoll(id: res.id) else { continue }
                    if Task.isCancelled || tab != .qr || sessionID != res.id { return }
                    if st.received {
                        sessionID = ""
                        await state.transferStop(id: res.id)
                        await state.applyTransferImported(kind: st.kind.isEmpty ? kind : st.kind, health: st.health, vips: st.vips)
                        onImported?()
                        onClose()
                        return
                    }
                    if st.status == "expired" {
                        sessionID = ""
                        qrStatusText = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh")
                        return
                    }
                }
            } catch {
                if !Task.isCancelled {
                    qrRefreshing = false
                    qrFailed = true
                    qrStatusText = error.localizedDescription
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            MuzikoModalHeader(pal: pal, onClose: onClose) {
                #if os(tvOS)
                Text(tr("数据迁移", "Data Transfer"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                #else
                MuzikoSegmentBar(items: [
                    (tr("扫码", "Scan"), tab == .qr, { switchTab(.qr) }),
                    (tr("天书", "Tianshu"), tab == .text, { switchTab(.text) })
                ], pal: pal)
                #endif
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if tab == .text {
                textBody
            } else {
                qrBody
            }
        }
        #if os(macOS)
        .muzikoSheetFrame(idealWidth: 500, idealHeight: 460)
        .background(pal.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            if tab == .qr { startQR() }
        }
        .onDisappear { stopQR() }
        #if os(iOS)
        .sheet(item: $safariItem) { item in
            SafariSheetView(url: item.url)
                .ignoresSafeArea()
        }
        #endif
    }

    private var textBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(textHint)
                .font(.system(size: 12.5))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            if let textError, !textError.isEmpty {
                Text(textError)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.danger)
            }

            #if os(tvOS)
            TextField(tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import"), text: $inputText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(4...7)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(pal.text)
                .padding(12)
                .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
            #else
            ZStack(alignment: .topLeading) {
                if inputText.isEmpty {
                    Text(tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import"))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(pal.text3)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $inputText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(pal.text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
            }
            .frame(minHeight: 120, maxHeight: .infinity)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
            #endif

            HStack(spacing: 8) {
                #if !os(tvOS)
                MuzikoBtn(tr("复制天书", "Copy Tianshu"), pal: pal, variant: .secondary, size: .md, loading: isCopying) {
                    guard !isCopying else { return }
                    isCopying = true
                    textError = nil
                    Task {
                        defer { isCopying = false }
                        do {
                            let res = try await state.transferExport(kind: kind)
                            if res.empty || res.tianshu.isEmpty {
                                state.showToast(tr("当前暂无可导出内容", "Nothing to export"), isError: true)
                            } else {
                                copyToClipboard(res.tianshu)
                                state.showToast(tr("已复制天书", "Tianshu copied"))
                            }
                        } catch {
                            textError = error.localizedDescription
                        }
                    }
                }
                #endif
                Spacer(minLength: 4)
                MuzikoBtn(tr("导入", "Import"), pal: pal, variant: .primary, size: .md, loading: isImporting) {
                    let raw = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty, !isImporting else { return }
                    isImporting = true
                    textError = nil
                    Task {
                        defer { isImporting = false }
                        do {
                            try await state.transferImport(kind: kind, text: raw)
                            onImported?()
                            onClose()
                        } catch {
                            textError = error.localizedDescription
                        }
                    }
                }
                .disabled(isImporting || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var qrBody: some View {
        VStack(spacing: 12) {
            MuzikoQRStageView(imageData: qrImageData, refreshing: qrRefreshing, statusText: qrStatusText, failed: qrFailed, showStage: hasLan, pal: pal) { startQR() }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                #if os(iOS)
                if let url = URL(string: localUrl), !localUrl.isEmpty {
                    MuzikoBtn(tr("浏览器打开", "Open in Browser"), pal: pal, variant: .secondary, size: .md, icon: "safari") {
                        safariItem = IdentifiableURL(url: url)
                    }
                }
                #elseif os(macOS)
                if let url = URL(string: localUrl), !localUrl.isEmpty {
                    MuzikoBtn(tr("浏览器打开", "Open in Browser"), pal: pal, variant: .secondary, size: .md, icon: "safari") {
                        NSWorkspace.shared.open(url)
                    }
                }
                #elseif os(tvOS)
                MuzikoBtn(tr("刷新", "Refresh"), pal: pal, variant: .secondary, size: .md) {
                    startQR()
                }
                #endif
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 账号登录与数据迁移共用的二维码展示区与状态条（统一尺寸、点击刷新与报错样式）。
struct MuzikoQRStageView: View {
    let imageData: Data?
    let refreshing: Bool
    let statusText: String
    let failed: Bool
    var showStage: Bool = true
    let pal: WebPalette
    let onRefresh: () -> Void

    var body: some View {
        Group {
            if showStage {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 256, height: 256)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    if let data = imageData, !data.isEmpty {
                        #if os(macOS)
                        if let img = NSImage(data: data) {
                            Image(nsImage: img).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 232, height: 232)
                                .opacity(refreshing ? 0.35 : 1)
                        }
                        #else
                        if let img = UIImage(data: data) {
                            Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 232, height: 232)
                                .opacity(refreshing ? 0.35 : 1)
                        }
                        #endif
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { onRefresh() }
                #if os(macOS)
                .help(tr("点击刷新二维码", "Click to refresh QR"))
                #endif
            } else {
                Spacer(minLength: 24)
            }

            if failed {
                Label(statusText, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(pal.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(pal.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(statusText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

#if os(iOS)
private struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
#endif

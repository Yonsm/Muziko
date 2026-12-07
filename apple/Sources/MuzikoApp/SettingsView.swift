import SwiftUI
import MuzikoCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// 与网页版 #coreModal 全面对标的纯原生「设置 / 关于」弹窗：
/// - 题头：左侧三音符品牌标 + 众乐乐 + 独乐乐 · 不如众乐乐，右侧关闭钮
/// - 应用设置：界面主题、用户数据（清除 导入 导出）、核心服务（内置服务 / 远程地址 + 切换）、（远程时）服务代理（开 | 关）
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
    @State private var showImportConfirm: Bool = false
    @State private var showExportConfirm: Bool = false
    @State private var showSourcesSheet: Bool = false
    @State private var sourcesEditMode: Bool = false

    private let onClose: (() -> Void)?
    private let onExportData: (() -> Void)?
    private let onImportData: (() -> Void)?
    private let onPickMusicFolder: (() -> Void)?

    public init(
        onClose: (() -> Void)? = nil,
        onExportData: (() -> Void)? = nil,
        onImportData: (() -> Void)? = nil,
        onPickMusicFolder: (() -> Void)? = nil
    ) {
        self.onClose = onClose
        self.onExportData = onExportData
        self.onImportData = onImportData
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
                    aboutInfoSection
                    appSettingsSection
                    serviceStatusSection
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
            SourcesManageSheet(editMode: $sourcesEditMode) { showSourcesSheet = false }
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
        .alert(tr("导入数据", "Import Data"), isPresented: $showImportConfirm) {
            Button(tr("选择备份文件", "Choose Backup")) { onImportData?() }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("导入将覆盖本机当前的收藏、历史、自建歌单、播放进度与设置，并导入其中的会员登录凭据（如有）。是否继续？", "Importing will overwrite local data and import VIP login credentials if present. Continue?"))
        }
        .alert(tr("导出数据", "Export Data"), isPresented: $showExportConfirm) {
            Button(tr("导出", "Export")) { onExportData?() }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("备份将包含收藏、歌单、历史、设置与会员登录凭据（含登录凭据，请勿分享给他人）。是否继续？", "Export includes VIP login credentials (do not share). Continue?"))
        }
    }

    // MARK: - Section 1: 应用设置

    private var appSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("应用设置", "Settings"))
            VStack(spacing: 0) {
                kvRow(tr("界面主题", "Theme"), first: true) {
                    MuzikoThemeDotsView(
                        themeRaw: Binding(get: { state.themeRaw }, set: { state.setTheme($0) }),
                        palette: pal
                    )
                }
                kvRow(tr("用户数据", "User Data")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("清除", "Clear"), destructive: true) { showClearDataConfirm = true }
                        settingActionPill(tr("导入", "Import")) { showImportConfirm = true }
                        settingActionPill(tr("导出", "Export")) {
                            if !state.features.readOnly && state.vips.contains(where: \.loggedIn) { showExportConfirm = true } else { onExportData?() }
                        }
                    }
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
                                    .background(active ? pal.chipActiveBg : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.muzikoPlain)
                        }
                    }
                    .padding(3)
                    .frame(height: MuzikoBtnSize.sm.height)
                    .background(pal.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(pal.line, lineWidth: 1))
                }
                if !state.features.readOnly {
                    kvRow(tr("动态音源", "Sources")) {
                        HStack(spacing: 6) {
                            settingActionPill(tr("开关", "Switches")) { sourcesEditMode = false; showSourcesSheet = true }
                            settingActionPill(tr("编辑", "Edit")) { sourcesEditMode = true; showSourcesSheet = true }
                        }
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
                        settingActionPill(tr("切换", "Switch")) {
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
                            #else
                            let actionTitle = tr("导入", "Import")
                            #endif
                            settingActionPill(actionTitle, action: onPickMusicFolder)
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
        VStack(alignment: .leading, spacing: 8) {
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
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
        }
    }

    // MARK: - Section 3: 服务信息（单行 3 项：曲库/播客/电台、收藏/歌单/历史、运行时长）

    private var serviceStatusSection: some View {
        let localNum = state.localTotal > 0 ? state.localTotal : state.features.libraryCount
        let podNum = max(state.podcastFeeds.count, state.features.podcastCount)
        let radioNum = max(state.radios.count, state.features.radioCount)
        let now = Date()
        let elapsed = state.features.isRemote
            ? state.features.uptimeSec + max(0, Int(now.timeIntervalSince(state.featuresFetchedAt)))
            : max(0, Int(now.timeIntervalSince(state.launchedAt)))
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("服务信息", "Service Info"))
            HStack(spacing: isCompactWidth ? 6 : 8) {
                statCell(key: tr("曲库 / 播客 / 电台", "Lib / Pod / Radio"), value: "\(localNum) / \(podNum) / \(radioNum)")
                statCell(key: tr("收藏 / 歌单 / 历史", "Fav / List / Hist"), value: "\(state.favorites.count) / \(state.playlists.count) / \(state.history.count)")
                statCell(key: tr("运行时长", "Uptime"), value: formatUptime(elapsed))
            }
        }
    }


    // MARK: - Helpers

    private func settingActionPill(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: destructive ? .danger : .secondary, size: .sm, action: action)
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

    private func statCell(key: String, value: String, valueColor: Color? = nil) -> some View {
        let radius: CGFloat = isCompactWidth ? 12 : 14
        return VStack(alignment: .leading, spacing: 3) {
            Text(key)
                .font(.system(size: isCompactWidth ? 10 : 11))
                .foregroundStyle(pal.text3)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.system(size: isCompactWidth ? 12 : 13, weight: .medium))
                .foregroundStyle(valueColor ?? pal.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isCompactWidth ? 8 : 12)
        .padding(.vertical, isCompactWidth ? 8 : 10)
        .background(pal.bg, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(pal.line, lineWidth: 1))
    }

    @ViewBuilder
    private var remoteAddressLabel: some View {
        if let webURL = URL(string: state.features.remoteURL) {
            #if os(tvOS)
            Text(state.features.remoteURL)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(pal.accent)
                .lineLimit(1)
                .truncationMode(.middle)
            #else
            Link(destination: webURL) {
                Text("\(state.features.remoteURL) ↗")
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(pal.accent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            #endif
        } else {
            Text(state.features.remoteURL.isEmpty ? tr("远程服务", "Remote") : state.features.remoteURL)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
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
            MuzikoModalHeader(
                title: tr("切换核心服务", "Switch Core Service"),
                pal: pal,
                closeDisabled: showSpinner,
                onClose: { if !isConnecting { onClose() } }
            )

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
    @Binding var editMode: Bool
    let onClose: () -> Void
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

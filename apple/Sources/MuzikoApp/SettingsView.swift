import SwiftUI
import MuzikoCore
#if os(iOS)
import UIKit
#endif

/// 与网页版 #coreModal 全面对标的纯原生「设置 / 关于」弹窗：
/// - 题头：左侧三音符品牌标 + 众乐乐 + 独乐乐，不如众乐（yue）乐（le），右侧关闭钮
/// - 应用设置：界面主题、用户数据（清除 | 导入 导出）、核心服务（内置服务 / 远程地址 + 切换）、（远程时）服务代理（开 | 关）
/// - 应用信息：程序版本、构建时间、项目主页、代码仓库
/// - 服务信息：单行 3 项（曲库 / 播客 / 电台、收藏 / 歌单 / 历史、1 分钟刷新的运行时长）
public struct SettingsView: View {
    @EnvironmentObject private var store: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var containerWidth: CGFloat = 0
    #endif
    @State private var showSwitchCoreSheet: Bool = false
    @State private var showClearDataConfirm: Bool = false
    @State private var showImportConfirm: Bool = false
    @State private var uptimeAnchor: Date = Date()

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

    private var pal: WebPalette { store.palette(for: colorScheme) }

    private var isCompactWidth: Bool {
        #if os(iOS)
        if containerWidth > 0 { return containerWidth < 500 }
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    private var appVersionText: String {
        if !store.features.version.isEmpty {
            return store.features.version
        }
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !v.isEmpty {
            return v
        }
        return "—"
    }

    private var buildTimeText: String {
        if !store.features.buildTime.isEmpty && store.features.buildTime != "dev" {
            return store.features.buildTime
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
            ?? URL(string: "https://Yonsm.github.io/Muziko")!
    }
    private var repoURL: URL {
        (Bundle.main.object(forInfoDictionaryKey: "MuzikoRepoURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/Yonsm/Muziko")!
    }

    public var body: some View {
        let hPad: CGFloat = isCompactWidth ? 16 : 22
        VStack(spacing: 0) {
            aboutHeader
                .padding(.horizontal, hPad)
                .padding(.top, 18)
                .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    aboutInfoSection
                    appSettingsSection
                    serviceStatusSection
                    #if os(macOS)
                    shortcutsSection
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, hPad)
                .padding(.bottom, 22)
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
                    .onChange(of: geo.size.width) { newW in
                        if abs(newW - containerWidth) > 1 { containerWidth = newW }
                    }
            }
        )
        #endif
        #if os(macOS)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(store.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .task {
            store.activeTheme.applySystemAppearance()
            await store.refreshHealthSummary()
            uptimeAnchor = Date()
        }
        .overlay(alignment: .top) { MuzikoToastOverlay(pal: pal, inSheet: true) }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .sheet(isPresented: $showSwitchCoreSheet) {
            SwitchRemoteCoreSheet(
                initialURL: store.features.remoteWebURL.isEmpty ? store.features.remoteURL : store.features.remoteWebURL,
                onSuccess: {
                    uptimeAnchor = Date()
                    showSwitchCoreSheet = false
                },
                onClose: { showSwitchCoreSheet = false }
            )
            .environmentObject(store)
        }
        .alert(tr("清除数据", "Clear Data"), isPresented: $showClearDataConfirm) {
            Button(tr("清空", "Clear"), role: .destructive) {
                Task { await store.clearAllPersonalData() }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("将清空本机的全部收藏、播放历史、自建歌单与播放进度（不影响会员凭据与本地曲库文件）。是否继续？", "This will clear all local favorites, history, playlists, and progress (VIP credentials and local audio files are kept). Continue?"))
        }
        .alert(tr("导入个人数据", "Import Data"), isPresented: $showImportConfirm) {
            Button(tr("选择备份文件", "Choose Backup")) {
                onImportData?()
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("导入将覆盖本机当前的收藏、历史、自建歌单与播放进度（不影响会员凭据）。是否继续？", "Importing will overwrite local favorites, history, playlists, and progress (VIP credentials are kept). Continue?"))
        }
    }

    // MARK: - Header (Brand + Tagline + Close)

    private var aboutHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(pal.bg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(pal.line, lineWidth: 1)
                        )
                    MuzikoBrandGlyph(color: pal.accent, size: 22)
                }
                .frame(width: 34, height: 34)

                Text(tr("众乐乐", "Muziko"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(pal.text)

                if !isCompactWidth {
                    Text(tr("独乐乐，不如众乐（yue）乐（le）", "Solo joy? Shared joy."))
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.text3)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let onClose {
                MuzikoModalCloseButton(pal: pal, action: onClose)
            }
        }
    }

    // MARK: - Section 1: 应用设置

    private var appSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("应用设置", "Settings"))
            VStack(spacing: 0) {
                kvRow(tr("界面主题", "Theme"), first: true) {
                    MuzikoThemeDotsView(
                        themeRaw: Binding(get: { store.themeRaw }, set: { store.setTheme($0) }),
                        palette: pal
                    )
                }
                kvRow(tr("用户数据", "User Data")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("清除", "Clear"), destructive: true) {
                            showClearDataConfirm = true
                        }
                        Rectangle()
                            .fill(pal.lineStrong)
                            .frame(width: 1, height: 14)
                            .padding(.horizontal, 2)
                        settingActionPill(tr("导入", "Import")) {
                            showImportConfirm = true
                        }
                        settingActionPill(tr("导出", "Export")) {
                            onExportData?()
                        }
                    }
                }
                kvRow(tr("核心服务", "Core Service")) {
                    HStack(spacing: isCompactWidth ? 6 : 8) {
                        if store.features.isRemote {
                            remoteAddressLabel
                                .layoutPriority(-1)
                            if !store.features.remoteError.isEmpty || store.remoteOfflineError != nil {
                                Text(tr("未连接", "Offline"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(pal.danger)
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                                    .background(pal.danger.opacity(0.1), in: Capsule())
                                    .fixedSize(horizontal: true, vertical: false)
                            } else if !store.features.remoteUser.isEmpty {
                                Text(store.features.remoteUser)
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
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(pal.text)
                        }
                        settingActionPill(tr("切换", "Switch"), accent: true) {
                            showSwitchCoreSheet = true
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                if store.features.isRemote {
                    kvRow(tr("服务代理", "Server Proxy")) {
                        let on = player.forceProxy
                        MuzikoBtn(on ? tr("开启", "On") : tr("关闭", "Off"), pal: pal, variant: .proxy, size: .sm, active: on) {
                            store.setForceProxy(!on)
                        }
                    }
                }
                #if os(macOS) || os(iOS)
                if !store.features.isRemote, let onPickMusicFolder {
                    kvRow(tr("曲库目录", "Music Folder")) {
                        let curDir = store.config.localMusicDir.isEmpty ? EmbeddedCoreManager.defaultMusicDir() : store.config.localMusicDir
                        let name = URL(fileURLWithPath: curDir).lastPathComponent
                        let folderName = name.isEmpty ? curDir : name
                        HStack(spacing: 8) {
                            Text(folderName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(pal.text)
                                .lineLimit(1)
                                #if os(macOS)
                                .help(curDir)
                                #endif
                            #if os(macOS)
                            let actionTitle = tr("切换", "Switch")
                            #else
                            let actionTitle = tr("导入", "Import")
                            #endif
                            settingActionPill(actionTitle, accent: true, action: onPickMusicFolder)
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
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("构建时间", "Build Time")) {
                    Text(buildTimeText)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pal.text)
                }
                kvRow(tr("项目主页", "Homepage")) {
                    #if os(tvOS)
                    Text("Yonsm.github.io/Muziko")
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #else
                    Link("Yonsm.github.io/Muziko ↗", destination: homepageURL)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #endif
                }
                kvRow(tr("代码仓库", "Code")) {
                    #if os(tvOS)
                    Text("github.com/Yonsm/Muziko")
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pal.accent)
                    #else
                    Link("github.com/Yonsm/Muziko ↗", destination: repoURL)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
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

    // MARK: - Section 3: 服务信息（单行 3 项：曲库/播客/电台、收藏/歌单/历史、1 分钟刷新运行时长）

    private var serviceStatusSection: some View {
        let localNum = store.localTotal > 0 ? store.localTotal : store.features.libraryCount
        let podNum = max(store.podcastFeeds.count, store.features.podcastCount)
        let radioNum = max(store.radios.count, store.features.radioCount)
        let uptimeCell = TimelineView(.periodic(from: .now, by: 60)) { context in
            let elapsed = store.features.isRemote
                ? store.features.uptimeSec + max(0, Int(context.date.timeIntervalSince(uptimeAnchor)))
                : max(0, Int(context.date.timeIntervalSince(store.launchedAt)))
            statCell(key: tr("运行时长", "Uptime"), value: formatUptime(elapsed))
        }
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("服务信息", "Service Info"))
            HStack(spacing: isCompactWidth ? 6 : 8) {
                statCell(key: tr("曲库 / 播客 / 电台", "Lib / Pod / Radio"), value: "\(localNum) / \(podNum) / \(radioNum)")
                statCell(key: tr("收藏 / 歌单 / 历史", "Fav / List / Hist"), value: "\(store.favorites.count) / \(store.playlists.count) / \(store.history.count)")
                uptimeCell
            }
        }
    }

    #if os(macOS)
    // MARK: - Section 4: 快捷按键 (Web #aboutKeyList counterpart)

    private var shortcutsSection: some View {
        let items: [(label: String, key: String)] = [
            (tr("播放 / 暂停", "Play / pause"), "Space"),
            (tr("后退 / 前进 5 秒", "Seek ±5s"), "← / →"),
            (tr("音量 ±5%", "Volume ±5%"), "↑ / ↓ · ⌘↑ / ↓"),
            (tr("静音", "Mute"), "M"),
            (tr("下一首 / 上一首", "Next / previous"), "N / P · ⌘← / →"),
            (tr("歌词 / 队列", "Lyrics / queue"), "L / Q"),
            (tr("刷新当前内容", "Refresh"), "⌘R"),
            (tr("设置与远程服务", "Settings"), "⌘,"),
            (tr("关闭浮层", "Close overlay"), "Esc")
        ]
        let columns = isCompactWidth
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)]
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("快捷按键", "Shortcuts"))
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(items, id: \.key) { item in
                    HStack(spacing: 8) {
                        Text(item.label)
                            .font(.system(size: 12.5))
                            .foregroundStyle(pal.text2)
                        Spacer(minLength: 4)
                        Text(item.key)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(pal.text)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
        }
    }
    #endif

    // MARK: - Helpers

    private func settingActionPill(_ title: String, destructive: Bool = false, accent: Bool = false, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: destructive ? .danger : .secondary, size: .sm, tinted: accent, action: action)
    }


    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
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
                .font(.system(size: isCompactWidth ? 12 : 13, weight: .semibold))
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
        if let webURL = URL(string: store.features.remoteWebURL) {
            #if os(tvOS)
            Text(store.features.remoteURL)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(pal.accent)
                .lineLimit(1)
                .truncationMode(.middle)
            #else
            Link("\(store.features.remoteURL) ↗", destination: webURL)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(pal.accent)
                .lineLimit(1)
                .truncationMode(.middle)
            #endif
        } else {
            Text(store.features.remoteURL.isEmpty ? tr("远程服务", "Remote") : store.features.remoteURL)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// 统一风格的切换核心服务弹窗（支持直连远程服务、带账密地址、连接状态反馈与行内报错，留空即切回内置核心）。
private struct SwitchRemoteCoreSheet: View {
    @EnvironmentObject private var store: AppState
    @Environment(\.colorScheme) private var colorScheme

    let onSuccess: () -> Void
    let onClose: () -> Void

    @State private var urlInput: String
    @State private var isConnecting: Bool = false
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

    private var pal: WebPalette { store.palette(for: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("切换核心服务", "Switch Core Service"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(pal.text)
                Spacer()
                MuzikoModalCloseButton(pal: pal, action: {
                    if !isConnecting { onClose() }
                })
                .disabled(isConnecting)
            }

            Text(tr("输入远程服务地址；留空切回内置核心", "Enter remote server URL; leave blank for built-in core"))
                .font(.system(size: 13))
                .foregroundStyle(pal.text2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("[http://]host:port[/user?pass]", text: $urlInput)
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
                    .disabled(isConnecting)
                    .onSubmit { submit(url: urlInput) }

                if !urlInput.isEmpty && !isConnecting {
                    Button {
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
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))

            if let err = errorMessage, !err.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.danger)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(pal.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(pal.danger.opacity(0.24), lineWidth: 1))
            }

            HStack(spacing: 8) {
                Spacer()

                MuzikoBtn(tr("取消", "Cancel"), pal: pal, variant: .secondary, size: .md, action: onClose)
                    .disabled(isConnecting)

                MuzikoBtn(
                    isConnecting ? tr("连接中…", "Connecting…") : (urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? tr("使用内置", "Use Built-in") : tr("连接远程", "Connect Remote")),
                    pal: pal, variant: .primary, size: .md, loading: isConnecting
                ) { submit(url: urlInput) }
                    .disabled(isConnecting)
            }
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom != .pad {
                Spacer(minLength: 0)
            }
            #endif
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        #if os(macOS)
        .frame(width: 460)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        #if os(iOS)
        .presentationDetents([.height(errorMessage == nil ? 260 : 320), .medium])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(true)
        .interactiveDismissDisabled(isConnecting)
        .preferredColorScheme(store.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isFieldFocused = true
            }
        }
    }

    private func submit(url: String) {
        guard !isConnecting else { return }
        let target = url
        errorMessage = nil
        isConnecting = true
        Task {
            if let err = await store.applyRemoteServer(url: target) {
                isConnecting = false
                errorMessage = err
            } else {
                isConnecting = false
                onSuccess()
            }
        }
    }
}

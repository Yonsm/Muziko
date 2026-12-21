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
struct SourcesSheetPayload: Identifiable {
    let id = UUID()
    let result: MuzikoClient.SourcesResult
}

@MainActor
func fetchSourcesOrToast(state: AppState) async -> MuzikoClient.SourcesResult? {
    do {
        return try await state.manageSources()
    } catch {
        state.showToast(error.localizedDescription, isError: true)
        return nil
    }
}

private final class AboutRowsOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private var continuation: CheckedContinuation<[[String]], Never>?

    init(_ continuation: CheckedContinuation<[[String]], Never>) {
        self.continuation = continuation
    }

    func resume(_ rows: [[String]]) {
        let cont: CheckedContinuation<[[String]], Never>? = lock.withLock {
            guard !resumed else { return nil }
            resumed = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: rows)
    }
}

func fetchAboutRows(timeoutMs: UInt64 = 2000) async -> [[String]] {
    await withCheckedContinuation { continuation in
        let gate = AboutRowsOnceGate(continuation)
        let delayMs = Int(min(timeoutMs, UInt64(Int.max)))
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
            gate.resume([])
        }
        Task {
            let rows = (try? await EmbeddedCoreManager.shared.invokeAsync("about"))?["rows"] as? [[String]] ?? []
            gate.resume(rows)
        }
    }
}

public struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var containerWidth: CGFloat = 0
    #endif
    @State private var showClearDataConfirm: Bool = false
    #if os(iOS)
    @State private var showSwitchCoreSheet: Bool = false
    @State private var showVIPSheet: Bool = false
    @State private var transferTarget: TransferKindTarget? = nil
    @State private var sourcesSheetPayload: SourcesSheetPayload? = nil
    @State private var sourcesOpening: Bool = false
    @State private var updateSheetResult: UpdateCheckResult? = nil
    #endif
    @State private var aboutRows: [[String]]
    @State private var aboutTask: Task<Void, Never>?
    #if os(macOS)
    @State private var hoveredRemoteAddr: Bool = false
    #endif

    private let onClose: (() -> Void)?
    private let onPickMusicFolder: (() -> Void)?

    public init(
        onClose: (() -> Void)? = nil,
        onPickMusicFolder: (() -> Void)? = nil,
        initialAboutRows: [[String]] = []
    ) {
        self.onClose = onClose
        self.onPickMusicFolder = onPickMusicFolder
        _aboutRows = State(initialValue: initialAboutRows)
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



    public var body: some View {
        let hPad: CGFloat = isCompactWidth ? 16 : 22
        VStack(spacing: 0) {
            if onClose != nil {
                MuzikoModalHeader(title: tr("偏好设置", "Settings"), pal: pal, onClose: onClose)
                    .padding(.horizontal, hPad)
                    .padding(.top, 18)
                    .padding(.bottom, 14)
                    .zIndex(10)
            }

            MuzikoAutoScroll {
                VStack(alignment: .leading, spacing: 16) {
                    appSettingsSection
                    if !aboutRows.isEmpty {
                        aboutInfoSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, hPad)
                .padding(.top, onClose == nil ? 16 : 0)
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
                    .onValueChange(of: geo.size.width) { newW in
                        if abs(newW - containerWidth) > 1 { containerWidth = newW }
                    }
            }
        )
        .muzikoModalCard(pal: pal, state: state, fillHeight: true)
        #else
        .muzikoModalCard(pal: pal, state: state, fillHeight: false)
        #endif
        .onAppear {
            state.activeTheme.applySystemAppearance()
        }
        .onDisappear {
            aboutTask?.cancel()
            aboutTask = nil
        }
        .onValueChange(of: "\(state.features.remoteURL)|\(state.isConnected)") { _ in
            aboutTask?.cancel()
            aboutTask = Task { @MainActor in
                let rows = await fetchAboutRows()
                guard !Task.isCancelled else { return }
                aboutRows = rows
            }
        }
        #if os(iOS)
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
        .sheet(item: $sourcesSheetPayload) { payload in
            SourcesManageSheet(initial: payload.result) { sourcesSheetPayload = nil }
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
        .sheet(item: $updateSheetResult) { res in UpdateSheet(result: res) { updateSheetResult = nil }.environmentObject(state) }
        #endif
        .alert(tr("清除数据", "Clear Data"), isPresented: $showClearDataConfirm) {
            Button(tr("清空数据", "Clear Data"), role: .destructive) {
                Task { await state.clearAllPersonalData() }
            }
            #if os(macOS)
            Button(tr("彻底清理", "Wipe All"), role: .destructive) {
                EmbeddedCoreManager.shared.close(timeout: 1.0)
                let fm = FileManager.default
                try? fm.removeItem(at: UserStore.defaultFileURL().deletingLastPathComponent())
                if let bid = Bundle.main.bundleIdentifier, !bid.isEmpty { UserDefaults.standard.removePersistentDomain(forName: bid); if let c = fm.urls(for: .cachesDirectory, in: .userDomainMask).first { try? fm.removeItem(at: c.appendingPathComponent(bid)) } }
                _exit(0)
            }
            #endif
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            #if os(macOS)
            Text(tr("「清空数据」仅清空本机收藏、历史、歌单、进度与设置；「彻底清理」将删除所有应用数据、账号凭据、自定义音源与缓存并退出（不影响本地曲库文件）。此操作不可撤销。", "\"Clear Data\" resets local favorites, history, playlists, progress, and settings. \"Wipe All\" removes all app data, accounts, sources, and caches and quits (local music files are kept). This cannot be undone."))
            #else
            Text(tr("将清空本机的全部收藏、播放历史、自建歌单、播放进度与设置（不影响会员凭据与本地曲库文件）。是否继续？", "This will clear all local favorites, history, playlists, progress, and settings (VIP credentials and local audio files are kept). Continue?"))
            #endif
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
                    MuzikoSegmentBar(
                        items: AudioQuality.allCases.map { q in
                            (q.label, player.audioQuality == q, {
                                player.audioQuality = q
                                state.showToast(tr("音质已切换：\(q.label)", "Quality: \(q.label)"))
                            })
                        },
                        pal: pal, style: .chip
                    )
                }
                kvRow(tr("动态音源", "Sources")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("管理", "Manage"), icon: "slider.horizontal.3") { openSources() }
                            .disabled(state.features.readOnly)
                        settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { openTransfer("sources") }
                            .disabled(state.features.readOnly)
                    }
                }
                if !vipMetas.isEmpty {
                    kvRow(tr("平台账号", "Accounts")) {
                        HStack(spacing: 6) {
                            settingActionPill(state.features.readOnly ? tr("查看", "View") : tr("管理", "Manage"), icon: "person") { openVIP() }
                            settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { openTransfer("vip") }
                                .disabled(state.features.readOnly)
                        }
                    }
                }
                kvRow(tr("用户数据", "User Data")) {
                    HStack(spacing: 6) {
                        settingActionPill(tr("清除", "Clear"), icon: "trash", destructive: true) { showClearDataConfirm = true }
                        settingActionPill(tr("迁移", "Transfer"), icon: "qrcode") { openTransfer("user") }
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
                        settingActionPill(tr("切换", "Switch"), icon: "arrow.left.arrow.right") { openSwitchCore() }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                if state.features.isRemote {
                    kvRow(tr("服务代理", "Server Proxy")) {
                        let on = player.forceProxy
                        MuzikoBtn(on ? tr("开启", "On") : tr("关闭", "Off"), pal: pal, variant: .proxy, size: .sm, active: on, minWidth: Self.settingBtnMinWidth) {
                            state.setForceProxy(!on)
                        }
                    }
                }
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
                kvRow(tr("检查更新", "Check Updates")) {
                    HStack(spacing: 6) {
                        MuzikoBtn(tr("自动", "Auto"), pal: pal, variant: .proxy, size: .sm, active: state.autoCheckUpdate, minWidth: Self.settingBtnMinWidth) { state.setAutoCheckUpdate(!state.autoCheckUpdate) }
                        if !state.isCheckingUpdate, state.hasAvailableUpdate, let res = state.updateResult {
                            MuzikoBtn(res.latestVersion, pal: pal, variant: .primary, size: .sm, minWidth: Self.settingBtnMinWidth) { openUpdate(res) }
                        } else {
                    MuzikoBtn(tr("检查", "Check"), pal: pal, variant: .secondary, size: .sm, icon: "arrow.clockwise", loading: state.isCheckingUpdate, minWidth: Self.settingBtnMinWidth) {
                        guard !state.isCheckingUpdate else { return }; Task { if let res = await state.checkForUpdatesManually(), res.hasUpdate { openUpdate(res) } }
                    }.allowsHitTesting(!state.isCheckingUpdate)
                        }
                    }.fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .muzikoInsetCard(pal: pal, radius: 16)
        }
    }

    // MARK: - Section 2: 应用信息 (Web #aboutInfoCard)

    private var aboutInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(tr("应用信息", "App Info"))
            VStack(spacing: 0) {
                ForEach(Array(aboutRows.enumerated()), id: \.offset) { idx, row in
                    if row.count >= 2 {
                        kvRow(row[0], first: idx == 0) {
                            if row.count >= 3, let url = URL(string: row[2]) {
                                Link("\(row[1]) ↗", destination: url).foregroundStyle(pal.accent).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            } else {
                                Text(row[1]).foregroundStyle(pal.text).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .muzikoInsetCard(pal: pal, radius: 16)
        }
    }

    // MARK: - Helpers

    private func openSwitchCore() {
        #if os(macOS)
        MacDialogRouter.presentSwitchCore(state: state)
        #else
        showSwitchCoreSheet = true
        #endif
    }
    private func openSources() {
        #if os(macOS)
        MacDialogRouter.presentSources(state: state)
        #else
        guard !sourcesOpening else { return }
        sourcesOpening = true
        Task { @MainActor in
            defer { sourcesOpening = false }
            if let initial = await fetchSourcesOrToast(state: state) {
                sourcesSheetPayload = SourcesSheetPayload(result: initial)
            }
        }
        #endif
    }
    private func openVIP() {
        #if os(macOS)
        MacDialogRouter.presentVIP(state: state, player: player)
        #else
        showVIPSheet = true
        #endif
    }
    private func openTransfer(_ kind: String) {
        #if os(macOS)
        MacDialogRouter.presentTransfer(kind: kind, state: state)
        #else
        transferTarget = TransferKindTarget(kind: kind)
        #endif
    }
    private func openUpdate(_ res: UpdateCheckResult) {
        #if os(macOS)
        MacDialogRouter.presentUpdate(result: res, state: state)
        #else
        updateSheetResult = res
        #endif
    }

    #if os(iOS)
    private struct TransferKindTarget: Identifiable {
        let id: String
        var kind: String { id }
        init(kind: String) { self.id = kind }
    }
    #endif

    #if os(iOS)
    private static let settingBtnMinWidth: CGFloat = 76
    #else
    private static let settingBtnMinWidth: CGFloat = 74
    #endif

    private func settingActionPill(_ title: String, icon: String? = nil, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: destructive ? .danger : .secondary, size: .sm, icon: icon, minWidth: Self.settingBtnMinWidth, action: action)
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
        if !addr.isEmpty {
            Button {
                copyToClipboard(addr)
                state.showToast(tr("已复制", "Copied"))
            } label: {
                Text(addr)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(pal.accent)
                    #if os(macOS)
                    .underline(hoveredRemoteAddr)
                    #endif
                    .lineLimit(1)
                    .truncationMode(.middle)
                    #if os(macOS)
                    .opacity(hoveredRemoteAddr ? 0.82 : 1.0)
                    #endif
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .onHover { hoveredRemoteAddr = $0 }
            .help(tr("点击复制", "Click to copy"))
            #endif
        } else {
            Text(tr("远程服务", "Remote"))
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct UpdateSheet: View {
    @EnvironmentObject private var state: AppState; @Environment(\.colorScheme) private var colorScheme; @Environment(\.openURL) private var openURL
    let result: UpdateCheckResult; var maxNotesHeight: CGFloat? = nil; var onBusyChange: ((Bool) -> Void)? = nil; let onClose: () -> Void; private var pal: WebPalette { state.palette(for: colorScheme) }
    #if os(macOS)
    @State private var isUpdating = false
    @State private var isError = false
    @State private var statusText = ""

    private static func writableAppBundleURL() -> URL? {
        let appURL = Bundle.main.bundleURL.resolvingSymlinksInPath(), path = appURL.path, fm = FileManager.default
        let readOnlyVol = (try? appURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        let isBundle = fm.fileExists(atPath: appURL.appendingPathComponent("Contents/Info.plist").path)
        let parentDir = appURL.deletingLastPathComponent().path
        guard isBundle, !readOnlyVol, !path.contains("/AppTranslocation/"),
              fm.isWritableFile(atPath: parentDir), fm.isWritableFile(atPath: path) else { return nil }
        return appURL
    }

    nonisolated private static func findExtractedAppBundle(in root: URL, preferName: String) -> URL? {
        let fm = FileManager.default
        var found: [URL] = []
        guard let it = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in it {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if fm.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path) {
                found.append(url)
                it.skipDescendants()
            }
        }
        return found.first(where: { $0.lastPathComponent.lowercased() == preferName.lowercased() }) ?? found.first
    }

    private func canInPlaceUpdate(dlURL: URL?) -> Bool {
        guard let dlURL, Self.writableAppBundleURL() != nil else { return false }
        return result.assetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(".zip") || dlURL.path.lowercased().hasSuffix(".zip")
    }

    private func startInPlaceUpdate(dlURL: URL) {
        guard !isUpdating, let appURL = Self.writableAppBundleURL() else { return }
        isUpdating = true; isError = false; statusText = tr("正在下载并校验更新…", "Downloading and verifying update…"); onBusyChange?(true)
        let sha = result.sha256
        Task { @MainActor in
            let pid = ProcessInfo.processInfo.processIdentifier
            let parentURL = appURL.deletingLastPathComponent()
            let workDir = parentURL.appendingPathComponent(".muziko_upd_\(pid)", isDirectory: true)
            let zipURL = workDir.appendingPathComponent("update.zip"), extractDir = workDir.appendingPathComponent("extract", isDirectory: true)
            let fm = FileManager.default
            try? fm.removeItem(at: workDir); try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            do {
                try await MuzikoClient().downloadUpdate(url: dlURL.absoluteString, destPath: zipURL.path, sha256: sha)
                statusText = tr("正在解压并重启应用…", "Extracting and restarting…")
                let extractedApp: URL = try await Task.detached(priority: .userInitiated) {
                    let dfm = FileManager.default
                    try dfm.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-xk", zipURL.path, extractDir.path]
                    try p.run(); p.waitUntilExit()
                    guard p.terminationStatus == 0 else { throw MuzikoAPIError.core(tr("解压更新包失败", "Failed to extract update archive")) }
                    guard let found = Self.findExtractedAppBundle(in: extractDir, preferName: appURL.lastPathComponent) else {
                        throw MuzikoAPIError.core(tr("更新包中未找到应用程序", "Application bundle not found in update archive"))
                    }
                    return found
                }.value
                let script = #"pid="$1"; old="$2"; new="$3"; tmp="$4"; dir="$(dirname "$old")"; base="$(basename "$old")"; bak="$dir/.${base}.bak.$$"; i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; xattr -dr com.apple.quarantine "$new" 2>/dev/null || true; rm -rf "$bak"; if mv "$old" "$bak" && mv "$new" "$old"; then rm -rf "$bak" "$tmp"; open -n "$old"; else [ -d "$bak" ] && [ ! -e "$old" ] && mv "$bak" "$old"; rm -rf "$tmp"; fi"#
                let sh = Process(); sh.executableURL = URL(fileURLWithPath: "/bin/sh"); sh.arguments = ["-c", script, "muziko-updater", "\(pid)", appURL.path, extractedApp.path, workDir.path]
                sh.standardInput = FileHandle.nullDevice; sh.standardOutput = FileHandle.nullDevice; sh.standardError = FileHandle.nullDevice
                try sh.run()
                isUpdating = false; onBusyChange?(false); EmbeddedCoreManager.shared.close(timeout: 1.0); NSApp.terminate(nil)
            } catch {
                try? fm.removeItem(at: workDir)
                isUpdating = false; isError = true; statusText = error.localizedDescription; onBusyChange?(false)
            }
        }
    }
    #endif

    private static let downloadPageURL = URL(string: "https://muziko.me/#download")!

    var body: some View {
        let t: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let cur = result.currentVersion, latest = result.latestVersion
        let date = String(t(result.publishedAt).prefix(10)), notes = t(result.releaseNotes), pageURL = URL(string: t(result.releaseUrl)), dlURL = URL(string: t(result.downloadUrl))
        #if os(macOS)
        let inPlace = canInPlaceUpdate(dlURL: dlURL)
        let primaryTitle = isUpdating ? tr("正在更新…", "Updating…") : (inPlace ? tr("立即更新", "Update Now") : tr("前往下载", "Download"))
        let primaryIcon = inPlace ? "arrow.down.circle" : "arrow.up.right.square"
        let primaryDisabled = isUpdating
        let assetMeta = [result.assetName, result.assetSize > 0 ? ByteCountFormatter.string(fromByteCount: result.assetSize, countStyle: .file) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        #else
        let primaryTitle = tr("前往下载", "Download"), primaryIcon = "arrow.up.right.square", primaryDisabled = false
        #endif
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            MuzikoModalHeader(title: tr("发现新版本", "Update Available"), pal: pal, onClose: onClose)
            #endif
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(tr("当前 \(cur.isEmpty ? "—" : cur)", "Current \(cur.isEmpty ? "—" : cur)")).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(pal.text2)
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(pal.text3)
                    Text(tr("最新 \(latest.isEmpty ? "—" : latest)", "Latest \(latest.isEmpty ? "—" : latest)")).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(pal.accent).padding(.horizontal, 8).padding(.vertical, 3).background(pal.accentSoft, in: Capsule())
                    Spacer(minLength: 4)
                    if !date.isEmpty { Text(date).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(pal.text3) }
                }
                #if os(macOS)
                if !assetMeta.isEmpty { Text(assetMeta).font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text3).lineLimit(1).truncationMode(.middle) }
                #endif
            }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).muzikoInsetCard(pal: pal)
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("更新内容", "Release Notes")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(pal.text3)
                MuzikoAutoScroll {
                    Group { if notes.isEmpty { Text(tr("暂无更新说明", "No release notes provided.")).font(.system(size: 13)).foregroundStyle(pal.text3) } else { releaseNotesView(notes) } }
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(14)
                }.frame(maxHeight: maxNotesHeight).muzikoInsetCard(pal: pal).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            #if os(macOS)
            if isUpdating || !statusText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if isUpdating { ProgressView().progressViewStyle(.linear).tint(pal.accent) }
                    Text(statusText).font(.system(size: 12)).foregroundStyle(isError ? pal.danger : pal.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            #endif
            HStack(spacing: 8) {
                #if os(macOS)
                MuzikoBtn(tr("忽略此版本", "Ignore"), pal: pal, variant: .secondary, size: .md) { state.ignoreUpdateVersion(result.latestVersion); onClose() }.disabled(isUpdating)
                #else
                MuzikoBtn(tr("忽略此版本", "Ignore"), pal: pal, variant: .secondary, size: .md) { state.ignoreUpdateVersion(result.latestVersion); onClose() }
                #endif
                Spacer(minLength: 4)
                if let pageURL { MuzikoBtn(tr("查看发布页", "Release Page"), pal: pal, variant: .secondary, size: .md, icon: "safari") { openURL(pageURL) } }
                MuzikoBtn(primaryTitle, pal: pal, variant: .primary, size: .md, icon: primaryIcon) {
                    #if os(macOS)
                    if inPlace, let dlURL { startInPlaceUpdate(dlURL: dlURL) } else { openURL(Self.downloadPageURL) }
                    #else
                    openURL(Self.downloadPageURL)
                    #endif
                }.disabled(primaryDisabled)
            }.padding(.top, 2)
        }.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 22)
        .muzikoModalCard(pal: pal, state: state, fillHeight: false)
    }

    private static func normalizeReleaseLine(_ line: String) -> String {
        let s = line.replacingOccurrences(of: "Full Changelog", with: tr("完整变更记录", "Full Changelog"), options: .caseInsensitive), ns = s as NSString
        guard let rx = try? NSRegularExpression(pattern: #"(?<![(\[<])https?://[^\s)>\]"'`]+"#) else { return s }
        return rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed().reduce(s) { acc, m in
            let u = ns.substring(with: m.range); return (acc as NSString).replacingCharacters(in: m.range, with: "[\(u.range(of: "/compare/").map { String(u[$0.upperBound...]) } ?? u)](\(u))")
        }
    }

    private static func md(_ t: String) -> AttributedString { (try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t) }

    private static func listItem(_ s: String, indent: Int) -> (String, String)? {
        if s.hasPrefix("- ") || s.hasPrefix("* ") { return (indent == 0 ? "•" : "◦", String(s.dropFirst(2))) }
        let d = s.prefix(while: \.isNumber), r = s.dropFirst(d.count); return (!d.isEmpty && r.hasPrefix(". ")) ? ("\(d).", String(r.dropFirst(2))) : nil
    }

    @ViewBuilder private func releaseNotesView(_ notes: String) -> some View {
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { idx, raw in
                let indent = min(raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2, 3)
                let norm = Self.normalizeReleaseLine(raw.trimmingCharacters(in: .whitespaces)), hashes = norm.prefix(while: { $0 == "#" })
                if !hashes.isEmpty, hashes.count <= 6, norm.dropFirst(hashes.count).first == " " {
                    Text(Self.md(String(norm.dropFirst(hashes.count + 1)).trimmingCharacters(in: .whitespaces))).font(.system(size: hashes.count <= 2 ? 14.5 : 13.5, weight: .semibold)).foregroundStyle(pal.text).padding(.top, idx == 0 ? 0 : 8)
                } else if norm == "---" || norm == "***" || norm == "___" {
                    Rectangle().fill(pal.line).frame(height: 1).padding(.vertical, 4)
                } else if norm.hasPrefix("> ") {
                    HStack(alignment: .top, spacing: 8) { RoundedRectangle(cornerRadius: 1).fill(pal.lineStrong).frame(width: 2.5); Text(Self.md(String(norm.dropFirst(2)))).font(.system(size: 13)).foregroundStyle(pal.text2).lineSpacing(3) }.padding(.vertical, 2)
                } else if let item = Self.listItem(norm, indent: indent) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) { Text(item.0).foregroundStyle(pal.text3).monospacedDigit(); Text(Self.md(item.1)).lineSpacing(3) }.font(.system(size: 13)).foregroundStyle(pal.text).padding(.leading, CGFloat(4 + indent * 14))
                } else {
                    Text(Self.md(norm)).font(.system(size: 13)).foregroundStyle(pal.text).lineSpacing(3)
                }
            }
        }
    }
}

/// 统一风格的切换核心服务弹窗（支持直连远程服务、带账密地址、连接状态反馈与行内报错，留空即切回内置核心）。
struct SwitchRemoteCoreSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    let onBusyChange: ((Bool) -> Void)?
    let onSuccess: () -> Void
    let onClose: () -> Void

    @State private var urlInput: String
    @State private var isConnecting: Bool = false
    @State private var showSpinner: Bool = false
    @State private var spinnerTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil
    @FocusState private var isFieldFocused: Bool
    #if os(macOS)
    @State private var clearHovered: Bool = false
    #endif

    init(
        initialURL: String,
        onBusyChange: ((Bool) -> Void)? = nil,
        onSuccess: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onBusyChange = onBusyChange
        self.onSuccess = onSuccess
        self.onClose = onClose
        _urlInput = State(initialValue: initialURL)
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    var body: some View {
        let isBuiltIn = urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            #if os(iOS)
            MuzikoModalHeader(title: tr("切换核心服务", "Switch Core Service"), pal: pal, closeDisabled: isConnecting, onClose: { if !isConnecting { onClose() } })
            #endif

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
                    #if os(macOS)
                    let fg = clearHovered ? pal.text : pal.text3
                    let bg = clearHovered ? pal.line : Color.clear
                    #else
                    let fg = pal.text3
                    let bg = Color.clear
                    #endif
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(fg)
                        .frame(width: 24, height: 24)
                        .background(bg, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.muzikoPlain)
                #if os(macOS)
                .onHover { clearHovered = $0 }
                #endif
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
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .muzikoModalCard(pal: pal, state: state, fillHeight: false)
        .interactiveDismissDisabled(isConnecting)
        .onValueChange(of: isConnecting) { onBusyChange?($0) }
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

struct SourcesManageSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    var tabHeight: CGFloat = 388
    var onBusyChange: ((Bool) -> Void)? = nil
    let onClose: () -> Void
    @State private var editMode = false
    @State private var rows: [MuzikoClient.SourceRow]
    @State private var jsonText: String
    @State private var lastSyncedJSON: String
    @State private var tianshu: String
    @State private var errText: String? = nil
    @State private var isBusy = false
    @State private var isSaving = false
    private var pal: WebPalette { state.palette(for: colorScheme) }

    init(
        initial: MuzikoClient.SourcesResult,
        tabHeight: CGFloat = 388,
        onBusyChange: ((Bool) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.tabHeight = tabHeight
        self.onBusyChange = onBusyChange
        self.onClose = onClose
        _rows = State(initialValue: initial.rows)
        _jsonText = State(initialValue: initial.json)
        _lastSyncedJSON = State(initialValue: initial.json)
        _tianshu = State(initialValue: initial.tianshu)
    }

    private func rowGroup(_ id: String) -> String {
        if id.contains(".") { return "" }
        guard let idx = id.firstIndex(of: ":") else { return "_tab" }
        return String(id[..<idx])
    }

    private func runOp(
        raw: String? = nil,
        toggle: String = "",
        del: String = "",
        move: String = "",
        useDefault: Bool = false,
        exitEdit: Bool = false,
        copyAfter: Bool = false
    ) {
        guard !isSaving && !isBusy else { return }
        isBusy = true; errText = nil
        let payload = raw ?? (jsonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : jsonText)
        Task {
            defer { isBusy = false }
            do {
                let r = try await state.manageSources(
                    raw: useDefault ? "" : payload,
                    toggle: toggle,
                    del: del,
                    move: move,
                    useDefault: useDefault,
                    preview: true
                )
                rows = r.rows; jsonText = r.json; lastSyncedJSON = r.json; tianshu = r.tianshu
                if exitEdit { editMode = false }
                if copyAfter { copyToClipboard(r.tianshu.isEmpty ? "{}" : r.tianshu); state.showToast(tr("已复制", "Copied")) }
            } catch {
                errText = error.localizedDescription
            }
        }
    }

    private func save() {
        guard !isSaving && !isBusy else { return }
        isSaving = true; errText = nil
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.isEmpty ? "{}" : jsonText
        Task {
            defer { isSaving = false }
            do {
                _ = try await state.manageSources(raw: raw)
                onClose()
            } catch {
                errText = error.localizedDescription
            }
        }
    }

    private func iconBtn(_ label: String, disabled: Bool = false, interactive: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? pal.text3.opacity(0.45) : pal.text2)
                .frame(width: 24, height: 24)
                .background(pal.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(pal.line, lineWidth: 0.75))
        }
        .buttonStyle(.muzikoPlain)
        .disabled(disabled || !interactive)
    }

    var body: some View {
        let interactive = !isSaving
        let ready = interactive && !isBusy
        var grpFirst: [String: Int] = [:]
        var grpLast: [String: Int] = [:]
        for (i, r) in rows.enumerated() {
            let g = rowGroup(r.id)
            if !g.isEmpty {
                if grpFirst[g] == nil { grpFirst[g] = i }
                grpLast[g] = i
            }
        }
        let switchToSwitches: () -> Void = {
            guard ready, editMode else { return }
            if jsonText == lastSyncedJSON {
                errText = nil
                editMode = false
            } else {
                runOp(exitEdit: true)
            }
        }
        let switchToEdit: () -> Void = {
            guard ready, !editMode else { return }
            editMode = true
        }
        return MuzikoTabbedDialog(
            tabs: [
                (tr("开关", "Switches"), !editMode, switchToSwitches),
                (tr("编辑", "Edit"), editMode, switchToEdit)
            ],
            fallbackTitle: tr("动态音源", "Sources"),
            pal: pal, state: state, tabHeight: tabHeight,
            tabsDisabled: !interactive, closeDisabled: isSaving,
            onClose: { if !isSaving { onClose() } }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let errText { Text(errText).font(.system(size: 12)).foregroundStyle(pal.danger).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                Group {
                    if editMode {
                        MuzikoTextEditorCard(text: $jsonText, placeholder: tr("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / URL"), pal: pal, fontSize: 12, minHeight: 64, noWrap: true, disabled: !interactive)
                    } else {
                        ScrollView {
                            if !rows.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(rows.enumerated()), id: \.element.id) { pos, r in
                                        let g = rowGroup(r.id)
                                        let level = r.id.contains(".") ? 2 : (r.id.contains(":") ? 1 : 0)
                                        VStack(spacing: 0) {
                                            if pos > 0 { Rectangle().fill(pal.line).frame(height: 0.75) }
                                            HStack(spacing: 6) {
                                                Button { runOp(toggle: r.id) } label: {
                                                    HStack(spacing: 6) {
                                                        Image(systemName: r.on ? "checkmark.square.fill" : "square")
                                                            .font(.system(size: 16))
                                                            .foregroundStyle(r.on ? pal.accent : pal.text3)
                                                            .frame(width: 18, height: 18)
                                                        Text(r.label)
                                                            .font(.system(size: 13, weight: level == 0 ? .semibold : .regular))
                                                            .foregroundStyle(level == 2 ? pal.text2 : pal.text)
                                                            .lineLimit(1)
                                                            .frame(maxWidth: .infinity, alignment: .leading)
                                                    }
                                                    .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .disabled(!interactive)
                                                if !g.isEmpty {
                                                    iconBtn("↑", disabled: pos <= (grpFirst[g] ?? pos), interactive: interactive) { runOp(move: r.id + ":up") }
                                                    iconBtn("↓", disabled: pos >= (grpLast[g] ?? pos), interactive: interactive) { runOp(move: r.id + ":down") }
                                                }
                                                iconBtn("✕", disabled: r.id == "library", interactive: interactive) { runOp(del: r.id) }
                                            }
                                            .frame(minHeight: 24)
                                            .padding(.vertical, 6)
                                        }
                                    }
                                }
                                .transaction { $0.animation = nil }
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .muzikoInsetCard(pal: pal, radius: 16)
                            }
                        }
                        .muzikoScrollEdgeDividers(color: pal.line, bleed: 22)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                HStack(spacing: 8) {
                    MuzikoBtn(tr("天书", "Tianshu"), pal: pal, variant: .secondary, size: .sm) {
                        guard ready else { return }
                        if editMode && jsonText != lastSyncedJSON { runOp(copyAfter: true) }
                        else { copyToClipboard(tianshu.isEmpty ? "{}" : tianshu); state.showToast(tr("已复制", "Copied")) }
                    }
                    .disabled(!interactive)
                    MuzikoBtn(tr("默认", "Default"), pal: pal, variant: .secondary, size: .sm) {
                        runOp(raw: "", useDefault: true)
                    }
                    .disabled(!interactive)
                    Spacer()
                    MuzikoBtn(tr("保存", "Save"), pal: pal, variant: .primary, size: .sm, loading: isSaving, action: save)
                        .disabled(!interactive)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .interactiveDismissDisabled(isSaving)
        .onValueChange(of: isSaving) { onBusyChange?($0) }
    }
}

/// 跨 Apple 端统一数据迁移弹窗（用户数据 / 平台账号 / 动态音源：文本天书 + 局域网双向二维码）
struct DataTransferSheet: View {
    enum Tab: Equatable { case text, qr }

    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    let kind: String
    let tabHeight: CGFloat
    var onBusyChange: ((Bool) -> Void)? = nil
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
    @State private var qrExpired: Bool = false
    @State private var pollTask: Task<Void, Never>? = nil
    #if os(iOS)
    @State private var safariItem: IdentifiableURL? = nil
    #endif

    init(kind: String, initialTab: Tab = .qr, tabHeight: CGFloat = 388, onBusyChange: ((Bool) -> Void)? = nil, onImported: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.kind = kind
        self.tabHeight = tabHeight
        self.onBusyChange = onBusyChange
        self.onImported = onImported
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }

    static func kindLabel(for kind: String) -> String {
        switch kind {
        case "vip": return tr("平台账号", "Platform Accounts")
        case "sources": return tr("动态音源", "Dynamic Sources")
        default: return tr("用户数据", "User Data")
        }
    }

    static func windowTitle(for kind: String) -> String {
        let l = kindLabel(for: kind)
        return tr("\(l)迁移", "\(l) Transfer")
    }

    private var kindLabel: String { Self.kindLabel(for: kind) }

    private var textHint: String {
        switch kind {
        case "vip":
            return tr("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste Tianshu / JSON below (contains login credentials)")
        case "sources":
            return tr("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON / 链接导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON / URL below")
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
        sessionID = ""
        qrRefreshing = false
        qrExpired = false
    }

    private func startQR() {
        pollTask?.cancel()
        pollTask = nil
        let isRefresh = (qrImageData != nil)
        qrFailed = false
        qrExpired = false
        if isRefresh {
            qrRefreshing = true
        } else {
            qrStatusText = tr("正在准备局域网传输…", "Starting local transfer…")
        }
        pollTask = Task {
            if Task.isCancelled { return }
            do {
                let res = try await state.transferStart(kind: kind)
                if Task.isCancelled { return }
                sessionID = res.id
                hasLan = res.hasLan
                localUrl = res.localUrl
                let b64 = res.qrPng.components(separatedBy: ",").last ?? res.qrPng
                qrImageData = b64.isEmpty ? nil : Data(base64Encoded: b64)
                qrRefreshing = false
                if isRefresh { state.showToast(tr("二维码已刷新", "QR refreshed")) }
                qrStatusText = res.hasLan
                    ? tr("其他设备扫码，可导出或导入「\(kindLabel)」", "Scan on another device to transfer \(kindLabel)")
                    : tr("未检测到局域网，可点击下方打开迁移页", "No LAN detected — open transfer page below")

                while !Task.isCancelled && tab == .qr && sessionID == res.id {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled || tab != .qr || sessionID != res.id { return }
                    guard let st = try? await state.transferPoll(id: res.id) else { continue }
                    if Task.isCancelled || tab != .qr || sessionID != res.id { return }
                    if st.received {
                        qrStatusText = tr("已接收数据，可继续传输或关闭窗口", "Data received — continue transferring or close")
                        await state.applyTransferImported(kind: st.kind.isEmpty ? kind : st.kind, health: st.health, vips: st.vips)
                        onImported?()
                    }
                    if st.status == "expired" {
                        sessionID = ""
                        qrExpired = true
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
        MuzikoTabbedDialog(
            tabs: [
                (tr("扫码", "Scan"), tab == .qr, { switchTab(.qr) }),
                (tr("天书", "Tianshu"), tab == .text, { switchTab(.text) })
            ],
            fallbackTitle: Self.windowTitle(for: kind),
            pal: pal,
            state: state,
            tabHeight: tabHeight,
            tabsDisabled: isImporting,
            closeDisabled: isImporting,
            onClose: { if !isImporting { onClose() } }
        ) {
            if tab == .text {
                textBody
            } else {
                qrBody
            }
        }
        .interactiveDismissDisabled(isImporting)
        .onValueChange(of: isImporting) { onBusyChange?($0) }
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

            MuzikoTextEditorCard(text: $inputText, placeholder: tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import"), pal: pal, minHeight: 64, disabled: isImporting)
                .onValueChange(of: inputText) { _ in textError = nil }

            if let textError, !textError.isEmpty {
                Text(textError)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.danger)
            }

            HStack(spacing: 8) {
                MuzikoBtn(tr("复制天书", "Copy Tianshu"), pal: pal, variant: .secondary, size: .md, icon: "doc.on.doc", loading: isCopying) {
                    guard !isCopying, !isImporting else { return }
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
                                state.showToast(tr("已复制", "Copied"))
                            }
                        } catch {
                            textError = error.localizedDescription
                        }
                    }
                }
                .disabled(isImporting)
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
            MuzikoQRStageView(imageData: qrImageData, refreshing: qrRefreshing, statusText: qrStatusText, failed: qrFailed, expired: qrExpired, showStage: hasLan, cardSize: min(264, max(160, tabHeight - 110)), pal: pal) { startQR() }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if let url = URL(string: localUrl), !localUrl.isEmpty {
                    MuzikoBtn(tr("打开迁移页", "Open Transfer Page"), pal: pal, variant: .secondary, size: .md, icon: "safari") {
                        #if os(iOS)
                        safariItem = IdentifiableURL(url: url)
                        #elseif os(macOS)
                        NSWorkspace.shared.open(url)
                        #endif
                    }
                }
            }
            .frame(minHeight: MuzikoBtnSize.md.height)
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 账号登录与数据迁移共用的二维码展示区与状态条（统一尺寸、点击刷新、加载/过期/悬停反馈与报错样式）。
struct MuzikoQRStageView: View {
    let imageData: Data?
    let refreshing: Bool
    let statusText: String
    let failed: Bool
    var expired: Bool = false
    var showStage: Bool = true
    var cardSize: CGFloat = 264
    let pal: WebPalette
    let onRefresh: () -> Void
    #if os(macOS)
    @State private var hovered: Bool = false
    #endif

    var body: some View {
        let hasImage = !(imageData?.isEmpty ?? true)
        let isLoading = refreshing || (!hasImage && !failed)
        let needPrompt = !isLoading && (failed || expired)
        VStack(spacing: 10) {
            if showStage {
                let card = RoundedRectangle(cornerRadius: 16, style: .continuous)
                GeometryReader { geo in
                    let side = max(0, min(cardSize, geo.size.width, geo.size.height))
                    let imgSize = max(0, side - min(24, side * 0.2))
                    ZStack {
                        card.fill(Color.white)
                            .overlay(card.stroke(pal.line, lineWidth: 1))
                        if let data = imageData, !data.isEmpty {
                            #if os(macOS)
                            if let img = NSImage(data: data) {
                                Image(nsImage: img).interpolation(.none).resizable().scaledToFit()
                                    .frame(width: imgSize, height: imgSize)
                                    .opacity(refreshing ? 0.25 : (needPrompt ? 0.2 : 1))
                            }
                            #else
                            if let img = UIImage(data: data) {
                                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                                    .frame(width: imgSize, height: imgSize)
                                    .opacity(refreshing ? 0.25 : (needPrompt ? 0.2 : 1))
                            }
                            #endif
                        }
                        if isLoading {
                            ProgressView()
                                .tint(Color(white: 0.25))
                        } else if needPrompt {
                            Label(tr("点击刷新", "Tap to refresh"), systemImage: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(Color.black.opacity(0.76), in: Capsule())
                        } else {
                            #if os(macOS)
                            if hovered {
                                Label(tr("点击刷新", "Click to refresh"), systemImage: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 11).padding(.vertical, 5)
                                    .background(Color.black.opacity(0.72), in: Capsule())
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                                    .padding(.bottom, 12)
                                    .transition(.opacity)
                            }
                            #endif
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(card)
                    .contentShape(card)
                    .onTapGesture { if !isLoading { onRefresh() } }
                    #if os(macOS)
                    .onHover { h in withAnimation(.easeOut(duration: 0.14)) { hovered = h } }
                    .help(tr("点击刷新二维码", "Click to refresh QR"))
                    #endif
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: cardSize)
            } else {
                Spacer(minLength: 16)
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
                    .fixedSize(horizontal: false, vertical: true)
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

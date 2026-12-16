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
    @State private var updateSheetResult: UpdateCheckResult? = nil
    @State private var aboutRows: [[String]] = []
    @State private var aboutSeq: Int = 0
    #if os(macOS)
    @State private var hoveredQuality: AudioQuality? = nil
    @State private var hoveredRemoteAddr: Bool = false
    #endif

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



    public var body: some View {
        let hPad: CGFloat = isCompactWidth ? 16 : 22
        VStack(spacing: 0) {
            if onClose != nil {
                MuzikoModalHeader(title: tr("偏好设置", "Settings"), pal: pal, onClose: onClose)
                    .padding(.horizontal, hPad)
                    .padding(.top, 18)
                    .padding(.bottom, 14)
                    #if os(macOS)
                    .muzikoMeasureHeight($headerHeight)
                    #endif
                    .zIndex(10)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    appSettingsSection
                    aboutInfoSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, hPad)
                .padding(.top, onClose == nil ? 16 : 0)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        .onAppear {
            state.activeTheme.applySystemAppearance()
            reloadAbout()
        }
        .onValueChange(of: "\(state.features.remoteURL)|\(state.isConnected)|\(state.favorites.count)|\(state.playlists.count)|\(state.history.count)") { _ in
            reloadAbout()
        }
        #if os(macOS)
        .onValueChange(of: showSwitchCoreSheet) { on in
            guard on else { return }
            showSwitchCoreSheet = false
            MacDialogHost.shared.present(id: "switch_core", title: tr("切换核心服务", "Switch Core Service"), width: 460, height: 220) { close in
                SwitchRemoteCoreSheet(initialURL: state.features.remoteURL, onSuccess: close, onClose: close).environmentObject(state)
            }
        }
        .onValueChange(of: showSourcesSheet) { on in
            guard on else { return }
            showSourcesSheet = false
            MacDialogHost.shared.present(id: "sources", title: tr("动态音源", "Sources"), width: 580, height: 560) { close in
                SourcesManageSheet(onClose: close).environmentObject(state)
            }
        }
        .onValueChange(of: showVIPSheet) { on in
            guard on else { return }
            showVIPSheet = false
            MacDialogHost.shared.present(id: "vip", title: tr("平台账号", "Accounts"), width: 500, height: 500) { close in
                AppleVIPSheet(onClose: close).environmentObject(state).environmentObject(player)
            }
        }
        .onValueChange(of: transferTarget?.id) { _ in
            guard let target = transferTarget else { return }
            transferTarget = nil
            let title = DataTransferSheet.windowTitle(for: target.kind)
            MacDialogHost.shared.present(id: "transfer_" + target.kind, title: title, width: 500, height: 500) { close in
                DataTransferSheet(kind: target.kind, initialTab: .qr, onClose: close).environmentObject(state)
            }
        }
        .onValueChange(of: updateSheetResult?.latestVersion) { _ in
            guard let res = updateSheetResult else { return }
            updateSheetResult = nil
            MacDialogHost.shared.present(id: "update", title: tr("发现新版本", "Update Available"), width: 520, height: 440) { close in
                UpdateSheet(result: res, onClose: close).environmentObject(state)
            }
        }
        #else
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
                    HStack(spacing: 2) {
                        ForEach(AudioQuality.allCases) { q in
                            let active = (player.audioQuality == q)
                            #if os(macOS)
                            let isHovered = (hoveredQuality == q && !active)
                            let fg = active ? pal.chipActiveFg : (isHovered ? pal.text : pal.text2)
                            let bg = active ? pal.chipActiveBg : (isHovered ? pal.cardHover : Color.clear)
                            #else
                            let fg = active ? pal.chipActiveFg : pal.text2
                            let bg = active ? pal.chipActiveBg : Color.clear
                            #endif
                            Button {
                                player.audioQuality = q
                                state.showToast(tr("音质已切换：\(q.label)", "Quality: \(q.label)"))
                            } label: {
                                Text(q.label)
                                    .font(.system(size: MuzikoBtnSize.sm.fontSize, weight: .medium))
                                    .foregroundStyle(fg)
                                    .lineLimit(1)
                                    .padding(.horizontal, 11)
                                    .frame(height: MuzikoBtnSize.sm.height - 6)
                                    .background(bg, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.muzikoPlain)
                            #if os(macOS)
                            .onHover { hoveredQuality = $0 ? q : (hoveredQuality == q ? nil : hoveredQuality) }
                            #endif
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
                            MuzikoBtn(AppState.normalizedVersion(res.latestVersion), pal: pal, variant: .primary, size: .sm, minWidth: Self.settingBtnMinWidth) { updateSheetResult = res }
                        } else {
                    MuzikoBtn(tr("检查", "Check"), pal: pal, variant: .secondary, size: .sm, icon: "arrow.clockwise", loading: state.isCheckingUpdate, minWidth: Self.settingBtnMinWidth) {
                        guard !state.isCheckingUpdate else { return }; Task { if let res = await state.checkForUpdatesManually(), res.hasUpdate { updateSheetResult = res } }
                    }.allowsHitTesting(!state.isCheckingUpdate)
                        }
                    }.fixedSize(horizontal: true, vertical: false)
                }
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
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
        }
    }

    // MARK: - Helpers

    private func reloadAbout() {
        aboutSeq += 1
        let seq = aboutSeq
        if !state.features.isRemote {
            aboutRows = (try? EmbeddedCoreManager.shared.invoke("about"))?["rows"] as? [[String]] ?? []
            return
        }
        aboutRows = []
        guard state.features.remoteError.isEmpty else { return }
        Task.detached {
            let rows = (try? EmbeddedCoreManager.shared.invoke("about"))?["rows"] as? [[String]] ?? []
            await MainActor.run { if seq == aboutSeq { aboutRows = rows } }
        }
    }

    private struct TransferKindTarget: Identifiable {
        let id: String
        var kind: String { id }
        init(kind: String) { self.id = kind }
    }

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
    let result: UpdateCheckResult; let onClose: () -> Void; private var pal: WebPalette { state.palette(for: colorScheme) }

    var body: some View {
        let t: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let cur = AppState.normalizedVersion(result.currentVersion), latest = AppState.normalizedVersion(result.latestVersion)
        let date = String(t(result.publishedAt).prefix(10)), notes = t(result.releaseNotes), pageURL = URL(string: t(result.releaseUrl)), dlURL = URL(string: t(result.downloadUrl))
        let box = RoundedRectangle(cornerRadius: 14, style: .continuous)
        #if os(macOS)
        let primaryURL = dlURL ?? pageURL, primaryTitle = tr("下载更新", "Download Update"), primaryIcon = "arrow.down.circle", assetMeta = [result.assetName, result.assetSize > 0 ? ByteCountFormatter.string(fromByteCount: result.assetSize, countStyle: .file) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        #else
        let primaryURL = pageURL ?? dlURL, primaryTitle = tr("前往下载", "Go to Download"), primaryIcon = "arrow.up.right.square"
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
            }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).background(pal.bg, in: box).overlay(box.stroke(pal.line, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("更新内容", "Release Notes")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(pal.text3)
                ScrollView(.vertical, showsIndicators: true) {
                    Group { if notes.isEmpty { Text(tr("暂无更新说明", "No release notes provided.")).font(.system(size: 13)).foregroundStyle(pal.text3) } else { releaseNotesView(notes) } }
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(14)
                }.frame(minHeight: 150, maxHeight: .infinity).background(pal.bg, in: box).overlay(box.stroke(pal.line, lineWidth: 1))
            }
            HStack(spacing: 8) {
                MuzikoBtn(tr("忽略此版本", "Ignore"), pal: pal, variant: .secondary, size: .md) { state.ignoreUpdateVersion(result.latestVersion); onClose() }
                Spacer(minLength: 4)
                if let pageURL { MuzikoBtn(tr("查看发布页", "Release Page"), pal: pal, variant: .secondary, size: .md, icon: "safari") { openURL(pageURL) } }
                MuzikoBtn(primaryTitle, pal: pal, variant: .primary, size: .md, icon: primaryIcon) { if let primaryURL { openURL(primaryURL) } }.disabled(primaryURL == nil)
            }.padding(.top, 2)
        }.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 22)
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(pal.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme).tint(pal.accent)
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
    #if os(macOS)
    @State private var clearHovered: Bool = false
    #endif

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
            #if os(iOS)
            MuzikoModalHeader(title: tr("切换核心服务", "Switch Core Service"), pal: pal)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @State private var lastSyncedJSON = ""
    @State private var tianshu = ""
    @State private var errText: String? = nil
    @State private var isLoaded = false
    @State private var isBusy = false
    @State private var isSaving = false
    private var pal: WebPalette { state.palette(for: colorScheme) }

    private func rowGroup(_ id: String) -> String {
        if id.contains(".") { return "" }
        guard let idx = id.firstIndex(of: ":") else { return "_tab" }
        return String(id[..<idx])
    }

    private func load() {
        guard !isLoaded && !isBusy else { return }
        isBusy = true
        errText = nil
        Task {
            defer { isBusy = false }
            do {
                let r = try await state.manageSources()
                rows = r.rows; jsonText = r.json; lastSyncedJSON = r.json; tianshu = r.tianshu
                isLoaded = true
            } catch {
                state.showToast(error.localizedDescription, isError: true)
                onClose()
            }
        }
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
        guard isLoaded && !isSaving && !isBusy else { return }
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
        guard isLoaded && !isSaving && !isBusy else { return }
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

    private func iconBtn(_ label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? pal.text3.opacity(0.45) : pal.text2)
                .frame(width: 24, height: 24)
                .background(pal.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(pal.line, lineWidth: 0.75))
        }
        .buttonStyle(.muzikoPlain)
        .disabled(disabled || isSaving || isBusy)
    }

    var body: some View {
        let ready = isLoaded && !isSaving && !isBusy
        var grpFirst: [String: Int] = [:]
        var grpLast: [String: Int] = [:]
        for (i, r) in rows.enumerated() {
            let g = rowGroup(r.id)
            if !g.isEmpty {
                if grpFirst[g] == nil { grpFirst[g] = i }
                grpLast[g] = i
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            MuzikoModalHeader(title: tr("动态音源", "Sources"), pal: pal, closeDisabled: isSaving, onClose: { if !isSaving { onClose() } })
            #endif
            if let errText { Text(errText).font(.system(size: 12)).foregroundStyle(pal.danger) }
            Group {
                if editMode {
                    TextEditor(text: $jsonText).font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text)
                        .scrollContentBackground(.hidden).noWrapEditor(jsonText, size: 12).padding(6)
                        .overlay(alignment: .topLeading) {
                            if jsonText.isEmpty {
                                Text(tr("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / URL"))
                                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(pal.text3).padding(11).allowsHitTesting(false)
                            }
                        }
                        .disabled(!ready)
                        .background(pal.bg, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(pal.line, lineWidth: 1))
                } else if !isLoaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { pos, r in
                                    let g = rowGroup(r.id)
                                    let level = r.id.contains(".") ? 2 : (r.id.contains(":") ? 1 : 0)
                                    if pos > 0 { Rectangle().fill(pal.line).frame(height: 0.75) }
                                    HStack(spacing: 6) {
                                        Button { runOp(toggle: r.id) } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: r.on ? "checkmark.square.fill" : "square")
                                                    .font(.system(size: 16))
                                                    .foregroundStyle(r.on ? pal.accent : pal.text3)
                                                Text(r.label)
                                                    .font(.system(size: 13, weight: level == 0 ? .semibold : .regular))
                                                    .foregroundStyle(level == 2 ? pal.text2 : pal.text)
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.muzikoPlain)
                                        .disabled(!ready)
                                        if !g.isEmpty {
                                            iconBtn("↑", disabled: pos <= (grpFirst[g] ?? pos)) { runOp(move: r.id + ":up") }
                                            iconBtn("↓", disabled: pos >= (grpLast[g] ?? pos)) { runOp(move: r.id + ":down") }
                                        }
                                        iconBtn("✕", disabled: r.id == "library") { runOp(del: r.id) }
                                    }.padding(.vertical, 6)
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
                MuzikoBtn(tr("天书", "Tianshu"), pal: pal, variant: .secondary, size: .sm) {
                    if editMode && jsonText != lastSyncedJSON { runOp(copyAfter: true) }
                    else { copyToClipboard(tianshu.isEmpty ? "{}" : tianshu); state.showToast(tr("已复制", "Copied")) }
                }
                .disabled(!ready)
                MuzikoBtn(tr("默认", "Default"), pal: pal, variant: .secondary, size: .sm) {
                    runOp(raw: "", useDefault: true)
                }
                .disabled(!ready)
                Spacer()
                MuzikoBtn(editMode ? tr("开关", "Switches") : tr("编辑", "Edit"), pal: pal, variant: .secondary, size: .sm) {
                    if editMode {
                        if jsonText == lastSyncedJSON {
                            errText = nil
                            editMode = false
                        } else {
                            runOp(exitEdit: true)
                        }
                    } else {
                        editMode = true
                    }
                }
                .disabled(!ready)
                MuzikoBtn(tr("保存", "Save"), pal: pal, variant: .primary, size: .sm, loading: isSaving, action: save)
                    .disabled(!ready)
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(pal.card)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(pal.card.ignoresSafeArea())
        #endif
        .interactiveDismissDisabled(isSaving)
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
    }

    private func startQR() {
        pollTask?.cancel()
        pollTask = nil
        let isRefresh = (qrImageData != nil)
        qrFailed = false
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
            #if os(macOS)
            MuzikoSegmentBar(items: [
                (tr("扫码", "Scan"), tab == .qr, { switchTab(.qr) }),
                (tr("天书", "Tianshu"), tab == .text, { switchTab(.text) })
            ], pal: pal)
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 12)
            #else
            MuzikoModalHeader(pal: pal, onClose: onClose) {
                MuzikoSegmentBar(items: [
                    (tr("扫码", "Scan"), tab == .qr, { switchTab(.qr) }),
                    (tr("天书", "Tianshu"), tab == .text, { switchTab(.text) })
                ], pal: pal)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)
            #endif

            if tab == .text {
                textBody
            } else {
                qrBody
            }
        }
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    .onValueChange(of: inputText) { _ in textError = nil }
            }
            .frame(minHeight: 120, maxHeight: .infinity)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))

            if let textError, !textError.isEmpty {
                Text(textError)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.danger)
            }

            HStack(spacing: 8) {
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
                    MuzikoBtn(tr("打开迁移页", "Open Transfer Page"), pal: pal, variant: .secondary, size: .md, icon: "safari") {
                        safariItem = IdentifiableURL(url: url)
                    }
                }
                #elseif os(macOS)
                if let url = URL(string: localUrl), !localUrl.isEmpty {
                    MuzikoBtn(tr("打开迁移页", "Open Transfer Page"), pal: pal, variant: .secondary, size: .md, icon: "safari") {
                        NSWorkspace.shared.open(url)
                    }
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
                        .frame(width: 288, height: 288)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    if let data = imageData, !data.isEmpty {
                        #if os(macOS)
                        if let img = NSImage(data: data) {
                            Image(nsImage: img).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 264, height: 264)
                                .opacity(refreshing ? 0.35 : 1)
                        }
                        #else
                        if let img = UIImage(data: data) {
                            Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                                .frame(width: 264, height: 264)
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

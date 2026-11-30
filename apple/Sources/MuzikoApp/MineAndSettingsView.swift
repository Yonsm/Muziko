import SwiftUI
import MuzikoCore
import UniformTypeIdentifiers
#if os(iOS)
import WebKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS) || os(macOS)
struct MuzikoBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

#if os(tvOS)
private enum MobileMineMode: Equatable {
    case favorites
    case podcasts
    case radios
    case history
    case playlist(String)
}

/// iOS / iPadOS / tvOS「我的」页（全面对标 Web / macOS #panel-mine）：
/// - 接入 5 套 WebPalette 主题，顶栏提供品牌「关于与主题」入口、数据（导出/导入/清除）、下载与播放
/// - 横向胶囊切换「我的收藏 / 最近播放 / 自建歌单 / + 新建歌单」，曲目直接展示在圆角卡片容器内
public struct MineAndSettingsView: View {
    @EnvironmentObject private var store: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var mode: MobileMineMode = .favorites
    @State private var showAboutSheet: Bool = false
    @State private var showNewPlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""
    @State private var showRenamePlaylistAlert: Bool = false
    @State private var renamePlaylistName: String = ""
    @State private var showDeletePlaylistConfirm: Bool = false
    @State private var showClearConfirm: Bool = false

    public init() {}

    private var pal: WebPalette { WebPalette(theme: MuzikoWebTheme(rawValue: store.themeRaw) ?? .auto, colorScheme: colorScheme) }

    private var activeTracks: [TrackItem] {
        switch mode {
        case .favorites: return store.favorites
        case .podcasts: return store.podcastFavEpisodes
        case .radios: return store.radioSubs
        case .history: return store.history
        case .playlist(let pid):
            return store.playlists.first(where: { $0.id == pid })?.items ?? []
        }
    }

    private var activePlaylist: PlaylistInfo? {
        if case .playlist(let pid) = mode {
            return store.playlists.first(where: { $0.id == pid })
        }
        return nil
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 胶囊筛选栏（我的收藏 / 最近播放 / 自建歌单 / + 新建歌单）
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        mineChip(tr("最近播放", "Recent"), active: mode == .history) {
                            mode = .history
                            store.setMineTab("hist")
                        }
                        let favTitle = store.favorites.isEmpty ? tr("音乐收藏", "Music") : tr("音乐收藏 (\(store.favorites.count))", "Music (\(store.favorites.count))")
                        mineChip(favTitle, active: mode == .favorites) {
                            mode = .favorites
                            store.setMineTab("fav")
                        }
                        if store.features.podcast {
                            let podTotal = store.podcastFavEpisodes.count + store.podcastSubs.count
                            let podTitle = podTotal == 0 ? tr("播客收藏", "Podcasts") : tr("播客收藏 (\(podTotal))", "Podcasts (\(podTotal))")
                            mineChip(podTitle, active: mode == .podcasts) {
                                mode = .podcasts
                                store.setMineTab("podcasts")
                            }
                        }
                        if store.features.radio {
                            let radTitle = store.radioSubs.isEmpty ? tr("电台收藏", "Radio") : tr("电台收藏 (\(store.radioSubs.count))", "Radio (\(store.radioSubs.count))")
                            mineChip(radTitle, active: mode == .radios) {
                                mode = .radios
                                store.setMineTab("radios")
                            }
                        }

                        ForEach(store.playlists) { pl in
                            let lbl = pl.items.isEmpty ? pl.name : "\(pl.name) (\(pl.items.count))"
                            mineChip(lbl, active: mode == .playlist(pl.id)) {
                                mode = .playlist(pl.id)
                            }
                        }

                        mineChip(tr("+ 新建歌单", "+ New Playlist"), active: false) {
                            newPlaylistName = ""
                            showNewPlaylistAlert = true
                        }

                        if let pl = activePlaylist {
                            mineChip(tr("重新命名", "Rename"), active: false) {
                                renamePlaylistName = pl.name
                                showRenamePlaylistAlert = true
                            }
                            mineChip(tr("删除歌单", "Delete"), active: false) {
                                showDeletePlaylistConfirm = true
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }

                // 曲目列表大卡片容器
                VStack(spacing: 2) {
                    if mode == .podcasts {
                        if store.podcastSubs.isEmpty && store.podcastFavEpisodes.isEmpty {
                            Text(tr("暂无播客收藏，在播客页或播放条点击爱心即可收录", "No favorite podcasts yet — tap the heart on Now Playing to save"))
                                .font(.system(size: 14.5))
                                .foregroundStyle(pal.text3)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 52)
                                .padding(.horizontal, 16)
                        } else {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(store.podcastFavEpisodes.enumerated()), id: \.element.id) { idx, ep in
                                    TrackRowView(
                                        track: ep,
                                        index: idx,
                                        onPlay: { store.playTracks(store.podcastFavEpisodes, startIndex: idx) }
                                    )
                                }
                                ForEach(store.podcastSubs) { feed in
                                    HStack(spacing: 12) {
                                        NavigationLink {
                                            PodcastEpisodesDetailView(feed: feed)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "mic.fill")
                                                    .foregroundStyle(pal.accent)
                                                    .frame(width: 36, height: 36)
                                                    .background(pal.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(feed.name)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(pal.text)
                                                        .lineLimit(1)
                                                    Text(feed.category.isEmpty ? tr("播客", "Podcast") : feed.category)
                                                        .font(.caption)
                                                        .foregroundStyle(pal.text2)
                                                }
                                                Spacer()
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        Button {
                                            _ = store.togglePodcastSub(feed)
                                        } label: {
                                            Image(systemName: "heart.fill")
                                                .foregroundStyle(pal.accent)
                                        }
                                        .buttonStyle(.plain)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(pal.text3)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                }
                            }
                        }
                    } else if activeTracks.isEmpty {
                        let emptyMsg: String = {
                            switch mode {
                            case .favorites: return tr("暂无收藏，在播放条或播放页点击爱心即可收藏", "No favorites yet — tap the heart on Now Playing")
                            case .podcasts: return tr("暂无播客收藏，在播客页或播放条点击爱心即可收录", "No favorite podcasts yet — tap the heart on Now Playing")
                            case .radios: return tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet — tap the heart on Now Playing")
                            case .history: return tr("暂无最近播放记录", "No recent plays")
                            case .playlist: return tr("歌单为空，在正在播放页点「加入歌单」即可添加曲目", "Playlist is empty — add tracks from Now Playing")
                            }
                        }()
                        Text(emptyMsg)
                            .font(.system(size: 14.5))
                            .foregroundStyle(pal.text3)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 52)
                            .padding(.horizontal, 16)
                    } else {
                        let plID = activePlaylist?.id
                        LazyVStack(spacing: 2) {
                            ForEach(Array(activeTracks.enumerated()), id: \.element.id) { idx, item in
                                TrackRowView(
                                    track: item,
                                    index: idx,
                                    onPlay: {
                                        if mode == .radios { store.playTracks([activeTracks[idx]], startIndex: 0) }
                                        else { store.playTracks(activeTracks, startIndex: idx) }
                                    },
                                    onRemoveFromPlaylist: plID.map { pid in
                                        { Task { await store.removeFromPlaylist(playlistID: pid, trackKey: item.key) } }
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(pal.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(pal.line, lineWidth: 1))
                .shadow(color: pal.shadowColor, radius: 10, y: 3)
                .padding(.horizontal, 14)

                // tvOS 遥控器便捷区：5 色主题切换与关于入口
                HStack(spacing: 16) {
                    MuzikoThemeDotsView(
                        themeRaw: Binding(get: { store.themeRaw }, set: { store.setTheme($0) }),
                        palette: pal
                    )
                    Spacer()
                    Button(tr("关于众乐乐", "About Muziko")) { showAboutSheet = true }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .padding(.top, 10)
            .padding(.bottom, 150)
        }
        .background(pal.bg.ignoresSafeArea())
        .navigationTitle(tr("我的", "Mine"))
        .toolbar {
            ToolbarItemGroup {
                if store.features.canWriteLibrary {
                    Button {
                        store.enqueueDownloads(activeTracks)
                    } label: {
                        Label(tr("下载", "Download"), systemImage: "arrow.down.circle")
                    }
                    .disabled(!activeTracks.contains(where: \.isDownloadable))
                }
                Button {
                    showClearConfirm = true
                } label: {
                    Label(tr("清除数据", "Clear Data"), systemImage: "trash")
                }
            }
        }
        .onAppear {
            let t = store.resolvedMineTab()
            mode = t == "hist" ? .history : (t == "podcasts" ? .podcasts : (t == "radios" ? .radios : .favorites))
        }
        .sheet(isPresented: $showAboutSheet) {
            SettingsView(onClose: { showAboutSheet = false })
                .environmentObject(store)
                .environmentObject(player)
        }
        .alert(tr("新建歌单", "New Playlist"), isPresented: $showNewPlaylistAlert) {
            TextField(tr("歌单名称", "Playlist name"), text: $newPlaylistName)
            Button(tr("取消", "Cancel"), role: .cancel) { newPlaylistName = "" }
            Button(tr("创建", "Create")) {
                let name = newPlaylistName
                newPlaylistName = ""
                guard !name.isEmpty else { return }
                Task {
                    await store.createPlaylist(name: name)
                    if let created = store.playlists.first(where: { $0.name == name }) {
                        mode = .playlist(created.id)
                    }
                }
            }
        }
        .alert(tr("重命名歌单", "Rename Playlist"), isPresented: $showRenamePlaylistAlert) {
            TextField(tr("新歌单名称", "New playlist name"), text: $renamePlaylistName)
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("保存", "Save")) {
                if let pl = activePlaylist {
                    let next = renamePlaylistName
                    Task { await store.renamePlaylist(id: pl.id, name: next) }
                }
            }
        }
        .alert(tr("删除歌单", "Delete Playlist"), isPresented: $showDeletePlaylistConfirm) {
            Button(tr("删除", "Delete"), role: .destructive) {
                if let pl = activePlaylist {
                    mode = .favorites
                    store.setMineTab("fav")
                    Task { await store.deletePlaylist(pl) }
                }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("确定删除歌单「\(activePlaylist?.name ?? "")」？此操作不可撤销。", "Delete playlist \"\(activePlaylist?.name ?? "")\"? This cannot be undone."))
        }
        .alert(tr("清除数据", "Clear Data"), isPresented: $showClearConfirm) {
            Button(tr("清空", "Clear"), role: .destructive) {
                Task { await store.clearAllPersonalData() }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("确定清空所有收藏、历史、歌单、进度与设置吗？此操作不可撤销。", "Clear all favorites, history, playlists, progress, and settings? This cannot be undone."))
        }
    }

    private func mineChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(active ? pal.chipActiveBg : pal.card, in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : pal.line, lineWidth: 1))
                .shadow(color: active ? .clear : pal.shadowColor, radius: 4, y: 1)
        }
        .buttonStyle(.plain)
    }
}
#endif

/// 跨 Apple 端（macOS / iOS / iPadOS / tvOS）Web 对齐版会员与音质弹窗（#vipModal 原生对标）
public struct AppleVIPSheet: View {
    @EnvironmentObject private var store: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    public let onClose: () -> Void

    @State private var editingPlatform: String? = nil
    @State private var webLoginPlatform: String? = nil
    @State private var qrLoginPlatform: String? = nil
    @State private var qrImageData: Data? = nil
    @State private var qrRefreshing: Bool = false
    @State private var qrStatusText: String = ""
    @State private var qrPollTask: Task<Void, Never>? = nil
    @State private var cookieInput: String = ""
    @State private var isSaving: Bool = false
    @State private var webManualReadTick: Int = 0
    @FocusState private var isCookieFocused: Bool

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    private var pal: WebPalette { store.palette(for: colorScheme) }
    private var activePlatforms: [SourceMeta] { store.features.vipSourceMetas }
    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    private var currentMeta: SourceMeta? {
        editingPlatform.flatMap { pid in activePlatforms.first(where: { $0.id == pid }) }
    }

    private var currentWebMeta: SourceMeta? {
        webLoginPlatform.flatMap { pid in activePlatforms.first(where: { $0.id == pid }) }
    }

    private var currentQrMeta: SourceMeta? {
        qrLoginPlatform.flatMap { pid in activePlatforms.first(where: { $0.id == pid }) }
    }

    private var modalTitle: String {
        if let meta = currentQrMeta { return tr("扫码登录 · \(meta.name)", "QR Sign-in · \(meta.name)") }
        if let meta = currentWebMeta { return tr("网页登录 · \(meta.name)", "Web login · \(meta.name)") }
        if let meta = currentMeta { return tr("输入凭据 · \(meta.name)", "Enter Credentials · \(meta.name)") }
        return tr("会员登录", "Member login")
    }

    private func stopQrLogin() {
        qrPollTask?.cancel()
        qrPollTask = nil
        qrLoginPlatform = nil
        qrImageData = nil
        qrRefreshing = false
        qrStatusText = ""
    }

    private func startQrLogin(for meta: SourceMeta) {
        qrPollTask?.cancel()
        let isRefresh = (qrLoginPlatform == meta.id && qrImageData != nil)
        editingPlatform = nil
        webLoginPlatform = nil
        qrLoginPlatform = meta.id
        if isRefresh {
            qrRefreshing = true
        } else {
            qrImageData = nil
            qrRefreshing = false
        }
        qrStatusText = tr("正在获取二维码...", "Loading QR code...")
        qrPollTask = Task {
            do {
                let started = try await store.startVipQr(platform: meta.id)
                if Task.isCancelled || qrLoginPlatform != meta.id { return }
                qrImageData = started.imageData
                qrRefreshing = false
                qrStatusText = tr("等待扫码…", "Waiting for scan…")
                while !Task.isCancelled && qrLoginPlatform == meta.id {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled || qrLoginPlatform != meta.id { return }
                    guard let res = try? await store.pollVipQr(platform: meta.id, id: started.id) else { continue }
                    if Task.isCancelled || qrLoginPlatform != meta.id { return }
                    switch res.status {
                    case "scanned":
                        qrStatusText = tr("已扫码，请在手机上确认登录", "Scanned — confirm on your phone")
                    case "expired":
                        qrStatusText = tr("二维码已过期，请点击刷新", "QR code expired — tap Refresh")
                        return
                    case "failed":
                        qrStatusText = res.message.isEmpty ? tr("扫码受限，请改用输入凭据", "QR login blocked — use Enter Credentials") : res.message
                        return
                    case "ok":
                        stopQrLogin()
                        return
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled && qrLoginPlatform == meta.id {
                    qrRefreshing = false
                    qrStatusText = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private func qrImageView(_ data: Data) -> some View {
        #if os(macOS)
        if let img = NSImage(data: data) {
            Image(nsImage: img)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        }
        #else
        if let img = UIImage(data: data) {
            Image(uiImage: img)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        }
        #endif
    }

    public var body: some View {
        let vipMap = Dictionary(uniqueKeysWithValues: store.vips.map { ($0.platform, $0) })
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(modalTitle)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(pal.text)
                Spacer(minLength: 8)
                MuzikoModalCloseButton(pal: pal) {
                    stopQrLogin()
                    onClose()
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)

            if let meta = currentQrMeta {
                VStack(spacing: 14) {
                    Group {
                        #if os(iOS)
                        Text(tr("请使用另一台手机的对应 App 扫码登录", "Scan with the platform app on another phone"))
                        #else
                        Text(tr("请使用对应的手机 App 扫描下方二维码并确认登录", "Scan the QR code below with the corresponding mobile app and confirm sign-in"))
                        #endif
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(pal.text2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 210, height: 210)
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(pal.line, lineWidth: 1))
                        if let data = qrImageData, !data.isEmpty {
                            qrImageView(data)
                                .frame(width: 192, height: 192)
                                .opacity(qrRefreshing ? 0.35 : 1)
                        } else {
                            ProgressView()
                        }
                    }
                    .padding(.vertical, 4)

                    Text(qrStatusText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.text2)
                        .multilineTextAlignment(.center)

                    Spacer(minLength: 4)

                    HStack(spacing: 8) {
                        MuzikoBtn(tr("刷新二维码", "Refresh QR"), pal: pal, variant: .secondary, size: .md) {
                            startQrLogin(for: meta)
                        }
                        Spacer(minLength: 4)
                        MuzikoBtn(tr("返回", "Back"), pal: pal, variant: .secondary, size: .md) {
                            stopQrLogin()
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
            } else {
                #if os(iOS)
                if let meta = currentWebMeta {
                    VStack(spacing: 10) {
                        PlatformWebLoginView(
                            meta: meta,
                            manualReadTick: webManualReadTick,
                            onCaptured: { capturedCookie in
                                guard webLoginPlatform == meta.id else { return }
                                webLoginPlatform = nil
                                Task { await store.saveVip(platform: meta.id, cookie: capturedCookie, nickname: "") }
                            },
                            onManualNotReady: {
                                store.showToast(tr("尚未检测到登录凭据，请先完成登录或改用输入凭据", "No credentials detected yet — finish signing in or enter credentials"))
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.line, lineWidth: 1))

                        HStack(alignment: .center, spacing: 8) {
                            Text(tr("登录完成后将自动捕获，也可手动读取", "Auto-captures after sign-in, or read manually"))
                                .font(.system(size: 12))
                                .foregroundStyle(pal.text3)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            MuzikoBtn(tr("返回", "Back"), pal: pal, variant: .secondary, size: .md) {
                                webLoginPlatform = nil
                            }
                            MuzikoBtn(tr("我已登录", "Read Cookie"), pal: pal, variant: .primary, size: .md) {
                                webManualReadTick += 1
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
                } else {
                    vipScrollBody(vipMap: vipMap)
                }
                #else
                vipScrollBody(vipMap: vipMap)
                #endif
            }
        }
        .onDisappear { stopQrLogin() }
        #if os(macOS)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(store.resolvedPreferredColorScheme)
        .tint(pal.accent)
        #if os(macOS)
        .frame(width: 520, height: macOSSheetHeight)
        #endif
    }

    #if os(macOS)
    private var macOSSheetHeight: CGFloat {
        if currentQrMeta != nil { return 430 }
        if currentMeta != nil { return 360 }
        return min(580, max(280, CGFloat(158 + activePlatforms.count * 64)))
    }
    #endif

    @ViewBuilder
    private func vipScrollBody(vipMap: [String: VIPStatus]) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text(currentMeta == nil
                     ? tr("支持扫码或输入凭据登录各平台会员；凭据仅保存在本机", "Sign in with QR or credentials; credentials stay local")
                     : tr("凭据仅保存在本机，登录成功后立即生效", "Credentials are stored locally and take effect immediately"))
                    .font(.system(size: 13))
                    .foregroundStyle(pal.text2)
                    .fixedSize(horizontal: false, vertical: true)

                    // 音质分段切换
                    HStack(spacing: 10) {
                        Text(tr("音质", "Quality"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(pal.text2)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 3) {
                                ForEach(AudioQuality.allCases) { q in
                                    let active = (player.audioQuality == q)
                                    Button {
                                        player.audioQuality = q
                                        store.showToast(tr("音质已切换：\(q.label)", "Quality: \(q.label)"))
                                    } label: {
                                        Text(q.label)
                                            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? pal.chipActiveFg : pal.text2)
                                            .lineLimit(1)
                                            .padding(.horizontal, isCompactWidth ? 10 : 12)
                                            .frame(height: 28)
                                            .background(active ? pal.chipActiveBg : Color.clear, in: Capsule())
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.muzikoPlain)
                                }
                            }
                            .padding(3)
                            .background(pal.bg, in: Capsule())
                            .overlay(Capsule().stroke(pal.line, lineWidth: 1))
                        }
                    }

                    if let meta = currentMeta {
                        VStack(alignment: .leading, spacing: 10) {
                            if !meta.manualHint.isEmpty {
                                Text(meta.manualHint)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(pal.text2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            TextField(tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL"), text: $cookieInput, axis: .vertical)
                                .textFieldStyle(.plain)
                                .lineLimit(4...7)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(pal.text)
                                .padding(12)
                                .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
                                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .simultaneousGesture(TapGesture().onEnded { isCookieFocused = true })
                                .focused($isCookieFocused)
                        }
                    } else {
                        VStack(spacing: 8) {
                            ForEach(activePlatforms, id: \.id) { pf in
                                let vip = vipMap[pf.id]
                                let loggedIn = vip?.loggedIn ?? false
                                let st = vip?.tokenState ?? (loggedIn ? .untested : .none)
                                let tint = statusColor(st)
                                let canEditVip = store.features.remoteUser.isEmpty
                                HStack(alignment: .center, spacing: 12) {
                                    Text(pf.short)
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(loggedIn ? tint : pal.text3)
                                        .frame(width: 42, height: 42)
                                        .background(loggedIn ? tint.opacity(0.14) : pal.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(loggedIn ? Color.clear : pal.line, lineWidth: 1))

                                    VStack(alignment: .leading, spacing: 7) {
                                        if let vip, loggedIn {
                                            HStack(spacing: 6) {
                                                Circle().fill(tint).frame(width: 6, height: 6)
                                                Text(statusSummary(for: vip, state: st))
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                    .foregroundStyle(tint)
                                                    .lineLimit(1)
                                            }
                                        } else {
                                            Text(canEditVip ? tr("未登录", "Not signed in") : tr("会员凭据由主用户统一管理", "Managed by primary user"))
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(pal.text3)
                                                .lineLimit(1)
                                        }

                                        if canEditVip {
                                            HStack(spacing: 6) {
                                                #if os(iOS)
                                                if pf.supportsWebLogin {
                                                    vipActionPill(tr("登录", "Sign in")) {
                                                        stopQrLogin()
                                                        editingPlatform = nil
                                                        webLoginPlatform = pf.id
                                                    }
                                                }
                                                #endif
                                                vipActionPill(tr("输入", "Input")) {
                                                    stopQrLogin()
                                                    webLoginPlatform = nil
                                                    cookieInput = ""
                                                    editingPlatform = pf.id
                                                }
                                                if pf.supportsQr {
                                                    vipActionPill(tr("扫码", "QR")) {
                                                        startQrLogin(for: pf)
                                                    }
                                                }
                                                if loggedIn {
                                                    MuzikoBtn(tr("退出", "Sign out"), pal: pal, variant: .danger, size: .sm) {
                                                        Task { await store.deleteVip(platform: pf.id) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(pal.bg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(pal.line, lineWidth: 1))
                            }
                        }
                    }

                    if let pid = editingPlatform {
                        HStack(alignment: .center, spacing: 8) {
                            #if !os(tvOS)
                            if let meta = currentMeta, let url = URL(string: meta.loginUrl), !meta.loginUrl.isEmpty {
                                MuzikoBtn(tr("打开登录页 ↗", "Open login ↗"), pal: pal, variant: .secondary, size: .md, active: true) {
                                    openURL(url)
                                }
                            }
                            #endif
                            Spacer(minLength: 4)
                            MuzikoBtn(tr("返回", "Back"), pal: pal, variant: .secondary, size: .md) {
                                editingPlatform = nil
                                cookieInput = ""
                            }
                            MuzikoBtn(isSaving ? tr("保存中...", "Saving...") : tr("保存并生效", "Save and apply"), pal: pal, variant: .primary, size: .md) {
                                let raw = cookieInput
                                guard !raw.isEmpty else { return }
                                isSaving = true
                                Task {
                                    await store.saveVip(platform: pid, cookie: raw, nickname: "")
                                    isSaving = false
                                    editingPlatform = nil
                                    cookieInput = ""
                                }
                            }
                            .disabled(isSaving || cookieInput.isEmpty)
                        }
                        .padding(.top, 4)
                    }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .interactiveDismissDisabled(editingPlatform != nil || webLoginPlatform != nil || qrLoginPlatform != nil)
    }

    private func vipActionPill(_ title: String, action: @escaping () -> Void) -> some View {
        MuzikoBtn(title, pal: pal, variant: .secondary, size: .sm, action: action)
    }

    private func statusSummary(for vip: VIPStatus, state: VIPTokenState) -> String {
        let stateText: String = switch state {
        case .valid: tr("有效", "Valid")
        case .invalid: tr("已失效", "Expired")
        case .untested: tr("待验证", "Unverified")
        case .none: tr("已登录", "Signed in")
        }
        return [vip.vipLabel, stateText, vip.nickname, vip.tokenReason].filter { !$0.isEmpty }.joined(separator: " · ")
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
    let onCaptured: (String) -> Void
    let onManualNotReady: () -> Void
    var lastManualTick: Int = 0
    private let rootDomain: String
    private var captured = false
    private weak var webView: WKWebView?
    private var timer: Timer?

    init(meta: SourceMeta, onCaptured: @escaping (String) -> Void, onManualNotReady: @escaping () -> Void) {
        self.meta = meta
        self.onCaptured = onCaptured
        self.onManualNotReady = onManualNotReady
        self.rootDomain = Self.extractRootDomain(meta.loginUrl)
    }

    deinit { stop() }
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
            self?.checkCookies(manual: false)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        checkCookies(manual: false)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil || !(navigationAction.targetFrame?.isMainFrame ?? true) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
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
    let onCaptured: (String) -> Void
    let onManualNotReady: () -> Void

    func makeCoordinator() -> PlatformWebLoginCoordinator {
        PlatformWebLoginCoordinator(meta: meta, onCaptured: onCaptured, onManualNotReady: onManualNotReady)
    }
    func makeUIView(context: Context) -> WKWebView {
        makePlatformLoginWebView(meta: meta, coordinator: context.coordinator)
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastManualTick != manualReadTick {
            context.coordinator.lastManualTick = manualReadTick
            context.coordinator.checkCookies(manual: true)
        }
    }
    static func dismantleUIView(_ uiView: WKWebView, coordinator: PlatformWebLoginCoordinator) { coordinator.stop() }
}
#endif

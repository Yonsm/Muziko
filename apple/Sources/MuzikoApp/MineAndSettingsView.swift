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
    case podcast
    case radio
    case history
    case playlist(String)
}

/// iOS / iPadOS / tvOS「我的」页（全面对标 Web / macOS #panel-mine）：
/// - 接入 5 套 WebPalette 主题，顶栏提供品牌「关于与主题」入口、数据（导出/导入/清除）、下载与播放
/// - 横向胶囊切换「我的收藏 / 最近播放 / 自建歌单 / + 新建歌单」，曲目直接展示在圆角卡片容器内
public struct MineAndSettingsView: View {
    @EnvironmentObject private var state: AppState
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

    private var pal: WebPalette { WebPalette(theme: MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto, colorScheme: colorScheme) }

    private var activeTracks: [TrackItem] {
        switch mode {
        case .favorites: return state.favorites
        case .podcast: return state.podcastFavEpisodes
        case .radio: return state.radioSubs
        case .history: return state.history
        case .playlist(let pid):
            return state.playlists.first(where: { $0.id == pid })?.items ?? []
        }
    }

    private var activePlaylist: PlaylistInfo? {
        if case .playlist(let pid) = mode {
            return state.playlists.first(where: { $0.id == pid })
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
                            state.setMineTab("hist")
                        }
                        let favTitle = state.favorites.isEmpty ? tr("音乐收藏", "Music") : tr("音乐收藏 (\(state.favorites.count))", "Music (\(state.favorites.count))")
                        mineChip(favTitle, active: mode == .favorites) {
                            mode = .favorites
                            state.setMineTab("fav")
                        }
                        if state.features.podcast {
                            let podTotal = state.podcastFavEpisodes.count + state.podcastSubs.count
                            let podTitle = podTotal == 0 ? tr("播客收藏", "Podcast") : tr("播客收藏 (\(podTotal))", "Podcast (\(podTotal))")
                            mineChip(podTitle, active: mode == .podcast) {
                                mode = .podcast
                                state.setMineTab("podcast")
                            }
                        }
                        if state.features.radio {
                            let radTitle = state.radioSubs.isEmpty ? tr("电台收藏", "Radio") : tr("电台收藏 (\(state.radioSubs.count))", "Radio (\(state.radioSubs.count))")
                            mineChip(radTitle, active: mode == .radio) {
                                mode = .radio
                                state.setMineTab("radio")
                            }
                        }

                        ForEach(state.playlists) { pl in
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
                    if mode == .podcast {
                        if state.podcastSubs.isEmpty && state.podcastFavEpisodes.isEmpty {
                            Text(tr("暂无播客收藏，在播客页或播放条点击爱心即可收录", "No favorite podcasts yet — tap the heart on Now Playing to save"))
                                .font(.system(size: 14.5))
                                .foregroundStyle(pal.text3)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 52)
                                .padding(.horizontal, 16)
                        } else {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(state.podcastFavEpisodes.enumerated()), id: \.element.id) { idx, ep in
                                    TrackRowView(
                                        track: ep,
                                        index: idx,
                                        onPlay: { state.playTracks(state.podcastFavEpisodes, startIndex: idx) }
                                    )
                                }
                                ForEach(state.podcastSubs) { feed in
                                    HStack(spacing: 12) {
                                        NavigationLink {
                                            PodcastEpisodesDetailView(feed: feed)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "mic")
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
                                            _ = state.togglePodcastSub(feed)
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
                            case .podcast: return tr("暂无播客收藏，在播客页或播放条点击爱心即可收录", "No favorite podcasts yet — tap the heart on Now Playing")
                            case .radio: return tr("暂无电台收藏，在播放条或播放页点击爱心即可收藏", "No favorite radio stations yet — tap the heart on Now Playing")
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
                                        if mode == .radio { state.playTracks([activeTracks[idx]], startIndex: 0) }
                                        else { state.playTracks(activeTracks, startIndex: idx) }
                                    },
                                    onRemoveFromPlaylist: plID.map { pid in
                                        { Task { await state.removeFromPlaylist(playlistID: pid, trackKey: item.key) } }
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
                        themeRaw: Binding(get: { state.themeRaw }, set: { state.setTheme($0) }),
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
                if state.features.canWriteLibrary {
                    Button {
                        state.enqueueDownloads(activeTracks)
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
            let t = state.resolvedMineTab()
            mode = t == "hist" ? .history : (t == "podcast" ? .podcast : (t == "radio" ? .radio : .favorites))
        }
        .onValueChange(of: state.features.podcast) { if !$0 && mode == .podcast { mode = .history } }
        .onValueChange(of: state.features.radio) { if !$0 && mode == .radio { mode = .history } }
        .sheet(isPresented: $showAboutSheet) {
            SettingsView(onClose: { showAboutSheet = false })
                .environmentObject(state)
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
                    await state.createPlaylist(name: name)
                    if let created = state.playlists.first(where: { $0.name == name }) {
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
                    Task { await state.renamePlaylist(id: pl.id, name: next) }
                }
            }
        }
        .alert(tr("删除歌单", "Delete Playlist"), isPresented: $showDeletePlaylistConfirm) {
            Button(tr("删除", "Delete"), role: .destructive) {
                if let pl = activePlaylist {
                    mode = .favorites
                    state.setMineTab("fav")
                    Task { await state.deletePlaylist(pl) }
                }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("确定删除歌单「\(activePlaylist?.name ?? "")」？此操作不可撤销。", "Delete playlist \"\(activePlaylist?.name ?? "")\"? This cannot be undone."))
        }
        .alert(tr("清除数据", "Clear Data"), isPresented: $showClearConfirm) {
            Button(tr("清空", "Clear"), role: .destructive) {
                Task { await state.clearAllPersonalData() }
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
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    public let onClose: () -> Void

    private enum SubView: Equatable {
        case list
        case qr(String)
        case web(String)
        case manual(String)
    }

    @State private var subView: SubView = .list
    @State private var qrImageData: Data? = nil
    @State private var qrRefreshing: Bool = false
    @State private var qrStatusText: String = ""
    @State private var qrFailed: Bool = false
    @State private var qrPollTask: Task<Void, Never>? = nil
    @State private var cookieInput: String = ""
    @State private var isSaving: Bool = false
    @State private var webManualReadTick: Int = 0
    @State private var webLoading: Bool = true
    @State private var webError: String? = nil
    @State private var webReloadTick: Int = 0
    @FocusState private var isCookieFocused: Bool
    #if os(macOS)
    @State private var headerHeight: CGFloat = 68
    @State private var listHeight: CGFloat = 400
    #endif

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    private var pal: WebPalette { state.palette(for: colorScheme) }
    private var activePlatforms: [SourceMeta] { state.features.vipSourceMetas }
    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    private func metaFor(_ pid: String) -> SourceMeta? {
        activePlatforms.first(where: { $0.id == pid })
    }

    private var subViewPlatform: String? {
        switch subView {
        case .qr(let pid), .web(let pid), .manual(let pid): return pid
        case .list: return nil
        }
    }

    private var modalTitle: String {
        subViewPlatform.map { metaFor($0)?.name ?? $0 } ?? tr("会员登录", "Member login")
    }

    private func stopQrPoll() {
        qrPollTask?.cancel()
        qrPollTask = nil
        qrImageData = nil
        qrRefreshing = false
        qrStatusText = ""
        qrFailed = false
    }

    private func switchSubView(_ next: SubView) {
        isCookieFocused = false
        if case .qr = next {} else { stopQrPoll() }
        if case .manual(let pid) = next {
            cookieInput = state.vips.first(where: { $0.platform == pid })?.cookie ?? ""
        } else if case .web = next {
            webLoading = true
            webError = nil
        }
        #if os(macOS)
        subView = next
        #else
        withAnimation(.easeInOut(duration: 0.18)) {
            subView = next
        }
        #endif
    }

    private func startQrLogin(for meta: SourceMeta) {
        qrPollTask?.cancel()
        let isRefresh = (subView == .qr(meta.id) && qrImageData != nil)
        if !isRefresh {
            qrImageData = nil
            qrRefreshing = false
            switchSubView(.qr(meta.id))
        } else {
            qrRefreshing = true
        }
        qrFailed = false
        qrStatusText = tr("正在获取二维码...", "Loading QR code...")
        qrPollTask = Task {
            do {
                let started = try await state.startVipQr(platform: meta.id)
                if Task.isCancelled || subView != .qr(meta.id) { return }
                qrImageData = started.imageData
                qrRefreshing = false
                qrStatusText = tr("等待扫码…", "Waiting for scan…")
                while !Task.isCancelled && subView == .qr(meta.id) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled || subView != .qr(meta.id) { return }
                    guard let res = try? await state.pollVipQr(platform: meta.id, id: started.id) else { continue }
                    if Task.isCancelled || subView != .qr(meta.id) { return }
                    switch res.status {
                    case "scanned":
                        qrStatusText = tr("已扫码，请在手机上确认登录", "Scanned — confirm on your phone")
                    case "expired":
                        qrStatusText = tr("二维码已过期，请点击刷新二维码", "QR code expired — tap Refresh QR")
                        return
                    case "failed":
                        qrFailed = true
                        qrStatusText = res.message.isEmpty ? tr("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") : res.message
                        return
                    case "ok":
                        switchSubView(.list)
                        return
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled && subView == .qr(meta.id) {
                    qrRefreshing = false
                    qrFailed = true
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
        let vipMap = Dictionary(uniqueKeysWithValues: state.vips.map { ($0.platform, $0) })
        let subMeta = subViewPlatform.flatMap { metaFor($0) }
        let subTabs = subMeta.map { authTabs(for: $0) } ?? []
        VStack(spacing: 0) {
            MuzikoModalHeader(
                pal: pal,
                onBack: subView == .list ? nil : { switchSubView(.list) },
                onClose: { stopQrPoll(); onClose() }
            ) {
                if let meta = subMeta, subTabs.count > 1 {
                    authTabBar(meta: meta, tabs: subTabs)
                } else {
                    Text(modalTitle)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(pal.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, isCompactWidth ? 16 : 22)
            .padding(.top, 18)
            .padding(.bottom, 12)
            #if os(macOS)
            .muzikoMeasureHeight($headerHeight)
            #endif
            .zIndex(10)

            ZStack(alignment: .top) {
                Group {
                    switch subView {
                    case .qr(let pid):
                        if let meta = metaFor(pid) {
                            qrSubView(meta: meta)
                        }
                    case .web(let pid):
                        #if os(iOS)
                        if let meta = metaFor(pid) {
                            webSubView(meta: meta)
                        }
                        #else
                        vipListBody(vipMap: vipMap)
                        #endif
                    case .manual(let pid):
                        if let meta = metaFor(pid) {
                            manualSubView(meta: meta)
                        }
                    case .list:
                        vipListBody(vipMap: vipMap)
                    }
                }
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        #if os(iOS)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        #endif
        .interactiveDismissDisabled(subView != .list)
        .onDisappear { stopQrPoll() }
        #if os(macOS)
        .background(pal.card)
        #else
        .background(pal.card.ignoresSafeArea())
        #endif
        .preferredColorScheme(state.resolvedPreferredColorScheme)
        .tint(pal.accent)
        #if os(macOS)
        .muzikoSheetFrame(idealWidth: 500, idealHeight: ceil(headerHeight + max(listHeight, 400)))
        #endif
    }

    @ViewBuilder
    private func qrSubView(meta: SourceMeta) -> some View {
        VStack(spacing: 10) {
            Group {
                #if os(iOS)
                Text(tr("请使用另一台手机的 \(meta.name) 相关 App 扫码登录", "Scan with the \(meta.name) app on another phone"))
                #else
                Text(tr("请使用 \(meta.name) 相关 App 扫描下方二维码并确认登录", "Scan the QR code with the \(meta.name) app and confirm"))
                #endif
            }
            .font(.system(size: 13))
            .foregroundStyle(pal.text2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)

            GeometryReader { geo in
                let cardSize = min(256, max(160, floor(min(geo.size.width, geo.size.height))))
                let imgSize = cardSize - 24
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white)
                        .frame(width: cardSize, height: cardSize)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(pal.line, lineWidth: 1))
                    if let data = qrImageData, !data.isEmpty {
                        qrImageView(data)
                            .frame(width: imgSize, height: imgSize)
                            .opacity(qrRefreshing ? 0.35 : 1)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 160, maxHeight: 268)

            if qrFailed {
                Label(qrStatusText, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(pal.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(pal.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(qrStatusText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .multilineTextAlignment(.center)
            }

            Spacer(minLength: 4)

            HStack {
                MuzikoBtn(tr("刷新二维码", "Refresh QR"), pal: pal, variant: .secondary, size: .md) {
                    startQrLogin(for: meta)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    #if os(iOS)
    @ViewBuilder
    private func webSubView(meta: SourceMeta) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(pal.line).frame(height: 0.5)
            ZStack {
                PlatformWebLoginView(
                    meta: meta,
                    manualReadTick: webManualReadTick,
                    reloadTick: webReloadTick,
                    onState: { loading, err in webLoading = loading; webError = err },
                    onCaptured: { capturedCookie in
                        guard subView == .web(meta.id) else { return }
                        switchSubView(.list)
                        Task { await state.saveVip(platform: meta.id, cookie: capturedCookie, nickname: "") }
                    },
                    onManualNotReady: {
                        state.showToast(tr("尚未检测到登录凭据，请先完成登录或改用输入凭据", "No Cookie detected yet — finish signing in or input Cookie"))
                    }
                )
                if let err = webError {
                    VStack(spacing: 12) {
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundStyle(pal.text2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        MuzikoBtn(tr("重试", "Retry"), pal: pal, variant: .primary, size: .md) {
                            webError = nil
                            webLoading = true
                            webReloadTick += 1
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(pal.card)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { if webLoading { MuzikoSweepBar(accent: pal.accent) } }
            Rectangle().fill(pal.line).frame(height: 0.5)
            HStack {
                Spacer()
                MuzikoBtn(tr("我已登录", "Read Cookie"), pal: pal, variant: .primary, size: .md) {
                    webManualReadTick += 1
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
    #endif

    @ViewBuilder
    private func manualSubView(meta: SourceMeta) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !meta.manualHint.isEmpty {
                Text(meta.manualHint)
                    .font(.system(size: 12.5))
                    .foregroundStyle(pal.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            #if os(tvOS)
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
            #else
            ZStack(alignment: .topLeading) {
                if cookieInput.isEmpty {
                    Text(tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL"))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(pal.text3)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $cookieInput)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(pal.text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .focused($isCookieFocused)
            }
            .frame(minHeight: 110, maxHeight: .infinity)
            .background(pal.bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(pal.lineStrong, lineWidth: 1))
            #endif

            HStack(alignment: .center, spacing: 8) {
                #if !os(tvOS)
                if let url = URL(string: meta.loginUrl), !meta.loginUrl.isEmpty {
                    MuzikoBtn(tr("打开\(meta.name) ↗", "Open \(meta.name) ↗"), pal: pal, variant: .secondary, size: .md) {
                        openURL(url)
                    }
                }
                #endif
                Spacer(minLength: 4)
                MuzikoBtn(isSaving ? tr("保存中...", "Saving...") : tr("保存", "Save"), pal: pal, variant: .primary, size: .md) {
                    let raw = cookieInput
                    guard !raw.isEmpty else { return }
                    isSaving = true
                    Task {
                        let ok = await state.saveVip(platform: meta.id, cookie: raw, nickname: "")
                        isSaving = false
                        if ok { switchSubView(.list) }
                    }
                }
                .disabled(isSaving || cookieInput.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        #if os(iOS)
        .padding(.bottom, (isCompactWidth && UIScreen.main.bounds.height > 560) ? (UIScreen.main.bounds.height < 700 ? 276 : (UIScreen.main.bounds.height > 900 ? 362 : 352)) : 20)
        #else
        .padding(.bottom, 20)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: meta.id) {
            guard cookieInput.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled && cookieInput.isEmpty { isCookieFocused = true }
        }
    }

    @ViewBuilder
    private func vipListBody(vipMap: [String: VIPStatus]) -> some View {
        let rowsStack = VStack(spacing: 8) {
            ForEach(activePlatforms, id: \.id) { pf in
                vipPlatformRow(pf: pf, vip: vipMap[pf.id])
            }
        }
        let bodyContent = VStack(alignment: .leading, spacing: 14) {
            Group {
                #if os(iOS)
                Text(tr("支持扫码、网页登录或输入凭据；凭据仅保存在本机", "Sign in with QR, web, or Cookie; Cookie stays local"))
                #else
                Text(tr("支持扫码或输入凭据登录各平台会员；凭据仅保存在本机", "Sign in with QR or Cookie; Cookie stays local"))
                #endif
            }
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
                                state.showToast(tr("音质已切换：\(q.label)", "Quality: \(q.label)"))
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

            rowsStack
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 20)
        #if os(macOS)
        .muzikoMeasureHeight($listHeight)
        #endif

        ScrollView(.vertical, showsIndicators: false) { bodyContent }
    }

    private func authTabs(for meta: SourceMeta) -> [(title: String, target: SubView)] {
        var items: [(String, SubView)] = [(tr("凭据", "Cookie"), .manual(meta.id))]
        #if os(iOS)
        if meta.supportsWebLogin { items.append((tr("登录", "Web"), .web(meta.id))) }
        #endif
        if meta.supportsQr { items.append((tr("扫码", "QR"), .qr(meta.id))) }
        return items
    }

    private func authTabBar(meta: SourceMeta, tabs: [(title: String, target: SubView)]) -> some View {
        MuzikoSegmentBar(items: tabs.map { item in
            let active = (subView == item.target)
            return (item.title, active, {
                guard !active else { return }
                if case .qr = item.target { startQrLogin(for: meta) } else { switchSubView(item.target) }
            })
        }, pal: pal)
    }

    @ViewBuilder
    private func vipPlatformRow(pf: SourceMeta, vip: VIPStatus?) -> some View {
        let loggedIn = vip?.loggedIn ?? false
        let st = vip?.tokenState ?? (loggedIn ? .untested : .none)
        let tint = statusColor(st)
        let canEditVip = !state.features.readOnly
        let stamp = pf.short.count >= 3 && pf.short.count <= 4 && pf.short.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        HStack(alignment: .center, spacing: 10) {
            Text(stamp ? "\(pf.short.prefix(2))\n\(pf.short.dropFirst(2))" : pf.short)
                .font(.system(size: stamp ? 11 : 13, weight: .bold))
                .multilineTextAlignment(.center)
                .lineSpacing(1)
                .foregroundStyle(loggedIn ? tint : pal.text3)
                .frame(width: 42, height: 42)
                .background(loggedIn ? tint.opacity(0.14) : pal.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(loggedIn ? Color.clear : pal.line, lineWidth: 1))

            Group {
                if let vip, loggedIn {
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 6, height: 6)
                        Text(statusSummary(for: vip, state: st))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                } else {
                    Text(canEditVip ? tr("未登录", "Not signed in") : tr("会员凭据由主用户统一管理", "Managed by primary user"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.text3)
                }
            }
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            if canEditVip {
                HStack(spacing: 6) {
                    vipActionPill(loggedIn ? tr("管理", "Manage") : tr("登录", "Sign in")) {
                        switchSubView(.manual(pf.id))
                    }
                    if loggedIn {
                        MuzikoBtn(tr("退出", "Sign out"), pal: pal, variant: .danger, size: .sm) {
                            Task { await state.deleteVip(platform: pf.id) }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(pal.bg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(pal.line, lineWidth: 1))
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

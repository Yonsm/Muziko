import SwiftUI
import ImageIO
import MuzikoCore
#if os(macOS)
import AppKit
private typealias PlatformCoverImage = NSImage
#else
import UIKit
private typealias PlatformCoverImage = UIImage
#endif

#if os(tvOS)
/// tvOS 原生曲目行组件
public struct TrackRowView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.colorScheme) private var colorScheme

    public let track: TrackItem
    public let index: Int
    public let onPlay: () -> Void
    public var onRemoveFromPlaylist: (() -> Void)? = nil

    public init(
        track: TrackItem,
        index: Int,
        onPlay: @escaping () -> Void,
        onRemoveFromPlaylist: (() -> Void)? = nil
    ) {
        self.track = track
        self.index = index
        self.onPlay = onPlay
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
    }

    private var pal: WebPalette { WebPalette(theme: MuzikoWebTheme(rawValue: state.themeRaw) ?? .auto, colorScheme: colorScheme) }
    private var isActive: Bool { player.currentTrack?.key == track.key }
    private var resumeSeconds: TimeInterval {
        state.progressMap[track.key] ?? 0
    }

    private var badgeText: String {
        track.kind == "library" ? "" : track.sourceLabel
    }

    private var mainRowContent: some View {
        HStack(spacing: 11) {
            artworkView

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isActive ? pal.accent : pal.text)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(track.subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(pal.text2)
                        .lineLimit(1)

                    if resumeSeconds > 5 {
                        Text(tr("· 续播 \(AppState.formatTime(resumeSeconds))", "· Resume \(AppState.formatTime(resumeSeconds))"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(pal.accent)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !track.vipTag.isEmpty {
                let playable = state.isVIPPlayable(for: track)
                Text(track.vipTag)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (playable ? Color.orange : pal.text3).opacity(playable ? 0.16 : 0.12),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .foregroundStyle(playable ? Color.orange : pal.text3)
            }

            if !badgeText.isEmpty {
                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.text2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(pal.cardHover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .contentShape(Rectangle())
    }

    public var body: some View {
        HStack(spacing: 11) {
            Button {
                if isActive {
                    if player.isPlayingOrLoading {
                        state.openNowPlaying()
                    } else {
                        player.togglePlayPause()
                    }
                } else {
                    onPlay()
                }
            } label: {
                mainRowContent
            }
            .buttonStyle(.plain)

            HStack(spacing: 3) {
                Button {
                    switch player.enqueueNext(track) {
                    case .queuedEmpty: state.showToast(tr("已加入队列：\(track.title)", "Queued: \(track.title)"))
                    case .queuedNext: state.showToast(tr("下一首播放：\(track.title)", "Playing next: \(track.title)"))
                    case .alreadyPlaying: state.showToast(tr("当前正在播放：\(track.title)", "Already playing: \(track.title)"))
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(pal.text3)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                if let onRemoveFromPlaylist {
                    Button(action: onRemoveFromPlaylist) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pal.text3)
                            .frame(width: 26, height: 26)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(isActive ? pal.accentSoft : Color.clear)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var artworkView: some View {
        ZStack {
            if !track.pic.isEmpty, let url = URL(string: track.pic) {
                CoverImage(url: url) { phase in
                    if case .success(let img) = phase {
                        img.resizable().scaledToFill()
                    } else {
                        artworkPlaceholder
                    }
                }
            } else {
                artworkPlaceholder
            }

            if isActive {
                Color.black.opacity(0.42)
                Image(systemName: player.isPlayingOrLoading ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isActive ? pal.accent : pal.line, lineWidth: isActive ? 1.25 : 0.75)
        )
    }

    private var artworkPlaceholder: some View {
        ZStack {
            pal.artBg
            MuzikoSymbolView(track.placeholderSymbol, size: 17, weight: .regular)
                .foregroundStyle(pal.text3)
        }
    }
}
#endif

actor CoverImageCache {
    static let shared = CoverImageCache()
    private static let failCooldown: TimeInterval = 60
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private nonisolated(unsafe) let cache: NSCache<NSString, PlatformCoverImage> = {
        let c = NSCache<NSString, PlatformCoverImage>()
        c.countLimit = 240
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private var inFlight: [String: Task<PlatformCoverImage?, Never>] = [:]
    private var failedAt: [String: Date] = [:]

    func clearAll() {
        cache.removeAllObjects()
        failedAt.removeAll()
    }

    nonisolated fileprivate func cached(_ key: String) -> PlatformCoverImage? {
        cache.object(forKey: key as NSString)
    }

    fileprivate func load(url: URL, maxPixelSize: Int = 160) async -> PlatformCoverImage? {
        let rawURL = url.absoluteString
        let key = "\(maxPixelSize)|\(rawURL)"
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        if let ts = failedAt[rawURL] {
            if Date().timeIntervalSince(ts) < Self.failCooldown { return nil }
            failedAt[rawURL] = nil
        }
        if let existing = inFlight[key] {
            return await existing.value
        }
        let session = Self.session
        let task = Task.detached(priority: .utility) { () -> PlatformCoverImage? in
            let rawData: Data?
            if MuzikoClient.isLocalCoverURI(rawURL) {
                rawData = await EmbeddedCoreManager.shared.readLibraryPicAsync(file: rawURL)
            } else {
                if let (data, resp) = try? await session.data(from: url),
                   let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    rawData = data
                } else {
                    rawData = nil
                }
            }
            guard let rawData, !rawData.isEmpty else { return nil }
            return Self.downsample(rawData, maxPixelSize: maxPixelSize)
        }
        inFlight[key] = task
        let img = await task.value
        inFlight[key] = nil
        if let img {
            failedAt[rawURL] = nil
            let cost = max(1, maxPixelSize * maxPixelSize * 4)
            cache.setObject(img, forKey: key as NSString, cost: cost)
        } else {
            if failedAt.count > 200 { failedAt.removeAll() }
            failedAt[rawURL] = Date()
        }
        return img
    }

    private nonisolated static func downsample(_ data: Data, maxPixelSize: Int) -> PlatformCoverImage? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                #if os(macOS)
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                #else
                return UIImage(cgImage: cg)
                #endif
            }
        }
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }
}

struct CoverImage<Content: View>: View {
    @State private var loaded: (key: String, img: PlatformCoverImage)?
    let url: URL
    var maxPixelSize: Int = 160
    @ViewBuilder let content: (AsyncImagePhase) -> Content

    var body: some View {
        let cacheKey = "\(maxPixelSize)|\(url.absoluteString)"
        let img = CoverImageCache.shared.cached(cacheKey) ?? (loaded?.key == cacheKey ? loaded?.img : nil)
        content(img.map(Self.wrap) ?? .empty).task(id: cacheKey) {
            guard img == nil else { return }
            if let fetched = await CoverImageCache.shared.load(url: url, maxPixelSize: maxPixelSize), !Task.isCancelled {
                loaded = (cacheKey, fetched)
            }
        }
    }

    private static func wrap(_ img: PlatformCoverImage) -> AsyncImagePhase {
        #if os(macOS)
        return .success(Image(nsImage: img))
        #else
        return .success(Image(uiImage: img))
        #endif
    }
}

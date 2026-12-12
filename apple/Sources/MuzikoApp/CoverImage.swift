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

import Foundation

/// 统一音频条目模型：覆盖本地曲库、六源在线榜单/搜索、播客单期与网络电台。
public struct TrackItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let kind: String // local | online | podcast | radio
    public let title: String
    public let artist: String
    public let album: String
    public let dir: String
    public let duration: String
    public let source: String
    public let rid: String
    public var pic: String
    public let url: String
    public let directUrl: String
    public let category: String
    public let vipTag: String
    public let vipPlayable: Bool
    public let pubDate: String
    /// 收藏时间（秒）；来自 muziko.json 的 savedAt，非法或缺失时为 0。
    public var savedAt: Double
    public let rawUrl: String
    public let codec: String
    public let bitrate: Int
    public let country: String
    public let tags: String
    public let feedUrl: String
    public let feedName: String

    public var isLive: Bool { kind == "radio" }
    public var supportsLyrics: Bool { kind != "radio" && kind != "podcast" }
    public var isDownloadable: Bool { (kind == "online" && !source.isEmpty && !rid.isEmpty) || (kind == "podcast" && (!directUrl.isEmpty || !url.isEmpty)) }
    public var localFile: String { kind == "library" && key.hasPrefix("library:") ? String(key.dropFirst(8)) : "" }
    public var displayCategory: String { category.isEmpty ? tr("电台", "Radio") : category }
    public var placeholderSymbol: String {
        switch kind {
        case "podcast": return "mic"
        case "radio": return "dot.radiowaves.left.and.right"
        default: return "muziko.music"
        }
    }

    public var subtitle: String {
        switch kind {
        case "radio":
            let codecStr = [codec.uppercased(), bitrate > 0 ? "\(bitrate)k" : ""].filter { !$0.isEmpty }.joined(separator: " ")
            let parts = [displayCategory, codecStr, tags].filter { !$0.isEmpty }
            return parts.isEmpty ? tr("网络电台", "Radio") : parts.joined(separator: " · ")
        case "library":
            let parts = [artist, album, dir].filter { !$0.isEmpty }
            return parts.isEmpty ? tr("本地曲库", "Local Library") : parts.joined(separator: " · ")
        case "podcast":
            let parts = [artist, pubDate, duration].filter { !$0.isEmpty }
            return parts.isEmpty ? tr("精选播客", "Featured Podcast") : parts.joined(separator: " · ")
        default:
            let parts = [artist, album, duration].filter { !$0.isEmpty }
            return parts.isEmpty ? sourceLabel : parts.joined(separator: " · ")
        }
    }

    public var playerSubtitle: String {
        let joined: String
        switch kind {
        case "radio":
            let codecStr = [codec.uppercased(), bitrate > 0 ? "\(bitrate)k" : ""].filter { !$0.isEmpty }.joined(separator: " ")
            joined = [category, codecStr].filter { !$0.isEmpty }.joined(separator: " · ")
            return joined.isEmpty ? tr("网络电台", "Radio") : joined
        case "podcast":
            joined = [artist, pubDate].filter { !$0.isEmpty }.joined(separator: " · ")
            return joined.isEmpty ? tr("精选播客", "Featured Podcast") : joined
        default:
            joined = [artist, album].filter { !$0.isEmpty }.joined(separator: " · ")
            return joined.isEmpty ? (kind == "library" ? tr("本地曲库", "Local Library") : sourceLabel) : joined
        }
    }

    private static let regionOverrides: [String: String] = ["CN": "中国", "HK": "中国香港", "TW": "中国台湾", "MO": "中国澳门"]
    private static let zhCNLocale = Locale(identifier: "zh_CN")
    private static let enUSLocale = Locale(identifier: "en_US")

    public static func regionDisplayName(_ code: String, isRadio: Bool = false) -> String {
        let up = code.uppercased()
        if isRadio && up.isEmpty { return tr("全球", "Global") }
        if MuzikoL10n.isZh {
            if let name = regionOverrides[up] { return name }
            if up.count == 2, let name = zhCNLocale.localizedString(forRegionCode: up), !name.isEmpty { return name }
        } else if up.count == 2, let name = enUSLocale.localizedString(forRegionCode: up), !name.isEmpty {
            return name
        }
        return up.isEmpty ? "CN" : up
    }

    private static let sourceNamesLock = NSLock()
    private nonisolated(unsafe) static var sourceNames: [String: String] = [:]

    public static func updateSourceNames(_ metas: [SourceMeta]) {
        let map = Dictionary(metas.map {
            ($0.kind.isEmpty ? $0.id : "\($0.kind):\($0.id)", $0.short.isEmpty ? ($0.name.isEmpty ? $0.id : $0.name) : $0.short)
        }, uniquingKeysWith: { _, latest in latest })
        sourceNamesLock.withLock { sourceNames = map }
    }

    public static func sourceName(_ id: String, kind: String = "") -> String? {
        guard !id.isEmpty else { return nil }
        return sourceNamesLock.withLock { (kind.isEmpty ? nil : sourceNames["\(kind):\(id)"]) ?? sourceNames[id] }
    }

    public var sourceLabel: String {
        switch kind {
        case "radio": return source.isEmpty ? tr("电台", "Radio") : (TrackItem.sourceName(source, kind: "radio") ?? source)
        case "podcast": return source.isEmpty ? tr("播客", "Podcast") : (TrackItem.sourceName(source, kind: "podcast") ?? source)
        case "library": return tr("曲库", "Lib")
        default: return TrackItem.providerName(source)
        }
    }

    public static func providerName(_ src: String) -> String { src.isEmpty ? tr("曲库", "Lib") : (sourceName(src) ?? src) }

    public init(
        key: String = "",
        kind: String = "online",
        title: String,
        artist: String = "",
        album: String = "",
        dir: String = "",
        duration: String = "",
        source: String = "",
        rid: String = "",
        pic: String = "",
        url: String,
        directUrl: String = "",
        category: String = "",
        vipTag: String = "",
        vipPlayable: Bool = false,
        pubDate: String = "",
        savedAt: Double = 0,
        rawUrl: String = "",
        codec: String = "",
        bitrate: Int = 0,
        country: String = "",
        tags: String = "",
        feedUrl: String = "",
        feedName: String = ""
    ) {
        self.kind = kind
        self.title = title
        self.artist = artist
        self.album = album
        self.dir = dir
        self.duration = duration
        self.source = source
        self.rid = rid
        self.pic = pic
        self.url = url
        self.directUrl = directUrl
        self.category = category
        self.vipTag = vipTag
        self.vipPlayable = vipPlayable
        self.pubDate = pubDate
        self.savedAt = savedAt.isFinite && savedAt > 0 ? savedAt : 0
        self.rawUrl = rawUrl
        self.codec = codec
        self.bitrate = bitrate
        self.country = country
        self.tags = tags
        self.feedUrl = feedUrl
        self.feedName = feedName
        if !key.isEmpty {
            self.key = key
        } else if !source.isEmpty && !rid.isEmpty {
            self.key = "\(source):\(rid)"
        } else {
            self.key = url
        }
    }

    // MARK: - 文件格式（muziko.json）

    private enum CodingKeys: String, CodingKey {
        case key, kind, title, artist, album, dir, duration, source, rid, pic
        case url, directUrl, category, vipTag, vipPlayable, pubDate, savedAt
        case rawUrl, codec, bitrate, country, tags, feedUrl, feedName
    }

    /// 同源媒体路径（/lib/、/net/、/pic）存相对路径，跨源保留完整 URL。
    public static func portableURL(_ raw: String) -> String {
        let trimmed = raw
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return trimmed }
        let path = url.path(percentEncoded: true)
        guard path.hasPrefix("/lib/") || path.hasPrefix("/net/") || path.hasPrefix("/pic") else {
            return trimmed
        }
        var relative = path
        if let query = url.query(percentEncoded: true), !query.isEmpty { relative += "?" + query }
        if let fragment = url.fragment(percentEncoded: true), !fragment.isEmpty { relative += "#" + fragment }
        return relative
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String {
            (try? container.decodeIfPresent(String.self, forKey: key)) ?? ""
        }
        func flag(_ key: CodingKeys) -> Bool {
            (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? false
        }
        let kind = text(.kind).isEmpty ? "online" : text(.kind)
        let source = text(.source)
        let rid = text(.rid)
        let url = text(.url)
        let rawKey = text(.key)
        let savedAt = (try? container.decodeIfPresent(Double.self, forKey: .savedAt)) ?? 0
        self.init(
            key: rawKey,
            kind: kind,
            title: text(.title),
            artist: text(.artist),
            album: text(.album),
            dir: text(.dir),
            duration: text(.duration),
            source: source,
            rid: rid,
            pic: text(.pic),
            url: url,
            directUrl: text(.directUrl),
            category: text(.category),
            vipTag: text(.vipTag),
            vipPlayable: flag(.vipPlayable),
            pubDate: text(.pubDate),
            savedAt: savedAt,
            rawUrl: text(.rawUrl),
            codec: text(.codec),
            bitrate: (try? container.decodeIfPresent(Int.self, forKey: .bitrate)) ?? 0,
            country: text(.country),
            tags: text(.tags),
            feedUrl: text(.feedUrl),
            feedName: text(.feedName)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let encodedKey = Self.portableURL(key)
        try container.encode(encodedKey, forKey: .key)
        try container.encode(kind, forKey: .kind)
        try container.encode(title, forKey: .title)
        try container.encode(Self.portableURL(url), forKey: .url)
        func put(_ value: String, _ key: CodingKeys) throws {
            if !value.isEmpty { try container.encode(value, forKey: key) }
        }
        try put(artist, .artist)
        try put(album, .album)
        try put(dir, .dir)
        try put(duration, .duration)
        try put(source, .source)
        try put(rid, .rid)
        try put(Self.portableURL(pic), .pic)
        try put(Self.portableURL(directUrl), .directUrl)
        try put(category, .category)
        try put(vipTag, .vipTag)
        try put(pubDate, .pubDate)
        try put(Self.portableURL(rawUrl), .rawUrl)
        try put(codec, .codec)
        try put(country, .country)
        try put(tags, .tags)
        try put(feedUrl, .feedUrl)
        try put(feedName, .feedName)
        if bitrate > 0 { try container.encode(bitrate, forKey: .bitrate) }
        if vipPlayable { try container.encode(true, forKey: .vipPlayable) }
        if savedAt > 0 { try container.encode(savedAt, forKey: .savedAt) }
    }
}

public enum AudioQuality: String, CaseIterable, Codable, Sendable, Identifiable {
    case standard = "128k"
    case high = "320k"
    case lossless = "lossless"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .standard: return tr("标准", "Standard")
        case .high: return tr("极高", "High")
        case .lossless: return tr("无损", "Lossless")
        }
    }
}

public enum PlayMode: String, CaseIterable, Codable, Sendable {
    case list
    case single
    case shuffle
    case order

    public var label: String {
        switch self {
        case .list: return tr("列表循环", "Repeat All")
        case .single: return tr("单曲循环", "Repeat One")
        case .shuffle: return tr("随机播放", "Shuffle")
        case .order: return tr("顺序播放", "Sequential")
        }
    }

    public var sfSymbol: String {
        switch self {
        case .list: return "repeat"
        case .single: return "repeat.1"
        case .shuffle: return "shuffle"
        case .order: return "muziko.order"
        }
    }

    public func next() -> PlayMode {
        let all = PlayMode.allCases
        guard let idx = all.firstIndex(of: self) else { return .list }
        return all[(idx + 1) % all.count]
    }
}

public struct BoardInfo: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let source: String
    public let kind: String
    public var isPlaylists: Bool { kind == "playlists" }
    public init(id: String, name: String, source: String, kind: String = "") {
        self.id = id; self.name = name; self.source = source; self.kind = kind
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        source = try c.decode(String.self, forKey: .source)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
    }
}

public struct CountryOption: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct FeedBoard: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public typealias PodcastBoard = FeedBoard
public typealias RadioBoard = FeedBoard

public struct PodcastFeed: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let url: String
    public let pic: String
    public let source: String

    public init(id: String, name: String, category: String = tr("播客", "Podcast"), url: String, pic: String = "", source: String = "") {
        self.id = id
        self.name = name
        self.category = category
        self.url = url
        self.pic = pic
        self.source = source
    }
}

public struct PodcastBoardsResult: Sendable {
    public let boards: [PodcastBoard]
    public let feeds: [PodcastFeed]
    public init(boards: [PodcastBoard], feeds: [PodcastFeed]) { self.boards = boards; self.feeds = feeds }
}

public struct BoardTracksPage: Sendable {
    public let tracks: [TrackItem]
    public let hasMore: Bool
    public init(tracks: [TrackItem], hasMore: Bool) { self.tracks = tracks; self.hasMore = hasMore }
}

public struct BoardsResult: Sendable {
    public let boards: [BoardInfo]
    public let firstBoardID: String
    public let tracks: [TrackItem]
    public let hasMore: Bool
    public let firstError: String
    public init(boards: [BoardInfo], firstBoardID: String = "", tracks: [TrackItem] = [], hasMore: Bool = false, firstError: String = "") {
        self.boards = boards; self.firstBoardID = firstBoardID; self.tracks = tracks; self.hasMore = hasMore; self.firstError = firstError
    }
}

public struct RadioBoardsResult: Sendable {
    public let boards: [RadioBoard]
    public let stations: [TrackItem]
    public let countries: [CountryOption]
    public init(boards: [RadioBoard], stations: [TrackItem], countries: [CountryOption] = []) {
        self.boards = boards; self.stations = stations; self.countries = countries
    }
}

public struct PodcastResolveResult: Sendable {
    public let mode: String
    public let list: [PodcastFeed]
    public let feed: PodcastFeed?
    public let episodes: [TrackItem]
    public init(mode: String, list: [PodcastFeed] = [], feed: PodcastFeed? = nil, episodes: [TrackItem] = []) {
        self.mode = mode; self.list = list; self.feed = feed; self.episodes = episodes
    }
}

public struct RadioResolveResult: Sendable {
    public let mode: String
    public let list: [TrackItem]
    public init(mode: String, list: [TrackItem] = []) {
        self.mode = mode; self.list = list
    }
}


public struct PlaylistInfo: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let items: [TrackItem]
    public let updatedAt: Int64
}

extension PlaylistInfo {
    private enum CodingKeys: String, CodingKey {
        case id, name, items, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(String.self, forKey: .id)) ?? ""
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.items = (try? container.decodeIfPresent([TrackItem].self, forKey: .items)) ?? []
        self.updatedAt = (try? container.decodeIfPresent(Int64.self, forKey: .updatedAt))
            ?? Int64(Date().timeIntervalSince1970)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(items, forKey: .items)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}


public struct SourceMeta: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: String
    public let name: String
    public let short: String
    public let region: Bool
    public let regions: [String]
    public let remote: Bool
    public let loginMode: String
    public let loginUrl: String
    public let mobileUrl: String
    public let supportsQr: Bool
    public let loginKeys: [String]
    public let loginNeed: [String]
    public let manualHint: String
    public let hasPlaylists: Bool
    public let hasUserPlaylists: Bool
    public let canExportPlaylist: Bool
    public let playlistName: String

    public var supportsVip: Bool { kind.isEmpty && !loginMode.isEmpty && loginMode != "none" }
    public var supportsWebLogin: Bool { supportsVip && !loginUrl.isEmpty }

    public init(
        id: String,
        kind: String = "",
        name: String,
        short: String = "",
        region: Bool = false,
        regions: [String] = [],
        remote: Bool = false,
        loginMode: String = "none",
        loginUrl: String = "",
        mobileUrl: String = "",
        supportsQr: Bool = false,
        loginKeys: [String] = [],
        loginNeed: [String] = [],
        manualHint: String = "",
        hasPlaylists: Bool = false,
        hasUserPlaylists: Bool = false,
        canExportPlaylist: Bool = false,
        playlistName: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.short = short.isEmpty ? name : short
        self.region = region
        self.regions = regions
        self.remote = remote
        self.loginMode = loginMode.isEmpty ? "none" : loginMode
        self.loginUrl = loginUrl
        self.mobileUrl = mobileUrl
        self.supportsQr = supportsQr
        self.loginKeys = loginKeys
        self.loginNeed = loginNeed
        self.manualHint = manualHint
        self.hasPlaylists = hasPlaylists
        self.hasUserPlaylists = hasUserPlaylists
        self.canExportPlaylist = canExportPlaylist
        self.playlistName = playlistName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            kind: (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "",
            name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "",
            short: (try? c.decodeIfPresent(String.self, forKey: .short)) ?? "",
            region: (try? c.decodeIfPresent(Bool.self, forKey: .region)) ?? false,
            regions: (try? c.decodeIfPresent([String].self, forKey: .regions)) ?? [],
            remote: (try? c.decodeIfPresent(Bool.self, forKey: .remote)) ?? false,
            loginMode: (try? c.decodeIfPresent(String.self, forKey: .loginMode)) ?? "none",
            loginUrl: (try? c.decodeIfPresent(String.self, forKey: .loginUrl)) ?? "",
            mobileUrl: (try? c.decodeIfPresent(String.self, forKey: .mobileUrl)) ?? "",
            supportsQr: (try? c.decodeIfPresent(Bool.self, forKey: .supportsQr)) ?? false,
            loginKeys: (try? c.decodeIfPresent([String].self, forKey: .loginKeys)) ?? [],
            loginNeed: (try? c.decodeIfPresent([String].self, forKey: .loginNeed)) ?? [],
            manualHint: (try? c.decodeIfPresent(String.self, forKey: .manualHint)) ?? "",
            hasPlaylists: (try? c.decodeIfPresent(Bool.self, forKey: .hasPlaylists)) ?? false,
            hasUserPlaylists: (try? c.decodeIfPresent(Bool.self, forKey: .hasUserPlaylists)) ?? false,
            canExportPlaylist: (try? c.decodeIfPresent(Bool.self, forKey: .canExportPlaylist)) ?? false,
            playlistName: (try? c.decodeIfPresent(String.self, forKey: .playlistName)) ?? ""
        )
    }
}

public struct VIPQRStart: Sendable {
    public let id: String
    public let imageData: Data
    public let url: String
    public init(id: String, imageData: Data, url: String) {
        self.id = id
        self.imageData = imageData
        self.url = url
    }
}

public struct VIPQRPoll: Sendable {
    public let status: String
    public let message: String
    public let vips: [VIPStatus]?
    public init(status: String, message: String, vips: [VIPStatus]? = nil) {
        self.status = status
        self.message = message
        self.vips = vips
    }
}

public struct ServerFeatures: Codable, Sendable {
    public let sources: [String]
    public let libraryStatus: String
    public let library: Bool
    public let online: Bool
    public let podcast: Bool
    public let radio: Bool
    public let onlineSources: [String]
    public let sourceMeta: [SourceMeta]
    public let podcastSources: [String]
    public let radioSources: [String]
    public let libraryScanning: Bool
    public let remoteURL: String
    public let readOnly: Bool
    public let remoteError: String
    public let message: String
    public let focus: String
    public var isRemote: Bool { !remoteURL.isEmpty }
    public var canWriteLibrary: Bool { libraryStatus != "disabled" && !readOnly }

    public init(
        sources: [String] = ["library"],
        libraryStatus: String = "ready",
        library: Bool = true,
        online: Bool = false,
        podcast: Bool = false,
        radio: Bool = false,
        onlineSources: [String],
        sourceMeta: [SourceMeta] = [],
        podcastSources: [String] = [],
        radioSources: [String] = [],
        libraryScanning: Bool = false,
        remoteURL: String = "",
        readOnly: Bool = false,
        remoteError: String = "",
        message: String = "",
        focus: String = ""
    ) {
        self.sources = sources
        self.libraryStatus = libraryStatus
        self.library = library
        self.online = online
        self.podcast = podcast
        self.radio = radio
        self.onlineSources = onlineSources
        self.sourceMeta = sourceMeta
        self.podcastSources = podcastSources
        self.radioSources = radioSources
        self.libraryScanning = libraryScanning
        self.remoteURL = remoteURL
        self.readOnly = readOnly
        self.remoteError = remoteError
        self.message = message
        self.focus = focus
    }

    public func sourceMeta(for id: String, kind: String = "") -> SourceMeta? {
        sourceMeta.first(where: { $0.kind == kind && $0.id == id })
    }

    public func feedIsRemote(kind: String, id: String) -> Bool {
        if let m = sourceMeta(for: id, kind: kind) { return m.remote }
        return false
    }

    public func feedRegionID(kind: String) -> String {
        sourceMeta.first(where: { $0.kind == kind && $0.region })?.id ?? ""
    }

    public func feedRegions(kind: String, id: String = "") -> [String] {
        let target = id.isEmpty ? feedRegionID(kind: kind) : id
        guard !target.isEmpty else { return [] }
        return sourceMeta(for: target, kind: kind)?.regions ?? []
    }

    public func sourceShortName(_ id: String) -> String {
        if let m = sourceMeta(for: id), !m.short.isEmpty {
            return m.short
        }
        return TrackItem.providerName(id)
    }

    public func podcastSourceLabel(_ id: String) -> String {
        if let m = sourceMeta(for: id, kind: "podcast"), !m.short.isEmpty { return m.short }
        return id
    }

    public func radioSourceLabel(_ id: String) -> String {
        if let m = sourceMeta(for: id, kind: "radio"), !m.short.isEmpty { return m.short }
        return id
    }

    public var vipSourceMetas: [SourceMeta] {
        sourceMeta.filter(\.supportsVip)
    }

    public static let `default` = ServerFeatures(
        sources: ["library"],
        libraryStatus: "ready",
        library: true, online: false, podcast: false, radio: false,
        onlineSources: [],
        sourceMeta: [],
        podcastSources: [],
        radioSources: []
    )
}

public struct LocalLibraryResult: Sendable {
    public let tracks: [TrackItem]
    public let total: Int
    public let scanning: Bool
    public let dirs: [String]
    public let dirCounts: [String: Int]
    public let error: String?
    public let transfer: MuzikoClient.TransferImportResult?

    public init(tracks: [TrackItem], total: Int, scanning: Bool, dirs: [String] = [], dirCounts: [String: Int] = [:], error: String? = nil, transfer: MuzikoClient.TransferImportResult? = nil) {
        self.tracks = tracks
        self.total = total
        self.scanning = scanning
        self.dirs = dirs
        self.dirCounts = dirCounts
        self.error = error
        self.transfer = transfer
    }
}

public struct OnlineSearchResult: Sendable {
    public let tracks: [TrackItem]
    public let incompleteSources: [String]
    public let hasMore: Bool
    public let error: String
    public init(tracks: [TrackItem], incompleteSources: [String] = [], hasMore: Bool = false, error: String = "") {
        self.tracks = tracks
        self.incompleteSources = incompleteSources
        self.hasMore = hasMore
        self.error = error
    }
}

/// 音乐平台 VIP 令牌四态被动观测状态（无令牌 / 待验证 / 有效 / 失效）。
public enum VIPTokenState: String, Codable, Sendable {
    case none
    case untested
    case valid
    case invalid
}

public struct VIPStatus: Identifiable, Codable, Hashable, Sendable {
    public var id: String { platform }
    public let platform: String
    public let name: String
    public let loggedIn: Bool
    public let cookie: String
    public let nickname: String
    public let vipLabel: String
    public let tokenState: VIPTokenState
    public let tokenSource: String
    public let tokenReason: String
    public let checkedAt: Int64

    public var isUsable: Bool {
        loggedIn && tokenState != .invalid
    }
}

public struct LrcLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public let time: TimeInterval
    public let text: String
    public init(id: Int, time: TimeInterval, text: String) {
        self.id = id; self.time = time; self.text = text
    }
}

/// 本地播放器偏好（磁盘上的权威位置是 muziko.json，ServerConfig 只是进程内的值快照）。
public struct ServerConfig: Codable, Equatable, Sendable {
    public var localMusicDir: String
    public var audioQuality: AudioQuality
    public var playMode: PlayMode
    public var playbackRate: Float

    public init(
        localMusicDir: String = "",
        audioQuality: AudioQuality = .high,
        playMode: PlayMode = .list,
        playbackRate: Float = 1.0
    ) {
        self.localMusicDir = localMusicDir
        self.audioQuality = audioQuality
        self.playMode = playMode
        self.playbackRate = playbackRate
    }
}

/// 应用更新检查结果（对应服务端 check_update 动作的 13 个固定字段）。
public struct UpdateCheckResult: Codable, Hashable, Sendable {
    public let currentVersion: String
    public let hasUpdate: Bool
    public let serverCurrentVersion: String
    public let serverHasUpdate: Bool
    public let latestVersion: String
    public let publishedAt: String
    public let releaseNotes: String
    public let releaseUrl: String
    public let downloadUrl: String
    public let assetName: String
    public let assetSize: Int64
    public let sha256: String
    public let checkedAt: Int64

    public init(
        currentVersion: String = "",
        hasUpdate: Bool = false,
        serverCurrentVersion: String = "",
        serverHasUpdate: Bool = false,
        latestVersion: String = "",
        publishedAt: String = "",
        releaseNotes: String = "",
        releaseUrl: String = "",
        downloadUrl: String = "",
        assetName: String = "",
        assetSize: Int64 = 0,
        sha256: String = "",
        checkedAt: Int64 = 0
    ) {
        self.currentVersion = currentVersion
        self.hasUpdate = hasUpdate
        self.serverCurrentVersion = serverCurrentVersion
        self.serverHasUpdate = serverHasUpdate
        self.latestVersion = latestVersion
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
        self.releaseUrl = releaseUrl
        self.downloadUrl = downloadUrl
        self.assetName = assetName
        self.assetSize = assetSize
        self.sha256 = sha256
        self.checkedAt = checkedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            currentVersion: (try? c.decodeIfPresent(String.self, forKey: .currentVersion)) ?? "",
            hasUpdate: (try? c.decodeIfPresent(Bool.self, forKey: .hasUpdate)) ?? false,
            serverCurrentVersion: (try? c.decodeIfPresent(String.self, forKey: .serverCurrentVersion)) ?? "",
            serverHasUpdate: (try? c.decodeIfPresent(Bool.self, forKey: .serverHasUpdate)) ?? false,
            latestVersion: (try? c.decodeIfPresent(String.self, forKey: .latestVersion)) ?? "",
            publishedAt: (try? c.decodeIfPresent(String.self, forKey: .publishedAt)) ?? "",
            releaseNotes: (try? c.decodeIfPresent(String.self, forKey: .releaseNotes)) ?? "",
            releaseUrl: (try? c.decodeIfPresent(String.self, forKey: .releaseUrl)) ?? "",
            downloadUrl: (try? c.decodeIfPresent(String.self, forKey: .downloadUrl)) ?? "",
            assetName: (try? c.decodeIfPresent(String.self, forKey: .assetName)) ?? "",
            assetSize: (try? c.decodeIfPresent(Int64.self, forKey: .assetSize)) ?? 0,
            sha256: (try? c.decodeIfPresent(String.self, forKey: .sha256)) ?? "",
            checkedAt: (try? c.decodeIfPresent(Int64.self, forKey: .checkedAt)) ?? 0
        )
    }
}

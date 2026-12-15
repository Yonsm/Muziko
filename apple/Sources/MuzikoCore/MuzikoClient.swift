import Foundation

public enum MuzikoAPIError: LocalizedError, Sendable {
    case decodingError(String)
    case core(String)

    public var errorDescription: String? {
        switch self {
        case .decodingError(let msg): return tr("数据解析失败: \(msg)", "Data decode failed: \(msg)")
        case .core(let msg): return msg
        }
    }
}

/// 进程内直调 Go 服务层（不经过 HTTP），收藏/历史/歌单/进度保存在本机。
public actor MuzikoClient {
    private let store: UserStore

    public init(store: UserStore = .shared) {
        self.store = store
    }

    // MARK: - 基础调用

    private func invoke(_ op: String, _ args: sending [String: Any] = [:]) async throws -> [String: Any] {
        try await EmbeddedCoreManager.shared.invokeAsync(op, args)
    }

    public func setRemote(url: String) async throws {
        _ = try await invoke("set_remote", ["url": url])
    }

    // MARK: - 检查更新

    public func checkUpdate(
        platform: String,
        arch: String = "",
        packageType: String = "",
        clientVersion: String = "",
        force: Bool = false
    ) async throws -> UpdateCheckResult {
        var args: [String: Any] = ["platform": platform]
        if !arch.isEmpty { args["arch"] = arch }
        if !packageType.isEmpty { args["packageType"] = packageType }
        if !clientVersion.isEmpty { args["clientVersion"] = clientVersion }
        if force { args["force"] = true }
        let d = try await invoke("check_update", args)
        func boolVal(_ key: String) -> Bool {
            (d[key] as? Bool) ?? ((d[key] as? NSNumber)?.boolValue ?? false)
        }
        func int64Val(_ key: String) -> Int64 {
            if let n = d[key] as? NSNumber { return n.int64Value }
            if let i = d[key] as? Int { return Int64(i) }
            if let s = d[key] as? String, let v = Int64(s) { return v }
            return 0
        }
        return UpdateCheckResult(
            currentVersion: d["currentVersion"] as? String ?? "",
            hasUpdate: boolVal("hasUpdate"),
            serverCurrentVersion: d["serverCurrentVersion"] as? String ?? "",
            serverHasUpdate: boolVal("serverHasUpdate"),
            latestVersion: d["latestVersion"] as? String ?? "",
            publishedAt: d["publishedAt"] as? String ?? "",
            releaseNotes: d["releaseNotes"] as? String ?? "",
            releaseUrl: d["releaseUrl"] as? String ?? "",
            downloadUrl: d["downloadUrl"] as? String ?? "",
            assetName: d["assetName"] as? String ?? "",
            assetSize: int64Val("assetSize"),
            sha256: d["sha256"] as? String ?? "",
            checkedAt: int64Val("checkedAt")
        )
    }

    // MARK: - 状态与曲库

    public func fetchFeatures() async throws -> ServerFeatures {
        parseFeatures(try await invoke("health"))
    }

    private func parseFeatures(_ obj: [String: Any]) -> ServerFeatures {
        let h = obj["health"] as? [String: Any] ?? [:]
        let onlineSources = h["onlineSources"] as? [String] ?? []
        let rawMeta = h["sourceMeta"] as? [[String: Any]] ?? []
        let sourceMeta: [SourceMeta] = rawMeta.compactMap { m in
            guard let id = m["id"] as? String, !id.isEmpty else { return nil }
            return SourceMeta(
                id: id,
                kind: m["kind"] as? String ?? "",
                name: m["name"] as? String ?? TrackItem.providerName(id),
                short: m["short"] as? String ?? "",
                region: m["region"] as? Bool ?? false,
                regions: m["regions"] as? [String] ?? [],
                remote: m["remote"] as? Bool ?? false,
                loginMode: m["loginMode"] as? String ?? "none",
                loginUrl: m["loginUrl"] as? String ?? "",
                mobileUrl: m["mobileUrl"] as? String ?? "",
                supportsQr: m["supportsQr"] as? Bool ?? false,
                loginKeys: m["loginKeys"] as? [String] ?? [],
                loginNeed: m["loginNeed"] as? [String] ?? [],
                manualHint: m["manualHint"] as? String ?? "",
                hasPlaylists: m["hasPlaylists"] as? Bool ?? false,
                hasUserPlaylists: m["hasUserPlaylists"] as? Bool ?? false,
                canExportPlaylist: m["canExportPlaylist"] as? Bool ?? false,
                playlistName: m["playlistName"] as? String ?? ""
            )
        }
        TrackItem.updateSourceNames(sourceMeta)
        let podcastSources = h["podcastSources"] as? [String] ?? []
        let radioSources = h["radioSources"] as? [String] ?? []
        let libraryStatus = h["libraryStatus"] as? String ?? "ready"
        let activeSources = h["sources"] as? [String] ?? ["library"]
        return ServerFeatures(
            sources: activeSources,
            libraryStatus: libraryStatus,
            library: activeSources.contains("library"),
            online: activeSources.contains("online") && !onlineSources.isEmpty,
            podcast: activeSources.contains("podcast"),
            radio: activeSources.contains("radio"),
            onlineSources: onlineSources,
            sourceMeta: sourceMeta,
            podcastSources: podcastSources,
            radioSources: radioSources,
            libraryScanning: h["libraryScanning"] as? Bool ?? false,
            remoteURL: h["remoteUrl"] as? String ?? "",
            readOnly: h["readOnly"] as? Bool ?? false,
            remoteError: h["remoteError"] as? String ?? "",
            message: h["message"] as? String ?? "",
            focus: h["focus"] as? String ?? ""
        )
    }


    public func fetchLocalDetailed(
        dir: String = "",
        query: String = "",
        offset: Int = 0,
        limit: Int = 200,
        includeDirs: Bool = false
    ) async throws -> LocalLibraryResult {
        var args: [String: Any] = [
            "offset": max(0, offset),
            "limit": max(1, min(limit, 500)),
            "dirs": includeDirs
        ]
        if !dir.isEmpty { args["dir"] = dir }
        if !query.isEmpty { args["q"] = query }
        let obj = try await invoke("library", args)
        if let tr = obj["transfer"] as? [String: Any] {
            return LocalLibraryResult(tracks: [], total: 0, scanning: false, transfer: parseTransferImport(tr))
        }
        let arr = obj["tracks"] as? [[String: Any]] ?? []
        let root = obj["root"] as? String ?? ""
        let dirs = obj["dirs"] as? [String] ?? []
        var dirCounts: [String: Int] = [:]
        if let rawCounts = obj["dirCounts"] as? [String: Any] {
            for (k, v) in rawCounts {
                if let n = (v as? NSNumber)?.intValue { dirCounts[k] = n }
            }
        }
        let scanErr = (obj["scanError"] as? String) ?? (obj["libraryError"] as? String)
        let tracks = arr.compactMap { localTrack($0, root: root) }
        return LocalLibraryResult(
            tracks: tracks,
            total: obj["total"] as? Int ?? tracks.count,
            scanning: obj["scanning"] as? Bool ?? false,
            dirs: dirs,
            dirCounts: dirCounts,
            error: scanErr?.isEmpty == true ? nil : scanErr
        )
    }

    public func rescanLocal() async throws {
        _ = try await invoke("rescan")
    }

    public func deleteLocalTrack(file: String) async throws {
        _ = try await invoke("library_delete", ["file": file])
    }

    // MARK: - 榜单与搜索


    public func fetchBoardsWithFirst(source: String = "", includeFirst: Bool = true, limit: Int = 30) async throws -> BoardsResult {
        var args: [String: Any] = [:]
        if !source.isEmpty { args["source"] = source }
        if includeFirst { args["first"] = true; args["limit"] = limit }
        let obj = try await invoke("boards", args)
        let arr = obj["boards"] as? [[String: Any]] ?? []
        let boards = arr.compactMap { b -> BoardInfo? in
            guard let id = b["id"] as? String, let name = b["name"] as? String else { return nil }
            let kind = b["kind"] as? String ?? ""
            return BoardInfo(id: id, name: name, source: b["source"] as? String ?? "", kind: kind)
        }
        let firstID = (obj["board"] as? [String: Any])?["id"] as? String ?? ""
        let tracks = (obj["tracks"] as? [[String: Any]] ?? []).compactMap { onlineTrack($0) }
        let firstErr = obj["firstError"] as? String ?? ""
        return BoardsResult(boards: boards, firstBoardID: firstID, tracks: tracks, hasMore: obj["hasMore"] as? Bool ?? false, firstError: firstErr)
    }

    public func fetchBoardTracksPage(boardID: String, limit: Int = 30, offset: Int = 0, query: String = "") async throws -> BoardTracksPage {
        var args: [String: Any] = ["id": boardID, "limit": limit]
        if offset > 0 { args["offset"] = offset }
        if !query.isEmpty { args["q"] = query }
        let obj = try await invoke("board", args)
        let arr = obj["tracks"] as? [[String: Any]] ?? []
        return BoardTracksPage(tracks: arr.compactMap { onlineTrack($0) }, hasMore: obj["hasMore"] as? Bool ?? false)
    }

    public func fetchOnlinePlaylists(source: String = "", query: String = "", mine: Bool = false, limit: Int = 30, offset: Int = 0, refresh: Bool = false) async throws -> BoardTracksPage {
        var args: [String: Any] = ["limit": limit, "offset": max(0, offset), "mine": mine]
        if refresh { args["refresh"] = true }
        if !source.isEmpty { args["source"] = source }
        if !query.isEmpty { args["q"] = query }
        let obj = try await invoke("playlists", args)
        let list = (obj["tracks"] as? [[String: Any]] ?? []).compactMap { onlineTrack($0) }
        return BoardTracksPage(tracks: list, hasMore: obj["hasMore"] as? Bool ?? false)
    }

    public func fetchOnlinePlaylistDetail(source: String = "", id: String = "", input: String = "", limit: Int = 50, offset: Int = 0) async throws -> (playlist: TrackItem, tracks: [TrackItem], total: Int, hasMore: Bool) {
        var args: [String: Any] = ["limit": limit, "offset": max(0, offset)]
        if !source.isEmpty { args["source"] = source }
        if !id.isEmpty { args["id"] = id }
        if !input.isEmpty { args["input"] = input }
        let obj = try await invoke("playlist", args)
        let pl = (obj["playlist"] as? [String: Any]).flatMap { onlineTrack($0) }
            ?? TrackItem(key: "\(source):\(id)", kind: "playlist", title: id, source: source, rid: id, url: "")
        let tracks = (obj["tracks"] as? [[String: Any]] ?? []).compactMap { ($0["file"] as? String)?.isEmpty == false ? localTrack($0, root: "") : onlineTrack($0) }
        return (pl, tracks, (obj["total"] as? NSNumber)?.intValue ?? tracks.count, obj["hasMore"] as? Bool ?? false)
    }

    public func fetchExportProgress(targetSource: String) async -> String? {
        guard let obj = try? await invoke("playlist_export_status", ["source": targetSource]),
              obj["active"] as? Bool == true,
              let msg = obj["message"] as? String, !msg.isEmpty else { return nil }
        return msg
    }

    public func exportPlaylist(targetSource: String, name: String = "", tracks: [TrackItem] = [], dir: String = "", fromSource: String = "", fromId: String = "") async throws -> String {
        var args: [String: Any] = ["source": targetSource]
        if !dir.isEmpty {
            args["dir"] = dir
        } else if !fromSource.isEmpty && !fromId.isEmpty {
            args["fromSource"] = fromSource
            args["fromId"] = fromId
            args["name"] = name
        } else {
            let items: [[String: Any]] = tracks.filter { $0.kind != "podcast" && $0.kind != "radio" && !$0.title.isEmpty }.map {
                ["source": $0.source, "rid": $0.rid, "title": $0.title, "artist": $0.artist]
            }
            args["name"] = name
            args["tracks"] = items
        }
        let obj = try await invoke("playlist_export", args)
        if let msg = obj["message"] as? String, !msg.isEmpty { return msg }
        let synced = (obj["synced"] as? NSNumber)?.intValue ?? 0
        return tr("已推送 \(synced) 首", "Pushed \(synced) tracks")
    }


    public func searchOnlineDetailed(query: String, source: String = "", limit: Int = 30, offset: Int = 0) async throws -> OnlineSearchResult {
        var args: [String: Any] = ["q": query, "source": source, "limit": limit]
        if offset > 0 { args["offset"] = offset }
        let obj = try await invoke("search", args)
        let arr = obj["tracks"] as? [[String: Any]] ?? []
        let tracks = arr.compactMap { onlineTrack($0) }
        let incomplete = obj["incomplete"] as? [String] ?? []
        var errMsg = obj["error"] as? String ?? ""
        if errMsg.isEmpty && tracks.isEmpty, let errs = obj["errors"] as? [String: String] {
            errMsg = errs.values.first(where: { !$0.isEmpty }) ?? ""
        }
        return OnlineSearchResult(tracks: tracks, incompleteSources: incomplete, hasMore: obj["hasMore"] as? Bool ?? false, error: errMsg)
    }

    public func fetchLyricLines(for track: TrackItem) async throws -> [LrcLine] {
        var args: [String: Any] = [:]
        if track.kind == "library", track.key.hasPrefix("library:") {
            args["file"] = String(track.key.dropFirst("library:".count))
        } else if !track.source.isEmpty && !track.rid.isEmpty {
            args["source"] = track.source
            args["rid"] = track.rid
        }
        let q = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " ")
        if !q.isEmpty { args["q"] = q }
        let obj = try await invoke("lyric", args)
        let arr = obj["lines"] as? [[String: Any]] ?? []
        return arr.enumerated().compactMap { idx, item in
            guard let text = item["text"] as? String, !text.isEmpty else { return nil }
            let t = (item["t"] as? NSNumber)?.doubleValue ?? 0
            return LrcLine(id: idx, time: t, text: text)
        }
    }

    public func fetchPic(for track: TrackItem) async throws -> String {
        var args: [String: Any] = [:]
        if !track.source.isEmpty && !track.rid.isEmpty {
            args["source"] = track.source
            args["rid"] = track.rid
        }
        let q = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " ")
        if !q.isEmpty { args["q"] = q }
        guard !args.isEmpty else { return "" }
        let obj = try await invoke("pic", args)
        return (obj["pic"] as? String ?? "")
    }

    // MARK: - 播客与电台

    public func fetchPodcastFeeds() async throws -> [PodcastFeed] {
        let obj = try await invoke("podcasts")
        return parsePodcastFeeds(obj["list"] as? [[String: Any]] ?? [])
    }

    public func fetchPodcastBoards(genre: String = "", limit: Int = 20, country: String = "") async throws -> PodcastBoardsResult {
        var args: [String: Any] = ["limit": limit]
        if !genre.isEmpty { args["genre"] = genre }
        if !country.isEmpty { args["country"] = country }
        let obj = try await invoke("podcasts_boards", args)
        let boards = parseFeedBoards(obj["boards"])
        let feeds = parsePodcastFeeds(obj["list"] as? [[String: Any]] ?? [])
        return PodcastBoardsResult(boards: boards, feeds: feeds)
    }

    public func fetchPodcastEpisodes(feed: PodcastFeed, source: String = "", country: String = "") async throws -> [TrackItem] {
        var args: [String: Any] = [:]
        if !feed.url.isEmpty {
            args["url"] = feed.url
            args["name"] = feed.name
        } else {
            args["id"] = feed.id
        }
        let obj = try await invoke("podcast", args)
        return parsePodcastEpisodes(
            obj["episodes"] as? [[String: Any]] ?? [],
            feedUrl: feed.url,
            feedName: feed.name,
            category: feed.category,
            source: source,
            country: country
        )
    }

    public func resolvePodcastInput(_ input: String, country: String = "") async throws -> PodcastResolveResult {
        var args: [String: Any] = ["input": input, "limit": 15]
        if !country.isEmpty { args["country"] = country }
        let obj = try await invoke("podcast_resolve", args)
        let mode = obj["mode"] as? String ?? "search"
        let feeds = parsePodcastFeeds(obj["list"] as? [[String: Any]] ?? [])
        let feedObj = obj["feed"] as? [String: Any]
        let feed = feedObj.flatMap { parsePodcastFeeds([$0]).first }
        let episodes = parsePodcastEpisodes(
            obj["episodes"] as? [[String: Any]] ?? [],
            feedUrl: feed?.url ?? "",
            feedName: feed?.name ?? "",
            category: feed?.category ?? "",
            source: "my"
        )
        return PodcastResolveResult(mode: mode, list: feeds, feed: feed, episodes: episodes)
    }

    private func parsePodcastEpisodes(
        _ arr: [[String: Any]],
        feedUrl: String,
        feedName: String,
        category: String,
        source: String,
        country: String = ""
    ) -> [TrackItem] {
        arr.compactMap { ep -> TrackItem? in
            guard let title = ep["title"] as? String, let audio = ep["audioUrl"] as? String, !audio.isEmpty else { return nil }
            let epKey = (ep["key"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ("podcast:" + audio)
            return TrackItem(
                key: epKey,
                kind: "podcast",
                title: title,
                artist: ep["artist"] as? String ?? feedName,
                album: feedName,
                dir: "",
                duration: ep["duration"] as? String ?? "",
                source: source,
                rid: "",
                pic: ep["pic"] as? String ?? "",
                url: audio,
                directUrl: audio,
                category: category,
                vipTag: "",
                vipPlayable: true,
                pubDate: ep["pubDate"] as? String ?? "",
                country: country,
                feedUrl: feedUrl,
                feedName: feedName
            )
        }
    }

    public func resolveRadioInput(_ input: String, country: String = "") async throws -> RadioResolveResult {
        var args: [String: Any] = ["input": input, "limit": 20]
        if !country.isEmpty { args["country"] = country }
        let obj = try await invoke("radio_resolve", args)
        let mode = obj["mode"] as? String ?? "search"
        let arr = obj["list"] as? [[String: Any]] ?? []
        return RadioResolveResult(mode: mode, list: arr.compactMap { radioTrack($0) })
    }

    public func fetchRadios() async throws -> [TrackItem] {
        let obj = try await invoke("radios")
        let arr = obj["list"] as? [[String: Any]] ?? []
        return arr.compactMap { radioTrack($0) }
    }

    public func fetchRadioBoards(id: String = "", limit: Int = 0, country: String = "") async throws -> RadioBoardsResult {
        var args: [String: Any] = [:]
        if limit > 0 { args["limit"] = limit }
        if !id.isEmpty { args["id"] = id }
        if !country.isEmpty { args["country"] = country }
        let obj = try await invoke("radios_boards", args)
        let boards = parseFeedBoards(obj["boards"])
        let cArr = obj["countries"] as? [[String: Any]] ?? []
        let countries = cArr.compactMap { c -> CountryOption? in
            let code = ((c["code"] as? String) ?? (c["id"] as? String) ?? "").uppercased()
            let rawName = (c["name"] as? String ?? "")
            let name = rawName.isEmpty ? code : rawName
            guard !code.isEmpty || !name.isEmpty else { return nil }
            return CountryOption(id: code, name: name)
        }
        let arr = obj["list"] as? [[String: Any]] ?? []
        return RadioBoardsResult(boards: boards, stations: arr.compactMap { radioTrack($0) }, countries: countries)
    }

    private func parseFeedBoards(_ raw: Any?) -> [FeedBoard] {
        (raw as? [[String: Any]] ?? []).compactMap { b in
            let bid = b["id"] as? String ?? ""
            let rawName = b["name"] as? String ?? ""
            let name = (bid.isEmpty && rawName.isEmpty) ? tr("全部", "All") : rawName
            guard !name.isEmpty else { return nil }
            return FeedBoard(id: bid, name: name)
        }
    }

    // MARK: - 本地收藏 / 历史 / 歌单 / 进度


    @discardableResult
    public func toggleFavorite(_ track: TrackItem) async throws -> Bool {
        var favorite = track
        favorite.savedAt = Double(Int(Date().timeIntervalSince1970))
        return store.toggleFavorite(favorite)
    }

    public func fetchHistory() async throws -> [TrackItem] {
        store.history
    }

    public func recordHistory(_ track: TrackItem) async throws {
        store.recordHistory(track)
    }

    public func clearHistory() async {
        store.clearHistory()
    }

    public func fetchAllProgress() async throws -> [String: TimeInterval] {
        store.progressPositions()
    }

    public func saveProgress(key: String, position: TimeInterval, duration: TimeInterval) async throws {
        store.saveProgress(key: key, position: position, duration: duration)
    }

    public func fetchPlaylists() async throws -> [PlaylistInfo] {
        store.customPlaylists
    }

    public func createPlaylist(name: String) async throws -> PlaylistInfo {
        try store.createPlaylist(name: name)
    }

    public func deletePlaylist(id: String) async throws {
        store.deletePlaylist(id: id)
    }

    public func addToPlaylist(playlistID: String, track: TrackItem) async throws {
        store.addToPlaylist(playlistID: playlistID, track: track)
    }

    public func addToPlaylist(playlistID: String, tracks: [TrackItem]) async throws {
        store.addToPlaylist(playlistID: playlistID, tracks: tracks)
    }

    public func removeFromPlaylist(playlistID: String, trackKey: String) async throws {
        store.removeFromPlaylist(playlistID: playlistID, trackKey: trackKey)
    }

    public func renamePlaylist(id: String, name: String) async throws {
        try store.renamePlaylist(id: id, name: name)
    }

    public func movePlaylist(id: String, to index: Int) async { store.movePlaylist(id: id, to: index) }

    // MARK: - 在线下载入库

    public struct DownloadResult: Sendable {
        public let file: String
        public let size: Int64
        public let skipped: Bool
    }

    public func checkDownloaded(_ tracks: [TrackItem], dir: String = "") async -> [Bool] {
        guard !tracks.isEmpty else { return [] }
        let items: [[String: Any]] = tracks.map { t in
            [
                "kind": t.kind,
                "source": t.source,
                "rid": t.rid,
                "url": t.directUrl.isEmpty ? t.url : t.directUrl,
                "dir": dir,
                "lang": MuzikoL10n.langCode,
                "title": t.title,
                "artist": t.artist.isEmpty ? t.feedName : t.artist
            ]
        }
        guard let obj = try? await invoke("download_check", ["items": items]),
              let arr = obj["exists"] as? [Any], arr.count == tracks.count else {
            return Array(repeating: false, count: tracks.count)
        }
        return arr.map { ($0 as? Bool) ?? (($0 as? NSNumber)?.boolValue ?? false) }
    }

    public func downloadTrack(_ track: TrackItem, quality: AudioQuality, dir: String = "") async throws -> DownloadResult {
        guard track.isDownloadable else {
            throw MuzikoAPIError.core(tr("该曲目不支持下载入库", "This track cannot be downloaded"))
        }
        let obj = try await invoke("download", [
            "kind": track.kind,
            "source": track.source,
            "rid": track.rid,
            "url": track.directUrl.isEmpty ? track.url : track.directUrl,
            "dir": dir,
            "quality": quality.rawValue,
            "title": track.title,
            "artist": track.artist.isEmpty ? track.feedName : track.artist
        ])
        let sizeVal: Int64
        if let n = obj["size"] as? NSNumber {
            sizeVal = n.int64Value
        } else if let i = obj["size"] as? Int {
            sizeVal = Int64(i)
        } else {
            sizeVal = 0
        }
        return DownloadResult(
            file: obj["file"] as? String ?? "",
            size: sizeVal,
            skipped: obj["skipped"] as? Bool ?? false
        )
    }

    // MARK: - 个人数据清理与统一迁移

    public func clearAllPersonalData() async throws {
        store.clearPersonalData()
    }

    public struct TransferExportResult: Sendable {
        public let kind: String
        public let json: String
        public let tianshu: String
        public let filename: String
        public let empty: Bool
    }

    public struct TransferImportResult: Sendable {
        public let kind: String
        public let health: ServerFeatures?
        public let vips: [VIPStatus]?
    }

    public struct TransferStartResult: Sendable {
        public let id: String
        public let url: String
        public let localUrl: String
        public let qrPng: String
        public let hasLan: Bool
    }

    public struct TransferPollResult: Sendable {
        public let status: String
        public let kind: String
        public let received: Bool
        public let error: String
        public let health: ServerFeatures?
        public let vips: [VIPStatus]?
    }

    public func transferExport(kind: String) async throws -> TransferExportResult {
        if kind == "user" { store.flush() }
        let d = try await invoke("transfer_export", ["kind": kind])
        return TransferExportResult(
            kind: d["kind"] as? String ?? kind,
            json: d["json"] as? String ?? "{}",
            tianshu: d["tianshu"] as? String ?? "",
            filename: d["filename"] as? String ?? "muziko.json",
            empty: d["empty"] as? Bool ?? false
        )
    }

    private func parseTransferImport(_ d: [String: Any], fallbackKind: String = "") -> TransferImportResult {
        let resolvedKind = d["kind"] as? String ?? fallbackKind
        if resolvedKind == "user" { store.reloadFromCore() }
        let h = (d["health"] as? [String: Any]).map { parseFeatures(["health": $0]) }
        let vips: [VIPStatus]? = (d["vips"] != nil) ? parseVips(d) : nil
        return TransferImportResult(kind: resolvedKind, health: h, vips: vips)
    }

    public func transferImport(kind: String, text: String, probe: Bool = false) async throws -> TransferImportResult {
        var args: [String: Any] = ["kind": kind, "text": text]
        if probe { args["probe"] = true }
        return parseTransferImport(try await invoke("transfer_import", args), fallbackKind: kind)
    }

    public func transferStart(kind: String) async throws -> TransferStartResult {
        if kind == "user" { store.flush() }
        let d = try await invoke("transfer_start", ["kind": kind])
        return TransferStartResult(
            id: d["id"] as? String ?? "",
            url: d["url"] as? String ?? "",
            localUrl: d["localUrl"] as? String ?? "",
            qrPng: d["qrPng"] as? String ?? "",
            hasLan: d["hasLan"] as? Bool ?? false
        )
    }

    public func transferPoll(id: String) async throws -> TransferPollResult {
        let d = try await invoke("transfer_poll", ["id": id])
        let received = d["received"] as? Bool ?? false
        let imp = received ? parseTransferImport(d) : nil
        return TransferPollResult(
            status: d["status"] as? String ?? "expired",
            kind: imp?.kind ?? (d["kind"] as? String ?? ""),
            received: received,
            error: d["error"] as? String ?? "",
            health: imp?.health,
            vips: imp?.vips
        )
    }

    // MARK: - 会员

    private func parseVips(_ obj: [String: Any]) -> [VIPStatus] {
        let arr = obj["vips"] as? [[String: Any]] ?? []
        return arr.compactMap { item in
            guard let platform = item["platform"] as? String, !platform.isEmpty else { return nil }
            let loggedIn = item["loggedIn"] as? Bool ?? false
            let rawState = item["tokenState"] as? String ?? ""
            let parsedState = VIPTokenState(rawValue: rawState) ?? (loggedIn ? .untested : .none)
            let checkedAt = (item["checkedAt"] as? NSNumber)?.int64Value ?? 0
            return VIPStatus(
                platform: platform,
                name: TrackItem.providerName(platform),
                loggedIn: loggedIn,
                cookie: item["cookie"] as? String ?? "",
                nickname: item["nickname"] as? String ?? "",
                vipLabel: item["vipLabel"] as? String ?? "",
                tokenState: loggedIn ? parsedState : .none,
                tokenSource: item["tokenSource"] as? String ?? "saved",
                tokenReason: item["tokenReason"] as? String ?? "",
                checkedAt: checkedAt
            )
        }
    }

    public func fetchVips() async throws -> [VIPStatus] {
        parseVips(try await invoke("vip"))
    }

    public func saveVip(platform: String, cookie: String, nickname: String = "") async throws -> [VIPStatus] {
        parseVips(try await invoke("vip_save", ["platform": platform, "cookie": cookie, "nickname": nickname]))
    }

    public func deleteVip(platform: String) async throws -> [VIPStatus] {
        parseVips(try await invoke("vip_delete", ["platform": platform]))
    }

    public func startVipQr(platform: String) async throws -> VIPQRStart {
        let d = try await invoke("vip_qr_start", ["platform": platform])
        let id = d["id"] as? String ?? ""
        let raw = d["image"] as? String ?? ""
        let b64 = raw.components(separatedBy: ",").last ?? raw
        let data = Data(base64Encoded: b64) ?? Data()
        let url = d["url"] as? String ?? ""
        return VIPQRStart(id: id, imageData: data, url: url)
    }

    public func pollVipQr(platform: String, id: String) async throws -> VIPQRPoll {
        let d = try await invoke("vip_qr_poll", ["platform": platform, "id": id])
        let status = d["status"] as? String ?? "wait"
        let msg = d["message"] as? String ?? ""
        let vips: [VIPStatus]? = d["vips"] != nil ? parseVips(d) : nil
        return VIPQRPoll(status: status, message: msg, vips: vips)
    }

    public struct SourceRow: Identifiable, Sendable {
        public let id: String
        public let label: String
        public var on: Bool
    }

    public struct SourcesResult: Sendable {
        public let rows: [SourceRow]
        public let json: String
        public let tianshu: String
        public let health: ServerFeatures?
    }

    public func manageSources(
        raw: String = "",
        toggle: String = "",
        del: String = "",
        move: String = "",
        useDefault: Bool = false,
        preview: Bool = false
    ) async throws -> SourcesResult {
        var args: [String: Any] = [:]
        if !raw.isEmpty { args["raw"] = raw }
        if !toggle.isEmpty { args["toggle"] = toggle }
        if !del.isEmpty { args["del"] = del }
        if !move.isEmpty { args["move"] = move }
        if useDefault { args["default"] = true }
        if preview { args["preview"] = true }
        let d = try await invoke("sources", args)
        let rows = (d["rows"] as? [[String: Any]] ?? []).map {
            SourceRow(id: $0["id"] as? String ?? "", label: $0["label"] as? String ?? "", on: $0["on"] as? Bool ?? false)
        }
        let h = (d["health"] as? [String: Any]).map { parseFeatures(["health": $0]) }
        return SourcesResult(rows: rows, json: d["json"] as? String ?? "{}", tianshu: d["tianshu"] as? String ?? "", health: h)
    }



    // MARK: - 映射与存储

    private func onlineTrack(_ d: [String: Any]) -> TrackItem? {
        let title = d["title"] as? String ?? ""
        let source = d["source"] as? String ?? ""
        let rid = d["rid"] as? String ?? ""
        guard !title.isEmpty, !rid.isEmpty else { return nil }
        let kind = (d["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "online"
        return TrackItem(
            key: (d["key"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (source + ":" + rid),
            kind: kind,
            title: title,
            artist: d["artist"] as? String ?? "",
            album: d["album"] as? String ?? "",
            dir: "",
            duration: d["duration"] as? String ?? "",
            source: source,
            rid: rid,
            pic: d["pic"] as? String ?? "",
            url: "",
            directUrl: "",
            category: "",
            vipTag: d["vipTag"] as? String ?? "",
            vipPlayable: d["vipPlayable"] as? Bool ?? false,
            pubDate: ""
        )
    }

    /// 判断封面地址是否属于服务端相对路径（具体路由解包统一由 Go 核心 NormalizeLocalPicFile 收口）。
    public static func isLocalCoverURI(_ raw: String) -> Bool {
        raw.hasPrefix("/") && !raw.hasPrefix("//")
    }

    private static func encodeMediaPath(_ relFile: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "%?#")
        return relFile.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
    }

    private func localTrack(_ d: [String: Any], root: String) -> TrackItem? {
        if (d["kind"] as? String) == "playlist" { return onlineTrack(d) }
        guard let title = d["title"] as? String, let file = d["file"] as? String, !file.isEmpty else { return nil }
        let dir = (file as NSString).deletingLastPathComponent
        let hasCover = d["hasCover"] as? Bool ?? false
        let rawPic = d["pic"] as? String ?? ""
        return TrackItem(
            key: (d["key"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ("library:" + file),
            kind: "library",
            title: title,
            artist: d["artist"] as? String ?? "",
            album: d["album"] as? String ?? "",
            dir: dir == "." ? "" : dir,
            duration: "",
            source: "",
            rid: "",
            pic: !rawPic.isEmpty ? rawPic : (hasCover ? "/pic?file=" + (file.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? file) : ""),
            url: "/lib/" + Self.encodeMediaPath(file),
            directUrl: "",
            category: "",
            vipTag: "",
            vipPlayable: true,
            pubDate: ""
        )
    }

    private func radioTrack(_ d: [String: Any]) -> TrackItem? {
        let name = (d["name"] as? String) ?? (d["title"] as? String) ?? ""
        let url = (d["url"] as? String) ?? (d["directUrl"] as? String) ?? ""
        guard !name.isEmpty, !url.isEmpty else { return nil }
        let direct = (d["directUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
        return TrackItem(
            key: (d["key"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ("radio:" + url),
            kind: "radio",
            title: name,
            artist: d["category"] as? String ?? tr("网络电台", "Radio"),
            album: "",
            dir: "",
            duration: "",
            source: d["source"] as? String ?? "",
            rid: "",
            pic: d["pic"] as? String ?? "",
            url: url,
            directUrl: direct,
            category: d["category"] as? String ?? tr("电台", "Radio"),
            vipTag: "",
            vipPlayable: true,
            pubDate: "",
            rawUrl: d["rawUrl"] as? String ?? "",
            codec: d["codec"] as? String ?? "",
            bitrate: d["bitrate"] as? Int ?? 0,
            country: d["country"] as? String ?? "",
            tags: d["tags"] as? String ?? ""
        )
    }

    private func parsePodcastFeeds(_ arr: [[String: Any]]) -> [PodcastFeed] {
        arr.compactMap { f in
            guard let name = f["name"] as? String else { return nil }
            let url = f["url"] as? String ?? ""
            let id = (f["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
            guard !id.isEmpty else { return nil }
            return PodcastFeed(
                id: id,
                name: name,
                category: f["category"] as? String ?? tr("播客", "Podcast"),
                url: url,
                pic: f["pic"] as? String ?? "",
                source: f["source"] as? String ?? ""
            )
        }
    }
}

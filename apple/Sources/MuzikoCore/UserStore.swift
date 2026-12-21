import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 全端统一用户数据薄内存镜像：
/// - 启动或核心就绪时从 Go `store`（`store_get`）一次性拉取快照建立只读内存镜像（高频 UI 渲染 0 FFI 开销）
/// - 写入委派 Go 核心 `store_set` / `store_mutate` / `store_import` / `store_export` / `store_flush`
public final class UserStore: @unchecked Sendable {
    public static let shared = UserStore()

    public static let themes = ["auto", "porcelain", "obsidian", "gold-auto", "paper", "gold", "mint-auto", "mint", "forest"]
    public static let tabs = ["online", "library", "podcast", "radio", "mine"]
    public static let sortModes = ["", "title", "title_desc", "artist", "artist_desc"]
    public static let speedSteps: [Float] = [1.0, 1.25, 1.5, 2.0]
    public static let builtinPlaylistIDs = ["fav", "podcast", "radio"]
    public static func isBuiltinPlaylist(_ id: String) -> Bool { builtinPlaylistIDs.contains(id) }
    public static let maxHistory = 100
    public static let maxPlaylists = 50
    public static let maxPlaylistItems = 500
    public static let maxProgress = 200
    public static let maxQueue = 500
    public static let maxSearchHistory = 8


    public struct StoredQueue: Sendable, Equatable {
        public var tracks: [TrackItem]
        public var index: Int
        public var time: TimeInterval

        public init(tracks: [TrackItem] = [], index: Int = -1, time: TimeInterval = 0) {
            self.tracks = tracks
            self.index = index
            self.time = time
        }
    }

    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "me.muziko.store", qos: .utility)
    private let fileURL: URL
    private var root: [String: Any] = [:] { didSet { cachedPlaylists = nil } }
    private var cachedPlaylists: [PlaylistInfo]? = nil
    private var loaded = false
    private var syncedFromCore = false

    public init(fileURL: URL = UserStore.defaultFileURL(), observeLifecycle: Bool = true) {
        self.fileURL = fileURL
        guard observeLifecycle else { return }
        #if canImport(UIKit)
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.flush()
            }
        }
        #endif
    }

    public static func defaultFileURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Muziko", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("muziko.json", isDirectory: false)
    }

    public var path: String { fileURL.path }

    public func snapshot() -> [String: Any] { locked { root } }

    @discardableResult
    public func flush() -> Bool {
        writeQueue.sync {}
        if EmbeddedCoreManager.shared.isRunning {
            return (try? EmbeddedCoreManager.shared.invoke("store_flush")) != nil
        }
        lock.lock()
        defer { lock.unlock() }
        loadLocked()
        return writeFallbackLocked()
    }

    // MARK: - 偏好

    public var theme: String {
        get { locked { let v = root["theme"] as? String ?? ""; return Self.themes.contains(v) ? v : "auto" } }
        set { setKV(["theme": Self.themes.contains(newValue) ? newValue : "auto"]) }
    }

    public var tab: String {
        get { locked { let v = root["tab"] as? String ?? ""; return Self.tabs.contains(v) ? v : "" } }
        set {
            let v = Self.tabs.contains(newValue) ? newValue : ""
            setKV(["tab": v.isEmpty ? NSNull() : v])
        }
    }

    public var sort: String {
        get { locked { let v = root["sort"] as? String ?? ""; return Self.sortModes.contains(v) ? v : "" } }
        set {
            let v = Self.sortModes.contains(newValue) ? newValue : ""
            setKV(["sort": v.isEmpty ? NSNull() : v])
        }
    }

    public var volume: Float {
        get { locked { Float(min(1, max(0, (root["volume"] as? NSNumber)?.doubleValue ?? 0.85))) } }
        set { setKV(["volume": Double(min(1, max(0, newValue)))]) }
    }

    public var playMode: PlayMode {
        get { locked { PlayMode(rawValue: root["play_mode"] as? String ?? "") ?? .list } }
        set { setKV(["play_mode": newValue.rawValue]) }
    }

    public var speedIndex: Int {
        get { locked { min(Self.speedSteps.count - 1, max(0, (root["speed_idx"] as? NSNumber)?.intValue ?? 0)) } }
        set { setKV(["speed_idx": min(Self.speedSteps.count - 1, max(0, newValue))]) }
    }

    public var playbackRate: Float {
        get { Self.speedSteps[speedIndex] }
        set {
            speedIndex = Self.speedSteps.enumerated().min { abs($0.element - newValue) < abs($1.element - newValue) }?.offset ?? 0
        }
    }

    public var quality: AudioQuality {
        get { locked { AudioQuality(rawValue: root["quality"] as? String ?? "") ?? .high } }
        set { setKV(["quality": newValue.rawValue]) }
    }

    public var forceProxy: Bool {
        get { locked { (root["proxy"] as? String) == "1" } }
        set { setKV(["proxy": newValue ? "1" : NSNull()]) }
    }

    public var musicDir: String {
        get { DeviceConfig.shared.musicDir }
        set { DeviceConfig.shared.musicDir = newValue }
    }

    public func savePreferences(localMusicDir: String? = nil, audioQuality: AudioQuality? = nil, playMode: PlayMode? = nil, playbackRate: Float? = nil) {
        if let localMusicDir { musicDir = localMusicDir }
        var kv: [String: Any] = [:]
        if let audioQuality { kv["quality"] = audioQuality.rawValue }
        if let playMode { kv["play_mode"] = playMode.rawValue }
        if let playbackRate {
            kv["speed_idx"] = Self.speedSteps.enumerated().min { abs($0.element - playbackRate) < abs($1.element - playbackRate) }?.offset ?? 0
        }
        if !kv.isEmpty { setKV(kv) }
    }

    private static func isValidMineTab(_ v: String) -> Bool {
        ["fav", "localpls", "podcast", "radio", "hist"].contains(v) || v.hasPrefix("cloud:")
    }

    public var mineTab: String {
        get { locked { let v = root["mine_tab"] as? String ?? ""; return Self.isValidMineTab(v) ? v : "fav" } }
        set { setKV(["mine_tab": Self.isValidMineTab(newValue) ? newValue : "fav"]) }
    }

    public var searchHistory: [String] { get { stringList("search_hist") } set { setKV(["search_hist": Array(newValue.prefix(Self.maxSearchHistory))]) } }
    public var podcastHistory: [String] { get { stringList("podcast_hist") } set { setKV(["podcast_hist": Array(newValue.prefix(Self.maxSearchHistory))]) } }
    public var radioHistory: [String] { get { stringList("radio_hist") } set { setKV(["radio_hist": Array(newValue.prefix(Self.maxSearchHistory))]) } }

    public var onlineSource: String {
        get { locked { (root["online_source"] as? String ?? "") } }
        set { setKV(["online_source": newValue]) }
    }

    public var podcastSource: String {
        get { locked { (root["podcast_source"] as? String ?? "") } }
        set { setKV(["podcast_source": newValue]) }
    }

    public var radioSource: String {
        get { locked { (root["radio_source"] as? String ?? "") } }
        set { setKV(["radio_source": newValue]) }
    }

    public var podcastCountry: String {
        get { locked { let v = (root["podcast_country"] as? String ?? "cn").lowercased(); return v.isEmpty ? "cn" : v } }
        set { let v = newValue.lowercased(); setKV(["podcast_country": v.isEmpty ? "cn" : v]) }
    }

    public var radioCountry: String {
        get { locked { (root["radio_country"] as? String ?? "").uppercased() } }
        set { setKV(["radio_country": newValue.uppercased()]) }
    }

    public var ignoredUpdateVersion: String {
        get { locked { (root["ignoredUpdateVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) } }
        set { let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines); setKV(["ignoredUpdateVersion": v.isEmpty ? NSNull() : v]) }
    }
    public var autoCheckUpdate: Bool {
        get { locked { (root["autoCheckUpdate"] as? Bool) ?? (root["autoCheckUpdate"] as? NSNumber)?.boolValue ?? true } }
        set { setKV(["autoCheckUpdate": newValue]) }
    }

    // MARK: - 收藏 / 历史 / 统一歌单 / 进度 / 队列

    private func builtinItems(id: String) -> [TrackItem] {
        playlists.first(where: { $0.id == id })?.items ?? []
    }

    private func setBuiltinItems(id: String, _ items: [TrackItem]) {
        var list = playlists
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx] = PlaylistInfo(id: id, name: list[idx].name, items: Array(items.prefix(Self.maxPlaylistItems)), updatedAt: Int64(Date().timeIntervalSince1970))
        playlists = list
    }

    @discardableResult
    private func toggleBuiltinPlaylist(
        id: String,
        ffiAction: String,
        ffiItem: [String: Any]?,
        ffiResultKey: String,
        match: (TrackItem) -> Bool,
        makeItem: () -> TrackItem
    ) -> Bool {
        if EmbeddedCoreManager.shared.isRunning,
           let item = ffiItem,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": ffiAction, "item": item]) {
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            return res[ffiResultKey] as? Bool ?? false
        }
        let cur = builtinItems(id: id)
        let existed = cur.contains(where: match)
        setBuiltinItems(id: id, existed ? cur.filter { !match($0) } : [makeItem()] + cur)
        return !existed
    }

    private static func podcastFeed(from item: TrackItem) -> PodcastFeed? {
        guard item.kind != "podcast", !item.url.isEmpty, !item.title.isEmpty else { return nil }
        return PodcastFeed(
            id: item.rid.isEmpty ? item.url : item.rid,
            name: item.title,
            category: item.category.isEmpty ? tr("播客", "Podcast") : item.category,
            url: item.url,
            pic: item.pic
        )
    }

    private static func podcastFeedItem(from feed: PodcastFeed, portableURL: String) -> TrackItem {
        TrackItem(
            key: "podcast_feed:\(portableURL)",
            kind: "podcast_feed",
            title: feed.name.isEmpty ? portableURL : feed.name,
            rid: feed.id.isEmpty ? portableURL : feed.id,
            pic: feed.pic,
            url: portableURL,
            category: feed.category
        )
    }

    public var favorites: [TrackItem] {
        get { builtinItems(id: "fav") }
        set { setBuiltinItems(id: "fav", newValue) }
    }

    public var history: [TrackItem] {
        get { locked { Array(decodeTracks(root["history"]).prefix(Self.maxHistory)) } }
        set { setKV(["history": encodeTracks(Array(newValue.prefix(Self.maxHistory)))]) }
    }

    public var playlists: [PlaylistInfo] {
        get {
            locked {
                if let cached = cachedPlaylists { return cached }
                let parsed = ensureBuiltins(decodePlaylists(root["playlists"]))
                cachedPlaylists = parsed
                return parsed
            }
        }
        set {
            let builtins = newValue.filter { Self.isBuiltinPlaylist($0.id) }
            let custom = Array(newValue.filter { !Self.isBuiltinPlaylist($0.id) }.prefix(max(0, Self.maxPlaylists - Self.builtinPlaylistIDs.count)))
            setKV(["playlists": encodePlaylists(ensureBuiltins(builtins + custom))])
        }
    }

    public var customPlaylists: [PlaylistInfo] { playlists.filter { !Self.isBuiltinPlaylist($0.id) } }

    public var podcastSubs: [PodcastFeed] {
        builtinItems(id: "podcast").compactMap(Self.podcastFeed(from:))
    }

    public var podcastFavEpisodes: [TrackItem] {
        builtinItems(id: "podcast").filter { $0.kind == "podcast" }
    }

    public func isPodcastSubscribed(_ url: String) -> Bool {
        let target = TrackItem.portableURL(url)
        return !target.isEmpty && builtinItems(id: "podcast").contains {
            $0.kind != "podcast" && !$0.title.isEmpty && TrackItem.portableURL($0.url) == target
        }
    }

    @discardableResult
    public func togglePodcastSub(_ feed: PodcastFeed) -> Bool {
        let u = TrackItem.portableURL(feed.url)
        guard !u.isEmpty else { return false }
        return toggleBuiltinPlaylist(
            id: "podcast",
            ffiAction: "toggle_podcast_sub",
            ffiItem: ["url": u, "title": feed.name, "rid": feed.id, "pic": feed.pic, "category": feed.category],
            ffiResultKey: "subscribed",
            match: { $0.kind != "podcast" && TrackItem.portableURL($0.url) == u },
            makeItem: { Self.podcastFeedItem(from: feed, portableURL: u) }
        )
    }

    public var radioSubs: [TrackItem] { builtinItems(id: "radio") }

    public func isRadioSubscribed(_ track: TrackItem) -> Bool {
        radioSubs.contains { $0.key == track.key || (!track.url.isEmpty && $0.url == track.url) }
    }

    @discardableResult
    public func toggleRadioSub(_ track: TrackItem) -> Bool {
        toggleBuiltinPlaylist(
            id: "radio",
            ffiAction: "toggle_radio_sub",
            ffiItem: encodeTracks([track]).first,
            ffiResultKey: "subscribed",
            match: { $0.key == track.key || (!track.url.isEmpty && $0.url == track.url) },
            makeItem: { track }
        )
    }

    public func isPlayed(key: String) -> Bool {
        locked {
            guard let raw = root["progress"] as? [String: Any],
                  let e = raw[key] as? [String: Any] else { return false }
            return (e["played"] as? Bool) == true
        }
    }

    public func playedKeys() -> Set<String> {
        locked {
            guard let raw = root["progress"] as? [String: Any] else { return [] }
            var out = Set<String>()
            for (k, v) in raw where ((v as? [String: Any])?["played"] as? Bool) == true { out.insert(k) }
            return out
        }
    }

    public func progressPositions() -> [String: TimeInterval] {
        locked {
            guard let raw = root["progress"] as? [String: Any] else { return [:] }
            var out: [String: TimeInterval] = [:]
            for (k, v) in raw {
                if let e = v as? [String: Any], let pos = (e["position"] as? NSNumber)?.doubleValue, pos > 0, (e["played"] as? Bool) != true {
                    out[k] = pos
                }
            }
            return out
        }
    }

    @discardableResult
    public func toggleFavorite(_ track: TrackItem) -> Bool {
        guard track.kind != "radio" else { return false }
        let plID = track.kind == "podcast" ? "podcast" : "fav"
        return toggleBuiltinPlaylist(
            id: plID,
            ffiAction: "toggle_fav",
            ffiItem: encodeTracks([track]).first,
            ffiResultKey: "added",
            match: { (plID != "podcast" || $0.kind == "podcast") && $0.key == track.key },
            makeItem: { track }
        )
    }

    public func recordHistory(_ track: TrackItem) {
        if EmbeddedCoreManager.shared.isRunning,
           let encoded = encodeTracks([track]).first,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "record_hist", "item": encoded]) {
            lock.withLock { if let h = res["history"] { root["history"] = h } }
            return
        }
        var list = history.filter { $0.key != track.key }
        list.insert(track, at: 0); history = list
    }

    public func clearHistory() {
        if EmbeddedCoreManager.shared.isRunning {
            _ = try? EmbeddedCoreManager.shared.invoke("store_set", ["history": NSNull()])
        }
        lock.withLock { _ = root.removeValue(forKey: "history") }
        if !EmbeddedCoreManager.shared.isRunning { history = [] }
    }

    private func hasPlaylistName(_ name: String, excluding id: String = "") -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !n.isEmpty && customPlaylists.contains { $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == n }
    }

    public func createPlaylist(name: String) throws -> PlaylistInfo {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? tr("未命名歌单", "Untitled Playlist") : trimmed
        if EmbeddedCoreManager.shared.isRunning {
            let res = try EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "create_playlist", "name": finalName])
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            if let po = res["playlist"] as? [String: Any], let id = po["id"] as? String {
                return PlaylistInfo(id: id, name: po["name"] as? String ?? finalName, items: [], updatedAt: (po["updatedAt"] as? NSNumber)?.int64Value ?? 0)
            }
        }
        if hasPlaylistName(finalName) { throw MuzikoAPIError.core(tr("已存在同名歌单", "A playlist with that name already exists")) }
        let pl = PlaylistInfo(id: "pl_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 100...999))", name: finalName, items: [], updatedAt: Int64(Date().timeIntervalSince1970))
        var list = playlists; list.insert(pl, at: 0); playlists = list
        return pl
    }

    public func deletePlaylist(id: String) {
        guard !Self.isBuiltinPlaylist(id) else { return }
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "delete_playlist", "id": id]) {
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            return
        }
        playlists = playlists.filter { $0.id != id }
    }

    public func addToPlaylist(playlistID: String, track: TrackItem) {
        addToPlaylist(playlistID: playlistID, tracks: [track])
    }

    public func addToPlaylist(playlistID: String, tracks: [TrackItem]) {
        guard !tracks.isEmpty else { return }
        if EmbeddedCoreManager.shared.isRunning {
            let encoded = encodeTracks(tracks)
            if !encoded.isEmpty,
               let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "add_to_playlist", "id": playlistID, "items": encoded]) {
                lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
                return
            }
        }
        var list = playlists
        guard let idx = list.firstIndex(where: { $0.id == playlistID }) else { return }
        let pl = list[idx]
        var seen = Set<String>()
        let merged = (tracks + pl.items).filter { seen.insert($0.key).inserted }
        list[idx] = PlaylistInfo(id: pl.id, name: pl.name, items: Array(merged.prefix(Self.maxPlaylistItems)), updatedAt: Int64(Date().timeIntervalSince1970))
        playlists = list
    }

    public func removeFromPlaylist(playlistID: String, trackKey: String) {
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "remove_from_playlist", "id": playlistID, "key": trackKey]) {
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            return
        }
        var list = playlists
        guard let idx = list.firstIndex(where: { $0.id == playlistID }) else { return }
        let pl = list[idx]
        list[idx] = PlaylistInfo(id: pl.id, name: pl.name, items: pl.items.filter { $0.key != trackKey }, updatedAt: Int64(Date().timeIntervalSince1970))
        playlists = list
    }

    public func renamePlaylist(id: String, name: String) throws {
        guard !Self.isBuiltinPlaylist(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MuzikoAPIError.core(tr("歌单名称不能为空", "Playlist name cannot be empty")) }
        if EmbeddedCoreManager.shared.isRunning {
            let res = try EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "rename_playlist", "id": id, "name": trimmed])
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            return
        }
        if hasPlaylistName(trimmed, excluding: id) { throw MuzikoAPIError.core(tr("已存在同名歌单", "A playlist with that name already exists")) }
        var list = playlists
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let pl = list[idx]
        list[idx] = PlaylistInfo(id: pl.id, name: trimmed, items: pl.items, updatedAt: Int64(Date().timeIntervalSince1970))
        playlists = list
    }

    public func movePlaylist(id: String, to index: Int) {
        guard !Self.isBuiltinPlaylist(id) else { return }
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "move_playlist", "id": id, "index": index]) {
            lock.withLock { if let pls = res["playlists"] { root["playlists"] = pls } }
            return
        }
        var custom = customPlaylists
        guard let from = custom.firstIndex(where: { $0.id == id }), custom.count > 1 else { return }
        let to = max(0, min(index, custom.count - 1))
        guard to != from else { return }
        custom.insert(custom.remove(at: from), at: to)
        playlists = playlists.filter { Self.isBuiltinPlaylist($0.id) } + custom
    }

    public func saveProgress(key: String, position: TimeInterval, duration: TimeInterval) {
        guard !key.isEmpty, position.isFinite, position >= 0 else { return }
        let dur = (duration.isFinite && duration > 0) ? duration : 0
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "save_progress", "key": key, "position": position, "duration": dur]) {
            lock.withLock { if let p = res["progress"] { root["progress"] = p } }
            return
        }
        lock.withLock {
            loadLocked()
            var pm = root["progress"] as? [String: [String: Any]] ?? [:]
            if dur > 0 && position >= dur - 5 { pm.removeValue(forKey: key) }
            else { pm[key] = ["position": position, "duration": dur, "updatedAt": Int64(Date().timeIntervalSince1970)] }
            root["progress"] = pm
        }
    }

    public var queue: StoredQueue {
        locked {
            guard let o = root["queue"] as? [String: Any] else { return StoredQueue() }
            let tracks = Array(decodeTracks(o["queue"]).prefix(Self.maxQueue))
            let idx = tracks.isEmpty ? -1 : min(max(0, (o["index"] as? NSNumber)?.intValue ?? 0), tracks.count - 1)
            let t = (o["time"] as? NSNumber)?.doubleValue ?? 0
            return StoredQueue(tracks: tracks, index: idx, time: (t.isFinite && t > 0) ? t : 0)
        }
    }

    public func saveQueue(_ tracks: [TrackItem], index: Int, time: TimeInterval = 0) {
        let t = (time.isFinite && time > 0) ? time : 0
        let capped = Array(tracks.prefix(Self.maxQueue))
        let idx = capped.isEmpty ? -1 : min(max(0, index), capped.count - 1)
        nonisolated(unsafe) let encoded = encodeTracks(capped)
        lock.withLock {
            loadLocked()
            root["queue"] = ["queue": encoded, "index": idx, "time": t]
        }
        if EmbeddedCoreManager.shared.isRunning {
            writeQueue.async {
                _ = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "save_queue", "queue": encoded, "index": idx, "time": t])
            }
        }
    }

    // MARK: - 导入 / 导出 / 清空

    public func exportData() -> Data {
        writeQueue.sync {}
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_export"),
           let json = res["json"] as? String {
            return Data(json.utf8)
        }
        return (try? JSONSerialization.data(withJSONObject: snapshot(), options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    @discardableResult
    public func importRoot(_ incoming: [String: Any]) -> Bool {
        writeQueue.sync {}
        if EmbeddedCoreManager.shared.isRunning,
           let data = try? JSONSerialization.data(withJSONObject: incoming),
           let raw = String(data: data, encoding: .utf8),
           let res = try? EmbeddedCoreManager.shared.invoke("store_import", ["json": raw]) {
            lock.withLock {
                if let r = res["root"] as? [String: Any] { root = r; loaded = true; syncedFromCore = true }
            }
            return true
        }
        return lock.withLock {
            root = incoming; loaded = true
            return writeFallbackLocked()
        }
    }

    public func reloadFromCore() {
        writeQueue.sync {}
        if EmbeddedCoreManager.shared.isRunning,
           let obj = try? EmbeddedCoreManager.shared.invoke("store_get") {
            lock.withLock {
                root = obj
                loaded = true
                syncedFromCore = true
            }
            return
        }
        lock.withLock {
            loaded = false
            syncedFromCore = false
            loadLocked()
        }
    }

    public func clearPersonalData() {
        writeQueue.sync {}
        if EmbeddedCoreManager.shared.isRunning,
           let res = try? EmbeddedCoreManager.shared.invoke("store_mutate", ["action": "clear_all"]) {
            lock.withLock { if let r = res["root"] as? [String: Any] { root = r; loaded = true; syncedFromCore = true } }
            return
        }
        lock.withLock {
            loadLocked()
            root = [:]
            _ = writeFallbackLocked()
        }
    }

    // MARK: - 内部镜像读写

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return body()
    }

    private func setKV(_ kv: [String: Any]) {
        lock.lock()
        loadLocked()
        for (k, v) in kv {
            if v is NSNull { root.removeValue(forKey: k) } else { root[k] = v }
        }
        lock.unlock()
        if EmbeddedCoreManager.shared.isRunning {
            nonisolated(unsafe) let payload = kv
            writeQueue.async {
                _ = try? EmbeddedCoreManager.shared.invoke("store_set", payload)
            }
        }
    }

    private func loadLocked() {
        if !syncedFromCore && EmbeddedCoreManager.shared.isRunning {
            lock.unlock()
            let fetched = try? EmbeddedCoreManager.shared.invoke("store_get")
            lock.lock()
            if let obj = fetched {
                if !syncedFromCore {
                    root = obj; loaded = true; syncedFromCore = true
                }
                return
            }
        }
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        root = obj
    }

    private func writeFallbackLocked() -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return false }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: fileURL, options: .atomic)) != nil
    }

    private func stringList(_ key: String) -> [String] {
        locked { Array(((root[key] as? [Any])?.compactMap { $0 as? String } ?? []).filter { !$0.isEmpty }.prefix(Self.maxSearchHistory)) }
    }

    private func decodeTracks(_ value: Any?) -> [TrackItem] {
        guard let arr = value as? [[String: Any]], !arr.isEmpty, let data = try? JSONSerialization.data(withJSONObject: arr) else { return [] }
        return (try? JSONDecoder().decode([TrackItem].self, from: data))?.filter { !$0.key.isEmpty } ?? []
    }

    private func encodeTracks(_ tracks: [TrackItem]) -> [[String: Any]] {
        guard !tracks.isEmpty, let data = try? JSONEncoder().encode(tracks), let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr
    }

    private func ensureBuiltins(_ list: [PlaylistInfo]) -> [PlaylistInfo] {
        var out = list
        for (id, name) in [("fav", "音乐收藏"), ("podcast", "播客收藏"), ("radio", "电台收藏")] where !out.contains(where: { $0.id == id }) {
            out.append(PlaylistInfo(id: id, name: name, items: [], updatedAt: 0))
        }
        return out
    }

    private func decodePlaylists(_ value: Any?) -> [PlaylistInfo] {
        guard let arr = value as? [[String: Any]] else { return [] }
        return arr.prefix(Self.maxPlaylists).compactMap { o in
            guard let id = o["id"] as? String, !id.isEmpty, let name = o["name"] as? String, !name.isEmpty else { return nil }
            return PlaylistInfo(id: id, name: name, items: Array(decodeTracks(o["items"]).prefix(Self.maxPlaylistItems)), updatedAt: (o["updatedAt"] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private func encodePlaylists(_ pls: [PlaylistInfo]) -> [[String: Any]] {
        guard !pls.isEmpty, let data = try? JSONEncoder().encode(Array(pls.prefix(Self.maxPlaylists))), let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr
    }
}

/// 设备本地配置（存放在数据目录 `muziko.cfg`，不同步）：本地曲库路径、菜单栏图标、目录标记、窗口几何与能力快照。
public final class DeviceConfig: @unchecked Sendable {
    public static let shared = DeviceConfig()

    public struct WindowFrame: Sendable, Equatable {
        public var x: Double?
        public var y: Double?
        public var width: Double
        public var height: Double

        public init(x: Double? = nil, y: Double? = nil, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    private struct Store: Codable {
        var musicDir: String?
        var showMenuBar: Bool?
        var hasLocalDirs: Bool?
        var cachedFeatures: ServerFeatures?
        var lastUpdateCheckAt: Double?
        var windowX: Double?
        var windowY: Double?
        var windowW: Double?
        var windowH: Double?
    }

    private let lock = NSLock()
    private let fileURL: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()
    private var store = Store()
    private var lastData: Data?
    private var loaded = false

    public init(fileURL: URL = UserStore.defaultFileURL().deletingLastPathComponent().appendingPathComponent("muziko.cfg", isDirectory: false)) {
        self.fileURL = fileURL
    }

    public var musicDir: String {
        get { read { $0.musicDir ?? "" } }
        set { update { $0.musicDir = newValue.isEmpty ? nil : newValue } }
    }

    public var showMenuBar: Bool {
        get { read { $0.showMenuBar ?? true } }
        set { update { $0.showMenuBar = newValue ? nil : false } }
    }

    public var hasLocalDirs: Bool {
        get { read { $0.hasLocalDirs ?? false } }
        set { update { $0.hasLocalDirs = newValue ? true : nil } }
    }

    public var cachedFeatures: ServerFeatures? {
        get { read { $0.cachedFeatures } }
        set { update { $0.cachedFeatures = newValue } }
    }

    public var lastUpdateCheckAt: TimeInterval {
        get { read { $0.lastUpdateCheckAt ?? 0 } }
        set { update { $0.lastUpdateCheckAt = newValue > 0 ? newValue : nil } }
    }

    public var windowFrame: WindowFrame? {
        get {
            read { s in
                guard let w = s.windowW, let h = s.windowH,
                      w.isFinite, h.isFinite, w >= 360, w <= 8192, h >= 480, h <= 4320 else { return nil }
                return WindowFrame(
                    x: s.windowX?.isFinite == true ? s.windowX : nil,
                    y: s.windowY?.isFinite == true ? s.windowY : nil,
                    width: w,
                    height: h
                )
            }
        }
        set {
            update { s in
                let half: (Double) -> Double = { ($0 * 2).rounded() / 2 }
                if let f = newValue, f.width.isFinite, f.height.isFinite,
                   f.width >= 360, f.width <= 8192, f.height >= 480, f.height <= 4320 {
                    s.windowW = half(f.width)
                    s.windowH = half(f.height)
                    s.windowX = f.x.flatMap { $0.isFinite ? half($0) : nil }
                    s.windowY = f.y.flatMap { $0.isFinite ? half($0) : nil }
                } else {
                    (s.windowX, s.windowY, s.windowW, s.windowH) = (nil, nil, nil, nil)
                }
            }
        }
    }

    private func read<T>(_ body: (Store) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return body(store)
    }

    private func update(_ body: (inout Store) -> Void) {
        lock.lock()
        loadLocked()
        body(&store)
        guard let data = try? encoder.encode(store), data != lastData else { lock.unlock(); return }
        lastData = data
        lock.unlock()
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            store = decoded
        }
        lastData = try? encoder.encode(store)
    }
}

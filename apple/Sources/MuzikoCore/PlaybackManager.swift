import Foundation
import AVFoundation
import MediaPlayer
import Combine
import Network
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 高频播放时间状态（每 0.5s 更新）：与低频队列/曲目状态拆离，避免曲目列表与外壳随进度条高频重绘。
@MainActor
public final class PlaybackTimeState: ObservableObject {
    @Published public internal(set) var currentTime: TimeInterval = 0
    @Published public internal(set) var duration: TimeInterval = 0
    public init() {}
}

/// Apple 生态（iOS / iPadOS / macOS）统一原生播放引擎。
/// - 受保护媒体按同源范围加载，直连音源不附带服务凭据
/// - 完整接入 MPNowPlayingInfoCenter（含异步专辑封面 MPMediaItemArtwork）与 MPRemoteCommandCenter
/// - 支持来电中断与耳机/蓝牙断开自动暂停、队列持久化、置顶插播、4 种循环模式、1.0x~2.0x 倍速、睡眠定时、失败代理重试与自动跳歌
@MainActor
public final class PlaybackManager: ObservableObject {
    public let timeState = PlaybackTimeState()
    @Published public private(set) var queue: [TrackItem] = []
    @Published public private(set) var currentIndex: Int = -1
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isBuffering: Bool = false
    public var currentTime: TimeInterval {
        get { timeState.currentTime }
        set { timeState.currentTime = newValue }
    }
    public var duration: TimeInterval {
        get { timeState.duration }
        set { timeState.duration = newValue }
    }
    @Published public var playMode: PlayMode = .list {
        didSet { persistConfig() }
    }
    @Published public var audioQuality: AudioQuality = .high {
        didSet { persistConfig() }
    }
    @Published public var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying {
                player.rate = effectivePlaybackRate
                updateNowPlayingInfo()
            }
            persistConfig()
        }
    }
    private var effectivePlaybackRate: Float {
        (currentTrack?.isLive ?? false) ? 1.0 : playbackRate
    }
    @Published public var volume: Float = 0.85 {
        didSet {
            let clamped = max(0, min(1, volume))
            player.volume = clamped
            if clamped > 0.01 { lastNonZeroVolume = clamped }
            scheduleVolumeSave(clamped)
        }
    }
    @Published public private(set) var isProxied: Bool = false
    @Published public private(set) var currentPlaybackURL: String = ""
    @Published public var forceProxy: Bool = false {
        didSet { store.forceProxy = forceProxy }
    }
    private var lastNonZeroVolume: Float = 0.85
    @Published public private(set) var sleepTimerMinutes: Int = 0
    @Published public private(set) var sleepTimerEndDate: Date? = nil
    @Published public private(set) var lyrics: [LrcLine] = []

    public var currentTrack: TrackItem? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }
    /// 播放中或用户主动切歌/缓冲中，避免切歌瞬间 UI 在播放与暂停间闪烁
    public var isPlayingOrLoading: Bool { isPlaying || (isBuffering && userWantsToPlay) }

    public private(set) var playSessionID: Int = 0
    public var onTrackStarted: ((TrackItem, Int) -> Void)?
    public var onProgressTick: ((TrackItem, TimeInterval, TimeInterval) -> Void)?
    public var onToast: ((String, Bool) -> Void)?

    private func emitToast(_ text: String, isError: Bool = false) {
        onToast?(text, isError)
    }

    private func isNetworkTrack(_ track: TrackItem?) -> Bool { track.map { $0.kind != "library" } ?? false }

    private func recoverFromStaleInterruptionIfPossible() -> Bool {
        guard isAudioSessionInterrupted else { return true }
        if activateAudioSessionIfNeeded() {
            isAudioSessionInterrupted = false
            shouldResumeAfterInterruption = false
            return true
        }
        shouldResumeAfterInterruption = true
        updateNowPlayingInfo()
        emitToast(tr("当前音频被系统占用，稍后自动恢复", "Audio is interrupted by the system and will resume shortly"))
        return false
    }

    private func prepareUserPlayback(resetFailures: Bool = true) {
        if resetFailures { consecutiveFailures = 0 }
        waitingForNetworkRecovery = false
        userWantsToPlay = true
        shouldResumeAfterInterruption = false
        _ = recoverFromStaleInterruptionIfPossible()
    }

    private func pauseForOffline(_ message: String) {
        waitingForNetworkRecovery = true
        cancelStallTask()
        resolveTask?.cancel()
        resolveTask = nil
        isBuffering = false
        player.pause()
        updateNowPlayingInfo()
        emitToast(message, isError: true)
    }

    private func ensureAudioSessionActive() -> Bool {
        guard activateAudioSessionIfNeeded() else {
            userWantsToPlay = false
            isBuffering = false
            player.pause()
            updateNowPlayingInfo()
            emitToast(tr("无法激活系统音频会话，请重试", "Unable to activate audio session"), isError: true)
            return false
        }
        return true
    }

    private let player = AVPlayer()
    private let store: UserStore
    private var volumeSaveTask: Task<Void, Never>?
    private var activeMediaTrack: TrackItem?
    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var itemEndObserver: NSObjectProtocol?
    nonisolated(unsafe) private var itemFailedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var itemStalledObserver: NSObjectProtocol?
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var mediaServicesResetObserver: NSObjectProtocol?
    #if os(iOS)
    nonisolated(unsafe) private var backgroundSaveObservers: [NSObjectProtocol] = []
    #endif
    private var itemCancellables = Set<AnyCancellable>()
    private var timeControlCancellable: AnyCancellable?
    private let pathMonitor = NWPathMonitor()
    private var isNetworkSatisfied: Bool = true
    private var networkSig: Int = 0
    private var loadedNetworkSig: Int = 0
    private var waitingForNetworkRecovery: Bool = false
    private var lastNetRefreshAt: CFAbsoluteTime = 0
    private var offlineDebounceTask: Task<Void, Never>?
    private var stallTask: Task<Void, Never>?
    nonisolated(unsafe) private var sleepTimer: Timer?
    private var consecutiveFailures: Int = 0
    private var retryStage: Int = 0 // 0=首次直连, 1=fresh重取直链, 2=fresh+proxy代理兜底
    private var lastProgressSaveAt: Date = .distantPast
    /// 用户播放意图（与系统音频中断、会话激活状态解耦）
    private var userWantsToPlay: Bool = false
    /// 系统音频中断状态（来电/闹钟等系统占用期间为 true）
    private var isAudioSessionInterrupted: Bool = false
    /// 中断开始前是否处于用户希望播放的状态（含慢取链、缓冲与自动切歌中）
    private var shouldResumeAfterInterruption: Bool = false
    #if os(iOS)
    private let audioSessionQueue = DispatchQueue(label: "me.muziko.audio-session", qos: .userInitiated)
    private var audioSessionActive: Bool = false
    #endif
    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private static let artworkSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()
    private let artworkCache: NSCache<NSString, MPMediaItemArtwork> = {
        let c = NSCache<NSString, MPMediaItemArtwork>()
        c.countLimit = 24
        return c
    }()
    private var currentArtwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var lastPlayRequestKey: String = ""
    private var lastPlayRequestAt: CFAbsoluteTime = 0
    private var loadedItemTrackKey: String = ""
    private var pendingResumeTime: TimeInterval = 0
    private var seekID = 0
    private var startedSessionID = 0

    private var canStartPlaybackNow: Bool {
        userWantsToPlay && !isAudioSessionInterrupted
    }

    public init(store: UserStore = .shared) {
        self.store = store
        self.playMode = store.playMode
        self.audioQuality = store.quality
        self.playbackRate = store.playbackRate
        self.volume = store.volume
        self.forceProxy = store.forceProxy

        let saved = store.queue
        self.queue = saved.tracks
        self.currentIndex = saved.index
        self.currentTime = saved.time
        self.player.volume = store.volume
        self.player.automaticallyWaitsToMinimizeStalling = true

        configureAudioSession()
        configureRemoteCommands()
        installTimeControlObserver()
        installTimeObserver()
        startNetworkMonitor()
    }

    deinit {
        pathMonitor.cancel()
        volumeSaveTask?.cancel()
        offlineDebounceTask?.cancel()
        stallTask?.cancel()
        resolveTask?.cancel()
        artworkTask?.cancel()
        sleepTimer?.invalidate()
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        let observers = [itemEndObserver, itemFailedObserver, itemStalledObserver, interruptionObserver, routeChangeObserver, mediaServicesResetObserver].compactMap { $0 }
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        #if os(iOS)
        for obs in backgroundSaveObservers { NotificationCenter.default.removeObserver(obs) }
        #endif
    }

    // MARK: - Queue & Playback Control

    private func isDuplicateRapidTrigger(for trackKey: String) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        return trackKey == lastPlayRequestKey && (now - lastPlayRequestAt) < 0.35
    }

    public func playList(_ tracks: [TrackItem], startIndex: Int, resumeAt: TimeInterval = 0) {
        guard !tracks.isEmpty else { return }
        let safeIdx = max(0, min(startIndex, tracks.count - 1))
        if isDuplicateRapidTrigger(for: tracks[safeIdx].key) { return }
        queue = tracks
        currentIndex = safeIdx
        prepareUserPlayback()
        playCurrent(retryStage: 0, resumeAt: resumeAt)
        persistQueue()
    }

    public func playInsertNext(_ track: TrackItem, resumeAt: TimeInterval = 0) {
        if queue.isEmpty {
            playList([track], startIndex: 0, resumeAt: resumeAt)
            return
        }
        if isDuplicateRapidTrigger(for: track.key) { return }
        if let idx = queue.firstIndex(where: { $0.key == track.key }) {
            if idx == currentIndex {
                if !isPlayingOrLoading { togglePlayPause() }
                return
            }
            queue.remove(at: idx)
            if idx < currentIndex { currentIndex -= 1 }
        }
        let insertIdx = min(max(0, currentIndex + 1), queue.count)
        queue.insert(track, at: insertIdx)
        currentIndex = insertIdx
        prepareUserPlayback()
        playCurrent(retryStage: 0, resumeAt: resumeAt)
        persistQueue()
    }

    public enum EnqueueResult { case queuedEmpty, queuedNext, alreadyPlaying }

    @discardableResult
    public func enqueueNext(_ track: TrackItem) -> EnqueueResult {
        if queue.isEmpty {
            queue.append(track)
            currentIndex = 0
            persistQueue()
            return .queuedEmpty
        }
        if let idx = queue.firstIndex(where: { $0.key == track.key }) {
            if idx == currentIndex { return .alreadyPlaying }
            queue.remove(at: idx)
            if idx < currentIndex { currentIndex -= 1 }
        }
        let insertIdx = min(max(0, currentIndex + 1), queue.count)
        queue.insert(track, at: insertIdx)
        persistQueue()
        return .queuedNext
    }

    public func playIndex(_ index: Int) {
        guard index >= 0 && index < queue.count else { return }
        if isDuplicateRapidTrigger(for: queue[index].key) { return }
        currentIndex = index
        prepareUserPlayback()
        playCurrent(retryStage: 0, resumeAt: 0)
        persistQueue()
    }

    public func moveQueueItem(from source: IndexSet, to destination: Int) {
        let currentKey = currentTrack?.key
        var copy = queue
        let moving = source.sorted().map { copy[$0] }
        for idx in source.sorted(by: >) {
            copy.remove(at: idx)
        }
        let adjustedDest = min(destination - source.filter { $0 < destination }.count, copy.count)
        copy.insert(contentsOf: moving, at: max(0, adjustedDest))
        queue = copy
        if let key = currentKey, let newIdx = queue.firstIndex(where: { $0.key == key }) {
            currentIndex = newIdx
        }
        persistQueue()
    }

    public func moveQueueItem(fromIndex: Int, toIndex: Int) {
        guard fromIndex != toIndex,
              fromIndex >= 0, toIndex >= 0,
              fromIndex < queue.count, toIndex < queue.count else { return }
        let moved = queue.remove(at: fromIndex)
        queue.insert(moved, at: toIndex)
        if currentIndex == fromIndex {
            currentIndex = toIndex
        } else if fromIndex < currentIndex && toIndex >= currentIndex {
            currentIndex -= 1
        } else if fromIndex > currentIndex && toIndex <= currentIndex {
            currentIndex += 1
        }
        persistQueue()
    }

    public func toggleMute() {
        if volume > 0.01 {
            volume = 0
        } else {
            volume = lastNonZeroVolume > 0.01 ? lastNonZeroVolume : 0.85
        }
    }

    public func removeFromQueue(at index: Int) {
        guard index >= 0 && index < queue.count else { return }
        let removingCurrent = (index == currentIndex)
        queue.remove(at: index)
        if queue.isEmpty {
            clearQueue()
            return
        }
        if index < currentIndex {
            currentIndex -= 1
        } else if removingCurrent {
            currentIndex = min(index, queue.count - 1)
            playCurrent(retryStage: 0, resumeAt: 0)
        }
        persistQueue()
    }

    private func flushActiveProgress() {
        guard let track = activeMediaTrack, !track.isLive, currentTime >= 3 else { return }
        onProgressTick?(track, currentTime, duration)
    }

    public func clearQueue() {
        flushActiveProgress()
        userWantsToPlay = false
        shouldResumeAfterInterruption = false
        waitingForNetworkRecovery = false
        offlineDebounceTask?.cancel(); offlineDebounceTask = nil
        playSessionID += 1
        cancelStallTask()
        resolveTask?.cancel()
        resolveTask = nil
        lastPlayRequestKey = ""
        lastPlayRequestAt = 0
        activeMediaTrack = nil
        itemCancellables.removeAll()
        currentPlaybackURL = ""
        player.pause()
        player.replaceCurrentItem(with: nil)
        loadedItemTrackKey = ""
        loadedNetworkSig = 0
        pendingResumeTime = 0
        queue = []
        currentIndex = -1
        isPlaying = false
        isBuffering = false
        currentTime = 0
        duration = 0
        lyrics = []
        currentArtwork = nil
        artworkTask?.cancel()
        persistQueue()
        updateNowPlayingInfo()
        #if os(iOS)
        audioSessionActive = false
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    /// 一键打乱当前队列：保持正在播放曲目位于队首（索引 0），将其余曲目随机重排。
    @discardableResult
    public func shuffleQueue() -> Bool {
        guard queue.count > 1 else { return false }
        if let current = currentTrack, currentIndex >= 0 && currentIndex < queue.count {
            var rest = queue
            rest.remove(at: currentIndex)
            rest.shuffle()
            queue = [current] + rest
            currentIndex = 0
        } else {
            queue.shuffle()
            currentIndex = 0
        }
        persistQueue()
        return true
    }

    public func reorderQueue(_ newQueue: [TrackItem], currentIndex newIndex: Int? = nil) {
        guard newQueue.count == queue.count else { return }
        let currentKey = currentTrack?.key
        queue = newQueue
        if let newIndex, queue.indices.contains(newIndex) {
            currentIndex = newIndex
        } else if let key = currentKey, let idx = queue.firstIndex(where: { $0.key == key }) {
            currentIndex = idx
        }
        persistQueue(time: currentTrack?.isLive == true ? 0 : currentTime)
    }

    public func togglePlayPause() {
        if isPlaying || isBuffering || userWantsToPlay || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            pause()
        } else {
            resume()
        }
    }

    public func resume() {
        guard let track = currentTrack else { return }
        userWantsToPlay = true
        guard recoverFromStaleInterruptionIfPossible(), ensureAudioSessionActive() else { return }
        if !isNetworkSatisfied && isNetworkTrack(track) {
            pauseForOffline(tr("当前无网络连接，恢复后将自动续播", "No network connection, will resume when online"))
            return
        }
        waitingForNetworkRecovery = false
        let item = player.currentItem
        let netSwitched = isNetworkTrack(track) && loadedNetworkSig != 0 && networkSig != 0 && loadedNetworkSig != networkSig
        let bufferEmpty = (item?.isPlaybackBufferEmpty ?? true) && !(item?.isPlaybackLikelyToKeepUp ?? false)
        if item == nil || item?.status == .failed || loadedItemTrackKey != track.key || (netSwitched && bufferEmpty) {
            playCurrent(retryStage: netSwitched ? 1 : 0, resumeAt: currentTime)
            return
        }
        if pendingResumeTime <= 0 { player.rate = effectivePlaybackRate }
        if player.timeControlStatus != .playing { scheduleStallRecovery() }
        updateNowPlayingInfo()
    }

    public func pause() {
        userWantsToPlay = false
        shouldResumeAfterInterruption = false
        waitingForNetworkRecovery = false
        cancelStallTask()
        resolveTask?.cancel()
        resolveTask = nil
        isBuffering = false
        flushActiveProgress()
        player.pause()
        persistQueue(time: currentTrack?.isLive == true ? 0 : currentTime)
        updateNowPlayingInfo()
    }

    public func next(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        if userInitiated {
            prepareUserPlayback(resetFailures: false)
        } else if !canStartPlaybackNow {
            // 系统中断或用户已取消播放意图时，自动切歌不得抢播
            isBuffering = false
            player.pause()
            updateNowPlayingInfo()
            return
        }
        if !userInitiated && playMode == .single {
            seek(to: 0)
            resume()
            return
        }
        if playMode == .shuffle && queue.count > 1 {
            var nextIdx = Int.random(in: 0..<queue.count)
            if nextIdx == currentIndex { nextIdx = (nextIdx + 1) % queue.count }
            currentIndex = nextIdx
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if playMode == .list || userInitiated {
            currentIndex = 0
        } else {
            pause()
            return
        }
        persistQueue()
        playCurrent(retryStage: 0, resumeAt: 0)
    }

    public func previous() {
        guard !queue.isEmpty else { return }
        prepareUserPlayback(resetFailures: false)
        if currentTime > 5 && !(currentTrack?.isLive ?? false) {
            seek(to: 0)
            return
        }
        if playMode == .shuffle && queue.count > 1 {
            var prevIdx = Int.random(in: 0..<queue.count)
            if prevIdx == currentIndex { prevIdx = (prevIdx + queue.count - 1) % queue.count }
            currentIndex = prevIdx
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
        }
        persistQueue()
        playCurrent(retryStage: 0, resumeAt: 0)
    }

    public func seek(to seconds: TimeInterval) {
        guard !(currentTrack?.isLive ?? false) else { return }
        let seq = playSessionID
        seekID += 1
        let request = seekID
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.playSessionID == seq, self.seekID == request else { return }
                let position = finished ? target.seconds : self.player.currentTime().seconds
                if position.isFinite { self.currentTime = max(0, position) }
                if self.pendingResumeTime > 0 {
                    self.finishStart()
                } else {
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    public func cyclePlayMode() -> PlayMode {
        playMode = playMode.next()
        return playMode
    }

    public func cyclePlaybackRate() -> Float {
        guard !(currentTrack?.isLive ?? false) else { return 1.0 }
        let steps: [Float] = [1.0, 1.25, 1.5, 2.0]
        if let idx = steps.firstIndex(where: { abs($0 - playbackRate) < 0.05 }) {
            playbackRate = steps[(idx + 1) % steps.count]
        } else {
            playbackRate = 1.0
        }
        return playbackRate
    }

    public func cycleSleepTimer() -> Int {
        let steps = [0, 15, 30, 60]
        let nextIdx = ((steps.firstIndex(of: sleepTimerMinutes) ?? 0) + 1) % steps.count
        setSleepTimer(minutes: steps[nextIdx])
        return sleepTimerMinutes
    }

    public func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerMinutes = max(0, minutes)
        if sleepTimerMinutes > 0 {
            sleepTimerEndDate = Date().addingTimeInterval(TimeInterval(sleepTimerMinutes * 60))
            sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(sleepTimerMinutes * 60), repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.pause()
                    self?.sleepTimerMinutes = 0
                    self?.sleepTimerEndDate = nil
                    self?.emitToast(tr("睡眠定时已到达，已自动暂停", "Sleep timer ended — paused"))
                }
            }
        } else {
            sleepTimerEndDate = nil
        }
    }

    public func setLyrics(_ lines: [LrcLine]) {
        self.lyrics = lines
    }

    public func updateCurrentTrackPic(_ pic: String, sessionID: Int) {
        let trimmed = pic
        guard !trimmed.isEmpty, playSessionID == sessionID,
              currentIndex >= 0 && currentIndex < queue.count,
              queue[currentIndex].pic != trimmed else { return }
        queue[currentIndex].pic = trimmed
        let updated = queue[currentIndex]
        activeMediaTrack = updated
        persistQueue(time: updated.isLive ? 0 : currentTime)
        loadNowPlayingArtwork(for: updated, sessionID: sessionID)
        if currentArtwork != nil { updateNowPlayingInfo() }
    }

    public func activeLyricIndex(at time: TimeInterval) -> Int? {
        guard !lyrics.isEmpty else { return nil }
        let target = time + 0.25
        var lo = 0, hi = lyrics.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if lyrics[mid].time <= target { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : nil
    }

    // MARK: - Internal Playback

    private func cancelStallTask() {
        stallTask?.cancel()
        stallTask = nil
    }

    private func clearItemObservers() {
        for obs in [itemEndObserver, itemFailedObserver, itemStalledObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(obs)
        }
        itemEndObserver = nil
        itemFailedObserver = nil
        itemStalledObserver = nil
    }

    private func loadedBufferEnd() -> TimeInterval {
        guard let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue else { return 0 }
        let end = CMTimeAdd(range.start, range.duration).seconds
        return end.isFinite ? end : 0
    }

    private func scheduleStallRecovery(timeoutSeconds: UInt64? = nil, message: String? = nil, extended: Bool = false) {
        guard stallTask == nil, canStartPlaybackNow, player.timeControlStatus != .playing else { return }
        let seq = playSessionID
        let startBuffered = loadedBufferEnd()
        let isSlowStream = currentTrack?.kind == "podcast" || currentTrack?.kind == "radio"
        let waitSecs: UInt64 = timeoutSeconds ?? (isSlowStream ? 30 : 9)
        let timeoutMsg = message ?? tr("缓冲超时", "Buffering timed out")
        stallTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: waitSecs * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.playSessionID == seq, self.canStartPlaybackNow, self.player.timeControlStatus != .playing else { return }
                self.stallTask = nil
                if !extended, self.resolveTask == nil, self.loadedBufferEnd() > startBuffered + 0.5 {
                    self.scheduleStallRecovery(timeoutSeconds: 8, message: timeoutMsg, extended: true)
                    return
                }
                self.resolveTask?.cancel()
                self.resolveTask = nil
                self.handlePlaybackFailure(timeoutMsg, sessionID: seq)
            }
        }
    }

    private func installTimeControlObserver() {
        timeControlCancellable = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, status == self.player.timeControlStatus else { return }
                switch status {
                case .playing:
                    guard self.canStartPlaybackNow else { self.player.pause(); return }
                    self.consecutiveFailures = 0
                    self.cancelStallTask()
                    self.isPlaying = true
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isPlaying = false
                    self.isBuffering = self.canStartPlaybackNow
                    if self.isBuffering { self.scheduleStallRecovery() }
                    else { self.player.pause() }
                case .paused:
                    if !self.canStartPlaybackNow || (self.resolveTask == nil && self.pendingResumeTime <= 0) {
                        self.cancelStallTask()
                        self.isBuffering = false
                    }
                    self.isPlaying = false
                @unknown default:
                    break
                }
                self.updateNowPlayingInfo()
            }
    }

    private func playCurrent(retryStage: Int = 0, resumeAt: TimeInterval) {
        flushActiveProgress()
        offlineDebounceTask?.cancel(); offlineDebounceTask = nil
        cancelStallTask()
        resolveTask?.cancel()
        resolveTask = nil
        itemCancellables.removeAll()
        playSessionID += 1
        let seq = playSessionID
        guard let track = currentTrack else { return }
        lastPlayRequestKey = track.key
        lastPlayRequestAt = CFAbsoluteTimeGetCurrent()
        activeMediaTrack = track
        self.retryStage = retryStage
        pendingResumeTime = (!track.isLive && resumeAt > 2) ? resumeAt : 0
        currentTime = resumeAt
        duration = 0
        lyrics = []
        lastProgressSaveAt = .distantPast
        clearItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        loadedItemTrackKey = ""
        currentPlaybackURL = ""
        loadedNetworkSig = 0
        guard canStartPlaybackNow else {
            // 系统中断期间或用户已暂停时仅更新目标曲目，不触发网络取链或抢播
            isBuffering = false
            updateNowPlayingInfo()
            return
        }
        if !isNetworkSatisfied && isNetworkTrack(track) {
            pauseForOffline(tr("当前无网络连接，恢复后将自动续播", "No network connection, will resume when online"))
            return
        }
        waitingForNetworkRecovery = false
        isBuffering = true
        scheduleStallRecovery(timeoutSeconds: 10, message: tr("获取播放地址超时", "Timed out resolving playback URL"))
        let wantFresh = retryStage >= 1
        let useProxy = retryStage >= 2 || self.forceProxy || self.store.forceProxy
        let quality: AudioQuality = retryStage >= 3 ? .standard : ((retryStage >= 2 && self.audioQuality == .lossless) ? .high : self.audioQuality)
        let nextTrack = retryStage == 0 ? peekNextOnlineTrack() : nil
        resolveTask = Task { [weak self] in
            let resolvedURL: String
            do {
                resolvedURL = try await Self.resolvePlaybackURL(for: track, quality: quality, fresh: wantFresh, proxy: useProxy, next: nextTrack)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.playSessionID == seq else { return }
                    self.resolveTask = nil
                    self.cancelStallTask()
                    self.isBuffering = false
                    self.handlePlaybackFailure(error.localizedDescription, sessionID: seq)
                }
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.playSessionID == seq else { return }
                self.resolveTask = nil
                self.cancelStallTask()
                guard self.canStartPlaybackNow else {
                    self.isBuffering = false
                    self.player.pause()
                    self.updateNowPlayingInfo()
                    return
                }
                let url = resolvedURL.hasPrefix("/") ? URL(fileURLWithPath: resolvedURL) : URL(string: resolvedURL)
                guard let url else {
                    self.isBuffering = false
                    self.handlePlaybackFailure(tr("无效播放地址", "Invalid playback URL"), sessionID: seq)
                    return
                }
                self.startPlayback(url: url, track: track, sessionID: seq)
            }
        }
    }

    private func peekNextOnlineTrack() -> TrackItem? {
        guard queue.count > 1, currentIndex >= 0, playMode != .single, playMode != .shuffle else { return nil }
        let idx = currentIndex + 1 < queue.count ? currentIndex + 1 : (playMode == .list ? 0 : -1)
        guard idx >= 0 && idx < queue.count else { return nil }
        let t = queue[idx]
        return (t.kind == "online" && !t.source.isEmpty && !t.rid.isEmpty) ? t : nil
    }

    nonisolated private static func resolvePlaybackURL(for track: TrackItem, quality: AudioQuality, fresh: Bool = false, proxy: Bool = false, next: TrackItem? = nil) async throws -> String {
        if let local = URL(string: track.directUrl), local.isFileURL, FileManager.default.fileExists(atPath: local.path) {
            return local.absoluteString
        }
        var args: [String: Any] = [
            "kind": track.kind,
            "source": track.source,
            "rid": track.rid,
            "quality": quality.rawValue,
            "title": track.title,
            "artist": track.artist,
            "url": track.url,
            "directUrl": track.directUrl,
            "proxyHeaders": true
        ]
        if fresh { args["fresh"] = true }
        if proxy { args["proxy"] = true }
        if let next {
            args["next"] = ["kind": next.kind, "source": next.source, "rid": next.rid, "quality": quality.rawValue, "title": next.title, "artist": next.artist]
        }
        if !track.localFile.isEmpty { args["file"] = track.localFile }
        let obj = try await EmbeddedCoreManager.shared.invokeAsync("url", args)
        guard let raw = obj["url"] as? String, !raw.isEmpty else {
            throw MuzikoAPIError.core(tr("未获取到播放地址", "No playable URL returned"))
        }
        return raw
    }

    private func finishStart() {
        pendingResumeTime = 0
        guard canStartPlaybackNow else {
            isBuffering = false
            player.pause()
            updateNowPlayingInfo()
            return
        }
        guard ensureAudioSessionActive() else { return }
        player.rate = effectivePlaybackRate
        if player.timeControlStatus != .playing { scheduleStallRecovery() }
        updateNowPlayingInfo()
        if startedSessionID != playSessionID {
            startedSessionID = playSessionID
            if let track = activeMediaTrack { onTrackStarted?(track, playSessionID) }
        }
    }

    private func startPlayback(url: URL, track: TrackItem, sessionID seq: Int) {
        guard playSessionID == seq, canStartPlaybackNow else {
            isBuffering = false
            player.pause()
            updateNowPlayingInfo()
            return
        }
        guard ensureAudioSessionActive() else { return }
        isProxied = url.absoluteString.contains("/net/")
        currentPlaybackURL = url.absoluteString
        loadedNetworkSig = networkSig

        let assetOpts: [String: Any]? = (!url.isFileURL && !isProxied && (track.kind == "radio" || track.kind == "podcast"))
            ? [AVURLAssetHTTPUserAgentKey: Self.browserUA] : nil
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOpts))
        if !url.isFileURL { item.preferredForwardBufferDuration = track.isLive ? 8.0 : 12.0 }

        itemCancellables.removeAll()
        let initialSeekID = seekID
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.playSessionID == seq else { return }
                switch status {
                case .readyToPlay:
                    let durSec = item.duration.seconds
                    self.duration = (durSec.isFinite && durSec > 0) ? durSec : 0
                    let resumeAt = self.pendingResumeTime
                    if resumeAt > 0 && self.seekID != initialSeekID { return }
                    if resumeAt > 0 && (self.duration <= 0 || resumeAt < self.duration - 2) {
                        self.seek(to: resumeAt)
                    } else {
                        self.finishStart()
                    }
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                    self.handlePlaybackFailure(item.error?.localizedDescription ?? tr("音频加载失败", "Audio load failed"), sessionID: seq)
                default:
                    break
                }
            }
            .store(in: &itemCancellables)

        item.publisher(for: \.isPlaybackBufferEmpty).dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] empty in
                guard let self, self.playSessionID == seq, empty, self.canStartPlaybackNow, self.player.timeControlStatus != .playing else { return }
                self.scheduleStallRecovery()
            }
            .store(in: &itemCancellables)

        item.publisher(for: \.isPlaybackLikelyToKeepUp).dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] likely in
                guard let self, self.playSessionID == seq, likely, self.pendingResumeTime <= 0, self.canStartPlaybackNow, self.player.timeControlStatus != .playing else { return }
                self.player.rate = self.effectivePlaybackRate
            }
            .store(in: &itemCancellables)

        clearItemObservers()
        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playSessionID == seq, self.canStartPlaybackNow else { return }
                self.cancelStallTask()
                if let track = self.currentTrack, track.isLive {
                    self.handlePlaybackFailure(tr("直播流中断", "Live stream interrupted"), sessionID: seq)
                    return
                }
                if self.duration > 0 {
                    self.currentTime = self.duration
                }
                self.flushActiveProgress()
                self.next(userInitiated: false)
            }
        }
        itemFailedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let msg = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                guard let self, self.playSessionID == seq else { return }
                self.cancelStallTask()
                self.isBuffering = false
                self.isPlaying = false
                self.handlePlaybackFailure(msg ?? tr("音频流中断", "Audio stream interrupted"), sessionID: seq)
            }
        }
        itemStalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playSessionID == seq else { return }
                self.scheduleStallRecovery()
            }
        }

        player.replaceCurrentItem(with: item)
        loadedItemTrackKey = track.key
        if canStartPlaybackNow {
            if pendingResumeTime <= 0 {
                player.rate = effectivePlaybackRate
            }
            scheduleStallRecovery()
        } else {
            player.pause()
            isBuffering = false
        }
        loadNowPlayingArtwork(for: track, sessionID: seq)
        updateNowPlayingInfo()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in self?.handleNetworkPathUpdate(path) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "me.muziko.net", qos: .utility))
    }

    private func handleNetworkPathUpdate(_ path: NWPath) {
        let satisfied = (path.status == .satisfied)
        let sig = (satisfied ? 1 : 0) | (path.usesInterfaceType(.wifi) ? 2 : 0) | (path.usesInterfaceType(.cellular) ? 4 : 0) | (path.usesInterfaceType(.wiredEthernet) ? 8 : 0) | (path.usesInterfaceType(.other) ? 16 : 0) | (path.isExpensive ? 32 : 0)
        let wasSatisfied = isNetworkSatisfied
        let prevSig = networkSig
        isNetworkSatisfied = satisfied
        networkSig = sig
        if satisfied { offlineDebounceTask?.cancel(); offlineDebounceTask = nil }
        guard let track = currentTrack, isNetworkTrack(track), canStartPlaybackNow else { return }
        if !satisfied {
            guard offlineDebounceTask == nil else { return }
            let seq = playSessionID
            offlineDebounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.offlineDebounceTask = nil
                    guard self.playSessionID == seq, !self.isNetworkSatisfied, self.canStartPlaybackNow, self.player.timeControlStatus != .playing else { return }
                    self.pauseForOffline(tr("网络连接已断开，恢复后将自动续播", "Network disconnected, will resume when back online"))
                }
            }
            return
        }
        let resumePos = track.isLive ? 0 : max(currentTime, pendingResumeTime)
        if waitingForNetworkRecovery {
            waitingForNetworkRecovery = false
            consecutiveFailures = 0
            emitToast(tr("网络已恢复，正在续播…", "Network restored, resuming playback…"))
            playCurrent(retryStage: 1, resumeAt: resumePos)
        } else if wasSatisfied && prevSig != 0 && prevSig != sig && resolveTask == nil {
            let now = CFAbsoluteTimeGetCurrent()
            if (player.timeControlStatus != .playing || player.currentItem?.isPlaybackBufferEmpty == true), now - lastNetRefreshAt > 1.5 {
                lastNetRefreshAt = now
                playCurrent(retryStage: 1, resumeAt: resumePos)
            }
        }
    }

    private func handlePlaybackFailure(_ reason: String, sessionID: Int) {
        guard playSessionID == sessionID, canStartPlaybackNow, let track = currentTrack else { return }
        if !isNetworkSatisfied && isNetworkTrack(track) {
            pauseForOffline(tr("网络连接已断开，恢复后将自动续播", "Network disconnected, will resume when back online"))
            return
        }
        if track.kind != "library" {
            let resume = track.isLive ? 0 : max(currentTime, pendingResumeTime)
            if retryStage == 0 && track.kind == "online" {
                emitToast(tr("直连失败，正在刷新播放地址…", "Direct stream failed, refreshing URL…"))
                playCurrent(retryStage: 1, resumeAt: resume)
                return
            }
            if retryStage < 2 && !forceProxy && !store.forceProxy {
                emitToast(track.kind == "online" && audioQuality == .lossless ? tr("直连失败，正在切换代理并临时降为高品…", "Direct failed, falling back to proxy (High)…") : tr("直连失败，正在切换代理回退…", "Direct stream failed, falling back to proxy…"))
                playCurrent(retryStage: 2, resumeAt: resume)
                return
            }
            if retryStage < 3 && track.kind == "online" && audioQuality != .standard {
                emitToast(tr("当前音质暂不可播，正在降为标准音质重试…", "Current quality unavailable, retrying in Standard…"))
                playCurrent(retryStage: 3, resumeAt: resume)
                return
            }
        }
        consecutiveFailures += 1
        if consecutiveFailures < 3, let target = failureTarget(for: track) {
            emitToast(tr("「\(track.title)」播放失败，已自动跳至下一首", "\"\(track.title)\" failed, skipping to next"))
            currentIndex = target
            persistQueue()
            playCurrent(retryStage: 0, resumeAt: 0)
        } else {
            pause()
            emitToast(tr("播放失败：\(reason)", "Playback failed: \(reason)"), isError: true)
            consecutiveFailures = 0
        }
    }

    private func failureTarget(for track: TrackItem) -> Int? {
        guard queue.count > 1, !track.isLive, playMode != .single else { return nil }
        if playMode == .shuffle {
            if track.kind == "podcast" {
                return queue.indices.filter { $0 != currentIndex && queue[$0].kind == "podcast" }.randomElement()
            }
            return (currentIndex + Int.random(in: 1..<queue.count)) % queue.count
        }
        let index = (currentIndex + 1) % queue.count
        if playMode == .order && index == 0 { return nil }
        return track.kind != "podcast" || queue[index].kind == "podcast" ? index : nil
    }

    private func installTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem, item.status == .readyToPlay else { return }
                let dur = item.duration.seconds
                if dur.isFinite && dur > 0 && abs(self.duration - dur) > 0.1 {
                    self.duration = dur
                }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 && self.pendingResumeTime <= 0 && abs(self.currentTime - sec) > 0.05 {
                    self.currentTime = sec
                }
                if let track = self.currentTrack, self.isPlaying, !track.isLive,
                   Date().timeIntervalSince(self.lastProgressSaveAt) >= 10 {
                    self.lastProgressSaveAt = Date()
                    self.onProgressTick?(track, self.currentTime, self.duration)
                    self.persistQueue(time: self.currentTime)
                }
            }
        }
    }

    private func persistConfig() {
        store.savePreferences(audioQuality: audioQuality, playMode: playMode, playbackRate: playbackRate)
    }

    private func persistQueue(time: TimeInterval = 0) {
        store.saveQueue(queue, index: currentIndex, time: time)
    }

    private func scheduleVolumeSave(_ value: Float) {
        volumeSaveTask?.cancel()
        volumeSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.store.volume = value
        }
    }

    /// 导入 muziko.json 后刷新偏好与队列；正在播放时不打断当前会话。
    public func reloadPersistedState() {
        playMode = store.playMode
        audioQuality = store.quality
        playbackRate = store.playbackRate
        volume = store.volume
        forceProxy = store.forceProxy
        let saved = store.queue
        guard !isPlaying, !isBuffering, !userWantsToPlay else { return }
        queue = saved.tracks
        currentIndex = saved.index
        currentTime = saved.time
        duration = 0
    }

    private func configureAudioSessionCategory() {
        #if os(iOS)
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        }
        #endif
    }

    private func activateAudioSessionIfNeeded() -> Bool {
        #if os(iOS)
        guard !audioSessionActive else { return true }
        audioSessionActive = true
        audioSessionQueue.async { [weak self] in
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setActive(true)
            } catch {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.audioSessionActive = false
                    if self.userWantsToPlay {
                        self.userWantsToPlay = false
                        self.isBuffering = false
                        self.player.pause()
                        self.updateNowPlayingInfo()
                    }
                }
            }
        }
        return true
        #else
        return true
        #endif
    }

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        configureAudioSessionCategory()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOpts = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpts)
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    // 记录中断前用户意图（含慢取链/缓冲/自动切歌中），但暂停输出且取消在途取链
                    self.audioSessionActive = false
                    self.isAudioSessionInterrupted = true
                    self.shouldResumeAfterInterruption = self.userWantsToPlay
                    self.resolveTask?.cancel()
                    self.resolveTask = nil
                    self.isBuffering = false
                    self.flushActiveProgress()
                    self.player.pause()
                    self.updateNowPlayingInfo()
                case .ended:
                    self.isAudioSessionInterrupted = false
                    let canResume = opts.contains(.shouldResume) && self.shouldResumeAfterInterruption && self.userWantsToPlay
                    self.shouldResumeAfterInterruption = false
                    if canResume {
                        self.resume()
                    } else {
                        self.userWantsToPlay = false
                        self.updateNowPlayingInfo()
                    }
                @unknown default:
                    break
                }
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
            if reason == .oldDeviceUnavailable {
                Task { @MainActor in
                    // 拔耳机/蓝牙断开直接终止用户播放意图，防止慢取链或缓冲回调随后外放抢播
                    self?.pause()
                }
            }
        }
        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.audioSessionActive = false
                self.configureAudioSessionCategory()
                if self.canStartPlaybackNow {
                    _ = self.activateAudioSessionIfNeeded()
                }
            }
        }
        #if os(iOS)
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            let obs = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.flushBeforeTerminate() }
            }
            backgroundSaveObservers.append(obs)
        }
        #endif
        #endif
    }

    /// 应用退出前同步落盘播放进度与队列（由 macOS AppDelegate 统一调度顺序）。
    public func flushBeforeTerminate() {
        flushActiveProgress()
        if currentTrack != nil {
            persistQueue(time: currentTrack?.isLive == true ? 0 : currentTime)
        }
        #if os(macOS)
        player.pause()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    nonisolated private func configureRemoteCommands() {
        let cmd = MPRemoteCommandCenter.shared()
        cmd.playCommand.isEnabled = true
        cmd.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.resume() }
            return .success
        }
        cmd.pauseCommand.isEnabled = true
        cmd.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.pause() }
            return .success
        }
        cmd.togglePlayPauseCommand.isEnabled = true
        cmd.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.togglePlayPause() }
            return .success
        }
        cmd.nextTrackCommand.isEnabled = true
        cmd.nextTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.next(userInitiated: true) }
            return .success
        }
        cmd.previousTrackCommand.isEnabled = true
        cmd.previousTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.previous() }
            return .success
        }
        #if os(iOS)
        cmd.skipForwardCommand.preferredIntervals = [15]
        cmd.skipForwardCommand.isEnabled = false
        cmd.skipForwardCommand.addTarget { [weak self] event in
            guard let self else { return .commandFailed }
            let delta = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in
                let target = self.duration > 0 ? min(self.duration, self.currentTime + delta) : (self.currentTime + delta)
                self.seek(to: target)
            }
            return .success
        }
        cmd.skipBackwardCommand.preferredIntervals = [15]
        cmd.skipBackwardCommand.isEnabled = false
        cmd.skipBackwardCommand.addTarget { [weak self] event in
            guard let self else { return .commandFailed }
            let delta = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in
                self.seek(to: max(0, self.currentTime - delta))
            }
            return .success
        }
        #endif
        cmd.changePlaybackPositionCommand.isEnabled = true
        cmd.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let ev = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = ev.positionTime
            Task { @MainActor in self.seek(to: pos) }
            return .success
        }
    }

    nonisolated private static func downsampleArtwork(_ data: Data, maxPixelSize: Int = 512) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    nonisolated private static func makeArtwork(_ cg: CGImage) -> MPMediaItemArtwork? {
        #if canImport(UIKit)
        let img = UIImage(cgImage: cg)
        return MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        #elseif canImport(AppKit)
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        return MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        #else
        return nil
        #endif
    }

    private func loadNowPlayingArtwork(for track: TrackItem, sessionID: Int) {
        artworkTask?.cancel()
        let pic = track.pic
        guard !pic.isEmpty else { currentArtwork = nil; return }
        if let cached = artworkCache.object(forKey: pic as NSString) { currentArtwork = cached; return }
        let isLocal = MuzikoClient.isLocalCoverURI(pic)
        let remoteURL = isLocal ? nil : URL(string: pic)
        guard isLocal || remoteURL != nil else { currentArtwork = nil; return }
        currentArtwork = nil
        artworkTask = Task.detached(priority: .utility) { [weak self] in
            let data: Data?
            if isLocal {
                data = await EmbeddedCoreManager.shared.readLibraryPicAsync(file: pic)
            } else if let url = remoteURL,
                      let (d, resp) = try? await Self.artworkSession.data(from: url),
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                data = d
            } else {
                data = nil
            }
            guard let data, !Task.isCancelled, let cg = Self.downsampleArtwork(data) else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, let art = Self.makeArtwork(cg) else { return }
                self.artworkCache.setObject(art, forKey: pic as NSString)
                if self.playSessionID == sessionID {
                    self.currentArtwork = art
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            #if os(macOS)
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist.isEmpty ? track.sourceLabel : track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(effectivePlaybackRate) : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: track.isLive
        ]
        if duration > 0 && !track.isLive {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let currentArtwork {
            info[MPMediaItemPropertyArtwork] = currentArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(iOS)
        let cmd = MPRemoteCommandCenter.shared()
        let isPodcast = (track.kind == "podcast")
        if cmd.skipForwardCommand.isEnabled != isPodcast {
            cmd.skipForwardCommand.isEnabled = isPodcast
            cmd.skipBackwardCommand.isEnabled = isPodcast
            cmd.nextTrackCommand.isEnabled = !isPodcast
            cmd.previousTrackCommand.isEnabled = !isPodcast
        }
        #elseif os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }
}

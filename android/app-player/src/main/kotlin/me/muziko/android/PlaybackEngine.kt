package me.muziko.android

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import kotlin.random.Random

/**
 * 纯 Kotlin 原生音频播放引擎：
 * - 单例队列所有权（由 PlayerService 持有，旋转/分屏不重建队列）
 * - playSeq 播放会话隔离 + userPaused/hasAudioFocus 守卫（防止焦点拒绝或缓冲期暂停后晚到链路自动开播）
 * - 音频焦点授权校验、4 种播放模式、1.0x~2.0x 倍速、睡眠定时、单次代理回退、500 首居中队列持久化
 */
class PlaybackEngine(context: Context) {
    interface Listener {
        fun onStateChanged()
        fun onTrackStarted(track: TrackItem, sessionSeq: Int) {}
        fun onProgressTick(track: TrackItem, posSec: Double, durSec: Double) {}
        fun onToast(message: String) {}
    }

    private val appCtx = context.applicationContext
    private val store = UserStore.get(appCtx)
    private val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val connManager = appCtx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    @Volatile private var waitingNetworkResume = false
    private val netCallback: ConnectivityManager.NetworkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            mainHandler.post {
                if (waitingNetworkResume && !userPaused && currentTrack != null) {
                    waitingNetworkResume = false
                    playCurrent(stage = 0, resumeAtMs = currentPositionMs)
                }
            }
        }
    }
    private fun isNetworkOnline(): Boolean {
        val cm = connManager ?: return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
            return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
        @Suppress("DEPRECATION") return cm.activeNetworkInfo?.isConnected == true
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val urlExecutor = java.util.concurrent.Executors.newFixedThreadPool(3)
    private val releaseExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val queueSaveExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val listeners = LinkedHashSet<Listener>()

    private var player: MediaPlayer? = null
    private var focusRequest: AudioFocusRequest? = null

    val queue: MutableList<TrackItem> = mutableListOf()
    var currentIndex: Int = -1
        private set
    var isPlaying: Boolean = false
        private set
    @Volatile var isProxied: Boolean = false
        private set
    @Volatile var currentPlaybackUrl: String = ""
        private set
    var isBuffering: Boolean = false
        private set
    var currentPositionMs: Int = 0
        private set
    var durationMs: Int = 0
        private set
    var playSeq: Int = 0
        private set
    var queueVersion: Int = 0
        private set
    var playMode: PlayMode = store.getPlayMode()
        set(value) {
            field = value
            store.setPlayMode(value)
            notifyState()
        }
    var audioQuality: AudioQuality = store.getQuality()
        set(value) {
            field = value
            store.setQuality(value)
            notifyState()
        }
    var forceProxy: Boolean = store.getForceProxy()
        set(value) {
            field = value
            store.setForceProxy(value)
            notifyState()
        }
    var playbackSpeed: Float = SPEED_STEPS[store.getSpeedIndex()]
        set(value) {
            field = value.coerceIn(SPEED_STEPS.first(), SPEED_STEPS.last())
            val idx = SPEED_STEPS.indices.minByOrNull { kotlin.math.abs(SPEED_STEPS[it] - field) } ?: 0
            store.setSpeedIndex(idx)
            applySpeedToPlayer()
            notifyState()
        }
    var sleepTimerMinutes: Int = 0
        private set
    var sleepTimerEndMs: Long = 0L
        private set
    var lyrics: List<LrcLine> = emptyList()
        private set

    /** 在线曲目取直链与请求头：由服务层解析，支持 fresh / proxy 两级回退。 */
    var resolveUrlProvider: ((TrackItem, AudioQuality, Boolean, Boolean, TrackItem?) -> ResolvedPlayback)? = null
    var resumePositionProvider: ((TrackItem) -> Int)? = null

    private var activeTrack: TrackItem? = null
    private var retryStage: Int = 0
    private var consecutiveFailures: Int = 0
    private var lastProgressFlushMs: Long = 0L
    private var isPrepared: Boolean = false
    private var userPaused: Boolean = false
    private var hasAudioFocus: Boolean = false
    private var pendingPlayOnFocusGain: Boolean = false
    private var pausedByTransientFocusLoss: Boolean = false
    private var stallSeq: Int = 0

    private val stallRunnable = Runnable {
        if (stallSeq == playSeq && isBuffering && !userPaused) {
            handleFailure(stallSeq, tr("缓冲超时", "Buffering timed out"))
        }
    }
    private fun armStallWatchdog(seq: Int, track: TrackItem? = currentTrack) {
        mainHandler.removeCallbacks(stallRunnable)
        stallSeq = seq
        val timeoutMs = if (track?.kind == "podcast" || track?.kind == "radio") 30_000L else 12_000L
        mainHandler.postDelayed(stallRunnable, timeoutMs)
    }
    private fun clearStallWatchdog() {
        mainHandler.removeCallbacks(stallRunnable)
    }

    private val sleepRunnable = Runnable {
        pause()
        sleepTimerMinutes = 0
        sleepTimerEndMs = 0L
        notifyToast(tr("睡眠定时已到达，已自动暂停", "Sleep timer ended, playback paused"))
        notifyState()
    }

    private val tickRunnable = object : Runnable {
        override fun run() {
            val mp = player
            val t = activeTrack
            if (mp == null || !isPlaying || t?.isLive == true) return
            try {
                currentPositionMs = mp.currentPosition.coerceAtLeast(0)
                val d = mp.duration
                if (d > 0) durationMs = d
                val now = System.currentTimeMillis()
                if (t != null && now - lastProgressFlushMs >= 10_000L) {
                    lastProgressFlushMs = now
                    notifyProgress(t, currentPositionMs / 1000.0, durationMs / 1000.0)
                }
                notifyState()
            } catch (_: Throwable) {
            }
            // 1s 刷新足够驱动进度与 MediaSession 外推，同时让界面有机会进入 idle（自动化与省电）。
            if (isPlaying) mainHandler.postDelayed(this, 1000L)
        }
    }

    private fun startProgressTicker() {
        mainHandler.removeCallbacks(tickRunnable)
        if (activeTrack?.isLive != true) mainHandler.postDelayed(tickRunnable, 500L)
    }

    private fun stopProgressTicker() {
        mainHandler.removeCallbacks(tickRunnable)
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                hasAudioFocus = false
                pausedByTransientFocusLoss = false
                pendingPlayOnFocusGain = false
                pauseInternal(abandonFocus = true, fromUser = false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                hasAudioFocus = false
                val wasActive = isPlaying || isBuffering
                pausedByTransientFocusLoss = wasActive && !userPaused
                if (wasActive) pauseInternal(abandonFocus = false, fromUser = false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> player?.setVolume(0.25f, 0.25f)
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
                player?.setVolume(1.0f, 1.0f)
                if ((pausedByTransientFocusLoss || pendingPlayOnFocusGain) && !userPaused && !isPlaying) {
                    pausedByTransientFocusLoss = false
                    pendingPlayOnFocusGain = false
                    resume()
                }
            }
        }
    }

    init {
        restoreQueue()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            runCatching { connManager?.registerDefaultNetworkCallback(netCallback) }
        } else {
            runCatching {
                val req = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
                connManager?.registerNetworkCallback(req, netCallback)
            }
        }
    }

    val currentTrack: TrackItem?
        get() = queue.getOrNull(currentIndex)

    fun addListener(l: Listener) {
        listeners.add(l)
    }

    fun removeListener(l: Listener) {
        listeners.remove(l)
    }

    /**
     * 进程重启/恢复队列后同步回填当前曲目的历史续播断点，确保冷启动后直接显示准确进度。
     */
    fun restoreCurrentTrackPosition() {
        val track = currentTrack ?: return
        if (track.isLive || isPlaying || isBuffering) return
        val savedMs = resumePositionProvider?.invoke(track) ?: 0
        if (savedMs > 0) {
            currentPositionMs = savedMs
            activeTrack = track
            notifyState()
        }
    }

    /**
     * 供 PlayerService 在 onTaskRemoved / onDestroy 时同步获取当前待持久化断点。
     */
    fun snapshotActiveProgress(): Triple<TrackItem, Double, Double>? {
        val t = activeTrack ?: currentTrack ?: return null
        if (t.isLive) return null
        val posMs = try {
            if (player != null && isPrepared) player!!.currentPosition.coerceAtLeast(currentPositionMs) else currentPositionMs
        } catch (_: Throwable) {
            currentPositionMs
        }
        val durMs = try {
            if (player != null && isPrepared) player!!.duration.coerceAtLeast(durationMs) else durationMs
        } catch (_: Throwable) {
            durationMs
        }
        if (posMs < 3_000) return null
        return Triple(t, posMs / 1000.0, durMs.coerceAtLeast(0) / 1000.0)
    }

    fun setLyrics(lines: List<LrcLine>, seq: Int) {
        if (seq == playSeq) {
            lyrics = lines
            notifyState()
        }
    }

    fun updateCurrentTrackPic(pic: String, seq: Int): Boolean {
        val trimmed = pic
        if (trimmed.isEmpty() || seq != playSeq || currentIndex !in queue.indices) return false
        val cur = queue[currentIndex]
        if (cur.pic == trimmed) return false
        val updated = cur.copy(pic = trimmed)
        queue[currentIndex] = updated
        if (activeTrack?.key == updated.key) activeTrack = updated
        saveQueue(currentPositionMs / 1000.0)
        notifyState()
        return true
    }

    fun activeLyricIndex(): Int {
        if (lyrics.isEmpty()) return -1
        var idx = -1
        val pos = currentPositionMs.toLong() + 250L
        for (i in lyrics.indices) {
            if (lyrics[i].timeMs <= pos) idx = i else break
        }
        return idx
    }

    fun playList(tracks: List<TrackItem>, startIndex: Int) {
        if (tracks.isEmpty()) return
        queue.clear()
        queue.addAll(tracks)
        currentIndex = startIndex.coerceIn(0, queue.lastIndex)
        saveQueue()
        consecutiveFailures = 0
        playCurrent(stage = 0, resumeAtMs = 0)
    }

    fun playIndex(index: Int) {
        if (index !in queue.indices) return
        currentIndex = index
        saveQueue()
        consecutiveFailures = 0
        playCurrent(stage = 0, resumeAtMs = 0)
    }

    fun playInsertNext(track: TrackItem) {
        if (queue.isEmpty()) {
            playList(listOf(track), 0)
            return
        }
        val existing = queue.indexOfFirst { it.key == track.key }
        if (existing == currentIndex) {
            if (!isPlaying && !isBuffering) resume()
            return
        }
        if (existing >= 0) {
            queue.removeAt(existing)
            if (existing < currentIndex) currentIndex--
        }
        val insertIdx = (currentIndex + 1).coerceIn(0, queue.size)
        queue.add(insertIdx, track)
        currentIndex = insertIdx
        saveQueue()
        consecutiveFailures = 0
        playCurrent(stage = 0, resumeAtMs = 0)
    }

    fun enqueueNext(track: TrackItem): Int {
        if (queue.isEmpty()) {
            queue.add(track)
            currentIndex = 0
            saveQueue()
            notifyState()
            return 1
        }
        val idx = queue.indexOfFirst { it.key == track.key }
        if (idx == currentIndex) return 0
        if (idx >= 0) {
            queue.removeAt(idx)
            if (idx < currentIndex) currentIndex--
        }
        val insertIdx = (currentIndex + 1).coerceIn(0, queue.size)
        queue.add(insertIdx, track)
        saveQueue()
        notifyState()
        return 2
    }

    fun removeFromQueue(index: Int) {
        if (index !in queue.indices) return
        val removingCurrent = index == currentIndex
        queue.removeAt(index)
        if (queue.isEmpty()) {
            clearQueue()
            return
        }
        if (index < currentIndex) {
            currentIndex--
        } else if (removingCurrent) {
            currentIndex = index.coerceAtMost(queue.lastIndex)
            playCurrent(stage = 0, resumeAtMs = 0)
        }
        saveQueue()
        notifyState()
    }

    fun clearQueue() {
        waitingNetworkResume = false
        flushActiveProgress()
        playSeq++
        userPaused = true
        pendingPlayOnFocusGain = false
        pausedByTransientFocusLoss = false
        releasePlayer()
        abandonAudioFocus()
        activeTrack = null
        queue.clear()
        currentIndex = -1
        isPlaying = false
        isProxied = false
        currentPlaybackUrl = ""
        isBuffering = false
        clearStallWatchdog()
        stopProgressTicker()
        currentPositionMs = 0
        durationMs = 0
        lyrics = emptyList()
        saveQueue()
        notifyState()
    }

    /**
     * 一键打乱当前队列：保持正在播放曲目位于队首（索引 0），将其余曲目随机重排。
     */
    fun shuffleQueue(): Boolean {
        if (queue.size <= 1) return false
        val current = currentTrack
        if (current != null && currentIndex in queue.indices) {
            val rest = queue.filterIndexed { idx, _ -> idx != currentIndex }.shuffled()
            queue.clear()
            queue.add(current)
            queue.addAll(rest)
            currentIndex = 0
        } else {
            queue.shuffle()
            currentIndex = 0
        }
        saveQueue()
        notifyState()
        return true
    }

    fun reorderQueue(ordered: List<TrackItem>): Boolean {
        if (queue.size <= 1 || ordered.size != queue.size) return false
        val current = currentTrack
        queue.clear()
        queue.addAll(ordered)
        currentIndex = if (current != null) {
            queue.indexOfFirst { it === current }.takeIf { it >= 0 } ?: queue.indexOfFirst { it.key == current.key }.coerceAtLeast(0)
        } else 0
        saveQueue(currentPositionMs / 1000.0)
        notifyState()
        return true
    }

    fun moveQueueItem(fromIndex: Int, toIndex: Int): Boolean {
        if (fromIndex !in queue.indices || toIndex !in queue.indices || fromIndex == toIndex) return false
        val item = queue.removeAt(fromIndex)
        queue.add(toIndex, item)
        currentIndex = when {
            currentIndex == fromIndex -> toIndex
            fromIndex < currentIndex && toIndex >= currentIndex -> currentIndex - 1
            fromIndex > currentIndex && toIndex <= currentIndex -> currentIndex + 1
            else -> currentIndex
        }
        saveQueue()
        notifyState()
        return true
    }

    fun togglePlayPause() {
        if (isPlaying || isBuffering) pause() else resume()
    }

    fun resume() {
        userPaused = false
        val mp = player
        if (mp == null || !isPrepared) {
            if (currentTrack != null) playCurrent(stage = 0, resumeAtMs = currentPositionMs)
            return
        }
        val focusRes = requestAudioFocus()
        if (focusRes == AudioManager.AUDIOFOCUS_REQUEST_DELAYED) {
            pendingPlayOnFocusGain = true
            isPlaying = false
            isBuffering = false
            notifyState()
            return
        }
        if (focusRes != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            isPlaying = false
            isBuffering = false
            notifyToast(tr("系统拒绝音频焦点，暂无法播放", "Audio focus denied"))
            notifyState()
            return
        }
        pendingPlayOnFocusGain = false
        pausedByTransientFocusLoss = false
        try {
            mp.start()
            applySpeedToPlayer()
            isPlaying = true
            isBuffering = false
            startProgressTicker()
            notifyState()
        } catch (_: Throwable) {
            playCurrent(stage = 0, resumeAtMs = currentPositionMs)
        }
    }

    fun pause() {
        pauseInternal(abandonFocus = true, fromUser = true)
    }

    private fun pauseInternal(abandonFocus: Boolean, fromUser: Boolean) {
        if (fromUser) waitingNetworkResume = false
        flushActiveProgress()
        if (fromUser) {
            userPaused = true
            pausedByTransientFocusLoss = false
            pendingPlayOnFocusGain = false
        }
        if (isBuffering && !isPrepared) {
            // 缓冲期暂停：递增 playSeq 并立即释放准备中的 MediaPlayer，防止晚到 onPrepared 自动开播
            playSeq++
            releasePlayer()
        } else {
            try {
                player?.takeIf { it.isPlaying }?.pause()
            } catch (_: Throwable) {
            }
        }
        if (abandonFocus) {
            abandonAudioFocus()
        }
        isPlaying = false
        isBuffering = false
        clearStallWatchdog()
        stopProgressTicker()
        notifyState()
    }

    fun seekTo(ms: Int) {
        val t = currentTrack ?: return
        if (t.isLive) return
        val target = ms.coerceAtLeast(0)
        currentPositionMs = target
        try {
            if (isPrepared) player?.seekTo(target)
        } catch (_: Throwable) {
        }
        flushActiveProgress()
        notifyState()
    }

    fun seekRelative(deltaMs: Int) {
        val t = currentTrack ?: return
        if (t.isLive) return
        val maxMs = if (durationMs > 0) durationMs else Int.MAX_VALUE
        seekTo((currentPositionMs + deltaMs).coerceIn(0, maxMs))
    }

    fun next(userInitiated: Boolean = true) {
        if (queue.isEmpty()) return
        if (!userInitiated && playMode == PlayMode.SINGLE) {
            seekTo(0)
            resume()
            return
        }
        currentIndex = when {
            playMode == PlayMode.SHUFFLE && queue.size > 1 -> {
                var n = Random.nextInt(queue.size)
                if (n == currentIndex) n = (n + 1) % queue.size
                n
            }
            currentIndex + 1 < queue.size -> currentIndex + 1
            playMode == PlayMode.LIST || userInitiated -> 0
            else -> {
                pause()
                return
            }
        }
        startSelectedTrack()
    }

    private fun startSelectedTrack() {
        saveQueue()
        playCurrent(stage = 0, resumeAtMs = 0)
    }

    fun previous() {
        if (queue.isEmpty()) return
        if (currentPositionMs > 5_000 && currentTrack?.isLive != true) {
            seekTo(0)
            return
        }
        currentIndex = if (playMode == PlayMode.SHUFFLE && queue.size > 1) {
            var p = Random.nextInt(queue.size)
            if (p == currentIndex) p = (p - 1 + queue.size) % queue.size
            p
        } else {
            (currentIndex - 1 + queue.size) % queue.size
        }
        saveQueue()
        playCurrent(stage = 0, resumeAtMs = 0)
    }

    fun cyclePlayMode(): PlayMode {
        playMode = playMode.next()
        return playMode
    }

    fun cycleSpeed(): Float {
        if (currentTrack?.isLive == true) return 1.0f
        val idx = SPEED_STEPS.indexOfFirst { kotlin.math.abs(it - playbackSpeed) < 0.05f }
        playbackSpeed = if (idx >= 0) SPEED_STEPS[(idx + 1) % SPEED_STEPS.size] else SPEED_STEPS.first()
        return playbackSpeed
    }

    fun cycleSleepTimer(): Int {
        val steps = listOf(0, 15, 30, 60)
        val idx = steps.indexOf(sleepTimerMinutes).let { if (it < 0) 0 else it }
        val next = steps[(idx + 1) % steps.size]
        mainHandler.removeCallbacks(sleepRunnable)
        sleepTimerMinutes = next
        if (next > 0) {
            sleepTimerEndMs = System.currentTimeMillis() + next * 60_000L
            mainHandler.postDelayed(sleepRunnable, next * 60_000L)
        } else {
            sleepTimerEndMs = 0L
        }
        notifyState()
        return next
    }

    fun release() {
        runCatching { connManager?.unregisterNetworkCallback(netCallback) }
        mainHandler.removeCallbacks(tickRunnable)
        mainHandler.removeCallbacks(sleepRunnable)
        clearStallWatchdog()
        flushActiveProgress()
        playSeq++
        userPaused = true
        releasePlayer()
        abandonAudioFocus()
        urlExecutor.shutdownNow()
        releaseExecutor.shutdown()
        queueSaveExecutor.shutdown()
    }

    // MARK: - Internal MediaPlayer Lifecycle

    private fun playCurrent(stage: Int, resumeAtMs: Int) {
        waitingNetworkResume = false
        flushActiveProgress()
        playSeq++
        val seq = playSeq
        val rawTrack = currentTrack ?: return
        val track = rawTrack
        val effectiveResumeMs = if (resumeAtMs > 0 || track.isLive) resumeAtMs else (resumePositionProvider?.invoke(track) ?: 0)
        activeTrack = track
        retryStage = stage
        userPaused = false
        pausedByTransientFocusLoss = false
        pendingPlayOnFocusGain = false
        isProxied = false
        currentPlaybackUrl = ""
        currentPositionMs = effectiveResumeMs
        durationMs = 0
        lyrics = emptyList()
        lastProgressFlushMs = System.currentTimeMillis()
        clearStallWatchdog()

        releasePlayer()

        // 严格校验系统音频焦点授权结果：拒绝焦点时不发起准备与自动开播
        val focusRes = requestAudioFocus()
        if (focusRes == AudioManager.AUDIOFOCUS_REQUEST_DELAYED) {
            pendingPlayOnFocusGain = true
            isBuffering = false
            isPlaying = false
            notifyState()
            return
        }
        if (focusRes != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            isBuffering = false
            isPlaying = false
            notifyToast(tr("系统拒绝音频焦点，暂无法播放", "Audio focus denied"))
            notifyState()
            return
        }

        isBuffering = true
        isPlaying = false
        notifyState()
        armStallWatchdog(seq)

        val resolver = resolveUrlProvider ?: run {
            clearStallWatchdog()
            handleFailure(seq, tr("未获取到播放地址", "Failed to resolve playback URL"))
            return
        }
        val fresh = stage >= 1
        val proxy = stage >= 2 || forceProxy
        val quality = when {
            stage >= 3 -> AudioQuality.STANDARD
            stage >= 2 && audioQuality == AudioQuality.LOSSLESS -> AudioQuality.HIGH
            else -> audioQuality
        }
        val nextTrack = if (stage == 0) peekNextOnlineTrack() else null
        urlExecutor.execute {
            val result = runCatching { resolver(track, quality, fresh, proxy, nextTrack) }
            val resolved = result.getOrNull()
            val errMsg = result.exceptionOrNull()?.message.orEmpty()
            val targetUrl = resolved?.url?.ifEmpty { null }
            val headers = resolved?.headers ?: emptyMap()
            mainHandler.post {
                if (seq != playSeq || userPaused || !hasAudioFocus) {
                    if (seq == playSeq) {
                        clearStallWatchdog()
                        isBuffering = false
                        isPlaying = false
                        notifyState()
                    }
                    return@post
                }
                clearStallWatchdog()
                if (targetUrl == null) {
                    handleFailure(seq, errMsg.ifEmpty { tr("未获取到播放地址", "Failed to resolve playback URL") })
                    return@post
                }
                startMediaPlayer(seq, track, targetUrl, headers, effectiveResumeMs)
            }
        }
    }

    private fun peekNextOnlineTrack(): TrackItem? {
        if (queue.size < 2 || currentIndex < 0 || playMode == PlayMode.SINGLE || playMode == PlayMode.SHUFFLE) return null
        val idx = if (currentIndex + 1 < queue.size) currentIndex + 1 else if (playMode == PlayMode.LIST) 0 else -1
        val t = queue.getOrNull(idx) ?: return null
        return if (t.kind == "online" && t.source.isNotEmpty() && t.rid.isNotEmpty()) t else null
    }

    private fun startMediaPlayer(seq: Int, track: TrackItem, targetUrl: String, headers: Map<String, String>, effectiveResumeMs: Int) {
        isProxied = targetUrl.contains("/net/")
        currentPlaybackUrl = targetUrl
        val mp = MediaPlayer().apply {
            setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build()
            )
            setOnPreparedListener { ready ->
                if (seq != playSeq) return@setOnPreparedListener
                if (userPaused || !hasAudioFocus) {
                    this@PlaybackEngine.isBuffering = false
                    this@PlaybackEngine.isPlaying = false
                    notifyState()
                    return@setOnPreparedListener
                }
                isPrepared = true
                durationMs = if (track.isLive) 0 else ready.duration.coerceAtLeast(0)
                if (effectiveResumeMs > 2_000 && !track.isLive && (durationMs <= 0 || effectiveResumeMs < durationMs - 2_000)) {
                    try { ready.seekTo(effectiveResumeMs) } catch (_: Throwable) {}
                }
                try {
                    ready.start()
                    consecutiveFailures = 0
                    applySpeedToPlayer()
                    clearStallWatchdog()
                    this@PlaybackEngine.isBuffering = false
                    this@PlaybackEngine.isPlaying = true
                    startProgressTicker()
                    notifyState()
                    listeners.toList().forEach { it.onTrackStarted(track, seq) }
                } catch (e: Throwable) {
                    handleFailure(seq, e.message ?: tr("启动播放失败", "Playback failed to start"))
                }
            }
            setOnInfoListener { _, what, _ ->
                if (seq != playSeq || userPaused) return@setOnInfoListener false
                when (what) {
                    MediaPlayer.MEDIA_INFO_BUFFERING_START -> {
                        this@PlaybackEngine.isBuffering = true
                        armStallWatchdog(seq)
                        notifyState()
                    }
                    MediaPlayer.MEDIA_INFO_BUFFERING_END -> {
                        this@PlaybackEngine.isBuffering = false
                        clearStallWatchdog()
                        notifyState()
                    }
                }
                false
            }
            setOnCompletionListener { mp ->
                if (seq != playSeq || userPaused) return@setOnCompletionListener
                clearStallWatchdog()
                stopProgressTicker()
                val t = activeTrack
                if (t != null && t.isLive) {
                    handleFailure(seq, tr("直播流中断", "Live stream interrupted"))
                    return@setOnCompletionListener
                }
                val pos = try { mp.currentPosition.coerceAtLeast(currentPositionMs) } catch (_: Throwable) { currentPositionMs }
                if (t != null && !t.isLive && durationMs > 20_000 && pos in 1..(durationMs - 10_000) && pos < durationMs * 95L / 100L) {
                    currentPositionMs = pos
                    handleFailure(seq, tr("音频流提前中断", "Stream ended prematurely"))
                    return@setOnCompletionListener
                }
                if (t != null && !t.isLive && durationMs > 0) {
                    notifyProgress(t, durationMs / 1000.0, durationMs / 1000.0)
                }
                next(userInitiated = false)
            }
            setOnErrorListener { _, what, extra ->
                if (seq != playSeq || userPaused) return@setOnErrorListener true
                clearStallWatchdog()
                handleFailure(seq, "MediaPlayer error ($what/$extra)")
                true
            }
        }
        player = mp
        try {
            // MediaPlayer 单参 setDataSource 固定用 okhttp UA，部分平台（如喜马拉雅 jt= 跳转）
            // 会按 UA 白名单返回 403；播客与电台补一个常见浏览器 UA 才能正常起播。
            val isHttp = targetUrl.startsWith("http://") || targetUrl.startsWith("https://")
            val hdrs = if (isHttp && !isProxied && headers.isEmpty() && (track.kind == "podcast" || track.kind == "radio")) {
                mapOf("User-Agent" to BROWSER_UA)
            } else headers
            if (hdrs.isEmpty() && isHttp) {
                mp.setDataSource(targetUrl)
            } else {
                mp.setDataSource(appCtx, Uri.parse(targetUrl), hdrs)
            }
            armStallWatchdog(seq, track)
            mp.prepareAsync()
        } catch (e: Throwable) {
            handleFailure(seq, e.message ?: tr("无法加载音频源", "Failed to load audio source"))
        }
    }

    private fun handleFailure(seq: Int, reason: String) {
        if (seq != playSeq || userPaused) return
        val track = currentTrack ?: return
        clearStallWatchdog()
        isBuffering = false
        isPlaying = false
        stopProgressTicker()
        if (track.kind != "library" && !isNetworkOnline()) {
            playSeq++
            releasePlayer()
            waitingNetworkResume = true
            notifyToast(tr("网络已断开，恢复后自动续播", "Network offline — will resume when back online"))
            notifyState()
            return
        }
        // 两级回退：在线曲目先刷新直链（stage 1），再走本地/远程代理（stage 2）；播客/电台直连失败直接走代理（stage 2）。
        if (track.kind != "library") {
            if (retryStage == 0 && track.kind == "online") {
                notifyToast(tr("播放失败，正在重新获取直链…", "Playback failed, refreshing URL…"))
                playCurrent(stage = 1, resumeAtMs = currentPositionMs)
                return
            }
            if (retryStage < 2 && !forceProxy) {
                notifyToast(if (track.kind == "online" && audioQuality == AudioQuality.LOSSLESS) tr("直连受限，正在切换代理并临时降为高品…", "Direct failed, retrying via proxy (High)…") else tr("直连受限，正在切换代理重试…", "Direct stream failed, retrying via proxy…"))
                playCurrent(stage = 2, resumeAtMs = currentPositionMs)
                return
            }
            if (retryStage < 3 && track.kind == "online" && audioQuality != AudioQuality.STANDARD) {
                notifyToast(tr("当前音质暂不可播，正在降为标准音质重试…", "Current quality unavailable, retrying in Standard…"))
                playCurrent(stage = 3, resumeAtMs = currentPositionMs)
                return
            }
        }
        consecutiveFailures++
        val target = when {
            consecutiveFailures >= 3 || queue.size < 2 || playMode == PlayMode.SINGLE || track.isLive -> null
            playMode == PlayMode.ORDER && currentIndex == queue.lastIndex -> null
            playMode == PlayMode.SHUFFLE && track.kind == "podcast" ->
                queue.indices.filter { it != currentIndex && queue[it].kind == "podcast" }.randomOrNull()
            playMode == PlayMode.SHUFFLE -> (currentIndex + Random.nextInt(1, queue.size)) % queue.size
            else -> ((currentIndex + 1) % queue.size).takeIf { track.kind != "podcast" || queue[it].kind == "podcast" }
        }
        if (target != null) {
            notifyToast(tr("「${track.title}」播放失败，已自动跳至下一首", "Failed to play \"${track.title}\", skipping to next"))
            currentIndex = target
            startSelectedTrack()
        } else {
            notifyToast(tr("「${track.title}」播放失败：$reason", "Failed to play \"${track.title}\": $reason"))
            consecutiveFailures = 0
            playSeq++
            releasePlayer()
            abandonAudioFocus()
            notifyState()
        }
    }

    private fun applySpeedToPlayer() {
        val mp = player ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && currentTrack?.isLive != true) {
            try {
                if (mp.isPlaying) {
                    mp.playbackParams = mp.playbackParams.setSpeed(playbackSpeed)
                }
            } catch (_: Throwable) {
            }
        }
    }

    private fun flushActiveProgress() {
        val t = activeTrack ?: return
        if (!t.isLive && currentPositionMs >= 3_000) {
            val sec = currentPositionMs / 1000.0
            notifyProgress(t, sec, durationMs / 1000.0)
            if (t.key == currentTrack?.key) saveQueue(sec, bumpVersion = false)
        }
    }

    private fun releasePlayer() {
        val prepared = isPrepared
        isPrepared = false
        val mp = player ?: return
        player = null
        // 网络准备中的 release 可能等待连接超时，已起播的实例则需立即停音。
        val release = Runnable { runCatching { mp.release() } }
        if (prepared) return release.run()
        try {
            releaseExecutor.execute(release)
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            release.run()
        }
    }

    private fun requestAudioFocus(): Int {
        val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAcceptsDelayedFocusGain(true)
                .setOnAudioFocusChangeListener(focusListener, mainHandler)
                .build()
            focusRequest = req
            audioManager.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        hasAudioFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return result
    }

    private fun abandonAudioFocus() {
        hasAudioFocus = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            focusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(focusListener)
        }
    }

    /**
     * 导入 muziko.json 后同步偏好与队列；不把导入前的播放进度写回存储。
     */
    fun reloadFromStore() {
        playSeq++
        userPaused = true
        releasePlayer()
        abandonAudioFocus()
        activeTrack = null
        isPlaying = false
        isProxied = false
        currentPlaybackUrl = ""
        isBuffering = false
        stopProgressTicker()
        currentPositionMs = 0
        durationMs = 0
        consecutiveFailures = 0
        lyrics = emptyList()
        playMode = store.getPlayMode()
        audioQuality = store.getQuality()
        forceProxy = store.getForceProxy()
        playbackSpeed = SPEED_STEPS[store.getSpeedIndex()]
        restoreQueue()
        notifyState()
    }

    private fun saveQueue(timeSec: Double = 0.0, bumpVersion: Boolean = true) {
        if (bumpVersion) queueVersion++
        val snapshot = queue.toList()
        val idx = currentIndex
        val pos = if (currentTrack?.isLive == true) 0.0 else timeSec.coerceAtLeast(0.0)
        runCatching { queueSaveExecutor.execute { store.saveQueue(snapshot, idx, pos) } }
    }

    private fun restoreQueue() {
        queueVersion++
        val snapshot = store.getQueue()
        queue.clear()
        queue.addAll(snapshot.tracks)
        currentIndex = if (snapshot.index in queue.indices) snapshot.index else if (queue.isEmpty()) -1 else 0
        if (snapshot.timeSec > 3.0 && currentTrack?.isLive != true) {
            currentPositionMs = (snapshot.timeSec * 1000.0).toInt()
        }
    }

    private fun notifyState() = mainHandler.post { listeners.toList().forEach { it.onStateChanged() } }
    private fun notifyToast(msg: String) = mainHandler.post { listeners.toList().forEach { it.onToast(msg) } }
    private fun notifyProgress(track: TrackItem, pos: Double, dur: Double) =
        mainHandler.post { listeners.toList().forEach { it.onProgressTick(track, pos, dur) } }

    companion object {
        /**
         * 供播客/电台直连 CDN 使用的 UA。部分平台（如喜马拉雅 jt= 跳转）按 UA 白名单放行，
         * 实测仅桌面 Chrome 与 AppleCoreMedia 通过，Android 与 Mac Safari 均被 403 拒绝。
         */
        private const val BROWSER_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

        private val SPEED_STEPS = listOf(1.0f, 1.25f, 1.5f, 2.0f)
    }
}

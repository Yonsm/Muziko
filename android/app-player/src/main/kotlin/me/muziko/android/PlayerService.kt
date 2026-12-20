package me.muziko.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * 纯 Kotlin 独立后台播放服务：持有唯一 PlaybackEngine，接入系统 MediaSession、锁屏/通知栏控播与耳机拔出自动暂停。
 */
class PlayerService : Service() {
    inner class LocalBinder : Binder() {
        val service: PlayerService get() = this@PlayerService
    }

    private val binder = LocalBinder()
    private val io = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val apiClient = MuzikoClient()
    lateinit var engine: PlaybackEngine
        private set
    lateinit var userStore: UserStore
        private set
    private lateinit var mediaSession: MediaSession
    private var wakeLock: PowerManager.WakeLock? = null
    private var wakeLockAcquiredAtMs: Long = 0L
    private var lastNotifSig: String = ""
    private var lastArtworkUrl: String = ""
    private var currentArtwork: android.graphics.Bitmap? = null
    private var destroyed: Boolean = false
    private var stopping: Boolean = false
    private var lastSessionSyncAtMs: Long = 0L
    private var lastSessionSyncPosMs: Int = 0

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY == intent?.action) {
                engine.pause()
            }
        }
    }

    private val engineListener = object : PlaybackEngine.Listener {
        override fun onStateChanged() {
            syncMediaSessionAndNotification()
        }

        override fun onTrackStarted(track: TrackItem, sessionSeq: Int) {
            io.execute { userStore.recordHistory(track) }
        }

        override fun onProgressTick(track: TrackItem, posSec: Double, durSec: Double) {
            if (track.kind == "podcast" || durSec >= 600.0) {
                io.execute { userStore.saveProgress(track.key, posSec, durSec) }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        userStore = UserStore.get(this)
        engine = PlaybackEngine(this)
        engine.resolveUrlProvider = { track, quality, fresh, proxy, next ->
            apiClient.resolvePlayUrl(track, quality, fresh, proxy, next)
        }
        engine.resumePositionProvider = { track ->
            val sec = userStore.getProgressSec(track.key)
            if (sec > 3.0) (sec * 1000.0).toInt() else 0
        }
        engine.addListener(engineListener)
        engine.restoreCurrentTrackPosition()

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Muziko::PlayerWakeLock").apply {
            setReferenceCounted(false)
        }

        mediaSession = MediaSession(this, "MuzikoMediaSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = engine.resume()
                override fun onPause() = engine.pause()
                override fun onSkipToNext() = engine.next(userInitiated = true)
                override fun onSkipToPrevious() = engine.previous()
                override fun onFastForward() {
                    val step = if (engine.currentTrack?.kind == "podcast") 15_000 else 5_000
                    engine.seekRelative(step)
                }
                override fun onRewind() {
                    val step = if (engine.currentTrack?.kind == "podcast") -15_000 else -5_000
                    engine.seekRelative(step)
                }
                override fun onSeekTo(pos: Long) = engine.seekTo(pos.toInt())
                override fun onStop() = engine.pause()
            })
            isActive = true
        }

        val noisyFilter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(noisyReceiver, noisyFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(noisyReceiver, noisyFilter)
        }
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // 通知栏按钮经 PendingIntent.getForegroundService 拉起，须在 5s 内先保底调用 startForeground 防止系统崩溃。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && intent?.action != null) {
            val t = engine.currentTrack
            val notif = if (t != null) buildNotification(t) else buildPlaceholderNotification()
            promoteForeground(notif)
        }
        when (intent?.action) {
            ACTION_TOGGLE -> engine.togglePlayPause()
            ACTION_PREV -> engine.previous()
            ACTION_NEXT -> engine.next(userInitiated = true)
            ACTION_STOP -> { stopAndExit(); return START_NOT_STICKY }
        }
        if (intent?.action != null && engine.currentTrack == null) {
            stopForegroundCompat(removeNotification = true)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun promoteForeground(notif: Notification) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        } catch (_: Throwable) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID, notif)
        }
    }

    private fun buildPlaceholderNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(tr("众乐乐", "Muziko"))
            .setContentText(tr("正在处理播放控制…", "Handling playback control…"))
            .build()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        ensureChannel()
        syncMediaSessionAndNotification()
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onTaskRemoved(rootIntent: Intent?) {
        flushProgressSync()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        destroyed = true
        lastArtworkUrl = ""
        currentArtwork = null
        flushProgressSync()
        engine.removeListener(engineListener)
        engine.release()
        try { unregisterReceiver(noisyReceiver) } catch (_: Throwable) {}
        mediaSession.isActive = false
        mediaSession.release()
        wakeLock?.takeIf { it.isHeld }?.release()
        io.shutdown()
        super.onDestroy()
    }

    fun flushProgressAsync() {
        if (destroyed) return
        val snap = engine.snapshotActiveProgress()
        runCatching {
            io.execute {
                if (snap != null) {
                    val (track, posSec, durSec) = snap
                    if (track.kind == "podcast" || durSec >= 600.0) {
                        runCatching { userStore.saveProgress(track.key, posSec, durSec) }
                    }
                }
                userStore.flushSync()
            }
        }
    }

    private fun flushProgressSync() {
        val snap = engine.snapshotActiveProgress()
        if (snap != null) {
            val (track, posSec, durSec) = snap
            if (track.kind == "podcast" || durSec >= 600.0) {
                try { userStore.saveProgress(track.key, posSec, durSec) } catch (_: Throwable) {}
            }
        }
        userStore.flushSync()
    }

    private fun syncMediaSessionAndNotification() {
        if (destroyed) return
        if (stopping) {
            if (engine.isPlaying || engine.isBuffering) {
                stopping = false
                mediaSession.isActive = true
            } else {
                wakeLock?.takeIf { it.isHeld }?.release()
                wakeLockAcquiredAtMs = 0L
                return
            }
        }
        val track = engine.currentTrack
        val sig = "${MuzikoL10n.langCode}|${track?.key.orEmpty()}|${track?.pic.orEmpty()}|${engine.isPlaying}|${engine.isBuffering}|${engine.durationMs}|${engine.playbackSpeed}"
        val now = android.os.SystemClock.elapsedRealtime()
        val sigChanged = sig != lastNotifSig
        // 播放中每秒刷新一次状态（系统按 speed 外推，不刷新会停在首次写入的 position）；
        // 暂停时仅在进度跳变（拖动/切歌）时刷新。
        val posJumped = if (engine.isPlaying) {
            now - lastSessionSyncAtMs >= 1000L
        } else {
            kotlin.math.abs(engine.currentPositionMs - lastSessionSyncPosMs) > 900
        }
        if (engine.isPlaying && (now - wakeLockAcquiredAtMs) > 45 * 60 * 1000L) {
            wakeLock?.let { wl ->
                try {
                    if (wl.isHeld) wl.release()
                    wl.acquire(60 * 60 * 1000L)
                    wakeLockAcquiredAtMs = now
                } catch (_: Throwable) {}
            }
        }
        if (!sigChanged && !posJumped) return
        lastSessionSyncAtMs = now
        lastSessionSyncPosMs = engine.currentPositionMs

        val stateCode = when {
            engine.isBuffering -> PlaybackState.STATE_BUFFERING
            engine.isPlaying -> PlaybackState.STATE_PLAYING
            track != null -> PlaybackState.STATE_PAUSED
            else -> PlaybackState.STATE_NONE
        }
        val state = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_STOP or
                    PlaybackState.ACTION_SKIP_TO_NEXT or
                    PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                    PlaybackState.ACTION_FAST_FORWARD or
                    PlaybackState.ACTION_REWIND or
                    PlaybackState.ACTION_SEEK_TO
            )
            .setState(stateCode, engine.currentPositionMs.toLong(), if (engine.isPlaying) engine.playbackSpeed else 0f)
            .build()
        mediaSession.setPlaybackState(state)

        if (!sigChanged) return
        lastNotifSig = sig

        if (engine.isPlaying || engine.isBuffering) {
            wakeLock?.takeIf { !it.isHeld }?.let {
                it.acquire(60 * 60 * 1000L)
                wakeLockAcquiredAtMs = now
            }
        } else {
            wakeLock?.takeIf { it.isHeld }?.release()
            wakeLockAcquiredAtMs = 0L
        }

        if (track == null) {
            lastArtworkUrl = ""
            currentArtwork = null
            stopForegroundCompat(removeNotification = true)
            return
        }

        val picUrl = track.pic
        if (picUrl != lastArtworkUrl) {
            lastArtworkUrl = picUrl
            currentArtwork = null
            if (picUrl.isNotEmpty()) {
                val trackKey = track.key
                ImageLoader.loadBitmapAsync(picUrl) { bmp ->
                    if (!destroyed && bmp != null && engine.currentTrack?.key == trackKey && lastArtworkUrl == picUrl) {
                        currentArtwork = bmp
                        lastNotifSig = ""
                        syncMediaSessionAndNotification()
                    }
                }
            }
        }

        val metaBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, track.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, track.artist.ifEmpty { track.sourceLabel })
            .putString(MediaMetadata.METADATA_KEY_ALBUM, track.album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, if (track.isLive) -1L else engine.durationMs.toLong())
        currentArtwork?.let {
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it)
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ART, it)
        }
        mediaSession.setMetadata(metaBuilder.build())

        val notif = buildNotification(track)
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (engine.isPlaying || engine.isBuffering) {
            promoteForeground(notif)
        } else {
            nm.notify(NOTIF_ID, notif)
            stopForegroundCompat(removeNotification = false)
        }
    }

    fun stopAndExit() {
        stopping = true
        lastNotifSig = ""
        engine.pause()
        flushProgressSync()
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLockAcquiredAtMs = 0L
        mediaSession.setPlaybackState(
            PlaybackState.Builder()
                .setState(PlaybackState.STATE_STOPPED, engine.currentPositionMs.toLong(), 0f)
                .build()
        )
        mediaSession.isActive = false
        stopForegroundCompat(removeNotification = true)
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIF_ID)
        stopSelf()
    }

    private fun stopForegroundCompat(removeNotification: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(if (removeNotification) STOP_FOREGROUND_REMOVE else STOP_FOREGROUND_DETACH)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(removeNotification)
        }
    }

    private fun buildNotification(track: TrackItem): Notification {
        val openIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, PlayerActivity::class.java).apply { flags = Intent.FLAG_ACTIVITY_SINGLE_TOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        fun actionPending(action: String, code: Int): PendingIntent {
            val i = Intent(this, PlayerService::class.java).setAction(action)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(this, code, i, flags)
            } else {
                PendingIntent.getService(this, code, i, flags)
            }
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        currentArtwork?.let { builder.setLargeIcon(it) }
        return builder
            .setSmallIcon(if (engine.isPlaying) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause)
            .setContentTitle(track.title)
            .setContentText(track.subtitle)
            .setContentIntent(openIntent)
            .setOngoing(engine.isPlaying)
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_previous, tr("上一首", "Previous"), actionPending(ACTION_PREV, 1)).build())
            .addAction(
                Notification.Action.Builder(
                    if (engine.isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                    if (engine.isPlaying) tr("暂停", "Pause") else tr("播放", "Play"),
                    actionPending(ACTION_TOGGLE, 2)
                ).build()
            )
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_next, tr("下一首", "Next"), actionPending(ACTION_NEXT, 3)).build())
            .addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, tr("停止", "Stop"), actionPending(ACTION_STOP, 4)).build())
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
            .build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, tr("众乐乐后台播放", "Muziko Playback"), NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                }
            )
        }
    }

    companion object {
        private const val CHANNEL_ID = "muziko_media_playback"
        private const val NOTIF_ID = 1002
        const val ACTION_TOGGLE = "me.muziko.android.ACTION_TOGGLE"
        const val ACTION_PREV = "me.muziko.android.ACTION_PREV"
        const val ACTION_NEXT = "me.muziko.android.ACTION_NEXT"
        const val ACTION_STOP = "me.muziko.android.ACTION_STOP"
    }
}

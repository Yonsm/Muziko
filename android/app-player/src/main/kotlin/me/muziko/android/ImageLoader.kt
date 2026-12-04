package me.muziko.android

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.widget.ImageView
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * 轻量原生异步封面加载器（LruCache + 线程池 + in-flight 去重 + WeakReference，零第三方依赖）。
 * - 本地封面协议解包统一收口在 Go 核心（NormalizeLocalPicFile）
 * - 命中同图时跳过重复 setImageBitmap，避免进度刷新导致封面闪烁
 * - 负缓存定时裁剪，避免列表刷新时反复重设占位图与内存泄漏
 */
object ImageLoader {
    private const val FAIL_COOLDOWN_MS = 60_000L
    private const val MAX_IMAGE_DIM = 160
    private const val MAX_IMAGE_DIM_HD = 640
    private const val MAX_IMAGE_BYTES = 8 * 1024 * 1024
    private class Waiter(val stillWanted: () -> Boolean, val callback: (Bitmap?) -> Unit)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = ThreadPoolExecutor(
        4, 4, 30L, TimeUnit.SECONDS,
        object : LinkedBlockingDeque<Runnable>() {
            override fun offer(e: Runnable): Boolean = offerFirst(e)
        }
    ).apply { allowCoreThreadTimeOut(true) }
    private val failedAt = ConcurrentHashMap<String, Long>()
    private val inFlightLock = Any()
    private val inFlight = HashMap<String, MutableList<Waiter>>()
    private val cache = object : LruCache<String, Bitmap>((Runtime.getRuntime().maxMemory() / 16L).toInt().coerceAtLeast(4 * 1024 * 1024)) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }

    private fun isLocalCoverUri(rawUrl: String): Boolean = rawUrl.startsWith("/") && !rawUrl.startsWith("//")

    fun load(url: String?, target: ImageView, fallbackRes: Int? = null, highRes: Boolean = false, onLoaded: ((Bitmap?) -> Unit)? = null) =
        loadInternal(url, target, highRes, onLoaded) {
            if (fallbackRes != null) target.setImageResource(fallbackRes) else target.setImageDrawable(null)
        }

    fun loadWithFallback(url: String?, target: ImageView, fallbackProvider: () -> Drawable?, highRes: Boolean = false, onLoaded: ((Bitmap?) -> Unit)? = null) =
        loadInternal(url, target, highRes, onLoaded) {
            target.scaleType = ImageView.ScaleType.CENTER
            target.setImageDrawable(fallbackProvider())
        }

    private fun cacheKey(clean: String, highRes: Boolean): String = if (highRes) "hd:$clean" else clean

    private fun checkCacheOrCooldown(clean: String, highRes: Boolean): Pair<Bitmap?, Boolean> {
        if (clean.startsWith("data:image/")) return null to false
        cache.get(cacheKey(clean, highRes))?.let { return it to false }
        val failedTs = failedAt[clean]
        return null to (failedTs != null && System.currentTimeMillis() - failedTs < FAIL_COOLDOWN_MS)
    }

    /** 供通知栏/MediaSession 异步加载封面 Bitmap（复用 LruCache 与 in-flight 去重）。 */
    fun loadBitmapAsync(url: String?, onLoaded: (Bitmap?) -> Unit) {
        val clean = url.orEmpty()
        if (clean.isEmpty()) {
            mainHandler.post { onLoaded(null) }
            return
        }
        val (hit, cooled) = checkCacheOrCooldown(clean, highRes = true)
        if (hit != null || cooled) {
            mainHandler.post { onLoaded(hit) }
            return
        }
        enqueueFetch(clean, highRes = true, stillWanted = { true }) { bmp -> mainHandler.post { onLoaded(bmp) } }
    }

    private fun loadInternal(
        url: String?,
        target: ImageView,
        highRes: Boolean,
        onLoaded: ((Bitmap?) -> Unit)?,
        applyFallback: () -> Unit
    ) {
        val clean = url.orEmpty()
        val tagKey = cacheKey(clean, highRes)
        val prevTag = target.tag as? String
        target.tag = if (clean.isEmpty()) "" else tagKey
        if (clean.isEmpty()) {
            if (prevTag != "" || target.drawable == null) applyFallback()
            onLoaded?.invoke(null)
            return
        }
        val (hit, cooled) = checkCacheOrCooldown(clean, highRes)
        if (hit != null) {
            if ((target.drawable as? BitmapDrawable)?.bitmap !== hit) {
                target.scaleType = ImageView.ScaleType.CENTER_CROP
                target.setImageBitmap(hit)
            }
            onLoaded?.invoke(hit)
            return
        }
        if (prevTag != tagKey || target.drawable == null) applyFallback()
        if (cooled) {
            onLoaded?.invoke(null)
            return
        }
        val targetRef = WeakReference(target)
        enqueueFetch(clean, highRes, stillWanted = { targetRef.get()?.tag == tagKey }) { bmp ->
            mainHandler.post {
                val view = targetRef.get() ?: return@post
                if (view.tag == tagKey) {
                    if (bmp != null && (view.drawable as? BitmapDrawable)?.bitmap !== bmp) {
                        view.scaleType = ImageView.ScaleType.CENTER_CROP
                        view.setImageBitmap(bmp)
                    }
                    onLoaded?.invoke(bmp)
                }
            }
        }
    }

    private fun enqueueFetch(clean: String, highRes: Boolean, stillWanted: () -> Boolean, callback: (Bitmap?) -> Unit) {
        val key = cacheKey(clean, highRes)
        val waiter = Waiter(stillWanted, callback)
        val shouldStart = synchronized(inFlightLock) {
            val existing = inFlight[key]
            if (existing != null) {
                existing.add(waiter)
                false
            } else {
                inFlight[key] = mutableListOf(waiter)
                true
            }
        }
        if (!shouldStart) return
        executor.execute {
            if (synchronized(inFlightLock) {
                    if (inFlight[key]?.any { it.stillWanted() } == true) false
                    else { inFlight.remove(key); true }
                }) return@execute
            var bmp: Bitmap? = null
            try {
                bmp = fetchBitmap(clean, if (highRes) MAX_IMAGE_DIM_HD else MAX_IMAGE_DIM)
                val isDataUri = clean.startsWith("data:image/")
                if (bmp != null) {
                    failedAt.remove(clean)
                    if (!isDataUri) cache.put(key, bmp)
                } else if (!isDataUri) {
                    val now = System.currentTimeMillis()
                    failedAt[clean] = now
                    if (failedAt.size > 200) {
                        failedAt.entries.removeAll { now - it.value >= FAIL_COOLDOWN_MS }
                        if (failedAt.size > 200) failedAt.clear()
                    }
                }
            } finally {
                val waiters = synchronized(inFlightLock) { inFlight.remove(key).orEmpty() }
                for (w in waiters) w.callback(bmp)
            }
        }
    }

    private fun decodeSampled(bytes: ByteArray, maxDim: Int): Bitmap? {
        if (bytes.isEmpty()) return null
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
        var sample = 1
        while (opts.outWidth / sample > maxDim * 2 || opts.outHeight / sample > maxDim * 2) {
            sample *= 2
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun fetchBitmap(rawUrl: String, maxDim: Int): Bitmap? = try {
        val bytes: ByteArray? = if (rawUrl.startsWith("data:image/")) {
            val b64 = rawUrl.substringAfter("base64,", "")
            if (b64.isEmpty()) null else android.util.Base64.decode(b64, android.util.Base64.DEFAULT)
        } else if (isLocalCoverUri(rawUrl)) {
            EmbeddedCore.readLibraryPic(rawUrl)
        } else {
            fun openConn(u: String): HttpURLConnection = (URL(u).openConnection() as HttpURLConnection).apply {
                connectTimeout = 6000
                readTimeout = 8000
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
            }
            var conn = openConn(rawUrl)
            try {
                var code = conn.responseCode
                if (code in listOf(301, 302, 303, 307, 308)) {
                    val loc = conn.getHeaderField("Location").orEmpty()
                    val resolved = if (loc.isNotEmpty()) try { URL(URL(rawUrl), loc).toString() } catch (_: Throwable) { "" } else ""
                    if (resolved.startsWith("https://") || resolved.startsWith("http://")) {
                        conn.disconnect()
                        conn = openConn(resolved)
                        code = conn.responseCode
                    }
                }
                if (code in 200..299) {
                    conn.inputStream.use { inp ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val n = inp.read(buf)
                            if (n <= 0) break
                            total += n
                            if (total > MAX_IMAGE_BYTES) return@use null
                            out.write(buf, 0, n)
                        }
                        out.toByteArray()
                    }
                } else null
            } finally {
                conn.disconnect()
            }
        }
        bytes?.let { decodeSampled(it, maxDim) }
    } catch (_: Throwable) {
        null
    }
}

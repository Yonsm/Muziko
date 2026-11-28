package org.muziko.player

import android.content.Context
import android.system.Os
import org.muziko.core.MuzikoConfig
import org.json.JSONObject
import java.io.File
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Android 内置 Go 核心：与 Apple / Windows / Linux 一致，走进程内 FFI 直调，
 * 不启动 HTTP 服务，由客户端直连上游 CDN 播放；VIP 凭据由 Go 核心独占管理在 muziko.vip。
 */
object EmbeddedCore {
    @Volatile
    private var handle: String = ""

    @Volatile
    var loadError: String? = null
        private set

    private val lock = ReentrantLock()

    @Volatile
    private var nativeLoaded: Boolean = false

    val isRunning: Boolean
        get() = handle.isNotEmpty()

    private fun ensureLoaded(): Boolean {
        if (nativeLoaded) return true
        return try {
            System.loadLibrary("muziko_jni")
            nativeLoaded = true
            loadError = null
            true
        } catch (e: Throwable) {
            loadError = e.message ?: tr("未找到 libmuziko_jni.so", "libmuziko_jni.so not found")
            false
        }
    }

    @JvmStatic
    external fun nativeOpenService(musicDir: String): String

    @JvmStatic
    external fun nativeInvoke(handle: String, op: String, args: String): String

    @JvmStatic
    external fun nativeReadLibraryPic(handle: String, file: String): ByteArray?

    @JvmStatic
    external fun nativeCloseService(handle: String)

    /// 打开服务：必须在加载 Go 动态库之前设置 XDG_CONFIG_HOME，并同步透传 dataDir，确保 muziko.vip 落盘到沙盒目录。
    fun open(ctx: Context, musicDir: String): String = lock.withLock {
        if (handle.isNotEmpty()) return handle
        val baseDir = ctx.applicationContext.filesDir
        val dataDir = File(baseDir, "Muziko").apply { mkdirs() }
        runCatching { Os.setenv("XDG_CONFIG_HOME", baseDir.absolutePath, true) }
        check(ensureLoaded()) { loadError ?: tr("缺少 Go 核心库", "Go core library missing") }
        val args = JSONObject().put("musicDir", musicDir).put("dataDir", dataDir.absolutePath).toString()
        val raw = nativeOpenService(args)
        if (raw.startsWith("ERR:")) {
            throw IllegalStateException(tr("内置核心初始化失败：${raw.removePrefix("ERR:")}", "Built-in core init failed: ${raw.removePrefix("ERR:")}"))
        }
        handle = raw
        raw
    }

    fun invoke(op: String, args: JSONObject = JSONObject()): JSONObject {
        val current = lock.withLock { handle }
        check(current.isNotEmpty()) { tr("内置核心未启动", "Built-in core not started") }
        val raw = nativeInvoke(current, op, args.toString())
        val obj = try {
            JSONObject(raw)
        } catch (_: Throwable) {
            throw IllegalStateException(tr("核心返回无效数据", "Invalid response from core"))
        }
        val err = obj.optString("error")
        if (err.isNotEmpty()) throw IllegalStateException(err)
        return obj
    }

    fun readLibraryPic(file: String): ByteArray? {
        val current = lock.withLock { handle }
        if (current.isEmpty() || file.isEmpty()) return null
        return nativeReadLibraryPic(current, file)
    }

    fun close() {
        val old = lock.withLock {
            val h = handle
            handle = ""
            h
        }
        if (old.isNotEmpty()) {
            runCatching { nativeCloseService(old) }
        }
    }

    /** 客户端数据目录。 */
    fun dataDir(ctx: Context): String = File(ctx.filesDir, "Muziko").apply { mkdirs() }.absolutePath

    /** 客户端使用的曲库目录。 */
    fun musicDir(ctx: Context): String = MuzikoConfig.getMusicDir(ctx)
}

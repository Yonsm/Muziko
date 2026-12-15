package me.muziko.android

import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

private const val UPDATE_PREF_LAST_CHECK_AT = "last_update_check_at"
private const val UPDATE_COOLDOWN_MS = 24L * 60L * 60L * 1000L
private const val UPDATE_STARTUP_DELAY_MS = 9_000L
private const val MAX_HTTP_REDIRECTS = 8

internal fun normalizeUpdateVersion(raw: String): String =
    raw.trim().removePrefix("v").removePrefix("V").trim()

internal fun sameUpdateVersion(a: String, b: String): Boolean {
    val na = normalizeUpdateVersion(a)
    val nb = normalizeUpdateVersion(b)
    return na.isNotEmpty() && na.equals(nb, ignoreCase = true)
}

internal fun displayUpdateVersion(raw: String): String {
    val n = normalizeUpdateVersion(raw)
    return if (n.isEmpty()) "—" else "v$n"
}

private fun formatUpdateBytes(bytes: Long): String {
    if (bytes <= 0L) return ""
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.0f KB", kb)
    val mb = kb / 1024.0
    return String.format(Locale.US, "%.1f MB", mb)
}

private fun formatPublishedDate(raw: String): String {
    val t = raw.trim()
    if (t.isEmpty()) return ""
    return if (t.length >= 10 && t[4] == '-' && t[7] == '-') t.substring(0, 10) else t
}

private fun sanitizeApkFilename(rawName: String, latestVersion: String): String {
    val fallback = "muziko-${normalizeUpdateVersion(latestVersion).ifEmpty { "latest" }}.apk"
    val base = rawName.trim().substringAfterLast('/').substringAfterLast('\\')
        .replace(Regex("[^A-Za-z0-9._-]"), "_")
        .trim('.')
    if (base.isEmpty()) return fallback
    return if (base.endsWith(".apk", ignoreCase = true)) base else "$base.apk"
}

private fun normalizeSha256(raw: String): String =
    raw.trim().removePrefix("sha256:").removePrefix("SHA256:").trim().lowercase(Locale.ROOT)

private fun sha256OfFile(file: File): String {
    val md = MessageDigest.getInstance("SHA-256")
    val buf = ByteArray(16 * 1024)
    FileInputStream(file).use { fis ->
        while (true) {
            val n = fis.read(buf)
            if (n <= 0) break
            md.update(buf, 0, n)
        }
    }
    return md.digest().joinToString("") { "%02x".format(it) }
}

private fun bytesToHex(bytes: ByteArray): String =
    bytes.joinToString("") { "%02x".format(it) }

internal fun PlayerActivity.hasVisibleUpdateBadge(): Boolean {
    val info = latestUpdateInfo ?: return false
    if (!info.hasUpdate || normalizeUpdateVersion(info.latestVersion).isEmpty()) return false
    val ignored = userStore.getIgnoredUpdateVersion()
    return ignored.isEmpty() || !sameUpdateVersion(ignored, info.latestVersion)
}

internal fun PlayerActivity.scheduleAutoUpdateCheck() {
    if (autoUpdateScheduled || !isUiAlive()) return
    autoUpdateScheduled = true
    if (!userStore.getAutoCheckUpdate()) return
    val prefs = getSharedPreferences("muziko_ui", Context.MODE_PRIVATE)
    val lastAt = prefs.getLong(UPDATE_PREF_LAST_CHECK_AT, 0L)
    if (lastAt > 0L && System.currentTimeMillis() - lastAt < UPDATE_COOLDOWN_MS) return

    val task = Runnable {
        autoUpdateRunnable = null
        if (!isUiAlive() || !userStore.getAutoCheckUpdate() || updateChecking) return@Runnable
        runIo {
            val info = runCatching { client.checkUpdate(force = false) }.getOrNull() ?: return@runIo
            prefs.edit().putLong(UPDATE_PREF_LAST_CHECK_AT, System.currentTimeMillis()).apply()
            main.post {
                if (!isUiAlive()) return@post
                latestUpdateInfo = info
                updateHeaderActions()
                if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
            }
        }
    }
    autoUpdateRunnable = task
    main.postDelayed(task, UPDATE_STARTUP_DELAY_MS)
}

internal fun PlayerActivity.checkForUpdatesManual() {
    if (updateChecking) return
    updateChecking = true
    if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
    runIo {
        val result = runCatching { client.checkUpdate(force = true) }
        main.post {
            updateChecking = false
            if (!isUiAlive()) return@post
            result.onSuccess { info ->
                getSharedPreferences("muziko_ui", Context.MODE_PRIVATE)
                    .edit().putLong(UPDATE_PREF_LAST_CHECK_AT, System.currentTimeMillis()).apply()
                latestUpdateInfo = info
                updateHeaderActions()
                if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
                if (info.hasUpdate && normalizeUpdateVersion(info.latestVersion).isNotEmpty()) {
                    showUpdateDialog(info)
                } else {
                    val cur = displayUpdateVersion(info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME })
                    toast(tr("当前已是最新版本（$cur）", "You're up to date ($cur)"))
                }
            }.onFailure { err ->
                if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
                toast(err.message?.takeIf { it.isNotBlank() } ?: tr("检查更新失败", "Update check failed"), isError = true)
            }
        }
    }
}

internal fun PlayerActivity.installDownloadedApk(apkFile: File): Boolean {
    if (!apkFile.isFile) {
        toast(tr("安装包文件不存在，请重新下载", "APK file not found, please download again"), isError = true)
        return false
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
        pendingInstallApkFile = apkFile
        toast(tr("请先允许安装未知应用，返回后将自动继续安装", "Allow installing unknown apps, then return to continue"), persist = false)
        val settingsIntent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:$packageName")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val opened = runCatching { startActivity(settingsIntent); true }.getOrDefault(false)
        if (opened) return false
        // 部分 Android TV 固件不支持 ACTION_MANAGE_UNKNOWN_APP_SOURCES，回退直接拉起系统安装器
        pendingInstallApkFile = null
    }
    val contentUri = UpdateApkProvider.uriForFile(this, apkFile)
    val viewIntent = Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(contentUri, UpdateApkProvider.APK_MIME_TYPE)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    val launched = runCatching { startActivity(viewIntent); true }.getOrElse {
        @Suppress("DEPRECATION")
        val installIntent = Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
            data = contentUri
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
        }
        runCatching { startActivity(installIntent); true }.getOrDefault(false)
    }
    if (!launched) {
        toast(tr("无法调起系统安装器，请手动前往发布页下载", "Cannot open system installer — please download from release page"), isError = true)
    }
    return launched
}

internal fun PlayerActivity.showUpdateDialog(info: UpdateInfo) {
    val th = currentTheme
    updateDialog?.dismissImmediate()

    val hasDirectApk = info.downloadUrl.isNotBlank()
    val hasReleaseUrl = info.releaseUrl.isNotBlank()
    val curVer = displayUpdateVersion(info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME })
    val newVer = displayUpdateVersion(info.latestVersion)

    var downloading = false
    var readyApkFile: File? = null
    val cancelFlag = AtomicBoolean(false)
    var dlgRef: MuzikoCardDialog? = null

    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = cardBorderBg(th.card, th.line, dp(22))
        setPadding(dp(20), dp(16), dp(20), dp(18))
    }

    card.addView(dialogHeader(tr("发现新版本", "Update Available"), th, bottomPadDp = 10) {
        cancelFlag.set(true)
        dlgRef?.dismiss()
    })

    // 版本号对比卡片
    val verCard = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = cardBorderBg(th.bg, th.line, dp(14))
        setPadding(dp(14), dp(12), dp(14), dp(12))
    }
    val verRow = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }
    verRow.addView(TextView(this).apply {
        text = curVer
        textSize = 14f
        typeface = Typeface.MONOSPACE
        setTextColor(th.text2)
    })
    verRow.addView(TextView(this).apply {
        text = "  →  "
        textSize = 14f
        setTextColor(th.text3)
    })
    verRow.addView(TextView(this).apply {
        text = newVer
        textSize = 15.5f
        typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        setTextColor(th.accent)
    })
    verCard.addView(verRow)

    val metaParts = buildList {
        formatPublishedDate(info.publishedAt).takeIf { it.isNotEmpty() }?.let { add(it) }
        formatUpdateBytes(info.assetSize).takeIf { it.isNotEmpty() }?.let { add(it) }
        info.assetName.trim().takeIf { it.isNotEmpty() }?.let { add(it) }
    }
    if (metaParts.isNotEmpty()) {
        verCard.addView(TextView(this).apply {
            text = metaParts.joinToString(" · ")
            textSize = 12f
            setTextColor(th.text3)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dp(4), 0, 0)
        })
    }
    card.addView(verCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
        bottomMargin = dp(12)
    })

    // 可滚动更新日志
    val notesTv = TextView(this).apply {
        text = info.releaseNotes.trim().ifEmpty { tr("暂无更新日志", "No release notes available.") }
        textSize = 13f
        setLineSpacing(dp(3).toFloat(), 1f)
        setTextColor(th.text)
        isFocusable = isTv
        if (isTv) background = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
        setPadding(dp(12), dp(10), dp(12), dp(10))
    }
    val notesMaxH = dp(if (isTv) 240 else 210)
    val notesScroll = object : ScrollView(this) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val clampedH = MeasureSpec.makeMeasureSpec(notesMaxH, MeasureSpec.AT_MOST)
            super.onMeasure(widthMeasureSpec, clampedH)
        }
    }.apply {
        isVerticalScrollBarEnabled = true
        isFocusable = false
        background = cardBorderBg(th.bg, th.line, dp(14))
        addView(notesTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }
    card.addView(notesScroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
        bottomMargin = dp(12)
    })

    // 下载进度与状态区
    val progressBox = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        visibility = View.GONE
    }
    val progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
        max = 100
        progress = 0
        progressTintList = ColorStateList.valueOf(th.accent)
        indeterminateTintList = ColorStateList.valueOf(th.accent)
        progressBackgroundTintList = ColorStateList.valueOf(th.line)
    }
    val statusTv = TextView(this).apply {
        textSize = 12f
        setTextColor(th.text2)
        setPadding(0, dp(4), 0, 0)
    }
    progressBox.addView(progressBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(6)))
    progressBox.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    card.addView(progressBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
        bottomMargin = dp(12)
    })

    // 底部操作区（所有按钮支持 D-Pad 焦点导航）
    lateinit var ignoreBtn: TextView
    var releaseBtn: TextView? = null
    lateinit var primaryBtn: TextView

    fun syncButtons() {
        ignoreBtn.isEnabled = !downloading
        ignoreBtn.isFocusable = !downloading
        ignoreBtn.alpha = if (downloading) 0.4f else 1f
        primaryBtn.text = when {
            !hasDirectApk -> tr("前往下载", "Open Download")
            downloading -> tr("取消下载", "Cancel")
            readyApkFile != null -> tr("立即安装", "Install Now")
            else -> tr("下载并安装", "Download & Install")
        }
    }

    fun startApkDownload() {
        if (downloading) return
        val existing = readyApkFile
        if (existing != null && existing.isFile) {
            installDownloadedApk(existing)
            return
        }
        downloading = true
        cancelFlag.set(false)
        progressBox.visibility = View.VISIBLE
        progressBar.isIndeterminate = true
        progressBar.progress = 0
        statusTv.setTextColor(th.text2)
        statusTv.text = tr("正在连接下载…", "Connecting…")
        syncButtons()

        val updatesDir = UpdateApkProvider.updatesDir(this)
        val fileName = sanitizeApkFilename(info.assetName, info.latestVersion)
        val finalFile = File(updatesDir, fileName)
        val partFile = File(updatesDir, "$fileName.part")
        val expectedSha = normalizeSha256(info.sha256)

        runIo {
            try {
                // 若缓存目录已有同名且通过校验的 APK，直接复用
                if (finalFile.isFile && finalFile.length() > 0L) {
                    val reusable = if (expectedSha.isNotEmpty()) {
                        sha256OfFile(finalFile) == expectedSha
                    } else {
                        info.assetSize > 0L && finalFile.length() == info.assetSize
                    }
                    if (reusable) {
                        main.post {
                            downloading = false
                            readyApkFile = finalFile
                            if (dlgRef?.isShowing == true) {
                                progressBar.isIndeterminate = false
                                progressBar.progress = 100
                                statusTv.setTextColor(th.text2)
                                statusTv.text = tr("安装包已就绪，正在调起安装器…", "APK ready, opening installer…")
                                syncButtons()
                            }
                            if (isUiAlive()) installDownloadedApk(finalFile)
                        }
                        return@runIo
                    }
                }

                // 清理旧安装包与临时文件
                updatesDir.listFiles()?.forEach { f ->
                    if (f.isFile && f.name != finalFile.name) runCatching { f.delete() }
                }
                if (partFile.exists()) runCatching { partFile.delete() }

                val actualSha = downloadApkWithRedirects(
                    downloadUrl = info.downloadUrl,
                    targetFile = partFile,
                    expectedSize = info.assetSize,
                    cancelFlag = cancelFlag
                ) { downloaded, total ->
                    main.post {
                        if (dlgRef?.isShowing != true || !downloading) return@post
                        if (total > 0L) {
                            val pct = ((downloaded * 100L) / total).toInt().coerceIn(0, 100)
                            progressBar.isIndeterminate = false
                            progressBar.progress = pct
                            statusTv.text = tr(
                                "正在下载 $pct%（${formatUpdateBytes(downloaded)} / ${formatUpdateBytes(total)}）",
                                "Downloading $pct% (${formatUpdateBytes(downloaded)} / ${formatUpdateBytes(total)})"
                            )
                        } else {
                            progressBar.isIndeterminate = true
                            statusTv.text = tr(
                                "正在下载 ${formatUpdateBytes(downloaded)}…",
                                "Downloading ${formatUpdateBytes(downloaded)}…"
                            )
                        }
                    }
                }

                if (cancelFlag.get()) {
                    runCatching { partFile.delete() }
                    main.post {
                        downloading = false
                        if (dlgRef?.isShowing == true) {
                            progressBox.visibility = View.GONE
                            syncButtons()
                        }
                    }
                    return@runIo
                }

                if (expectedSha.isNotEmpty()) {
                    main.post {
                        if (dlgRef?.isShowing == true) {
                            progressBar.isIndeterminate = true
                            statusTv.text = tr("正在校验 SHA-256…", "Verifying SHA-256…")
                        }
                    }
                    if (!actualSha.equals(expectedSha, ignoreCase = true)) {
                        runCatching { partFile.delete() }
                        throw IOException(tr("安装包 SHA-256 校验失败，请重试或前往发布页下载", "APK SHA-256 verification failed. Retry or download from release page."))
                    }
                }

                if (finalFile.exists()) runCatching { finalFile.delete() }
                if (!partFile.renameTo(finalFile)) {
                    partFile.copyTo(finalFile, overwrite = true)
                    runCatching { partFile.delete() }
                }

                main.post {
                    downloading = false
                    readyApkFile = finalFile
                    if (dlgRef?.isShowing == true) {
                        progressBar.isIndeterminate = false
                        progressBar.progress = 100
                        statusTv.setTextColor(th.text2)
                        statusTv.text = tr("校验完成，正在调起安装器…", "Verified, opening installer…")
                        syncButtons()
                    }
                    if (isUiAlive()) installDownloadedApk(finalFile)
                }
            } catch (e: Throwable) {
                runCatching { partFile.delete() }
                main.post {
                    downloading = false
                    if (dlgRef?.isShowing != true) return@post
                    if (cancelFlag.get()) {
                        progressBox.visibility = View.GONE
                    } else {
                        progressBar.isIndeterminate = false
                        progressBar.progress = 0
                        statusTv.setTextColor(th.danger)
                        statusTv.text = e.message?.takeIf { it.isNotBlank() } ?: tr("下载失败，请稍后重试", "Download failed, please try again")
                    }
                    syncButtons()
                }
            }
        }
    }

    ignoreBtn = dialogPill(tr("忽略此版本", "Ignore"), th) {
        if (downloading) return@dialogPill
        userStore.setIgnoredUpdateVersion(info.latestVersion)
        updateHeaderActions()
        if (aboutDialog?.isShowing == true) showAboutDialog(animate = false)
        toast(tr("已忽略 $newVer", "Ignored $newVer"))
        dlgRef?.dismiss()
    }
    if (hasReleaseUrl) {
        releaseBtn = dialogPill(tr("查看发布页", "Release Page"), th) {
            openExternalUrl(info.releaseUrl)
        }
    }
    primaryBtn = dialogPill(
        if (hasDirectApk) tr("下载并安装", "Download & Install") else tr("前往下载", "Open Download"),
        th,
        primary = true
    ) {
        if (!hasDirectApk) {
            val targetUrl = info.releaseUrl.trim()
            if (targetUrl.isNotEmpty()) openExternalUrl(targetUrl)
            else toast(tr("暂无可用下载链接", "No download URL available"), isError = true)
            return@dialogPill
        }
        if (downloading) {
            cancelFlag.set(true)
            statusTv.text = tr("正在取消…", "Cancelling…")
            return@dialogPill
        }
        startApkDownload()
    }

    val isNarrow = !isTv && resources.configuration.screenWidthDp < 440
    if (isNarrow) {
        val secRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(ignoreBtn, LinearLayout.LayoutParams(0, dp(38), 1f))
            releaseBtn?.let { rb ->
                addView(rb, LinearLayout.LayoutParams(0, dp(38), 1f).apply { leftMargin = dp(8) })
            }
        }
        card.addView(secRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        })
        card.addView(primaryBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)))
    } else {
        val btnBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(ignoreBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)).apply { rightMargin = dp(8) })
            releaseBtn?.let { rb ->
                addView(rb, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)).apply { rightMargin = dp(8) })
            }
            addView(View(this@showUpdateDialog), LinearLayout.LayoutParams(0, 1, 1f))
            addView(primaryBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)))
        }
        card.addView(btnBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }

    syncButtons()
    val dlg = showCardDialog(
        content = card,
        maxWidthDp = 500,
        canceledOnTouchOutside = false,
        initialFocus = primaryBtn,
        fullScreen = false,
        sheetBgColor = th.card,
        autoFocusEmptyInput = false
    ) {
        cancelFlag.set(true)
        if (updateDialog === dlgRef) updateDialog = null
    }
    dlgRef = dlg
    updateDialog = dlg
}

private fun downloadApkWithRedirects(
    downloadUrl: String,
    targetFile: File,
    expectedSize: Long,
    cancelFlag: AtomicBoolean,
    onProgress: (downloaded: Long, total: Long) -> Unit
): String {
    var currentUrl = downloadUrl.trim()
    var conn: HttpURLConnection? = null
    try {
        var hops = 0
        while (true) {
            if (cancelFlag.get()) return ""
            val url = URL(currentUrl)
            val c = (url.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = 15_000
                readTimeout = 30_000
                setRequestProperty("User-Agent", "Muziko-Android/${BuildConfig.VERSION_NAME}")
                setRequestProperty("Accept", "application/vnd.android.package-archive, application/octet-stream, */*")
            }
            val code = c.responseCode
            if (code in intArrayOf(301, 302, 303, 307, 308)) {
                val loc = c.getHeaderField("Location")?.trim().orEmpty()
                c.disconnect()
                if (loc.isEmpty() || ++hops > MAX_HTTP_REDIRECTS) {
                    throw IOException(tr("下载重定向异常", "Too many download redirects"))
                }
                currentUrl = URL(url, loc).toString()
                continue
            }
            if (code !in 200..299) {
                c.disconnect()
                throw IOException(tr("下载失败（HTTP $code）", "Download failed (HTTP $code)"))
            }
            conn = c
            break
        }
        val activeConn = conn!!
        val contentLen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            activeConn.contentLengthLong
        } else {
            activeConn.contentLength.toLong()
        }
        val total = if (contentLen > 0L) contentLen else expectedSize.coerceAtLeast(0L)
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(16 * 1024)
        var downloaded = 0L
        var lastEmitMs = 0L

        activeConn.inputStream.use { input ->
            FileOutputStream(targetFile).use { out ->
                while (true) {
                    if (cancelFlag.get()) return ""
                    val n = input.read(buf)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    md.update(buf, 0, n)
                    downloaded += n
                    val now = System.currentTimeMillis()
                    if (now - lastEmitMs >= 100L || (total > 0L && downloaded >= total)) {
                        lastEmitMs = now
                        onProgress(downloaded, total)
                    }
                }
                out.flush()
            }
        }
        if (downloaded <= 0L) {
            throw IOException(tr("下载内容为空", "Downloaded file is empty"))
        }
        return bytesToHex(md.digest())
    } finally {
        conn?.disconnect()
    }
}

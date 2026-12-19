package me.muziko.android

import android.content.*
import android.graphics.*
import android.os.Build
import android.text.*
import android.text.style.*
import android.view.*
import android.widget.*
import java.io.*
import java.net.*
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

private const val UPDATE_PREF_LAST_CHECK_AT = "last_update_check_at"
private val MD_LINE_RE = Regex("^\\s*(?:#{1,6}\\s+(.+)|[-*+]\\s+(.+)|(\\d+\\.)\\s+(.+))$")
private val MD_INLINE_RE = Regex("\\*\\*(.+?)\\*\\*|`([^`]+)`|\\[([^\\]]+)]\\((https?://[^)]+)\\)|(https?://[^\\s<>()]+)")
private val MD_FULL_CHANGELOG_RE = Regex("(?i)\\bFull Changelog\\b")

private fun ByteArray.toHex() = joinToString("") { "%02x".format(it) }
private fun formatUpdateBytes(b: Long) = if (b <= 0L) "" else if (b < 1048576L) "%.0f KB".format(Locale.US, b / 1024.0) else "%.1f MB".format(Locale.US, b / 1048576.0)
private fun sanitizeApkFilename(rawName: String, ver: String) = rawName.trim().substringAfterLast('/').substringAfterLast('\\').replace(Regex("[^A-Za-z0-9._-]"), "_").trim('.').let { if (it.isEmpty()) "muziko-${ver.trim().ifEmpty { "latest" }}.apk" else if (it.endsWith(".apk", true)) it else "$it.apk" }
private fun sha256OfFile(file: File) = MessageDigest.getInstance("SHA-256").apply { val buf = ByteArray(16384); file.inputStream().use { s -> generateSequence { s.read(buf).takeIf { it > 0 } }.forEach { update(buf, 0, it) } } }.digest().toHex()
private fun lp(w: Int = ViewGroup.LayoutParams.MATCH_PARENT, h: Int = ViewGroup.LayoutParams.WRAP_CONTENT, wt: Float = 0f, l: Int = 0, r: Int = 0, b: Int = 0) = LinearLayout.LayoutParams(w, h, wt).apply { leftMargin = l; rightMargin = r; bottomMargin = b }
private fun PlayerActivity.txt(t: CharSequence = "", sz: Float = 13f, color: Int, mono: Boolean = false, bold: Boolean = false, init: TextView.() -> Unit = {}) = TextView(this).apply { text = t; textSize = sz; setTextColor(color); if (mono) typeface = if (bold) Typeface.create(Typeface.MONOSPACE, Typeface.BOLD) else Typeface.MONOSPACE; init() }
private fun PlayerActivity.box(vertical: Boolean = true, bg: android.graphics.drawable.Drawable? = null, padH: Int = 0, padV: Int = 0, init: LinearLayout.() -> Unit = {}) = LinearLayout(this).apply { orientation = if (vertical) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL; bg?.let { background = it }; if (padH > 0 || padV > 0) setPadding(padH, padV, padH, padV); init() }
private fun PlayerActivity.renderReleaseNotesMarkdown(raw: String): CharSequence {
    val sb = SpannableStringBuilder(); val fi = dp(6); val ri = dp(16)
    fun span(s: Int, vararg w: Any) = w.forEach { sb.setSpan(it, s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
    fun inline(text: String) {
        var pos = 0
        for (m in MD_INLINE_RE.findAll(text)) {
            if (m.range.first > pos) sb.append(text, pos, m.range.first); val s = sb.length; pos = m.range.last + 1
            m.groups[1]?.value?.let { sb.append(it); span(s, StyleSpan(Typeface.BOLD)) }
                ?: m.groups[2]?.value?.let { sb.append(it); span(s, TypefaceSpan("monospace"), RelativeSizeSpan(0.92f)) }
                ?: m.groups[3]?.value?.let { label ->
                    sb.append(label)
                    m.groups[4]?.value?.let { url -> span(s, URLSpan(url)) }
                }
                ?: m.groups[5]?.value?.let { rawUrl ->
                    val clean = rawUrl.trimEnd('.', ',', ';', ':', '!', '?', ')')
                    val trail = rawUrl.substring(clean.length)
                    sb.append(clean)
                    if (clean.isNotEmpty()) span(s, URLSpan(clean))
                    sb.append(trail)
                }
        }
        if (pos < text.length) sb.append(text, pos, text.length)
    }
    for (rawLine in raw.replace("\r\n", "\n").replace(MD_FULL_CHANGELOG_RE, tr("完整变更记录", "Full Changelog")).trim().lines()) {
        val line = rawLine.trimEnd(); if (line.isBlank()) { if (sb.isNotEmpty() && !sb.endsWith("\n\n")) sb.append(if (sb.endsWith("\n")) "\n" else "\n\n"); continue }
        if (sb.isNotEmpty() && !sb.endsWith("\n")) sb.append('\n')
        val g = MD_LINE_RE.matchEntire(line)?.groups
        when {
            g?.get(1) != null -> { if (sb.isNotEmpty() && !sb.endsWith("\n\n")) sb.append('\n'); val s = sb.length; inline(g[1]!!.value.trim()); span(s, StyleSpan(Typeface.BOLD), RelativeSizeSpan(1.08f)) }
            g?.get(2) != null -> { val s = sb.length; sb.append("• "); inline(g[2]!!.value.trim()); span(s, LeadingMarginSpan.Standard(fi, ri)) }
            g?.get(3) != null -> { val s = sb.length; sb.append("${g[3]!!.value} "); inline(g[4]!!.value.trim()); span(s, LeadingMarginSpan.Standard(fi, ri)) }
            else -> inline(line.trim())
        }
    }
    return sb
}
private fun PlayerActivity.uiPrefs() = getSharedPreferences("muziko_ui", Context.MODE_PRIVATE)
private fun PlayerActivity.refreshAboutIfOpen() { if (aboutDialog?.isShowing == true) showAboutDialog(animate = false) }
private fun PlayerActivity.applyUpdateResult(info: UpdateInfo) { uiPrefs().edit().putLong(UPDATE_PREF_LAST_CHECK_AT, System.currentTimeMillis()).apply(); latestUpdateInfo = info; updateHeaderBrand(); refreshAboutIfOpen() }
internal fun PlayerActivity.hasVisibleUpdateBadge(): Boolean {
    val info = latestUpdateInfo ?: return false; val latest = info.latestVersion.trim()
    return info.hasUpdate && latest.isNotEmpty() && userStore.getIgnoredUpdateVersion().trim() != latest
}
internal fun PlayerActivity.scheduleAutoUpdateCheck() {
    if (autoUpdateScheduled || !isUiAlive()) return; autoUpdateScheduled = true
    val lastAt = uiPrefs().getLong(UPDATE_PREF_LAST_CHECK_AT, 0L)
    if (!userStore.getAutoCheckUpdate() || (lastAt > 0L && System.currentTimeMillis() - lastAt < 604_800_000L)) return
    main.postDelayed({ if (isUiAlive() && userStore.getAutoCheckUpdate() && !updateChecking) runIo { val info = runCatching { client.checkUpdate(false) }.getOrNull() ?: return@runIo; main.post { if (isUiAlive()) applyUpdateResult(info) } } }, 9_000L)
}
internal fun PlayerActivity.checkForUpdatesManual() {
    if (updateChecking) return; updateChecking = true; refreshAboutIfOpen()
    runIo {
        val res = runCatching { client.checkUpdate(true) }
        main.post {
            updateChecking = false; if (!isUiAlive()) return@post
            res.onSuccess { info ->
                val latest = info.latestVersion.trim()
                if (info.hasUpdate && latest.isNotEmpty() && userStore.getIgnoredUpdateVersion().trim() == latest) userStore.setIgnoredUpdateVersion("")
                applyUpdateResult(info)
                if (info.hasUpdate && latest.isNotEmpty()) showUpdateDialog(info) else toast(tr("当前已是最新版本", "You're up to date"))
            }
                .onFailure { err -> refreshAboutIfOpen(); toast(err.message?.takeIf { it.isNotBlank() } ?: tr("检查更新失败", "Update check failed"), isError = true) }
        }
    }
}
internal fun PlayerActivity.installDownloadedApk(apkFile: File): Boolean {
    if (!apkFile.isFile) { toast(tr("安装包文件不存在，请重新下载", "APK file not found, please download again"), isError = true); return false }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
        val permIntent = Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, android.net.Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val resolved = permIntent.resolveActivity(packageManager)
        val canOpenPerm = resolved != null &&
            !resolved.packageName.contains("stub", ignoreCase = true) &&
            !resolved.className.contains("stub", ignoreCase = true)
        if (canOpenPerm && runCatching { startActivity(permIntent); true }.getOrDefault(false)) {
            pendingInstallApkFile = apkFile
            toast(tr("请先允许安装未知应用，返回后将自动继续安装", "Allow installing unknown apps, then return to continue"), persist = false)
            return false
        }
        // 部分 Android TV 固件不支持该设置页（或仅返回 stub），静默回退直接拉起系统安装器
    }
    val uri = UpdateApkProvider.uriForFile(this, apkFile); val flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
    val ok = runCatching { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, UpdateApkProvider.APK_MIME_TYPE).addFlags(flags)); true }.getOrElse {
        @Suppress("DEPRECATION") runCatching { startActivity(Intent(Intent.ACTION_INSTALL_PACKAGE, uri).addFlags(flags).putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)); true }.getOrDefault(false)
    }
    if (!ok) toast(tr("无法调起系统安装器，请手动前往发布页下载", "Cannot open system installer — please download from release page"), isError = true)
    return ok
}
internal fun PlayerActivity.showUpdateDialog(info: UpdateInfo) {
    val th = currentTheme; updateDialog?.dismissImmediate()
    val hasDirectApk = info.downloadUrl.isNotBlank(); val curVer = info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME }.ifEmpty { "—" }; val newVer = info.latestVersion.ifEmpty { "—" }
    var downloading = false; var readyApkFile: File? = null; val cancelFlag = AtomicBoolean(false); var dlgRef: MuzikoCardDialog? = null
    val card = box(bg = if (!isTv) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))) { setPadding(dp(20), dp(16), dp(20), dp(18)) }
    card.addView(dialogHeader(tr("发现新版本", "Update Available"), th, bottomPadDp = 10) { cancelFlag.set(true); dlgRef?.dismiss() })
    card.addView(box(bg = cardBorderBg(th.bg, th.line, dp(14)), padH = dp(14), padV = dp(12)) {
        addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(txt(curVer, 14f, th.text2, mono = true)); addView(txt("  →  ", 14f, th.text3)); addView(txt(newVer, 15.5f, th.accent, mono = true, bold = true)) })
        val pubDate = info.publishedAt.trim().let { if (it.length >= 10 && it[4] == '-' && it[7] == '-') it.substring(0, 10) else it }
        listOf(pubDate, formatUpdateBytes(info.assetSize), info.assetName.trim()).filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() }?.let { addView(txt(it.joinToString(" · "), 12f, th.text3) { maxLines = 2; ellipsize = TextUtils.TruncateAt.END; setPadding(0, dp(4), 0, 0) }) }
    }, lp(b = dp(12)))
    val notesTv = txt(info.releaseNotes.trim().let { if (it.isEmpty()) tr("暂无更新日志", "No release notes available.") else renderReleaseNotesMarkdown(it) }, 13f, th.text) { setLineSpacing(dp(3).toFloat(), 1f); isFocusable = false; if (!isTv) { linksClickable = true; movementMethod = android.text.method.LinkMovementMethod.getInstance() }; setPadding(dp(12), dp(10), dp(12), dp(10)) }
    val notesMaxH = (resources.displayMetrics.heightPixels * 0.42f).toInt().coerceIn(dp(160), dp(360))
    val notesScroll = object : ScrollView(this) { override fun onMeasure(w: Int, h: Int) = super.onMeasure(w, MeasureSpec.makeMeasureSpec(notesMaxH, MeasureSpec.AT_MOST)) }.apply {
        isVerticalScrollBarEnabled = true
        isFocusable = isTv
        if (isTv) {
            foreground = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
            setOnKeyListener { _, keyCode, event ->
                if (event.action != KeyEvent.ACTION_DOWN) return@setOnKeyListener false
                when (keyCode) {
                    KeyEvent.KEYCODE_DPAD_UP -> if (canScrollVertically(-1)) { smoothScrollBy(0, -dp(72)); true } else false
                    KeyEvent.KEYCODE_DPAD_DOWN -> if (canScrollVertically(1)) { smoothScrollBy(0, dp(72)); true } else false
                    KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> true
                    else -> false
                }
            }
        }
        addView(notesTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }
    card.addView(wrapScrollEdgeDividers(notesScroll, th.line).apply {
        background = cardBorderBg(th.bg, th.line, dp(14)); clipToOutline = true
    }, lp(b = dp(12)))
    val accentTint = android.content.res.ColorStateList.valueOf(th.accent)
    val progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply { max = 100; progressTintList = accentTint; indeterminateTintList = accentTint; progressBackgroundTintList = android.content.res.ColorStateList.valueOf(th.line) }
    val statusTv = txt("", 12f, th.text2) { setPadding(0, dp(4), 0, 0) }
    val progressBox = box { visibility = View.GONE; addView(progressBar, lp(h = dp(6))); addView(statusTv, lp()) }
    card.addView(progressBox, lp(b = dp(12)))
    lateinit var ignoreBtn: TextView; lateinit var primaryBtn: TextView
    fun onUi(block: () -> Unit) = main.post { if (dlgRef?.isShowing == true) block() }
    fun setStatus(msg: String, err: Boolean = false, indet: Boolean? = null, prog: Int? = null) { indet?.let { progressBar.isIndeterminate = it }; prog?.let { progressBar.progress = it }; statusTv.setTextColor(if (err) th.danger else th.text2); statusTv.text = msg }
    fun syncButtons() {
        ignoreBtn.isEnabled = !downloading; ignoreBtn.isFocusable = !downloading; ignoreBtn.alpha = if (downloading) 0.4f else 1f
        primaryBtn.text = when { !hasDirectApk -> tr("前往下载", "Open Download"); downloading -> tr("取消下载", "Cancel"); readyApkFile != null -> tr("立即安装", "Install Now"); else -> tr("下载并安装", "Download & Install") }
    }
    fun finishReady(file: File, msg: String) = main.post { downloading = false; readyApkFile = file; if (dlgRef?.isShowing == true) { setStatus(msg, indet = false, prog = 100); syncButtons() }; if (isUiAlive()) installDownloadedApk(file) }
    fun startApkDownload() {
        if (downloading) return; readyApkFile?.takeIf { it.isFile }?.let { installDownloadedApk(it); return }
        downloading = true; cancelFlag.set(false); progressBox.visibility = View.VISIBLE; setStatus(tr("正在连接下载…", "Connecting…"), indet = true, prog = 0); syncButtons()
        val dir = UpdateApkProvider.updatesDir(this); val fn = sanitizeApkFilename(info.assetName, info.latestVersion)
        val finalFile = File(dir, fn); val partFile = File(dir, "$fn.part"); val expectedSha = info.sha256.trim().removePrefix("sha256:").removePrefix("SHA256:").trim().lowercase(Locale.ROOT)
        runIo {
            try {
                if (finalFile.isFile && finalFile.length() > 0L && (if (expectedSha.isNotEmpty()) sha256OfFile(finalFile) == expectedSha else info.assetSize > 0L && finalFile.length() == info.assetSize)) { finishReady(finalFile, tr("安装包已就绪，正在调起安装器…", "APK ready, opening installer…")); return@runIo }
                dir.listFiles()?.filter { it.isFile && it.name != finalFile.name }?.forEach { runCatching { it.delete() } }; runCatching { partFile.delete() }
                val actualSha = downloadApkWithRedirects(info.downloadUrl, partFile, info.assetSize, cancelFlag) { dl, total ->
                    onUi { if (downloading) { val pct = if (total > 0L) ((dl * 100L) / total).toInt().coerceIn(0, 100) else null; setStatus(if (pct != null) tr("正在下载 $pct%（${formatUpdateBytes(dl)} / ${formatUpdateBytes(total)}）", "Downloading $pct% (${formatUpdateBytes(dl)} / ${formatUpdateBytes(total)})") else tr("正在下载 ${formatUpdateBytes(dl)}…", "Downloading ${formatUpdateBytes(dl)}…"), indet = total <= 0L, prog = pct) } }
                }
                if (cancelFlag.get()) { runCatching { partFile.delete() }; main.post { downloading = false; if (dlgRef?.isShowing == true) { progressBox.visibility = View.GONE; syncButtons() } }; return@runIo }
                if (expectedSha.isNotEmpty()) { onUi { setStatus(tr("正在校验 SHA-256…", "Verifying SHA-256…"), indet = true) }; if (!actualSha.equals(expectedSha, true)) { runCatching { partFile.delete() }; throw IOException(tr("安装包 SHA-256 校验失败，请重试或前往发布页下载", "APK SHA-256 verification failed. Retry or download from release page.")) } }
                runCatching { finalFile.delete() }; if (!partFile.renameTo(finalFile)) { partFile.copyTo(finalFile, overwrite = true); runCatching { partFile.delete() } }
                finishReady(finalFile, tr("校验完成，正在调起安装器…", "Verified, opening installer…"))
            } catch (e: Throwable) {
                runCatching { partFile.delete() }
                main.post { downloading = false; if (dlgRef?.isShowing != true) return@post; if (cancelFlag.get()) progressBox.visibility = View.GONE else setStatus(e.message?.takeIf { it.isNotBlank() } ?: tr("下载失败，请稍后重试", "Download failed, please try again"), err = true, indet = false, prog = 0); syncButtons() }
            }
        }
    }
    ignoreBtn = dialogPill(tr("忽略此版本", "Ignore"), th) { if (dlgRef?.isInteractive != true || downloading) return@dialogPill; userStore.setIgnoredUpdateVersion(info.latestVersion); updateHeaderBrand(); refreshAboutIfOpen(); dlgRef?.dismiss(); toast(tr("已忽略 $newVer", "Ignored $newVer")) }
    val releaseBtn = if (info.releaseUrl.isNotBlank()) dialogPill(tr("查看发布页", "Release Page"), th) { openExternalUrl(info.releaseUrl) } else null
    primaryBtn = dialogPill(if (hasDirectApk) tr("下载并安装", "Download & Install") else tr("前往下载", "Open Download"), th, primary = true) {
        if (!hasDirectApk) info.releaseUrl.trim().takeIf { it.isNotEmpty() }?.let { openExternalUrl(it) } ?: toast(tr("暂无可用下载链接", "No download URL available"), isError = true)
        else if (downloading) { cancelFlag.set(true); statusTv.text = tr("正在取消…", "Cancelling…") } else startApkDownload()
    }
    if (!isTv && resources.configuration.screenWidthDp < 440) {
        card.addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(0, dp(38), 1f)); releaseBtn?.let { addView(it, lp(0, dp(38), 1f, l = dp(8))) } }, lp(b = dp(8))); card.addView(primaryBtn, lp(h = dp(40)))
    } else card.addView(box(vertical = false) {
        gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8))); releaseBtn?.let { addView(it, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8))) }
        addView(View(this@showUpdateDialog), lp(0, 1, 1f)); addView(primaryBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)))
    }, lp())
    syncButtons(); dlgRef = showCardDialog(card, maxWidthDp = 500, canceledOnTouchOutside = false, initialFocus = primaryBtn, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false) { cancelFlag.set(true); if (updateDialog === dlgRef) updateDialog = null }; updateDialog = dlgRef
}
private fun downloadApkWithRedirects(downloadUrl: String, targetFile: File, expectedSize: Long, cancelFlag: AtomicBoolean, onProgress: (Long, Long) -> Unit): String {
    var currentUrl = downloadUrl.trim(); var conn: HttpURLConnection? = null; var wasHttps = false
    try {
        for (hops in 0..8) {
            if (cancelFlag.get()) return ""
            val url = URL(currentUrl)
            val proto = url.protocol.lowercase(Locale.ROOT)
            if (proto != "http" && proto != "https") throw IOException(tr("不支持的下载协议", "Unsupported download protocol"))
            if (wasHttps && proto != "https") throw IOException(tr("已阻止不安全的下载重定向", "Blocked insecure HTTPS-to-HTTP redirect"))
            if (proto == "https") wasHttps = true
            val c = (url.openConnection() as HttpURLConnection).apply { instanceFollowRedirects = false; connectTimeout = 15_000; readTimeout = 30_000; setRequestProperty("User-Agent", "Muziko-Android/${BuildConfig.VERSION_NAME}"); setRequestProperty("Accept", "application/vnd.android.package-archive, application/octet-stream, */*") }
            val code = c.responseCode
            if (code in intArrayOf(301, 302, 303, 307, 308)) { val loc = c.getHeaderField("Location")?.trim().orEmpty(); c.disconnect(); if (loc.isEmpty() || hops == 8) throw IOException(tr("下载重定向异常", "Too many download redirects")); currentUrl = URL(url, loc).toString(); continue }
            if (code !in 200..299) { c.disconnect(); throw IOException(tr("下载失败（HTTP $code）", "Download failed (HTTP $code)")) }
            conn = c; break
        }
        val active = conn ?: throw IOException(tr("下载重定向异常", "Too many download redirects"))
        val total = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) active.contentLengthLong else active.contentLength.toLong()).let { if (it > 0L) it else expectedSize.coerceAtLeast(0L) }
        val md = MessageDigest.getInstance("SHA-256"); val buf = ByteArray(16384); var dl = 0L; var lastMs = 0L
        active.inputStream.use { inp -> FileOutputStream(targetFile).use { out ->
            while (!cancelFlag.get()) {
                val n = inp.read(buf); if (n <= 0) break; out.write(buf, 0, n); md.update(buf, 0, n); dl += n
                val now = System.currentTimeMillis(); if (now - lastMs >= 100L || (total > 0L && dl >= total)) { lastMs = now; onProgress(dl, total) }
            }
            if (cancelFlag.get()) return ""; out.flush()
        } }
        if (dl <= 0L) throw IOException(tr("下载内容为空", "Downloaded file is empty"))
        return md.digest().toHex()
    } finally { conn?.disconnect() }
}

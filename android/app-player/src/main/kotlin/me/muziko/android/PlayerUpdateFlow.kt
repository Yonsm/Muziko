package me.muziko.android

import android.content.*
import android.content.res.ColorStateList
import android.graphics.*
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextUtils
import android.text.style.LeadingMarginSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.view.*
import android.widget.*
import java.io.*
import java.net.*
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

private const val UPDATE_PREF_LAST_CHECK_AT = "last_update_check_at"
private const val UPDATE_COOLDOWN_MS = 24L * 3600_000L
private const val UPDATE_STARTUP_DELAY_MS = 9_000L
private const val MAX_HTTP_REDIRECTS = 8
private val REDIRECT_CODES = intArrayOf(301, 302, 303, 307, 308)

private val MD_HEADING_RE = Regex("^#{1,6}\\s+(.+)$")
private val MD_BULLET_RE = Regex("^\\s*[-*+]\\s+(.+)$")
private val MD_ORDERED_RE = Regex("^\\s*(\\d+\\.)\\s+(.+)$")
private val MD_FULL_CHANGELOG_RE = Regex("(?i)\\bFull Changelog\\b")
private val MD_INLINE_RE = Regex("\\*\\*(.+?)\\*\\*|`([^`]+)`|\\[([^\\]]+)]\\((https?://[^)]+)\\)")

internal fun normalizeUpdateVersion(raw: String) = raw.trim().trimStart('v', 'V').trim()
internal fun displayUpdateVersion(raw: String) = normalizeUpdateVersion(raw).ifEmpty { "—" }
private fun normalizeSha256(raw: String) = raw.trim().removePrefix("sha256:").removePrefix("SHA256:").trim().lowercase(Locale.ROOT)
private fun bytesToHex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
private fun formatPublishedDate(raw: String) = raw.trim().let { if (it.length >= 10 && it[4] == '-' && it[7] == '-') it.substring(0, 10) else it }
private fun formatUpdateBytes(b: Long) = if (b <= 0L) "" else if (b < 1048576L) String.format(Locale.US, "%.0f KB", b / 1024.0) else String.format(Locale.US, "%.1f MB", b / 1048576.0)
private fun sanitizeApkFilename(rawName: String, ver: String): String {
    val base = rawName.trim().substringAfterLast('/').substringAfterLast('\\').replace(Regex("[^A-Za-z0-9._-]"), "_").trim('.')
    return if (base.isEmpty()) "muziko-${normalizeUpdateVersion(ver).ifEmpty { "latest" }}.apk" else if (base.endsWith(".apk", true)) base else "$base.apk"
}
private fun sha256OfFile(file: File): String {
    val md = MessageDigest.getInstance("SHA-256"); val buf = ByteArray(16 * 1024)
    FileInputStream(file).use { fis -> generateSequence { fis.read(buf).takeIf { it > 0 } }.forEach { md.update(buf, 0, it) } }
    return bytesToHex(md.digest())
}
private fun lp(w: Int = ViewGroup.LayoutParams.MATCH_PARENT, h: Int = ViewGroup.LayoutParams.WRAP_CONTENT, wt: Float = 0f, l: Int = 0, r: Int = 0, b: Int = 0) =
    LinearLayout.LayoutParams(w, h, wt).apply { leftMargin = l; rightMargin = r; bottomMargin = b }
private fun PlayerActivity.txt(t: CharSequence = "", sz: Float = 13f, color: Int, mono: Boolean = false, bold: Boolean = false, init: TextView.() -> Unit = {}) =
    TextView(this).apply { text = t; textSize = sz; setTextColor(color); if (mono) typeface = if (bold) Typeface.create(Typeface.MONOSPACE, Typeface.BOLD) else Typeface.MONOSPACE; init() }
private fun PlayerActivity.renderReleaseNotesMarkdown(raw: String): CharSequence {
    val sb = SpannableStringBuilder(); val firstIndent = dp(6); val restIndent = dp(16)
    fun appendInline(text: String) {
        var pos = 0
        for (m in MD_INLINE_RE.findAll(text)) {
            if (m.range.first > pos) sb.append(text, pos, m.range.first)
            val s = sb.length; val bold = m.groups[1]?.value; val code = m.groups[2]?.value; val linkLabel = m.groups[3]?.value
            when {
                bold != null -> { sb.append(bold); sb.setSpan(StyleSpan(Typeface.BOLD), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
                code != null -> { sb.append(code); sb.setSpan(TypefaceSpan("monospace"), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE); sb.setSpan(RelativeSizeSpan(0.92f), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
                linkLabel != null -> sb.append(linkLabel)
            }
            pos = m.range.last + 1
        }
        if (pos < text.length) sb.append(text, pos, text.length)
    }
    val normalized = raw.replace("\r\n", "\n").replace(MD_FULL_CHANGELOG_RE, tr("完整变更记录", "Full Changelog")).trim()
    for (rawLine in normalized.lines()) {
        val line = rawLine.trimEnd()
        if (line.isBlank()) { if (sb.isNotEmpty() && !sb.endsWith("\n\n")) sb.append(if (sb.endsWith("\n")) "\n" else "\n\n"); continue }
        if (sb.isNotEmpty() && !sb.endsWith("\n")) sb.append('\n')
        val h = MD_HEADING_RE.matchEntire(line.trimStart())
        val b = if (h == null) MD_BULLET_RE.matchEntire(line) else null
        val o = if (h == null && b == null) MD_ORDERED_RE.matchEntire(line) else null
        when {
            h != null -> { if (sb.isNotEmpty() && !sb.endsWith("\n\n")) sb.append('\n'); val s = sb.length; appendInline(h.groupValues[1].trim()); sb.setSpan(StyleSpan(Typeface.BOLD), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE); sb.setSpan(RelativeSizeSpan(1.08f), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
            b != null -> { val s = sb.length; sb.append("• "); appendInline(b.groupValues[1].trim()); sb.setSpan(LeadingMarginSpan.Standard(firstIndent, restIndent), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
            o != null -> { val s = sb.length; sb.append("${o.groupValues[1]} "); appendInline(o.groupValues[2].trim()); sb.setSpan(LeadingMarginSpan.Standard(firstIndent, restIndent), s, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
            else -> appendInline(line.trim())
        }
    }
    return sb
}
private fun PlayerActivity.box(vertical: Boolean = true, bg: Drawable? = null, padH: Int = 0, padV: Int = 0, init: LinearLayout.() -> Unit = {}) =
    LinearLayout(this).apply { orientation = if (vertical) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL; bg?.let { background = it }; if (padH > 0 || padV > 0) setPadding(padH, padV, padH, padV); init() }
private fun PlayerActivity.refreshAboutIfOpen() { if (aboutDialog?.isShowing == true) showAboutDialog(animate = false) }
private fun PlayerActivity.applyUpdateResult(info: UpdateInfo) {
    getSharedPreferences("muziko_ui", Context.MODE_PRIVATE).edit().putLong(UPDATE_PREF_LAST_CHECK_AT, System.currentTimeMillis()).apply()
    latestUpdateInfo = info; updateHeaderActions(); refreshAboutIfOpen()
}

internal fun PlayerActivity.hasVisibleUpdateBadge(): Boolean {
    val info = latestUpdateInfo ?: return false; val latest = normalizeUpdateVersion(info.latestVersion)
    if (!info.hasUpdate || latest.isEmpty()) return false
    val ignored = normalizeUpdateVersion(userStore.getIgnoredUpdateVersion())
    return ignored.isEmpty() || !ignored.equals(latest, true)
}

internal fun PlayerActivity.scheduleAutoUpdateCheck() {
    if (autoUpdateScheduled || !isUiAlive()) return; autoUpdateScheduled = true
    if (!userStore.getAutoCheckUpdate()) return
    val lastAt = getSharedPreferences("muziko_ui", Context.MODE_PRIVATE).getLong(UPDATE_PREF_LAST_CHECK_AT, 0L)
    if (lastAt > 0L && System.currentTimeMillis() - lastAt < UPDATE_COOLDOWN_MS) return
    main.postDelayed({
        if (!isUiAlive() || !userStore.getAutoCheckUpdate() || updateChecking) return@postDelayed
        runIo { val info = runCatching { client.checkUpdate(force = false) }.getOrNull() ?: return@runIo; main.post { if (isUiAlive()) applyUpdateResult(info) } }
    }, UPDATE_STARTUP_DELAY_MS)
}

internal fun PlayerActivity.checkForUpdatesManual() {
    if (updateChecking) return; updateChecking = true; refreshAboutIfOpen()
    runIo {
        val result = runCatching { client.checkUpdate(force = true) }
        main.post {
            updateChecking = false; if (!isUiAlive()) return@post
            result.onSuccess { info ->
                applyUpdateResult(info)
                if (info.hasUpdate && normalizeUpdateVersion(info.latestVersion).isNotEmpty()) showUpdateDialog(info)
                else displayUpdateVersion(info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME }).let { toast(tr("当前已是最新版本（$it）", "You're up to date ($it)")) }
            }.onFailure { err -> refreshAboutIfOpen(); toast(err.message?.takeIf { it.isNotBlank() } ?: tr("检查更新失败", "Update check failed"), isError = true) }
        }
    }
}

internal fun PlayerActivity.installDownloadedApk(apkFile: File): Boolean {
    if (!apkFile.isFile) { toast(tr("安装包文件不存在，请重新下载", "APK file not found, please download again"), isError = true); return false }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
        pendingInstallApkFile = apkFile
        toast(tr("请先允许安装未知应用，返回后将自动继续安装", "Allow installing unknown apps, then return to continue"), persist = false)
        val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (runCatching { startActivity(intent); true }.getOrDefault(false)) return false
        pendingInstallApkFile = null // 部分 Android TV 固件不支持该设置页，回退直接拉起系统安装器
    }
    val uri = UpdateApkProvider.uriForFile(this, apkFile); val flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
    val launched = runCatching { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, UpdateApkProvider.APK_MIME_TYPE).addFlags(flags)); true }.getOrElse {
        @Suppress("DEPRECATION")
        runCatching { startActivity(Intent(Intent.ACTION_INSTALL_PACKAGE, uri).addFlags(flags).putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)); true }.getOrDefault(false)
    }
    if (!launched) toast(tr("无法调起系统安装器，请手动前往发布页下载", "Cannot open system installer — please download from release page"), isError = true)
    return launched
}

internal fun PlayerActivity.showUpdateDialog(info: UpdateInfo) {
    val th = currentTheme; updateDialog?.dismissImmediate()
    val hasDirectApk = info.downloadUrl.isNotBlank(); val curVer = displayUpdateVersion(info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME }); val newVer = displayUpdateVersion(info.latestVersion)
    var downloading = false; var readyApkFile: File? = null; val cancelFlag = AtomicBoolean(false); var dlgRef: MuzikoCardDialog? = null
    val card = box(bg = cardBorderBg(th.card, th.line, dp(22))) { setPadding(dp(20), dp(16), dp(20), dp(18)) }
    card.addView(dialogHeader(tr("发现新版本", "Update Available"), th, bottomPadDp = 10) { cancelFlag.set(true); dlgRef?.dismiss() })
    card.addView(box(bg = cardBorderBg(th.bg, th.line, dp(14)), padH = dp(14), padV = dp(12)) {
        addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(txt(curVer, 14f, th.text2, mono = true)); addView(txt("  →  ", 14f, th.text3)); addView(txt(newVer, 15.5f, th.accent, mono = true, bold = true)) })
        listOf(formatPublishedDate(info.publishedAt), formatUpdateBytes(info.assetSize), info.assetName.trim()).filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() }?.let {
            addView(txt(it.joinToString(" · "), 12f, th.text3) { maxLines = 2; ellipsize = TextUtils.TruncateAt.END; setPadding(0, dp(4), 0, 0) })
        }
    }, lp(b = dp(12)))
    val notesText = info.releaseNotes.trim().let { if (it.isEmpty()) tr("暂无更新日志", "No release notes available.") else renderReleaseNotesMarkdown(it) }
    val notesTv = txt(notesText, 13f, th.text) {
        setLineSpacing(dp(3).toFloat(), 1f); isFocusable = isTv; setPadding(dp(12), dp(10), dp(12), dp(10))
        if (isTv) background = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
    }
    val notesMaxH = dp(if (isTv) 240 else 210)
    card.addView(object : ScrollView(this) {
        override fun onMeasure(w: Int, h: Int) = super.onMeasure(w, MeasureSpec.makeMeasureSpec(notesMaxH, MeasureSpec.AT_MOST))
    }.apply { isVerticalScrollBarEnabled = true; isFocusable = false; background = cardBorderBg(th.bg, th.line, dp(14)); addView(notesTv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)) }, lp(b = dp(12)))
    val progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
        max = 100; progressTintList = ColorStateList.valueOf(th.accent); indeterminateTintList = ColorStateList.valueOf(th.accent); progressBackgroundTintList = ColorStateList.valueOf(th.line)
    }
    val statusTv = txt("", 12f, th.text2) { setPadding(0, dp(4), 0, 0) }
    val progressBox = box { visibility = View.GONE; addView(progressBar, lp(h = dp(6))); addView(statusTv, lp()) }
    card.addView(progressBox, lp(b = dp(12)))

    lateinit var ignoreBtn: TextView; lateinit var primaryBtn: TextView
    fun syncButtons() {
        ignoreBtn.isEnabled = !downloading; ignoreBtn.isFocusable = !downloading; ignoreBtn.alpha = if (downloading) 0.4f else 1f
        primaryBtn.text = when { !hasDirectApk -> tr("前往下载", "Open Download"); downloading -> tr("取消下载", "Cancel"); readyApkFile != null -> tr("立即安装", "Install Now"); else -> tr("下载并安装", "Download & Install") }
    }
    fun finishReady(file: File, msg: String) = main.post {
        downloading = false; readyApkFile = file
        if (dlgRef?.isShowing == true) { progressBar.isIndeterminate = false; progressBar.progress = 100; statusTv.setTextColor(th.text2); statusTv.text = msg; syncButtons() }
        if (isUiAlive()) installDownloadedApk(file)
    }
    fun startApkDownload() {
        if (downloading) return
        readyApkFile?.takeIf { it.isFile }?.let { installDownloadedApk(it); return }
        downloading = true; cancelFlag.set(false); progressBox.visibility = View.VISIBLE; progressBar.isIndeterminate = true; progressBar.progress = 0
        statusTv.setTextColor(th.text2); statusTv.text = tr("正在连接下载…", "Connecting…"); syncButtons()
        val updatesDir = UpdateApkProvider.updatesDir(this); val fileName = sanitizeApkFilename(info.assetName, info.latestVersion)
        val finalFile = File(updatesDir, fileName); val partFile = File(updatesDir, "$fileName.part"); val expectedSha = normalizeSha256(info.sha256)
        runIo {
            try {
                if (finalFile.isFile && finalFile.length() > 0L && (if (expectedSha.isNotEmpty()) sha256OfFile(finalFile) == expectedSha else info.assetSize > 0L && finalFile.length() == info.assetSize)) {
                    finishReady(finalFile, tr("安装包已就绪，正在调起安装器…", "APK ready, opening installer…")); return@runIo
                }
                updatesDir.listFiles()?.filter { it.isFile && it.name != finalFile.name }?.forEach { runCatching { it.delete() } }
                if (partFile.exists()) runCatching { partFile.delete() }
                val actualSha = downloadApkWithRedirects(info.downloadUrl, partFile, info.assetSize, cancelFlag) { dl, total ->
                    main.post {
                        if (dlgRef?.isShowing != true || !downloading) return@post
                        progressBar.isIndeterminate = total <= 0L
                        statusTv.text = if (total > 0L) {
                            val pct = ((dl * 100L) / total).toInt().coerceIn(0, 100); progressBar.progress = pct
                            tr("正在下载 $pct%（${formatUpdateBytes(dl)} / ${formatUpdateBytes(total)}）", "Downloading $pct% (${formatUpdateBytes(dl)} / ${formatUpdateBytes(total)})")
                        } else tr("正在下载 ${formatUpdateBytes(dl)}…", "Downloading ${formatUpdateBytes(dl)}…")
                    }
                }
                if (cancelFlag.get()) { runCatching { partFile.delete() }; main.post { downloading = false; if (dlgRef?.isShowing == true) { progressBox.visibility = View.GONE; syncButtons() } }; return@runIo }
                if (expectedSha.isNotEmpty()) {
                    main.post { if (dlgRef?.isShowing == true) { progressBar.isIndeterminate = true; statusTv.text = tr("正在校验 SHA-256…", "Verifying SHA-256…") } }
                    if (!actualSha.equals(expectedSha, true)) { runCatching { partFile.delete() }; throw IOException(tr("安装包 SHA-256 校验失败，请重试或前往发布页下载", "APK SHA-256 verification failed. Retry or download from release page.")) }
                }
                if (finalFile.exists()) runCatching { finalFile.delete() }
                if (!partFile.renameTo(finalFile)) { partFile.copyTo(finalFile, overwrite = true); runCatching { partFile.delete() } }
                finishReady(finalFile, tr("校验完成，正在调起安装器…", "Verified, opening installer…"))
            } catch (e: Throwable) {
                runCatching { partFile.delete() }
                main.post {
                    downloading = false; if (dlgRef?.isShowing != true) return@post
                    if (cancelFlag.get()) progressBox.visibility = View.GONE
                    else { progressBar.isIndeterminate = false; progressBar.progress = 0; statusTv.setTextColor(th.danger); statusTv.text = e.message?.takeIf { it.isNotBlank() } ?: tr("下载失败，请稍后重试", "Download failed, please try again") }
                    syncButtons()
                }
            }
        }
    }

    ignoreBtn = dialogPill(tr("忽略此版本", "Ignore"), th) {
        if (downloading) return@dialogPill
        userStore.setIgnoredUpdateVersion(info.latestVersion); updateHeaderActions(); refreshAboutIfOpen()
        toast(tr("已忽略 $newVer", "Ignored $newVer")); dlgRef?.dismiss()
    }
    val releaseBtn = if (info.releaseUrl.isNotBlank()) dialogPill(tr("查看发布页", "Release Page"), th) { openExternalUrl(info.releaseUrl) } else null
    primaryBtn = dialogPill(if (hasDirectApk) tr("下载并安装", "Download & Install") else tr("前往下载", "Open Download"), th, primary = true) {
        if (!hasDirectApk) info.releaseUrl.trim().takeIf { it.isNotEmpty() }?.let { openExternalUrl(it) } ?: toast(tr("暂无可用下载链接", "No download URL available"), isError = true)
        else if (downloading) { cancelFlag.set(true); statusTv.text = tr("正在取消…", "Cancelling…") } else startApkDownload()
    }
    if (!isTv && resources.configuration.screenWidthDp < 440) {
        card.addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(0, dp(38), 1f)); releaseBtn?.let { addView(it, lp(0, dp(38), 1f, l = dp(8))) } }, lp(b = dp(8)))
        card.addView(primaryBtn, lp(h = dp(40)))
    } else card.addView(box(vertical = false) {
        gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8)))
        releaseBtn?.let { addView(it, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8))) }
        addView(View(this@showUpdateDialog), lp(0, 1, 1f)); addView(primaryBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)))
    }, lp())
    syncButtons()
    val dlg = showCardDialog(card, maxWidthDp = 500, canceledOnTouchOutside = false, initialFocus = primaryBtn, fullScreen = false, sheetBgColor = th.card, autoFocusEmptyInput = false) {
        cancelFlag.set(true); if (updateDialog === dlgRef) updateDialog = null
    }
    dlgRef = dlg; updateDialog = dlg
}

private fun downloadApkWithRedirects(downloadUrl: String, targetFile: File, expectedSize: Long, cancelFlag: AtomicBoolean, onProgress: (Long, Long) -> Unit): String {
    var currentUrl = downloadUrl.trim(); var conn: HttpURLConnection? = null
    try {
        for (hops in 0..MAX_HTTP_REDIRECTS) {
            if (cancelFlag.get()) return ""
            val url = URL(currentUrl)
            val c = (url.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false; connectTimeout = 15_000; readTimeout = 30_000
                setRequestProperty("User-Agent", "Muziko-Android/${BuildConfig.VERSION_NAME}")
                setRequestProperty("Accept", "application/vnd.android.package-archive, application/octet-stream, */*")
            }
            val code = c.responseCode
            if (code in REDIRECT_CODES) {
                val loc = c.getHeaderField("Location")?.trim().orEmpty(); c.disconnect()
                if (loc.isEmpty() || hops == MAX_HTTP_REDIRECTS) throw IOException(tr("下载重定向异常", "Too many download redirects"))
                currentUrl = URL(url, loc).toString(); continue
            }
            if (code !in 200..299) { c.disconnect(); throw IOException(tr("下载失败（HTTP $code）", "Download failed (HTTP $code)")) }
            conn = c; break
        }
        val active = conn ?: throw IOException(tr("下载重定向异常", "Too many download redirects"))
        val len = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) active.contentLengthLong else active.contentLength.toLong()
        val total = if (len > 0L) len else expectedSize.coerceAtLeast(0L)
        val md = MessageDigest.getInstance("SHA-256"); val buf = ByteArray(16 * 1024); var dl = 0L; var lastMs = 0L
        active.inputStream.use { inp -> FileOutputStream(targetFile).use { out ->
            while (!cancelFlag.get()) {
                val n = inp.read(buf); if (n <= 0) break
                out.write(buf, 0, n); md.update(buf, 0, n); dl += n
                val now = System.currentTimeMillis()
                if (now - lastMs >= 100L || (total > 0L && dl >= total)) { lastMs = now; onProgress(dl, total) }
            }
            if (cancelFlag.get()) return ""; out.flush()
        } }
        if (dl <= 0L) throw IOException(tr("下载内容为空", "Downloaded file is empty"))
        return bytesToHex(md.digest())
    } finally { conn?.disconnect() }
}

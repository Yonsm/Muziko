package me.muziko.android

import android.content.*
import android.graphics.*
import android.os.Build
import android.text.*
import android.text.style.*
import android.view.*
import android.widget.*
import java.io.*
import java.util.Locale

private const val UPDATE_PREF_LAST_CHECK_AT = "last_update_check_at"
private const val UPDATE_PREF_LAST_VERSION = "last_launched_app_version"
private val MD_LINE_RE = Regex("^\\s*(?:#{1,6}\\s+(.+)|[-*+]\\s+(.+)|(\\d+\\.)\\s+(.+))$")
private val MD_INLINE_RE = Regex("\\*\\*(.+?)\\*\\*|`([^`]+)`|\\[([^\\]]+)]\\((https?://[^)]+)\\)|(https?://[^\\s<>()]+)")
private val MD_FULL_CHANGELOG_RE = Regex("(?i)\\bFull Changelog\\b")

private fun formatUpdateBytes(b: Long) = if (b <= 0L) "" else if (b < 1048576L) "%.0f KB".format(Locale.US, b / 1024.0) else "%.1f MB".format(Locale.US, b / 1048576.0)
private fun sanitizeApkFilename(rawName: String, ver: String) = rawName.trim().substringAfterLast('/').substringAfterLast('\\').replace(Regex("[^A-Za-z0-9._-]"), "_").trim('.').let { if (it.isEmpty()) "muziko-${ver.trim().ifEmpty { "latest" }}.apk" else if (it.endsWith(".apk", true)) it else "$it.apk" }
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
private fun PlayerActivity.cleanupStaleUpdateApks() {
    val prefs = uiPrefs(); val curVer = BuildConfig.VERSION_NAME.trim()
    val versionChanged = prefs.getString(UPDATE_PREF_LAST_VERSION, "").orEmpty().trim() != curVer
    if (versionChanged) prefs.edit().putString(UPDATE_PREF_LAST_VERSION, curVer).apply()
    val dir = File(applicationContext.cacheDir, UpdateApkProvider.UPDATES_DIR_NAME)
    runIo {
        if (!dir.isDirectory) return@runIo
        val cutoff = System.currentTimeMillis() - 7L * 86_400_000L
        dir.listFiles()?.forEach { f ->
            if (f.isFile && (versionChanged || f.name.endsWith(".part") || f.lastModified() < cutoff)) runCatching { f.delete() }
        }
    }
}
internal fun PlayerActivity.scheduleAutoUpdateCheck() {
    if (autoUpdateScheduled || !isUiAlive()) return; autoUpdateScheduled = true
    cleanupStaleUpdateApks()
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
    val dlPath = info.downloadUrl.trim().substringBefore('?').substringBefore('#')
    val hasDirectApk = info.downloadUrl.isNotBlank() && (
        info.assetName.trim().endsWith(".apk", ignoreCase = true) ||
            dlPath.endsWith(".apk", ignoreCase = true)
    )
    val curVer = info.currentVersion.ifEmpty { BuildConfig.VERSION_NAME }.ifEmpty { "—" }; val newVer = info.latestVersion.ifEmpty { "—" }
    var downloading = false; var readyApkFile: File? = null; var dlgRef: MuzikoCardDialog? = null
    val card = box(bg = if (!isTv) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))) { setPadding(dp(20), dp(16), dp(20), dp(18)) }
    val header = dialogHeader(tr("发现新版本", "Update Available"), th, bottomPadDp = 10) { if (!downloading) dlgRef?.dismiss() }
    val closeBtn = header.collectFocusables().firstOrNull()
    card.addView(header)
    card.addView(box(bg = cardBorderBg(th.bg, th.line, dp(14)), padH = dp(14), padV = dp(12)) {
        addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(txt(curVer, 14f, th.text2, mono = true)); addView(txt("  →  ", 14f, th.text3)); addView(txt(newVer, 15.5f, th.accent, mono = true, bold = true)) })
        val pubDate = info.publishedAt.trim().let { if (it.length >= 10 && it[4] == '-' && it[7] == '-') it.substring(0, 10) else it }
        listOf(pubDate, formatUpdateBytes(info.assetSize), info.assetName.trim()).filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() }?.let { addView(txt(it.joinToString(" · "), 12f, th.text3) { maxLines = 2; ellipsize = TextUtils.TruncateAt.END; setPadding(0, dp(4), 0, 0) }) }
    }, lp(b = dp(12)))
    lateinit var ignoreBtn: TextView; lateinit var primaryBtn: TextView
    val notesTv = txt(info.releaseNotes.trim().let { if (it.isEmpty()) tr("暂无更新说明", "No release notes") else renderReleaseNotesMarkdown(it) }, 13f, th.text) { setLineSpacing(dp(3).toFloat(), 1f); isFocusable = false; if (!isTv) { linksClickable = true; movementMethod = android.text.method.LinkMovementMethod.getInstance() }; setPadding(dp(12), dp(10), dp(12), dp(10)) }
    val notesMaxH = (resources.displayMetrics.heightPixels * 0.42f).toInt().coerceIn(dp(160), dp(360))
    val notesScroll = object : ScrollView(this) { override fun onMeasure(w: Int, h: Int) = super.onMeasure(w, MeasureSpec.makeMeasureSpec(notesMaxH, MeasureSpec.AT_MOST)) }.apply {
        isVerticalScrollBarEnabled = true
        isFocusable = isTv
        if (isTv) {
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
            foreground = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
            setOnKeyListener { _, keyCode, event ->
                if (event.action != KeyEvent.ACTION_DOWN) return@setOnKeyListener false
                val step = maxOf(dp(140), (height * 2) / 3)
                when (keyCode) {
                    KeyEvent.KEYCODE_DPAD_UP -> if (canScrollVertically(-1)) { smoothScrollBy(0, -step); true } else { closeBtn?.requestFocus(); true }
                    KeyEvent.KEYCODE_DPAD_DOWN -> if (canScrollVertically(1)) { smoothScrollBy(0, step); true } else { primaryBtn.requestFocus(); true }
                    KeyEvent.KEYCODE_DPAD_LEFT -> { ignoreBtn.requestFocus(); true }
                    KeyEvent.KEYCODE_DPAD_RIGHT -> { primaryBtn.requestFocus(); true }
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
    val progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply { isIndeterminate = true; indeterminateTintList = accentTint; progressBackgroundTintList = android.content.res.ColorStateList.valueOf(th.line) }
    val statusTv = txt("", 12f, th.text2) { setPadding(0, dp(4), 0, 0) }
    val progressBox = box { visibility = View.GONE; addView(progressBar, lp(h = dp(6))); addView(statusTv, lp()) }
    card.addView(progressBox, lp(b = dp(12)))
    fun setStatus(msg: String, err: Boolean = false, busy: Boolean = false) { progressBar.visibility = if (busy) View.VISIBLE else View.GONE; statusTv.setTextColor(if (err) th.danger else th.text2); statusTv.text = msg }
    fun syncButtons() {
        dlgRef?.setCancelable(!downloading)
        ignoreBtn.isEnabled = !downloading; ignoreBtn.isFocusable = !downloading; ignoreBtn.alpha = if (downloading) 0.4f else 1f
        primaryBtn.isEnabled = !downloading; primaryBtn.isFocusable = !downloading; primaryBtn.alpha = if (downloading) 0.6f else 1f
        primaryBtn.text = when { !hasDirectApk -> tr("前往下载", "Download"); downloading -> tr("正在更新…", "Updating…"); readyApkFile != null -> tr("立即安装", "Install Now"); else -> tr("下载并安装", "Download & Install") }
    }
    fun startApkDownload() {
        if (downloading) return; readyApkFile?.takeIf { it.isFile }?.let { installDownloadedApk(it); return }
        downloading = true; progressBox.visibility = View.VISIBLE; setStatus(tr("正在下载并校验更新…", "Downloading and verifying update…"), busy = true); syncButtons()
        val dir = UpdateApkProvider.updatesDir(this); val finalFile = File(dir, sanitizeApkFilename(info.assetName, info.latestVersion))
        runIo {
            try {
                dir.listFiles()?.filter { it.isFile && it.name != finalFile.name }?.forEach { runCatching { it.delete() } }
                client.downloadUpdate(info.downloadUrl, finalFile.absolutePath, info.sha256)
                main.post { downloading = false; readyApkFile = finalFile; if (dlgRef?.isShowing == true) { setStatus(tr("校验完成，正在调起安装器…", "Verified, opening installer…")); syncButtons() }; if (isUiAlive()) installDownloadedApk(finalFile) }
            } catch (e: Throwable) {
                main.post { downloading = false; if (dlgRef?.isShowing == true) { setStatus(e.message?.takeIf { it.isNotBlank() } ?: tr("下载失败，请稍后重试", "Download failed, please try again"), err = true); syncButtons() } }
            }
        }
    }
    ignoreBtn = dialogPill(tr("忽略此版本", "Ignore"), th) { if (dlgRef?.isInteractive != true || downloading) return@dialogPill; userStore.setIgnoredUpdateVersion(info.latestVersion); updateHeaderBrand(); refreshAboutIfOpen(); dlgRef?.dismiss(); toast(tr("已忽略 $newVer", "Ignored $newVer")) }
    val releaseBtn = if (info.releaseUrl.isNotBlank()) dialogPill(tr("查看发布页", "Release Page"), th) { openExternalUrl(info.releaseUrl) } else null
    primaryBtn = dialogPill(if (hasDirectApk) tr("下载并安装", "Download & Install") else tr("前往下载", "Download"), th, primary = true) {
        if (!hasDirectApk) openExternalUrl("https://muziko.me/#download")
        else startApkDownload()
    }
    if (!isTv && resources.configuration.screenWidthDp < 440) {
        card.addView(box(vertical = false) { gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(0, dp(38), 1f)); releaseBtn?.let { addView(it, lp(0, dp(38), 1f, l = dp(8))) } }, lp(b = dp(8))); card.addView(primaryBtn, lp(h = dp(40)))
    } else card.addView(box(vertical = false) {
        gravity = Gravity.CENTER_VERTICAL; addView(ignoreBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8))); releaseBtn?.let { addView(it, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38), r = dp(8))) }
        addView(View(this@showUpdateDialog), lp(0, 1, 1f)); addView(primaryBtn, lp(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)))
    }, lp())
    if (isTv) {
        val closeId = closeBtn?.let { if (it.id == View.NO_ID) it.id = View.generateViewId(); it.id } ?: View.NO_ID
        notesScroll.id = View.generateViewId()
        ignoreBtn.id = View.generateViewId()
        releaseBtn?.id = View.generateViewId()
        primaryBtn.id = View.generateViewId()
        closeBtn?.apply { nextFocusDownId = notesScroll.id; nextFocusUpId = closeId; nextFocusLeftId = closeId; nextFocusRightId = closeId }
        val leftOfPrimary = releaseBtn?.id ?: ignoreBtn.id
        val rightOfIgnore = releaseBtn?.id ?: primaryBtn.id
        ignoreBtn.apply { nextFocusUpId = notesScroll.id; nextFocusDownId = id; nextFocusLeftId = id; nextFocusRightId = rightOfIgnore }
        releaseBtn?.apply { nextFocusUpId = notesScroll.id; nextFocusDownId = id; nextFocusLeftId = ignoreBtn.id; nextFocusRightId = primaryBtn.id }
        primaryBtn.apply { nextFocusUpId = notesScroll.id; nextFocusDownId = id; nextFocusLeftId = leftOfPrimary; nextFocusRightId = id }
    }
    syncButtons(); dlgRef = showCardDialog(card, maxWidthDp = 500, canceledOnTouchOutside = false, initialFocus = primaryBtn, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false) { if (updateDialog === dlgRef) updateDialog = null }; updateDialog = dlgRef
}

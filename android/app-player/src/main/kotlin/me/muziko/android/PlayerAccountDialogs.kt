package me.muziko.android

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.animation.AccelerateDecelerateInterpolator
import android.view.inputmethod.InputMethodManager
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import me.muziko.core.MuzikoConfig
import java.util.concurrent.Callable
import java.util.concurrent.TimeUnit

internal fun Context.wrapScrollEdgeDividers(scrollView: View, lineColor: Int): FrameLayout {
    val topLine = View(this).apply { setBackgroundColor(lineColor); alpha = 0f }
    val botLine = View(this).apply { setBackgroundColor(lineColor); alpha = 0f }
    val wrap = FrameLayout(this).apply {
        tag = topLine to botLine
        addView(scrollView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(topLine, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1, Gravity.TOP))
        addView(botLine, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1, Gravity.BOTTOM))
    }
    val sync = {
        val vis = scrollView.visibility == View.VISIBLE
        val ta = if (vis && scrollView.canScrollVertically(-1)) 1f else 0f
        val ba = if (vis && scrollView.canScrollVertically(1)) 1f else 0f
        if (topLine.alpha != ta) topLine.alpha = ta
        if (botLine.alpha != ba) botLine.alpha = ba
    }
    scrollView.viewTreeObserver.addOnScrollChangedListener { sync() }
    scrollView.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> sync() }
    if (scrollView is ViewGroup && scrollView.childCount > 0) {
        scrollView.getChildAt(0).addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> sync() }
    }
    scrollView.post { sync() }
    return wrap
}

internal fun FrameLayout.updateScrollEdgeColor(lineColor: Int) {
    val pair = tag as? Pair<*, *> ?: return
    (pair.first as? View)?.setBackgroundColor(lineColor)
    (pair.second as? View)?.setBackgroundColor(lineColor)
}

private fun PlayerActivity.applyRemoteServer(url: String, onDone: ((String?) -> Unit)? = null) {
    val trimmed = url.trim()
    fun norm(s: String): String {
        val t = s.trim().trimEnd('/')
        return if (t.isEmpty()) "" else (if (t.contains("://")) t else "http://$t").lowercase()
    }
    val cur = if (features.isRemote) norm(features.remoteUrl) else ""
    if (norm(trimmed) == cur) { onDone?.invoke(null); return }
    beginBootConnect()
    val refreshAbout = aboutDialog?.isShowing == true
    runIo {
        try {
            client.setRemote(trimmed)
            val freshAbout = if (refreshAbout) {
                runCatching {
                    val fut = io.submit(Callable { fetchAboutRowsJson() })
                    try {
                        fut.get(2000L, TimeUnit.MILLISECONDS)
                    } catch (_: Throwable) {
                        fut.cancel(true)
                        null
                    }
                }.getOrNull()
            } else null
            main.post {
                if (!isUiAlive()) return@post
                rawLocalTracks.clear(); localTracks.clear(); localDirs = emptyList(); localDirCounts = emptyMap(); localTotal = 0; selectedLocalDir = ""
                boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); onlineSearchMode = false; boardError = null
                podcastFeeds = emptyList(); podcastListFeeds = emptyList(); podcastSearchResults = emptyList(); loadingPodcastUrl = null; podcastSearchMode = false; podcastError = null
                radios = emptyList(); radioPublicStations = emptyList(); radioSearchMode = false; radioSearchResults = emptyList(); vips = emptyList()
                connectAndLoad()
                if (aboutDialog?.isShowing == true) showAboutDialog(animate = false, preloadedAbout = freshAbout, aboutReady = true)
                toast(if (trimmed.isNotEmpty()) tr("已连接远程服务", "Connected to remote server") else tr("已切回内置核心", "Switched to built-in core"))
                onDone?.invoke(null)
            }
        } catch (e: Throwable) {
            main.post {
                endBootConnect()
                onDone?.invoke(e.message ?: tr("连接失败", "Connection failed"))
            }
        }
    }
}

private fun PlayerActivity.showRemoteServerDialog() {
    showInputDialog(
        title = tr("切换核心服务", "Switch Core Service"),
        message = tr("输入远程服务地址；留空切回内置核心", "Enter remote server URL; leave blank for built-in core"),
        hint = "[http://]host:port[/token]",
        initial = features.remoteUrl,
        confirmText = tr("连接远程", "Connect Remote"),
        confirmTextForInput = { raw ->
            if (raw.trim().isEmpty()) tr("使用内置", "Use Built-in") else tr("连接远程", "Connect Remote")
        },
        singleLine = true,
        allowEmpty = true,
        onAsyncSubmit = { input, done ->
            applyRemoteServer(input) { err -> done(err) }
        }
    )
}

private var aboutOpening = false
private var sourcesOpening = false

private fun fetchAboutRowsJson(): org.json.JSONArray? = runCatching {
    EmbeddedCore.invoke("about", org.json.JSONObject().put("lang", MuzikoL10n.langCode)).optJSONArray("rows")
}.getOrNull()

internal fun PlayerActivity.showAboutDialog(animate: Boolean = true, preloadedAbout: org.json.JSONArray? = null, aboutReady: Boolean = false) {
    val existing = aboutDialog?.takeIf { it.isShowing }
    if (!aboutReady && existing == null) {
        if (aboutOpening) return
        aboutOpening = true
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        val done: (org.json.JSONArray?) -> Unit = { rows ->
            if (finished.compareAndSet(false, true)) {
                main.post {
                    aboutOpening = false
                    if (isUiAlive()) showAboutDialog(animate = animate, preloadedAbout = rows, aboutReady = true)
                }
            }
        }
        val timer = Runnable { done(null) }
        main.postDelayed(timer, 2000L)
        runIo {
            val arr = fetchAboutRowsJson()
            main.removeCallbacks(timer)
            done(arr)
        }
        return
    }
    val aboutRows = if (aboutReady) preloadedAbout else (existing?.currentContent?.tag as? org.json.JSONArray)
    val th = currentTheme
    var dialogRef: MuzikoCardDialog? = existing
    val card = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; background = sheetCardBg(th); setPadding(dp(18), dp(16), dp(18), dp(16)) }
    card.addView(dialogHeader(tr("偏好设置", "Settings"), th, bottomPadDp = 10) { dialogRef?.dismiss() })

    val btnMinW = dp(74); val btnH = dp(34); val btnPadH = dp(12); val btnIconSize = dp(14); val btnDotSize = dp(6); val btnIconGap = dp(5)
    fun settingPill(label: String, destructive: Boolean = false, active: Boolean = false, accent: Boolean = false, dot: Boolean = false, icon: MuzikoIcons.Kind? = null, enabled: Boolean = true, loading: Boolean = false, onClick: () -> Unit) = FrameLayout(this).apply {
        minimumWidth = btnMinW; minimumHeight = btnH; isFocusable = enabled; isEnabled = enabled; alpha = if (enabled || loading) 1f else 0.38f
        val fg = when { accent -> th.accentFg; destructive -> th.danger; active -> th.accent; dot -> th.text2; else -> th.text }
        background = when {
            accent -> focusableBg(th.accent, dp(999), th.text, lightRipple = true)
            active -> focusableBorderBg(th.accentSoft, alphaColor(th.accent, 0.32f), dp(999), th.accent)
            else -> focusableBorderBg(th.card, th.line, dp(999), th.accent)
        }
        setPadding(btnPadH, 0, btnPadH, 0)
        addView(TextView(this@showAboutDialog).apply {
            text = label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; maxLines = 1; setTextColor(fg)
            val d = when {
                dot -> roundRect(if (active) th.accent else alphaColor(th.text3, 0.55f), btnDotSize / 2).apply { setBounds(0, 0, btnDotSize, btnDotSize) }
                icon != null -> MuzikoIcons.drawable(icon, fg, btnIconSize).apply { setBounds(0, 0, btnIconSize, btnIconSize) }
                else -> null
            }
            if (d != null) { compoundDrawablePadding = btnIconGap; setCompoundDrawables(d, null, null, null) }
            visibility = if (loading) View.INVISIBLE else View.VISIBLE
        }, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        if (loading) addView(object : View(this@showAboutDialog) {
            private val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                style = android.graphics.Paint.Style.STROKE
                strokeWidth = dp(2).toFloat()
                strokeCap = android.graphics.Paint.Cap.ROUND
                color = th.accent
            }
            private val arcRect = android.graphics.RectF()
            private var angle = 0f
            private val tick = object : Runnable {
                override fun run() {
                    if (!isAttachedToWindow || visibility != VISIBLE) return
                    angle = (angle + 24f) % 360f
                    invalidate()
                    postDelayed(this, 33L)
                }
            }
            override fun onAttachedToWindow() { super.onAttachedToWindow(); removeCallbacks(tick); post(tick) }
            override fun onDetachedFromWindow() { removeCallbacks(tick); super.onDetachedFromWindow() }
            override fun onDraw(canvas: android.graphics.Canvas) {
                val pad = paint.strokeWidth
                arcRect.set(pad, pad, width - pad, height - pad)
                canvas.drawArc(arcRect, angle, 270f, false, paint)
            }
        }, FrameLayout.LayoutParams(dp(16), dp(16), Gravity.CENTER))
        if (enabled && !loading) setOnClickListener { onClick() }
    }
    fun settingBtnRow(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        views.forEachIndexed { i, v -> addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, btnH).apply { if (i > 0) leftMargin = dp(6) }) }
    }
    fun sectionTitle(label: String) = TextView(this).apply { text = label; textSize = 12.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text3); setPadding(0, 0, 0, dp(6)) }
    fun groupCard() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; background = cardBorderBg(th.bg, th.line, dp(16)); setPadding(dp(14), dp(3), dp(14), dp(3)) }

    // Section 1: 应用设置（顺序与命名统一对标 Web / Apple）
    card.addView(sectionTitle(tr("应用设置", "Settings")))
    val settingsCard = groupCard()
    settingsCard.addView(aboutCustomRow(tr("界面主题", "Theme"), th, first = true) {
        val curFam = currentThemePref.family; val curMode = currentThemePref.mode
        fun pick(next: MuzikoThemePref) {
            currentThemePref = next; MuzikoTheme.savePref(this@showAboutDialog, next); currentTheme = MuzikoTheme.resolve(this@showAboutDialog, next)
            applyTheme(); toast(tr("已切换主题：${next.label}", "Theme: ${next.label}")); showAboutDialog(animate = false)
        }
        fun makeDot(top: Int, bot: Int, selected: Boolean, desc: String, onClick: () -> Unit) = FrameLayout(this@showAboutDialog).apply {
            contentDescription = desc; isFocusable = true; isEnabled = true
            background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
            addView(View(this@showAboutDialog).apply { background = MuzikoTheme.dotDrawable(top, bot, selected, th.accent, th.lineStrong, dp(1).toFloat()) }, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
            setOnClickListener { onClick() }
        }
        LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; minimumHeight = dp(34)
            background = cardBorderBg(th.card, th.line, dp(999)); setPadding(dp(10), 0, dp(10), 0)
            for ((fam, cols, name) in listOf(
                Triple("red", Color.parseColor("#D93044") to Color.parseColor("#D93044"), tr("绯红", "Crimson")),
                Triple("green", Color.parseColor("#1B8A5A") to Color.parseColor("#1B8A5A"), tr("翠微", "Mint")),
                Triple("gold", Color.parseColor("#DFB976") to Color.parseColor("#DFB976"), tr("曜金", "Gold"))
            )) addView(makeDot(cols.first, cols.second, curFam == fam, tr("配色：$name", "Palette: $name")) { pick(MuzikoThemePref.compose(fam, curMode)) }, LinearLayout.LayoutParams(dp(28), dp(28)))
            addView(View(this@showAboutDialog).apply { setBackgroundColor(th.lineStrong) }, LinearLayout.LayoutParams(dp(1), dp(14)).apply { leftMargin = dp(5); rightMargin = dp(5) })
            for ((m, cols, name) in listOf(
                Triple("light", Color.WHITE to Color.WHITE, tr("浅色", "Light")),
                Triple("dark", Color.parseColor("#141418") to Color.parseColor("#141418"), tr("暗色", "Dark")),
                Triple("auto", Color.parseColor("#F4F2ED") to Color.parseColor("#141418"), tr("自动", "Auto"))
            )) addView(makeDot(cols.first, cols.second, curMode == m, tr("外观：$name", "Mode: $name")) { pick(MuzikoThemePref.compose(curFam, m)) }, LinearLayout.LayoutParams(dp(28), dp(28)))
        }
    })
    settingsCard.addView(aboutCustomRow(tr("播放音质", "Quality"), th) {
        val qSeg = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; background = cardBorderBg(th.card, th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3)) }
        val qBtns = ArrayList<Pair<AudioQuality, TextView>>()
        fun refreshQ(sel: AudioQuality) = qBtns.forEach { (itemQ, tv) -> val on = itemQ == sel; tv.setTextColor(if (on) th.chipActiveFg else th.text2); tv.background = focusableBg(if (on) th.chipActiveBg else Color.TRANSPARENT, dp(999), th.accent) }
        for (q in AudioQuality.entries) {
            val tv = TextView(this).apply {
                text = q.label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; isFocusable = true; setPadding(dp(11), 0, dp(11), 0)
                setOnClickListener { playerService?.engine?.audioQuality = q; refreshQ(q); toast(tr("音质已切换：${q.label}", "Quality: ${q.label}")) }
            }
            qBtns.add(q to tv); qSeg.addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)))
        }
        refreshQ(playerService?.engine?.audioQuality ?: AudioQuality.HIGH); qSeg
    })
    val ro = features.readOnly
    settingsCard.addView(aboutCustomRow(tr("动态音源", "Sources"), th) { settingBtnRow(settingPill(tr("管理", "Manage"), icon = MuzikoIcons.Kind.SLIDERS, enabled = !ro) { showSourcesDialog(false) }, settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("sources") }) })
    if (features.sourceMeta.any { it.supportsVip }) {
        settingsCard.addView(aboutCustomRow(tr("平台账号", "Accounts"), th) { settingBtnRow(settingPill(if (ro) tr("查看", "View") else tr("管理", "Manage"), icon = MuzikoIcons.Kind.USER) { refreshVipsAsync(); showVipDialog() }, settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("vip") }) })
    }
    settingsCard.addView(aboutCustomRow(tr("用户数据", "User Data"), th) { settingBtnRow(settingPill(tr("清除", "Clear"), destructive = true, icon = MuzikoIcons.Kind.TRASH) { confirmAndClearPersonalData() }, settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR) { showTransferDialog("user") }) })
    fun miniBadge(text: String, fg: Int, bg: android.graphics.drawable.Drawable) = TextView(this).apply {
        this.text = text; textSize = 11f; setTypeface(null, Typeface.BOLD); setTextColor(fg); gravity = Gravity.CENTER
        minHeight = dp(22); maxLines = 1; ellipsize = TextUtils.TruncateAt.END; background = bg; setPadding(dp(7), 0, dp(7), 0)
    }
    val gap = { LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) } }
    settingsCard.addView(aboutCustomRow(tr("核心服务", "Core Service"), th, flexibleValue = true) {
        LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
            if (!features.isRemote) {
                addView(TextView(this@showAboutDialog).apply { text = tr("内置核心", "Built-in"); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text) }, gap())
            } else {
                val webUrl = features.remoteUrl
                addView(focusableTextWrap(th, TextView(this@showAboutDialog).apply {
                    text = webUrl.ifEmpty { tr("远程服务", "Remote") }; textSize = 12f; typeface = Typeface.MONOSPACE
                    setTextColor(if (webUrl.isNotEmpty()) th.accent else th.text); gravity = Gravity.END or Gravity.CENTER_VERTICAL; maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE
                }, if (webUrl.isNotEmpty()) ({ copyToClipboard(webUrl) }) else null, wrapFlexible = true), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                if (features.remoteError.isNotEmpty()) addView(miniBadge(tr("未连接", "Offline"), th.danger, roundRect(alphaColor(th.danger, 0.12f), dp(11))), gap())
                else if (ro) addView(miniBadge(tr("只读", "Read-only"), th.text2, cardBorderBg(th.card, th.line, dp(11))), gap())
            }
            addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.SWITCH) { showRemoteServerDialog() }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, btnH))
        }
    })
    if (!features.isRemote) {
        settingsCard.addView(aboutCustomRow(tr("曲库目录", "Music Folder"), th, flexibleValue = true) {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL or Gravity.END
                addView(TextView(this@showAboutDialog).apply {
                    text = MuzikoConfig.getMusicDir(this@showAboutDialog); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text)
                    maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; gravity = Gravity.END
                }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.FOLDER) { openMusicDirPicker() }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, btnH))
            }
        })
    } else {
        val proxyOn = playerService?.engine?.forceProxy ?: userStore.getForceProxy()
        settingsCard.addView(aboutCustomRow(tr("服务代理", "Server Proxy"), th) {
            settingPill(if (proxyOn) tr("开启", "On") else tr("关闭", "Off"), active = proxyOn, dot = true) {
                val next = !proxyOn; playerService?.engine?.forceProxy = next; if (playerService == null) userStore.setForceProxy(next)
                toast(if (next) tr("已开启服务端代理", "Server proxy enabled") else tr("已关闭服务端代理", "Server proxy disabled")); showAboutDialog(animate = false)
            }
        })
    }
    val autoUpdateOn = userStore.getAutoCheckUpdate()
    val upd = latestUpdateInfo?.takeIf { hasVisibleUpdateBadge() }
    settingsCard.addView(aboutCustomRow(tr("检查更新", "Check Updates"), th) {
        settingBtnRow(
            settingPill(tr("自动", "Auto"), active = autoUpdateOn, dot = true) {
                userStore.setAutoCheckUpdate(!autoUpdateOn)
                toast(if (!autoUpdateOn) tr("已开启启动时自动检查更新", "Auto-check updates on launch enabled") else tr("已关闭启动时自动检查更新", "Auto-check updates on launch disabled"))
                showAboutDialog(animate = false)
            },
            (if (upd != null && !updateChecking) settingPill(upd.latestVersion, accent = true) { showUpdateDialog(upd) }
            else settingPill(tr("检查", "Check"), icon = MuzikoIcons.Kind.REFRESH, loading = updateChecking) { checkForUpdatesManual() }).apply { tag = "upd_chk" }
        )
    })
    card.addView(settingsCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

    // Section 2: 应用信息（打开前已完成 2s 超时预取，无后置异步回填）
    if (aboutRows != null && aboutRows.length() > 0) {
        card.addView(sectionTitle(tr("应用信息", "App Info")))
        val infoCard = groupCard()
        for (i in 0 until aboutRows.length()) {
            val r = aboutRows.optJSONArray(i) ?: continue
            val k = r.optString(0); val v = r.optString(1); val url = r.optString(2)
            if (k.isNotEmpty()) infoCard.addView(aboutInfoRow(k, if (url.isNotEmpty()) "$v ↗" else v, th, first = infoCard.childCount == 0, mono = true, linkUrl = url.ifEmpty { null }))
        }
        if (infoCard.childCount > 0) card.addView(infoCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }

    val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false; isFocusable = false; isFillViewport = true; addView(card) }
    val scrollWrap = wrapScrollEdgeDividers(scroll, th.line).apply { tag = aboutRows }
    val reuse = dialogRef
    if (reuse != null) {
        val prevScrollY = ((reuse.currentContent as? ViewGroup)?.getChildAt(0) as? ScrollView ?: reuse.currentContent as? ScrollView)?.scrollY ?: 0
        val prevFocusTag = reuse.window?.currentFocus?.tag
        reuse.replaceContent(scrollWrap, maxWidthDp = 600, sheetBgColor = th.card)
        scroll.post { if (prevScrollY > 0) scroll.scrollTo(0, prevScrollY); if (prevFocusTag != null) scrollWrap.findViewWithTag<View>(prevFocusTag)?.requestFocus() }
    } else {
        val dlg = showCardDialog(scrollWrap, maxWidthDp = 600, animate = animate, fullScreen = true, sheetBgColor = th.card) { if (aboutDialog === dialogRef) aboutDialog = null }
        dialogRef = dlg; aboutDialog = dlg
    }
}

internal fun PlayerActivity.showSourcesDialog(initialEdit: Boolean, preloaded: MuzikoClient.SourcesResult? = null) {
    val dedupTag = "sources"
    if (MuzikoCardDialog.isTagShowing(this, dedupTag)) return
    if (preloaded == null) {
        if (sourcesOpening) return
        sourcesOpening = true
        runIo {
            runCatching { client.manageSources() }.onSuccess { res ->
                main.post {
                    sourcesOpening = false
                    if (isUiAlive()) showSourcesDialog(initialEdit, preloaded = res)
                }
            }.onFailure { e ->
                main.post {
                    sourcesOpening = false
                    if (isUiAlive()) toast(e.message ?: tr("加载失败", "Load failed"), isError = true)
                }
            }
        }
        return
    }
    val th = currentTheme
    var cur: MuzikoClient.SourcesResult = preloaded
    var editMode = initialEdit
    var busy = false
    var saving = false
    var dimmed = false
    var dimPending: Runnable? = null
    var dlgRef: MuzikoCardDialog? = null
    val rowsBox = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; background = cardBorderBg(th.bg, th.line, dp(16))
        setPadding(dp(6), dp(6), dp(6), dp(6))
    }
    val rowsScroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false; isFocusable = false; addView(rowsBox) }
    val rowsWrap = wrapScrollEdgeDividers(rowsScroll, th.line)
    val et = EditText(this).apply {
        hint = tr("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / URL")
        typeface = Typeface.MONOSPACE; textSize = 12.5f; setTextColor(th.text); setHintTextColor(th.text3)
        gravity = Gravity.TOP or Gravity.START; setHorizontallyScrolling(true); isHorizontalScrollBarEnabled = true
        isVerticalScrollBarEnabled = true; scrollBarStyle = View.SCROLLBARS_INSIDE_INSET; overScrollMode = View.OVER_SCROLL_ALWAYS
        background = focusableBorderBg(th.bg, th.line, dp(14), th.accent)
        setPadding(dp(14), dp(12), dp(14), dp(12))
    }
    lateinit var btnCp: TextView
    lateinit var segSwitch: TextView
    lateinit var segEdit: TextView
    lateinit var btnReset: TextView
    lateinit var btnSave: TextView
    var closeBtn: View? = null

    fun syncActions() {
        val ready = !saving
        val dimUi = dimmed
        for (b in arrayOf(btnCp, btnReset, segSwitch, segEdit, btnSave)) {
            b.isEnabled = ready; b.isFocusable = ready
            b.alpha = if (dimUi) 0.38f else 1f
        }
        rowsBox.alpha = if (dimmed) 0.55f else 1f
        et.isEnabled = ready
        closeBtn?.let { it.isEnabled = !saving; it.isFocusable = !saving; it.alpha = if (saving && dimmed) 0.38f else 1f }
        dlgRef?.setCancelable(!saving)
        dlgRef?.setCanceledOnTouchOutside(!saving)
    }

    fun cancelDim() {
        dimPending?.let { main.removeCallbacks(it) }
        dimPending = null
        dimmed = false
    }

    fun scheduleDim() {
        cancelDim()
        val r = Runnable {
            dimPending = null
            if ((busy || saving) && dlgRef?.isShowing == true) { dimmed = true; syncActions() }
        }
        dimPending = r
        main.postDelayed(r, 150L)
    }

    fun rowGroup(id: String): String = when {
        id.contains('.') -> ""
        id.contains(':') -> id.substringBefore(':')
        else -> "_tab"
    }

    lateinit var render: (String?, Boolean) -> Unit
    fun runOp(
        raw: String? = null,
        toggle: String = "",
        del: String = "",
        move: String = "",
        useDefault: Boolean = false,
        exitEdit: Boolean = false,
        copyAfter: Boolean = false,
        focusTag: String? = null
    ) {
        if (busy || saving) return
        val payload = raw ?: cur.json.ifBlank { "{}" }
        fun exec() = runCatching {
            client.manageSources(
                raw = if (useDefault) "" else payload,
                toggle = toggle,
                del = del,
                move = move,
                useDefault = useDefault,
                preview = true
            )
        }
        fun finish(res: Result<MuzikoClient.SourcesResult>) {
            busy = false
            cancelDim()
            if (dlgRef?.isShowing != true) return
            res.onSuccess { r ->
                cur = r
                et.setText(r.json)
                if (exitEdit) editMode = false
                if (copyAfter) copyToClipboard(r.tianshu.ifEmpty { "{}" })
                render(focusTag, false)
            }.onFailure { e ->
                render(focusTag, false)
                toast(e.message ?: tr("操作失败", "Operation failed"), isError = true)
            }
        }
        busy = true
        syncActions()
        scheduleDim()
        runIo { val r = exec(); main.post { finish(r) } }
    }

    fun makeActionBtn(label: String, enabled: Boolean, tagStr: String, onClick: () -> Unit): TextView = TextView(this).apply {
        text = label; textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
        setTextColor(if (enabled) th.text2 else alphaColor(th.text3, 0.45f))
        isEnabled = enabled; isFocusable = enabled; tag = tagStr
        background = focusableBorderBg(th.card, th.line, dp(6), th.accent)
        if (enabled) setOnClickListener { onClick() }
    }

    render = { focusTag, focusFirst ->
        rowsWrap.visibility = if (editMode) View.GONE else View.VISIBLE
        et.visibility = if (editMode) View.VISIBLE else View.GONE
        styleSegTab(segSwitch, !editMode, th)
        styleSegTab(segEdit, editMode, th)
        syncActions()
        val c = cur
        if (!editMode) {
            val prevScrollY = rowsScroll.scrollY
            val savedTag = focusTag ?: (rowsBox.findFocus()?.tag as? String)
            rowsBox.removeAllViews()
            val grpFirst = HashMap<String, Int>()
            val grpLast = HashMap<String, Int>()
            c.rows.forEachIndexed { i, r ->
                val g = rowGroup(r.id)
                if (g.isNotEmpty()) {
                    grpFirst.putIfAbsent(g, i)
                    grpLast[g] = i
                }
            }
            var firstFocus: View? = null
            var targetFocus: View? = null
            c.rows.forEachIndexed { pos, r ->
                val g = rowGroup(r.id)
                val level = if (r.id.contains('.')) 2 else if (r.id.contains(':')) 1 else 0
                if (pos > 0) {
                    rowsBox.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply {
                        leftMargin = dp(8); rightMargin = dp(8)
                    })
                }
                val row = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(8), dp(3), dp(8), dp(3))
                }
                val toggleBox = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                    isFocusable = true; tag = "${r.id}:sw"
                    setPadding(dp(2), dp(6), dp(8), dp(6))
                    background = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
                    setOnClickListener {
                        if (busy || saving) return@setOnClickListener
                        runOp(toggle = r.id, focusTag = "${r.id}:sw")
                    }
                }
                val cb = android.widget.CheckBox(this).apply {
                    isChecked = r.on; isFocusable = false; isClickable = false
                    minWidth = 0; minHeight = 0; background = null
                    buttonTintList = android.content.res.ColorStateList.valueOf(if (r.on) th.text else th.text3)
                }
                toggleBox.addView(cb, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(4) })
                val tv = TextView(this).apply {
                    text = r.label; textSize = 13.5f
                    typeface = if (level == 0) MUZIKO_MEDIUM_TYPEFACE else Typeface.DEFAULT
                    setTextColor(if (level == 2) th.text2 else th.text)
                    maxLines = 1; ellipsize = TextUtils.TruncateAt.END
                }
                toggleBox.addView(tv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                row.addView(toggleBox, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                if (g.isNotEmpty()) {
                    val upBtn = makeActionBtn("↑", pos > (grpFirst[g] ?: pos), "${r.id}:up") { runOp(move = "${r.id}:up", focusTag = "${r.id}:up") }
                    val dnBtn = makeActionBtn("↓", pos < (grpLast[g] ?: pos), "${r.id}:down") { runOp(move = "${r.id}:down", focusTag = "${r.id}:down") }
                    row.addView(upBtn, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(4) })
                    row.addView(dnBtn, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(4) })
                    if (savedTag == upBtn.tag) targetFocus = upBtn.takeIf { it.isEnabled } ?: dnBtn.takeIf { it.isEnabled } ?: toggleBox
                    if (savedTag == dnBtn.tag) targetFocus = dnBtn.takeIf { it.isEnabled } ?: upBtn.takeIf { it.isEnabled } ?: toggleBox
                }
                val nextFocus = (c.rows.drop(pos + 1).firstOrNull { !it.id.startsWith("${r.id}:") && !it.id.startsWith("${r.id}.") }
                    ?: c.rows.getOrNull(pos - 1))?.let { "${it.id}:sw" }
                val delBtn = makeActionBtn("✕", r.id != "library", "${r.id}:del") { runOp(del = r.id, focusTag = nextFocus) }
                row.addView(delBtn, LinearLayout.LayoutParams(dp(28), dp(28)))
                if (firstFocus == null) firstFocus = toggleBox
                if (savedTag == toggleBox.tag) targetFocus = toggleBox
                rowsBox.addView(row)
            }
            val toFocus = targetFocus ?: if (focusFirst || savedTag != null) firstFocus else null
            if (toFocus != null && (!rowsScroll.isInTouchMode || isTv)) toFocus.requestFocus()
            rowsScroll.post {
                if (dlgRef?.isShowing != true || editMode) return@post
                rowsScroll.scrollTo(0, prevScrollY)
            }
        }
    }

    segSwitch = segTabButton(tr("开关", "Switches")) {
        if (!editMode || busy || saving) return@segTabButton
        val raw = et.text.toString()
        if (raw == cur.json) { editMode = false; render(null, false) }
        else runOp(raw = raw.ifBlank { "{}" }, exitEdit = true)
    }
    segEdit = segTabButton(tr("编辑", "Edit")) {
        if (editMode || busy || saving) return@segTabButton
        editMode = true; render(null, false)
    }
    val modeSeg = segTrack(th).apply {
        addView(segSwitch, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)))
        addView(segEdit, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)))
    }
    val btnBar = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(12), 0, 0)
        btnCp = dialogPill(tr("天书", "Tianshu"), th) {
            if (busy || saving) return@dialogPill
            if (editMode) {
                val raw = et.text.toString()
                if (raw != cur.json) { runOp(raw = raw.ifBlank { "{}" }, copyAfter = true); return@dialogPill }
            }
            copyToClipboard(cur.tianshu.ifEmpty { "{}" })
        }
        btnReset = dialogPill(tr("默认", "Default"), th) {
            runOp(raw = "", useDefault = true)
        }
        addView(btnCp, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(8) })
        addView(btnReset, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        addView(View(this@showSourcesDialog), LinearLayout.LayoutParams(0, 0, 1f))
        btnSave = dialogPill(tr("保存", "Save"), th, primary = true) {
            if (busy || saving) return@dialogPill
            saving = true; syncActions(); scheduleDim()
            val raw = (if (editMode) et.text.toString() else cur.json).ifBlank { "{}" }
            runIo {
                runCatching {
                    val r = client.manageSources(raw = raw)
                    val v = if (r.health != null) runCatching { client.fetchVips() }.getOrElse { vips } else vips
                    r to v
                }.onSuccess { (r, v) ->
                    main.post {
                        saving = false; cancelDim()
                        if (!isUiAlive()) return@post
                        dlgRef?.dismiss()
                        if (r.health != null) applySourcesReload(r.health, v)
                        else toast(tr("音源配置已更新", "Sources updated"))
                    }
                }.onFailure { e ->
                    main.post {
                        saving = false; cancelDim()
                        if (dlgRef?.isShowing != true) return@post
                        syncActions()
                        toast(e.message ?: tr("操作失败", "Operation failed"), isError = true)
                    }
                }
            }
        }
        addView(btnSave, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    }
    val header = dialogHeader(tr("动态音源", "Sources"), th, centerView = modeSeg, bottomPadDp = 10) { if (!saving) dlgRef?.dismiss() }
    closeBtn = header.findViewWithTag("dlg_close")
    val root = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; background = sheetCardBg(th); setPadding(dp(18), dp(16), dp(18), dp(16))
        addView(header)
        addView(FrameLayout(this@showSourcesDialog).apply {
            minimumHeight = dp(420)
            addView(rowsWrap, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            addView(et, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        addView(btnBar)
    }
    et.setText(cur.json)
    render(null, !editMode)
    dlgRef = showCardDialog(root, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false, dedupTag = dedupTag) {
        cancelDim()
    }
}

internal fun PlayerActivity.aboutCustomRow(label: String, th: MuzikoTheme, first: Boolean = false, flexibleValue: Boolean = false, buildValue: () -> View): LinearLayout = LinearLayout(this).apply {
    orientation = LinearLayout.VERTICAL
    if (!first) addView(View(this@aboutCustomRow).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))
    addView(LinearLayout(this@aboutCustomRow).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(7), 0, dp(7))
        addView(TextView(this@aboutCustomRow).apply {
            text = label; textSize = 12.5f; setTextColor(th.text2); maxLines = 1
        }, if (flexibleValue) LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) } else LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        if (flexibleValue) addView(buildValue(), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)) else addView(buildValue())
    })
}

internal fun PlayerActivity.focusableTextWrap(
    th: MuzikoTheme,
    tv: TextView,
    onClick: (() -> Unit)? = null,
    wrapFlexible: Boolean = false
): View {
    if (onClick != null) {
        tv.isFocusable = true
        tv.background = focusableBg(Color.TRANSPARENT, dp(8), th.accent)
        tv.setPadding(dp(8), dp(4), dp(8), dp(4))
        tv.setOnClickListener { onClick() }
    }
    if (!wrapFlexible) return tv
    return FrameLayout(this).apply {
        addView(tv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.END or Gravity.CENTER_VERTICAL))
    }
}

private fun PlayerActivity.aboutInfoRow(
    label: String,
    value: String,
    th: MuzikoTheme,
    first: Boolean = false,
    mono: Boolean = false,
    linkUrl: String? = null
): LinearLayout = aboutCustomRow(label, th, first) {
    focusableTextWrap(th, TextView(this@aboutInfoRow).apply {
        text = value
        textSize = 12.5f
        typeface = if (mono) Typeface.MONOSPACE else MUZIKO_MEDIUM_TYPEFACE
        setTextColor(if (linkUrl != null) th.accent else th.text)
    }, linkUrl?.let { u -> { openExternalUrl(u) } })
}

private fun PlayerActivity.isPhoneSheet(): Boolean = !isTv

private fun PlayerActivity.sheetCardBg(th: MuzikoTheme): android.graphics.drawable.Drawable =
    if (isPhoneSheet()) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))

private fun PlayerActivity.vipDotColor(vip: VIPStatus?, th: MuzikoTheme): Int = when {
    vip?.loggedIn != true -> alphaColor(th.text3, 0.4f)
    vip.tokenState == "valid" -> Color.parseColor(if (th.isDark) "#4ADE80" else "#15803D")
    vip.tokenState == "invalid" -> th.danger
    else -> Color.parseColor(if (th.isDark) "#60A5FA" else "#1D4ED8")
}

private fun PlayerActivity.vipSummaryText(vip: VIPStatus?, readOnly: Boolean): String {
    if (vip?.loggedIn != true) {
        return if (readOnly) tr("未登录 · 由主用户管理", "Not signed in · Managed by primary user") else tr("未登录", "Not signed in")
    }
    val tag = when (vip.tokenState) {
        "invalid" -> tr("已失效", "Expired")
        "valid" -> null
        else -> tr("待验证", "Unverified")
    }
    return listOfNotNull(
        vip.nickname.ifEmpty { null },
        vip.vipLabel.ifEmpty { null },
        tag,
        vip.tokenReason.ifEmpty { null }
    ).joinToString(" · ").ifEmpty { tr("已登录", "Signed in") }
}

internal fun PlayerActivity.showVipDialog(initialPlatform: String? = null) {
    val vipMetas = features.sourceMeta.filter { it.supportsVip }
    if (vipMetas.isEmpty()) return
    vipCleanup?.invoke(); vipCleanup = null; vipRefreshUi = null
    val th = currentTheme
    val phoneSheet = isPhoneSheet()
    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        clipToOutline = !phoneSheet
        setPadding(0, dp(16), 0, 0)
    }
    if (!phoneSheet) {
        card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, minOf(dp(500), modalMaxHeightPx()))
    }

    // 只读模式：纯状态列表回退
    if (features.readOnly) {
        card.addView(dialogHeader(tr("平台账号", "Accounts"), th, bottomPadDp = 10) { vipDialog?.dismiss() }.apply {
            setPadding(dp(20), 0, dp(20), dp(10))
        })
        card.addView(TextView(this).apply {
            text = tr("平台账号凭据由主用户统一管理，当前可查看登录状态", "Account cookies are managed by the primary user; view status here")
            textSize = 12.5f; setTextColor(th.text2); setPadding(dp(20), 0, dp(20), dp(10))
        })
        val rowsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), 0, dp(20), dp(16)) }
        fun renderReadOnlyRows() {
            rowsBox.removeAllViews()
            val vipMap = vips.associateBy { it.platform }
            for (meta in vipMetas) {
                val vip = vipMap[meta.id]
                val logged = vip?.loggedIn == true
                val tint = if (logged) vipDotColor(vip, th) else th.text3
                val pfName = vip?.name ?: meta.name.ifEmpty { TrackItem.providerName(meta.id) }
                val rawShort = meta.short.ifEmpty { pfName.take(2) }
                val badge = TextView(this).apply {
                    text = rawShort; textSize = 12.5f; setTypeface(null, Typeface.BOLD); setTextColor(tint); gravity = Gravity.CENTER
                    background = if (logged) roundRect(alphaColor(tint, 0.14f), dp(12)) else cardBorderBg(th.card, th.line, dp(12))
                }
                val row = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                    background = cardBorderBg(th.bg, th.line, dp(14)); setPadding(dp(12), dp(10), dp(12), dp(10))
                    addView(badge, LinearLayout.LayoutParams(dp(40), dp(40)).apply { rightMargin = dp(10) })
                    addView(TextView(this@showVipDialog).apply {
                        text = vipSummaryText(vip, readOnly = true); textSize = 12.5f; typeface = MUZIKO_MEDIUM_TYPEFACE
                        setTextColor(tint); maxLines = 2; ellipsize = TextUtils.TruncateAt.END
                    }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
                rowsBox.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8) })
            }
        }
        renderReadOnlyRows()
        vipRefreshUi = { if (vipDialog?.isShowing == true) renderReadOnlyRows() }
        val vipScroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false; isFocusable = false; addView(rowsBox) }
        card.addView(wrapScrollEdgeDividers(vipScroll, th.line),
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        val existing = vipDialog?.takeIf { it.isShowing }
        if (existing != null) {
            existing.replaceContent(card, maxWidthDp = 500, sheetBgColor = th.card)
            existing.setOnDismissListener { vipRefreshUi = null; if (vipDialog === existing) vipDialog = null }
        } else {
            var dlgRef: MuzikoCardDialog? = null
            val dlg = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card) {
                vipRefreshUi = null
                if (vipDialog === dlgRef) vipDialog = null
            }
            dlgRef = dlg
            vipDialog = dlg
        }
        return
    }

    // 单层平铺模式：顶栏平台分段胶囊 + 固定 46dp 状态操作条 + 等高扫码/网页/凭据主体
    val pollHandler = Handler(Looper.getMainLooper())
    var alive = true
    var gen = 0
    var sessionId = ""
    var qrLoading = false
    var webCleanup: (() -> Unit)? = null
    val initVips = vips.associateBy { it.platform }
    val initMeta = vipMetas.firstOrNull { it.id == initialPlatform }
        ?: vipMetas.firstOrNull { initVips[it.id]?.let { v -> v.loggedIn && v.tokenState == "invalid" } == true }
        ?: vipMetas.firstOrNull { initVips[it.id]?.loggedIn != true }
        ?: vipMetas.first()
    var selectedPf = initMeta.id
    var mode = "manual"

    fun stopQr() {
        gen++; sessionId = ""; qrLoading = false
        pollHandler.removeCallbacksAndMessages(null)
    }
    fun stopWeb() {
        webCleanup?.invoke(); webCleanup = null
    }

    val segBar = if (vipMetas.size > 1) segTrack(th) else null
    val segScroll = segBar?.let {
        android.widget.HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false; isFocusable = false
            addView(it)
        }
    }
    card.addView(dialogHeader(tr("平台账号", "Accounts"), th, centerView = segScroll, bottomPadDp = 10) { vipDialog?.dismiss() }.apply {
        setPadding(dp(20), 0, dp(20), dp(10))
    })

    // 固定 46dp 状态/操作条
    val statusDot = View(this)
    val statusSummaryTv = TextView(this).apply {
        textSize = 12.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }
    val statusActions = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL }
    val statusBar = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        background = cardBorderBg(th.bg, th.line, dp(12)); setPadding(dp(12), 0, dp(8), 0)
        addView(statusDot, LinearLayout.LayoutParams(dp(7), dp(7)).apply { rightMargin = dp(8) })
        addView(statusSummaryTv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        addView(statusActions, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }
    card.addView(statusBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(46)).apply {
        leftMargin = dp(20); rightMargin = dp(20); bottomMargin = dp(12)
    })

    val bodyFrame = FrameLayout(this)
    card.addView(bodyFrame, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

    var activeInput: EditText? = null
    fun hideIme() {
        activeInput?.let {
            it.clearFocus()
            (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(it.windowToken, 0)
        }
    }

    lateinit var renderAll: () -> Unit

    fun makeMiniPill(label: String, destructive: Boolean = false, onClick: () -> Unit) = TextView(this).apply {
        text = label; textSize = 12.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
        setTextColor(if (destructive) th.danger else th.text); setSingleLine(true); isFocusable = true
        background = focusableBorderBg(th.card, th.line, dp(999), th.accent)
        setPadding(dp(11), 0, dp(11), 0); setOnClickListener { onClick() }
    }

    fun syncHeaderAndStatus() {
        val vipMap = vips.associateBy { it.platform }
        val meta = vipMetas.firstOrNull { it.id == selectedPf } ?: vipMetas.first()
        selectedPf = meta.id
        if (mode == "qr" && !meta.supportsQr) mode = "manual"
        if (mode == "web" && !meta.supportsWebLogin) mode = "manual"
        val vip = vipMap[selectedPf]
        val logged = vip?.loggedIn == true
        val pfName = vip?.name ?: meta.name.ifEmpty { TrackItem.providerName(selectedPf) }

        segBar?.let { bar ->
            preserveFocusInContainer(bar) {
                bar.removeAllViews()
                for (m in vipMetas) {
                    val on = m.id == selectedPf
                    val mv = vipMap[m.id]
                    val dotCol = vipDotColor(mv, th)
                    val label = m.short.ifEmpty { m.name.ifEmpty { TrackItem.providerName(m.id) } }
                    val btn = LinearLayout(this).apply {
                        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER; isFocusable = true; contentDescription = label
                        background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
                        setPadding(dp(12), 0, dp(12), 0)
                        addView(View(this@showVipDialog).apply { background = roundRect(dotCol, dp(3)) },
                            LinearLayout.LayoutParams(dp(6), dp(6)).apply { rightMargin = dp(6) })
                        addView(TextView(this@showVipDialog).apply {
                            text = label; textSize = 13.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; setSingleLine(true)
                            setTextColor(if (on) th.text else th.text2)
                        })
                        setOnClickListener {
                            if (selectedPf != m.id) {
                                selectedPf = m.id
                                renderAll()
                            }
                        }
                    }
                    bar.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)))
                }
            }
        }

        val tint = if (logged) vipDotColor(vip, th) else th.text3
        statusDot.background = roundRect(vipDotColor(vip, th), dp(4))
        statusSummaryTv.text = vipSummaryText(vip, readOnly = false)
        statusSummaryTv.setTextColor(tint)
        preserveFocusInContainer(statusActions) {
            statusActions.removeAllViews()
            if (logged) {
                var logoutBtn: TextView? = null
                logoutBtn = makeMiniPill(tr("退出", "Sign out"), destructive = true) {
                    logoutBtn?.isEnabled = false
                    logoutBtn?.alpha = 0.45f
                    runIo {
                        try {
                            val updated = client.deleteVip(selectedPf)
                            main.post {
                                if (!alive || !isUiAlive()) return@post
                                applyVips(updated, refreshOnline = true)
                                toast(tr("已退出：$pfName", "Signed out: $pfName"))
                                renderAll()
                            }
                        } catch (e: Throwable) {
                            main.post {
                                logoutBtn?.isEnabled = true
                                logoutBtn?.alpha = 1f
                                toast(e.message ?: tr("退出失败", "Sign out failed"), isError = true)
                            }
                        }
                    }
                }
                statusActions.addView(logoutBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(30)).apply { rightMargin = dp(6) })
            }
            val segItems = buildList {
                if (meta.supportsQr) add("qr" to tr("扫码", "Scan"))
                if (meta.supportsWebLogin) add("web" to tr("登录", "Web"))
                if (meta.supportsQr || meta.supportsWebLogin) add("manual" to tr("凭据", "Cookie"))
            }
            if (segItems.isNotEmpty()) {
                val modeSeg = segTrack(th, padDp = 2)
                for ((mKey, mLbl) in segItems) {
                    val active = (mode == mKey)
                    val segBtn = segTabButton(mLbl, textSp = 12f, padHDp = 10) {
                        if (mode != mKey) { mode = mKey; renderAll() }
                    }.apply {
                        if (active) typeface = Typeface.DEFAULT_BOLD
                        styleSegTab(this, active, th, chipStyle = true)
                    }
                    modeSeg.addView(segBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(26)))
                }
                statusActions.addView(modeSeg, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(30)))
            }
        }
    }

    renderAll = {
        stopQr()
        stopWeb()
        hideIme()
        activeInput = null
        syncHeaderAndStatus()
        val vipMap = vips.associateBy { it.platform }
        val meta = vipMetas.firstOrNull { it.id == selectedPf } ?: vipMetas.first()
        val vip = vipMap[selectedPf]
        val logged = vip?.loggedIn == true
        val pfName = vip?.name ?: meta.name.ifEmpty { TrackItem.providerName(selectedPf) }

        // 主体：扫码 / 网页 / 凭据（同页切换，对齐 iOS）
        bodyFrame.removeAllViews()
        when (mode) {
            "qr" -> {
                val qrPane = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
                    setPadding(dp(20), 0, dp(20), dp(16))
                }

            var startQrRef: (() -> Unit)? = null
            val (qrStage, qrIv, qrSpin) = makeQrStage(th) { if (!qrLoading) startQrRef?.invoke() }
            qrPane.addView(qrStage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })

            val qrStatusTv = TextView(this).apply {
                text = tr("正在获取二维码…", "Loading QR code…")
                textSize = 12.5f; setTextColor(th.text2); gravity = Gravity.CENTER
            }
            qrPane.addView(qrStatusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            bodyFrame.addView(qrPane, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

            fun startQr() {
                if (qrLoading) return
                pollHandler.removeCallbacksAndMessages(null)
                val myGen = ++gen
                sessionId = ""; qrLoading = true
                val isRefresh = qrIv.drawable != null
                qrSpin.visibility = View.VISIBLE
                if (isRefresh) qrIv.alpha = 0.25f
                qrStatusTv.setTextColor(th.text2); qrStatusTv.setTypeface(null, Typeface.NORMAL); qrStatusTv.background = null; qrStatusTv.setPadding(0, 0, 0, 0)
                if (!isRefresh) qrStatusTv.text = tr("正在获取二维码…", "Loading QR code…")
                runIo {
                    try {
                        val res = client.startVipQr(meta.id)
                        val bmp = if (res.imageBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.imageBytes, 0, res.imageBytes.size) else null
                        main.post {
                            if (!alive || gen != myGen || !isUiAlive()) return@post
                            qrLoading = false
                            val sid = res.id
                            sessionId = sid
                            qrSpin.visibility = View.GONE
                            if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                            if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                            qrStatusTv.text = tr("使用 $pfName App 扫码并确认登录", "Scan with the $pfName app and confirm")
                            scheduleQrPoll(pollHandler, 2000L, { alive && gen == myGen && sessionId == sid && sid.isNotEmpty() }, { client.pollVipQr(meta.id, sid) }) { pr ->
                                when (pr.status) {
                                    "scanned" -> qrStatusTv.text = tr("已扫码，请在其他设备上确认登录", "Scanned — confirm on your device")
                                    "expired" -> { sessionId = ""; qrIv.alpha = 0.2f; qrStatusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh") }
                                    "failed" -> {
                                        sessionId = ""; qrIv.alpha = 0.2f
                                        qrStatusTv.setTextColor(th.danger); qrStatusTv.setTypeface(null, Typeface.BOLD)
                                        qrStatusTv.background = roundRect(alphaColor(th.danger, 0.12f), dp(10)); qrStatusTv.setPadding(dp(12), dp(8), dp(12), dp(8))
                                        qrStatusTv.text = pr.message.ifEmpty { tr("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") }
                                    }
                                    "ok" -> {
                                        sessionId = ""
                                        applyVips(pr.vips ?: vips, refreshOnline = true)
                                        toast(tr("已登录：$pfName", "Signed in: $pfName"))
                                        mode = "manual"
                                        renderAll()
                                    }
                                }
                            }
                        }
                    } catch (e: Throwable) {
                        main.post {
                            if (!alive || gen != myGen) return@post
                            qrLoading = false
                            qrSpin.visibility = View.GONE
                            if (qrIv.drawable != null) qrIv.alpha = 0.2f
                            qrStatusTv.setTextColor(th.danger)
                            qrStatusTv.text = e.message ?: tr("获取二维码失败", "Failed to load QR code")
                        }
                    }
                }
            }
            startQrRef = ::startQr
            startQr()
            }
            "web" -> {
                webCleanup = mountWebLoginPane(bodyFrame, meta, th) { updated ->
                    if (!alive || !isUiAlive()) return@mountWebLoginPane
                    applyVips(updated, refreshOnline = true)
                    toast(tr("已登录：$pfName", "Signed in: $pfName"))
                    mode = "manual"
                    renderAll()
                }
            }
            else -> {
                val manualPane = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(20), 0, dp(20), dp(16))
                }
            if (meta.manualHint.isNotEmpty()) {
                manualPane.addView(TextView(this).apply {
                    text = meta.manualHint; textSize = 12.5f; setTextColor(th.text2); setPadding(0, 0, 0, dp(8))
                })
            }
            val curCookie = vip?.cookie.orEmpty()
            val input = EditText(this).apply {
                hint = tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL")
                if (curCookie.isNotEmpty()) setText(curCookie)
                textSize = 13.5f; setTextColor(th.text); setHintTextColor(th.text3)
                gravity = Gravity.TOP or Gravity.START; minLines = 4
                isVerticalScrollBarEnabled = true; scrollBarStyle = View.SCROLLBARS_INSIDE_INSET; overScrollMode = View.OVER_SCROLL_ALWAYS
                background = focusableBorderBg(th.bg, th.line, dp(14), th.accent)
                setPadding(dp(12), dp(10), dp(12), dp(10))
            }
            activeInput = input
            manualPane.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(12) })
            val btns = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
            if (meta.loginUrl.isNotEmpty()) {
                btns.addView(dialogActionPill(tr("打开官网", "Open Site"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14, icon = "safari") {
                    openExternalUrl(meta.loginUrl)
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
            }
            btns.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
            var saveBtn: TextView? = null
            saveBtn = dialogActionPill(tr("保存", "Save"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
                val cookie = input.text.toString()
                if (cookie.isEmpty()) return@dialogActionPill
                saveBtn?.isEnabled = false
                runIo {
                    try {
                        val updated = client.saveVip(selectedPf, cookie)
                        main.post {
                            if (!alive || !isUiAlive()) return@post
                            applyVips(updated, refreshOnline = true)
                            toast(tr("$pfName 会员凭据已保存", "$pfName Cookie saved"))
                            renderAll()
                        }
                    } catch (e: Throwable) {
                        main.post {
                            saveBtn?.isEnabled = true
                            toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("保存失败", "Save failed"), isError = true)
                        }
                    }
                }
            }
            btns.addView(saveBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
            manualPane.addView(btns)
            bodyFrame.addView(manualPane, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            if (curCookie.isEmpty() && (vips.isEmpty() || logged)) {
                val targetPf = selectedPf
                refreshVipsAsync {
                    val fresh = vips.firstOrNull { it.platform == targetPf }?.cookie.orEmpty()
                    if (alive && fresh.isNotEmpty() && selectedPf == targetPf && input.text.isEmpty() && vipDialog?.isShowing == true) {
                        input.setText(fresh)
                    }
                }
            }
            }
        }
    }

    vipCleanup = { alive = false; stopQr(); stopWeb(); hideIme() }
    vipRefreshUi = {
        if (alive && vipDialog?.isShowing == true) {
            syncHeaderAndStatus()
            val fresh = vips.firstOrNull { it.platform == selectedPf }?.cookie.orEmpty()
            val inp = activeInput
            if (mode == "manual" && inp != null && inp.text.isEmpty() && fresh.isNotEmpty()) {
                inp.setText(fresh)
            }
        }
    }
    renderAll()
    val existing = vipDialog?.takeIf { it.isShowing }
    if (existing != null) {
        existing.replaceContent(card, maxWidthDp = 500, sheetBgColor = th.card, autoFocusEmptyInput = false)
        existing.setOnDismissListener {
            vipCleanup?.invoke(); vipCleanup = null; vipRefreshUi = null
            if (vipDialog === existing) vipDialog = null
        }
    } else {
        var dlgRef: MuzikoCardDialog? = null
        val dlg = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false) {
            vipCleanup?.invoke(); vipCleanup = null; vipRefreshUi = null
            if (vipDialog === dlgRef) vipDialog = null
        }
        dlgRef = dlg
        vipDialog = dlg
    }
}

@android.annotation.SuppressLint("SetJavaScriptEnabled")
private fun PlayerActivity.mountWebLoginPane(
    container: ViewGroup,
    meta: SourceMeta,
    th: MuzikoTheme,
    onSignedIn: (List<VIPStatus>) -> Unit
): () -> Unit {
    val pollHandler = Handler(Looper.getMainLooper())
    var captured = false
    var webViewRef: WebView? = null
    val visitedOrigins = LinkedHashSet<String>()

    fun recordOrigin(rawUrl: String?) {
        val u = rawUrl?.let { runCatching { Uri.parse(it) }.getOrNull() } ?: return
        val scheme = u.scheme?.lowercase() ?: return
        val host = u.host?.lowercase() ?: return
        if ((scheme == "http" || scheme == "https") && host.isNotEmpty()) {
            visitedOrigins.add("$scheme://$host/")
            val parts = host.split('.')
            if (parts.size >= 2) {
                visitedOrigins.add("https://${parts.takeLast(2).joinToString(".")}/")
            }
        }
    }
    val useMobile = meta.mobileUrl.isNotEmpty()
    val entryUrl = if (useMobile) meta.mobileUrl else meta.loginUrl
    recordOrigin(meta.loginUrl)
    recordOrigin(entryUrl)

    val pane = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    pane.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

    val cm = CookieManager.getInstance()
    cm.setAcceptCookie(true)

    fun extractCapturedCookie(url: String?): String? {
        recordOrigin(url)
        val origins = (listOfNotNull(url, meta.loginUrl) + visitedOrigins).distinct()
        val raw = origins.mapNotNull { cm.getCookie(it) }.joinToString("; ")
        if (raw.isBlank()) return null
        val map = LinkedHashMap<String, String>()
        for (part in raw.split(";")) {
            val idx = part.indexOf('=')
            if (idx <= 0) continue
            val k = part.substring(0, idx).trim()
            val v = part.substring(idx + 1).trim()
            if (k.isNotEmpty() && v.isNotEmpty()) map[k] = v
        }
        // 兼容酷狗复合 Cookie KuGoo=KugooID=...&t=...
        val kg = map["KuGoo"]
        if (!kg.isNullOrEmpty() && (map["userid"].isNullOrEmpty() || map["token"].isNullOrEmpty())) {
            for (part in kg.split("&")) {
                val eq = part.indexOf('=')
                if (eq <= 0) continue
                val k = part.substring(0, eq).trim().lowercase()
                val v = part.substring(eq + 1).trim()
                if (v.isEmpty()) continue
                if ((k == "kugooid" || k == "userid") && map["userid"].isNullOrEmpty()) map["userid"] = v
                if ((k == "t" || k == "token") && map["token"].isNullOrEmpty()) map["token"] = v
            }
        }
        val ready = when {
            meta.loginNeed.isNotEmpty() -> meta.loginNeed.all { expr ->
                expr.split("|").any { part -> !map[part.trim()].isNullOrEmpty() }
            }
            meta.loginKeys.isNotEmpty() -> meta.loginKeys.any { !map[it].isNullOrEmpty() }
            else -> false
        }
        if (!ready) return null
        val pairs = if (meta.loginKeys.isNotEmpty()) {
            meta.loginKeys.mapNotNull { k -> map[k]?.takeIf { it.isNotEmpty() }?.let { "$k=$it" } }
        } else {
            map.entries.map { "${it.key}=${it.value}" }
        }
        return pairs.takeIf { it.isNotEmpty() }?.joinToString("; ")
    }

    var pollTask: Runnable? = null
    fun tryCapture(url: String?, manual: Boolean = false) {
        if (captured) return
        val cookie = extractCapturedCookie(url)
        if (cookie == null) {
            if (manual) toast(tr("尚未检测到登录凭据，请先完成登录或改用输入凭据", "No Cookie detected yet — finish signing in or input Cookie"))
            return
        }
        captured = true
        pollHandler.removeCallbacksAndMessages(null)
        runIo {
            try {
                val updated = client.saveVip(meta.id, cookie)
                main.post {
                    if (webViewRef == null) return@post
                    onSignedIn(updated)
                }
            } catch (e: Throwable) {
                main.post {
                    if (webViewRef == null) return@post
                    captured = false
                    toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("保存凭据失败", "Failed to save Cookie"), isError = true)
                    pollTask?.let { pollHandler.postDelayed(it, 1500L) }
                }
            }
        }
    }

    fun shouldBlockScheme(rawUrl: String?): Boolean {
        val scheme = rawUrl?.let { runCatching { Uri.parse(it).scheme?.lowercase() }.getOrNull() } ?: return false
        return scheme !in setOf("http", "https", "about", "blob", "data")
    }

    val webWrap = FrameLayout(this)
    val webSweepBar = View(this).apply {
        visibility = View.INVISIBLE
        background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(Color.TRANSPARENT, th.accent, Color.TRANSPARENT))
    }
    var webSweepAnim: ValueAnimator? = null
    fun setWebLoading(on: Boolean) {
        webSweepBar.visibility = if (on) View.VISIBLE else View.INVISIBLE
        if (!on) { webSweepAnim?.cancel(); return }
        val anim = webSweepAnim ?: ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1150L; repeatCount = ValueAnimator.INFINITE; interpolator = AccelerateDecelerateInterpolator()
            addUpdateListener {
                val cw = webWrap.width; if (cw <= 0) return@addUpdateListener
                val w = (cw * 0.38f).toInt().coerceAtLeast(dp(80))
                if (webSweepBar.layoutParams.width != w) { webSweepBar.layoutParams.width = w; webSweepBar.requestLayout() }
                webSweepBar.translationX = -w + (cw + w) * (it.animatedValue as Float)
            }
        }.also { webSweepAnim = it }
        if (!anim.isStarted) anim.start()
    }
    val webErrTv = TextView(this).apply {
        textSize = 13f; setTextColor(th.text2); gravity = Gravity.CENTER
        setPadding(dp(24), 0, dp(24), dp(12))
    }
    val webErrOverlay = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; visibility = View.GONE
        isClickable = true
        setBackgroundColor(th.card)
        addView(webErrTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        addView(dialogActionPill(tr("重试", "Retry"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 18) {
            visibility = View.GONE
            setWebLoading(true)
            webViewRef?.let { wv -> wv.loadUrl(wv.url?.takeIf { it.startsWith("http") } ?: entryUrl) }
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    }
    val webView = WebView(this).apply {
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.useWideViewPort = true
        settings.loadWithOverviewMode = true
        settings.setSupportZoom(true)
        settings.builtInZoomControls = true
        settings.displayZoomControls = false
        settings.setSupportMultipleWindows(true)
        settings.javaScriptCanOpenWindowsAutomatically = true
        if (!useMobile) {
            settings.userAgentString = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
        }
        cm.setAcceptThirdPartyCookies(this, true)
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val url = request?.url?.toString()
                return shouldBlockScheme(url)
            }
            @Deprecated("Deprecated in Java")
            override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean {
                return shouldBlockScheme(url)
            }
            override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(view, url, favicon)
                webErrOverlay.visibility = View.GONE
                setWebLoading(true)
                recordOrigin(url)
            }
            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                setWebLoading(false)
                tryCapture(url)
            }
            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: android.webkit.WebResourceError?) {
                super.onReceivedError(view, request, error)
                if (request?.isForMainFrame != true) return
                setWebLoading(false)
                webErrTv.text = error?.description?.toString()?.takeIf { it.isNotBlank() } ?: tr("页面加载失败", "Failed to load page")
                webErrOverlay.visibility = View.VISIBLE
            }
        }
        webChromeClient = object : WebChromeClient() {
            override fun onCreateWindow(view: WebView?, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message?): Boolean {
                val transport = resultMsg?.obj as? WebView.WebViewTransport ?: return false
                val popup = WebView(this@mountWebLoginPane).apply {
                    webViewClient = object : WebViewClient() {
                        private fun forward(targetUrl: String?): Boolean {
                            if (!targetUrl.isNullOrEmpty() && !shouldBlockScheme(targetUrl)) {
                                webViewRef?.loadUrl(targetUrl)
                            }
                            post { destroy() }
                            return true
                        }
                        override fun shouldOverrideUrlLoading(v: WebView?, request: WebResourceRequest?): Boolean =
                            forward(request?.url?.toString())
                        @Deprecated("Deprecated in Java")
                        override fun shouldOverrideUrlLoading(v: WebView?, url: String?): Boolean =
                            forward(url)
                    }
                }
                transport.webView = popup
                resultMsg.sendToTarget()
                return true
            }
        }
    }
    webViewRef = webView
    cm.removeAllCookies {
        cm.flush()
        if (isUiAlive() && !captured && webViewRef === webView) {
            setWebLoading(true)
            webView.loadUrl(entryUrl)
        }
    }
    webWrap.addView(webView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    webWrap.addView(webErrOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    webWrap.addView(webSweepBar, FrameLayout.LayoutParams(dp(80), dp(2), Gravity.TOP or Gravity.START))
    pane.addView(webWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    pane.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

    val foot = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
        setPadding(dp(16), dp(8), dp(16), dp(10))
    }
    foot.addView(dialogActionPill(tr("我已登录", "Read Cookie"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
        tryCapture(webViewRef?.url, manual = true)
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    pane.addView(foot)
    container.addView(pane, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

    val task = object : Runnable {
        override fun run() {
            if (captured || !isUiAlive()) return
            tryCapture(webViewRef?.url)
            if (!captured) pollHandler.postDelayed(this, 1500L)
        }
    }
    pollTask = task
    pollHandler.postDelayed(task, 1500L)

    return {
        captured = true
        webSweepAnim?.cancel(); webSweepAnim = null
        pollHandler.removeCallbacksAndMessages(null)
        webViewRef?.stopLoading()
        webViewRef?.destroy()
        webViewRef = null
    }
}

// MARK: - Search & Data Loading

internal fun PlayerActivity.refreshVipsAsync(onDone: (() -> Unit)? = null) {
    runIo {
        try {
            val list = client.fetchVips()
            main.post { if (!isUiAlive()) return@post; applyVips(list); onDone?.invoke() }
        } catch (_: Throwable) {
            main.post { if (!isUiAlive()) return@post; vipsLoaded = true; if (activeTab == "mine") renderMineTab(); onDone?.invoke() }
        }
    }
}

private fun PlayerActivity.applyVips(updated: List<VIPStatus>, refreshOnline: Boolean = false) {
    vips = updated
    vipsLoaded = true
    cloudPlaylists.clear()
    updateHeaderActions()
    vipRefreshUi?.invoke()
    notifyAdapterPreservingFocus(trackAdapter)
    if (activeTab == "mine") {
        if (mineMode.startsWith("cloud:")) loadCloudPlaylists(mineMode.removePrefix("cloud:"))
        renderMineTab()
    }
    if (refreshOnline && activeTab == "online") {
        when {
            onlineSearchMode && searchEt.text.isNotEmpty() -> performSearch()
            activeBoardId.isNotEmpty() -> loadBoard(activeBoardId)
        }
    } else if (refreshOnline) {
        loadedTabs.remove("online")
    }
}

private fun PlayerActivity.makeActionPillIcon(kind: String, color: Int): android.graphics.drawable.Drawable {
    val sz = dp(14)
    val sw = (1.35f * resources.displayMetrics.density).coerceAtLeast(1.5f)
    return object : android.graphics.drawable.Drawable() {
        private val strokePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color; style = android.graphics.Paint.Style.STROKE; strokeWidth = sw
            strokeCap = android.graphics.Paint.Cap.ROUND; strokeJoin = android.graphics.Paint.Join.ROUND
        }
        private val fillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color; style = android.graphics.Paint.Style.FILL
        }
        override fun getIntrinsicWidth(): Int = sz
        override fun getIntrinsicHeight(): Int = sz
        override fun setAlpha(alpha: Int) { strokePaint.alpha = alpha; fillPaint.alpha = alpha }
        override fun setColorFilter(cf: android.graphics.ColorFilter?) { strokePaint.colorFilter = cf; fillPaint.colorFilter = cf }
        @Deprecated("Deprecated in Java")
        override fun getOpacity(): Int = android.graphics.PixelFormat.TRANSLUCENT
        override fun draw(canvas: android.graphics.Canvas) {
            val w = bounds.width().toFloat().coerceAtLeast(sz.toFloat())
            val h = bounds.height().toFloat().coerceAtLeast(sz.toFloat())
            val ox = bounds.left.toFloat(); val oy = bounds.top.toFloat()
            if (kind == "safari") {
                val cx = ox + w * 0.5f; val cy = oy + h * 0.5f; val r = minOf(w, h) * 0.41f
                canvas.drawCircle(cx, cy, r, strokePaint)
                val p = android.graphics.Path().apply {
                    moveTo(cx + r * 0.50f, cy - r * 0.50f)
                    lineTo(cx + r * 0.16f, cy + r * 0.16f)
                    lineTo(cx - r * 0.50f, cy + r * 0.50f)
                    lineTo(cx - r * 0.16f, cy - r * 0.16f)
                    close()
                }
                canvas.drawPath(p, fillPaint)
            } else if (kind == "copy") {
                val rr = w * 0.12f
                canvas.drawRoundRect(ox + w * 0.34f, oy + h * 0.14f, ox + w * 0.88f, oy + h * 0.68f, rr, rr, strokePaint)
                val p = android.graphics.Path().apply {
                    moveTo(ox + w * 0.34f, oy + h * 0.34f)
                    lineTo(ox + w * 0.16f, oy + h * 0.34f)
                    lineTo(ox + w * 0.16f, oy + h * 0.86f)
                    lineTo(ox + w * 0.68f, oy + h * 0.86f)
                    lineTo(ox + w * 0.68f, oy + h * 0.68f)
                }
                canvas.drawPath(p, strokePaint)
            }
        }
    }.apply { setBounds(0, 0, sz, sz) }
}

internal fun PlayerActivity.dialogActionPill(label: String, fg: Int, bg: android.graphics.drawable.Drawable, hPadDp: Int = 15, icon: String? = null, onClick: () -> Unit) = TextView(this).apply {
    text = label; textSize = 13.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(fg); gravity = Gravity.CENTER; isFocusable = true
    background = bg; setPadding(dp(hPadDp), 0, dp(hPadDp), 0); setOnClickListener { onClick() }
    if (icon != null) {
        compoundDrawablePadding = dp(5)
        setCompoundDrawablesRelative(makeActionPillIcon(icon, fg), null, null, null)
    }
}


private fun <T> PlayerActivity.scheduleQrPoll(
    handler: Handler,
    intervalMs: Long,
    isActive: () -> Boolean,
    poll: () -> T,
    onResult: (T) -> Unit
) {
    var inFlight = false
    val task = object : Runnable {
        override fun run() {
            if (!isActive() || !isUiAlive()) return
            if (!inFlight) {
                inFlight = true
                runIo {
                    val res = runCatching { poll() }.getOrNull()
                    main.post {
                        inFlight = false
                        if (res != null && isActive()) onResult(res)
                    }
                }
            }
            if (isActive()) handler.postDelayed(this, intervalMs)
        }
    }
    handler.postDelayed(task, intervalMs)
}

private fun PlayerActivity.makeQrStage(th: MuzikoTheme, onRefresh: () -> Unit): Triple<FrameLayout, ImageView, ProgressBar> {
    val qrIv = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER; alpha = 0f }
    val qrSpin = ProgressBar(this, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(th.accent)
    }
    val qrBox = FrameLayout(this).apply {
        background = focusableBorderBg(Color.WHITE, th.line, dp(16), th.accent)
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isFocusable = true
        contentDescription = tr("点击刷新二维码", "Tap to refresh QR")
        setOnClickListener { onRefresh() }
        addView(qrIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(qrSpin, FrameLayout.LayoutParams(dp(26), dp(26), Gravity.CENTER))
    }
    val stage = object : FrameLayout(this) {
        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            if (w <= 0 || h <= 0) return
            val side = minOf(dp(264), w, h)
            val lp = qrBox.layoutParams
            if (lp.width != side || lp.height != side) {
                lp.width = side; lp.height = side; post { qrBox.requestLayout() }
            }
        }
    }.apply {
        addView(qrBox, FrameLayout.LayoutParams(dp(180), dp(180), Gravity.CENTER))
    }
    return Triple(stage, qrIv, qrSpin)
}

internal fun PlayerActivity.applyTransferImported(kind: String, health: ServerFeatures?, newVips: List<VIPStatus>?): Boolean {
    when (kind) {
        "user" -> {
            userStore.reloadFromCore()
            applyImportedState()
            toast(tr("已导入用户数据", "User data imported"))
        }
        "vip" -> {
            applyVips(newVips ?: vips, refreshOnline = true)
            toast(tr("已导入平台账号", "Platform accounts imported"))
            if (vipDialog?.isShowing == true) showVipDialog()
        }
        "sources" -> {
            if (health != null) return applySourcesReload(health, newVips ?: vips)
            toast(tr("音源配置已更新", "Sources updated"))
        }
    }
    return false
}

private fun PlayerActivity.showTransferDialog(kind: String, defaultTab: String = "qr") {
    val dedupTag = "transfer:$kind"
    if (MuzikoCardDialog.isTagShowing(this, dedupTag)) return
    val th = currentTheme
    val kindLabel = when (kind) {
        "vip" -> tr("平台账号", "Platform Accounts")
        "sources" -> tr("动态音源", "Dynamic Sources")
        else -> tr("用户数据", "User Data")
    }
    val pollHandler = Handler(Looper.getMainLooper())
    var alive = true
    var tab = defaultTab
    var gen = 0
    var sessionId = ""
    var qrLoading = false
    var localUrl = ""
    var dlgRef: MuzikoCardDialog? = null

    fun stopSession() {
        gen++
        pollHandler.removeCallbacksAndMessages(null)
        sessionId = ""
        qrLoading = false
    }

    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        setPadding(dp(20), dp(16), dp(20), dp(18))
    }
    val qrPanel = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL }
    val textPanel = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    val segBtns = ArrayList<Pair<String, TextView>>()
    var startQrRef: (() -> Unit)? = null

    fun syncTab(next: String) {
        tab = next
        for ((k, tv) in segBtns) styleSegTab(tv, k == tab, th)
        qrPanel.visibility = if (tab == "qr") View.VISIBLE else View.GONE
        textPanel.visibility = if (tab == "text") View.VISIBLE else View.GONE
        if (tab == "qr") startQrRef?.invoke() else stopSession()
    }
    val seg = segTrack(th).apply {
        for ((k, lbl) in listOf("qr" to tr("扫码", "Scan"), "text" to tr("天书", "Tianshu"))) {
            val tv = segTabButton(lbl) { if (tab != k) syncTab(k) }
            segBtns.add(k to tv)
            addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)))
        }
    }
    card.addView(dialogHeader(kindLabel, th, centerView = seg, bottomPadDp = 12) { dlgRef?.dismiss() })

    val (qrStage, qrIv, qrSpin) = makeQrStage(th) { if (!qrLoading) startQrRef?.invoke() }
    val statusTv = TextView(this).apply { textSize = 12.5f; setTextColor(th.text2); gravity = Gravity.CENTER }
    val openBtn = dialogActionPill(tr("打开迁移页", "Open Transfer Page"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14, icon = "safari") {
        if (localUrl.isNotEmpty()) openExternalUrl(localUrl)
    }.apply {
        val sz = dp(14)
        setCompoundDrawables(MuzikoIcons.drawable(MuzikoIcons.Kind.SAFARI, th.text, sz).apply { setBounds(0, 0, sz, sz) }, null, null, null)
        compoundDrawablePadding = dp(5)
        visibility = View.GONE
    }
    qrPanel.addView(qrStage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })
    qrPanel.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(14) })
    qrPanel.addView(openBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))

    fun startQr() {
        if (qrLoading) return
        stopSession()
        val myGen = ++gen
        qrLoading = true
        val isRefresh = qrIv.drawable != null
        qrSpin.visibility = View.VISIBLE
        if (isRefresh) qrIv.alpha = 0.25f
        statusTv.setTextColor(th.text2)
        if (!isRefresh) { statusTv.text = tr("正在准备局域网传输…", "Starting local transfer…"); openBtn.visibility = View.GONE }
        runIo {
            try {
                val res = client.transferStart(kind)
                if (!alive || gen != myGen || !isUiAlive()) return@runIo
                val bmp = if (res.qrBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.qrBytes, 0, res.qrBytes.size) else null
                main.post {
                    if (!alive || gen != myGen || !isUiAlive()) return@post
                    qrLoading = false
                    val sid = res.id
                    sessionId = sid; localUrl = res.localUrl
                    qrSpin.visibility = View.GONE
                    qrStage.visibility = if (res.hasLan && bmp != null) View.VISIBLE else View.GONE
                    if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                    openBtn.visibility = if (localUrl.isNotEmpty()) View.VISIBLE else View.GONE
                    if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                    statusTv.text = if (res.hasLan) tr("扫码迁移「$kindLabel」", "Scan to transfer $kindLabel") else tr("未检测到局域网，可点击下方打开迁移页", "No LAN detected — open transfer page below")
                    scheduleQrPoll(pollHandler, 1500L, { alive && gen == myGen && sessionId == sid && sid.isNotEmpty() }, { client.transferPoll(sid) }) { pr ->
                        if (pr.received) {
                            statusTv.text = tr("已接收数据，可继续传输或关闭窗口", "Data received — continue transferring or close")
                            applyTransferImported(pr.kind.ifEmpty { kind }, pr.health, pr.vips)
                        } else if (pr.status == "expired") {
                            stopSession()
                            qrIv.alpha = 0.2f
                            statusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh")
                        }
                    }
                }
            } catch (e: Throwable) {
                main.post { if (alive && gen == myGen) { qrLoading = false; qrSpin.visibility = View.GONE; if (qrIv.drawable != null) qrIv.alpha = 0.2f; statusTv.setTextColor(th.danger); statusTv.text = e.message ?: tr("启动迁移失败", "Failed to start transfer") } }
            }
        }
    }
    startQrRef = ::startQr

    val textHint = when (kind) {
        "vip" -> tr("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste Tianshu / JSON below (contains credentials)")
        "sources" -> tr("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON / 链接导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON / URL below")
        else -> tr("复制用户数据天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy user data Tianshu to another device, or paste Tianshu / JSON below")
    }
    textPanel.addView(TextView(this).apply { text = textHint; textSize = 12.5f; setTextColor(th.text2) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
    val input = EditText(this).apply {
        hint = tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import")
        textSize = 12.5f; typeface = Typeface.MONOSPACE; setTextColor(th.text); setHintTextColor(th.text3)
        gravity = Gravity.TOP or Gravity.START; minLines = 6
        isVerticalScrollBarEnabled = true; scrollBarStyle = View.SCROLLBARS_INSIDE_INSET; overScrollMode = View.OVER_SCROLL_ALWAYS
        background = focusableBorderBg(th.bg, th.lineStrong, dp(13), th.accent)
        setPadding(dp(12), dp(10), dp(12), dp(10))
    }
    textPanel.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(8) })
    val errTv = TextView(this).apply { textSize = 12f; setTextColor(th.danger); visibility = View.GONE }
    textPanel.addView(errTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8) })
    val textFoot = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
    var copying = false
    lateinit var copyBtn: TextView
    fun syncCopyBtn() {
        val ok = !copying
        copyBtn.isEnabled = ok; copyBtn.isFocusable = ok; copyBtn.alpha = if (ok) 1f else 0.38f
    }
    copyBtn = dialogActionPill(tr("复制天书", "Copy Tianshu"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14, icon = "copy") {
        if (copying) return@dialogActionPill
        copying = true; syncCopyBtn()
        runIo {
            try {
                val exp = client.transferExport(kind)
                main.post {
                    copying = false; syncCopyBtn()
                    if (!alive) return@post
                    if (exp.empty || exp.tianshu.isEmpty()) toast(tr("当前暂无可导出内容", "Nothing to export"), isError = true)
                    else copyToClipboard(exp.tianshu)
                }
            } catch (e: Throwable) {
                main.post {
                    copying = false; syncCopyBtn()
                    if (!alive) return@post
                    toast(e.message ?: tr("导出失败", "Export failed"), isError = true)
                }
            }
        }
    }
    textFoot.addView(copyBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    textFoot.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
    var importing = false
    lateinit var impBtn: TextView
    fun syncImpBtn() {
        val ok = !importing && input.text.toString().trim().isNotEmpty()
        impBtn.isEnabled = ok; impBtn.isFocusable = ok; impBtn.alpha = if (ok) 1f else 0.38f
    }
    impBtn = dialogActionPill(tr("导入", "Import"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 16) {
        val raw = input.text.toString().trim()
        if (raw.isEmpty() || importing) return@dialogActionPill
        importing = true; errTv.visibility = View.GONE; syncImpBtn()
        runIo {
            try {
                val res = client.transferImport(kind, raw)
                main.post { importing = false; if (!isUiAlive()) return@post; if (alive) dlgRef?.dismiss(); applyTransferImported(res.kind.ifEmpty { kind }, res.health, res.vips) }
            } catch (e: Throwable) {
                main.post { importing = false; if (!alive) return@post; syncImpBtn(); errTv.text = e.message ?: tr("导入失败", "Import failed"); errTv.visibility = View.VISIBLE }
            }
        }
    }
    input.addTextChangedListener(object : android.text.TextWatcher {
        override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        override fun afterTextChanged(s: android.text.Editable?) { errTv.visibility = View.GONE; syncImpBtn() }
    })
    syncImpBtn()
    textFoot.addView(impBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    textPanel.addView(textFoot, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

    card.addView(qrPanel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    card.addView(textPanel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    if (!isPhoneSheet()) {
        card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, minOf(dp(500), modalMaxHeightPx()))
    }
    dlgRef = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card, dedupTag = dedupTag) {
        alive = false; stopSession()
    }
    syncTab(defaultTab)
}

private fun PlayerActivity.confirmAndClearPersonalData() = showConfirmDialog(
    tr("清除数据", "Clear Data"), tr("确定清空本机所有收藏、历史、歌单、进度与设置吗？此操作不可撤销。", "Clear all local favorites, history, playlists, progress, and settings? This cannot be undone."), tr("清空", "Clear")
) {
    playerService?.engine?.clearQueue()
    runIo {
        val res = userStore.clearAllData()
        main.post {
            if (!isUiAlive()) return@post
            res.onSuccess {
                applyImportedState(keepTab = true)
                toast(tr("已清除本机数据", "Local data cleared"))
            }.onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("清空失败", "Clear failed"), isError = true) }
        }
    }
}


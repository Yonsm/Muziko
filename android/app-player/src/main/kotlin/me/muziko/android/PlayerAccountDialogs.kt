package me.muziko.android

import android.animation.ValueAnimator
import android.content.Context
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
import android.widget.ScrollView
import android.widget.TextView
import me.muziko.core.MuzikoConfig

private fun PlayerActivity.applyRemoteServer(url: String, onDone: ((String?) -> Unit)? = null) {
    val trimmed = url.trim()
    fun norm(s: String): String {
        val t = s.trim().trimEnd('/')
        return if (t.isEmpty()) "" else (if (t.contains("://")) t else "http://$t").lowercase()
    }
    val cur = if (features.isRemote) norm(features.remoteUrl) else ""
    if (norm(trimmed) == cur) { onDone?.invoke(null); return }
    beginBootConnect()
    runIo {
        try {
            client.setRemote(trimmed)
            main.post {
                if (!isUiAlive()) return@post
                rawLocalTracks.clear(); localTracks.clear(); localDirs = emptyList(); localDirCounts = emptyMap(); localTotal = 0; selectedLocalDir = ""
                boards = emptyList(); activeBoardId = ""; onlineTracks = emptyList(); onlineSearchMode = false; boardError = null
                podcastFeeds = emptyList(); podcastListFeeds = emptyList(); podcastSearchResults = emptyList(); loadingPodcastUrl = null; podcastSearchMode = false; podcastError = null
                radios = emptyList(); radioPublicStations = emptyList(); radioSearchMode = false; radioSearchResults = emptyList(); vips = emptyList()
                connectAndLoad()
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

internal fun PlayerActivity.showAboutDialog(animate: Boolean = true) {
    val th = currentTheme
    var dialogRef: MuzikoCardDialog? = aboutDialog?.takeIf { it.isShowing }
    val isCompactDialog = resources.configuration.screenWidthDp < 480

    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        setPadding(dp(18), dp(16), dp(18), dp(16))
    }

    card.addView(dialogHeader(
        tr("偏好设置", "Settings"),
        th,
        bottomPadDp = 10
    ) { dialogRef?.dismiss() })

    fun settingPill(label: String, destructive: Boolean = false, active: Boolean = false, dot: Boolean = false, icon: MuzikoIcons.Kind? = null, enabled: Boolean = true, onClick: () -> Unit): TextView = TextView(this).apply {
        text = label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; minHeight = dp(34); isFocusable = enabled; isEnabled = enabled; alpha = if (enabled) 1f else 0.38f
        val fg = if (destructive) th.danger else if (active) th.accent else if (dot) th.text2 else th.text
        setTextColor(fg)
        background = if (active) focusableBorderBg(th.accentSoft, alphaColor(th.accent, 0.32f), dp(999), th.accent) else focusableBorderBg(th.card, th.line, dp(999), th.accent)
        if (dot) {
            compoundDrawablePadding = dp(5)
            setCompoundDrawables(roundRect(if (active) th.accent else alphaColor(th.text3, 0.55f), dp(3)).apply { setBounds(0, 0, dp(6), dp(6)) }, null, null, null)
        } else if (icon != null) {
            compoundDrawablePadding = dp(5)
            val sz = dp(13)
            setCompoundDrawables(MuzikoIcons.drawable(icon, fg, sz).apply { setBounds(0, 0, sz, sz) }, null, null, null)
        }
        setPadding(dp(12), 0, dp(12), 0)
        if (enabled) setOnClickListener { onClick() }
    }
    fun settingBtnRow(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        views.forEachIndexed { i, v -> addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { if (i > 0) leftMargin = dp(6) }) }
    }

    // Section 1: 应用设置（顺序与命名统一对标 Web / Apple）
    card.addView(TextView(this).apply {
        text = tr("应用设置", "Settings")
        textSize = 12.5f
        typeface = MUZIKO_MEDIUM_TYPEFACE
        setTextColor(th.text3)
        setPadding(0, 0, 0, dp(6))
    })
    val settingsCard = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = cardBorderBg(th.bg, th.line, dp(16))
        setPadding(dp(14), dp(3), dp(14), dp(3))
    }
    settingsCard.addView(aboutCustomRow(tr("界面主题", "Theme"), th, first = true) {
        val curFam = currentThemePref.family
        val curMode = currentThemePref.mode
        val isNeutral = curFam == "paper"
        fun pick(next: MuzikoThemePref) {
            currentThemePref = next
            MuzikoTheme.savePref(this@showAboutDialog, next)
            currentTheme = MuzikoTheme.resolve(this@showAboutDialog, next)
            applyTheme()
            toast(tr("已切换主题：${next.label}", "Theme: ${next.label}"))
            showAboutDialog(animate = false)
        }
        fun makeDot(top: Int, bot: Int, selected: Boolean, desc: String, enabled: Boolean = true, onClick: () -> Unit) = FrameLayout(this@showAboutDialog).apply {
            contentDescription = desc
            isFocusable = enabled
            isEnabled = enabled
            alpha = if (enabled) 1f else 0.3f
            background = focusableBg(Color.TRANSPARENT, dp(14), th.accent)
            addView(View(this@showAboutDialog).apply {
                background = MuzikoTheme.dotDrawable(top, bot, selected, th.accent, th.lineStrong, dp(1).toFloat())
            }, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
            if (enabled) setOnClickListener { onClick() }
        }
        LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(34)
            background = cardBorderBg(th.card, th.line, dp(999))
            setPadding(dp(10), 0, dp(10), 0)
            val famDots = listOf(
                Triple("red", Color.parseColor("#FA233B") to Color.parseColor("#FA233B"), tr("绯红", "Crimson")),
                Triple("green", Color.parseColor("#18B86A") to Color.parseColor("#18B86A"), tr("翠微", "Mint")),
                Triple("paper", Color.parseColor("#F1EBE0") to Color.parseColor("#9A4A1A"), tr("素笺", "Paper"))
            )
            for ((fam, cols, name) in famDots) {
                addView(makeDot(cols.first, cols.second, curFam == fam, tr("配色：$name", "Palette: $name")) {
                    pick(MuzikoThemePref.compose(fam, if (isNeutral) "auto" else curMode))
                }, LinearLayout.LayoutParams(dp(28), dp(28)))
            }
            addView(View(this@showAboutDialog).apply { setBackgroundColor(th.lineStrong) }, LinearLayout.LayoutParams(dp(1), dp(14)).apply { leftMargin = dp(5); rightMargin = dp(5) })
            val modeDots = listOf(
                Triple("light", Color.WHITE to Color.WHITE, tr("浅色", "Light")),
                Triple("dark", Color.parseColor("#18181D") to Color.parseColor("#18181D"), tr("暗色", "Dark")),
                Triple("auto", Color.parseColor("#F5F5F7") to Color.parseColor("#18181D"), tr("自动", "Auto"))
            )
            for ((m, cols, name) in modeDots) {
                addView(makeDot(cols.first, cols.second, !isNeutral && curMode == m, tr("外观：$name", "Mode: $name"), enabled = !isNeutral) {
                    pick(MuzikoThemePref.compose(curFam, m))
                }, LinearLayout.LayoutParams(dp(28), dp(28)))
            }
        }
    })
    settingsCard.addView(aboutCustomRow(tr("播放音质", "Quality"), th) {
        val qSeg = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = cardBorderBg(th.card, th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        val qBtns = ArrayList<Pair<AudioQuality, TextView>>()
        fun refreshQ(sel: AudioQuality) {
            for ((itemQ, tv) in qBtns) {
                val on = itemQ == sel
                tv.setTextColor(if (on) th.chipActiveFg else th.text2)
                tv.background = focusableBg(if (on) th.chipActiveBg else Color.TRANSPARENT, dp(999), th.accent)
            }
        }
        for (q in AudioQuality.entries) {
            val tv = TextView(this).apply {
                text = q.label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; isFocusable = true
                setPadding(dp(11), 0, dp(11), 0)
                setOnClickListener { playerService?.engine?.audioQuality = q; refreshQ(q); toast(tr("音质已切换：${q.label}", "Quality: ${q.label}")) }
            }
            qBtns.add(q to tv); qSeg.addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)))
        }
        refreshQ(playerService?.engine?.audioQuality ?: AudioQuality.HIGH)
        qSeg
    })
    val ro = features.readOnly
    settingsCard.addView(aboutCustomRow(tr("动态音源", "Sources"), th) {
        settingBtnRow(
            settingPill(tr("管理", "Manage"), icon = MuzikoIcons.Kind.SLIDERS, enabled = !ro) { showSourcesDialog(false) },
            settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("sources") }
        )
    })
    if (features.sourceMeta.any { it.supportsVip }) {
        settingsCard.addView(aboutCustomRow(tr("平台账号", "Accounts"), th) {
            settingBtnRow(
                settingPill(if (ro) tr("查看", "View") else tr("管理", "Manage"), icon = MuzikoIcons.Kind.USER) { refreshVipsAsync(); showVipDialog() },
                settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR, enabled = !ro) { showTransferDialog("vip") }
            )
        })
    }
    settingsCard.addView(aboutCustomRow(tr("用户数据", "User Data"), th) {
        settingBtnRow(
            settingPill(tr("清除", "Clear"), destructive = true, icon = MuzikoIcons.Kind.TRASH) { confirmAndClearPersonalData() },
            settingPill(tr("迁移", "Transfer"), icon = MuzikoIcons.Kind.QR) { showTransferDialog("user") }
        )
    })
    fun miniBadge(text: String, fg: Int, bg: android.graphics.drawable.Drawable) = TextView(this).apply {
        this.text = text; textSize = 11f; setTypeface(null, Typeface.BOLD); setTextColor(fg)
        gravity = Gravity.CENTER; minHeight = dp(22); maxLines = 1; ellipsize = TextUtils.TruncateAt.END
        background = bg; setPadding(dp(7), 0, dp(7), 0)
    }
    val gap = { LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) } }
    settingsCard.addView(aboutCustomRow(tr("核心服务", "Core Service"), th, flexibleValue = true) {
        LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
            if (!features.isRemote) {
                addView(TextView(this@showAboutDialog).apply {
                    text = tr("内置核心", "Built-in"); textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text)
                }, gap())
            } else {
                val webUrl = features.remoteUrl
                addView(TextView(this@showAboutDialog).apply {
                    text = webUrl.ifEmpty { tr("远程服务", "Remote") }
                    textSize = 12f; typeface = Typeface.MONOSPACE
                    setTextColor(if (webUrl.isNotEmpty()) th.accent else th.text); gravity = Gravity.END or Gravity.CENTER_VERTICAL
                    maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE
                    if (webUrl.isNotEmpty()) { isFocusable = true; background = focusableBg(Color.TRANSPARENT, dp(6), th.accent); setOnClickListener { copyToClipboard(webUrl) } }
                }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                if (features.remoteError.isNotEmpty()) {
                    addView(miniBadge(tr("未连接", "Offline"), th.danger, roundRect(alphaColor(th.danger, 0.12f), dp(11))), gap())
                } else if (ro) {
                    addView(miniBadge(tr("只读", "Read-only"), th.text2, cardBorderBg(th.card, th.line, dp(11))), gap())
                }
            }
            addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.SWITCH) { showRemoteServerDialog() })
        }
    })
    if (!features.isRemote) {
        val curPath = MuzikoConfig.getMusicDir(this)
        settingsCard.addView(aboutCustomRow(tr("曲库目录", "Music Folder"), th, flexibleValue = true) {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL or Gravity.END
                addView(TextView(this@showAboutDialog).apply {
                    text = curPath
                    textSize = 12f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(th.text)
                    maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE; gravity = Gravity.END
                }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                addView(settingPill(tr("切换", "Switch"), icon = MuzikoIcons.Kind.FOLDER) {
                    openMusicDirPicker()
                })
            }
        })
    } else {
        val proxyOn = playerService?.engine?.forceProxy ?: userStore.getForceProxy()
        settingsCard.addView(aboutCustomRow(tr("服务代理", "Server Proxy"), th) {
            settingPill(if (proxyOn) tr("开启", "On") else tr("关闭", "Off"), active = proxyOn, dot = true) {
                val next = !proxyOn
                playerService?.engine?.forceProxy = next
                if (playerService == null) userStore.setForceProxy(next)
                toast(if (next) tr("已开启服务端代理", "Server proxy enabled") else tr("已关闭服务端代理，恢复直连", "Server proxy disabled"))
                showAboutDialog(animate = false)
            }
        })
    }
    val autoUpdateOn = userStore.getAutoCheckUpdate()
    settingsCard.addView(aboutCustomRow(tr("启动时自动检查更新", "Auto-check on Launch"), th) {
        settingPill(if (autoUpdateOn) tr("开启", "On") else tr("关闭", "Off"), active = autoUpdateOn, dot = true) {
            val next = !autoUpdateOn
            userStore.setAutoCheckUpdate(next)
            toast(if (next) tr("已开启启动时自动检查更新", "Auto-check updates on launch enabled") else tr("已关闭启动时自动检查更新", "Auto-check updates on launch disabled"))
            showAboutDialog(animate = false)
        }
    })
    card.addView(settingsCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

    // Section 2: 应用信息（本机同步零闪烁，远程异步避免阻塞主线程）
    fun buildVersionValueView(versionText: String): View {
        val upd = latestUpdateInfo
        val showBadge = hasVisibleUpdateBadge() && upd != null
        val verTv = TextView(this).apply {
            text = versionText.ifEmpty { BuildConfig.VERSION_NAME }
            textSize = 12.5f
            typeface = Typeface.MONOSPACE
            setTextColor(th.text)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val badgeBtn = if (showBadge) {
            val badgeVer = displayUpdateVersion(upd!!.latestVersion)
            TextView(this).apply {
                text = tr("发现新版本 $badgeVer", "New $badgeVer")
                textSize = 11.5f
                typeface = MUZIKO_MEDIUM_TYPEFACE
                gravity = Gravity.CENTER
                minHeight = dp(28)
                maxLines = 1
                isFocusable = true
                setTextColor(th.accentFg)
                background = focusableBg(th.accent, dp(999), th.text, lightRipple = true)
                setPadding(dp(10), 0, dp(10), 0)
                setOnClickListener { showUpdateDialog(upd) }
            }
        } else null
        val checkBtn = settingPill(
            label = if (updateChecking) tr("检查中…", "Checking…") else tr("检查更新", "Check Updates"),
            enabled = !updateChecking
        ) {
            checkForUpdatesManual()
        }
        return if (isCompactDialog && badgeBtn != null) {
            LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.END
                addView(verTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(6) })
                addView(settingBtnRow(badgeBtn, checkBtn))
            }
        } else {
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
                addView(verTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
                badgeBtn?.let {
                    addView(it, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
                }
                addView(checkBtn)
            }
        }
    }

    fun appendAboutInfo(arr: org.json.JSONArray?) {
        card.addView(TextView(this).apply {
            text = tr("应用信息", "App Info")
            textSize = 12.5f
            typeface = MUZIKO_MEDIUM_TYPEFACE
            setTextColor(th.text3)
            setPadding(0, 0, 0, dp(6))
        })
        val infoCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(16))
            setPadding(dp(14), dp(3), dp(14), dp(3))
        }
        var addedVersion = false
        if (arr != null && arr.length() > 0) {
            for (i in 0 until arr.length()) {
                val r = arr.optJSONArray(i) ?: continue
                val k = r.optString(0); val v = r.optString(1); val url = r.optString(2)
                if (k.isEmpty()) continue
                val isVerRow = !addedVersion && (i == 0 || k == "程序版本" || k.equals("Version", ignoreCase = true))
                if (isVerRow) {
                    addedVersion = true
                    infoCard.addView(aboutCustomRow(k, th, first = i == 0, flexibleValue = true) { buildVersionValueView(v) })
                } else {
                    infoCard.addView(aboutInfoRow(k, if (url.isNotEmpty()) "$v ↗" else v, th, first = i == 0, mono = true, linkUrl = url.ifEmpty { null }))
                }
            }
        }
        if (!addedVersion) {
            infoCard.addView(aboutCustomRow(tr("程序版本", "Version"), th, first = true, flexibleValue = true) { buildVersionValueView(BuildConfig.VERSION_NAME) })
        }
        card.addView(infoCard, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }
    val lang = MuzikoL10n.langCode
    if (!features.isRemote) {
        appendAboutInfo(runCatching { EmbeddedCore.invoke("about", org.json.JSONObject().put("lang", lang)).optJSONArray("rows") }.getOrNull())
    } else if (features.remoteError.isEmpty()) {
        runIo {
            val arr = runCatching { EmbeddedCore.invoke("about", org.json.JSONObject().put("lang", lang)).optJSONArray("rows") }.getOrNull()
            main.post { if (isUiAlive() && dialogRef?.isShowing == true) appendAboutInfo(arr) }
        }
    } else {
        appendAboutInfo(null)
    }

    val scroll = ScrollView(this).apply {
        isVerticalScrollBarEnabled = false
        isFocusable = false
        isFillViewport = true
        addView(card)
    }

    val reuse = dialogRef
    if (reuse != null) {
        val prevScrollY = (reuse.currentContent as? ScrollView)?.scrollY ?: 0
        reuse.replaceContent(scroll, sheetBgColor = th.card)
        if (prevScrollY > 0) scroll.post { scroll.scrollTo(0, prevScrollY) }
    } else {
        val dlg = showCardDialog(scroll, animate = animate, fullScreen = true, sheetBgColor = th.card) {
            if (aboutDialog === dialogRef) aboutDialog = null
        }
        dialogRef = dlg
        aboutDialog = dlg
    }
}

private fun PlayerActivity.showSourcesDialog(initialEdit: Boolean) {
    val th = currentTheme
    var cur: MuzikoClient.SourcesResult? = null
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
    val et = EditText(this).apply {
        hint = tr("编辑 muziko.src JSON，或直接粘贴天书 / 配置链接", "Edit muziko.src JSON, or paste Tianshu / URL")
        typeface = Typeface.MONOSPACE; textSize = 12.5f; setTextColor(th.text); setHintTextColor(th.text3)
        gravity = Gravity.TOP or Gravity.START; setHorizontallyScrolling(true); isHorizontalScrollBarEnabled = true
        background = focusableBorderBg(th.bg, th.line, dp(14), th.accent)
        setPadding(dp(14), dp(12), dp(14), dp(12))
    }
    lateinit var btnCp: TextView
    lateinit var btnSw: TextView
    lateinit var btnReset: TextView
    lateinit var btnSave: TextView
    var backBtn: View? = null

    fun syncActions() {
        val ready = cur != null && !busy && !saving
        val dimUi = cur == null || dimmed
        for (b in arrayOf(btnCp, btnReset, btnSw, btnSave)) {
            b.isEnabled = ready
            b.alpha = if (dimUi) 0.38f else 1f
        }
        rowsBox.alpha = if (cur != null && dimmed) 0.55f else 1f
        et.isEnabled = ready
        backBtn?.let { it.isEnabled = !saving; it.alpha = if (saving && dimmed) 0.38f else 1f }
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
        val payload = raw ?: (cur?.json?.ifBlank { "{}" } ?: "{}")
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
                toast(e.message ?: tr("操作失败", "Failed"), isError = true)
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
        rowsScroll.visibility = if (editMode) View.GONE else View.VISIBLE
        et.visibility = if (editMode) View.VISIBLE else View.GONE
        btnSw.text = if (editMode) tr("开关", "Switches") else tr("编辑", "Edit")
        syncActions()
        val c = cur
        if (c != null && !editMode) {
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
                    setPadding(dp(8), dp(6), dp(8), dp(6))
                }
                val cb = android.widget.CheckBox(this).apply {
                    isChecked = r.on; isFocusable = true; tag = "${r.id}:sw"
                    minWidth = 0; minHeight = 0
                    buttonTintList = android.content.res.ColorStateList.valueOf(if (r.on) th.accent else th.text3)
                    background = focusableBg(Color.TRANSPARENT, dp(10), th.accent)
                    setOnClickListener {
                        if (busy || saving) { isChecked = r.on; return@setOnClickListener }
                        runOp(toggle = r.id, focusTag = "${r.id}:sw")
                    }
                }
                row.addView(cb, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(4) })
                val tv = TextView(this).apply {
                    text = r.label; textSize = 13.5f
                    typeface = if (level == 0) MUZIKO_MEDIUM_TYPEFACE else Typeface.DEFAULT
                    setTextColor(if (level == 2) th.text2 else th.text)
                    maxLines = 1; ellipsize = TextUtils.TruncateAt.END
                    setOnClickListener { runOp(toggle = r.id, focusTag = "${r.id}:sw") }
                    isFocusable = false
                }
                row.addView(tv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
                if (g.isNotEmpty()) {
                    val upBtn = makeActionBtn("↑", pos > (grpFirst[g] ?: pos), "${r.id}:up") { runOp(move = "${r.id}:up", focusTag = "${r.id}:up") }
                    val dnBtn = makeActionBtn("↓", pos < (grpLast[g] ?: pos), "${r.id}:down") { runOp(move = "${r.id}:down", focusTag = "${r.id}:down") }
                    row.addView(upBtn, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(4) })
                    row.addView(dnBtn, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(4) })
                    if (savedTag == upBtn.tag && upBtn.isEnabled) targetFocus = upBtn
                    if (savedTag == dnBtn.tag && dnBtn.isEnabled) targetFocus = dnBtn
                }
                val nextFocus = (c.rows.drop(pos + 1).firstOrNull { !it.id.startsWith("${r.id}:") && !it.id.startsWith("${r.id}.") }
                    ?: c.rows.getOrNull(pos - 1))?.let { "${it.id}:sw" }
                val delBtn = makeActionBtn("✕", r.id != "library", "${r.id}:del") { runOp(del = r.id, focusTag = nextFocus) }
                row.addView(delBtn, LinearLayout.LayoutParams(dp(28), dp(28)))
                if (firstFocus == null) firstFocus = cb
                if (savedTag == cb.tag) targetFocus = cb
                rowsBox.addView(row)
            }
            rowsScroll.post {
                if (dlgRef?.isShowing != true || editMode) return@post
                rowsScroll.scrollTo(0, prevScrollY)
                val toFocus = targetFocus ?: if (focusFirst || savedTag != null) firstFocus else null
                if (toFocus != null && (!rowsScroll.isInTouchMode || isTv)) toFocus.requestFocus()
            }
        }
    }

    btnSw = dialogPill("", th) {
        val c = cur ?: return@dialogPill
        if (busy || saving) return@dialogPill
        if (editMode) {
            val raw = et.text.toString()
            if (raw == c.json) {
                editMode = false
                render(null, false)
            } else {
                runOp(raw = raw.ifBlank { "{}" }, exitEdit = true)
            }
        } else {
            editMode = true
            render(null, false)
        }
    }
    val btnBar = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(12), 0, 0)
        btnCp = dialogPill(tr("天书", "Tianshu"), th) {
            val c = cur ?: return@dialogPill
            if (editMode) {
                val raw = et.text.toString()
                if (raw != c.json) { runOp(raw = raw.ifBlank { "{}" }, copyAfter = true); return@dialogPill }
            }
            copyToClipboard(c.tianshu.ifEmpty { "{}" })
        }
        btnReset = dialogPill(tr("默认", "Default"), th) {
            if (cur == null) return@dialogPill
            runOp(raw = "", useDefault = true)
        }
        addView(btnCp, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(8) })
        addView(btnReset, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
        addView(View(this@showSourcesDialog), LinearLayout.LayoutParams(0, 0, 1f))
        addView(btnSw, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(8) })
        btnSave = dialogPill(tr("保存", "Save"), th, primary = true) {
            val c = cur ?: return@dialogPill
            if (busy || saving) return@dialogPill
            saving = true; syncActions(); scheduleDim()
            val raw = (if (editMode) et.text.toString() else c.json).ifBlank { "{}" }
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
                        toast(e.message ?: tr("操作失败", "Failed"), isError = true)
                    }
                }
            }
        }
        addView(btnSave, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    }
    val header = dialogHeader(tr("动态音源", "Sources"), th, bottomPadDp = 10) { if (!saving) dlgRef?.dismiss() }
    backBtn = header.getChildAt(0)
    val root = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; background = sheetCardBg(th); setPadding(dp(18), dp(16), dp(18), dp(16))
        addView(header)
        addView(FrameLayout(this@showSourcesDialog).apply {
            minimumHeight = dp(420)
            addView(rowsScroll, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            addView(et, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        addView(btnBar)
    }
    render(null, cur != null && !editMode)
    dlgRef = showCardDialog(root, maxWidthDp = 560, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = false) {
        cancelDim()
    }
    if (cur == null) {
        runIo {
            runCatching { client.manageSources() }.onSuccess { res ->
                main.post {
                    if (dlgRef?.isShowing != true) return@post
                    cur = res; et.setText(res.json); render(null, !editMode)
                }
            }.onFailure { e ->
                main.post {
                    if (dlgRef?.isShowing != true) return@post
                    toast(e.message ?: tr("加载失败", "Load failed"), isError = true)
                    dlgRef?.dismiss()
                }
            }
        }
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

private fun PlayerActivity.aboutInfoRow(
    label: String,
    value: String,
    th: MuzikoTheme,
    first: Boolean = false,
    mono: Boolean = false,
    linkUrl: String? = null
): LinearLayout = aboutCustomRow(label, th, first) {
    TextView(this@aboutInfoRow).apply {
        text = value
        textSize = 12.5f
        typeface = if (mono) Typeface.MONOSPACE else MUZIKO_MEDIUM_TYPEFACE
        setTextColor(if (linkUrl != null) th.accent else th.text)
        if (linkUrl != null) {
            isFocusable = true
            background = focusableBg(Color.TRANSPARENT, dp(6), th.accent)
            setOnClickListener { openExternalUrl(linkUrl) }
        }
    }
}

private fun PlayerActivity.isPhoneSheet(): Boolean = !isTv && resources.configuration.screenWidthDp < 600

private fun PlayerActivity.sheetCardBg(th: MuzikoTheme): android.graphics.drawable.Drawable =
    if (isPhoneSheet()) android.graphics.drawable.ColorDrawable(th.card) else cardBorderBg(th.card, th.line, dp(22))

private fun PlayerActivity.showVipSubDialog(
    content: View,
    maxWidthDp: Int = 580,
    widthRatio: Float = 0.92f,
    autoFocusEmptyInput: Boolean = true,
    onCleanup: (() -> Unit)? = null
): MuzikoCardDialog {
    val th = currentTheme
    vipSubCleanup?.invoke()
    vipSubCleanup = onCleanup
    if (!isPhoneSheet()) {
        val maxH = (resources.displayMetrics.heightPixels - dp(48)).coerceAtLeast(dp(260))
        val lockH = (resources.displayMetrics.heightPixels * 0.78f).toInt().coerceIn(minOf(dp(500), maxH), maxH)
        content.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, lockH)
    }
    val existing = vipSubDialog?.takeIf { it.isShowing }
    if (existing != null) {
        existing.replaceContent(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false, autoFocusEmptyInput = autoFocusEmptyInput, sheetBgColor = th.card)
        return existing
    }
    var dlgRef: MuzikoCardDialog? = null
    val dlg = showCardDialog(content, maxWidthDp, widthRatio, canceledOnTouchOutside = false, fullScreen = true, sheetBgColor = th.card, autoFocusEmptyInput = autoFocusEmptyInput) {
        vipSubCleanup?.invoke(); vipSubCleanup = null
        if (vipSubDialog === dlgRef) vipSubDialog = null
    }
    dlgRef = dlg
    vipSubDialog = dlg
    return dlg
}

private fun PlayerActivity.vipAuthTabs(meta: SourceMeta?, name: String, active: String): View? {
    val m = meta ?: return null
    val tabs = ArrayList<Triple<String, String, () -> Unit>>(3)
    if (m.supportsQr) tabs.add(Triple("qr", tr("扫码", "Scan")) { if (active != "qr") showQrLoginDialog(m, name) })
    if (m.supportsWebLogin) tabs.add(Triple("web", tr("登录", "Web")) { if (active != "web") showWebLoginDialog(m, name) })
    tabs.add(Triple("manual", tr("凭据", "Cookie")) { if (active != "manual") showVipEditorDialog(m.id, name) })
    if (tabs.size <= 1) return null
    val th = currentTheme
    return LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        background = roundRect(th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
        for ((key, label, onClick) in tabs) {
            val on = key == active
            addView(TextView(this@vipAuthTabs).apply {
                text = label; textSize = 14f; gravity = Gravity.CENTER; isFocusable = true
                typeface = MUZIKO_MEDIUM_TYPEFACE
                setTextColor(if (on) th.text else th.text2)
                background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
                setPadding(dp(16), 0, dp(16), 0); setOnClickListener { onClick() }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)))
        }
    }
}

internal fun PlayerActivity.showVipDialog() {
    if (features.sourceMeta.none { it.supportsVip }) return
    val th = currentTheme
    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        setPadding(dp(20), dp(18), dp(20), dp(18))
    }
    val phoneSheet = isPhoneSheet()
    val maxH = (resources.displayMetrics.heightPixels - dp(48)).coerceAtLeast(dp(260))
    if (!phoneSheet) {
        card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, minOf(dp(500), maxH))
    }

    card.addView(dialogHeader(tr("平台账号", "Accounts"), th, bottomPadDp = 6) { vipDialog?.dismiss() })
    card.addView(TextView(this).apply {
        text = if (features.readOnly) {
            tr("平台账号凭据由主用户统一管理，当前可查看登录状态", "Account cookies are managed by the primary user; view status here")
        } else {
            tr("支持扫码、网页登录或输入凭据，解锁高音质、云歌单与推送", "Sign in with QR, web, or Cookie to unlock higher quality, cloud playlists, and push")
        }
        textSize = 12.5f
        setTextColor(th.text2)
        setPadding(0, 0, 0, dp(12))
    })
    val rowsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

    val canEditVip = !features.readOnly
    val vipMap = vips.associateBy { it.platform }
    val vipMetas = features.sourceMeta.filter { it.supportsVip }
    for (meta in vipMetas) {
        val pf = meta.id
        val defaultName = meta.name.ifEmpty { TrackItem.providerName(pf) }
        val vip = vipMap[pf]
        val logged = vip?.loggedIn == true
        val pfName = vip?.name ?: defaultName
        val tint = when {
            !logged -> th.text3
            vip?.tokenState == "valid" -> Color.parseColor(if (th.isDark) "#4ADE80" else "#15803D")
            vip?.tokenState == "invalid" -> th.danger
            else -> Color.parseColor(if (th.isDark) "#60A5FA" else "#1D4ED8")
        }

        // 单行排布：左 42×42 平台简称徽章 + 中单行状态（自动省略）+ 右侧操作按钮（≤ 3 个，输入凭据收口至扫码/网页子界面底部）
        val rawShort = meta.short.ifEmpty { pfName.take(2) }
        val isStamp = rawShort.length in 3..4 && rawShort.all { it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' }
        val badge = TextView(this).apply {
            text = if (isStamp) "${rawShort.take(2)}\n${rawShort.drop(2)}" else rawShort
            textSize = if (isStamp) 11f else 13f
            if (isStamp) { setLineSpacing(0f, 1.1f); letterSpacing = 0.05f }
            setTypeface(null, Typeface.BOLD)
            setTextColor(if (logged) tint else th.text3)
            gravity = Gravity.CENTER
            includeFontPadding = false
            background = if (logged) roundRect(alphaColor(tint, 0.14f), dp(12)) else cardBorderBg(th.card, th.line, dp(12))
        }
        val statusView: View = if (logged) {
            val stTxt = when (vip?.tokenState) {
                "valid" -> tr("有效", "Valid")
                "invalid" -> tr("已失效", "Expired")
                else -> tr("待验证", "Unverified")
            }
            val summary = listOfNotNull(
                vip?.vipLabel?.ifEmpty { null },
                stTxt,
                vip?.nickname?.ifEmpty { null },
                vip?.tokenReason?.ifEmpty { null }
            ).joinToString(" · ")
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(View(this@showVipDialog).apply { background = roundRect(tint, dp(3)) },
                    LinearLayout.LayoutParams(dp(6), dp(6)).apply { rightMargin = dp(6) })
                addView(TextView(this@showVipDialog).apply {
                    text = summary
                    textSize = 12.5f
                    typeface = MUZIKO_MEDIUM_TYPEFACE
                    setTextColor(tint)
                    includeFontPadding = false
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
        } else {
            TextView(this).apply {
                text = if (!canEditVip) tr("未登录 · 由主用户管理", "Not signed in · Managed by primary user") else tr("未登录", "Not signed in")
                textSize = 12.5f
                setTextColor(th.text3)
                includeFontPadding = false
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }
        }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = cardBorderBg(th.bg, th.line, dp(14))
            setPadding(dp(12), dp(10), dp(12), dp(10))
            addView(badge, LinearLayout.LayoutParams(dp(42), dp(42)).apply { rightMargin = dp(10) })
            addView(statusView, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        }
        if (canEditVip) {
            val actions = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
            }
            val pillPadX = dp(12)
            val pillGap = dp(6)
            fun addVipPill(label: String, destructive: Boolean = false, onClick: () -> Unit) {
                val btn = TextView(this).apply {
                    text = label; textSize = 13f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
                    setTextColor(if (destructive) th.danger else th.text); setSingleLine(true); isFocusable = true
                    background = focusableBorderBg(th.card, th.line, dp(999), th.accent)
                    setPadding(pillPadX, 0, pillPadX, 0); setOnClickListener { onClick() }
                }
                actions.addView(btn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)).apply {
                    if (actions.childCount > 0) leftMargin = pillGap
                })
            }
            addVipPill(if (logged) tr("更新", "Update") else tr("登录", "Sign in")) {
                if (!logged && meta?.supportsQr == true) showQrLoginDialog(meta, pfName) else showVipEditorDialog(pf, pfName)
            }
            if (logged) {
                addVipPill(tr("退出", "Sign out"), destructive = true) {
                    runIo {
                        try {
                            val updated = client.deleteVip(pf)
                            main.post {
                                if (!isUiAlive()) return@post
                                applyVips(updated, refreshOnline = true)
                                toast(tr("已退出：$pfName", "Signed out: $pfName"))
                                if (vipDialog?.isShowing == true) showVipDialog()
                            }
                        } catch (e: Throwable) {
                            main.post { toast(e.message ?: tr("退出失败", "Sign out failed"), isError = true) }
                        }
                    }
                }
            }
            row.addView(actions, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        rowsBox.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
    }
    if (!phoneSheet && maxH >= dp(500) && vipMetas.size < 5) {
        val fill = Color.argb(if (th.isDark) 10 else 6, Color.red(th.text), Color.green(th.text), Color.blue(th.text))
        repeat(5 - vipMetas.size) {
            rowsBox.addView(View(this).apply {
                background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(fill)
                    setStroke(dp(1), th.line, dp(5).toFloat(), dp(4).toFloat())
                }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(62)).apply { bottomMargin = dp(10) })
        }
    }

    card.addView(ScrollView(this).apply {
        isVerticalScrollBarEnabled = false
        isFocusable = false
        addView(rowsBox)
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

    val existing = vipDialog?.takeIf { it.isShowing }
    if (existing != null) existing.replaceContent(card, maxWidthDp = 500, sheetBgColor = th.card)
    else vipDialog = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card) { vipDialog = null }
}

private fun PlayerActivity.showQrLoginDialog(meta: SourceMeta, name: String) {
    val th = currentTheme
    val pollHandler = Handler(Looper.getMainLooper())
    var alive = true
    var gen = 0
    var sessionId = ""
    var polling = false

    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        setPadding(dp(18), dp(16), dp(18), dp(16))
    }
    card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "qr"), onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() },
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    card.addView(TextView(this).apply {
        text = tr("请使用其他设备的 $name 相关 App 扫码登录", "Scan with the $name app on another device")
        textSize = 12.5f
        setTextColor(th.text2)
        gravity = Gravity.CENTER
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) })

    var startQrRef: (() -> Unit)? = null
    val (qrStage, qrIv) = makeQrStage(th) { startQrRef?.invoke() }
    card.addView(qrStage, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(10) })

    val statusTv = TextView(this).apply {
        text = tr("正在获取二维码…", "Loading QR code…")
        textSize = 12.5f
        setTextColor(th.text2)
        gravity = Gravity.CENTER
    }
    card.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(14) })

    fun startQr() {
        pollHandler.removeCallbacksAndMessages(null)
        val myGen = ++gen
        sessionId = ""
        polling = false
        val isRefresh = qrIv.drawable != null
        statusTv.setTextColor(th.text2); statusTv.setTypeface(null, Typeface.NORMAL); statusTv.background = null; statusTv.setPadding(0, 0, 0, 0)
        if (!isRefresh) statusTv.text = tr("正在获取二维码…", "Loading QR code…")
        runIo {
            try {
                val res = client.startVipQr(meta.id)
                val bmp = if (res.imageBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.imageBytes, 0, res.imageBytes.size) else null
                main.post {
                    if (!alive || gen != myGen || !isUiAlive()) return@post
                    sessionId = res.id
                    if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                    if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                    statusTv.text = tr("等待扫码…", "Waiting for scan…")
                    val task = object : Runnable {
                        override fun run() {
                            if (!alive || gen != myGen || sessionId.isEmpty() || !isUiAlive()) return
                            if (!polling) {
                                polling = true
                                val sid = sessionId
                                runIo {
                                    try {
                                        val pr = client.pollVipQr(meta.id, sid)
                                        main.post {
                                            polling = false
                                            if (!alive || gen != myGen || sessionId != sid) return@post
                                            when (pr.status) {
                                                "scanned" -> statusTv.text = tr("已扫码，请在其他设备上确认登录", "Scanned — confirm on your device")
                                                "expired" -> { sessionId = ""; statusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh") }
                                                "failed" -> {
                                                    sessionId = ""
                                                    statusTv.setTextColor(th.danger); statusTv.setTypeface(null, Typeface.BOLD)
                                                    statusTv.background = roundRect(alphaColor(th.danger, 0.12f), dp(10)); statusTv.setPadding(dp(12), dp(8), dp(12), dp(8))
                                                    statusTv.text = pr.message.ifEmpty { tr("扫码受限，请切换上方其他登录方式", "QR login blocked — switch to another tab above") }
                                                }
                                                "ok" -> {
                                                    sessionId = ""
                                                    applyVips(pr.vips ?: vips, refreshOnline = true)
                                                    toast(tr("已登录：$name", "Signed in: $name"))
                                                    vipSubDialog?.dismiss()
                                                    if (vipDialog?.isShowing == true) showVipDialog()
                                                }
                                            }
                                        }
                                    } catch (_: Throwable) {
                                        main.post { polling = false }
                                    }
                                }
                            }
                            if (alive && gen == myGen && sessionId.isNotEmpty()) pollHandler.postDelayed(this, 2000L)
                        }
                    }
                    pollHandler.postDelayed(task, 2000L)
                }
            } catch (e: Throwable) {
                main.post {
                    if (!alive || gen != myGen) return@post
                    qrIv.alpha = 1f
                    statusTv.text = e.message ?: tr("获取二维码失败", "Failed to load QR code")
                }
            }
        }
    }
    startQrRef = ::startQr

    showVipSubDialog(card) {
        alive = false
        gen++
        sessionId = ""
        pollHandler.removeCallbacksAndMessages(null)
    }
    startQr()
}

@android.annotation.SuppressLint("SetJavaScriptEnabled")
private fun PlayerActivity.showWebLoginDialog(meta: SourceMeta, name: String) {
    val th = currentTheme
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

    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        clipToOutline = !isPhoneSheet()
        setPadding(0, dp(16), 0, 0)
    }
    card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "web"), bottomPadDp = 8, onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() }.apply {
        setPadding(dp(18), 0, dp(18), dp(8))
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    card.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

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
                    applyVips(updated, refreshOnline = true)
                    toast(tr("已登录：$name", "Signed in: $name"))
                    vipSubDialog?.dismiss()
                    if (vipDialog?.isShowing == true) showVipDialog()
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
                val popup = WebView(this@showWebLoginDialog).apply {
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
        if (isUiAlive() && webViewRef === webView) {
            setWebLoading(true)
            webView.loadUrl(entryUrl)
        }
    }
    webWrap.addView(webView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    webWrap.addView(webErrOverlay, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    webWrap.addView(webSweepBar, FrameLayout.LayoutParams(dp(80), dp(2), Gravity.TOP or Gravity.START))
    card.addView(webWrap, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    card.addView(View(this).apply { setBackgroundColor(th.line) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1))

    val foot = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
        setPadding(dp(16), dp(8), dp(16), dp(10))
    }
    foot.addView(dialogActionPill(tr("我已登录", "Read Cookie"), th.accentFg, focusableBg(th.accent, dp(18), th.text), 15) {
        tryCapture(webViewRef?.url, manual = true)
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)))
    card.addView(foot)

    val task = object : Runnable {
        override fun run() {
            if (captured || !isUiAlive()) return
            tryCapture(webViewRef?.url)
            if (!captured) pollHandler.postDelayed(this, 1500L)
        }
    }
    pollTask = task
    pollHandler.postDelayed(task, 1500L)

    showVipSubDialog(card) {
        captured = true
        webSweepAnim?.cancel(); webSweepAnim = null
        pollHandler.removeCallbacksAndMessages(null)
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
        } catch (_: Throwable) {}
    }
}

private fun PlayerActivity.applyVips(updated: List<VIPStatus>, refreshOnline: Boolean = false) {
    vips = updated
    cloudPlaylists.clear()
    updateHeaderActions()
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

internal fun PlayerActivity.dialogActionPill(label: String, fg: Int, bg: android.graphics.drawable.Drawable, hPadDp: Int = 15, onClick: () -> Unit) = TextView(this).apply {
    text = label; textSize = 13.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; setTextColor(fg); gravity = Gravity.CENTER; isFocusable = true
    background = bg; setPadding(dp(hPadDp), 0, dp(hPadDp), 0); setOnClickListener { onClick() }
}

private fun PlayerActivity.showVipEditorDialog(platform: String, name: String) {
    val th = currentTheme
    val meta = features.sourceMeta.firstOrNull { it.id == platform }
    val card = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = sheetCardBg(th)
        setPadding(dp(18), dp(16), dp(18), dp(16))
    }
    card.addView(dialogHeader(name, th, centerView = vipAuthTabs(meta, name, "manual"), onBack = { vipSubDialog?.dismiss() }) { vipSubDialog?.dismiss(); vipDialog?.dismiss() })

    if (meta != null && meta.manualHint.isNotEmpty()) {
        card.addView(TextView(this).apply {
            text = meta.manualHint
            textSize = 12.5f
            setTextColor(th.text2)
            setPadding(0, 0, 0, dp(10))
        })
    }

    val curCookie = vips.firstOrNull { it.platform == platform }?.cookie.orEmpty()
    val input = EditText(this).apply {
        hint = tr("粘贴整段 Cookie 或 Copy as cURL", "Paste full Cookie or Copy as cURL")
        if (curCookie.isNotEmpty()) setText(curCookie)
        textSize = 13.5f
        setTextColor(th.text)
        setHintTextColor(th.text3)
        gravity = Gravity.TOP or Gravity.START
        minLines = 4
        setHorizontallyScrolling(true)
        isHorizontalScrollBarEnabled = true
        isVerticalScrollBarEnabled = true
        scrollBarStyle = View.SCROLLBARS_INSIDE_INSET
        overScrollMode = View.OVER_SCROLL_ALWAYS
        background = focusableBorderBg(th.bg, th.line, dp(14), th.accent)
        setPadding(dp(12), dp(10), dp(12), dp(10))
    }
    card.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(14) })

    val btns = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
    val loginUrl = meta?.loginUrl.orEmpty()
    if (loginUrl.isNotEmpty()) {
        btns.addView(dialogActionPill(tr("打开$name ↗", "Open $name ↗"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
            openExternalUrl(loginUrl)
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
                val updated = client.saveVip(platform, cookie)
                main.post {
                    if (!isUiAlive()) return@post
                    applyVips(updated, refreshOnline = true)
                    toast(tr("$name 会员凭据已保存", "$name Cookie saved"))
                    vipSubDialog?.dismiss()
                    if (vipDialog?.isShowing == true) showVipDialog()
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
    card.addView(btns)

    val waitAsyncCookie = curCookie.isEmpty() && !features.readOnly && (vips.isEmpty() || vips.any { it.platform == platform && it.loggedIn })
    if (waitAsyncCookie) {
        refreshVipsAsync {
            val fresh = vips.firstOrNull { it.platform == platform }?.cookie.orEmpty()
            if (fresh.isNotEmpty() && input.text.isEmpty() && vipSubDialog?.isShowing == true) input.setText(fresh)
        }
    }
    showVipSubDialog(card, autoFocusEmptyInput = !waitAsyncCookie) {
        input.clearFocus()
        (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.hideSoftInputFromWindow(input.windowToken, 0)
    }
}

private fun PlayerActivity.makeQrStage(th: MuzikoTheme, onRefresh: () -> Unit): Pair<FrameLayout, ImageView> {
    val qrIv = ImageView(this).apply { scaleType = ImageView.ScaleType.FIT_CENTER; alpha = 0f }
    val qrBox = FrameLayout(this).apply {
        background = focusableBorderBg(Color.WHITE, th.line, dp(16), th.accent)
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isFocusable = true
        contentDescription = tr("点击刷新二维码", "Tap to refresh QR")
        setOnClickListener { onRefresh() }
        addView(qrIv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }
    val stage = FrameLayout(this).apply {
        val maxH = (resources.displayMetrics.heightPixels - dp(240)).coerceAtLeast(dp(120))
        val side = minOf(dp(288), (resources.displayMetrics.widthPixels * 0.68f).toInt(), maxH)
        addView(qrBox, FrameLayout.LayoutParams(side, side, Gravity.CENTER))
    }
    return stage to qrIv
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
            toast(tr("已更新动态音源", "Dynamic sources updated"))
        }
    }
    return false
}

private fun PlayerActivity.showTransferDialog(kind: String, defaultTab: String = "qr") {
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
    var polling = false
    var localUrl = ""
    var dlgRef: MuzikoCardDialog? = null

    fun stopSession() {
        gen++
        pollHandler.removeCallbacksAndMessages(null)
        polling = false
        sessionId = ""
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
        for ((k, tv) in segBtns) {
            val on = k == tab
            tv.setTextColor(if (on) th.text else th.text2)
            tv.background = focusableBg(if (on) th.card else Color.TRANSPARENT, dp(999), th.accent)
        }
        qrPanel.visibility = if (tab == "qr") View.VISIBLE else View.GONE
        textPanel.visibility = if (tab == "text") View.VISIBLE else View.GONE
        if (tab == "qr") startQrRef?.invoke() else stopSession()
    }
    val seg = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        background = roundRect(th.line, dp(999)); setPadding(dp(3), dp(3), dp(3), dp(3))
        for ((k, lbl) in listOf("qr" to tr("扫码", "Scan"), "text" to tr("天书", "Tianshu"))) {
            val tv = TextView(this@showTransferDialog).apply {
                text = lbl; textSize = 14f; gravity = Gravity.CENTER; isFocusable = true; typeface = MUZIKO_MEDIUM_TYPEFACE
                setPadding(dp(16), 0, dp(16), 0); setOnClickListener { if (tab != k) syncTab(k) }
            }
            segBtns.add(k to tv)
            addView(tv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)))
        }
    }
    card.addView(dialogHeader(kindLabel, th, centerView = seg, bottomPadDp = 12) { dlgRef?.dismiss() })

    val (qrStage, qrIv) = makeQrStage(th) { startQrRef?.invoke() }
    val statusTv = TextView(this).apply { textSize = 12.5f; setTextColor(th.text2); gravity = Gravity.CENTER }
    val openBtn = dialogActionPill(tr("打开迁移页", "Open Transfer Page"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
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
        stopSession()
        val myGen = ++gen
        val isRefresh = qrIv.drawable != null
        statusTv.setTextColor(th.text2)
        if (!isRefresh) { statusTv.text = tr("正在准备局域网传输…", "Starting local transfer…"); openBtn.visibility = View.GONE }
        runIo {
            try {
                val res = client.transferStart(kind)
                if (!alive || gen != myGen || !isUiAlive()) return@runIo
                val bmp = if (res.qrBytes.isNotEmpty()) android.graphics.BitmapFactory.decodeByteArray(res.qrBytes, 0, res.qrBytes.size) else null
                main.post {
                    if (!alive || gen != myGen || !isUiAlive()) return@post
                    sessionId = res.id; localUrl = res.localUrl
                    qrStage.visibility = if (res.hasLan && bmp != null) View.VISIBLE else View.GONE
                    if (bmp != null) { qrIv.setImageBitmap(bmp); qrIv.alpha = 1f }
                    openBtn.visibility = if (localUrl.isNotEmpty()) View.VISIBLE else View.GONE
                    if (isRefresh) toast(tr("二维码已刷新", "QR refreshed"))
                    statusTv.text = if (res.hasLan) tr("扫码迁移「$kindLabel」", "Scan to transfer $kindLabel") else tr("未检测到局域网，可点击下方打开迁移页", "No LAN detected — open transfer page below")
                    val task = object : Runnable {
                        override fun run() {
                            if (!alive || gen != myGen || sessionId.isEmpty() || !isUiAlive()) return
                            if (!polling) {
                                polling = true
                                val sid = sessionId
                                runIo {
                                    try {
                                        val pr = client.transferPoll(sid)
                                        main.post {
                                            polling = false
                                            if (!alive || gen != myGen || sessionId != sid) return@post
                                            if (pr.received) {
                                                statusTv.text = tr("已接收数据，可继续传输或关闭窗口", "Data received — continue transferring or close")
                                                applyTransferImported(pr.kind.ifEmpty { kind }, pr.health, pr.vips)
                                            } else if (pr.status == "expired") {
                                                stopSession()
                                                statusTv.text = tr("二维码已过期，点击二维码刷新", "QR expired — tap QR to refresh")
                                            }
                                        }
                                    } catch (_: Throwable) { main.post { polling = false } }
                                }
                            }
                            if (alive && gen == myGen && sessionId.isNotEmpty()) pollHandler.postDelayed(this, 1500L)
                        }
                    }
                    pollHandler.postDelayed(task, 1500L)
                }
            } catch (e: Throwable) {
                main.post { if (alive && gen == myGen) { statusTv.setTextColor(th.danger); statusTv.text = e.message ?: tr("启动迁移失败", "Failed to start transfer") } }
            }
        }
    }
    startQrRef = ::startQr

    val textHint = when (kind) {
        "vip" -> tr("复制平台账号天书到其他设备，或在下方粘贴天书 / JSON 导入（含登录凭据，请勿泄露）", "Copy account Tianshu to another device, or paste below (contains credentials)")
        "sources" -> tr("复制动态音源天书到其他设备，或在下方粘贴天书 / JSON / 链接导入", "Copy sources Tianshu to another device, or paste Tianshu / JSON / URL below")
        else -> tr("复制用户数据天书到其他设备，或在下方粘贴天书 / JSON 导入", "Copy user data Tianshu to another device, or paste below")
    }
    textPanel.addView(TextView(this).apply { text = textHint; textSize = 12.5f; setTextColor(th.text2) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
    val input = EditText(this).apply {
        hint = tr("粘贴天书或 JSON 导入", "Paste Tianshu or JSON to import")
        textSize = 12.5f; typeface = Typeface.MONOSPACE; setTextColor(th.text); setHintTextColor(th.text3)
        gravity = Gravity.TOP or Gravity.START; minLines = 6; setHorizontallyScrolling(true); isHorizontalScrollBarEnabled = true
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
    copyBtn = dialogActionPill(tr("复制天书", "Copy Tianshu"), th.text, focusableBorderBg(th.card, th.line, dp(18), th.accent), 14) {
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
    if (!isPhoneSheet()) card.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(500))
    dlgRef = showCardDialog(card, maxWidthDp = 500, fullScreen = true, sheetBgColor = th.card) {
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
                toast(tr("已清空本机数据", "Local data cleared"))
            }.onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("清空失败", "Clear failed"), isError = true) }
        }
    }
}


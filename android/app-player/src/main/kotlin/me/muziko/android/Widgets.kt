package me.muziko.android

import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import android.widget.TextView

internal fun Context.dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

/** 是否为 Android TV / 机顶盒等非触摸大屏设备。 */
internal fun Context.isTelevision(): Boolean {
    if (packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_LEANBACK)) return true
    val uiMode = getSystemService(Context.UI_MODE_SERVICE) as? android.app.UiModeManager
    return uiMode?.currentModeType == android.content.res.Configuration.UI_MODE_TYPE_TELEVISION
}

/** 收集视图树内所有可见且可聚焦的可操作控件（跳过滚动容器本身，尊重 FOCUS_BLOCK_DESCENDANTS）。 */
internal fun View.collectFocusables(): List<View> {
    val out = ArrayList<View>()
    fun walk(v: View) {
        if (v.visibility != View.VISIBLE) return
        val isScrollContainer = v is ScrollView || v is android.widget.HorizontalScrollView
        if (!isScrollContainer && v.isFocusable && v.isEnabled) {
            out.add(v)
            if (v !is ViewGroup || v.descendantFocusability == ViewGroup.FOCUS_BLOCK_DESCENDANTS) return
        }
        if (v is ViewGroup && v.descendantFocusability != ViewGroup.FOCUS_BLOCK_DESCENDANTS) {
            for (i in 0 until v.childCount) walk(v.getChildAt(i))
        }
    }
    walk(this)
    return out
}

internal fun View.focusKey(): String? =
    (this as? TextView)?.text?.toString()?.takeIf { it.isNotBlank() }
        ?: contentDescription?.toString()?.takeIf { it.isNotBlank() }

private fun focusFillColor(baseColor: Int, strokeColor: Int): Int =
    if (baseColor != Color.TRANSPARENT) baseColor
    else Color.argb(30, Color.red(strokeColor), Color.green(strokeColor), Color.blue(strokeColor))

internal fun MuzikoTheme.subtleCircleColor(): Int =
    Color.argb(if (isDark) 9 else 7, Color.red(text), Color.green(text), Color.blue(text))

internal fun roundRect(color: Int, radius: Int) = GradientDrawable().apply {
    setColor(color)
    cornerRadius = radius.toFloat()
}

internal fun Context.segTrack(t: MuzikoTheme? = null, padDp: Int = 3) = LinearLayout(this).apply {
    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
    setPadding(dp(padDp), dp(padDp), dp(padDp), dp(padDp))
    if (t != null) background = roundRect(t.line, dp(999))
}

internal fun Context.segTabButton(label: String, textSp: Float = 13.5f, padHDp: Int = 16, onClick: () -> Unit) = TextView(this).apply {
    text = label; textSize = textSp; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER
    setSingleLine(true); isFocusable = true; setPadding(dp(padHDp), 0, dp(padHDp), 0)
    setOnClickListener { onClick() }
}

internal fun Context.styleSegTab(btn: TextView, active: Boolean, t: MuzikoTheme, locked: Boolean = false, chipStyle: Boolean = false) {
    val fill = if (locked || !active) Color.TRANSPARENT else if (chipStyle) t.text else t.card
    btn.background = focusableBg(fill, dp(999), t.accent, ripple = false)
    btn.setTextColor(if (locked) t.text2 else if (active) (if (chipStyle) t.card else t.text) else t.text2)
}

internal fun Context.cardBorderBg(fillColor: Int, strokeColor: Int, radius: Int) = GradientDrawable().apply {
    setColor(fillColor)
    cornerRadius = radius.toFloat()
    setStroke(dp(1), strokeColor)
}

private fun hoverTintColor(baseColor: Int, light: Boolean): Int {
    if (baseColor == Color.TRANSPARENT) return Color.argb(24, 128, 128, 128)
    val mix = if (light) 255 else if (0.299 * Color.red(baseColor) + 0.587 * Color.green(baseColor) + 0.114 * Color.blue(baseColor) < 128.0) 255 else 0
    val f = if (light) 0.14f else 0.08f
    val r = (Color.red(baseColor) + (mix - Color.red(baseColor)) * f).toInt().coerceIn(0, 255)
    val g = (Color.green(baseColor) + (mix - Color.green(baseColor)) * f).toInt().coerceIn(0, 255)
    val b = (Color.blue(baseColor) + (mix - Color.blue(baseColor)) * f).toInt().coerceIn(0, 255)
    return Color.argb(Color.alpha(baseColor), r, g, b)
}

internal fun Context.focusableBg(color: Int, radius: Int, strokeColor: Int, lightRipple: Boolean = false, ripple: Boolean = true): Drawable {
    val focused = GradientDrawable().apply {
        setColor(focusFillColor(color, strokeColor))
        cornerRadius = radius.toFloat()
        setStroke(dp(if (isTelevision()) 3 else 2), strokeColor)
    }
    val hovered = roundRect(hoverTintColor(color, lightRipple), radius)
    val base = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_focused), focused)
        addState(intArrayOf(android.R.attr.state_hovered), hovered)
        addState(intArrayOf(), roundRect(color, radius))
    }
    return if (ripple) wrapRipple(base, radius, lightRipple) else base
}

internal fun Context.focusableBorderBg(fillColor: Int, borderColor: Int, radius: Int, focusStroke: Int): Drawable {
    val focused = GradientDrawable().apply {
        setColor(focusFillColor(fillColor, focusStroke))
        cornerRadius = radius.toFloat()
        setStroke(dp(if (isTelevision()) 3 else 2), focusStroke)
    }
    val hovered = cardBorderBg(hoverTintColor(fillColor, false), borderColor, radius)
    val base = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_focused), focused)
        addState(intArrayOf(android.R.attr.state_hovered), hovered)
        addState(intArrayOf(), cardBorderBg(fillColor, borderColor, radius))
    }
    return wrapRipple(base, radius)
}

private fun wrapRipple(content: Drawable, radius: Int, lightRipple: Boolean = false): Drawable {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP) return content
    val rippleColor = ColorStateList.valueOf(if (lightRipple) Color.argb(64, 255, 255, 255) else Color.argb(46, 128, 128, 128))
    val mask = roundRect(Color.WHITE, radius)
    return RippleDrawable(rippleColor, content, mask)
}

/** 统一全端爱心图标渲染（对齐 Web 24x24 SVG 描边/实心心）。 */
internal fun Context.bindHeartIcon(iv: ImageView, fav: Boolean, th: MuzikoTheme, sizeDp: Int = 18) {
    val color = if (fav) th.accent else th.text3
    val key = ((if (fav) 1L else 0L) shl 40) or ((sizeDp.toLong() and 0xFFL) shl 32) or (color.toLong() and 0xFFFFFFFFL)
    if (iv.tag != key) {
        iv.tag = key
        iv.setImageDrawable(
            MuzikoIcons.drawable(
                if (fav) MuzikoIcons.Kind.HEART_FILLED else MuzikoIcons.Kind.HEART_OUTLINE,
                color,
                dp(sizeDp)
            )
        )
    }
}

/** 轻弹点击反馈（用于收藏爱心、主播放键等高频交互）。 */
internal fun animatePop(view: View) {
    view.animate().cancel()
    view.scaleX = 0.86f
    view.scaleY = 0.86f
    view.animate()
        .scaleX(1.12f)
        .scaleY(1.12f)
        .setDuration(90L)
        .withEndAction {
            view.animate().scaleX(1f).scaleY(1f).setDuration(110L).start()
        }
        .start()
}

private const val TAG_BREATH_ANIM = 0x7f0e0010

/** 主播放键缓冲呼吸态（对齐 Web .play-main.loading 与 Apple 涟漪呼吸反馈）。 */
internal fun syncBreathing(view: View, active: Boolean, restAlpha: Float = 1f) {
    val cur = view.getTag(TAG_BREATH_ANIM) as? ObjectAnimator
    if (active) {
        if (cur?.isRunning == true) return
        cur?.cancel()
        val anim = ObjectAnimator.ofPropertyValuesHolder(
            view,
            android.animation.PropertyValuesHolder.ofFloat(View.ALPHA, 1f, 0.55f),
            android.animation.PropertyValuesHolder.ofFloat(View.SCALE_X, 1f, 0.92f),
            android.animation.PropertyValuesHolder.ofFloat(View.SCALE_Y, 1f, 0.92f)
        ).apply {
            duration = 550L; repeatMode = ValueAnimator.REVERSE; repeatCount = ValueAnimator.INFINITE
        }
        view.setTag(TAG_BREATH_ANIM, anim)
        anim.start()
    } else {
        cur?.cancel()
        view.setTag(TAG_BREATH_ANIM, null)
        view.alpha = restAlpha
        view.scaleX = 1f
        view.scaleY = 1f
    }
}

/** 面板/Tab 切换过渡动效（自动取消前序动画防止连点残留）。 */
internal fun Context.animatePanelEnter(view: View, fromRight: Boolean = true, distanceDp: Int = 14) {
    view.animate().cancel()
    val shift = dp(distanceDp).toFloat() * (if (fromRight) 1f else -1f)
    view.alpha = 0f
    view.translationX = shift
    view.animate()
        .alpha(1f)
        .translationX(0f)
        .setDuration(190L)
        .setInterpolator(DecelerateInterpolator(1.6f))
        .start()
}

internal val MUZIKO_MEDIUM_TYPEFACE: Typeface by lazy { Typeface.create("sans-serif-medium", Typeface.NORMAL) }

internal fun Context.chipView(
    label: String,
    active: Boolean,
    th: MuzikoTheme,
    radiusDp: Int = 16,
    textSizeSp: Float = 12.5f,
    icon: MuzikoIcons.Kind? = null,
    onClick: (View) -> Unit
): TextView = TextView(this).apply {
    text = label
    textSize = textSizeSp
    val fg = if (active) th.chipActiveFg else th.text2
    setTextColor(fg)
    icon?.let {
        compoundDrawablePadding = dp(4)
        setCompoundDrawablesWithIntrinsicBounds(MuzikoIcons.drawable(it, fg, dp(13)), null, null, null)
    }
    isSelected = active
    typeface = MUZIKO_MEDIUM_TYPEFACE
    isFocusable = true
    background = if (active) focusableBg(th.chipActiveBg, dp(radiusDp), th.accent)
    else focusableBorderBg(th.card, th.line, dp(radiusDp), th.accent)
    setPadding(dp(12), dp(6), dp(12), dp(6))
    setOnClickListener { onClick(it) }
}

internal fun Activity.dialogHeader(
    title: String,
    th: MuzikoTheme,
    leading: View? = null,
    subtitle: String? = null,
    centerView: View? = null,
    titleSizeSp: Float = 17f,
    bottomPadDp: Int = 8,
    onBack: (() -> Unit)? = null,
    onClose: () -> Unit
): LinearLayout = LinearLayout(this).apply {
    orientation = LinearLayout.HORIZONTAL
    gravity = Gravity.CENTER_VERTICAL
    setPadding(0, 0, 0, dp(bottomPadDp))
    fun circleBtn(kind: MuzikoIcons.Kind, cd: String, iconDp: Int, action: () -> Unit) = ImageView(this@dialogHeader).apply {
        scaleType = ImageView.ScaleType.CENTER
        setImageDrawable(MuzikoIcons.drawable(kind, th.text2, dp(iconDp)))
        contentDescription = cd
        isFocusable = true
        background = focusableBg(th.subtleCircleColor(), dp(20), th.accent)
        setOnClickListener { action() }
    }
    if (leading != null) {
        addView(leading)
        val titleRow = LinearLayout(this@dialogHeader).apply {
            orientation = LinearLayout.HORIZONTAL
            isBaselineAligned = true
            addView(TextView(this@dialogHeader).apply {
                text = title
                textSize = titleSizeSp
                setTypeface(null, Typeface.BOLD)
                setTextColor(th.text)
                maxLines = 1
            })
            if (!subtitle.isNullOrEmpty()) {
                addView(TextView(this@dialogHeader).apply {
                    text = subtitle
                    textSize = 12.5f
                    setTextColor(th.text3)
                    maxLines = 1
                    ellipsize = android.text.TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(10) })
            }
        }
        addView(titleRow, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
    } else {
        addView(
            circleBtn(MuzikoIcons.Kind.BACK, tr("返回", "Back"), 18, onBack ?: onClose),
            LinearLayout.LayoutParams(dp(40), dp(40))
        )
        val centerSlot: View = if (centerView != null) {
            FrameLayout(this@dialogHeader).apply {
                addView(centerView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
            }
        } else {
            TextView(this@dialogHeader).apply {
                text = title
                textSize = titleSizeSp
                setTypeface(null, Typeface.BOLD)
                setTextColor(th.text)
                gravity = Gravity.CENTER
                maxLines = 1
                ellipsize = android.text.TextUtils.TruncateAt.END
            }
        }
        addView(centerSlot, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = dp(6); rightMargin = dp(6)
        })
        addView(View(this@dialogHeader), LinearLayout.LayoutParams(dp(40), dp(40)))
    }
}

private val DIALOG_ENTER_INTERP = android.view.animation.PathInterpolator(0.22f, 1f, 0.36f, 1f)
private val DIALOG_EXIT_INTERP = android.view.animation.PathInterpolator(0.4f, 0f, 1f, 1f)

internal fun Context.animateDialogEnter(target: View, onEnd: (() -> Unit)? = null) {
    target.animate().cancel()
    target.alpha = 0f
    target.scaleX = 0.96f
    target.scaleY = 0.96f
    target.translationY = dp(12).toFloat()
    val startAnim = {
        target.animate()
            .alpha(1f).scaleX(1f).scaleY(1f).translationY(0f)
            .setDuration(240L).setInterpolator(DIALOG_ENTER_INTERP).withLayer()
            .withEndAction { onEnd?.invoke() }
            .start()
    }
    val vto = target.viewTreeObserver
    if (vto.isAlive) {
        vto.addOnPreDrawListener(object : android.view.ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (target.viewTreeObserver.isAlive) target.viewTreeObserver.removeOnPreDrawListener(this)
                startAnim()
                return true
            }
        })
    } else startAnim()
}

internal fun Context.animateDialogExit(target: View, onEnd: () -> Unit) {
    target.animate().cancel()
    target.animate()
        .alpha(0f).scaleX(0.97f).scaleY(0.97f).translationY(dp(10).toFloat())
        .setDuration(160L).setInterpolator(DIALOG_EXIT_INTERP).withLayer()
        .withEndAction(onEnd)
        .start()
}

internal fun android.view.Window.applySystemBars(statusColor: Int, navColor: Int, isDark: Boolean) {
    addFlags(android.view.WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
    @Suppress("DEPRECATION")
    statusBarColor = statusColor
    @Suppress("DEPRECATION")
    navigationBarColor = navColor
    if (Build.VERSION.SDK_INT >= 29) isNavigationBarContrastEnforced = false
    if (Build.VERSION.SDK_INT >= 30) {
        val mask = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
            android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        insetsController?.setSystemBarsAppearance(if (isDark) 0 else mask, mask)
    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
        @Suppress("DEPRECATION")
        val lightMask = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
        } else {
            View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
        }
        @Suppress("DEPRECATION")
        val flags = decorView.systemUiVisibility
        @Suppress("DEPRECATION")
        decorView.systemUiVisibility = if (isDark) flags and lightMask.inv() else flags or lightMask
    }
}

internal fun Activity.modalMaxHeightPx(insetDp: Int = 48): Int =
    (resources.displayMetrics.heightPixels - dp(insetDp)).coerceAtLeast(dp(260))

internal class MuzikoCardDialog(
    private val host: Activity,
    private var content: View,
    private var maxWidthDp: Int,
    private var widthRatio: Float,
    private val animate: Boolean,
    private val initialFocus: View? = null,
    private val fullScreen: Boolean = true,
    private var sheetBgColor: Int = Color.TRANSPARENT,
    private var autoFocusEmptyInput: Boolean = true,
    val dialogTag: String? = null
) : Dialog(host, if (fullScreen && !host.isTelevision()) android.R.style.Theme_Material_Light_NoActionBar else 0) {
    private var animatingOut = false
    private var cancelableFlag = true
    private var backInvokedCb: Any? = null
    val isInteractive: Boolean get() = isShowing && !animatingOut

    override fun setCancelable(flag: Boolean) {
        cancelableFlag = flag
        super.setCancelable(flag)
    }
    private val isFullSheet: Boolean
        get() = fullScreen && !host.isTelevision()

    companion object {
        private val activeDialogs = ArrayList<MuzikoCardDialog>()
        fun topAnchorView(activity: Activity): View? =
            activeDialogs.lastOrNull { it.host === activity && it.isInteractive }
                ?.window?.decorView?.takeIf { it.windowToken != null }
        fun findInteractiveByTag(activity: Activity, tag: String): MuzikoCardDialog? =
            activeDialogs.lastOrNull { it.host === activity && it.isInteractive && it.dialogTag == tag }
        fun isTagShowing(activity: Activity, tag: String): Boolean =
            findInteractiveByTag(activity, tag) != null
    }
    private val box = object : FrameLayout(host) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            if (isFullSheet) {
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
                return
            }
            val w = minOf((host.resources.displayMetrics.widthPixels * widthRatio).toInt(), host.dp(maxWidthDp))
            val lp = content.layoutParams
            val origH = lp?.height ?: 0
            val clamped = origH > 0 && MeasureSpec.getMode(heightMeasureSpec) != MeasureSpec.UNSPECIFIED && origH > MeasureSpec.getSize(heightMeasureSpec)
            if (clamped) lp.height = MeasureSpec.getSize(heightMeasureSpec)
            super.onMeasure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), heightMeasureSpec)
            if (clamped) lp.height = origH
        }
    }.apply {
        if (isFullSheet) {
            setOnApplyWindowInsetsListener { v, insets ->
                if (Build.VERSION.SDK_INT >= 30) {
                    val ins = insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime())
                    v.setPadding(ins.left, ins.top, ins.right, ins.bottom)
                } else {
                    @Suppress("DEPRECATION")
                    v.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
                }
                insets
            }
            addView(content, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        } else {
            addView(content)
        }
    }
    val currentContent: View get() = content

    private fun applySheetTheme() {
        val bg = if (isFullSheet && sheetBgColor != Color.TRANSPARENT) sheetBgColor else Color.TRANSPARENT
        box.setBackgroundColor(bg)
        window?.setBackgroundDrawable(ColorDrawable(bg))
        if (bg != Color.TRANSPARENT) {
            val isDarkSheet = (0.299 * Color.red(bg) + 0.587 * Color.green(bg) + 0.114 * Color.blue(bg)) < 128.0
            window?.applySystemBars(bg, bg, isDarkSheet)
        }
    }

    fun replaceContent(
        newContent: View,
        maxWidthDp: Int = this.maxWidthDp,
        widthRatio: Float = this.widthRatio,
        canceledOnTouchOutside: Boolean? = null,
        autoFocusEmptyInput: Boolean = true,
        sheetBgColor: Int = this.sheetBgColor
    ) {
        animatingOut = false
        content.animate().cancel()
        val hadFocus = box.hasFocus()
        var savedKey: String? = null
        var savedIdx = -1
        if (hadFocus) {
            val cur = box.findFocus()
            if (cur != null) {
                savedKey = cur.focusKey()
                savedIdx = content.collectFocusables().indexOf(cur)
            }
        }
        this.maxWidthDp = maxWidthDp
        this.widthRatio = widthRatio
        this.autoFocusEmptyInput = autoFocusEmptyInput
        this.sheetBgColor = sheetBgColor
        if (canceledOnTouchOutside != null) setCanceledOnTouchOutside(canceledOnTouchOutside)
        content = newContent
        box.removeAllViews()
        if (isFullSheet) {
            box.addView(newContent, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        } else {
            box.addView(newContent)
        }
        applySheetTheme()
        if (hadFocus && (!box.isInTouchMode || host.isTelevision())) {
            box.post {
                if (!isShowing) return@post
                val nextList = newContent.collectFocusables()
                if (nextList.isEmpty()) return@post
                val match = savedKey?.let { k -> nextList.firstOrNull { it.focusKey() == k } }
                    ?: nextList[savedIdx.coerceIn(0, nextList.lastIndex)]
                match.requestFocus()
            }
        } else {
            box.post { if (isShowing) focusEmptyInputIfAny() }
        }
    }

    private var pendingImeTarget: EditText? = null

    private fun showIme(edit: EditText) {
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            edit.windowInsetsController?.show(android.view.WindowInsets.Type.ime())
        }
        (host.getSystemService(Context.INPUT_METHOD_SERVICE) as? android.view.inputmethod.InputMethodManager)
            ?.showSoftInput(edit, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
    }

    private fun focusEmptyInputIfAny(): Boolean {
        if (!autoFocusEmptyInput) return false
        val edit = content.collectFocusables().firstOrNull { it is EditText && it.text.isEmpty() } as? EditText ?: return false
        window?.clearFlags(android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or android.view.WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
        edit.requestFocus()
        if (!host.isTelevision()) {
            if (edit.hasWindowFocus()) showIme(edit) else pendingImeTarget = edit
        }
        return true
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        val edit = if (hasFocus) pendingImeTarget else null
        if (edit != null) {
            pendingImeTarget = null
            if (isShowing && edit.isAttachedToWindow && edit.hasFocus()) edit.post { showIme(edit) }
        }
    }

    fun dismissImmediate() {
        pendingImeTarget = null
        animatingOut = false
        content.animate().cancel()
        if (isShowing) super.dismiss()
    }

    override fun show() {
        animatingOut = false
        pendingImeTarget = null
        val full = isFullSheet
        val wantIme = autoFocusEmptyInput && !host.isTelevision() && content.collectFocusables().any { it is EditText && it.text.isEmpty() }
        window?.setWindowAnimations(0)
        window?.setBackgroundDrawable(ColorDrawable(if (full && sheetBgColor != Color.TRANSPARENT) sheetBgColor else Color.TRANSPARENT))
        window?.setDimAmount(if (full) 0f else 0.42f)
        @Suppress("DEPRECATION")
        val softMode = android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or
            (if (wantIme) android.view.WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE else 0)
        window?.setSoftInputMode(softMode)
        super.show()
        if (Build.VERSION.SDK_INT >= 33 && backInvokedCb == null) {
            val cb = android.window.OnBackInvokedCallback { if (cancelableFlag) cancel() }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb)
            backInvokedCb = cb
        }
        activeDialogs.removeAll { it === this || it.host.isDestroyed }
        activeDialogs.add(this)
        if (full) {
            window?.decorView?.setPadding(0, 0, 0, 0)
            window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            applySheetTheme()
            if (Build.VERSION.SDK_INT >= 30) window?.setDecorFitsSystemWindows(false)
            box.requestApplyInsets()
        } else {
            window?.decorView?.setPadding(0, host.dp(8), 0, host.dp(8))
            window?.setLayout(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        }
        if (animate) host.animateDialogEnter(content)
        box.post {
            if (!isShowing) return@post
            if (focusEmptyInputIfAny()) return@post
            if (!box.isInTouchMode || host.isTelevision()) {
                val preferred = initialFocus?.takeIf { it.isShown && it.isFocusable && it.isEnabled }
                if (preferred != null) preferred.requestFocus()
                else {
                    val cur = box.findFocus()
                    val closeLabel = tr("关闭", "Close")
                    val backLabel = tr("返回", "Back")
                    if (cur == null || cur.contentDescription == closeLabel || cur.contentDescription == backLabel) {
                        val items = content.collectFocusables()
                        (items.firstOrNull { it.contentDescription != closeLabel && it.contentDescription != backLabel } ?: items.firstOrNull())?.requestFocus()
                    }
                }
            }
        }
    }

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (event.action == android.view.KeyEvent.ACTION_DOWN) {
            if (event.keyCode == android.view.KeyEvent.KEYCODE_ESCAPE) {
                if (Build.VERSION.SDK_INT >= 33) {
                    if (cancelableFlag) cancel()
                } else {
                    @Suppress("DEPRECATION")
                    onBackPressed()
                }
                return true
            }
            val edit = currentFocus as? EditText
            if (edit != null && (event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_UP || event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_DOWN)) {
                val up = event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_UP
                val len = edit.length()
                val layout = edit.layout
                val atEdge = len == 0 || layout == null || if (up) {
                    layout.getLineForOffset(edit.selectionStart.coerceIn(0, len)) == 0
                } else {
                    layout.getLineForOffset(edit.selectionEnd.coerceIn(0, len)) >= (layout.lineCount - 1).coerceAtLeast(0)
                }
                if (atEdge) {
                    val next = android.view.FocusFinder.getInstance().findNextFocus(box, edit, if (up) View.FOCUS_UP else View.FOCUS_DOWN)
                    if (next != null && next !== edit && next.requestFocus()) return true
                }
            }
            if ((event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_LEFT || event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_RIGHT) && event.hasNoModifiers()) {
                val cur = currentFocus; val fwd = event.keyCode == android.view.KeyEvent.KEYCODE_DPAD_RIGHT
                if (cur != null && (edit == null || (!fwd && edit.selectionStart <= 0) || (fwd && edit.selectionEnd >= edit.length()))) {
                    var row: ViewGroup? = null; var sc: ScrollView? = null; var p = cur.parent as? View
                    while (p != null && p !== box) {
                        if (p is LinearLayout && p.orientation == LinearLayout.HORIZONTAL) row = p
                        if (p is ScrollView && sc == null) sc = p; p = p.parent as? View
                    }
                    val items = row?.collectFocusables().orEmpty(); val i = items.indexOf(cur)
                    if (i >= 0 || (sc != null && edit == null)) {
                        val next = (if (i >= 0) items.getOrNull(i + if (fwd) 1 else -1) else null) ?: sc?.let { s ->
                            val all = content.collectFocusables(); val si = s.collectFocusables()
                            all.getOrNull(if (fwd) all.indexOf(si.lastOrNull()) + 1 else all.indexOf(si.firstOrNull()) - 1)
                        }
                        next?.requestFocus(); return true
                    }
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onStop() {
        if (Build.VERSION.SDK_INT >= 33) {
            (backInvokedCb as? android.window.OnBackInvokedCallback)?.let {
                onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it)
            }
            backInvokedCb = null
        }
        activeDialogs.remove(this)
        super.onStop()
    }

    override fun dismiss() {
        pendingImeTarget = null
        val imm = host.getSystemService(Context.INPUT_METHOD_SERVICE) as? android.view.inputmethod.InputMethodManager
        val token = currentFocus?.windowToken ?: box.windowToken
        if (token != null) imm?.hideSoftInputFromWindow(token, 0)
        if (animatingOut || !isShowing) {
            if (isShowing) super.dismiss()
            return
        }
        animatingOut = true
        host.animateDialogExit(content) {
            animatingOut = false
            if (isShowing && !host.isFinishing && !host.isDestroyed) super.dismiss()
        }
    }

    init {
        requestWindowFeature(android.view.Window.FEATURE_NO_TITLE)
        setContentView(box)
    }
}

internal fun Activity.showCardDialog(
    content: View,
    maxWidthDp: Int = 520,
    widthRatio: Float = 0.92f,
    canceledOnTouchOutside: Boolean = true,
    animate: Boolean = true,
    initialFocus: View? = null,
    fullScreen: Boolean = true,
    sheetBgColor: Int = Color.TRANSPARENT,
    autoFocusEmptyInput: Boolean = true,
    dedupTag: String? = null,
    onDismiss: (() -> Unit)? = null
): MuzikoCardDialog {
    if (dedupTag != null) {
        MuzikoCardDialog.findInteractiveByTag(this, dedupTag)?.let { return it }
    }
    return MuzikoCardDialog(this, content, maxWidthDp, widthRatio, animate, initialFocus, fullScreen, sheetBgColor, autoFocusEmptyInput, dedupTag).apply {
        setCancelable(true)
        setCanceledOnTouchOutside(canceledOnTouchOutside)
        if (onDismiss != null) setOnDismissListener { onDismiss() }
        show()
    }
}

internal fun Context.dialogPill(label: String, th: MuzikoTheme, primary: Boolean = false, onClick: () -> Unit): TextView = TextView(this).apply {
    text = label; textSize = 13.5f; typeface = MUZIKO_MEDIUM_TYPEFACE; gravity = Gravity.CENTER; isFocusable = true
    setSingleLine(true); ellipsize = TextUtils.TruncateAt.END
    setTextColor(if (primary) th.accentFg else th.text)
    background = if (primary) focusableBg(th.accent, dp(18), th.text, lightRipple = true) else focusableBorderBg(th.card, th.line, dp(18), th.accent)
    setPadding(dp(if (primary) 16 else 15), 0, dp(if (primary) 16 else 15), 0)
    setOnClickListener { onClick() }
}

internal fun Activity.dialogCard(
    th: MuzikoTheme,
    title: String,
    message: String,
    cancelBtn: View,
    okBtn: View? = null,
    neutralBtn: View? = null,
    body: LinearLayout.() -> Unit = {}
): LinearLayout = LinearLayout(this).apply {
    orientation = LinearLayout.VERTICAL
    background = cardBorderBg(th.card, th.line, dp(22))
    setPadding(dp(20), dp(18), dp(20), dp(18))
    addView(TextView(this@dialogCard).apply {
        text = title; textSize = 17f; setTypeface(null, Typeface.BOLD); setTextColor(th.text)
    })
    if (message.isNotEmpty()) {
        addView(TextView(this@dialogCard).apply {
            text = message; textSize = 13.5f; setTextColor(th.text2); setLineSpacing(dp(2).toFloat(), 1f)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(8) })
    }
    body()
    addView(LinearLayout(this@dialogCard).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL
        if (neutralBtn != null) {
            addView(neutralBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)).apply { rightMargin = dp(8) })
            addView(View(this@dialogCard), LinearLayout.LayoutParams(0, 1, 1f))
        }
        addView(cancelBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)).apply { if (okBtn != null) rightMargin = dp(8) })
        if (okBtn != null) addView(okBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)))
    }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(16) })
}

internal fun Activity.showConfirmDialog(
    title: String,
    message: String,
    confirmText: String,
    theme: MuzikoTheme? = null,
    neutralText: String = "",
    onNeutral: (() -> Unit)? = null,
    onConfirm: () -> Unit
) {
    val dedupTag = "confirm:$title"
    if (MuzikoCardDialog.isTagShowing(this, dedupTag)) return
    val th = theme ?: MuzikoTheme.resolve(this, MuzikoTheme.loadPref(this))
    var dlgRef: MuzikoCardDialog? = null
    fun act(fn: () -> Unit) { val d = dlgRef ?: return; if (!d.isInteractive) return; d.dismiss(); fn() }
    val cancelBtn = dialogPill(tr("取消", "Cancel"), th) { dlgRef?.dismiss() }
    val okBtn = dialogPill(confirmText, th, primary = true) { act(onConfirm) }
    val neutralBtn = if (neutralText.isNotEmpty() && onNeutral != null) dialogPill(neutralText, th) { act(onNeutral) } else null
    val card = dialogCard(th, title, message, cancelBtn, okBtn, neutralBtn)
    dlgRef = showCardDialog(card, maxWidthDp = if (neutralBtn != null) 460 else 420, fullScreen = false, initialFocus = okBtn, autoFocusEmptyInput = false, dedupTag = dedupTag)
}

internal fun Activity.showInputDialog(
    title: String,
    hint: String = "",
    message: String = "",
    initial: String = "",
    confirmText: String = tr("确定", "OK"),
    confirmTextForInput: ((String) -> String)? = null,
    singleLine: Boolean = false,
    allowEmpty: Boolean = false,
    unchangedValue: String? = null,
    theme: MuzikoTheme? = null,
    onAsyncSubmit: ((String, (String?) -> Unit) -> Unit)? = null,
    onSubmit: (String) -> Unit = {}
) {
    val dedupTag = "input:$title"
    if (MuzikoCardDialog.isTagShowing(this, dedupTag)) return
    val th = theme ?: MuzikoTheme.resolve(this, MuzikoTheme.loadPref(this))
    var busy = false
    var submitted = false
    var delayRunnable: Runnable? = null
    var dlgRef: MuzikoCardDialog? = null

    val input = EditText(this).apply {
        textSize = 14f; setTextColor(th.text); setHintTextColor(th.text3)
        background = focusableBorderBg(th.bg, th.line, dp(12), th.accent)
        minHeight = dp(42); setPadding(dp(12), dp(8), dp(12), dp(8))
        if (hint.isNotEmpty()) this.hint = hint
        if (initial.isNotEmpty()) { setText(initial); setSelection(0, initial.length) }
        if (singleLine) {
            setSingleLine(true)
            imeOptions = android.view.inputmethod.EditorInfo.IME_ACTION_DONE
        }
    }
    val errTv = TextView(this).apply {
        textSize = 12f; setTextColor(th.danger); maxLines = 2; ellipsize = TextUtils.TruncateAt.END
        visibility = View.GONE
    }
    lateinit var cancelBtn: TextView
    lateinit var okBtn: TextView
    fun canSubmitText(raw: CharSequence?): Boolean {
        val v = raw?.toString().orEmpty()
        return (allowEmpty || v.isNotEmpty()) && (unchangedValue == null || v != unchangedValue)
    }
    fun syncOkState(raw: CharSequence?) {
        val text = raw?.toString().orEmpty()
        val enabled = canSubmitText(text)
        okBtn.isEnabled = enabled; okBtn.isFocusable = enabled; okBtn.alpha = if (enabled) 1f else 0.38f
        if (!busy) okBtn.text = confirmTextForInput?.invoke(text) ?: confirmText
    }
    fun trySubmit() {
        val dlg = dlgRef ?: return
        if (submitted || busy || !dlg.isInteractive) return
        val v = input.text.toString()
        if (!canSubmitText(v)) return
        if (onAsyncSubmit != null) {
            busy = true; dlg.setCancelable(false)
            cancelBtn.isEnabled = false; cancelBtn.alpha = 0.38f
            okBtn.isEnabled = false; okBtn.alpha = 0.38f
            delayRunnable?.let { errTv.removeCallbacks(it) }
            val r = Runnable {
                if (!busy) return@Runnable
                errTv.setTextColor(th.text2); errTv.visibility = View.VISIBLE
                errTv.text = if (v.trim().isEmpty()) tr("正在切回内置核心…", "Switching to built-in…") else tr("正在检查连接…", "Checking connection…")
            }
            delayRunnable = r
            errTv.postDelayed(r, 150L)
            onAsyncSubmit(v) { err ->
                delayRunnable?.let { errTv.removeCallbacks(it) }; delayRunnable = null; busy = false
                if (!dlg.isShowing) return@onAsyncSubmit
                if (err == null) { submitted = true; dlg.dismiss() } else {
                    dlg.setCancelable(true); cancelBtn.isEnabled = true; cancelBtn.alpha = 1f
                    errTv.setTextColor(th.danger); errTv.text = err; errTv.visibility = View.VISIBLE
                    syncOkState(input.text); input.requestFocus()
                }
            }
            return
        }
        submitted = true; dlg.dismiss(); onSubmit(v)
    }
    cancelBtn = dialogPill(tr("取消", "Cancel"), th) { if (!busy) dlgRef?.dismiss() }
    okBtn = dialogPill(confirmTextForInput?.invoke(initial) ?: confirmText, th, primary = true) { trySubmit() }
    val card = dialogCard(th, title, message, cancelBtn, okBtn) {
        addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(12) })
        if (onAsyncSubmit != null) {
            addView(errTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(6) })
        }
    }
    if (singleLine) {
        input.setOnEditorActionListener { _, actionId, event ->
            val submit = actionId == android.view.inputmethod.EditorInfo.IME_ACTION_DONE ||
                (actionId == android.view.inputmethod.EditorInfo.IME_NULL && event?.action == android.view.KeyEvent.ACTION_DOWN && event.keyCode == android.view.KeyEvent.KEYCODE_ENTER)
            if (submit) { trySubmit(); true } else false
        }
    }
    syncOkState(input.text)
    if (!allowEmpty || unchangedValue != null || confirmTextForInput != null || onAsyncSubmit != null) {
        input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                if (!busy) { errTv.text = ""; errTv.visibility = View.GONE; syncOkState(s) }
            }
        })
    }
    dlgRef = showCardDialog(
        card,
        maxWidthDp = 440,
        canceledOnTouchOutside = false,
        initialFocus = if (initial.isEmpty() || isTelevision()) input else okBtn,
        fullScreen = false,
        autoFocusEmptyInput = initial.isEmpty(),
        dedupTag = dedupTag
    ) { delayRunnable?.let { errTv.removeCallbacks(it) }; delayRunnable = null }
}

internal data class DropEntry(
    val label: String,
    val selected: Boolean = false,
    val icon: MuzikoIcons.Kind? = null,
    val leadingText: String? = null,
    val destructive: Boolean = false,
    val muted: Boolean = false,
    val isDivider: Boolean = false,
    val onClick: (() -> Unit)? = null
)

/** 紧凑圆角下拉菜单（对齐 Web .menu-pop：自适应宽度、14dp 圆角、锚点正下方原地浮现）。 */
internal object DropdownPopup {
    fun show(
        context: Context,
        rootView: View,
        anchor: View,
        theme: MuzikoTheme,
        entries: List<DropEntry>,
        alignRight: Boolean = false,
        focusable: Boolean = true,
        matchAnchorWidth: Boolean = false,
        onDismiss: (() -> Unit)? = null
    ): PopupWindow {
        var notified = false
        fun notifyDismiss() {
            if (!notified) { notified = true; onDismiss?.invoke() }
        }
        val list = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val p = context.dp(5)
            setPadding(p, p, p, p)
        }
        lateinit var pop: PopupWindow
        val scroll = object : ScrollView(context) {
            override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
                if (event.action == android.view.KeyEvent.ACTION_DOWN) when (event.keyCode) {
                    android.view.KeyEvent.KEYCODE_ESCAPE -> { pop.dismiss(); return true }
                    android.view.KeyEvent.KEYCODE_DPAD_LEFT, android.view.KeyEvent.KEYCODE_DPAD_RIGHT -> return true
                }
                return super.dispatchKeyEvent(event)
            }
        }.apply {
            isVerticalScrollBarEnabled = false
            isFocusable = false
            background = context.cardBorderBg(theme.card, theme.lineStrong, context.dp(14))
            clipToOutline = true
            addView(list, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        val hasLeading = entries.any { !it.isDivider && (it.icon != null || it.leadingText != null) }
        val padL = context.dp(12)
        val padR = context.dp(if (hasLeading) 38 else 12)
        val padV = context.dp(8)
        val leadSz = context.dp(18)
        val leadGap = context.dp(8)
        var firstRow: View? = null
        var selectedRow: View? = null
        var pickedAction = false
        for (e in entries) {
            if (e.isDivider) {
                list.addView(View(context).apply { setBackgroundColor(theme.line) },
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply {
                        leftMargin = context.dp(6); rightMargin = context.dp(6); topMargin = context.dp(3); bottomMargin = context.dp(3)
                    })
                continue
            }
            val fg = when {
                e.destructive -> theme.danger
                e.selected -> theme.accent
                e.muted -> theme.text3
                else -> theme.text
            }
            val iconTint = if (e.icon == MuzikoIcons.Kind.CLOCK && !e.selected) theme.text3 else fg
            val row = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = context.dp(40)
                isFocusable = focusable
                setPadding(padL, padV, padR, padV)
                background = context.focusableBg(if (e.selected) theme.accentSoft else Color.TRANSPARENT, context.dp(10), theme.accent)
                val leadLp = LinearLayout.LayoutParams(leadSz, leadSz).apply { rightMargin = leadGap }
                e.leadingText?.let { txt ->
                    addView(TextView(context).apply {
                        text = txt
                        textSize = 14f
                        gravity = Gravity.CENTER
                        includeFontPadding = false
                    }, leadLp)
                } ?: e.icon?.let { kind ->
                    addView(ImageView(context).apply {
                        scaleType = ImageView.ScaleType.CENTER
                        setImageDrawable(MuzikoIcons.drawable(kind, iconTint, context.dp(15)))
                    }, leadLp)
                } ?: if (hasLeading) {
                    addView(View(context), leadLp)
                } else Unit
                addView(TextView(context).apply {
                    text = e.label
                    textSize = 14f
                    setTextColor(fg)
                    typeface = MUZIKO_MEDIUM_TYPEFACE
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                setOnClickListener {
                    pickedAction = true
                    notifyDismiss()
                    pop.dismiss()
                    e.onClick?.invoke()
                }
            }
            if (firstRow == null) firstRow = row
            if (e.selected && selectedRow == null) selectedRow = row
            list.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        val dm = context.resources.displayMetrics
        val screenW = dm.widthPixels
        val screenH = dm.heightPixels
        val margin = context.dp(10)
        list.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        val maxW = minOf(context.dp(if (matchAnchorWidth) 340 else 280), screenW - margin * 2)
        val popW = if (matchAnchorWidth) {
            list.measuredWidth.coerceIn(minOf(maxOf(anchor.width, context.dp(180)), maxW), maxW)
        } else {
            list.measuredWidth.coerceAtMost(maxW)
        }
        list.measure(View.MeasureSpec.makeMeasureSpec(popW, View.MeasureSpec.EXACTLY), View.MeasureSpec.UNSPECIFIED)
        val segParent = (anchor.parent as? ViewGroup)?.takeIf { it.tag == "segCapsule" }
        val hAnchor: View = if (segParent != null && segParent.childCount == 1) segParent else anchor
        val vAnchor: View = segParent ?: anchor
        val hLoc = IntArray(2).also { hAnchor.getLocationOnScreen(it) }
        val vLoc = IntArray(2).also { vAnchor.getLocationOnScreen(it) }
        val gap = context.dp(6)
        val belowY = vLoc[1] + vAnchor.height + gap
        val availBelow = (screenH - margin - belowY).coerceAtLeast(0)
        val availAbove = (vLoc[1] - gap - margin).coerceAtLeast(0)
        val maxH = (if (focusable) maxOf(availBelow, availAbove) else (screenH * 0.40f).toInt())
            .coerceAtLeast(context.dp(160))
            .coerceAtMost(screenH - margin * 2)
        val popH = minOf(list.measuredHeight, maxH)
        scroll.isVerticalScrollBarEnabled = list.measuredHeight > maxH

        pop = PopupWindow(scroll, popW, popH, focusable).apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            isOutsideTouchable = true
            if (!focusable) inputMethodMode = PopupWindow.INPUT_METHOD_NEEDED
            elevation = context.dp(10).toFloat()
            animationStyle = 0
            setOnDismissListener {
                notifyDismiss()
                if (focusable && !pickedAction && (!rootView.isInTouchMode || context.isTelevision())) {
                    anchor.post { if (anchor.isAttachedToWindow && anchor.isShown) (anchor.takeIf { it.isFocusable && it.isEnabled } ?: anchor.collectFocusables().firstOrNull())?.requestFocus() }
                }
            }
        }
        val rawX = if (alignRight) hLoc[0] + hAnchor.width - popW else hLoc[0]
        val x = rawX.coerceIn(margin, (screenW - popW - margin).coerceAtLeast(margin))
        val aboveY = vLoc[1] - popH - gap
        val openAbove = focusable && belowY + popH > screenH - margin && aboveY >= margin
        val y = if (openAbove) aboveY else belowY.coerceAtMost((screenH - popH - margin).coerceAtLeast(margin))
        pop.showAtLocation(rootView, Gravity.NO_GRAVITY, x, y)
        if (focusable) {
            val initFocus = selectedRow ?: firstRow
            scroll.post { initFocus?.requestFocus() }
        }
        scroll.alpha = 0f
        scroll.translationY = (if (openAbove) context.dp(4) else -context.dp(4)).toFloat()
        scroll.animate().alpha(1f).translationY(0f).setDuration(110L).setInterpolator(DecelerateInterpolator(1.6f)).start()
        return pop
    }
}

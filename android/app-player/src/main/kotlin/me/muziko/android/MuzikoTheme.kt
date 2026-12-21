package me.muziko.android

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable

/**
 * 用户可选主题偏好：三系（绯红 / 曜金 / 翠微）× 三态（浅色 / 暗色 / 自动）
 */
enum class MuzikoThemePref(
    val id: String,
    private val zhLabel: String,
    private val enLabel: String,
    val fixedTheme: MuzikoTheme?
) {
    AUTO("auto", "绯红 · 自动", "Crimson · Auto", null),
    PORCELAIN("porcelain", "瓷白", "Porcelain", MuzikoTheme.PORCELAIN),
    OBSIDIAN("obsidian", "暗夜", "Midnight", MuzikoTheme.OBSIDIAN),
    GOLD_AUTO("gold-auto", "曜金 · 自动", "Gold · Auto", null),
    PAPER("paper", "素笺", "Paper", MuzikoTheme.PAPER),
    GOLD("gold", "曜石", "Obsidian", MuzikoTheme.GOLD),
    MINT_AUTO("mint-auto", "翠微 · 自动", "Mint · Auto", null),
    MINT("mint", "翠微", "Mint", MuzikoTheme.MINT),
    FOREST("forest", "森夜", "Forest", MuzikoTheme.FOREST);

    val label: String get() = tr(zhLabel, enLabel)
    val family: String get() = when (this) {
        GOLD_AUTO, PAPER, GOLD -> "gold"
        MINT_AUTO, MINT, FOREST -> "green"
        else -> "red"
    }
    val mode: String get() = when (this) {
        PAPER, PORCELAIN, MINT -> "light"
        GOLD, OBSIDIAN, FOREST -> "dark"
        else -> "auto"
    }

    companion object {
        fun fromId(id: String?): MuzikoThemePref =
            entries.firstOrNull { it.id == id } ?: AUTO

        fun compose(family: String, mode: String): MuzikoThemePref = when (family) {
            "gold" -> when (mode) { "light" -> PAPER; "dark" -> GOLD; else -> GOLD_AUTO }
            "green" -> when (mode) { "light" -> MINT; "dark" -> FOREST; else -> MINT_AUTO }
            else -> when (mode) { "light" -> PORCELAIN; "dark" -> OBSIDIAN; else -> AUTO }
        }
    }
}

/**
 * 与 Web Player 及 Apple 端完全一致的三系六态主题色板：
 * 绯红（porcelain 瓷白 / obsidian 暗夜）、曜金（paper 素笺 / gold 曜石）、翠微（mint 翠微 / forest 森夜）
 */
enum class MuzikoTheme(
    val id: String,
    private val zhLabel: String,
    private val enLabel: String,
    val isDark: Boolean,
    val bgHex: String,
    val cardHex: String,
    val cardHoverHex: String,
    val textHex: String,
    val text2Hex: String,
    val text3Hex: String,
    val accentHex: String,
    val accentFgHex: String = "#FFFFFF",
    val dangerHex: String = if (isDark) "#F87171" else "#D93044",
    val lineHex: String = "",
    val lineStrongHex: String = ""
) {
    PORCELAIN("porcelain", "瓷白", "Porcelain", false, "#F6F5F7", "#FFFFFF", "#F1F0F4", "#1A1A1D", "#5C5E68", "#727580", "#D93044"),
    OBSIDIAN("obsidian", "暗夜", "Midnight", true, "#0A0A0C", "#141418", "#1D1D23", "#F5F5F7", "#9B9BA6", "#83838F", "#E54858"),
    PAPER("paper", "素笺", "Paper", false, "#F1EBE0", "#FAF6EE", "#EEE6D8", "#262018", "#6A5D4F", "#786A5B", "#9A4A1A", dangerHex = "#C93B3B", lineHex = "#162C2218", lineStrongHex = "#242C2218"),
    GOLD("gold", "曜石", "Obsidian", true, "#0C0B09", "#161411", "#201D18", "#F5F0E6", "#A89F91", "#80786B", "#DFB976", "#141008", "#E55353", lineHex = "#1FDFB976", lineStrongHex = "#33DFB976"),
    MINT("mint", "翠微", "Mint", false, "#F2F6F3", "#FFFFFF", "#E6F1EB", "#122019", "#486054", "#60786C", "#1B8A5A"),
    FOREST("forest", "森夜", "Forest", true, "#090F0C", "#111A15", "#19261F", "#EEF6F1", "#8EA89A", "#738E7F", "#2BB673", "#06180E", lineHex = "#1CE2F8EC", lineStrongHex = "#30E2F8EC");

    val label: String get() = tr(zhLabel, enLabel)
    val bg: Int get() = Color.parseColor(bgHex)
    val card: Int get() = Color.parseColor(cardHex)
    val cardHover: Int get() = Color.parseColor(cardHoverHex)
    val text: Int get() = Color.parseColor(textHex)
    val text2: Int get() = Color.parseColor(text2Hex)
    val text3: Int get() = Color.parseColor(text3Hex)
    val accent: Int get() = Color.parseColor(accentHex)
    val accentFg: Int get() = Color.parseColor(accentFgHex)
    val chipActiveBg: Int get() = text
    val chipActiveFg: Int get() = if (isDark) bg else card
    val line: Int get() = if (lineHex.isNotEmpty()) Color.parseColor(lineHex)
        else if (isDark) 0x1AFFFFFF else (0x14 shl 24) or (text and 0x00FFFFFF)
    val lineStrong: Int get() = if (lineStrongHex.isNotEmpty()) Color.parseColor(lineStrongHex)
        else if (isDark) 0x2EFFFFFF else (0x24 shl 24) or (text and 0x00FFFFFF)
    val danger: Int get() = Color.parseColor(dangerHex)

    val accentSoft: Int
        get() {
            val c = accent
            return Color.argb(if (isDark) 44 else 28, Color.red(c), Color.green(c), Color.blue(c))
        }

    val lyricActive: Int by lazy {
        val t = text; val a = accent
        Color.rgb((Color.red(t) + Color.red(a)) / 2, (Color.green(t) + Color.green(a)) / 2, (Color.blue(t) + Color.blue(a)) / 2)
    }

    companion object {
        fun isSystemDark(ctx: Context): Boolean =
            (ctx.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

        fun fromId(id: String?): MuzikoTheme = entries.firstOrNull { it.id == id } ?: PORCELAIN

        fun loadPref(ctx: Context): MuzikoThemePref =
            MuzikoThemePref.fromId(UserStore.get(ctx).getTheme())

        fun resolve(ctx: Context, pref: MuzikoThemePref): MuzikoTheme = when (pref) {
            MuzikoThemePref.AUTO -> if (isSystemDark(ctx)) OBSIDIAN else PORCELAIN
            MuzikoThemePref.GOLD_AUTO -> if (isSystemDark(ctx)) GOLD else PAPER
            MuzikoThemePref.MINT_AUTO -> if (isSystemDark(ctx)) FOREST else MINT
            else -> pref.fixedTheme ?: PORCELAIN
        }

        fun load(ctx: Context): MuzikoTheme = resolve(ctx, loadPref(ctx))

        fun savePref(ctx: Context, pref: MuzikoThemePref) = UserStore.get(ctx).setTheme(pref.id)

        fun save(ctx: Context, theme: MuzikoTheme) = UserStore.get(ctx).setTheme(theme.id)

        /** 绘制纯色或斜切双色几何圆点 */
        fun dotDrawable(topColor: Int, bottomColor: Int, active: Boolean, activeRingColor: Int, borderColor: Int, strokePx: Float): Drawable {
            return object : Drawable() {
                private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
                private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    style = Paint.Style.STROKE
                    strokeWidth = if (active) strokePx * 1.8f else strokePx
                    color = if (active) activeRingColor else borderColor
                }
                override fun draw(canvas: Canvas) {
                    val b = bounds
                    val cx = b.exactCenterX(); val cy = b.exactCenterY()
                    val r = (minOf(b.width(), b.height()) / 2f) - strokePaint.strokeWidth
                    val clip = Path().apply { addCircle(cx, cy, r, Path.Direction.CW) }
                    canvas.save()
                    canvas.clipPath(clip)
                    fillPaint.color = topColor
                    canvas.drawRect(b, fillPaint)
                    val half = Path().apply {
                        moveTo(b.right.toFloat(), b.top.toFloat())
                        lineTo(b.right.toFloat(), b.bottom.toFloat())
                        lineTo(b.left.toFloat(), b.bottom.toFloat())
                        close()
                    }
                    fillPaint.color = bottomColor
                    canvas.drawPath(half, fillPaint)
                    canvas.restore()
                    canvas.drawCircle(cx, cy, r, strokePaint)
                }
                override fun setAlpha(alpha: Int) {}
                override fun setColorFilter(colorFilter: ColorFilter?) {}
                @Deprecated("Deprecated in Java")
                override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
            }
        }
    }
}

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
 * 用户可选主题偏好：自动（跟随系统暗黑模式）+ 5 套精调固定主题
 */
enum class MuzikoThemePref(
    val id: String,
    private val zhLabel: String,
    private val enLabel: String,
    val fixedTheme: MuzikoTheme?
) {
    AUTO("auto", "绯红 · 自动", "Crimson · Auto", null),
    PORCELAIN("porcelain", "瓷白", "Porcelain", MuzikoTheme.PORCELAIN),
    MINT_AUTO("mint-auto", "翠微 · 自动", "Mint · Auto", null),
    MINT("mint", "翠微", "Mint", MuzikoTheme.MINT),
    PAPER("paper", "素笺", "Paper", MuzikoTheme.PAPER),
    OBSIDIAN("obsidian", "暗夜", "Obsidian", MuzikoTheme.OBSIDIAN),
    FOREST("forest", "森夜", "Forest", MuzikoTheme.FOREST);

    val label: String get() = tr(zhLabel, enLabel)
    val family: String get() = when (this) { MINT_AUTO, MINT, FOREST -> "green"; PAPER -> "paper"; else -> "red" }
    val mode: String get() = when (this) { PORCELAIN, MINT -> "light"; OBSIDIAN, FOREST -> "dark"; else -> "auto" }

    companion object {
        fun fromId(id: String?): MuzikoThemePref = entries.firstOrNull { it.id == id } ?: AUTO
        fun compose(family: String, mode: String): MuzikoThemePref = when (family) {
            "paper" -> PAPER
            "green" -> when (mode) { "light" -> MINT; "dark" -> FOREST; else -> MINT_AUTO }
            else -> when (mode) { "light" -> PORCELAIN; "dark" -> OBSIDIAN; else -> AUTO }
        }
    }
}

/**
 * 与 Web Player (web/index.htm) 及 Apple 端完全一致的 5 套主题色板：
 * porcelain（瓷白）/ mint（翠微）/ paper（素笺）/ obsidian（暗夜）/ forest（森夜）
 */
enum class MuzikoTheme(
    val id: String,
    private val zhLabel: String,
    private val enLabel: String,
    val isDark: Boolean,
    val swatchHex: String,
    val bgHex: String,
    val cardHex: String,
    val cardHoverHex: String,
    val textHex: String,
    val text2Hex: String,
    val text3Hex: String,
    val accentHex: String,
    val accentFgHex: String,
    val chipActiveBgHex: String,
    val chipActiveFgHex: String,
    val lineHex: String,
    val lineStrongHex: String
) {
    PORCELAIN(
        id = "porcelain",
        zhLabel = "瓷白",
        enLabel = "Porcelain",
        isDark = false,
        swatchHex = "#F5F5F7",
        bgHex = "#F5F5F7",
        cardHex = "#FFFFFF",
        cardHoverHex = "#F2F3F7",
        textHex = "#1D1D1F",
        text2Hex = "#5C5F6A",
        text3Hex = "#6C6F79",
        accentHex = "#FA233B",
        accentFgHex = "#FFFFFF",
        chipActiveBgHex = "#1D1D1F",
        chipActiveFgHex = "#FFFFFF",
        lineHex = "#141D1D1F",
        lineStrongHex = "#241D1D1F"
    ),
    MINT(
        id = "mint",
        zhLabel = "翠微",
        enLabel = "Mint",
        isDark = false,
        swatchHex = "#18B86A",
        bgHex = "#F0F7F3",
        cardHex = "#FFFFFF",
        cardHoverHex = "#E6F3EC",
        textHex = "#102018",
        text2Hex = "#476053",
        text3Hex = "#5D7869",
        accentHex = "#18B86A",
        accentFgHex = "#FFFFFF",
        chipActiveBgHex = "#102018",
        chipActiveFgHex = "#FFFFFF",
        lineHex = "#14102018",
        lineStrongHex = "#24102018"
    ),
    PAPER(
        id = "paper",
        zhLabel = "素笺",
        enLabel = "Paper",
        isDark = false,
        swatchHex = "#D7C6AA",
        bgHex = "#F1EBE0",
        cardHex = "#FAF6EE",
        cardHoverHex = "#EEE6D8",
        textHex = "#262018",
        text2Hex = "#6A5D4F",
        text3Hex = "#786A5B",
        accentHex = "#9A4A1A",
        accentFgHex = "#FFFFFF",
        chipActiveBgHex = "#262018",
        chipActiveFgHex = "#FAF6EE",
        lineHex = "#1A262018",
        lineStrongHex = "#2C262018"
    ),
    OBSIDIAN(
        id = "obsidian",
        zhLabel = "暗夜",
        enLabel = "Obsidian",
        isDark = true,
        swatchHex = "#18181D",
        bgHex = "#0A0A0C",
        cardHex = "#151519",
        cardHoverHex = "#1E1E24",
        textHex = "#F5F5F7",
        text2Hex = "#9B9BA6",
        text3Hex = "#9999A5",
        accentHex = "#FA2D48",
        accentFgHex = "#FFFFFF",
        chipActiveBgHex = "#F5F5F7",
        chipActiveFgHex = "#0A0A0C",
        lineHex = "#1AFFFFFF",
        lineStrongHex = "#2EFFFFFF"
    ),
    FOREST(
        id = "forest",
        zhLabel = "森夜",
        enLabel = "Forest",
        isDark = true,
        swatchHex = "#121B16",
        bgHex = "#0A100D",
        cardHex = "#121B16",
        cardHoverHex = "#1A2820",
        textHex = "#EEF7F2",
        text2Hex = "#8FA99A",
        text3Hex = "#8EA899",
        accentHex = "#1DB954",
        accentFgHex = "#061A0D",
        chipActiveBgHex = "#EEF7F2",
        chipActiveFgHex = "#0A100D",
        lineHex = "#1CE2F8EC",
        lineStrongHex = "#30E2F8EC"
    );

    val label: String get() = tr(zhLabel, enLabel)

    val swatch: Int get() = Color.parseColor(swatchHex)
    val bg: Int get() = Color.parseColor(bgHex)
    val card: Int get() = Color.parseColor(cardHex)
    val cardHover: Int get() = Color.parseColor(cardHoverHex)
    val text: Int get() = Color.parseColor(textHex)
    val text2: Int get() = Color.parseColor(text2Hex)
    val text3: Int get() = Color.parseColor(text3Hex)
    val accent: Int get() = Color.parseColor(accentHex)
    val accentFg: Int get() = Color.parseColor(accentFgHex)
    val chipActiveBg: Int get() = Color.parseColor(chipActiveBgHex)
    val chipActiveFg: Int get() = Color.parseColor(chipActiveFgHex)
    val line: Int get() = Color.parseColor(lineHex)
    val lineStrong: Int get() = Color.parseColor(lineStrongHex)
    val danger: Int get() = Color.parseColor(if (isDark) "#F87171" else "#DC2626")

    val accentSoft: Int
        get() {
            val c = accent
            return Color.argb(if (isDark) 44 else 28, Color.red(c), Color.green(c), Color.blue(c))
        }

    val lyricActive: Int by lazy {
        val t = text
        val a = accent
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
            MuzikoThemePref.MINT_AUTO -> if (isSystemDark(ctx)) FOREST else MINT
            else -> pref.fixedTheme ?: PORCELAIN
        }

        fun load(ctx: Context): MuzikoTheme =
            resolve(ctx, loadPref(ctx))

        fun savePref(ctx: Context, pref: MuzikoThemePref) {
            UserStore.get(ctx).setTheme(pref.id)
        }

        fun save(ctx: Context, theme: MuzikoTheme) {
            UserStore.get(ctx).setTheme(theme.id)
        }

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
                    val cx = b.exactCenterX()
                    val cy = b.exactCenterY()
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

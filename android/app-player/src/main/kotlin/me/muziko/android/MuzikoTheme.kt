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
    AUTO("auto", "自动", "Auto", null),
    PORCELAIN("porcelain", "瓷白", "Porcelain", MuzikoTheme.PORCELAIN),
    GLASS("glass", "流光", "Glass", MuzikoTheme.GLASS),
    PAPER("paper", "素笺", "Paper", MuzikoTheme.PAPER),
    OBSIDIAN("obsidian", "暗夜", "Obsidian", MuzikoTheme.OBSIDIAN),
    SLATE("slate", "暮蓝", "Slate", MuzikoTheme.SLATE);

    val label: String get() = tr(zhLabel, enLabel)

    companion object {
        fun fromId(id: String?): MuzikoThemePref =
            entries.firstOrNull { it.id == id } ?: AUTO
    }
}

/**
 * 与 Web Player (web/index.htm) 及 Apple 端完全一致的 5 套主题色板：
 * porcelain（瓷白）/ glass（流光）/ paper（素笺）/ obsidian（暗夜）/ slate（暮蓝）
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
    GLASS(
        id = "glass",
        zhLabel = "流光",
        enLabel = "Glass",
        isDark = false,
        swatchHex = "#0071E3",
        bgHex = "#EEF2F8",
        cardHex = "#FFFFFF",
        cardHoverHex = "#EEF2F9",
        textHex = "#111827",
        text2Hex = "#4B5563",
        text3Hex = "#626D7E",
        accentHex = "#0071E3",
        accentFgHex = "#FFFFFF",
        chipActiveBgHex = "#111827",
        chipActiveFgHex = "#FFFFFF",
        lineHex = "#16111827",
        lineStrongHex = "#28111827"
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
    SLATE(
        id = "slate",
        zhLabel = "暮蓝",
        enLabel = "Slate",
        isDark = true,
        swatchHex = "#1B2E4B",
        bgHex = "#0B1018",
        cardHex = "#131B26",
        cardHoverHex = "#1C2737",
        textHex = "#EEF4FB",
        text2Hex = "#8FA1B9",
        text3Hex = "#90A3BB",
        accentHex = "#5B9BFF",
        accentFgHex = "#081222",
        chipActiveBgHex = "#EEF4FB",
        chipActiveFgHex = "#0B1018",
        lineHex = "#1CEEF4FB",
        lineStrongHex = "#30EEF4FB"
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

        fun fromId(id: String?): MuzikoTheme =
            entries.firstOrNull { it.id == id } ?: PORCELAIN

        fun loadPref(ctx: Context): MuzikoThemePref =
            MuzikoThemePref.fromId(UserStore.get(ctx).getTheme())

        fun resolve(ctx: Context, pref: MuzikoThemePref): MuzikoTheme =
            pref.fixedTheme ?: if (isSystemDark(ctx)) OBSIDIAN else PORCELAIN

        fun load(ctx: Context): MuzikoTheme =
            resolve(ctx, loadPref(ctx))

        fun savePref(ctx: Context, pref: MuzikoThemePref) {
            UserStore.get(ctx).setTheme(pref.id)
        }

        fun save(ctx: Context, theme: MuzikoTheme) {
            UserStore.get(ctx).setTheme(theme.id)
        }

        /** 绘制对半圆点（自动主题为左白右黑，固定主题为双色斜切） */
        fun dotDrawable(pref: MuzikoThemePref, active: Boolean, activeRingColor: Int, borderColor: Int, strokePx: Float): Drawable {
            val topColor = when (pref) {
                MuzikoThemePref.AUTO -> Color.parseColor("#F5F5F7")
                MuzikoThemePref.PORCELAIN -> Color.WHITE
                MuzikoThemePref.GLASS -> Color.parseColor("#C2DAFC")
                MuzikoThemePref.PAPER -> Color.parseColor("#F1EBE0")
                MuzikoThemePref.OBSIDIAN -> Color.parseColor("#141418")
                MuzikoThemePref.SLATE -> Color.parseColor("#131B26")
            }
            val bottomColor = when (pref) {
                MuzikoThemePref.AUTO -> Color.parseColor("#18181D")
                MuzikoThemePref.PORCELAIN -> Color.parseColor("#FA233B")
                MuzikoThemePref.GLASS -> Color.parseColor("#0071E3")
                MuzikoThemePref.PAPER -> Color.parseColor("#9A4A1A")
                MuzikoThemePref.OBSIDIAN -> Color.parseColor("#FA2D48")
                MuzikoThemePref.SLATE -> Color.parseColor("#5B9BFF")
            }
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

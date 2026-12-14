package me.muziko.android

import android.graphics.*
import android.graphics.drawable.Drawable
import java.util.EnumMap
import kotlin.math.cos
import kotlin.math.sin

/** 轻量矢量图标绘制器（24×24 视口，对齐 Web Sprite 蓝本，Path 静态缓存零 GC）。 */
object MuzikoIcons {

    enum class Kind {
        DISCOVER, LIBRARY, PODCAST, RADIO, MINE,
        PLAY, PAUSE, PREV, NEXT, HEART_OUTLINE, HEART_FILLED, FILTER, BRAND,
        MENU, MORE, USER, PLAYLIST_PLAY, DOWNLOAD, SETTINGS, CHEVRON_DOWN, FOLDER, TRASH, CHECK, INFO, ALERT, BACK,
        CLOSE, PLUS, QUEUE, MODE_LIST, MODE_SINGLE, MODE_SHUFFLE, MODE_ORDER, SPEED, SLEEP,
        PLAYLIST_ADD, DRAG_HANDLE, CLOCK, LYRICS, SEARCH, RETURN, COPY, EDIT, CHEVRON_RIGHT, EXT, QR
    }

    private data class Glyph(val stroke: Path? = null, val fill: Path? = null)

    private val cache = EnumMap<Kind, Glyph>(Kind::class.java)

    fun drawable(kind: Kind, color: Int, sizePx: Int, strokeWidthPx: Float = sizePx * 0.077f): Drawable =
        IconDrawable(glyphFor(kind), color, sizePx, strokeWidthPx)

    private fun Path.line(x1: Float, y1: Float, x2: Float, y2: Float) { moveTo(x1, y1); lineTo(x2, y2) }

    private fun Path.poly(vararg pts: Float, close: Boolean = false) {
        moveTo(pts[0], pts[1])
        for (i in 2 until pts.size step 2) lineTo(pts[i], pts[i + 1])
        if (close) close()
    }

    private fun Path.heart() {
        moveTo(12f, 20.2f)
        cubicTo(12f, 20.2f, 3f, 14.8f, 3f, 8.85f); cubicTo(3f, 6.1f, 5.2f, 4f, 7.85f, 4f)
        cubicTo(9.41f, 4f, 10.75f, 4.66f, 12f, 6f); cubicTo(13.25f, 4.66f, 14.59f, 4f, 16.15f, 4f)
        cubicTo(18.8f, 4f, 21f, 6.1f, 21f, 8.85f); cubicTo(21f, 14.8f, 12f, 20.2f, 12f, 20.2f); close()
    }

    private fun Path.playTri() {
        moveTo(7.5f, 5.4f)
        cubicTo(7.5f, 4.25f, 8.75f, 3.55f, 9.74f, 4.14f)
        lineTo(19.94f, 10.74f)
        cubicTo(20.84f, 11.32f, 20.84f, 12.68f, 19.94f, 13.26f)
        lineTo(9.74f, 19.86f)
        cubicTo(8.75f, 20.45f, 7.5f, 19.75f, 7.5f, 18.6f)
        close()
    }

    private fun Path.skipTri(forward: Boolean) {
        if (forward) {
            moveTo(5.5f, 6.4f); cubicTo(5.5f, 5.35f, 6.66f, 4.72f, 7.56f, 5.28f)
            lineTo(15.16f, 10.88f); cubicTo(15.9f, 11.42f, 15.9f, 12.58f, 15.16f, 13.12f)
            lineTo(7.56f, 18.72f); cubicTo(6.66f, 19.28f, 5.5f, 18.65f, 5.5f, 17.6f); close()
        } else {
            moveTo(18.5f, 6.4f); cubicTo(18.5f, 5.35f, 17.34f, 4.72f, 16.44f, 5.28f)
            lineTo(8.84f, 10.88f); cubicTo(8.1f, 11.42f, 8.1f, 12.58f, 8.84f, 13.12f)
            lineTo(16.44f, 18.72f); cubicTo(17.34f, 19.28f, 18.5f, 18.65f, 18.5f, 17.6f); close()
        }
    }

    private fun stroke(build: Path.() -> Unit) = Glyph(stroke = Path().apply(build))
    private fun fill(build: Path.() -> Unit) = Glyph(fill = Path().apply(build))

    @Synchronized
    private fun glyphFor(kind: Kind): Glyph = cache.getOrPut(kind) {
        when (kind) {
            Kind.DISCOVER -> stroke { addCircle(12f, 12f, 9f, Path.Direction.CW); line(3.6f, 9f, 20.4f, 9f); line(3.6f, 15f, 20.4f, 15f); addOval(RectF(8.2f, 3f, 15.8f, 21f), Path.Direction.CW) }
            Kind.LIBRARY -> stroke { poly(9.5f, 17.5f, 9.5f, 5.8f, 20f, 3.8f, 20f, 15.8f); addCircle(6.8f, 17.5f, 2.7f, Path.Direction.CW); addCircle(17.3f, 15.8f, 2.7f, Path.Direction.CW) }
            Kind.PODCAST -> stroke { addRoundRect(RectF(9f, 3f, 15f, 15f), 3f, 3f, Path.Direction.CW); addArc(RectF(5.5f, 5.5f, 18.5f, 18.5f), 0f, 180f); line(12f, 18.5f, 12f, 21f) }
            Kind.RADIO -> stroke { addCircle(12f, 12f, 1.8f, Path.Direction.CW); for (r in floatArrayOf(5f, 9f)) { addArc(RectF(12f - r, 12f - r, 12f + r, 12f + r), 135f, 90f); addArc(RectF(12f - r, 12f - r, 12f + r, 12f + r), -45f, 90f) } }
            Kind.MINE, Kind.HEART_OUTLINE -> stroke { heart() }
            Kind.HEART_FILLED -> fill { heart() }
            Kind.FILTER -> stroke { line(8f, 19f, 8f, 5f); poly(4.5f, 8.5f, 8f, 5f, 11.5f, 8.5f); line(16f, 5f, 16f, 19f); poly(12.5f, 15.5f, 16f, 19f, 19.5f, 15.5f) }
            Kind.PLAY -> fill { playTri() }
            Kind.PAUSE -> fill { addRoundRect(RectF(6f, 4.5f, 10.2f, 19.5f), 1.6f, 1.6f, Path.Direction.CW); addRoundRect(RectF(13.8f, 4.5f, 18f, 19.5f), 1.6f, 1.6f, Path.Direction.CW) }
            Kind.PREV -> fill { addRoundRect(RectF(5f, 5.5f, 7.4f, 18.5f), 1.2f, 1.2f, Path.Direction.CW); skipTri(false) }
            Kind.NEXT -> fill { skipTri(true); addRoundRect(RectF(16.6f, 5.5f, 19f, 18.5f), 1.2f, 1.2f, Path.Direction.CW) }
            Kind.BRAND -> fill {
                moveTo(33.15f, 23.1f); lineTo(33.15f, 10f)
                cubicTo(33.15f, 8.85f, 34.1f, 8.05f, 35.2f, 8.35f)
                cubicTo(39.45f, 9.5f, 43.35f, 12.4f, 44.5f, 16.5f)
                cubicTo(44.72f, 17.28f, 43.98f, 17.88f, 43.28f, 17.46f)
                cubicTo(41.13f, 16.14f, 38.63f, 15.14f, 36.35f, 14.8f)
                lineTo(36.35f, 23.1f); close()
                moveTo(22.55f, 48.9f); lineTo(22.55f, 35.9f)
                cubicTo(22.55f, 34.85f, 23.3f, 33.95f, 24.33f, 33.78f)
                lineTo(45.58f, 30.63f); cubicTo(46.76f, 30.45f, 47.75f, 31.37f, 47.75f, 32.57f)
                lineTo(47.75f, 45.7f); lineTo(44.55f, 45.7f); lineTo(44.55f, 36.9f)
                cubicTo(44.55f, 36.44f, 44.15f, 36.08f, 43.69f, 36.15f)
                lineTo(26.45f, 38.7f); cubicTo(26.05f, 38.76f, 25.75f, 39.1f, 25.75f, 39.51f)
                lineTo(25.75f, 48.9f); close()
                val m = Matrix()
                for ((x, y) in listOf(31.2f to 23.6f, 20.6f to 49.4f, 42.6f to 46.2f)) {
                    val oval = Path().apply { addOval(x - 5.3f, y - 3.9f, x + 5.3f, y + 3.9f, Path.Direction.CW) }
                    m.setRotate(-19f, x, y); oval.transform(m); addPath(oval)
                }
                m.setScale(24f / 64f, 24f / 64f); transform(m)
            }
            Kind.MENU -> stroke { line(5f, 7f, 19f, 7f); line(5f, 12f, 19f, 12f); line(5f, 17f, 19f, 17f) }
            Kind.MORE -> fill { addCircle(6f, 12f, 1.5f, Path.Direction.CW); addCircle(12f, 12f, 1.5f, Path.Direction.CW); addCircle(18f, 12f, 1.5f, Path.Direction.CW) }
            Kind.USER -> stroke { addCircle(12f, 8.5f, 3.8f, Path.Direction.CW); arcTo(RectF(4.8f, 12.3f, 19.2f, 26.7f), 180f, 180f, true) }
            Kind.PLAYLIST_PLAY -> Glyph(
                stroke = Path().apply { line(3f, 6.5f, 16f, 6.5f); line(3f, 12f, 16f, 12f); line(3f, 17.5f, 11f, 17.5f) },
                fill = Path().apply { poly(15f, 14.5f, 20.5f, 17.75f, 15f, 21f, close = true) }
            )
            Kind.DOWNLOAD -> stroke { line(12f, 4f, 12f, 14f); poly(8f, 10f, 12f, 14f, 16f, 10f); poly(5f, 18f, 5f, 20f, 19f, 20f, 19f, 18f) }
            Kind.SETTINGS -> stroke {
                addCircle(12f, 12f, 3f, Path.Direction.CW)
                val rOut = 9f; val rIn = 6.6f
                val rootRect = RectF(12f - rIn, 12f - rIn, 12f + rIn, 12f + rIn)
                for (i in 0 until 6) {
                    val a = i * 60.0 - 90.0
                    val a1 = Math.toRadians(a - 17.0); val t1 = Math.toRadians(a - 10.0)
                    val t2 = Math.toRadians(a + 10.0); val a2 = Math.toRadians(a + 17.0)
                    if (i == 0) moveTo((12 + rIn * cos(a1)).toFloat(), (12 + rIn * sin(a1)).toFloat())
                    else arcTo(rootRect, (a - 43.0).toFloat(), 26f, false)
                    lineTo((12 + rOut * cos(t1)).toFloat(), (12 + rOut * sin(t1)).toFloat())
                    lineTo((12 + rOut * cos(t2)).toFloat(), (12 + rOut * sin(t2)).toFloat())
                    lineTo((12 + rIn * cos(a2)).toFloat(), (12 + rIn * sin(a2)).toFloat())
                }
                arcTo(rootRect, 227f, 26f, false); close()
            }
            Kind.CHEVRON_DOWN -> stroke { poly(6f, 9f, 12f, 15f, 18f, 9f) }
            Kind.FOLDER -> stroke { poly(3.5f, 7f, 3.5f, 18.5f, 20.5f, 18.5f, 20.5f, 8.5f, 11.5f, 8.5f, 9.5f, 6f, 4.5f, 6f, close = true) }
            Kind.TRASH -> stroke { line(3f, 6f, 21f, 6f); line(8f, 6f, 8f, 4f); line(8f, 4f, 16f, 4f); line(16f, 4f, 16f, 6f); poly(5f, 6f, 5f, 20f, 19f, 20f, 19f, 6f); line(10f, 11f, 10f, 17f); line(14f, 11f, 14f, 17f) }
            Kind.CHECK -> stroke { poly(5f, 12.5f, 9.8f, 17.2f, 19f, 7.2f) }
            Kind.INFO -> Glyph(
                stroke = Path().apply { addCircle(12f, 12f, 9f, Path.Direction.CW); line(12f, 11f, 12f, 16f) },
                fill = Path().apply { addCircle(12f, 8f, 1f, Path.Direction.CW) }
            )
            Kind.ALERT -> Glyph(
                stroke = Path().apply { addCircle(12f, 12f, 9f, Path.Direction.CW); line(12f, 7.6f, 12f, 12.8f) },
                fill = Path().apply { addCircle(12f, 16.1f, 1.05f, Path.Direction.CW) }
            )
            Kind.BACK -> stroke { poly(15f, 6f, 9f, 12f, 15f, 18f) }
            Kind.CHEVRON_RIGHT -> stroke { poly(9f, 6f, 15f, 12f, 9f, 18f) }
            Kind.CLOSE -> stroke { line(5.5f, 5.5f, 18.5f, 18.5f); line(18.5f, 5.5f, 5.5f, 18.5f) }
            Kind.PLUS -> stroke { line(12f, 5f, 12f, 19f); line(5f, 12f, 19f, 12f) }
            Kind.QUEUE -> stroke { line(3.5f, 5.5f, 20.5f, 5.5f); line(3.5f, 12f, 16.5f, 12f); line(3.5f, 18.5f, 12.5f, 18.5f) }
            Kind.MODE_LIST, Kind.MODE_SINGLE -> stroke {
                moveTo(3.5f, 11f); lineTo(3.5f, 10f); quadTo(3.5f, 6.5f, 7f, 6.5f); lineTo(20.5f, 6.5f)
                poly(17f, 3f, 20.5f, 6.5f, 17f, 10f)
                moveTo(20.5f, 13f); lineTo(20.5f, 14f); quadTo(20.5f, 17.5f, 17f, 17.5f); lineTo(3.5f, 17.5f)
                poly(7f, 14f, 3.5f, 17.5f, 7f, 21f)
                if (kind == Kind.MODE_SINGLE) poly(11f, 10.3f, 12.2f, 9.4f, 12.2f, 14.6f)
            }
            Kind.MODE_SHUFFLE -> stroke {
                poly(3f, 17.5f, 7f, 17.5f, 16f, 6.5f, 21f, 6.5f); poly(17.5f, 3f, 21f, 6.5f, 17.5f, 10f)
                poly(3f, 6.5f, 7f, 6.5f, 9.8f, 9.8f); poly(13.5f, 14.3f, 16f, 17.5f, 21f, 17.5f); poly(17.5f, 14f, 21f, 17.5f, 17.5f, 21f)
            }
            Kind.MODE_ORDER -> stroke {
                line(3.5f, 6.5f, 13.5f, 6.5f); line(3.5f, 12f, 13.5f, 12f); line(3.5f, 17.5f, 10.5f, 17.5f)
                line(17.5f, 7f, 17.5f, 17.5f); poly(14.5f, 14.5f, 17.5f, 17.5f, 20.5f, 14.5f)
            }
            Kind.SPEED -> Glyph(
                stroke = Path().apply { addArc(RectF(2.8f, 4.8f, 21.2f, 23.2f), 148f, 244f); line(12f, 14f, 16f, 10f) },
                fill = Path().apply { addCircle(12f, 14f, 1.2f, Path.Direction.CW) }
            )
            Kind.SLEEP -> stroke {
                moveTo(17.2f, 16.4f)
                arcTo(RectF(3.67f, 5.76f, 18.07f, 20.16f), 28.5f, 221.4f, false)
                arcTo(RectF(6.06f, 4.56f, 19.54f, 18.04f), -130.8f, -180f, false); close()
                poly(12.5f, 9.5f, 15.7f, 9.5f, 12.5f, 12.9f, 15.7f, 12.9f)
                poly(16.5f, 3.2f, 21f, 3.2f, 16.5f, 7.8f, 21f, 7.8f)
            }
            Kind.PLAYLIST_ADD -> stroke { line(3.5f, 7.65f, 9.5f, 7.65f); line(6.5f, 4.65f, 6.5f, 10.65f); line(12.5f, 5.5f, 20.5f, 5.5f); line(12.5f, 9.8f, 20.5f, 9.8f); line(3.5f, 14.2f, 20.5f, 14.2f); line(3.5f, 18.5f, 20.5f, 18.5f) }
            Kind.DRAG_HANDLE -> stroke { line(4f, 6.5f, 20f, 6.5f); line(4f, 12f, 20f, 12f); line(4f, 17.5f, 20f, 17.5f) }
            Kind.CLOCK -> stroke { addCircle(12f, 12f, 8.5f, Path.Direction.CW); line(12f, 7.5f, 12f, 12.2f); line(12f, 12.2f, 15.2f, 14.2f) }
            Kind.LYRICS -> stroke { addRoundRect(RectF(3f, 4.5f, 21f, 19.5f), 3.2f, 3.2f, Path.Direction.CW); line(7f, 10f, 17f, 10f); line(9f, 14f, 15f, 14f) }
            Kind.SEARCH -> stroke { addCircle(11f, 11f, 6.5f, Path.Direction.CW); line(15.8f, 15.8f, 20f, 20f) }
            Kind.RETURN -> stroke { poly(18f, 6.5f, 18f, 13.5f, 6.5f, 13.5f); poly(10.5f, 9.5f, 6.5f, 13.5f, 10.5f, 17.5f) }
            Kind.COPY -> stroke { addRoundRect(RectF(9f, 9f, 20f, 20f), 2f, 2f, Path.Direction.CW); poly(5f, 15f, 4f, 15f, 4f, 4f, 15f, 4f, 15f, 5f) }
            Kind.EDIT -> stroke { line(12f, 20f, 21f, 20f); poly(16.5f, 3.5f, 20.5f, 7.5f, 7f, 21f, 3f, 21f, 3f, 17f, close = true) }
            Kind.EXT -> stroke { line(7f, 17f, 17f, 7f); poly(7f, 7f, 17f, 7f, 17f, 17f) }
            Kind.QR -> Glyph(
                stroke = Path().apply {
                    addRoundRect(RectF(3.5f, 3.5f, 10f, 10f), 1.2f, 1.2f, Path.Direction.CW)
                    addRoundRect(RectF(14f, 3.5f, 20.5f, 10f), 1.2f, 1.2f, Path.Direction.CW)
                    addRoundRect(RectF(3.5f, 14f, 10f, 20.5f), 1.2f, 1.2f, Path.Direction.CW)
                },
                fill = Path().apply {
                    addRect(14f, 14f, 16.5f, 16.5f, Path.Direction.CW)
                    addRect(18.5f, 14f, 20.5f, 16f, Path.Direction.CW)
                    addRect(14f, 18.5f, 16f, 20.5f, Path.Direction.CW)
                    addRect(18f, 18f, 20.5f, 20.5f, Path.Direction.CW)
                }
            )
        }
    }

    private class IconDrawable(
        private val glyph: Glyph, color: Int, private val sizePx: Int, private val sw: Float
    ) : Drawable() {
        private val sp = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND; this.color = color
        }
        private val fp = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL; this.color = color }

        override fun getIntrinsicWidth(): Int = sizePx
        override fun getIntrinsicHeight(): Int = sizePx
        override fun setAlpha(a: Int) { sp.alpha = a; fp.alpha = a }
        override fun setColorFilter(cf: ColorFilter?) { sp.colorFilter = cf; fp.colorFilter = cf }
        @Deprecated("Deprecated in Java") override fun getOpacity(): Int = PixelFormat.TRANSLUCENT

        override fun draw(c: Canvas) {
            val w = (if (bounds.width() > 0) bounds.width() else sizePx).toFloat()
            val h = (if (bounds.height() > 0) bounds.height() else sizePx).toFloat()
            val s = minOf(w, h) / 24f
            c.save(); c.translate(bounds.left + (w - 24f * s) / 2f, bounds.top + (h - 24f * s) / 2f); c.scale(s, s)
            glyph.stroke?.let { sp.strokeWidth = sw / s; c.drawPath(it, sp) }
            glyph.fill?.let { c.drawPath(it, fp) }
            c.restore()
        }
    }
}

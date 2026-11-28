package org.muziko.player

import android.graphics.*
import android.graphics.drawable.Drawable

/** 轻量矢量图标绘制器（24×24 视口，DPI 无关清晰渲染，零第三方依赖）。 */
object MuzikoIcons {

    enum class Kind {
        DISCOVER, LIBRARY, PODCAST, RADIO, MINE,
        PLAY, PAUSE, PLAYING_BARS, PREV, NEXT, HEART_OUTLINE, HEART_FILLED, FILTER, BRAND,
        CROWN, DOWNLOAD, SETTINGS, CHEVRON_DOWN, FOLDER, TRASH, CHECK, INFO, BACK,
        CLOSE, PLUS, QUEUE, MODE_LIST, MODE_SINGLE, MODE_SHUFFLE, MODE_ORDER, SPEED, SLEEP,
        PLAYLIST_ADD, DRAG_HANDLE, CLOCK
    }

    fun drawable(kind: Kind, color: Int, sizePx: Int, strokeWidthPx: Float = sizePx * 0.082f): Drawable =
        IconDrawable(kind, color, sizePx, strokeWidthPx)

    private class IconDrawable(
        private val kind: Kind, color: Int, private val sizePx: Int, private val sw: Float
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

        private fun poly(vararg pts: Float, close: Boolean = false) = Path().apply {
            moveTo(pts[0], pts[1])
            for (i in 2 until pts.size step 2) lineTo(pts[i], pts[i + 1])
            if (close) close()
        }

        private fun heart() = Path().apply {
            moveTo(12f, 20.2f)
            cubicTo(12f, 20.2f, 3.2f, 14.8f, 3.2f, 8.7f); cubicTo(3.2f, 5.6f, 5.6f, 3.4f, 8.4f, 3.4f)
            cubicTo(10.1f, 3.4f, 11.4f, 4.3f, 12f, 5.5f); cubicTo(12.6f, 4.3f, 13.9f, 3.4f, 15.6f, 3.4f)
            cubicTo(18.4f, 3.4f, 20.8f, 5.6f, 20.8f, 8.7f); cubicTo(20.8f, 14.8f, 12f, 20.2f, 12f, 20.2f); close()
        }

        override fun draw(c: Canvas) {
            val w = (if (bounds.width() > 0) bounds.width() else sizePx).toFloat()
            val h = (if (bounds.height() > 0) bounds.height() else sizePx).toFloat()
            val s = minOf(w, h) / 24f
            c.save(); c.translate(bounds.left + (w - 24f * s) / 2f, bounds.top + (h - 24f * s) / 2f); c.scale(s, s)
            sp.strokeWidth = sw / s
            when (kind) {
                Kind.DISCOVER -> { c.drawCircle(12f, 12f, 9f, sp); c.drawLine(3.6f, 9f, 20.4f, 9f, sp); c.drawLine(3.6f, 15f, 20.4f, 15f, sp); c.drawOval(RectF(8.2f, 3f, 15.8f, 21f), sp) }
                Kind.LIBRARY -> { c.drawPath(poly(9f, 18f, 9f, 5.5f, 20f, 3.5f, 20f, 16f), sp); c.drawCircle(6.5f, 18f, 2.6f, sp); c.drawCircle(17.5f, 16f, 2.6f, sp) }
                Kind.PODCAST -> { c.drawRoundRect(RectF(9f, 2.5f, 15f, 13.5f), 3f, 3f, sp); c.drawArc(RectF(5.5f, 5.5f, 18.5f, 17.5f), 0f, 180f, false, sp); c.drawLine(12f, 17.5f, 12f, 21.5f, sp); c.drawLine(8.5f, 21.5f, 15.5f, 21.5f, sp) }
                Kind.RADIO -> { c.drawCircle(12f, 12f, 2f, fp); for (r in listOf(5f, 9f)) { c.drawArc(RectF(12f - r, 12f - r, 12f + r, 12f + r), 135f, 90f, false, sp); c.drawArc(RectF(12f - r, 12f - r, 12f + r, 12f + r), -45f, 90f, false, sp) } }
                Kind.MINE, Kind.HEART_OUTLINE -> c.drawPath(heart(), sp)
                Kind.HEART_FILLED -> c.drawPath(heart(), fp)
                Kind.FILTER -> { c.drawLine(3f, 6f, 21f, 6f, sp); c.drawLine(6f, 12f, 18f, 12f, sp); c.drawLine(10f, 18f, 14f, 18f, sp) }
                Kind.PLAY -> c.drawPath(poly(8f, 5.2f, 19f, 12f, 8f, 18.8f, close = true), fp)
                Kind.PAUSE -> { c.drawRoundRect(RectF(6.5f, 5.2f, 10.2f, 18.8f), 1.2f, 1.2f, fp); c.drawRoundRect(RectF(13.8f, 5.2f, 17.5f, 18.8f), 1.2f, 1.2f, fp) }
                Kind.PLAYING_BARS -> { c.drawRoundRect(RectF(4f, 10f, 7.2f, 17f), 1.2f, 1.2f, fp); c.drawRoundRect(RectF(10.4f, 5f, 13.6f, 17f), 1.2f, 1.2f, fp); c.drawRoundRect(RectF(16.8f, 8f, 20f, 17f), 1.2f, 1.2f, fp) }
                Kind.PREV -> { c.drawRoundRect(RectF(5.6f, 6f, 8f, 18f), 0.9f, 0.9f, fp); c.drawPath(poly(18.5f, 6f, 9.5f, 12f, 18.5f, 18f, close = true), fp) }
                Kind.NEXT -> { c.drawPath(poly(5.5f, 6f, 14.5f, 12f, 5.5f, 18f, close = true), fp); c.drawRoundRect(RectF(16f, 6f, 18.4f, 18f), 0.9f, 0.9f, fp) }
                Kind.BRAND -> {
                    c.save(); c.scale(24f / 64f, 24f / 64f)
                    c.drawPath(Path().apply {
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
                    }, fp)
                    for ((x, y) in listOf(31.2f to 23.6f, 20.6f to 49.4f, 42.6f to 46.2f)) {
                        c.save(); c.rotate(-19f, x, y); c.drawOval(x - 5.3f, y - 3.9f, x + 5.3f, y + 3.9f, fp); c.restore()
                    }
                    c.restore()
                }
                Kind.CROWN -> c.drawPath(poly(3.5f, 18f, 20.5f, 18f, 18.8f, 8.2f, 14.5f, 12f, 12f, 6.2f, 9.5f, 12f, 5.2f, 8.2f, close = true), sp)
                Kind.DOWNLOAD -> { c.drawLine(12f, 4f, 12f, 14.5f, sp); c.drawPath(poly(8f, 10.8f, 12f, 14.8f, 16f, 10.8f), sp); c.drawPath(poly(4.5f, 17f, 4.5f, 19.2f, 19.5f, 19.2f, 19.5f, 17f), sp) }
                Kind.SETTINGS -> { c.drawCircle(12f, 12f, 3.2f, sp); c.drawCircle(12f, 12f, 7.2f, sp); for (d in 0 until 360 step 45) { val r = Math.toRadians(d.toDouble()); c.drawLine((12 + 7.2 * Math.cos(r)).toFloat(), (12 + 7.2 * Math.sin(r)).toFloat(), (12 + 9.4 * Math.cos(r)).toFloat(), (12 + 9.4 * Math.sin(r)).toFloat(), sp) } }
                Kind.CHEVRON_DOWN -> c.drawPath(poly(6f, 9.2f, 12f, 15.2f, 18f, 9.2f), sp)
                Kind.FOLDER -> c.drawPath(poly(3.5f, 7f, 3.5f, 18.5f, 20.5f, 18.5f, 20.5f, 8.5f, 11.5f, 8.5f, 9.5f, 6f, 4.5f, 6f, close = true), sp)
                Kind.TRASH -> { c.drawLine(4f, 6.5f, 20f, 6.5f, sp); c.drawLine(9.5f, 4f, 14.5f, 4f, sp); c.drawPath(poly(6.5f, 6.5f, 7.5f, 19.5f, 16.5f, 19.5f, 17.5f, 6.5f), sp); c.drawLine(10.2f, 10.5f, 10.2f, 16f, sp); c.drawLine(13.8f, 10.5f, 13.8f, 16f, sp) }
                Kind.CHECK -> c.drawPath(poly(5f, 12.5f, 9.8f, 17.2f, 19f, 7.2f), sp)
                Kind.INFO -> { c.drawCircle(12f, 12f, 8.8f, sp); c.drawLine(12f, 11.2f, 12f, 16.2f, sp); c.drawCircle(12f, 8.2f, 1f, fp) }
                Kind.BACK -> c.drawPath(poly(15f, 6f, 9f, 12f, 15f, 18f), sp)
                Kind.CLOSE -> { c.drawLine(6.5f, 6.5f, 17.5f, 17.5f, sp); c.drawLine(17.5f, 6.5f, 6.5f, 17.5f, sp) }
                Kind.PLUS -> { c.drawLine(12f, 5.5f, 12f, 18.5f, sp); c.drawLine(5.5f, 12f, 18.5f, 12f, sp) }
                Kind.QUEUE -> { c.drawLine(4.5f, 7f, 19.5f, 7f, sp); c.drawLine(4.5f, 12f, 19.5f, 12f, sp); c.drawLine(4.5f, 17f, 14.5f, 17f, sp) }
                Kind.MODE_LIST, Kind.MODE_SINGLE -> {
                    c.drawPath(Path().apply { moveTo(3.5f, 11f); lineTo(3.5f, 9f); quadTo(3.5f, 6f, 6.5f, 6f); lineTo(19.5f, 6f) }, sp)
                    c.drawPath(poly(16.8f, 3.2f, 19.8f, 6f, 16.8f, 8.8f), sp)
                    c.drawPath(Path().apply { moveTo(20.5f, 13f); lineTo(20.5f, 15f); quadTo(20.5f, 18f, 17.5f, 18f); lineTo(4.5f, 18f) }, sp)
                    c.drawPath(poly(7.2f, 15.2f, 4.2f, 18f, 7.2f, 20.8f), sp)
                    if (kind == Kind.MODE_SINGLE) c.drawLine(12f, 10f, 12f, 14.2f, sp)
                }
                Kind.MODE_SHUFFLE -> { c.drawPath(poly(3.5f, 17.5f, 7.5f, 17.5f, 16.5f, 6.5f, 20.5f, 6.5f), sp); c.drawPath(poly(17.8f, 3.8f, 20.5f, 6.5f, 17.8f, 9.2f), sp); c.drawPath(poly(3.5f, 6.5f, 7.5f, 6.5f, 10.2f, 9.8f), sp); c.drawPath(poly(13.8f, 14.2f, 16.5f, 17.5f, 20.5f, 17.5f), sp); c.drawPath(poly(17.8f, 14.8f, 20.5f, 17.5f, 17.8f, 20.2f), sp) }
                Kind.MODE_ORDER -> { c.drawLine(3.5f, 7f, 18.5f, 7f, sp); c.drawPath(poly(15.8f, 4.5f, 18.5f, 7f, 15.8f, 9.5f), sp); c.drawLine(3.5f, 12f, 14.5f, 12f, sp); c.drawLine(3.5f, 17f, 18.5f, 17f, sp); c.drawPath(poly(15.8f, 14.5f, 18.5f, 17f, 15.8f, 19.5f), sp) }
                Kind.SPEED -> { c.drawArc(RectF(3.5f, 4.5f, 20.5f, 21.5f), 150f, 240f, false, sp); c.drawLine(12f, 14f, 16.2f, 9.8f, sp); c.drawCircle(12f, 14f, 1.3f, fp) }
                Kind.SLEEP -> c.drawPath(Path().apply { moveTo(19f, 14.8f); arcTo(RectF(4.5f, 4.5f, 19.5f, 19.5f), 22f, 250f, false); arcTo(RectF(9.5f, 3.5f, 20.5f, 14.5f), 195f, -155f, false); close() }, sp)
                Kind.PLAYLIST_ADD -> { c.drawLine(3f, 6f, 19f, 6f, sp); c.drawLine(3f, 12f, 19f, 12f, sp); c.drawLine(3f, 18f, 12f, 18f, sp); c.drawLine(18f, 14.5f, 18f, 21.5f, sp); c.drawLine(14.5f, 18f, 21.5f, 18f, sp) }
                Kind.DRAG_HANDLE -> { c.drawLine(5.5f, 8f, 18.5f, 8f, sp); c.drawLine(5.5f, 12f, 18.5f, 12f, sp); c.drawLine(5.5f, 16f, 18.5f, 16f, sp) }
                Kind.CLOCK -> { c.drawCircle(12f, 12f, 8.5f, sp); c.drawLine(12f, 7.5f, 12f, 12.2f, sp); c.drawLine(12f, 12.2f, 15.2f, 14.2f, sp) }
            }
            c.restore()
        }
    }
}

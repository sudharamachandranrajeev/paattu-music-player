package dev.paattu.paattu

import android.content.Context
import android.graphics.*
import android.widget.ImageButton

/** Fixed hit area, scalable artwork. The negative index mirrors only the skip glyph. */
internal class TransportKey(context: Context, val style: String, val index: Int) : ImageButton(context) {
    var pausing = false
        set(value) {
            if (value != field) { field = value; invalidate() }
        }

    init {
        background = null
        isFocusable = true
    }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeJoin = Paint.Join.ROUND }
    private val triangle = Path().apply {
        moveTo(-8f, -11f)
        lineTo(10f, 0f)
        lineTo(-8f, 11f)
        close()
    }

    override fun onDraw(c: Canvas) {
        c.save()
        c.translate(width / 2f, height / 2f)
        val scale = minOf(width / 74f, height / 72f) * if (isPressed) .93f else 1f
        c.scale(scale, scale)
        val main = index == 0
        val ink = 0xff171d29.toInt()
        val orange = 0xffff923e.toInt()
        var glyph = Color.WHITE
        fun fill(color: Int) {
            paint.shader = null
            paint.style = Paint.Style.FILL
            paint.color = color
        }
        fun gradient(top: Int, bottom: Int) {
            fill(Color.WHITE)
            paint.shader = LinearGradient(0f, -31f, 0f, 31f, top, bottom, Shader.TileMode.CLAMP)
        }
        fun outline(color: Int, width: Float) {
            fill(color)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = width
        }
        when (style) {
            "amber" -> if (main) {
                gradient(0xffffe5a8.toInt(), 0xffffa548.toInt())
                c.drawCircle(0f, 0f, 30f, paint)
                glyph = ink
            }
            "porcelain" -> {
                val r = if (main) 31f else 26f
                fill(0x4092a1b7)
                c.drawRoundRect(-r+1, -r+3, r+2, r+4, 19f, 19f, paint)
                if (main) gradient(0xff78baff.toInt(), 0xff3161dc.toInt())
                else {
                    gradient(Color.WHITE, 0xffd4dce9.toInt())
                    glyph = ink
                }
                c.drawRoundRect(-r, -r, r, r, 19f, 19f, paint)
            }
            "tape" -> {
                if (main) {
                    gradient(0xffffb662.toInt(), 0xffeb6424.toInt())
                    glyph = ink
                } else gradient(0xff505159.toInt(), 0xff232429.toInt())
                c.drawRoundRect(-35f,-31f,35f,31f,6f,6f,paint)
                fill(0x48000000)
                for (y in 21..27 step 3) c.drawLine(-21f,y.toFloat(),21f,y.toFloat(),paint)
                fill(if (main) ink else orange)
                c.drawCircle(0f,-22f,2f,paint)
            }
            "draft" -> {
                fill(ink)
                if (main) {
                    c.drawCircle(0f,0f,26f,paint)
                    outline(0xfff06920.toInt(),3f)
                    c.drawArc(-30f,-30f,30f,30f,-120f,246f,false,paint)
                } else {
                    glyph = ink
                    outline(ink,1.4f)
                    c.drawCircle(0f,0f,22f,paint)
                    for (x in -20..20 step 4) c.drawLine(x.toFloat(),-31f,x.toFloat(),if (x%10 == 0) -26f else -29f,paint)
                }
            }
            "vinyl" -> if (main) {
                gradient(Color.WHITE, 0xff737784.toInt())
                c.drawCircle(0f,0f,35f,paint)
                fill(Color.BLACK)
                c.drawCircle(0f,0f,33f,paint)
                outline(0xff45454c.toInt(),1f)
                for (r in 24..32 step 3) c.drawCircle(0f,0f,r.toFloat(),paint)
                fill(orange)
                c.drawCircle(0f,0f,22f,paint)
                glyph = ink
            }
        }
        fill(glyph)
        if (main && pausing) {
            for (x in listOf(-10f,3f)) c.drawRoundRect(x,-12f,x+7f,12f,2f,2f,paint)
        } else {
            if (!main) {
                c.scale(index.toFloat(),1f)
                c.drawRoundRect(8f,-12f,13f,12f,2f,2f,paint)
                c.translate(-4f,0f)
            } else c.scale(1.25f,1.25f)
            paint.style = if (!main && style == "draft") Paint.Style.STROKE else Paint.Style.FILL_AND_STROKE
            paint.strokeWidth = 2.5f
            c.drawPath(triangle,paint)
        }
        if (isFocused) {
            outline(glyph,2f)
            c.drawCircle(0f,0f,17f,paint)
        }
        c.restore()
    }
}

package dev.paattu.paattu

import kotlin.math.sqrt

// 360 × 224 design units. Only the transport moves, the moulding is drawn once.
internal interface TapeSurface {
    fun sleeve(x: Float, y: Float, side: Float)
    fun script(text: String, x: Float, baseline: Float, size: Float, width: Float, color: Long)
    fun panel(x: Float, y: Float, w: Float, h: Float, r: Float, top: Long, bottom: Long = top)
    fun disc(x: Float, y: Float, r: Float, top: Long, bottom: Long = top)
    fun label(s: String, x: Float, y: Float, size: Float, color: Long, heavy: Boolean = false)
    fun save()
    fun restore()
    fun clip(x: Float, y: Float, w: Float, h: Float)
    fun turn(degrees: Float, x: Float, y: Float)
}

// Sample the current media-session cover only. Reduce the image to 40x40
// first, then soften it in place. The lock screen never resolves a URL.
internal class TapePalette private constructor(val accent: Long, val paper: Long, val shade: Long) {
    companion object {
        const val SIDE = 40
        fun sample(pixels: IntArray): TapePalette? {
            if (pixels.size != SIDE * SIDE) return null
            var red = 0L
            var green = 0L
            var blue = 0L
            var weight = 0L
            for (c in pixels) {
                if (c ushr 24 < 128) continue
                val r = c shr 16 and 255
                val g = c shr 8 and 255
                val b = c and 255
                val chroma = maxOf(r, g, b) - minOf(r, g, b)
                // Let saturated highlights survive a largely black sleeve.
                val w = (chroma * chroma + 100).toLong()
                red += r * w
                green += g * w
                blue += b * w
                weight += w
            }
            if (weight == 0L) return null
            fun tint(white: Int): Long {
                fun channel(total: Long) = ((total / weight) * (100 - white) + 255L * white) / 100
                return 0xff000000L or (channel(red) shl 16) or (channel(green) shl 8) or channel(blue)
            }
            return TapePalette(tint(18), tint(77), tint(54))
        }

        fun soften(pixels: IntArray) {
            require(pixels.size == SIDE * SIDE)
            val temp = IntArray(pixels.size)
            // Small separable box filter. No per-frame work or full-size blur.
            repeat(2) {
                for (axis in 0..1) {
                    val src = if (axis == 0) pixels else temp
                    val dst = if (axis == 0) temp else pixels
                    for (i in src.indices) {
                        var r = 0
                        var g = 0
                        var b = 0
                        for (offset in -2..2) {
                            val x = i % SIDE + if (axis == 0) offset else 0
                            val y = i / SIDE + if (axis == 1) offset else 0
                            val c = src[x.coerceIn(0, SIDE - 1) + SIDE * y.coerceIn(0, SIDE - 1)]
                            r += c shr 16 and 255
                            g += c shr 8 and 255
                            b += c and 255
                        }
                        dst[i] = (255 shl 24) or ((r / 5) shl 16) or ((g / 5) shl 8) or (b / 5)
                    }
                }
            }
        }
    }
}

internal class TapeArt(private val silver: Boolean) {
    private val black = 0xff111218
    private val white = 0xfff8f4eb
    private val acid = if (silver) 0xff6743ac else 0xffffbe26
    private val labelInk = if (silver) 0xff282335 else black
    private val plastic = if (silver) 0xffd5d5dc else 0xff292b31
    private val metal = if (silver) 0xfffafbff else 0xff585a61
    private val ink = if (silver) black else white

    fun shell(s: TapeSurface, title: String, artist: String, palette: TapePalette?) = with(s) {
        // Bevel, cast edge and recessed inner seam.
        panel(8f, 13f, 344f, 209f, 14f, 0x37000000)
        panel(5f, 8f, 350f, 210f, 13f, 0x53000000)
        panel(4f, 5f, 352f, 210f, 12f, metal, black)
        panel(5.5f, 7f, 349f, 204f, 11f, plastic, metal)
        panel(8f, 9f, 344f, 199f, 9f, metal, plastic)
        panel(9f, 10f, 342f, 196f, 8f, if (silver) 0xfff5f5fa else 0xff3e4048, plastic)
        // Fine brushed horizontal grain and ribs along the gripping surfaces.
        repeat(97) {
            panel(11f, 12f + 2f * it, 338f, .42f, 0f, if (it % 3 == 0) 0x11000000 else 0x11ffffff)
        }
        for (side in 0..1) {
            val x = if (side == 0) 13f else 337f
            repeat(29) {
                panel(x, 51f + it * 4f, 10f, 2f, 1f, 0x43ffffff, 0x72000000)
            }
        }
        panel(26f, 17f, 308f, 144f, 10f, 0xff17181d, metal)
        panel(28f, 19f, 304f, 140f, 8f, palette?.paper ?: if (silver) 0xfff8f7fb else 0xffffd15d,
            palette?.shade ?: if (silver) 0xffe2dff0 else 0xffffb218)
        panel(37f, 23f, 35f, 35f, 2f, labelInk)
        if (palette != null) sleeve(38f, 24f, 33f)
        else label("A", 46.5f, 48f, 21f, if (silver) white else acid, true)
        script(title, 79f, 40f, 16f, 192f, labelInk)
        script(artist, 79f, 55f, 10.8f, 192f, labelInk)
        label("90", 280f, 44f, 23f, labelInk, true)
        label(if (silver) "METAL IV" else "CHROME II", 277f, 55f, 7f, labelInk)
        panel(39f, 59f, 281f, 1.2f, .5f, labelInk)
        panel(39f, 61f, 281f, .7f, .35f, labelInk)
        // Smoked polycarbonate window and printed tracking rule.
        panel(46f, 68f, 268f, 69f, 34.5f, 0x80000000, 0xaaffffff)
        panel(47f, 69f, 266f, 66f, 33f, 0xff0b0a0e, 0xff36353e)
        panel(49f, 71f, 262f, 62f, 31f, 0xff373841, 0xff0e0f13)
        panel(136f, 86f, 88f, 31f, 4f, 0xff000000, 0xff64656c)
        repeat(13) {
            panel(138f + it * 7f, 120f, .8f, if (it % 3 == 0) 5f else 2.4f, .4f, 0xffc1c4ce)
        }
        label("PAATTU   /   A", 42f, 150f, 8f, labelInk, true)
        label("70 µs   /   STEREO", 211f, 150f, 8f, labelInk)
        repeat(6) {
            save()
            turn(21f, 118f + 6 * it, 146f)
            panel(116f + 6 * it, 141f, 4f, 10f, .2f, palette?.accent ?: if (silver) acid else black)
            restore()
        }
        // Lower head aperture, alignment pins, rollers and screw heads.
        panel(62f, 165f, 236f, 43f, 9f, 0x52000000, 0x55ffffff)
        panel(63.5f, 166.5f, 233f, 40f, 8f, metal, plastic)
        for (side in 0..1) {
            val x = if (side == 0) 89f else 271f
            val socket = if (side == 0) 108f else 232f
            disc(x, 187f, 10f, plastic, white)
            disc(x, 187f, 8.6f, black, 0xff51535a)
            disc(x, 187f, 4f, white, 0xff696b73)
            panel(socket, 177f, 20f, 20f, 4f, 0x66000000, 0xccffffff)
            panel(socket + 1.4f, 178.4f, 17.2f, 17.2f, 3f, black, 0xff444652)
        }
        panel(143f, 177f, 74f, 20f, 5f, black, 0xff34363a)
        repeat(4) {
            val x = if (it % 2 == 0) 18f else 342f
            val y = if (it < 2) 24f else 193f
            disc(x, y, 7f, 0x71000000, 0x56ffffff)
            disc(x, y, 5.7f, black)
            disc(x, y, 4.6f, 0xffe6e6eb, 0xff53555e)
            save()
            turn(20f + 29f * it, x, y)
            panel(x - 3f, y - .72f, 6f, 1.45f, .5f, black)
            panel(x - .72f, y - 3f, 1.45f, 6f, .5f, black)
            restore()
        }
    }

    fun transport(s: TapeSurface, progress: Float, turnAngle: Float, running: Boolean) = with(s) {
        save()
        clip(138f, 88f, 84f, 27f)
        panel(138f, 88f, 84f, 27f, 2f, 0xff9e9ca4, 0xffe0e0e4)
        // Constant tape thickness, so wound area is proportional to time.
        for (side in 0..1) {
            val x = if (side == 0) 93f else 267f
            val amount = if (side == 0) 1f - progress else progress
            val radius = sqrt(46f * 46f + amount * (84f * 84f - 46f * 46f))
            disc(x, 102f, radius, 0xff201a1b)
            repeat(12) {
                disc(x, 102f, radius - it * 3.5f, if (it % 2 == 0) 0xff261e20 else 0xff31292a)
            }
        }
        panel(138f, 88f, 84f, 10f, .5f, 0x86ffffff, 0x03ffffff)
        restore()
        for (side in 0..1) {
            val x = if (side == 0) 93f else 267f
            disc(x, 102f, 30f, 0xff111013)
            disc(x, 102f, 28.5f, if (silver) acid else 0xff81838c)
            disc(x, 102f, 26.8f, 0xff191a21)
            disc(x, 102f, 22f, 0xffd5d5d9)
            disc(x, 102f, 19f, 0xff0b0b10)
            save()
            turn(turnAngle + side * 19f, x, 102f)
            repeat(6) {
                panel(x - 3.4f, 81f, 6.8f, 9f, 1.3f, 0xffe7e6e3)
                panel(x - 3f, 89f, 6f, 1.8f, .5f, 0xff737780)
                panel(x - 1f, 76.5f, 2f, 3f, .7f, 0xff989aa4)
                turn(60f, x, 102f)
            }
            restore()
            disc(x, 102f, 8f, 0xff2e2e36)
            disc(x, 102f, 6f, 0xff15151b)
        }
        disc(155f, 187f, 6.4f, if (running) 0x38ffb326 else 0x00000000)
        disc(155f, 187f, 3.5f, if (running) 0xffffbd2b else 0xff7a7a85)
        label(if (running) "PLAY" else "HOLD", 168f, 190.5f, 10f, white, true)
    }
}

package dev.paattu.paattu

import kotlin.math.roundToInt

/** All faces share a 360-unit width and the same session clock. The shell is
 * cached per song/size. Only moving parts are drawn on the playback tick. */
internal class DeckArt(private val id: String) {
    private val classic = TapeArt(id == "silver")
    val height = when (id) {
        "pocket", "vinyl" -> 280f
        "schematic" -> 266f
        else -> 224f
    }
    private val black = 0xff101319
    private val white = 0xfff7f7f3
    private val gold = 0xffffc12a
    private val orange = 0xffff661d
    private val steel = 0xffa5abb2

    fun shell(s: TapeSurface, title: String, artist: String, palette: TapePalette?) {
        when (id) {
            "pocket" -> s.pocket(title, artist, palette)
            "vinyl" -> s.vinyl(palette)
            "schematic" -> s.dial()
            else -> classic.shell(s, title, artist, palette)
        }
    }

    fun transport(s: TapeSurface, progress: Float, angle: Float, running: Boolean, timed: Boolean = true) {
        val p = progress.coerceIn(0f, 1f)
        when (id) {
            "pocket" -> s.reels(p, angle, running)
            "vinyl" -> s.arm(p, angle, running)
            "schematic" -> s.readout(p, running, timed)
            else -> classic.transport(s, p, angle, running)
        }
    }

    private fun TapeSurface.screw(x: Float, y: Float) {
        disc(x, y, 4.2f, black, steel)
        disc(x, y, 3.5f, 0xff525660, 0xff16171a)
        panel(x - 2f, y - .6f, 4f, 1.2f, .5f, black)
        panel(x - .6f, y - 2f, 1.2f, 4f, .5f, black)
    }

    private fun TapeSurface.pocket(title: String, artist: String, palette: TapePalette?) {
        panel(37f, 8f, 288f, 269f, 27f, 0x43000000)
        panel(35f, 3f, 288f, 269f, 26f, 0xff848890, black)
        panel(37f, 5f, 284f, 262f, 24f, 0xff42454d, 0xff202126)
        panel(42f, 10f, 274f, 252f, 20f, 0xff222429, 0xff54565e)
        panel(43f, 11f, 272f, 250f, 19f, 0xff393b42, 0xff292a30)
        label("PAATTU", 56f, 38f, 14f, white, true)
        label("POCKET  /  01", 56f, 51f, 7.7f, steel)
        panel(56f, 63f, 85f, 1f, 0f, 0x44ffffff)
        panel(56f, 109f, 84f, 84f, 5f, black)
        label("A", 83f, 165f, 42f, gold, true)
        sleeve(59f, 112f, 78f)
        script(title, 56f, 210f, 12f, 91f, white)
        script(artist, 56f, 224f, 9f, 90f, palette?.paper ?: steel)
        repeat(13) { col ->
            repeat(3) { row -> disc(58f + col * 5f, 237f + row * 4f, 1.3f, black) }
        }
        panel(149f, 13f, 149f, 245f, 67f, black, 0xff63666e)
        panel(151f, 16f, 145f, 238f, 65f, 0xff080808)
        panel(162f, 24f, 123f, 221f, 57f, 0xff28201a, 0xff0a0906)
        panel(170f, 27f, 105f, 215f, 49f, 0xffffd451, 0xffe39005)
        panel(187f, 47f, 66f, 176f, 30f, 0xffb87802, 0xffffed92)
        panel(189f, 49f, 62f, 172f, 29f, 0xff181210)
        panel(210f, 115f, 20f, 40f, 4f, 0xff39312a, 0xffac9b87)
        save()
        turn(-90f, 265f, 173f)
        label("STEREO   •   A", 265f, 173f, 8f, black, true)
        restore()
        screw(303f, 29f)
        screw(303f, 242f)
    }

    private fun TapeSurface.reels(p: Float, angle: Float, running: Boolean) {
        disc(65f, 83f, 8f, if (running) gold else steel)
        disc(65f, 83f, 4.5f, black)
        label(if (running) "PLAY" else "HOLD", 82f, 87f, 10f, white, true)
        panel(212f, 117f, 16f, 36f * (1 - p), 1f, 0xff231c1a)
        for (i in 0..1) {
            val y = 82f + i * 106f
            disc(220f, y, 23f, 0xff080808)
            disc(220f, y, 20f, 0xfff5f1e3, 0xff888481)
            disc(220f, y, 16f, 0xff28252a, 0xff101011)
            save()
            turn(angle + 25f * i, 220f, y)
            repeat(6) {
                panel(217.5f, y - 17f, 5f, 7f, 1f, 0xffd7d7d3)
                turn(60f, 220f, y)
            }
            restore()
        }
    }

    private fun TapeSurface.dial() {
        disc(180f, 135f, 130f, 0x43000000)
        disc(180f, 132f, 130f, 0xff484c50, black)
        disc(180f, 132f, 125f, black, 0xff575858)
        disc(180f, 132f, 121f, 0xfffefefd, 0xffe0e4e9)
        save()
        repeat(120) {
            val major = it % 5 == 0
            panel(if (major) 179f else 179.55f, 13f, if (major) 2f else .9f,
                if (major) 8f else 4f, 0f, black)
            turn(3f, 180f, 132f)
        }
        restore()
        disc(180f, 132f, 109f, 0xffbcc2c6)
        disc(180f, 132f, 108f, 0xfff5f6f7)
        for (y in -19..19) for (x in -19..19) {
            if (x*x + y*y < 401) disc(180f + x*5, 132f + y*5, .58f, 0xffc4c9d2)
        }
        panel(116f, 57f, 128f, 150f, 0f, 0xffadb4bc)
        panel(117f, 58f, 126f, 148f, 0f, white)
        label("P A A T T U", 143f, 75f, 11f, black, true)
        panel(86f, 83f, 188f, 89f, 1f, 0xffa1a8b0)
        panel(87f, 84f, 186f, 87f, 0f, 0xfff9fafb)
        for (x in listOf(86f, 274f)) for (y in listOf(83f, 172f)) {
            panel(x - 3f, y, 7f, 1f, 0f, black)
            panel(x, y - 3f, 1f, 7f, 0f, black)
        }
        label("TRACK POSITION", 137f, 101f, 10f, black)
        label("01", 123f, 75f, 9f, 0xffb33800)
        panel(225f, 65f, 8f, 8f, 0f, orange)
        label("AUDIO  /  03", 150f, 224f, 8f, black)
    }

    // Fixed-width instrument digits stay aligned across font and locale changes.
    private fun TapeSurface.digit(value: Int, x: Float) {
        val mask = segments[value]
        fun bar(bit: Int, dx: Float, dy: Float, w: Float, h: Float) {
            panel(x + dx, 109f + dy, w, h, 1.4f, if (mask and bit != 0) black else 0xffeef0f2)
        }
        bar(1, 3f, 0f, 23f, 6f)
        bar(2, 23f, 3f, 6f, 19f)
        bar(4, 23f, 25f, 6f, 19f)
        bar(8, 3f, 41f, 23f, 6f)
        bar(16, 0f, 25f, 6f, 19f)
        bar(32, 0f, 3f, 6f, 19f)
        bar(64, 3f, 20.5f, 23f, 6f)
    }

    private val segments = intArrayOf(63, 6, 91, 79, 102, 109, 125, 7, 127, 111)

    private fun TapeSurface.readout(p: Float, running: Boolean, timed: Boolean) {
        label(if (running) "PLAYING" else "PAUSED", 159f, 201f, 9f, black, true)
        if (!timed) {
            panel(144f, 130f, 30f, 6f, 1f, black)
            panel(186f, 130f, 30f, 6f, 1f, black)
            return
        }
        val value = (p * 100).toInt()
        val left = if (value == 100) 115f else 133f
        if (value == 100) digit(1, left)
        val tens = if (value == 100) left + 36f else left
        digit(value / 10 % 10, tens)
        digit(value % 10, tens + 36f)
        label("%", tens + 73f, 153f, 24f, black, true)
        repeat(20) {
            panel(125f + it * 5.55f, 178f, 4.1f, 10f, .7f, if (it < (p * 20).roundToInt()) orange else 0xffd1d5dc)
        }
        save()
        turn(p * 360, 180f, 132f)
        disc(180f, 18f, 4.5f, orange)
        restore()
    }

    private fun TapeSurface.vinyl(palette: TapePalette?) {
        panel(6f, 10f, 348f, 267f, 17f, 0x55000000)
        panel(5f, 3f, 350f, 268f, 17f, 0xffbcc6c7, 0xff131820)
        panel(7f, 5f, 346f, 262f, 15f, 0xff435059, 0xff19232d)
        panel(11f, 9f, 338f, 254f, 12f, 0xff23333a, 0xff111823)
        disc(137f, 137f, 123f, 0xff10151c)
        disc(137f, 135f, 121f, 0xffebe5cc, 0xff757b7d)
        disc(137f, 135f, 118f, black)
        // Groove groups, run-out band and reflections are fixed under the light.
        repeat(48) {
            val r = 115f - it * 1.55f
            disc(137f, 135f, r, if (it % 10 == 0) 0xff070a11 else 0xff292e39)
            disc(137f, 135f, r - .56f, 0xff101420)
        }
        save()
        turn(-52f, 137f, 135f)
        repeat(720) {
            val distance = kotlin.math.abs(it % 360 - 180)
            if (distance < 52) {
                val opacity = (52 - distance).toLong()
                panel(136.47f, 20f, 1.06f, 74f, 0f, (opacity shl 24) or 0xffeed3)
            }
            turn(.5f, 137f, 135f)
        }
        restore()
        disc(137f, 135f, 41f, 0xff06070c)
        disc(137f, 135f, 39f, 0xffffc362, 0xffed7921)
        panel(268f, 10f, 1f, 251f, 0f, 0x25ffffff)
        label("PAATTU", 279f, 31f, 12f, white, true)
        label("DIRECT DRIVE", 279f, 43f, 7.5f, palette?.paper ?: steel)
        panel(277f, 158f, 62f, 60f, 5f, black)
        label("LP", 295f, 194f, 20f, white, true)
        sleeve(280f, 160f, 56f)
        label("SIDE   A", 285f, 244f, 9f, white)
        screw(23f, 23f)
        screw(23f, 247f)
    }

    private fun TapeSurface.arm(p: Float, angle: Float, running: Boolean) {
        save()
        turn(angle, 137f, 135f)
        label("PAATTU", 117f, 122f, 9f, black, true)
        label("STEREO", 124f, 154f, 7f, black)
        panel(109f, 127f, 56f, .8f, 0f, 0x77000000)
        label("A", 111f, 139f, 8f, black, true)
        label("33", 153f, 139f, 7f, black)
        restore()
        disc(137f, 135f, 5f, black)
        disc(137f, 134f, 3.2f, white, steel)
        disc(306f, 91f, 29f, 0xff0c1119)
        save()
        // Pivot and stylus stay at a fixed distance as the needle travels inward.
        turn(36f + p * 24f, 306f, 91f)
        panel(304f, 64f, 10f, 159f, 4f, 0x66000000)
        panel(302f, 60f, 8f, 165f, 4f, 0xffafb6bb, 0xff88817b)
        panel(303f, 62f, 2f, 160f, 1f, white)
        panel(294f, 54f, 24f, 22f, 4f, 0xffd6d5c7, 0xff41444c)
        panel(297f, 204f, 18f, 32f, 3f, black, 0xff434852)
        panel(298f, 215f, 16f, 19f, 2f, 0xffffb54a, 0xffe45e14)
        panel(301f, 221f, 10f, 2f, 1f, black)
        restore()
        disc(306f, 91f, 22f, 0xffebe5d7, 0xff555a62)
        disc(306f, 91f, 17f, 0xff61676b, 0xffe2ddcb)
        disc(306f, 91f, 6f, black)
        disc(306f, 91f, 3.2f, if (running) gold else steel)
    }
}

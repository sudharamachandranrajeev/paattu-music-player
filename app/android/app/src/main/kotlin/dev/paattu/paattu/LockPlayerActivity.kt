package dev.paattu.paattu

import android.animation.ValueAnimator
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.MediaMetadata
import android.media.browse.MediaBrowser
import android.media.session.MediaController
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.TextUtils
import android.text.format.DateFormat
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.LinearLayout.LayoutParams
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextClock
import android.widget.TextView
import java.util.Locale
import kotlin.math.roundToInt

// A dedicated screen opened by the listener. Only playback controls are
// reachable above the keyguard. Leaving it never dismisses the keyguard.
class LockPlayerActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var browser: MediaBrowser
    private var session: MediaController? = null
    private var playback: PlaybackState? = null
    private var total = 0L
    private var scrubbing = false
    private var active = false
    private var motion = true
    private lateinit var tape: Cassette
    private lateinit var titleLine: TextView
    private lateinit var artistLine: TextView
    private lateinit var elapsed: TextView
    private lateinit var duration: TextView
    private lateinit var seek: SeekBar
    private lateinit var previous: ImageButton
    private lateinit var toggle: ImageButton
    private lateinit var next: ImageButton

    private val silver by lazy { intent.getStringExtra("theme") == "silver" }
    private val ink get() = if (silver) 0xff211f2c.toInt() else 0xfffbf9f2.toInt()
    private val dim get() = if (silver) 0xff565165.toInt() else 0xffb8bac1.toInt()
    private val tint get() = if (silver) 0xff6942a9.toInt() else 0xffffc639.toInt()
    private val paper get() = if (silver) 0xffefedf5.toInt() else 0xff141519.toInt()
    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    @Suppress("DEPRECATION")
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (Build.VERSION.SDK_INT >= 27) setShowWhenLocked(true)
        else window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
        window.statusBarColor = paper
        window.navigationBarColor = paper
        if (silver) {
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or
                (if (Build.VERSION.SDK_INT >= 26) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0)
        }
        buildFace()
        browser = MediaBrowser(
            this, ComponentName(this, "com.ryanheise.audioservice.AudioService"),
            object : MediaBrowser.ConnectionCallback() {
                override fun onConnected() {
                    if (!active || !browser.isConnected) return
                    val local = MediaController(this@LockPlayerActivity, browser.sessionToken)
                    if (local.packageName != packageName) return finish()
                    session = local
                    local.registerCallback(callback, handler)
                    metadata(local.metadata)
                    stateChanged(local.playbackState)
                }
                override fun onConnectionFailed() = disconnected()
                override fun onConnectionSuspended() = disconnected()
            }, null
        )
    }

    private val callback = object : MediaController.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackState?) = stateChanged(state)
        override fun onMetadataChanged(metadata: MediaMetadata?) = this@LockPlayerActivity.metadata(metadata)
        override fun onSessionDestroyed() = disconnected()
    }

    override fun onStart() {
        super.onStart()
        active = true
        motion = if (Build.VERSION.SDK_INT >= 26) ValueAnimator.areAnimatorsEnabled()
            else Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f
        stateChanged(null)
        browser.connect()
    }

    override fun onStop() {
        active = false
        releaseSession()
        browser.disconnect()
        super.onStop()
    }

    private fun releaseSession() {
        handler.removeCallbacks(tick)
        session?.unregisterCallback(callback)
        session = null
        playback = null
        scrubbing = false
    }

    private fun disconnected() {
        releaseSession()
        metadata(null)
        titleLine.text = "Player unavailable"
        artistLine.text = "Close and reopen this player to reconnect"
        stateChanged(null)
    }

    private fun metadata(item: MediaMetadata?) {
        titleLine.text = item?.description?.title ?: "No song playing"
        artistLine.text = item?.getText(MediaMetadata.METADATA_KEY_ARTIST) ?: item?.description?.subtitle ?: ""
        total = (item?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L).coerceAtLeast(0L)
        duration.text = if (total > 0) stamp(total) else "–:––"
        scrubbing = false
        stateChanged(playback)
    }

    private fun stateChanged(state: PlaybackState?) {
        playback = state
        val playing = state?.state == PlaybackState.STATE_PLAYING
        val busy = state?.state == PlaybackState.STATE_BUFFERING || state?.state == PlaybackState.STATE_CONNECTING
        val actions = state?.actions ?: 0L
        fun can(action: Long) = (actions and action) != 0L
        previous.isEnabled = can(PlaybackState.ACTION_SKIP_TO_PREVIOUS)
        next.isEnabled = can(PlaybackState.ACTION_SKIP_TO_NEXT)
        seek.isEnabled = total > 0 && can(PlaybackState.ACTION_SEEK_TO)
        toggle.isEnabled = !busy && (can(PlaybackState.ACTION_PLAY_PAUSE) ||
            can(if (playing) PlaybackState.ACTION_PAUSE else PlaybackState.ACTION_PLAY))
        toggle.contentDescription = if (busy) "Loading" else if (playing) "Pause" else "Play"
        toggle.setImageResource(if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
        for (button in listOf(previous, toggle, next)) button.alpha = if (button.isEnabled) 1f else 0.4f
        handler.removeCallbacks(tick)
        tick.run()
    }

    private val tick = object : Runnable {
        override fun run() {
            if (!active) return
            val state = playback
            val running = state?.state == PlaybackState.STATE_PLAYING
            val position = if (state == null) 0L else {
                val delta = if (running && state.lastPositionUpdateTime > 0)
                    (SystemClock.elapsedRealtime() - state.lastPositionUpdateTime).coerceAtLeast(0L) else 0L
                (state.position + (delta * state.playbackSpeed).toLong()).coerceAtLeast(0L)
            }
            val fraction = if (total == 0L) 0f else (position.toFloat() / total).coerceIn(0f, 1f)
            if (!scrubbing) {
                elapsed.text = stamp(position)
                seek.progress = (fraction * seek.max).roundToInt()
            }
            tape.update(fraction, if (motion) (position % 4000) * 0.09f else 0f, running)
            if (running) handler.postDelayed(this, if (motion) 60L else 1000L)
        }
    }

    private fun stamp(ms: Long) = String.format(Locale.ROOT, "%d:%02d", ms / 60000, ms / 1000 % 60)

    private fun label(size: Float, color: Int) = TextView(this).apply {
        textSize = size
        setTextColor(color)
        gravity = Gravity.CENTER
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }

    private fun button(icon: Int, name: String, primary: Boolean = false, action: () -> Unit) =
        ImageButton(this).apply {
            setImageResource(icon)
            contentDescription = name
            imageTintList = ColorStateList.valueOf(if (primary) paper else ink)
            val fill = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(if (primary) tint else if (silver) 0xffdfdce8.toInt() else 0xff282a31.toInt())
            }
            background = RippleDrawable(ColorStateList.valueOf(0x33909090), fill, null)
            isFocusable = true
            setOnClickListener { action() }
        }

    private fun buildFace() {
        val wide = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val scroll = ScrollView(this).apply {
            setBackgroundColor(paper)
            fitsSystemWindows = true
            isFillViewport = true
        }
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(20), dp(10), dp(20), dp(16))
        }
        scroll.addView(page, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        val bar = FrameLayout(this)
        bar.addView(label(12f, dim).apply {
            text = "PAATTU   /   STEREO"
            letterSpacing = 0.15f
            typeface = Typeface.DEFAULT_BOLD
        }, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT, Gravity.CENTER))
        bar.addView(button(android.R.drawable.ic_menu_close_clear_cancel, "Close player") { finish() },
            FrameLayout.LayoutParams(dp(48), dp(48), Gravity.END or Gravity.CENTER_VERTICAL))
        page.addView(bar, LayoutParams(MATCH_PARENT, WRAP_CONTENT))

        val stage = LinearLayout(this).apply {
            orientation = if (wide) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
            gravity = Gravity.CENTER
        }
        page.addView(stage, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        val left = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }
        val right = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            if (wide) setPadding(dp(18), 0, 0, 0)
        }
        fun pane() = if (wide) LayoutParams(0, WRAP_CONTENT, 1f) else LayoutParams(MATCH_PARENT, WRAP_CONTENT)
        stage.addView(left, pane())
        stage.addView(right, pane())
        val day = DateFormat.getBestDateTimePattern(Locale.getDefault(), "EEEEMMMd")
        left.addView(TextClock(this).apply {
            format12Hour = day
            format24Hour = day
            setTextColor(dim)
            textSize = 16f
            setPadding(0, dp(if (wide) 0 else 10), 0, 0)
        })
        left.addView(TextClock(this).apply {
            format12Hour = "h:mm"
            format24Hour = "HH:mm"
            setTextColor(ink)
            textSize = if (wide) 40f else 66f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = -0.055f
            includeFontPadding = false
        })
        tape = Cassette(this, silver, tint)
        left.addView(tape, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
            topMargin = dp(if (wide) 4 else 22)
            bottomMargin = dp(if (wide) 0 else 18)
        })
        titleLine = label(24f, ink).apply {
            text = "Connecting…"
            maxLines = 2
            typeface = Typeface.DEFAULT_BOLD
        }
        artistLine = label(15f, dim)
        right.addView(titleLine)
        right.addView(artistLine)
        val timeline = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        elapsed = label(12f, dim)
        duration = label(12f, dim)
        timeline.addView(elapsed)
        seek = SeekBar(this).apply {
            max = 1000
            contentDescription = "Song position"
            progressTintList = ColorStateList.valueOf(tint)
            thumbTintList = ColorStateList.valueOf(tint)
            progressBackgroundTintList = ColorStateList.valueOf(if (silver) 0xffcbc7d8.toInt() else 0xff484951.toInt())
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onStartTrackingTouch(bar: SeekBar) { scrubbing = true }
                override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {
                    if (!fromUser) return
                    val ms = total * progress / bar.max
                    elapsed.text = stamp(ms)
                    if (!scrubbing) session?.transportControls?.seekTo(ms)
                }
                override fun onStopTrackingTouch(bar: SeekBar) {
                    if (scrubbing) session?.transportControls?.seekTo(total * bar.progress / bar.max)
                    scrubbing = false
                }
            })
        }
        timeline.addView(seek, LayoutParams(0, dp(48), 1f))
        timeline.addView(duration)
        right.addView(timeline, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(10) })
        val controls = LinearLayout(this).apply { gravity = Gravity.CENTER }
        previous = button(android.R.drawable.ic_media_previous, "Previous song") { session?.transportControls?.skipToPrevious() }
        toggle = button(android.R.drawable.ic_media_play, "Play", true) {
            if (playback?.state == PlaybackState.STATE_PLAYING) session?.transportControls?.pause()
            else session?.transportControls?.play()
        }
        next = button(android.R.drawable.ic_media_next, "Next song") { session?.transportControls?.skipToNext() }
        controls.addView(previous, LayoutParams(dp(54), dp(54)))
        controls.addView(toggle, LayoutParams(dp(72), dp(72)).apply {
            setMargins(dp(18), 0, dp(18), 0)
        })
        controls.addView(next, LayoutParams(dp(54), dp(54)))
        right.addView(controls, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(6) })
        setContentView(scroll)
    }
}

// The tape pack migrates between the two hubs as the song advances. Drawing in
// label coordinates keeps the reel teeth aligned even on very narrow displays.
private class Cassette(context: Context, private val silver: Boolean, private val accent: Int) : View(context) {
    private val ink = 0xff191920.toInt()
    private val steel = 0xffc8c9cd.toInt()
    private val strip = if (silver) 0xffdfdce9.toInt() else 0xffffc639.toInt()
    private val shell = if (silver) 0xffd3d2d4.toInt() else 0xff35363c.toInt()
    private val rim = if (silver) 0xfffefdfd.toInt() else 0xff54545b.toInt()
    private val lettering = if (silver) ink else Color.WHITE
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val face = LinearGradient(0f, 0f, 0f, 224f, rim, shell, Shader.TileMode.CLAMP)
    private val tray = Path().apply {
        moveTo(56f, 210f)
        lineTo(72f, 166f)
        lineTo(288f, 166f)
        lineTo(304f, 210f)
        close()
    }
    private val bold = Typeface.create("sans-serif-black", Typeface.NORMAL)
    private var fraction = 0f
    private var angle = 0f
    private var running = false

    fun update(position: Float, turn: Float, playing: Boolean) {
        fraction = position
        angle = turn
        running = playing
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = (minOf(w.toFloat(), resources.displayMetrics.density * 455f) * 224f / 360f).roundToInt()
        setMeasuredDimension(w, resolveSize(h, heightMeasureSpec))
    }

    override fun onDraw(canvas: Canvas) {
        val scale = minOf(width / 360f, height / 224f)
        canvas.save()
        canvas.translate((width - 360 * scale) / 2, 0f)
        canvas.scale(scale, scale)
        fun box(x: Float, y: Float, w: Float, h: Float, radius: Float, color: Int) {
            brush.color = color
            canvas.drawRoundRect(x, y, x + w, y + h, radius, radius, brush)
        }
        fun circle(x: Float, y: Float, r: Float, color: Int) {
            brush.color = color
            canvas.drawCircle(x, y, r, brush)
        }
        fun text(value: String, x: Float, y: Float, size: Float, color: Int, heavy: Boolean = false) {
            brush.typeface = if (heavy) bold else Typeface.MONOSPACE
            brush.color = color
            brush.textSize = size
            canvas.drawText(value, x, y, brush)
        }
        box(6f, 9f, 348f, 211f, 17f, 0x33000000)
        box(4f, 4f, 352f, 211f, 16f, ink)
        brush.shader = face
        box(5f, 3f, 350f, 209f, 15f, Color.WHITE)
        brush.shader = null
        box(10f, 8f, 340f, 198f, 12f, shell)
        box(25f, 20f, 310f, 136f, 10f, ink)
        box(27f, 22f, 306f, 132f, 9f, strip)
        box(38f, 31f, 24f, 22f, 4f, ink)
        text("A", 44f, 47f, 15f, Color.WHITE, true)
        text("PAATTU", 72f, 48f, 19f, ink, true)
        text(if (silver) "METAL" else "CHROME", 209f, 46f, 11f, ink)
        text("90", 282f, 49f, 23f, ink, true)
        box(37f, 59f, 286f, 2f, 1f, ink)
        box(37f, 64f, 286f, 1f, 0.5f, ink)
        box(55f, 72f, 250f, 65f, 32f, ink)
        box(142f, 88f, 76f, 33f, 5f, 0xff777984.toInt())
        box(145f, 91f, 70f, 27f, 3f, 0xffd1ced0.toInt())
        canvas.save()
        canvas.clipRect(145f, 91f, 215f, 118f)
        circle(99f, 104f, 45f + 33f * (1f - fraction), 0xff342626.toInt())
        circle(261f, 104f, 45f + 33f * fraction, 0xff342626.toInt())
        canvas.restore()
        for (i in 0..10) box(145f + 7f * i, 124f, 1f, if (i % 5 == 0) 6f else 3f, 0f, steel)
        for (side in 0..1) {
            val x = if (side == 0) 99f else 261f
            circle(x, 104f, 29f, if (silver) accent else 0xff4f5056.toInt())
            circle(x, 104f, 25f, 0xff0b0b0e.toInt())
            circle(x, 104f, 20.5f, steel)
            circle(x, 104f, 16f, ink)
            canvas.save()
            canvas.rotate(angle, x, 104f)
            repeat(6) {
                box(x - 3f, 85f, 6f, 8f, 1f, steel)
                canvas.rotate(60f, x, 104f)
            }
            canvas.restore()
        }
        text("HIGH FIDELITY   /   STEREO", 110f, 149f, 9f, ink)
        brush.color = if (silver) 0xffbbbabe.toInt() else 0xff26272c.toInt()
        canvas.drawPath(tray, brush)
        circle(94f, 190f, 8f, ink)
        circle(266f, 190f, 8f, ink)
        box(117f, 178f, 19f, 19f, 4f, ink)
        box(224f, 178f, 19f, 19f, 4f, ink)
        circle(158f, 187f, 3.2f, if (running) accent else 0xff808087.toInt())
        text(if (running) "PLAY" else "HOLD", 170f, 191f, 10f, lettering)
        for (i in 0..3) {
            val x = if (i % 2 == 0) 19f else 341f
            val y = if (i < 2) 17f else 196f
            circle(x, y, 5f, ink)
            circle(x, y, 3.7f, 0xff77777d.toInt())
            box(x - 3f, y - 0.8f, 6f, 1.6f, 0.4f, ink)
            box(x - 0.8f, y - 3f, 1.6f, 6f, 0.4f, ink)
        }
        canvas.restore()
    }
}

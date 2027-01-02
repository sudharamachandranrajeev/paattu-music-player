package dev.paattu.paattu

import android.animation.ValueAnimator
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.content.ComponentName
import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Bitmap
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.MediaMetadata
import android.media.browse.MediaBrowser
import android.media.session.MediaController
import android.media.session.PlaybackState
import android.os.Build
import android.os.BatteryManager
import android.os.PowerManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.TextUtils
import android.text.TextPaint
import android.text.format.DateFormat
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.LinearLayout.LayoutParams
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextClock
import android.widget.TextView
import java.util.Locale
import kotlin.math.roundToInt

// A dedicated screen. Only playback controls are
// reachable above the keyguard. Leaving it never dismisses the keyguard.
class LockPlayerActivity : Activity() {
    companion object {
        private var current = java.lang.ref.WeakReference<LockPlayerActivity>(null)
        val open get() = current.get()?.let { !it.isFinishing && !it.isDestroyed } == true
        val visible get() = open && current.get()?.let { it.resumed && it.hasWindowFocus() } == true
        val started get() = open && current.get()?.active == true
    }
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var browser: MediaBrowser
    private var session: MediaController? = null
    private var playback: PlaybackState? = null
    private var total = 0L
    private var scrubbing = false
    private var active = false
    private var motion = true
    private var resumed = false
    private var mediaId: String? = null
    private lateinit var cover: ImageView
    private lateinit var video: CassetteVideo
    private val interactive get() = (getSystemService(POWER_SERVICE) as PowerManager).isInteractive
    private lateinit var tape: Cassette
    private lateinit var titleLine: TextView
    private lateinit var artistLine: TextView
    private lateinit var elapsed: TextView
    private lateinit var duration: TextView
    private lateinit var seek: SeekBar
    private lateinit var previous: ImageButton
    private lateinit var toggle: ImageButton
    private lateinit var next: ImageButton
    private lateinit var battery: TextView
    private val automatic by lazy { intent.getBooleanExtra("automatic", false) }
    private val unlocked get() = !(getSystemService(KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked
    private val displayEvents = object : BroadcastReceiver() {
        override fun onReceive(context: Context, event: Intent) {
            when (event.action) {
                Intent.ACTION_USER_PRESENT -> if (automatic && unlocked) finish()
                Intent.ACTION_SCREEN_ON -> if (automatic && unlocked) finish() else refresh()
                Intent.ACTION_SCREEN_OFF -> {
                    handler.removeCallbacks(tick)
                    video.hide()
                }
                Intent.ACTION_BATTERY_CHANGED -> {
                    val level = event.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val scale = event.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                    battery.text = if (scale > 0 && level in 0..scale)
                        "${(level * 100f / scale).roundToInt()}%" else ""
                }
            }
        }
    }

    private val controlsStyle by lazy { resolveButtons(face, intent.getStringExtra("buttons")) }
    private val face by lazy { playerTheme(intent.getStringExtra("theme")) ?: "graphite" }
    private val silver get() = face == "silver" || face == "schematic"
    private val ink get() = if (silver) 0xff211f2c.toInt() else 0xfffbf9f2.toInt()
    private val dim get() = if (silver) 0xff565165.toInt() else 0xffb8bac1.toInt()
    private val tint get() = when (face) {
        "schematic" -> 0xffc54105.toInt()
        "silver" -> 0xff6942a9.toInt()
        "vinyl" -> 0xffffa650.toInt()
        else -> 0xffffc639.toInt()
    }
    private val paper get() = if (silver) 0xffefedf5.toInt() else 0xff141519.toInt()
    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    @Suppress("DEPRECATION")
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        current.get()?.takeUnless { it.isFinishing || it.isDestroyed }?.finish()
        current = java.lang.ref.WeakReference(this)
        if (Build.VERSION.SDK_INT >= 27) setShowWhenLocked(true)
        else window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
        window.statusBarColor = paper
        window.navigationBarColor = paper
        if (silver) {
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or
                (if (Build.VERSION.SDK_INT >= 26) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0)
        }
        buildFace()
        val events = IntentFilter(Intent.ACTION_BATTERY_CHANGED).apply {
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(displayEvents, events, RECEIVER_NOT_EXPORTED)
        else registerReceiver(displayEvents, events)
        browser = MediaBrowser(
            this, ComponentName(this, "com.ryanheise.audioservice.AudioService"),
            object : MediaBrowser.ConnectionCallback() {
                override fun onConnected() {
                    if (!active || !browser.isConnected) return
                    val local = MediaController(this@LockPlayerActivity, browser.sessionToken)
                    if (local.packageName != packageName) return finish()
                    if (automatic && local.playbackState?.state != PlaybackState.STATE_PLAYING) return finish()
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
        if (automatic && (getSystemService(POWER_SERVICE) as PowerManager).isInteractive && unlocked) {
            finish()
            return
        }
        active = true
        motion = if (Build.VERSION.SDK_INT >= 26) ValueAnimator.areAnimatorsEnabled()
            else Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f
        stateChanged(null)
        browser.connect()
    }

    override fun onStop() {
        // A manual cassette left via Home must not block a later lock event.
        // Keep it across display sleep and configuration changes.
        if (interactive && !isChangingConfigurations && !isFinishing) finish()
        if (!active) return super.onStop()
        active = false
        releaseSession()
        metadata(null)
        browser.disconnect()
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        refresh()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && automatic && interactive && !unlocked && !isFinishing) cassetteWake.end("shown")
    }

    override fun onPause() {
        resumed = false
        handler.removeCallbacks(tick)
        video.hide()
        super.onPause()
    }

    override fun onDestroy() {
        if (current.get() === this) current.clear()
        unregisterReceiver(displayEvents)
        video.dispose()
        super.onDestroy()
    }

    private fun releaseSession() {
        handler.removeCallbacks(tick)
        video.hide()
        session?.unregisterCallback(callback)
        session = null
        playback = null
        scrubbing = false
    }

    private fun disconnected() {
        releaseSession()
        if (automatic) return finish()
        metadata(null)
        titleLine.text = "Player unavailable"
        artistLine.text = "Close and reopen this player to reconnect"
        stateChanged(null)
    }

    private fun metadata(item: MediaMetadata?) {
        mediaId = item?.getString("paattu.trackKey")
        titleLine.text = item?.description?.title ?: "No song playing"
        artistLine.text = item?.getText(MediaMetadata.METADATA_KEY_ARTIST) ?: item?.description?.subtitle ?: ""
        // audio_service publishes cached art in ALBUM_ART and DISPLAY_ICON.
        // On a track change show the neutral paper until its own art arrives.
        val image = item?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: item?.getBitmap(MediaMetadata.METADATA_KEY_ART) ?: item?.description?.iconBitmap
        val sleeve = image?.takeUnless { it.isRecycled }?.let { bitmap ->
            runCatching {
                // Hardware bitmaps cannot be read by the software shell canvas.
                val source = if (Build.VERSION.SDK_INT >= 26 && bitmap.config == Bitmap.Config.HARDWARE)
                    bitmap.copy(Bitmap.Config.ARGB_8888, false) else bitmap
                source?.let { Bitmap.createScaledBitmap(it, 168, 168, true) }
            }.getOrNull()
        }
        val side = TapePalette.SIDE
        val pixels = IntArray(side * side)
        val palette = sleeve?.let {
            Bitmap.createScaledBitmap(it, side, side, true).getPixels(pixels, 0, side, 0, 0, side, side)
            TapePalette.sample(pixels)
        }
        cover.setImageBitmap(palette?.let {
            TapePalette.soften(pixels)
            Bitmap.createBitmap(pixels, side, side, Bitmap.Config.ARGB_8888)
        })
        tape.song(titleLine.text.toString(), artistLine.text.toString(), sleeve, palette)
        total = (item?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L).coerceAtLeast(0L)
        duration.text = if (total > 0) stamp(total) else "–:––"
        scrubbing = false
        stateChanged(playback)
    }

    private fun stateChanged(state: PlaybackState?) {
        if (automatic && state != null && (state.state == PlaybackState.STATE_STOPPED ||
            state.state == PlaybackState.STATE_ERROR || state.state == PlaybackState.STATE_NONE)) {
            finish()
            return
        }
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
        val key = toggle as? TransportKey
        if (key != null) key.pausing = playing
        else toggle.setImageResource(if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
        for (button in listOf(previous, toggle, next)) button.alpha = if (button.isEnabled) 1f else 0.4f
        refresh()
    }

    private fun refresh() {
        handler.removeCallbacks(tick)
        tick.run()
    }

    private val tick = object : Runnable {
        override fun run() {
            if (!active || !resumed || !interactive || isFinishing) return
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
            val period = if (face == "vinyl") 1800L else 4000L
            tape.update(fraction, if (motion) (position % period) * 360f / period else 0f, running, total > 0)
            video.update(mediaId, position, running, motion)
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
                orientation = GradientDrawable.Orientation.TL_BR
                colors = when {
                    primary && face == "schematic" -> intArrayOf(0xffdc5016.toInt(), tint, 0xff9f3100.toInt())
                    primary && face == "vinyl" -> intArrayOf(0xffffd995.toInt(), tint, 0xffef7c2e.toInt())
                    primary && silver -> intArrayOf(0xff9573ce.toInt(), tint, 0xff47217d.toInt())
                    primary -> intArrayOf(0xffffe891.toInt(), tint, 0xffec9820.toInt())
                    silver -> intArrayOf(0xffffffff.toInt(), 0xffe5e4ed.toInt(), 0xffcbc9d6.toInt())
                    else -> intArrayOf(0xff4d5058.toInt(), 0xff292b31.toInt(), 0xff202125.toInt())
                }
                setStroke(dp(1), if (silver) 0x55ffffff else 0x25ffffff)
            }
            background = RippleDrawable(ColorStateList.valueOf(0x33909090), fill, null)
            elevation = dp(if (primary) 7 else 3).toFloat()
            isFocusable = true
            setOnClickListener { action() }
        }

    private fun buildFace() {
        val wide = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val root = FrameLayout(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                if (silver) intArrayOf(0xfffcfbff.toInt(), paper, 0xffdadce4.toInt())
                else intArrayOf(0xff111216.toInt(), 0xff26272d.toInt(), paper))
        }
        cover = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        video = CassetteVideo(this)
        root.addView(cover, MATCH_PARENT, MATCH_PARENT)
        root.addView(video.view, MATCH_PARENT, MATCH_PARENT)
        root.addView(View(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                if (silver) intArrayOf(0xeef9f9ff.toInt(), 0xaff7f6ff.toInt(), 0xf0efedf5.toInt())
                else intArrayOf(0xd3090b16.toInt(), 0x88080910.toInt(), 0xe80b0c13.toInt()))
        }, MATCH_PARENT, MATCH_PARENT)
        val scroll = ScrollView(this).apply {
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
        battery = label(13f, ink).apply { typeface = Typeface.MONOSPACE }
        bar.addView(battery, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT, Gravity.START or Gravity.CENTER_VERTICAL))
        bar.addView(label(12f, dim).apply {
            text = when (face) {
                "schematic" -> "SCHEMATIC"
                "pocket" -> "POCKET TAPE"
                "vinyl" -> "VINYL"
                else -> "P A A T T U"
            }
            ellipsize = TextUtils.TruncateAt.END
            isSingleLine = true
            letterSpacing = 0.15f
            typeface = Typeface.DEFAULT_BOLD
        }, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT, Gravity.CENTER).apply {
            setMargins(dp(62), 0, dp(62), 0)
        })
        bar.addView(button(android.R.drawable.ic_menu_close_clear_cancel, "Close player") {
            cassetteWake.cancel()
            finish()
        },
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
            typeface = if (face == "schematic") Typeface.create("monospace", Typeface.BOLD)
                else Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = -0.055f
            includeFontPadding = false
        })
        tape = Cassette(this, face)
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
        elapsed = label(13f, ink).apply { typeface = Typeface.DEFAULT_BOLD }
        duration = label(13f, ink).apply { typeface = Typeface.DEFAULT_BOLD }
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
        fun transport(icon: Int, label: String, index: Int, action: () -> Unit): ImageButton =
            if (controlsStyle == "original") button(icon, label, index == 0, action)
            else TransportKey(this, controlsStyle, index).apply {
                contentDescription = label
                setOnClickListener { action() }
            }
        previous = transport(android.R.drawable.ic_media_previous, "Previous song", -1) { session?.transportControls?.skipToPrevious() }
        toggle = transport(android.R.drawable.ic_media_play, "Play", 0) {
            if (playback?.state == PlaybackState.STATE_PLAYING) session?.transportControls?.pause()
            else session?.transportControls?.play()
        }
        next = transport(android.R.drawable.ic_media_next, "Next song", 1) { session?.transportControls?.skipToNext() }
        if (controlsStyle == "original") {
            controls.addView(previous, LayoutParams(dp(54), dp(54)))
            controls.addView(toggle, LayoutParams(dp(72), dp(72)).apply {
                setMargins(dp(18), 0, dp(18), 0)
            })
            controls.addView(next, LayoutParams(dp(54), dp(54)))
        } else {
            val keys = LinearLayout(this).apply {
                background = GradientDrawable().apply {
                    cornerRadius = dp(if (controlsStyle == "tape") 12 else 36).toFloat()
                    setColor(when (controlsStyle) {
                        "porcelain" -> 0xffe3e8f0.toInt()
                        "draft" -> 0xfff7f6ef.toInt()
                        "tape" -> 0xff101115.toInt()
                        else -> 0xcc17181e.toInt()
                    })
                    setStroke(dp(1), 0x35ffffff)
                }
                for (key in listOf(previous, toggle, next)) {
                    addView(key, LayoutParams(0, dp(72), 1f))
                }
            }
            controls.addView(keys, LayoutParams(dp(234), WRAP_CONTENT).apply { weight = 0f })
            controls.addOnLayoutChangeListener { _, l, _, r, _, _, _, _, _ ->
                val target = minOf(dp(234), r - l)
                if (target > 0 && keys.layoutParams.width != target) {
                    keys.layoutParams = LayoutParams(target, WRAP_CONTENT)
                }
            }
        }
        right.addView(controls, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(6) })
        root.addView(scroll, MATCH_PARENT, MATCH_PARENT)
        setContentView(root)
    }
}

private class AndroidTape(private val canvas: Canvas, private val image: Bitmap? = null) : TapeSurface {
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val bold = Typeface.create("sans-serif-black", Typeface.NORMAL)

    override fun sleeve(x: Float, y: Float, side: Float) {
        image ?: return
        canvas.drawBitmap(image, null as Rect?, RectF(x, y, x + side, y + side), Paint(Paint.FILTER_BITMAP_FLAG))
    }

    override fun script(text: String, x: Float, baseline: Float, size: Float, width: Float, color: Long) {
        val pen = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create("cursive", if (size > 12) Typeface.BOLD else Typeface.NORMAL)
            textSize = size
            this.color = color.toInt()
        }
        val line = TextUtils.ellipsize(text.replace('\n', ' '), pen, width, TextUtils.TruncateAt.END)
        canvas.drawText(line, 0, line.length, x, baseline, pen)
    }

    private fun fill(y: Float, h: Float, top: Long, bottom: Long) {
        brush.color = top.toInt()
        brush.shader = if (top == bottom) null else
            LinearGradient(0f, y, 0f, y + h, top.toInt(), bottom.toInt(), Shader.TileMode.CLAMP)
    }

    override fun panel(x: Float, y: Float, w: Float, h: Float, r: Float, top: Long, bottom: Long) {
        fill(y, h, top, bottom)
        canvas.drawRoundRect(x, y, x + w, y + h, r, r, brush)
    }

    override fun disc(x: Float, y: Float, r: Float, top: Long, bottom: Long) {
        fill(y - r, r * 2f, top, bottom)
        canvas.drawCircle(x, y, r, brush)
    }

    override fun label(s: String, x: Float, y: Float, size: Float, color: Long, heavy: Boolean) {
        brush.shader = null
        brush.color = color.toInt()
        brush.typeface = if (heavy) bold else Typeface.MONOSPACE
        brush.textSize = size
        canvas.drawText(s, x, y, brush)
    }

    override fun save() { canvas.save() }
    override fun restore() { canvas.restore() }
    override fun clip(x: Float, y: Float, w: Float, h: Float) { canvas.clipRect(x, y, x + w, y + h) }
    override fun turn(degrees: Float, x: Float, y: Float) { canvas.rotate(degrees, x, y) }
}

private class Cassette(context: Context, face: String) : View(context) {
    private val art = DeckArt(face)
    private var title = ""
    private var artist = ""
    private var sleeve: Bitmap? = null
    private var palette: TapePalette? = null
    private var base: android.graphics.Bitmap? = null
    private var fraction = 0f
    private var angle = 0f
    private var running = false

    private var timed = false

    fun update(position: Float, turn: Float, playing: Boolean, knownDuration: Boolean) {
        timed = knownDuration
        fraction = position
        angle = turn
        running = playing
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = (minOf(w.toFloat(), resources.displayMetrics.density * 455f) * art.height / 360f).roundToInt()
        setMeasuredDimension(w, resolveSize(h, heightMeasureSpec))
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        renderShell(w, h)
    }

    fun song(name: String, credit: String, image: Bitmap?, colors: TapePalette?) {
        title = name
        artist = credit
        sleeve = image
        palette = colors
        renderShell(width, height)
        invalidate()
    }

    private fun renderShell(w: Int, h: Int) {
        val scale = minOf(w / 360f, h / art.height)
        if (scale <= 0f) return
        base = android.graphics.Bitmap.createBitmap((360f * scale).roundToInt().coerceAtLeast(1),
            h, android.graphics.Bitmap.Config.ARGB_8888).also {
            val backdrop = Canvas(it)
            backdrop.scale(scale, scale)
            art.shell(AndroidTape(backdrop, sleeve), title, artist, palette)
        }
    }

    override fun onDraw(canvas: Canvas) {
        val backdrop = base ?: return
        val scale = minOf(width / 360f, height / art.height)
        canvas.save()
        canvas.translate((width - 360 * scale) / 2, 0f)
        canvas.drawBitmap(backdrop, 0f, 0f, null)
        canvas.scale(scale, scale)
        art.transport(AndroidTape(canvas), fraction, angle, running, timed)
        canvas.restore()
    }
}

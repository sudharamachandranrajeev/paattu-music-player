package dev.paattu.paattu

import android.content.Context
import android.graphics.Matrix
import android.graphics.RenderEffect
import android.graphics.Shader
import android.graphics.SurfaceTexture
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout

/** The lock screen requests a picture only while visible.
 * Unsupported phones, reduced motion and any failure leave the cover visible.
 * All callbacks and method channel offers run on the main thread. */
internal class CassetteVideo(private val context: Context) {
    companion object {
        var request: ((String?) -> Unit)? = null
        private var offered: CassetteVideoSource? = null
        fun offer(arguments: Any?) {
            offered = CassetteVideoSource.from(arguments)
        }
    }

    private val layer = FrameLayout(context).apply {
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
    val view: View get() = layer
    private val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val handler = Handler(Looper.getMainLooper())
    private var current: CassetteVideoSource? = null
    private var requested: String? = null
    private fun demand(key: String?) {
        if (requested == key) return
        requested = key
        offered = null
        stop()
        try { request?.invoke(key) } catch (_: RuntimeException) { /* Engine detached. */ }
    }

    fun hide() {
        demand(null)
        stop()
    }
    private var failed: CassetteVideoSource? = null
    private var player: MediaPlayer? = null
    private var disposed = false
    private var prepared = false
    private var audioMs = 0L
    private var nextCheck = 0L
    private val timeout = Runnable { fail() }

    fun update(trackId: String?, positionMs: Long, playing: Boolean, motion: Boolean) {
        if (disposed || Build.VERSION.SDK_INT < 31) return
        demand(trackId?.takeIf { playing && motion && power.isInteractive &&
            layer.isShown && layer.isHardwareAccelerated })
        val source = offered
        if (source == null || !source.accepts(trackId, playing, motion, power.isInteractive) ||
            !layer.isShown || !layer.isHardwareAccelerated) {
            if (current != null) stop()
            if (source !== failed) failed = null
            return
        }
        if (source === failed || !source.withinClip(positionMs)) return
        audioMs = positionMs.coerceAtLeast(0L)
        if (current !== source) {
            stop()
            current = source
            try {
                val radius = (source.blur * context.resources.displayMetrics.density).coerceAtMost(90f)
                layer.setRenderEffect(RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP))
                // A fresh texture prevents the preceding song flashing during prepare.
                val texture = TextureView(context)
                texture.isOpaque = false
                texture.surfaceTextureListener = listener(texture, source)
                handler.postDelayed(timeout, 12_000)
                layer.addView(texture, FrameLayout.LayoutParams(-1, -1))
            } catch (_: RuntimeException) { fail() }
            return
        }
        val active = player ?: return
        val now = SystemClock.elapsedRealtime()
        if (!prepared || now < nextCheck) return
        nextCheck = now + 1000
        try {
            val seek = CassetteVideoSource.correction(audioMs, active.currentPosition.toLong(),
                active.duration.toLong()) ?: return
            if (seek < 0) return complete(active)
            active.seekTo(seek, MediaPlayer.SEEK_CLOSEST)
            nextCheck = now + 2500
        } catch (_: RuntimeException) { fail() }
    }

    @android.annotation.TargetApi(31)
    private fun listener(texture: TextureView, source: CassetteVideoSource) =
        object : TextureView.SurfaceTextureListener {
            override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
                if (current !== source || offered !== source || player != null) return
                try {
                    val p = MediaPlayer()
                    player = p
                    val surface = Surface(st)
                    try { p.setSurface(surface) } finally { surface.release() }
                    p.setVolume(0f, 0f)
                    p.setOnErrorListener { who, _, _ ->
                        if (who === player) fail()
                        true
                    }
                    p.setOnCompletionListener { if (it === player) complete(it) }
                    p.setOnVideoSizeChangedListener { who, w, h -> if (who === player) fit(texture, w, h) }
                    p.setOnPreparedListener { who ->
                        if (who !== player) return@setOnPreparedListener
                        if (offered !== source || !power.isInteractive || !layer.isShown) {
                            stop()
                            return@setOnPreparedListener
                        }
                        try {
                            val tracks = who.trackInfo
                            if (tracks.none { it.trackType == MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_VIDEO } ||
                                tracks.any { it.trackType == MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO }) {
                                fail()
                                return@setOnPreparedListener
                            }
                            if (who.duration > 0 && audioMs >= who.duration) {
                                complete(who)
                                return@setOnPreparedListener
                            }
                            fit(texture, who.videoWidth, who.videoHeight)
                            who.setVolume(0f, 0f)
                            if (audioMs > 0) who.seekTo(audioMs, MediaPlayer.SEEK_CLOSEST)
                            who.start()
                            nextCheck = SystemClock.elapsedRealtime() + 2000
                            prepared = true
                        } catch (_: RuntimeException) { fail() }
                    }
                    p.setDataSource(context, android.net.Uri.parse(source.url),
                        source.headers + ("android-allow-cross-domain-redirect" to "0"))
                    p.prepareAsync()
                } catch (_: Exception) {
                    // TextureView can notify us from its draw pass. Wait until
                    // it returns before removing the failed surface.
                    handler.post { if (texture.parent === layer && current === source) fail() }
                }
            }

            private var firstFrame = true
            override fun onSurfaceTextureUpdated(st: SurfaceTexture) {
                if (firstFrame && prepared && current === source) {
                    handler.removeCallbacks(timeout)
                    firstFrame = false
                }
            }

            override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) {
                if (current !== source || !prepared) return
                val active = player ?: return
                try { fit(texture, active.videoWidth, active.videoHeight) }
                catch (_: RuntimeException) { fail() }
            }

            override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                if (current === source) {
                    // Detach can run inside layout. Remove the child afterwards.
                    val active = player
                    handler.post { if (current === source && active === player) stop() }
                }
                return true
            }
        }

    private fun fit(texture: TextureView, width: Int, height: Int) {
        if (width <= 0 || height <= 0 || texture.width <= 0 || texture.height <= 0) return
        val ratio = (width.toFloat() / height) / (texture.width.toFloat() / texture.height)
        texture.setTransform(Matrix().apply {
            setScale(maxOf(1f, ratio), maxOf(1f, 1f / ratio), texture.width / 2f, texture.height / 2f)
        })
    }

    private fun complete(active: MediaPlayer) {
        val duration = try { active.duration.toLong() } catch (_: RuntimeException) { 0L }
        current?.complete(duration, audioMs)
        stop()
    }

    private fun fail() {
        failed = current
        stop()
    }

    fun stop() {
        handler.removeCallbacks(timeout)
        prepared = false
        current = null
        val old = player
        player = null
        try { old?.release() } catch (_: RuntimeException) { /* Keep the music session independent. */ }
        layer.removeAllViews()
    }

    fun dispose() {
        disposed = true
        hide()
        failed = null
    }
}

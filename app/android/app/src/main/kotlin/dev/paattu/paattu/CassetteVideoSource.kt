package dev.paattu.paattu

import java.net.URI
import kotlin.math.abs

// An in-memory handoff from the active song video, never an intent extra,
// preference or log field. Only the existing silent picture CDN is allowed.
internal class CassetteVideoSource private constructor(
    private val id: String,
    val url: String,
    val headers: Map<String, String>,
    val blur: Float
) {
    // Completing a shorter picture is normal. Hide it until the listener
    // seeks back or repeats the song, without retrying on every timer tick.
    private var endedAt: Long? = null

    fun complete(duration: Long, position: Long) {
        endedAt = if (duration > 0) minOf(duration, position) else position
    }

    fun withinClip(position: Long): Boolean {
        val end = endedAt ?: return true
        if (position >= end || end - position < minOf(850L, end)) return false
        endedAt = null
        return true
    }

    fun accepts(track: String?, playing: Boolean, motion: Boolean, interactive: Boolean) =
        id == track && playing && motion && interactive

    companion object {
        fun from(arguments: Any?): CassetteVideoSource? {
            val values = arguments as? Map<*, *> ?: return null
            val id = values["id"] as? String ?: return null
            val raw = values["url"] as? String ?: return null
            val blur = (values["blur"] as? Number)?.toFloat() ?: return null
            if (id.isBlank() || !blur.isFinite() || blur <= 0 || raw.length > 32768) return null
            val uri = try { URI(raw) } catch (_: Exception) { return null }
            val host = uri.host ?: return null
            if (!uri.scheme.equals("https", true) || uri.rawUserInfo != null ||
                (uri.port != -1 && uri.port != 443) || !host.endsWith(".googlevideo.com", true)) return null
            val headers = mutableMapOf<String, String>()
            for ((key, value) in (values["headers"] as? Map<*, *>).orEmpty()) {
                if (key !is String || value !is String || value.any { it.code !in 32..126 }) return null
                when {
                    key.equals("User-Agent", true) -> headers["User-Agent"] = value
                    key.equals("Range", true) && value == "bytes=0-" -> headers["Range"] = value
                    else -> return null
                }
            }
            return CassetteVideoSource(id, raw, headers, blur.coerceIn(2f, 48f))
        }

        // A blurred backdrop only needs coarse sync. Avoid repeated seeks when
        // decoding a keyframe after a jump, and hide clips shorter than a song.
        fun correction(audioMs: Long, pictureMs: Long, durationMs: Long): Long? = when {
            durationMs > 0 && audioMs >= durationMs -> -1L
            abs(audioMs - pictureMs) > 850L -> audioMs.coerceAtLeast(0L)
            else -> null
        }
    }
}

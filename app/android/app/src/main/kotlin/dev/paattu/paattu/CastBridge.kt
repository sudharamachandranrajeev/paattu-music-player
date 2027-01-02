package dev.paattu.paattu

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.annotation.Keep
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.*
import com.google.android.gms.cast.framework.*
import com.google.android.gms.cast.framework.media.CastMediaOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.DatagramSocket
import java.net.Inet4Address
import java.util.concurrent.Executors

@Keep // Loaded by name from application metadata.
class PaattuCastOptions : OptionsProvider {
    override fun getCastOptions(context: Context): CastOptions = CastOptions.Builder()
        .setReceiverApplicationId(CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID)
        // Paattu's existing media service owns the lock screen controls.
        .setCastMediaOptions(CastMediaOptions.Builder().setNotificationOptions(null)
            .setMediaSessionEnabled(false).build())
        .setResumeSavedSession(false)
        .build()

    override fun getAdditionalSessionProviders(context: Context): List<SessionProvider>? = null
}

// No Activity reference. The playback engine continues to use the channel when locked.
object CastBridge {
    private val handler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private var sdk: CastContext? = null
    private var session: CastSession? = null
    private var selected: String? = null
    private var expected: String? = null
    private var generation = 0
    private var owner: Int? = null
    private var playingId: Int? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "dev.paattu.paattu/chromecast").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "discover" -> CastContext.getSharedInstance(context, executor)
                        .addOnSuccessListener { cast ->
                            try {
                                sdk = cast
                                discover(context, cast, result)
                            } catch (_: Exception) { unavailable(result) }
                        }.addOnFailureListener { unavailable(result) }
                    "connect" -> {
                        if (owner != null) return@setMethodCallHandler unavailable(result)
                        owner = call.argument<Int>("token")
                        connect(context, call.argument<String>("id")!!, result)
                    }
                    "disconnect" -> {
                        if (owner != call.argument<Int>("token")) return@setMethodCallHandler result.success(null)
                        owner = null
                        generation++
                        val current = sdk?.sessionManager?.currentCastSession
                        if (current != null && (current === session ||
                                (session == null && current.castDevice?.deviceId == selected))) {
                            sdk?.sessionManager?.endCurrentSession(false)
                        } else if (session == null && selected != null) {
                            val router = MediaRouter.getInstance(context)
                            if (CastDevice.getFromBundle(router.selectedRoute.extras)?.deviceId == selected)
                                router.unselect(MediaRouter.UNSELECT_REASON_DISCONNECTED)
                        }
                        session = null
                        selected = null
                        expected = null
                        result.success(null)
                    }
                    else -> control(call, result)
                }
            } catch (_: Exception) { unavailable(result) }
        }
    }

    private fun unavailable(result: MethodChannel.Result) =
        result.error("cast", "Chromecast unavailable", null)

    private fun discover(context: Context, cast: CastContext, result: MethodChannel.Result) {
        val router = MediaRouter.getInstance(context)
        val selector = cast.mergedSelector ?: return unavailable(result)
        val callback = object : MediaRouter.Callback() {}
        router.addCallback(selector, callback, MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN)
        handler.postDelayed({
            try {
                val devices = router.routes.filter { it.isEnabled && it.matchesSelector(selector) }
                    .mapNotNull { route ->
                        val device = CastDevice.getFromBundle(route.extras) ?: return@mapNotNull null
                        mapOf("id" to route.id, "name" to device.friendlyName)
                    }
                result.success(devices)
            } catch (_: Exception) { unavailable(result) }
            finally { router.removeCallback(callback) }
        }, 3500)
    }

    private fun connect(context: Context, id: String, result: MethodChannel.Result) {
        val cast = sdk ?: return unavailable(result)
        val router = MediaRouter.getInstance(context)
        val route = router.routes.firstOrNull { it.id == id && it.isEnabled } ?: return unavailable(result)
        val device = CastDevice.getFromBundle(route.extras) ?: return unavailable(result)
        val token = ++generation
        selected = device.deviceId
        route.select()
        fun check(remaining: Int) {
            try {
                if (generation != token || remaining <= 0) return unavailable(result)
                val current = cast.sessionManager.currentCastSession
                if (current?.isConnected != true || current.castDevice?.deviceId != selected ||
                    current.remoteMediaClient == null) {
                    handler.postDelayed({ check(remaining - 1) }, 250)
                    return
                }
                val peer = current.castDevice?.inetAddress as? Inet4Address ?: return unavailable(result)
                if (!peer.isSiteLocalAddress) return unavailable(result)
                session = current
                // UDP connect selects a local interface without sending a packet.
                executor.execute {
                    try {
                        val local = DatagramSocket().use { socket ->
                            socket.connect(peer, 8009)
                            socket.localAddress.hostAddress
                        }
                        handler.post {
                            if (generation == token) result.success(mapOf("local" to local, "peer" to peer.hostAddress))
                            else unavailable(result)
                        }
                    } catch (_: Exception) { handler.post { unavailable(result) } }
                }
            } catch (_: Exception) { unavailable(result) }
        }
        check(80)
    }

    private fun control(call: MethodCall, result: MethodChannel.Result) {
        val current = sdk?.sessionManager?.currentCastSession ?: return unavailable(result)
        if (current !== session || current.castDevice?.deviceId != selected || !current.isConnected)
            return unavailable(result)
        val client = current.remoteMediaClient ?: return unavailable(result)
        val status = client.mediaStatus
        // Accept a final idle update without mediaInfo only for the queue
        // item observed playing in our current Cast session.
        val finished = status?.playerState == MediaStatus.PLAYER_STATE_IDLE &&
            status.idleReason == MediaStatus.IDLE_REASON_FINISHED
        val url = status?.mediaInfo?.contentId ?: if (finished && status.currentItemId == playingId &&
            playingId != null) expected else null
        val owned = expected != null && url == expected
        if (owned && status?.playerState == MediaStatus.PLAYER_STATE_PLAYING)
            playingId = status.currentItemId.takeIf { it > 0 }
        if (call.method == "status") {
            val state = when (status?.playerState) {
                MediaStatus.PLAYER_STATE_PLAYING -> "PLAYING"
                MediaStatus.PLAYER_STATE_PAUSED -> "PAUSED_PLAYBACK"
                MediaStatus.PLAYER_STATE_BUFFERING, MediaStatus.PLAYER_STATE_LOADING -> "TRANSITIONING"
                MediaStatus.PLAYER_STATE_IDLE -> if (status.idleReason == MediaStatus.IDLE_REASON_FINISHED)
                    "FINISHED" else "STOPPED"
                else -> "STOPPED"
            }
            result.success(mapOf("url" to url, "state" to state,
                "position" to client.approximateStreamPosition, "duration" to client.streamDuration))
            return
        }
        if (call.method != "load" && !owned) return unavailable(result)
        val request = when (call.method) {
            "load" -> {
                val link = call.argument<String>("url")!!
                if (expected != null && !owned) return unavailable(result)
                expected = link
                playingId = null
                val metadata = MediaMetadata(MediaMetadata.MEDIA_TYPE_MUSIC_TRACK)
                metadata.putString(MediaMetadata.KEY_TITLE, call.argument<String>("title") ?: "Paattu")
                val media = MediaInfo.Builder(link).setContentType(call.argument<String>("mime")!!)
                    .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED).setMetadata(metadata).build()
                val item = MediaQueueItem.Builder(media).setAutoplay(true).build()
                client.queueLoad(arrayOf(item), 0, MediaStatus.REPEAT_MODE_REPEAT_OFF, null)
            }
            "Pause" -> client.pause()
            "Play" -> client.play()
            "Stop" -> client.stop()
            "seek" -> client.seek(MediaSeekOptions.Builder().setPosition(call.argument<Number>("ms")!!.toLong()).build())
            else -> return result.notImplemented()
        }
        request.setResultCallback({ response ->
            if (response.status.isSuccess) result.success(null) else unavailable(result)
        }, 18, java.util.concurrent.TimeUnit.SECONDS)
    }
}

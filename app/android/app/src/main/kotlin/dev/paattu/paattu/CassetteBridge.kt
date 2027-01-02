package dev.paattu.paattu

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/** Bound to audio_service's Flutter engine, independent of MainActivity.
 * Never persist media URLs, launch an overlay, or request keyguard dismissal. */
class CassetteBridge : FlutterPlugin {
    companion object {
        internal val gate = CassetteGate()
        private var owner: CassetteBridge? = null
    }

    private lateinit var app: Context
    private lateinit var channel: MethodChannel
    private var registered = false
    private val handler = Handler(Looper.getMainLooper())
    private fun resetWake() {
        handler.removeCallbacksAndMessages(null)
        cassetteWake.cancel()
        cassetteWake.reset()
    }

    private val wake = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (owner !== this@CassetteBridge || !registered) return
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> resetWake()
                Intent.ACTION_USER_PRESENT -> cassetteWake.cancel()
                Intent.ACTION_SCREEN_ON -> if (cassetteWake.begin()) {
                    // Some phones report SCREEN_ON before the keyguard is ready.
                    checkWake(false)
                    for (delay in longArrayOf(140, 400, 850)) {
                        handler.postDelayed({ checkWake(delay == 850L) }, delay)
                    }
                }
            }
        }

        private fun checkWake(last: Boolean) {
            if (owner !== this@CassetteBridge || !registered || cassetteWake.status != "checking") return
            try {
                val theme = cassetteWake.sample(gate,
                    (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive,
                    (app.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked,
                    Settings.canDrawOverlays(app), LockPlayerActivity.visible, LockPlayerActivity.open, last,
                    LockPlayerActivity.started
                ) ?: return
                // A separate, non-recents task returns to the previous app on unlock.
                app.startActivity(Intent(app, LockPlayerActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK or
                        Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
                    .putExtra("buttons", gate.buttons).putExtra("theme", theme).putExtra("automatic", true))
            } catch (_: RuntimeException) {
                cassetteWake.end("blocked")
                // Android may deny background launches. Keep normal media controls.
            }
        }
    }

    private fun arm(theme: String?) {
        gate.theme = theme
        if (gate.theme != null && !registered) {
            val filter = IntentFilter(Intent.ACTION_SCREEN_ON).apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_USER_PRESENT)
            }
            try {
                if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(wake, filter, Context.RECEIVER_NOT_EXPORTED)
                else app.registerReceiver(wake, filter)
                registered = true
            } catch (_: RuntimeException) { cassetteWake.end("unavailable") }
        } else if (gate.theme == null && registered) {
            resetWake()
            app.unregisterReceiver(wake)
            registered = false
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        owner?.release()
        owner = this
        app = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "dev.paattu.paattu/cassette")
        CassetteVideo.request = { key -> channel.invokeMethod("visibleCassette", key) }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "wakeStatus" -> return@setMethodCallHandler result.success(
                    if (gate.theme == null) "idle" else cassetteWake.status)
                "autoCassette" -> {
                    gate.buttons = selectedButtons(call.arguments)
                    arm(playerTheme(call.arguments))
                }
                "cassetteVideo" -> CassetteVideo.offer(call.arguments)
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    private fun release() {
        if (owner !== this) return
        arm(null)
        gate.leave()
        channel.setMethodCallHandler(null)
        CassetteVideo.request = null
        CassetteVideo.offer(null)
        owner = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = release()
}

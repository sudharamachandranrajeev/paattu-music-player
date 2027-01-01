package dev.paattu.paattu

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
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
    private val wake = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (owner !== this@CassetteBridge || intent.action != Intent.ACTION_SCREEN_ON) return
            try {
                val theme = gate.onWake(
                    (app.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive,
                    (app.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked,
                    Settings.canDrawOverlays(app), LockPlayerActivity.open
                ) ?: return
                // A separate, non-recents task returns to the previous app on unlock.
                app.startActivity(Intent(app, LockPlayerActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK or
                        Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
                    .putExtra("theme", theme).putExtra("automatic", true))
            } catch (_: RuntimeException) {
                // Android may deny background launches. Keep normal media controls.
            }
        }
    }

    private fun arm(theme: String?) {
        gate.theme = theme
        if (gate.theme != null && !registered) {
            val filter = IntentFilter(Intent.ACTION_SCREEN_ON)
            try {
                if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(wake, filter, Context.RECEIVER_NOT_EXPORTED)
                else app.registerReceiver(wake, filter)
                registered = true
            } catch (_: RuntimeException) { /* Foreground path remains available. */ }
        } else if (gate.theme == null && registered) {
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
                "autoCassette" -> arm(call.arguments as? String)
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

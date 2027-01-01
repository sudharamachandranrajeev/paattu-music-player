package dev.paattu.paattu

/** One chance to open per focused foreground session. No pending launch or
 * persisted state survives a pause, leaving the app or activity recreation. */
internal class CassetteGate {
    var theme: String? = null
        set(value) {
            field = value?.takeIf { it == "graphite" || it == "silver" }
        }
    private var resumed = false
    private var focused = false

    fun resume(hasFocus: Boolean) {
        resumed = true
        focused = hasFocus
    }

    fun focus(hasFocus: Boolean, interactive: Boolean) {
        // The screen can switch off just before Android reports loss of focus.
        if (resumed && (hasFocus || interactive)) focused = hasFocus
    }

    fun leave() {
        resumed = false
        focused = false
    }

    fun take(interactive: Boolean, eligible: Boolean): String? {
        if (!resumed || !focused || interactive || !eligible) return null
        val selected = theme ?: return null
        leave()
        return selected
    }

    // Theme is armed by the live playing stream only. Never wake the display
    // or launch over an unlocked app, even when special access is granted.
    fun onWake(interactive: Boolean, locked: Boolean, granted: Boolean, open: Boolean): String? =
        if (interactive && locked && granted && !open) theme else null
}

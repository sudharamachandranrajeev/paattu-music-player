package dev.paattu.paattu

internal fun selectedButtons(value: Any?): String =
    (value as? Map<*, *>)?.get("buttons") as? String ?: "auto"

internal fun resolveButtons(theme: String, choice: String?): String = when (choice) {
    "original", "amber", "porcelain", "tape", "draft", "vinyl" -> choice
    else -> when (theme) {
        "silver" -> "porcelain"
        "pocket" -> "tape"
        "schematic" -> "draft"
        "vinyl" -> "vinyl"
        else -> "amber"
    }
}

internal fun playerTheme(value: Any?): String? = ((if (value is Map<*, *>) value["theme"] else value) as? String)?.takeIf {
    it == "graphite" || it == "silver" || it == "pocket" || it == "schematic" || it == "vinyl"
}

/** One chance to open per focused foreground session. No pending launch or
 * persisted state survives a pause, leaving the app or activity recreation. */
internal class CassetteGate {
    var buttons = "auto"
    var theme: String? = null
        set(value) {
            field = playerTheme(value)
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

/** Main-thread, one launch per wake. Never store a song, URL or timestamp. */
internal class WakeWindow {
    var status = "waiting"
        private set
    private var pending = false
    private var consumed = false

    fun reset() {
        pending = false
        consumed = false
    }

    fun begin(): Boolean {
        if (consumed) return false
        consumed = true
        pending = true
        status = "checking"
        return true
    }

    fun end(reason: String) {
        pending = false
        status = reason
    }

    fun cancel() {
        if (pending) end("cancelled")
    }

    fun sample(gate: CassetteGate, interactive: Boolean, locked: Boolean, granted: Boolean,
               visible: Boolean, restoring: Boolean, last: Boolean, active: Boolean = false): String? {
        if (!pending) return null
        when {
            gate.theme == null -> end("cancelled")
            !granted -> end("denied")
            !interactive || !locked -> if (last) end("unlocked")
            visible -> end("shown")
            restoring && !last -> return null
            active -> end("covered")
            else -> {
                end("requested")
                return gate.onWake(interactive, locked, granted, visible)
            }
        }
        return null
    }
}

internal val cassetteWake = WakeWindow()

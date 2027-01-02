package dev.paattu.paattu

// Standalone JVM assertions. No Android device, wall clock, or I/O required.
fun main() {
    check(playerTheme(mapOf("theme" to "off", "buttons" to "tape")) == null)
    check(playerTheme(mapOf("buttons" to "silver")) == null)
    for ((theme, style) in mapOf("graphite" to "amber", "silver" to "porcelain",
            "pocket" to "tape", "schematic" to "draft", "vinyl" to "vinyl")) {
        val args = mapOf("theme" to theme, "buttons" to "original")
        check(playerTheme(args) == theme)
        check(resolveButtons(theme, selectedButtons(args)) == "original")
        check(resolveButtons(theme, "auto") == style)
        check(resolveButtons(theme, "unknown") == style)
        check(resolveButtons(theme, "draft") == "draft")
    }
    val gate = CassetteGate()
    for (choice in listOf("graphite", "silver", "pocket", "schematic", "vinyl")) {
        val player = CassetteGate()
        player.theme = choice
        player.resume(true)
        check(player.take(false, true) == choice)
        check(player.onWake(true, true, true, false) == choice)
        check(player.onWake(true, false, true, false) == null)
        check(player.onWake(true, true, false, false) == null)
        check(playerTheme(choice) == choice)
    }
    check(playerTheme("system") == null && playerTheme(null) == null && playerTheme("other") == null)
    println("Five lock faces passed manual, foreground, background and access checks")
    gate.resume(true)
    check(gate.take(false, true) == null) // Off by default
    gate.theme = "invalid"
    check(gate.take(false, true) == null)
    gate.theme = "silver"
    check(gate.take(true, true) == null) // Pause due to incoming dialog
    check(gate.take(false, false) == null) // Multiwindow or closing
    gate.focus(false, true)
    check(gate.take(false, true) == null) // Lost focus before locking
    gate.focus(true, true)
    gate.focus(false, false)
    check(gate.take(false, true) == "silver") // Display off before focus loss
    check(gate.take(false, true) == null) // Duplicate screen event
    gate.resume(true)
    gate.leave()
    gate.focus(true, true)
    check(gate.take(false, true) == null) // User has left Paattu
    gate.resume(true)
    gate.theme = "off"
    check(gate.take(false, true) == null) // Paused playback
    gate.theme = "graphite"
    check(gate.take(false, true) == "graphite")
    println("10 cassette foreground gate assertions passed")
    check(gate.onWake(true, true, true, false) == "graphite")
    check(gate.onWake(true, false, true, false) == null)
    check(gate.onWake(true, true, false, false) == null)
    check(gate.onWake(false, true, true, false) == null)
    check(gate.onWake(true, true, true, true) == null)
    gate.theme = "off"
    check(gate.onWake(true, true, true, false) == null)
    println("6 cassette background gate assertions passed")
    val wake = WakeWindow()
    gate.theme = "silver"
    fun sample(awake: Boolean = true, locked: Boolean = true, granted: Boolean = true,
               visible: Boolean = false, restoring: Boolean = false, last: Boolean = false) =
        wake.sample(gate, awake, locked, granted, visible, restoring, last)
    fun start() {
        wake.reset()
        check(wake.begin())
    }
    start()
    check(sample(awake = false) == null && sample(locked = false) == null)
    check(sample() == "silver" && !wake.begin() && sample() == null)
    start()
    check(sample(locked = false, visible = true) == null && sample() == "silver")
    start()
    check(wake.sample(gate, true, true, true, false, true, true, active = true) == null)
    check(wake.status == "covered" && sample() == null)
    start()
    check(sample(restoring = true) == null && sample(restoring = true, last = true) == "silver")
    start()
    check(sample(restoring = true) == null && sample(visible = true) == null && sample(last = true) == null)
    start()
    check(sample(locked = false) == null && sample(granted = false) == null && sample() == null)
    start()
    wake.cancel()
    check(sample() == null && !wake.begin())
    start()
    wake.reset()
    check(sample() == null)
    start()
    check(sample(locked = false, last = true) == null && sample() == null)
    start()
    gate.theme = null
    check(sample() == null)
    gate.theme = "silver"
    check(sample() == null)
    println("Wake timing, duplicate, stale window, unlock, sleep, pause and revocation checks passed")
}

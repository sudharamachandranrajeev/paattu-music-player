package dev.paattu.paattu

// Standalone JVM assertions. No Android device, wall clock, or I/O required.
fun main() {
    val gate = CassetteGate()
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
}

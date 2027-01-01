package dev.paattu.paattu

// Standalone JVM checks. These URIs are inert strings and are never fetched.
fun main() {
    val values = mapOf<String, Any>(
        "id" to "song", "url" to "https://rr1.googlevideo.com/videoplayback?item=sample",
        "headers" to mapOf("User-Agent" to "Test", "Range" to "bytes=0-"), "blur" to 12.0
    )
    val source = checkNotNull(CassetteVideoSource.from(values))
    check(source.accepts("song", true, true, true))
    check(!source.accepts("previous", true, true, true))
    check(!source.accepts(null, true, true, true))
    check(!source.accepts("song", false, true, true))
    check(!source.accepts("song", true, false, true))
    check(!source.accepts("song", true, true, false))
    check(CassetteVideoSource.from(null) == null)
    check(CassetteVideoSource.from(values + ("blur" to 0)) == null)
    check(CassetteVideoSource.from(values + ("blur" to Double.NaN)) == null)
    check(CassetteVideoSource.from(values + ("id" to "")) == null)
    for (url in listOf("file:///sample.mp4", "http://rr1.googlevideo.com/clip",
        "https://rr1.googlevideo.com.example.org/clip", "https://example.org:@rr1.googlevideo.com/",
        "https://rr1.googlevideo.com:9990/", "invalid uri")) {
        check(CassetteVideoSource.from(values + ("url" to url)) == null)
    }
    for (header in listOf("Authorization" to "invalid", "User-Agent" to "text\r\nmore", "Range" to "bytes=3-")) {
        check(CassetteVideoSource.from(values + ("headers" to mapOf(header))) == null)
    }
    check(CassetteVideoSource.correction(1100, 1250, 5000) == null)
    check(CassetteVideoSource.correction(1100, 3000, 5000) == 1100L)
    check(CassetteVideoSource.correction(5000, 4900, 5000) == -1L)
    source.complete(5000, 6100)
    check(!source.withinClip(6200))
    check(source.withinClip(1000))
    source.complete(5000, 4850)
    check(!source.withinClip(4870))
    check(source.withinClip(0))
    val provider = checkNotNull(CassetteVideoSource.from(values + ("id" to "one:song")))
    check(!provider.accepts("two:song", true, true, true))
    check(provider.accepts("one:song", true, true, true))
    println("Cassette video handoff, eligibility, invalid input and drift checks passed")
}

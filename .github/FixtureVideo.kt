package dev.paattu.paattu

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File

// Copied into the isolated emulator build only. Moving colour bands, no audio.
internal fun makeFixture(file: File) {
    val codec = MediaCodec.createEncoderByType("video/avc")
    val mux = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    try {
        val format = MediaFormat.createVideoFormat("video/avc", 160, 96).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            setInteger(MediaFormat.KEY_BIT_RATE, 160000)
            setInteger(MediaFormat.KEY_FRAME_RATE, 5)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val info = MediaCodec.BufferInfo()
        var frame = 0
        var track = -1
        val deadline = android.os.SystemClock.elapsedRealtime() + 60000
        while (true) {
            check(android.os.SystemClock.elapsedRealtime() < deadline)
            val input = if (frame <= 600) codec.dequeueInputBuffer(1000) else -1
            if (input >= 0) {
                if (frame == 600) {
                    codec.queueInputBuffer(input, 0, 0, frame * 200000L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                } else {
                    val image = checkNotNull(codec.getInputImage(input))
                    for ((i, plane) in image.planes.withIndex()) {
                        val w = if (i == 0) 160 else 80
                        val h = if (i == 0) 96 else 48
                        val pixels = plane.buffer
                        for (y in 0 until h) for (x in 0 until w) {
                            val light = (x + frame * 3) % w < w / 2
                            val value = when (i) {
                                0 -> if (light) 190 else 75
                                1 -> if (light) 70 else 180
                                else -> if (light) 155 else 80
                            }
                            pixels.put(y * plane.rowStride + x * plane.pixelStride, value.toByte())
                        }
                    }
                    codec.queueInputBuffer(input, 0, 160 * 96 * 3 / 2, frame * 200000L, 0)
                }
                frame++
            }
            val output = codec.dequeueOutputBuffer(info, 1000)
            if (output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                track = mux.addTrack(codec.outputFormat)
                mux.start()
            } else if (output >= 0) {
                if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                    mux.writeSampleData(track, checkNotNull(codec.getOutputBuffer(output)), info)
                }
                codec.releaseOutputBuffer(output, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
            }
        }
        mux.stop()
    } finally {
        codec.release()
        mux.release()
    }
}

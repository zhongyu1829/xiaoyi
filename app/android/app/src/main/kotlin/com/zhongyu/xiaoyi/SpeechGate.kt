package com.zhongyu.xiaoyi

import com.konovalov.vad.webrtc.VadWebRTC
import com.konovalov.vad.webrtc.config.FrameSize
import com.konovalov.vad.webrtc.config.Mode
import com.konovalov.vad.webrtc.config.SampleRate
import java.io.Closeable

/** One detector per microphone turn, independent from the always-on local decoder. */
internal class SpeechGate : Closeable {
    private val vad = VadWebRTC(
        SampleRate.SAMPLE_RATE_16K, FrameSize.FRAME_SIZE_320, Mode.AGGRESSIVE, 0, 0
    )
    private val samples = ShortArray(320)
    private var fill = 0
    private var window = 0
    private var confirmed = false

    // Require six voiced 20 ms frames out of the latest eight. A transient can
    // keep WebRTC's internal hangover active, so silent frames don't vote.
    fun accepts(block: ShortArray, count: Int): Boolean {
        if (confirmed) return true
        var offset = 0
        while (offset < count) {
            val n = minOf(samples.size - fill, count - offset)
            block.copyInto(samples, fill, offset, offset + n)
            offset += n
            fill += n
            if (fill < samples.size) break
            fill = 0
            val energy = samples.sumOf { it.toLong() * it }
            val voiced = vad.isSpeech(samples) && energy >= 65L * 65 * samples.size
            window = ((window shl 1) and 255) or if (voiced) 1 else 0
            if (Integer.bitCount(window) >= 6) {
                confirmed = true
                break
            }
        }
        return confirmed
    }

    override fun close() = vad.close()
}

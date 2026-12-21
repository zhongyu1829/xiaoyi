package com.zhongyu.xiaoyi

import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class MandarinTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    @Test fun silenceDoesNotCreateATranscript() {
        MandarinModel(instrumentation.targetContext).use { model ->
            var n = 0
            assertEquals("", model.decode({ if (n++ < 15) ShortArray(1600) else null }, {}))
        }
    }

    @Test fun mandarinFixture() {
        // Optional, local synthesized fixture. No actual user audio in the project.
        val assets = instrumentation.context.assets
        val fixture = "mandarin-sample.wav"
        assumeTrue(fixture in assets.list("").orEmpty())
        val audio = assets.open(fixture).use { it.readBytes() }
        val pcm = ByteBuffer.wrap(audio).order(ByteOrder.LITTLE_ENDIAN)
        require(pcm.getInt(24) == 16000)
        pcm.position(12)
        while (pcm.getInt() != 0x61746164) {
            val length = pcm.getInt()
            pcm.position(pcm.position() + length + (length and 1))
        }
        pcm.limit(pcm.position() + 4 + pcm.getInt())
        val samples = pcm.asShortBuffer()
        MandarinModel(instrumentation.targetContext).use { model ->
            val text = model.decode({
                if (!samples.hasRemaining()) null
                else ShortArray(minOf(1600, samples.remaining())).also { samples.get(it) }
            }, {})
            assertTrue("Synthetic phrase decoded as $text", text.contains("手机") && text.contains("冰箱"))
        }
    }
}

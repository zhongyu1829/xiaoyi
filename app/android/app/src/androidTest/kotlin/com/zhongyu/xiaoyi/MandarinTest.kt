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

    @Test fun silenceAndIsolatedTapsDoNotOpenTheGate() {
        SpeechGate().use { gate ->
            repeat(75) { n ->
                val frame = ShortArray(640)
                if (n % 15 == 5) repeat(100) { frame[it] = if (it % 2 == 0) 17500 else -17500 }
                assertTrue("unexpected speech on frame $n", !gate.accepts(frame, frame.size))
            }
        }
    }

    @Test fun mandarinFixture() {
        val text = decodeFixture("mandarin-sample.wav")
        assertTrue("Synthetic phrase decoded as $text", text.contains("手机") && text.contains("冰箱"))
    }

    @Test fun askPhotoLocation() {
        val text = decodeFixture("photo-locate.wav")
        assertTrue("Synthetic phrase decoded as $text", text.contains("东西") && text.contains("在哪"))
    }

    @Test fun pickSecondMatch() {
        val text = decodeFixture("photo-choice.wav")
        assertEquals("第二个", text)
    }

    @Test fun nameAPhoto() {
        val text = decodeFixture("photo-name.wav")
        android.util.Log.i("XiaoyiFixture", "photo-name: $text")
        assertTrue("Synthetic phrase decoded as $text", Regex("[他它她]的名字叫鼠标[二2而儿尔]").matches(text))
    }

    @Test fun correctAPhotoName() {
        val text = decodeFixture("photo-fix.wav")
        android.util.Log.i("XiaoyiFixture", "photo-fix: $text")
        assertTrue("Synthetic phrase decoded as $text", Regex("不对是鼠标[三3]").matches(text))
    }

    private fun decodeFixture(fixture: String): String {
        // Optional, local synthesized fixture. No actual user audio in the project.
        val assets = instrumentation.context.assets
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
        SpeechGate().use { gate ->
            val speech = samples.duplicate()
            var detected = false
            while (speech.hasRemaining()) {
                val block = ShortArray(minOf(640, speech.remaining()))
                speech.get(block)
                if (gate.accepts(block, block.size)) {
                    detected = true
                    break
                }
            }
            assertTrue("no speech detected for $fixture", detected)
        }
        return MandarinModel(instrumentation.targetContext).use { model ->
            model.decode({
                if (!samples.hasRemaining()) null
                else ShortArray(minOf(1600, samples.remaining())).also { samples.get(it) }
            }, {})
        }
    }
}

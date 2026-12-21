package com.zhongyu.xiaoyi

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import org.json.JSONObject
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.zip.ZipInputStream
import kotlin.math.abs

private const val RATE = 16000
private const val MODEL_NAME = "vosk-model-small-cn-0.22"

/** Called only on the decoder thread. No audio is ever written to storage. */
internal class MandarinModel(private val context: Context) : AutoCloseable {
    private var model: Model? = null

    private fun install(): File {
        val target = File(context.noBackupFilesDir, MODEL_NAME)
        if (target.isDirectory) return target
        val stage = File(context.noBackupFilesDir, "$MODEL_NAME.pending")
        stage.mkdirs()
        ZipInputStream(context.assets.open("$MODEL_NAME.zip").buffered()).use { input ->
            while (true) {
                val entry = input.nextEntry ?: break
                if (entry.isDirectory) continue
                require(entry.name.startsWith("$MODEL_NAME/"))
                val out = File(stage, entry.name.removePrefix("$MODEL_NAME/")).canonicalFile
                require(out.path.startsWith(stage.canonicalPath + File.separator))
                out.parentFile?.mkdirs()
                out.outputStream().use { input.copyTo(it) }
            }
        }
        check(File(stage, "am/final.mdl").isFile && stage.renameTo(target))
        return target
    }

    private fun text(json: String, field: String = "text"): String =
        JSONObject(json).optString(field).replace(" ", "").replace("[unk]", "").trim()

    fun decode(next: () -> ShortArray?, partial: (String) -> Unit): String {
        val loaded = model ?: Model(install().absolutePath).also { model = it }
        Recognizer(loaded, RATE.toFloat()).use { recognizer ->
            var last = ""
            var samples = 0
            while (true) {
                val audio = next() ?: break
                samples += audio.size
                if (recognizer.acceptWaveForm(audio, audio.size)) {
                    val sentence = text(recognizer.result)
                    if (sentence.isNotEmpty()) return sentence
                } else {
                    val words = text(recognizer.partialResult, "partial")
                    if (words.isNotEmpty() && words != last) {
                        partial(words)
                        last = words
                    }
                }
                if (last.isEmpty() && samples >= 10 * RATE) return ""
            }
            return text(recognizer.finalResult)
        }
    }

    override fun close() {
        model?.close()
        model = null
    }
}

/** Capture and recognition have separate workers so cold model startup cannot
 * discard the beginning of the user's sentence. All callbacks are turn-scoped. */
internal class OfflineMic(context: Context) {
    private class Turn {
        val frames = LinkedBlockingQueue<ShortArray>(450)
        @Volatile var stop = false
        @Volatile var cancelled = false
        @Volatile var ready = false
    }

    private val main = Handler(Looper.getMainLooper())
    private val input = Executors.newSingleThreadExecutor()
    private val decoder = Executors.newSingleThreadExecutor()
    private val model = MandarinModel(context.applicationContext)
    private var active: Turn? = null

    @SuppressLint("MissingPermission")
    private fun open(): AudioRecord {
        val channel = AudioFormat.CHANNEL_IN_MONO
        val pcm = AudioFormat.ENCODING_PCM_16BIT
        val size = maxOf(16000, AudioRecord.getMinBufferSize(RATE, channel, pcm))
        for (source in listOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)) {
            val recorder = AudioRecord(source, RATE, channel, pcm, size)
            try {
                if (recorder.state == AudioRecord.STATE_INITIALIZED) {
                    recorder.startRecording()
                    if (recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) return recorder
                }
            } catch (_: IllegalStateException) { /* try the other input source */ }
            recorder.release()
        }
        error("Microphone unavailable")
    }

    fun start(
        event: (String, Any?) -> Unit,
        done: (String?, String?) -> Unit,
        stream: Int? = null
    ) {
        cancel()
        val turn = Turn()
        active = turn
        fun dispatch(block: () -> Unit) {
            main.post { if (active === turn) block() }
        }
        fun fail(message: String) = dispatch { done(null, message) }

        main.postDelayed({
            if (active === turn && !turn.ready) done(null, "麦克风启动超时，请检查录音权限或关闭占用麦克风的应用")
        }, 3500)
        main.postDelayed({
            if (active === turn) done(null, "本次听写超时，请再说一次")
        }, 45000)

        input.execute {
            if (turn.cancelled) return@execute
            var mic: AudioRecord? = null
            // If the optional speech detector cannot load, keep Vosk local.
            var gate = if (stream != null) runCatching { SpeechGate() }.getOrNull() else null
            fun gateUnavailable() = dispatch { event("vadOffline", stream) }
            try {
                if (stream != null && gate == null) gateUnavailable()
                mic = open()
                val deadline = SystemClock.elapsedRealtime() + 40000
                while (!turn.stop && SystemClock.elapsedRealtime() < deadline) {
                    val block = ShortArray(if (stream == null) 1600 else 640)
                    val count = mic.read(block, 0, block.size)
                    if (turn.cancelled) break
                    check(count > 0)
                    if (!turn.ready) {
                        turn.ready = true
                        dispatch { event("ready", null) }
                    }
                    val detector = gate
                    if (stream != null && detector != null) {
                        val speech = runCatching { detector.accepts(block, count) }.getOrElse {
                            runCatching { detector.close() }
                            gate = null
                            gateUnavailable()
                            false
                        }
                        // 40 ms of 16 kHz mono PCM, copied from the same input as Vosk.
                        val bytes = ByteBuffer.allocate(count * 2).order(ByteOrder.LITTLE_ENDIAN)
                        bytes.asShortBuffer().put(block, 0, count)
                        dispatch { event("pcm", mapOf("stream" to stream, "bytes" to bytes.array(), "speech" to speech)) }
                    }
                    var peak = 0
                    for (i in 0 until count) peak = maxOf(peak, abs(block[i].toInt()))
                    val level = (peak / 6500.0).coerceAtMost(1.0)
                    dispatch { event("level", level) }
                    check(turn.frames.offer(if (count == block.size) block else block.copyOf(count)))
                }
            } catch (_: Exception) {
                fail("无法录音，请检查麦克风权限、系统开关或其他录音应用")
            } finally {
                runCatching { mic?.stop() }
                mic?.release()
                runCatching { gate?.close() }
                turn.frames.offer(ShortArray(0))
            }
        }
        decoder.execute {
            if (turn.cancelled) return@execute
            try {
                val result = model.decode(next = {
                    if (turn.cancelled) null else {
                        val frame = turn.frames.poll(4, TimeUnit.SECONDS) ?: error("Audio timed out")
                        frame.takeIf { it.isNotEmpty() }
                    }
                }, partial = { words -> dispatch { event("partial", words) } })
                turn.stop = true
                dispatch { done(result, null) }
            } catch (_: Exception) {
                fail("离线听写未能完成，请重试或在设置中选择系统识别")
            } catch (_: LinkageError) {
                fail("本机不支持内置语音引擎，可在设置中选择系统识别")
            }
        }
    }

    fun stop() { active?.stop = true }

    fun cancel() {
        active?.let {
            it.cancelled = true
            it.stop = true
            it.frames.clear()
            it.frames.offer(ShortArray(0))
        }
        active = null
    }

    fun dispose() {
        cancel()
        main.removeCallbacksAndMessages(null)
        input.shutdown()
        decoder.execute { model.close() }
        decoder.shutdown()
    }
}

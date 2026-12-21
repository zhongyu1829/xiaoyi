package com.zhongyu.xiaoyi

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/** One recognizer per turn so that late callbacks cannot finish another turn. */
class Voice(private val activity: Activity, private val channel: MethodChannel) {
    private val main = Handler(Looper.getMainLooper())
    private val offline = OfflineMic(activity)
    private var recognizer: SpeechRecognizer? = null
    private var waiting: MethodChannel.Result? = null
    private var permission: MethodChannel.Result? = null
    private var speaker: TextToSpeech? = null
    private var player: MediaPlayer? = null
    private var speaking: MethodChannel.Result? = null
    private var currentUtterance = 0
    private var ttsReady = false

    fun requestPermission(reply: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            reply.success(true)
        } else if (permission != null) reply.success(false)
        else {
            permission = reply
            activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 71)
        }
    }

    fun permissionResult(allowed: Boolean) {
        permission?.success(allowed)
        permission = null
    }

    private fun finish(value: String?, error: String? = null) {
        offline.cancel()
        val pending = waiting
        waiting = null
        val old = recognizer
        recognizer = null
        runCatching { old?.destroy() }
        if (error != null) pending?.error("speech", error, null) else pending?.success(value)
    }

    fun listen(local: Boolean, reply: MethodChannel.Result, stream: Int? = null) {
        cancel()
        waiting = reply
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            finish(null, "未获得麦克风权限，请在系统设置中允许录音")
            return
        }
        fun startOffline() {
            if (waiting !== reply) return
            val old = recognizer
            recognizer = null
            runCatching { old?.cancel(); old?.destroy() }
            offline.start({ kind, data -> channel.invokeMethod(kind, data) }, ::finish, stream)
        }
        if (local) {
            startOffline()
            return
        }
        try {
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
                startOffline()
                return
            }
            val engine = SpeechRecognizer.createSpeechRecognizer(activity)
            var ready = false
            recognizer = engine
            engine.setRecognitionListener(object: RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    if (engine === recognizer) {
                        ready = true
                        channel.invokeMethod("ready", null)
                    }
                }
                override fun onBeginningOfSpeech() {
                    if (!ready) onReadyForSpeech(null)
                }
                override fun onEndOfSpeech() {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
                override fun onRmsChanged(rmsdB: Float) {
                    if (engine === recognizer && ready) {
                        channel.invokeMethod("level", (rmsdB / 12.0).coerceIn(0.0, 1.0))
                    }
                }
                override fun onPartialResults(partial: Bundle?) {
                    if (!ready) onReadyForSpeech(null)
                    if (engine === recognizer) channel.invokeMethod("partial", text(partial))
                }
                private fun text(bundle: Bundle?) =
                    bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()

                override fun onResults(results: Bundle?) {
                    if (engine === recognizer) finish(text(results))
                }
                override fun onError(error: Int) {
                    if (engine !== recognizer) return
                    if (!ready || error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ||
                        error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED) {
                        startOffline()
                        return
                    }
                    when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> finish("")
                        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> finish(null,"没有麦克风权限，可改用打字")
                        else -> finish(null,"语音服务暂不可用（$error），可改用键盘输入")
                    }
                }
            })
            engine.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, local)
            })
            main.postDelayed({
                if (engine === recognizer && !ready) startOffline()
            }, 2000)
            main.postDelayed({ if (engine === recognizer) finish(null, "听写超时，请重新开始") }, 40000)
        } catch (_: Exception) { startOffline() }
    }

    fun stopInput() {
        offline.stop()
        val engine = recognizer ?: return
        engine.stopListening()
        main.postDelayed({ if (engine === recognizer) finish("") }, 6500)
    }

    private fun spoken(id: String?, success: Boolean) {
        main.post {
            if (currentUtterance.toString() == id) {
                player?.release()
                player = null
                speaking?.success(success)
                speaking = null
            }
        }
    }

    // Limited, bundled prompts for devices with no offline Mandarin TTS voice.
    // Variable details (such as names and locations) stay in the on-screen reply.
    private fun prompt(text: String, id: String) {
        if (id != currentUtterance.toString() || speaking == null || player != null) return
        val clip = when {
            text.startsWith("收到照片了") -> R.raw.ask_photo
            text.startsWith("已保存。你准备") -> R.raw.saved_place
            text.contains("这件东西叫什么") -> R.raw.ask_name
            text.contains("准备把") && text.contains("放在哪里") -> R.raw.ask_place
            text.contains("还要补充什么") -> R.raw.ask_confirm
            text.startsWith("记下了") || text.startsWith("已记下") -> R.raw.saved
            text.startsWith("我在。") -> R.raw.greeting
            text.startsWith("还没找到相关记录") -> R.raw.no_match
            else -> { spoken(id, false); return }
        }
        try {
            val audio = requireNotNull(MediaPlayer.create(activity, clip))
            player = audio
            audio.setOnCompletionListener { spoken(id, true) }
            audio.setOnErrorListener { _, _, _ -> spoken(id, false); true }
            audio.start()
        } catch (_: Exception) { spoken(id, false) }
    }

    fun speak(text: String, result: MethodChannel.Result) {
        cancel()
        val id = currentUtterance.toString()
        speaking = result
        fun start() {
            val tts = speaker
            if (id != currentUtterance.toString() || speaking == null || player != null) return
            try {
                if (tts != null && ttsReady) {
                    val voice = tts.voices?.filter {
                        it.locale.language == Locale.CHINESE.language && !it.isNetworkConnectionRequired &&
                            !it.features.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)
                    }?.maxByOrNull { if (it.locale.country == "CN") 1 else 0 }
                    if (voice != null && tts.setVoice(voice) == TextToSpeech.SUCCESS) {
                        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                            override fun onStart(utteranceId: String?) {}
                            override fun onDone(utteranceId: String?) = spoken(utteranceId,true)
                            @Deprecated("Android fallback")
                            override fun onError(utteranceId: String?) {
                                if (utteranceId == id) main.post { prompt(text, id) }
                            }
                        })
                        if (tts.speak(text,TextToSpeech.QUEUE_FLUSH,null,id)==TextToSpeech.SUCCESS) return
                    }
                }
            } catch (_: Exception) { /* captions remain visible */ }
            prompt(text, id)
        }
        if (ttsReady) start() else {
            speaker?.shutdown()
            try {
                speaker = TextToSpeech(activity) { status ->
                    main.post {
                        if (id == currentUtterance.toString()) {
                            ttsReady = status == TextToSpeech.SUCCESS
                            start()
                        }
                    }
                }
                main.postDelayed({ if (!ttsReady) prompt(text, id) }, 1800)
            } catch (_: Exception) { prompt(text, id) }
        }
        main.postDelayed({
            if (speaking!=null && id==currentUtterance.toString()) {
                speaker?.stop()
                spoken(id,false)
            }
        }, 23000)
    }

    fun cancel() {
        currentUtterance++
        player?.release()
        player = null
        speaking?.success(false)
        speaking = null
        speaker?.stop()
        finish(null)
    }

    fun dispose() {
        cancel()
        offline.dispose()
        speaker?.shutdown()
        main.removeCallbacksAndMessages(null)
    }
}

package com.zhongyu.xiaoyi

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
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
    private var recognizer: SpeechRecognizer? = null
    private var waiting: MethodChannel.Result? = null
    private var permission: MethodChannel.Result? = null
    private var speaker: TextToSpeech? = null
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
        val pending = waiting
        waiting = null
        val old = recognizer
        recognizer = null
        old?.destroy()
        if (error != null) pending?.error("speech", error, null) else pending?.success(value)
    }

    fun listen(local: Boolean, reply: MethodChannel.Result) {
        cancel()
        waiting = reply
        try {
            val device = Build.VERSION.SDK_INT >= 31 && SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)
            if (local && !device) {
                finish(null,"当前设备没有可用的离线识别，请用键盘或在设置中允许系统语音服务")
                return
            }
            if (!local && !SpeechRecognizer.isRecognitionAvailable(activity)) {
                finish(null,"手机没有可用的语音识别服务，可以用输入法的麦克风")
                return
            }
            val engine = if (local && Build.VERSION.SDK_INT >= 31)
                SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
            else SpeechRecognizer.createSpeechRecognizer(activity)
            recognizer = engine
            engine.setRecognitionListener(object: RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    if (engine === recognizer) channel.invokeMethod("ready", null)
                }
                override fun onBeginningOfSpeech() {}
                override fun onEndOfSpeech() {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onPartialResults(partial: Bundle?) {
                    if (engine === recognizer) channel.invokeMethod("partial", text(partial))
                }
                private fun text(bundle: Bundle?) =
                    bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()

                override fun onResults(results: Bundle?) {
                    if (engine === recognizer) finish(text(results))
                }
                override fun onError(error: Int) {
                    if (engine !== recognizer) return
                    when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> finish("")
                        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> finish(null,"没有麦克风权限，可改用打字")
                        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE,
                        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> finish(null,"中文识别不可用，请在手机语音设置中下载中文包")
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
            main.postDelayed({ if (engine === recognizer) finish(null, "听写超时，请重新开始") }, 60000)
        } catch (_: Exception) { finish(null,"语音服务启动失败，请检查权限或使用键盘") }
    }

    fun stopInput() {
        val engine = recognizer ?: return
        engine.stopListening()
        main.postDelayed({ if (engine === recognizer) finish("") }, 6500)
    }

    private fun spoken(id: String?, success: Boolean) {
        main.post {
            if (currentUtterance.toString() == id) {
                speaking?.success(success)
                speaking = null
            }
        }
    }
    fun speak(text: String, result: MethodChannel.Result) {
        cancel()
        val id = currentUtterance.toString()
        speaking = result
        fun start() {
            val tts = speaker
            if (id != currentUtterance.toString() || speaking == null) return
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
                            override fun onError(utteranceId: String?) = spoken(utteranceId,false)
                        })
                        if (tts.speak(text,TextToSpeech.QUEUE_FLUSH,null,id)==TextToSpeech.SUCCESS) return
                    }
                }
            } catch (_: Exception) { /* captions remain visible */ }
            spoken(id,false)
        }
        if (ttsReady) start() else {
            speaker?.shutdown()
            speaker = TextToSpeech(activity) { status ->
                main.post {
                    if (id == currentUtterance.toString()) {
                        ttsReady = status == TextToSpeech.SUCCESS
                        start()
                    }
                }
            }
        }
        main.postDelayed({
            if (speaking!=null && id==currentUtterance.toString()) {
                speaker?.stop()
                spoken(id,false)
            }
        }, 40000)
    }

    fun cancel() {
        currentUtterance++
        speaking?.success(false)
        speaking = null
        speaker?.stop()
        finish(null)
    }

    fun dispose() {
        cancel()
        speaker?.shutdown()
        main.removeCallbacksAndMessages(null)
    }
}

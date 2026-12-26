package app.hub.personal

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference

/// Handles free on-device speech dictation and AAC audio recording for Gemini Voice.
class VoicePlugin(private val context: Context, engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    companion object {
        private const val CHANNEL = "app.hub.personal/voice"
        private const val REQ_AUDIO = 9412
    }

    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private var recorder: MediaRecorder? = null
    private var recordPath: String? = null
    private var recordStartedAt: Long = 0L
    private var speech: SpeechRecognizer? = null
    private var pendingResult: MethodChannel.Result? = null
    private var pendingMethod: String? = null

    /// The window the question for the microphone is on. When that window goes, its answer never comes.
    private var asking: WeakReference<Activity>? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isDictationAvailable" -> result.success(SpeechRecognizer.isRecognitionAvailable(context))
            "startDictation" -> {
                dictationLanguage = call.argument<String>("language")
                runWithPermission("startDictation", result) { startDictationNow(result) }
            }
            "stopDictation" -> {
                main.post {
                    try {
                        speech?.stopListening()
                    } catch (_: Throwable) {
                    }
                    result.success(null)
                }
            }
            "startRecording" -> runWithPermission("startRecording", result) { startRecordingNow(result) }
            "stopRecording" -> stopRecordingNow(result)
            "cancelRecording" -> {
                cleanupRecorder(deleteFile = true)
                main.post {
                    // Forget the recognizer first so nothing it says afterwards reaches the app.
                    val old = speech
                    speech = null
                    try {
                        old?.cancel()
                        old?.destroy()
                    } catch (_: Throwable) {
                    }
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun runWithPermission(method: String, result: MethodChannel.Result, action: () -> Unit) {
        val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        if (granted) {
            action()
            return
        }
        val activity = EmberEngine.activity
        if (pendingResult != null && activity != null && asking?.get() === activity) {
            result.error("busy", "Waiting for microphone permission", null)
            return
        }
        pendingResult?.error("permission_denied", "Microphone permission was not answered", null)
        pendingResult = null
        pendingMethod = null
        if (activity == null) {
            result.error("permission_denied", "Open Ember to allow the microphone", null)
            return
        }
        pendingResult = result
        pendingMethod = method
        asking = WeakReference(activity)
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.RECORD_AUDIO), REQ_AUDIO)
    }

    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_AUDIO) return false
        val res = pendingResult ?: return true
        val method = pendingMethod
        pendingResult = null
        pendingMethod = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            res.error("permission_denied", "Microphone permission was denied", null)
            return true
        }
        when (method) {
            "startDictation" -> startDictationNow(res)
            "startRecording" -> startRecordingNow(res)
            else -> res.success(null)
        }
        return true
    }

    /// The language to listen for, such as "en-US"; null is the phone's own.
    private var dictationLanguage: String? = null

    private fun startDictationNow(result: MethodChannel.Result) {
        main.post {
            try {
                if (!SpeechRecognizer.isRecognitionAvailable(context)) {
                    result.error("unavailable", "Speech recognition is not available on this device", null)
                    return@post
                }
                val old = speech
                speech = null
                try {
                    old?.destroy()
                } catch (_: Throwable) {
                }
                val rec = SpeechRecognizer.createSpeechRecognizer(context)
                speech = rec
                rec.setRecognitionListener(object : RecognitionListener {
                    // A recognizer that was replaced or destroyed can still call back; drop those calls
                    // so an old session never ends or errors the one the user is speaking into now.
                    private fun live() = speech === rec

                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {
                        if (live()) channel.invokeMethod("onDictationLevel", rmsdB.toDouble())
                    }
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}
                    override fun onEvent(eventType: Int, params: Bundle?) {}

                    override fun onPartialResults(partialResults: Bundle?) {
                        if (!live()) return
                        val list = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val text = list?.firstOrNull()?.trim().orEmpty()
                        if (text.isNotEmpty()) channel.invokeMethod("onDictationPartial", text)
                    }

                    override fun onResults(results: Bundle?) {
                        if (!live()) return
                        val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val text = list?.firstOrNull()?.trim().orEmpty()
                        channel.invokeMethod("onDictationFinal", text)
                    }

                    override fun onError(error: Int) {
                        if (!live()) return
                        val msg = when (error) {
                            SpeechRecognizer.ERROR_NO_MATCH,
                            SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "Didn't catch that. Try again a little closer to the mic."
                            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Ember needs the microphone. Allow it in Android settings."
                            SpeechRecognizer.ERROR_NETWORK,
                            SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "Voice typing needs internet or an offline speech pack."
                            else -> "Voice typing stopped. Try again."
                        }
                        channel.invokeMethod("onDictationError", mapOf("code" to error, "message" to msg))
                    }
                })
                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    dictationLanguage?.let { putExtra(RecognizerIntent.EXTRA_LANGUAGE, it) }
                    putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                    putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, context.packageName)
                    // Ask for longer pauses before it decides you are done, like holding a WhatsApp voice note.
                    putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 4000L)
                    putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 3000L)
                    putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 10000L)
                }
                rec.startListening(intent)
                result.success(true)
            } catch (t: Throwable) {
                result.error("dictation_error", t.message ?: "Could not start speech input", null)
            }
        }
    }

    private fun startRecordingNow(result: MethodChannel.Result) {
        cleanupRecorder(deleteFile = true)
        try {
            val file = File(context.cacheDir, "ember_voice_${System.currentTimeMillis()}.m4a")
            val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(context)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            rec.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioEncodingBitRate(24000)
                setAudioSamplingRate(16000)
                setOutputFile(file.absolutePath)
                prepare()
                start()
            }
            recorder = rec
            recordPath = file.absolutePath
            recordStartedAt = System.currentTimeMillis()
            result.success(true)
        } catch (t: Throwable) {
            cleanupRecorder(deleteFile = true)
            result.error("record_error", t.message ?: "Could not start recording", null)
        }
    }

    private fun stopRecordingNow(result: MethodChannel.Result) {
        val path = recordPath
        val started = recordStartedAt
        val rec = recorder
        recorder = null
        recordPath = null
        if (rec == null || path == null) {
            result.success(null)
            return
        }
        // Stopped before any sound was written, Android throws and leaves a file that no one can play.
        val whole = try {
            rec.stop()
            true
        } catch (_: Throwable) {
            false
        }
        try {
            rec.release()
        } catch (_: Throwable) {
        }
        val elapsed = (System.currentTimeMillis() - started).coerceAtLeast(0L)
        val file = File(path)
        if (!whole || !file.exists() || file.length() == 0L) {
            file.delete()
            result.error("empty_audio", "No audio was recorded", null)
            return
        }
        result.success(mapOf("path" to path, "durationMs" to elapsed))
    }

    private fun cleanupRecorder(deleteFile: Boolean) {
        try {
            recorder?.stop()
        } catch (_: Throwable) {
        }
        try {
            recorder?.release()
        } catch (_: Throwable) {
        }
        recorder = null
        val path = recordPath
        recordPath = null
        if (deleteFile && path != null) {
            try {
                File(path).delete()
            } catch (_: Throwable) {
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        cleanupRecorder(deleteFile = true)
        main.post {
            try {
                speech?.destroy()
            } catch (_: Throwable) {
            }
            speech = null
        }
    }
}

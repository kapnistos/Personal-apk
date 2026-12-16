package app.hub.personal

import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/// Passes text shared into Ember (see ShareActivity) to lib/core/share/share_intake.dart.
/// A share that comes before the app is ready waits here until Dart asks for it with "initial".
class SharePlugin(engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    companion object {
        const val ACTION = "app.hub.personal.SHARE"
        const val EXTRA_TEXT = "text"
        const val EXTRA_SUBJECT = "subject"
        private const val CHANNEL = "app.hub.personal/share"
    }

    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
    private var pending: Map<String, String?>? = null
    private var listening = false

    init {
        channel.setMethodCallHandler(this)
    }

    /// Called with the intent that started the activity and with every later one.
    fun handle(intent: Intent?) {
        if (intent == null || intent.action != ACTION) return
        // Reopened from Recents: the share was already dealt with.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val text = intent.getStringExtra(EXTRA_TEXT) ?: return
        val share = mapOf("text" to text, "subject" to intent.getStringExtra(EXTRA_SUBJECT))
        // Taken, so turning the phone or coming back to the app doesn't offer it again.
        intent.action = Intent.ACTION_MAIN
        intent.removeExtra(EXTRA_TEXT)
        if (listening) channel.invokeMethod("shared", share) else pending = share
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initial" -> {
                listening = true
                result.success(pending)
                pending = null
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

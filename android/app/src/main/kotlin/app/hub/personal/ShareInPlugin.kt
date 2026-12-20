package app.hub.personal

import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Keeps the latest text or file shared into Ember until the app asks for it ("takeShared"), and pings the app
/// ("onShare") when one arrives while it runs. Taking it clears it, so it is offered once.
class ShareInPlugin(engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/share")
    private var pending: Map<String, String>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeShared" -> {
                    result.success(pending)
                    pending = null
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Returns true when [intent] carried something shared.
    fun handle(intent: Intent?): Boolean {
        if (intent?.action != ShareReceiverActivity.ACTION_SHARE_IN) return false
        val text = intent.getStringExtra(ShareReceiverActivity.EXTRA_SHARED_TEXT)?.trim().orEmpty()
        val file = intent.getStringExtra(ShareReceiverActivity.EXTRA_SHARED_FILE).orEmpty()
        if (text.isEmpty() && file.isEmpty()) return false
        val subject = intent.getStringExtra(ShareReceiverActivity.EXTRA_SHARED_SUBJECT)?.trim().orEmpty()
        val name = intent.getStringExtra(ShareReceiverActivity.EXTRA_SHARED_NAME).orEmpty()
        pending = mapOf("text" to text, "subject" to subject, "file" to file, "name" to name)
        channel.invokeMethod("onShare", null)
        return true
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

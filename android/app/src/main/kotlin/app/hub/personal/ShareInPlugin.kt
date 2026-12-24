package app.hub.personal

import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// Keeps the latest text or files shared into Ember until the app asks for it ("takeShared"), and pings the app
/// ("onShare") when one arrives while it runs. Taking it clears it, so it is offered once.
class ShareInPlugin(private val context: Context, engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/share")
    private var pending: Map<String, Any>? = null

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
        val files = intent.getStringArrayExtra(ShareReceiverActivity.EXTRA_SHARED_FILES)?.filter(::isCopy).orEmpty()
        val skipped = intent.getIntExtra(ShareReceiverActivity.EXTRA_SKIPPED, 0)
        if (text.isEmpty() && files.isEmpty() && skipped == 0) return false
        val subject = intent.getStringExtra(ShareReceiverActivity.EXTRA_SHARED_SUBJECT)?.trim().orEmpty()
        pending = mapOf("text" to text, "subject" to subject, "files" to files, "skipped" to skipped)
        channel.invokeMethod("onShare", null)
        return true
    }

    /// Only the copies ShareReceiverActivity made. MainActivity can be started by any app, which must not get Ember to
    /// offer one of its own private files as something shared.
    private fun isCopy(path: String): Boolean = try {
        File(path).canonicalPath.startsWith(File(context.cacheDir, "shared").canonicalPath + File.separator)
    } catch (_: Exception) {
        false
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

package app.hub.personal

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// Lets another app open one file that Ember keeps (a PDF in a space, a paper). Android refuses plain file links
/// between apps; this hands out a temporary read permission for that one file instead.
class EmberFileProvider : FileProvider()

/// "open" with {"path", "mime"}: true when an app took it, false when there is none or the file is not Ember's.
class FilesPlugin(private val context: Context, engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/files")

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "open") {
                result.notImplemented()
            } else {
                result.success(open(call.argument<String>("path"), call.argument<String>("mime")))
            }
        }
    }

    private fun open(path: String?, mime: String?): Boolean {
        val file = File(path ?: return false)
        if (!file.isFile) return false
        return try {
            // Only the folders in res/xml/ember_files.xml; anything else throws.
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, mime ?: "application/octet-stream")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(view)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

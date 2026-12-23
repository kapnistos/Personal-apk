package app.hub.personal

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import java.io.File
import kotlin.concurrent.thread

/// Receives text, a link or files shared from another app and hands it to the Ember that is already running (or starts
/// it). It has no screen of its own and closes at once. Sharing straight into MainActivity could open a second
/// copy of Ember inside the other app, and two copies must never use the same database.
class ShareReceiverActivity : Activity() {
    companion object {
        const val ACTION_SHARE_IN = "app.hub.personal.SHARE_IN"
        const val EXTRA_SHARED_TEXT = "app.hub.personal.shared_text"
        const val EXTRA_SHARED_SUBJECT = "app.hub.personal.shared_subject"
        const val EXTRA_SHARED_FILES = "app.hub.personal.shared_files"
        const val EXTRA_SKIPPED = "app.hub.personal.shared_skipped"
        private const val MAX_BYTES = 200L * 1024 * 1024
        private const val MAX_FILES = 50
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val src = intent
        val text = src?.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val subject = src?.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()?.trim().orEmpty()
        if (src?.action != Intent.ACTION_SEND && src?.action != Intent.ACTION_SEND_MULTIPLE) {
            finish()
            return
        }
        val streams = streamsOf(src)
        if (streams.isEmpty()) {
            handOver(text, subject, emptyList(), 0)
            return
        }
        // Copied now, beside the screen's own thread: the permission to read it ends when this activity does.
        thread {
            val files = streams.take(MAX_FILES).mapIndexedNotNull { i, uri ->
                try {
                    copy(uri, i)
                } catch (_: Throwable) {
                    null
                }
            }
            // Ember says how many it could not take, rather than dropping them without a word.
            runOnUiThread { handOver(text, subject, files, streams.size - files.size) }
        }
    }

    private fun handOver(text: String, subject: String, files: List<File>, skipped: Int) {
        if (text.isNotEmpty() || files.isNotEmpty() || skipped > 0) {
            val open = Intent(this, MainActivity::class.java).apply {
                action = ACTION_SHARE_IN
                putExtra(EXTRA_SHARED_TEXT, text.take(20000))
                putExtra(EXTRA_SHARED_SUBJECT, subject.take(500))
                putExtra(EXTRA_SHARED_FILES, files.map { it.path }.toTypedArray())
                putExtra(EXTRA_SKIPPED, skipped)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            startActivity(open)
        }
        finish()
    }

    /// The shared files. Only real content of another app: an address inside Ember itself could trick it into handing
    /// out its own private files.
    private fun streamsOf(src: Intent): List<Uri> {
        val several = src.action == Intent.ACTION_SEND_MULTIPLE
        val uris: List<Uri?> = if (Build.VERSION.SDK_INT >= 33) {
            if (several) src.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else listOf(src.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java))
        } else {
            @Suppress("DEPRECATION")
            if (several) src.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else listOf(src.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }
        return uris.filterNotNull().filter { it.scheme == "content" && it.authority?.substringAfter('@')?.startsWith(packageName) != true }
    }

    /// Copies [uri] into a folder of its own in the cache, under its own name. Null when it is too big.
    private fun copy(uri: Uri, index: Int): File? {
        val shown = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
        val name = (shown ?: "Shared file").replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1f]"), "_").trim(' ', '.')
            .takeLast(120).ifEmpty { "Shared file" }
        val shared = File(cacheDir, "shared").apply {
            // What an earlier share left behind.
            listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 24 * 3600 * 1000L }
                ?.forEach { it.deleteRecursively() }
        }
        val dir = File(shared, "${System.currentTimeMillis()}-$index").apply { mkdirs() }
        val file = File(dir, name)
        var total = 0L
        contentResolver.openInputStream(uri)?.use { input ->
            file.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    if (total > MAX_BYTES) break
                    out.write(buffer, 0, n)
                }
            }
        } ?: return null
        if (total > MAX_BYTES) {
            dir.deleteRecursively()
            return null
        }
        return file
    }
}

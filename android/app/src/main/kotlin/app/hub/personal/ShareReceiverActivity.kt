package app.hub.personal

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/// Receives text or a link shared from another app and hands it to the Ember that is already running (or starts
/// it). It has no screen of its own and closes at once. Sharing straight into MainActivity could open a second
/// copy of Ember inside the other app, and two copies must never use the same database.
class ShareReceiverActivity : Activity() {
    companion object {
        const val ACTION_SHARE_IN = "app.hub.personal.SHARE_IN"
        const val EXTRA_SHARED_TEXT = "app.hub.personal.shared_text"
        const val EXTRA_SHARED_SUBJECT = "app.hub.personal.shared_subject"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val src = intent
        val text = src?.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val subject = src?.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()?.trim().orEmpty()
        if (src?.action == Intent.ACTION_SEND && text.isNotEmpty()) {
            val open = Intent(this, MainActivity::class.java).apply {
                action = ACTION_SHARE_IN
                putExtra(EXTRA_SHARED_TEXT, text.take(20000))
                putExtra(EXTRA_SHARED_SUBJECT, subject.take(500))
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            startActivity(open)
        }
        finish()
    }
}

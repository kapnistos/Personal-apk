package app.hub.personal

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/// Ember in the system share sheet. Takes the shared text, hands it to the one MainActivity (started if needed,
/// brought forward if running) and closes. Kept separate so a share never opens a second copy of the app inside
/// the app that shared.
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val incoming = intent
        val text = if (incoming?.action == Intent.ACTION_SEND) incoming.getStringExtra(Intent.EXTRA_TEXT) else null
        if (!text.isNullOrBlank()) {
            val forward = Intent(this, MainActivity::class.java).apply {
                action = SharePlugin.ACTION
                putExtra(SharePlugin.EXTRA_TEXT, text)
                putExtra(SharePlugin.EXTRA_SUBJECT, incoming.getStringExtra(Intent.EXTRA_SUBJECT))
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            startActivity(forward)
        }
        finish()
    }
}

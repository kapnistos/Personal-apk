package app.hub.personal

import android.app.Activity
import android.os.Bundle

/// Where the long-press shortcuts land. Hands what to open to the one MainActivity and closes, so a shortcut
/// never restarts Ember or opens a second copy of it (see QuickPlugin.publishShortcuts).
class QuickActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val what = intent?.takeIf { it.action == QuickPlugin.ACTION }?.getStringExtra(QuickPlugin.EXTRA_WHAT)
        if (what != null) startActivity(QuickPlugin.open(this, what))
        finish()
    }
}

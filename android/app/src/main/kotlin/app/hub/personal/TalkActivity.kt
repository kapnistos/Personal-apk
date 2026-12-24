package app.hub.personal

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/// Where Android's accessibility shortcut (hold both volume buttons) lands: opens the talk panel and closes. In Ember
/// the panel opens there; from another app it opens over that app. It is a shortcut to a screen, not an accessibility
/// service, so Ember never sees what is on the screen.
class TalkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            startActivity(
                if (MainActivity.visible) {
                    QuickPlugin.open(this, QuickPlugin.TALK)
                } else {
                    Intent(this, TalkOverActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                },
            )
        }
        finish()
    }
}

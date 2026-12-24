package app.hub.personal

import android.app.Activity
import android.os.Bundle

/// Where Android's accessibility shortcut (hold both volume buttons) lands: opens Ember with the talk panel and
/// closes. It is a shortcut to a screen, not an accessibility service, so Ember never sees what is on the screen.
class TalkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Used from another app, Ember goes back to it once the panel closes.
        val what = if (MainActivity.visible) QuickPlugin.TALK else QuickPlugin.TALK_AND_RETURN
        if (savedInstanceState == null) startActivity(QuickPlugin.open(this, what))
        finish()
    }
}

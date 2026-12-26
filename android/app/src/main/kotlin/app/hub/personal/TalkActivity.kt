package app.hub.personal

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsets

/// Where Android's accessibility shortcut (hold both volume buttons), the "Talk to Ember" tile and the bar on the home
/// screen land: opens the talk panel and closes. In Ember the panel opens there; from another app it opens over that
/// app. It is a shortcut to a screen, not an accessibility service, so Ember never sees what is on the screen.
class TalkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (EmberEngine.waits(this)) {
            if (EmberEngine.activity !is TalkOverActivity) return sayBusy()
            EmberEngine.showPanelAgain(this)
        } else if (savedInstanceState == null) {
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

    /// Ember waits for a file or an answer in its own window. Taken out of it now, that would be lost, so the panel says so
    /// in place of opening.
    private fun sayBusy() {
        setContentView(R.layout.talk_busy)
        val root = findViewById<View>(R.id.busy_root)
        root.setOnClickListener { finish() }
        findViewById<View>(R.id.busy_close).setOnClickListener { finish() }
        // Clear of the navigation bar, and of the camera with the phone on its side.
        root.setOnApplyWindowInsetsListener { v, insets ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val i = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                v.setPadding(i.left, i.top, i.right, i.bottom)
            } else {
                @Suppress("DEPRECATION")
                v.setPadding(
                    insets.systemWindowInsetLeft,
                    insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight,
                    insets.systemWindowInsetBottom,
                )
            }
            insets
        }
    }
}

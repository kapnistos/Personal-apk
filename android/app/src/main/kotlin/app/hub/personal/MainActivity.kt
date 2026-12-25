package app.hub.personal

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

// A FragmentActivity so the app lock can show the system fingerprint and face prompt (local_auth).
class MainActivity : FlutterFragmentActivity() {
    companion object {
        /// Whether Ember is on screen, so TalkActivity knows if it was used from another app.
        var visible = false
            private set

        /// A tap on a notification and on one of its buttons, as the notifications plugin names them.
        private val NOTIFICATION_TAPS = setOf("SELECT_NOTIFICATION", "SELECT_FOREGROUND_NOTIFICATION")

        /// What came in while Ember was in the talk panel's window, for when this one has it back.
        private var missed: Intent? = null
    }

    /// True when Android re-creates the activity (rotation, coming back after being closed in the background):
    /// its starting intent was handled already, so shared text is not offered twice.
    private var restored = false

    /// Ember moved to the talk panel's window. Coming back here, this window is made anew and takes it back.
    private var evicted = false

    override fun onCreate(savedInstanceState: Bundle?) {
        restored = savedInstanceState != null
        // The plugins read the starting intent too: without this, a notification's Snooze or a link that opened Ember
        // would be answered again each time Android brings Ember back.
        val fromRecents = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (restored || fromRecents) {
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN).setDataAndType(null, null))
        }
        EmberEngine.mains++
        EmberEngine.prepare(this)
        super.onCreate(savedInstanceState)
    }

    override fun getCachedEngineId(): String = EmberEngine.ID

    override fun onStart() {
        super.onStart()
        visible = true
        if (evicted) {
            recreate()
            return
        }
        missed?.let {
            missed = null
            onNewIntent(it)
        }
    }

    override fun onStop() {
        visible = false
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (evicted) {
            missed = intent
            return
        }
        val plugins = EmberEngine.plugins
        if (plugins?.share?.handle(intent) == true || plugins?.widget?.handleOpen(intent) == true) {
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN))
        }
        // A long-press shortcut or the Quick Settings tile used while Ember was already open.
        plugins?.quick?.handle(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Ember runs already, for the talk panel or since Android closed an earlier window.
        val running = flutterEngine.dartExecutor.isExecutingDart
        EmberEngine.attach(this, flutterEngine, over = false)
        // Opening from Recents relaunches with the intent that first started the task: not a new share or tap.
        val fresh = !restored && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0
        val plugins = EmberEngine.plugins
        if (fresh && (plugins?.share?.handle(intent) == true || plugins?.widget?.handleOpen(intent) == true)) {
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN))
        }
        // The notifications plugin tells Ember about the tap that opened this window only while Ember starts. When it runs
        // already, a Snooze would otherwise stop the alarm and never ring it again.
        if (fresh && running && intent.action in NOTIFICATION_TAPS) {
            flutterEngine.activityControlSurface.onNewIntent(intent)
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN))
        }
        // A long-press shortcut or the Quick Settings tile that started Ember ("New task", "New note", ...).
        if (fresh) plugins?.quick?.handle(intent)
        QuickPlugin.publishShortcuts(this)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        evicted = true
        EmberEngine.detach(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /// With the app lock on, the list of recent apps shows no picture of what was open. Android 13 can leave only that
    /// out; before it, the one way is to forbid screenshots too.
    fun hideInRecents(hide: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!hide)
        } else if (hide) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        EmberEngine.mains--
        // Closed for good, and Ember is not in another window: it ends too.
        if (isFinishing && EmberEngine.activity == null && EmberEngine.mains == 0) EmberEngine.destroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (EmberEngine.onPermissionResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}

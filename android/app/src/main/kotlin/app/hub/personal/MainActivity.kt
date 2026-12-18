package app.hub.personal

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

// A FragmentActivity so the app lock can show the system fingerprint and face prompt (local_auth).
class MainActivity : FlutterFragmentActivity() {
    private var airPods: AirPodsPlugin? = null
    private var calendars: PhoneCalendarPlugin? = null
    private var voice: VoicePlugin? = null
    private var share: ShareInPlugin? = null
    private var quick: QuickPlugin? = null
    private var widget: WidgetPlugin? = null

    /// True when Android re-creates the activity (rotation, coming back after being closed in the background):
    /// its starting intent was handled already, so shared text is not offered twice.
    private var restored = false

    override fun onCreate(savedInstanceState: Bundle?) {
        restored = savedInstanceState != null
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (share?.handle(intent) == true || widget?.handleOpen(intent) == true) {
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN))
        }
        // A long-press shortcut or the Quick Settings tile used while Ember was already open.
        quick?.handle(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        airPods = AirPodsPlugin(this, flutterEngine)
        calendars = PhoneCalendarPlugin(this, flutterEngine)
        voice = VoicePlugin(this, flutterEngine)
        MadeBuildService.connect(this, flutterEngine)
<<<<<<< HEAD
        widget = WidgetPlugin(this, flutterEngine).also { if (!restored) it.handleOpen(intent) }
        share = ShareInPlugin(flutterEngine).also { if (!restored) it.handle(intent) }
        // A long-press shortcut or the Quick Settings tile that started Ember ("New task", "New note", ...).
        quick = QuickPlugin(flutterEngine).also { if (!restored) it.handle(intent) }
        QuickPlugin.publishShortcuts(this)
=======
        // Opening from Recents relaunches with the intent that first started the task: not a new share or tap.
        val fresh = !restored && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0
        widget = WidgetPlugin(this, flutterEngine)
        share = ShareInPlugin(flutterEngine)
        if (fresh && (share?.handle(intent) == true || widget?.handleOpen(intent) == true)) {
            setIntent(Intent(intent).setAction(Intent.ACTION_MAIN))
        }
>>>>>>> origin/main
    }

    override fun onDestroy() {
        airPods?.dispose()
        airPods = null
        calendars?.dispose()
        calendars = null
        voice?.dispose()
        voice = null
        share?.dispose()
        share = null
        quick?.dispose()
        quick = null
        widget?.dispose()
        widget = null
        // The build runs in this engine, which goes with the activity.
        if (isFinishing) MadeBuildService.show(this, null)
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (airPods?.onPermissionResult(requestCode, grantResults) == true) return
        if (calendars?.onPermissionResult(requestCode) == true) return
        if (voice?.onPermissionResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}

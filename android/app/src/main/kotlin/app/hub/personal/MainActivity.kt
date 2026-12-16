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
    private var share: SharePlugin? = null
    private var quick: QuickPlugin? = null
    private var restored = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Set before super, which sets up the engine: a page brought back after Android closed the app in the
        // background has the old share in its intent, already dealt with.
        restored = savedInstanceState != null
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        airPods = AirPodsPlugin(this, flutterEngine)
        calendars = PhoneCalendarPlugin(this, flutterEngine)
        voice = VoicePlugin(this, flutterEngine)
        // Text or a link shared into Ember while it was closed.
        share = SharePlugin(flutterEngine).also { if (!restored) it.handle(intent) }
        // A long-press shortcut or the Quick Settings tile that started Ember ("New task", "New note", ...).
        quick = QuickPlugin(flutterEngine).also { if (!restored) it.handle(intent) }
        QuickPlugin.publishShortcuts(this)
        MadeBuildService.connect(this, flutterEngine)
    }

    // Shared, or a shortcut or the tile used, while Ember was already open (both bring it forward).
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        share?.handle(intent)
        quick?.handle(intent)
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

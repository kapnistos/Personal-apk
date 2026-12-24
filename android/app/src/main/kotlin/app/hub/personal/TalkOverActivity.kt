package app.hub.personal

import android.os.Bundle
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

/// The talk panel over another app: a see-through window that Ember moves into, showing only the panel. Opening Ember
/// itself takes it back, and this window goes.
class TalkOverActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        EmberEngine.prepare(this)
        super.onCreate(savedInstanceState)
    }

    override fun getCachedEngineId(): String = EmberEngine.ID

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EmberEngine.attach(this, flutterEngine, over = true)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        EmberEngine.plugins?.quick?.over(false)
        EmberEngine.detach(this)
        if (!isFinishing) finish()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        super.onDestroy()
        if (EmberEngine.activity == null && EmberEngine.mains == 0) EmberEngine.stopSoon()
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (EmberEngine.onPermissionResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}

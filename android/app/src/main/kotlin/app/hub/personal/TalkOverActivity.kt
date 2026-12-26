package app.hub.personal

import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine

/// The talk panel over another app: a see-through window that Ember moves into, showing only the panel. Opening Ember
/// itself takes it back, and this window goes.
class TalkOverActivity : EmberWindow() {
    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EmberEngine.attach(this, flutterEngine, over = true)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        EmberEngine.plugins?.quick?.over(false)
        EmberEngine.detach(this, flutterEngine)
        if (!isFinishing) finish()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        super.onDestroy()
        if (EmberEngine.activity == null && EmberEngine.mains == 0) EmberEngine.stopSoon()
    }
}

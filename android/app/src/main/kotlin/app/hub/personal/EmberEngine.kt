package app.hub.personal

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/// A bridge to Android that not every edition of Ember has (see extraParts).
interface EnginePart {
    fun onPermissionResult(code: Int, grants: IntArray): Boolean
    fun dispose()
}

/// The one running Ember. Its window is MainActivity, or TalkOverActivity while the talk panel lies over another app:
/// the same Ember moves between them, so there is never a second one working on the same data.
object EmberEngine {
    const val ID = "ember"
    private const val KEEP_MS = 3 * 60 * 1000L

    /// The window Ember is in now, if any.
    var activity: Activity? = null
        private set

    var plugins: Plugins? = null
        private set

    /// How many MainActivity there are, also ones out of sight.
    var mains = 0

    /// Whether the list of recent apps may not show Ember, as Dart last said.
    private var hideInRecents = false

    @SuppressLint("StaticFieldLeak") // The app's own context, which lives as long as this does.
    private var appContext: Context? = null

    private val main = Handler(Looper.getMainLooper())
    private val stop: Runnable = Runnable {
        when {
            activity != null || mains > 0 -> {}
            // An app asked for in the talk panel takes longer to build than the moment Ember stays ready.
            MadeBuildService.building -> stopSoon()
            else -> destroy()
        }
    }

    /// Ember's own bridges to Android. They live as long as Ember runs, whichever window it is in.
    class Plugins(context: Context, engine: FlutterEngine) {
        val extra = extraParts(context, engine)
        val calendars = PhoneCalendarPlugin(context, engine)
        val voice = VoicePlugin(context, engine)
        val widget = WidgetPlugin(context, engine)
        val files = FilesPlugin(context, engine)
        val share = ShareInPlugin(context, engine)
        val quick = QuickPlugin(engine)

        fun dispose() {
            extra.forEach { it.dispose() }
            calendars.dispose()
            voice.dispose()
            widget.dispose()
            files.dispose()
            share.dispose()
            quick.dispose()
        }
    }

    /// Makes Ember ready for a window; call before the window's super.onCreate.
    fun prepare(context: Context) {
        main.removeCallbacks(stop)
        if (FlutterEngineCache.getInstance().get(ID) == null) {
            FlutterEngineCache.getInstance().put(ID, FlutterEngine(context.applicationContext))
        }
    }

    /// Ember is in [host] from now on. Starts it if it was not running, telling it with [over] that only the talk
    /// panel shows.
    fun attach(host: Activity, engine: FlutterEngine, over: Boolean) {
        activity = host
        if (plugins == null) {
            val app = host.applicationContext
            appContext = app
            plugins = Plugins(app, engine)
            MadeBuildService.connect(app, engine)
            MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/recents")
                .setMethodCallHandler { call, result ->
                    if (call.method == "hide") {
                        hideInRecents = call.arguments == true
                        (activity as? MainActivity)?.hideInRecents(hideInRecents)
                        result.success(null)
                    } else {
                        result.notImplemented()
                    }
                }
        }
        if (hideInRecents) (host as? MainActivity)?.hideInRecents(true)
        if (engine.dartExecutor.isExecutingDart) {
            plugins?.quick?.over(over)
        } else {
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
                if (over) listOf("over") else emptyList(),
            )
        }
    }

    /// Ember left [host].
    fun detach(host: Activity) {
        if (activity === host) activity = null
    }

    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        val p = plugins ?: return false
        return p.extra.any { it.onPermissionResult(requestCode, grantResults) } ||
            p.calendars.onPermissionResult(requestCode) ||
            p.voice.onPermissionResult(requestCode, grantResults)
    }

    /// The talk panel closed and Ember itself is not open: it stays ready for a moment, in case of a next question.
    fun stopSoon() {
        main.removeCallbacks(stop)
        main.postDelayed(stop, KEEP_MS)
    }

    fun destroy() {
        main.removeCallbacks(stop)
        val engine = FlutterEngineCache.getInstance().get(ID) ?: return
        // A build of an app runs in here, and goes with it.
        plugins?.let { MadeBuildService.show(appContext ?: return@let, null) }
        plugins?.dispose()
        plugins = null
        hideInRecents = false
        FlutterEngineCache.getInstance().remove(ID)
        engine.destroy()
    }
}

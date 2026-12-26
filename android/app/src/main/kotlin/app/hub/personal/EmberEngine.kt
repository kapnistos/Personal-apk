package app.hub.personal

import android.annotation.SuppressLint
import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.localauth.LocalAuthPlugin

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

    /// Hears of every permission that is asked for, by Ember or by a plugin, and leaves the asking to Android.
    private val permissionWatch = object : ActivityCompat.PermissionCompatDelegate {
        override fun requestPermissions(activity: Activity, permissions: Array<out String>, requestCode: Int): Boolean {
            asked(activity, requestCode, permissions)
            return false
        }

        override fun onActivityResult(activity: Activity, requestCode: Int, resultCode: Int, data: Intent?) = false
    }

    /// Makes Ember ready for a window; call before the window's super.onCreate.
    fun prepare(context: Context) {
        main.removeCallbacks(stop)
        if (FlutterEngineCache.getInstance().get(ID) == null) {
            FlutterEngineCache.getInstance().put(ID, FlutterEngine(context.applicationContext))
        }
        ActivityCompat.setPermissionCompatDelegate(permissionWatch)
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

    /// Ember leaves [host], and is still attached to it.
    fun detach(host: Activity, engine: FlutterEngine) {
        // When Android itself closes a window to save memory, the answer still comes, to the window made in its place.
        if (activity === host && (!host.isDestroyed || host.isFinishing)) dropQuestions(engine)
        if (activity === host) activity = null
        dropPrompt(engine)
        plugins?.quick?.left()
    }

    /// Something another screen was asked for: the result of [code], or an answer about [permissions].
    private class Question(val code: Int, val permissions: Array<out String>?)

    private val questions = mutableListOf<Question>()

    fun asked(host: Activity, code: Int, permissions: Array<out String>? = null) {
        if (host === activity) questions.add(Question(code, permissions))
    }

    fun answered(host: Activity, code: Int, permission: Boolean = false) {
        if (host === activity) questions.removeAll { it.code == code && (it.permissions != null) == permission }
    }

    /// Whether Ember's window waits for a file, a photo or the answer to a permission. That answer goes to that window, so
    /// Ember must not move to another one now.
    fun waits(context: Context): Boolean {
        if (questions.isEmpty()) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return true
        // Only while that other screen is really there: a question must never keep the panel shut for good.
        return ownTasks(context).any { it.taskInfo.numActivities > 1 }
    }

    /// The tasks with one of Ember's windows at the bottom.
    private fun ownTasks(context: Context): List<ActivityManager.AppTask> = try {
        context.getSystemService(ActivityManager::class.java).appTasks.filter {
            val base = it.taskInfo.baseActivity?.className
            base == MainActivity::class.java.name || base == TalkOverActivity::class.java.name
        }
    } catch (_: RuntimeException) {
        // A task that closed just now.
        emptyList()
    }

    /// Brings the talk panel forward as it is, with the question that lies over it.
    fun showPanelAgain(context: Context) {
        ownTasks(context).firstOrNull { it.taskInfo.baseActivity?.className == TalkOverActivity::class.java.name }
            ?.moveToFront()
    }

    /// Ember was opened elsewhere with a question still there: it counts as closed without an answer. Left open, whoever
    /// asked would wait for ever.
    private fun dropQuestions(engine: FlutterEngine) {
        val open = questions.toList()
        questions.clear()
        for (q in open) {
            if (q.permissions == null) {
                engine.activityControlSurface.onActivityResult(q.code, Activity.RESULT_CANCELED, null as Intent?)
                continue
            }
            val no = IntArray(q.permissions.size) { PackageManager.PERMISSION_DENIED }
            if (!onPermissionResult(q.code, no)) {
                engine.activityControlSurface.onRequestPermissionsResult(q.code, q.permissions, no)
            }
        }
    }

    /// The fingerprint prompt belongs to the window it was opened in. Gone with that window it never answers, and its
    /// plugin would refuse every later one as "already in progress". So the plugin starts anew; Dart hears of it through
    /// [QuickPlugin.left].
    private fun dropPrompt(engine: FlutterEngine) {
        val old = engine.plugins.get(LocalAuthPlugin::class.java) as? LocalAuthPlugin ?: return
        old.stopAuthentication()
        engine.plugins.remove(LocalAuthPlugin::class.java)
        engine.plugins.add(LocalAuthPlugin())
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
        questions.clear()
        FlutterEngineCache.getInstance().remove(ID)
        engine.destroy()
    }
}

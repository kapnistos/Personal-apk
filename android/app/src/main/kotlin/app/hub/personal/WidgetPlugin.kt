package app.hub.personal

import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Receives the widget's lines from Ember ("update", a JSON string), keeps them and redraws the widget. Hands Ember the
/// tasks that were ticked there or answered on a reminder ("ticks"), and forgets them once Ember did them ("ticksDone").
/// [background]: this is the short run of BackgroundSync.kt, not the app.
class WidgetPlugin(context: Context, engine: FlutterEngine, private val background: Boolean = false) {
    private val app = context.applicationContext
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/widget")

    /// Made and gone with this one, so wherever Ember's Flutter is made, a background sync hears of it before any Dart
    /// runs, and closes the database before Ember opens it.
    private val sync = if (background) null else BackgroundPlugin(context, engine)

    companion object {
        /// The running Ember, if there is one.
        var live: WidgetPlugin? = null
            private set
    }

    /// Tells Ember that a task was ticked on the widget.
    fun onTick() = channel.invokeMethod("onTick", null)

    /// Tells Ember that the phone's clock or time zone changed, so it makes its reminders again.
    fun onClock() = channel.invokeMethod("onClock", null)

    /// The page a tapped widget row asked for, kept until Ember takes it ("takeOpen").
    private var pendingPage: String? = null

    /// Returns true when [intent] came from a widget row.
    fun handleOpen(intent: Intent?): Boolean {
        if (intent?.action != TodayWidgetProvider.ACTION_OPEN) return false
        pendingPage = intent.getStringExtra(TodayWidgetProvider.EXTRA_PAGE) ?: return false
        channel.invokeMethod("onOpen", null)
        return true
    }

    init {
        if (!background) live = this
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val json = call.arguments as? String
                    if (json == null) {
                        result.error("bad_args", "Expected the widget's lines as JSON", null)
                    } else {
                        app.getSharedPreferences(TodayWidgetProvider.PREFS, Context.MODE_PRIVATE)
                            .edit().putString(TodayWidgetProvider.KEY_TODAY, json).apply()
                        TodayWidgetProvider.updateAll(app)
                        result.success(null)
                    }
                }
                "takeOpen" -> {
                    result.success(pendingPage)
                    pendingPage = null
                }
                "ticks" -> result.success(WidgetTicks.waiting(app).toString())
                "ticksDone" -> {
                    WidgetTicks.clear(app, (call.arguments as? Number)?.toLong() ?: 0L)
                    TodayWidgetProvider.updateAll(app)
                    result.success(null)
                }
                // Whether the lock hid the lines last time; unknown counts as locked.
                "locked" -> result.success(TodayWidgetProvider.locked(app))
                "answersReminders" -> result.success(ReminderActions.ready)
                "planStarts" -> {
                    PlanKeeper.started(app)
                    result.success(null)
                }
                "planMade" -> {
                    PlanKeeper.made(app)
                    ReminderSnoozes.settle(app)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        if (live === this) live = null
        sync?.dispose()
        channel.setMethodCallHandler(null)
    }
}

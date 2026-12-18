package app.hub.personal

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Receives the widget's lines from Ember ("update", a JSON string), keeps them and redraws the widget.
class WidgetPlugin(context: Context, engine: FlutterEngine) {
    private val app = context.applicationContext
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.hub.personal/widget")

    init {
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
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

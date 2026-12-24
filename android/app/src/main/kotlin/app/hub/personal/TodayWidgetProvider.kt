package app.hub.personal

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/// The "Today" widget on the home screen: the next event, money for the month and tasks due today. Ember works
/// the lines out and saves them (see [WidgetPlugin]); this only draws them. Events that have started by the time
/// it draws are skipped, so it stays right between Ember's updates. A task has a circle to tick it off (see
/// [WidgetTicks]); a taller widget shows more of them.
class TodayWidgetProvider : AppWidgetProvider() {
    companion object {
        const val PREFS = "ember_widget"
        const val KEY_TODAY = "today"
        const val ACTION_OPEN = "app.hub.personal.OPEN_FROM_WIDGET"
        const val EXTRA_PAGE = "app.hub.personal.page"

        /// Opens Ember on [page] ("event", "wallet" or "todo", as a notification would), or on Home when null.
        private fun openIntent(context: Context, page: String?, code: Int): PendingIntent {
            val open = Intent(context, MainActivity::class.java).apply {
                if (page != null) {
                    action = ACTION_OPEN
                    putExtra(EXTRA_PAGE, page)
                }
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            return PendingIntent.getActivity(
                context,
                code,
                open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        /// Whether the app lock hid the lines the last time Ember sent them.
        fun locked(context: Context): Boolean = try {
            JSONObject(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_TODAY, null) ?: "")
                .optBoolean("locked", true)
        } catch (_: Throwable) {
            true
        }

        fun updateAll(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, TodayWidgetProvider::class.java))
            render(context, mgr, ids)
        }

        fun render(context: Context, mgr: AppWidgetManager, ids: IntArray) {
            // Each one by itself: they can have different heights.
            for (id in ids) {
                val height = mgr.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
                mgr.updateAppWidget(id, build(context, height))
            }
        }

        /// Rows beside the first task that fit in [height] dp.
        private fun moreRows(height: Int) = ((height - 190) / 34).coerceIn(0, 3)

        private fun build(context: Context, height: Int): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.today_widget)
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_TODAY, null)
            val now = System.currentTimeMillis()
            views.setTextViewText(R.id.widget_day, SimpleDateFormat("EEE d MMM", Locale.UK).format(Date(now)))

            var event = Pair("Calendar", "Open Ember to load your day")
            var money = Pair("Monthly spending", "")
            var tasks = Pair("Tasks", "")
            var due = emptyList<Pair<String, String>>()
            try {
                if (raw != null) {
                    val j = JSONObject(raw)
                    val sameDay = j.optLong("day") == startOfDay(now)
                    val list = j.optJSONArray("events")
                    event = Pair("Calendar", if (j.optBoolean("locked")) "Open Ember to see" else j.optString("free"))
                    if (sameDay && list != null) {
                        for (i in 0 until list.length()) {
                            val e = list.getJSONObject(i)
                            if (e.optLong("at") > now) {
                                event = Pair(e.optString("t"), e.optString("s"))
                                break
                            }
                        }
                    } else if (!sameDay) {
                        event = Pair("Calendar", "Open Ember to load today")
                    }
                    j.optJSONObject("money")?.let { money = Pair(it.optString("t"), it.optString("s")) }
                    j.optJSONObject("tasks")?.let { tasks = Pair(it.optString("t"), it.optString("s")) }
                    if (!sameDay && !j.optBoolean("locked")) tasks = Pair("Tasks", "Open Ember to load today")
                    val todo = j.optJSONArray("todo")
                    if (sameDay && todo != null) {
                        val ticked = WidgetTicks.ticked(context)
                        due = (0 until todo.length()).map { todo.getJSONObject(it) }
                            .map { Pair(it.optString("id"), it.optString("t")) }
                            .filter { it.first !in ticked }
                        tasks = if (due.isEmpty()) Pair("Tasks", "Nothing due today")
                        else Pair(due.first().second, "${due.size} due today")
                    }
                }
            } catch (_: Throwable) {
            }
            views.setTextViewText(R.id.event_title, event.first)
            views.setTextViewText(R.id.event_sub, event.second)
            views.setTextViewText(R.id.money_title, money.first)
            views.setTextViewText(R.id.money_sub, money.second)
            views.setTextViewText(R.id.tasks_title, tasks.first)
            views.setTextViewText(R.id.tasks_sub, tasks.second)

            views.setOnClickPendingIntent(R.id.widget_root, openIntent(context, null, 0))
            views.setOnClickPendingIntent(R.id.row_event, openIntent(context, "event", 1))
            views.setOnClickPendingIntent(R.id.row_money, openIntent(context, "wallet", 2))
            views.setOnClickPendingIntent(R.id.row_tasks, openIntent(context, "todo", 3))

            tick(context, views, R.id.tasks_tick, due.firstOrNull())
            val more = due.drop(1).take(moreRows(height))
            for ((i, ids) in MORE.withIndex()) {
                val task = more.getOrNull(i)
                views.setViewVisibility(ids.row, if (task == null) View.GONE else View.VISIBLE)
                views.setTextViewText(ids.title, task?.second ?: "")
                views.setOnClickPendingIntent(ids.title, openIntent(context, "todo", 3))
                tick(context, views, ids.tick, task)
            }
            // Ticked by mistake: the line under the first task takes it back. "Undo" first, as a long name is cut off.
            val undo = WidgetTicks.undoable(context)?.takeIf { u -> due.none { it.first == u.first } }
            if (undo != null && raw != null && !raw.contains("\"locked\":true")) {
                views.setTextViewText(R.id.tasks_sub, "Undo: ${undo.second}")
                views.setOnClickPendingIntent(R.id.tasks_sub, WidgetTicks.intent(context, undo.first, undo.second, false))
            } else {
                views.setOnClickPendingIntent(R.id.tasks_sub, openIntent(context, "todo", 3))
            }
            return views
        }

        private class More(val row: Int, val title: Int, val tick: Int)

        private val MORE = listOf(
            More(R.id.row_more1, R.id.more1_title, R.id.more1_tick),
            More(R.id.row_more2, R.id.more2_title, R.id.more2_tick),
            More(R.id.row_more3, R.id.more3_title, R.id.more3_tick),
        )

        /// Shows the circle for [task] (its gid and title), or none.
        private fun tick(context: Context, views: RemoteViews, view: Int, task: Pair<String, String>?) {
            views.setViewVisibility(view, if (task == null) View.GONE else View.VISIBLE)
            if (task == null) return
            views.setContentDescription(view, "Mark ${task.second} as done")
            views.setOnClickPendingIntent(view, WidgetTicks.intent(context, task.first, task.second, true))
        }

        private fun startOfDay(ms: Long): Long = Calendar.getInstance().apply {
            timeInMillis = ms
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        render(context, appWidgetManager, appWidgetIds)
    }

    /// Made taller or shorter: show more or fewer tasks.
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        render(context, appWidgetManager, intArrayOf(appWidgetId))
    }
}

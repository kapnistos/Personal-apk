package app.hub.personal

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/// The "Today" widget on the home screen: the next event, money for the month and tasks due today. Ember works
/// the lines out and saves them (see [WidgetPlugin]); this only draws them. Events that have started by the time
/// it draws are skipped, so it stays right between Ember's updates.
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

        fun updateAll(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, TodayWidgetProvider::class.java))
            if (ids.isNotEmpty()) render(context, mgr, ids)
        }

        fun render(context: Context, mgr: AppWidgetManager, ids: IntArray) {
            val views = RemoteViews(context.packageName, R.layout.today_widget)
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_TODAY, null)
            val now = System.currentTimeMillis()
            views.setTextViewText(R.id.widget_day, SimpleDateFormat("EEE d MMM", Locale.UK).format(Date(now)))

            var event = Pair("Calendar", "Open Ember to load your day")
            var money = Pair("Monthly spending", "")
            var tasks = Pair("Tasks", "")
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
            for (id in ids) mgr.updateAppWidget(id, views)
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
}

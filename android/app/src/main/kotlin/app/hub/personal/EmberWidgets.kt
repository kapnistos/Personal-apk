package app.hub.personal

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/// All of Ember's widgets on the home screen.
object EmberWidgets {
    /// Draws again those that show what is in Ember. The ones with only buttons never change.
    fun updateAll(context: Context) {
        TodayWidgetProvider.updateAll(context)
        ShoppingWidgetProvider().updateAll(context)
        HabitsWidgetProvider().updateAll(context)
        SpendWidgetProvider().updateAll(context)
        BillsWidgetProvider().updateAll(context)
        NoteWidgetProvider().updateAll(context)
        AgendaWidgetProvider().updateAll(context)
    }
}

/// A widget that fits what it shows to its size.
abstract class SizedWidgetProvider : AppWidgetProvider() {
    /// Draws it for [width] by [height] dp.
    protected abstract fun build(context: Context, width: Float, height: Float): RemoteViews

    protected open fun render(context: Context, mgr: AppWidgetManager, ids: IntArray) {
        for (id in ids) {
            val o = mgr.getAppWidgetOptions(id)
            @Suppress("DEPRECATION")
            val sizes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                o.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES).orEmpty().distinct()
            } else {
                emptyList()
            }
            val views = if (sizes.isNotEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Upright and on its side: the phone picks the one that fits.
                RemoteViews(sizes.take(8).associateWith { build(context, it.width, it.height) })
            } else {
                val wide = context.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
                val w = if (wide) AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH else AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH
                val h = if (wide) AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT else AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT
                build(context, o.getInt(w).toFloat(), o.getInt(h).toFloat())
            }
            mgr.updateAppWidget(id, views)
        }
    }

    /// How many dp text of [sp] takes with the phone's text size.
    protected fun textDp(context: Context, sp: Float): Float {
        val m = context.resources.displayMetrics
        return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, m) / m.density
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) =
        render(context, appWidgetManager, appWidgetIds)

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) = render(context, appWidgetManager, intArrayOf(appWidgetId))
}

/// A widget that shows what is in Ember. Ember works the lines out and saves them with those of the Today widget (see
/// [WidgetPlugin]); this only draws them. With the app lock on Ember sends no lines, and there is nothing to show.
abstract class LiveWidgetProvider : SizedWidgetProvider() {
    companion object {
        private const val ACTION_REDRAW = "app.hub.personal.REDRAW_WIDGET"

        /// The next midnight after [now].
        fun tomorrow(now: Long): Long = Calendar.getInstance().apply {
            timeInMillis = now
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            add(Calendar.DAY_OF_MONTH, 1)
        }.timeInMillis
    }

    /// Ember's lines when [key] is in them; otherwise null, and the words to show instead.
    protected fun lines(context: Context, key: String): Pair<JSONObject?, String> {
        val lines = try {
            context.getSharedPreferences(TodayWidgetProvider.PREFS, Context.MODE_PRIVATE)
                .getString(TodayWidgetProvider.KEY_TODAY, null)?.let { JSONObject(it) }
        } catch (_: Throwable) {
            null
        }
        return when {
            lines == null -> Pair(null, "Open Ember to load this")
            lines.optBoolean("locked", true) -> Pair(null, "Open Ember to see")
            // Sent by an Ember from before this widget.
            !lines.has(key) -> Pair(null, "Open Ember to load this")
            else -> Pair(lines, "")
        }
    }

    /// When it has to be drawn again although nothing changed, or null.
    protected abstract fun nextChange(context: Context, now: Long): Long?

    fun updateAll(context: Context) {
        val mgr = AppWidgetManager.getInstance(context) ?: return
        render(context, mgr, mgr.getAppWidgetIds(ComponentName(context, javaClass)))
    }

    override fun render(context: Context, mgr: AppWidgetManager, ids: IntArray) {
        if (ids.isEmpty()) return
        super.render(context, mgr, ids)
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        val redraw = PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, javaClass).setAction(ACTION_REDRAW),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val at = nextChange(context, System.currentTimeMillis()) ?: return alarms.cancel(redraw)
        try {
            // Does not wake the phone: nobody sees the widget while it sleeps.
            alarms.setWindow(AlarmManager.RTC, at + 1000, 10 * 60 * 1000L, redraw)
        } catch (_: Exception) {
            // Ember draws it again when it next runs.
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_REDRAW) updateAll(context) else super.onReceive(context, intent)
    }

    /// The last widget of this kind was taken off the home screen.
    override fun onDisabled(context: Context) {
        val redraw = PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, javaClass).setAction(ACTION_REDRAW),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        ) ?: return
        context.getSystemService(AlarmManager::class.java)?.cancel(redraw)
    }
}

/// A list to tick off on the home screen: a title, how much there is to do, and as many rows as fit. A tapped circle goes
/// through [WidgetTicks].
abstract class ListWidgetProvider : LiveWidgetProvider() {
    protected class Row(val gid: String, val title: String, val sub: String, val done: Boolean)

    /// What the widget says: the [rows], the line at the top right, and the one in place of rows when there are none.
    protected class Shown(
        val rows: List<Row>,
        val status: String,
        val note: String,
        val undo: PendingIntent? = null,
    )

    /// What a tick here is about, see [WidgetTicks].
    protected abstract val of: String
    protected abstract val title: String

    /// The page a tap opens, and the code of that intent.
    protected abstract val page: String
    protected abstract val code: Int

    /// Reads Ember's [lines], which are not locked and were sent at least once.
    protected abstract fun read(context: Context, lines: JSONObject): Shown

    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val (lines, missing) = lines(context, of)
        val shown = try {
            if (lines == null) Shown(emptyList(), "", missing) else read(context, lines)
        } catch (_: Throwable) {
            Shown(emptyList(), "", "Open Ember to load this")
        }

        val views = RemoteViews(context.packageName, R.layout.list_widget)
        val open = TodayWidgetProvider.openIntent(context, page, code)
        views.setOnClickPendingIntent(R.id.list_root, open)
        views.setTextViewText(R.id.list_title, title)
        views.setTextViewText(R.id.list_status, shown.status)
        views.setOnClickPendingIntent(R.id.list_status, shown.undo ?: open)
        views.setTextViewText(R.id.list_note, shown.note)
        views.setViewVisibility(R.id.list_note, if (shown.rows.isEmpty()) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.list_rows, if (shown.rows.isEmpty()) View.GONE else View.VISIBLE)
        views.removeAllViews(R.id.list_rows)

        // As in res/layout/list_widget.xml and list_widget_row.xml: the edges, the top line, and rows of 40 dp or more.
        val room = height - 20 - maxOf(32f, textDp(context, 13f) * 1.4f)
        val fits = (room / maxOf(40f, textDp(context, 14f) * 1.4f + 8)).toInt().coerceIn(1, 20)
        // What is still to do first when not all of it fits.
        val rows = if (shown.rows.size > fits) shown.rows.sortedBy { it.done } else shown.rows
        val narrow = width < 170
        for (r in rows.take(fits)) {
            val row = RemoteViews(context.packageName, R.layout.list_widget_row)
            row.setTextViewText(R.id.row_title, r.title)
            row.setTextViewText(R.id.row_sub, r.sub)
            row.setViewVisibility(R.id.row_sub, if (r.sub.isEmpty() || narrow) View.GONE else View.VISIBLE)
            row.setImageViewResource(R.id.row_tick, if (r.done) R.drawable.ic_widget_done else R.drawable.ic_widget_tick)
            row.setContentDescription(R.id.row_tick, if (r.done) "${r.title} is done. Undo" else "Mark ${r.title} as done")
            row.setOnClickPendingIntent(R.id.row_title, open)
            row.setOnClickPendingIntent(R.id.row_tick, tick(context, r))
            views.addView(R.id.list_rows, row)
        }
        return views
    }

    protected open fun tick(context: Context, row: Row): PendingIntent =
        WidgetTicks.intent(context, row.gid, row.title, !row.done, of)
}

/// "Shopping": what is still to buy. A ticked thing leaves the list; the line at the top takes it back for half an hour.
class ShoppingWidgetProvider : ListWidgetProvider() {
    override val of = WidgetTicks.SHOPPING
    override val title = "Shopping"
    override val page = "shopping"
    override val code = 4

    override fun read(context: Context, lines: JSONObject): Shown {
        val ticked = WidgetTicks.ticked(context)
        val list = lines.getJSONArray(of)
        val all = (0 until list.length()).map { list.getJSONObject(it) }
        val rows = all.filter { it.optString("id") !in ticked }
            .map { Row(it.optString("id"), it.optString("t"), it.optString("s"), false) }
        // Ember sends only the first ones of a very long list, and how many there are.
        val left = lines.optInt("shoppingCount", all.size) - (all.size - rows.size)
        val undo = WidgetTicks.undoable(context, of)?.takeIf { u -> rows.none { it.gid == u.first } }
        return Shown(
            rows,
            // "Undo" first, as a long name is cut off.
            if (undo != null) "Undo: ${undo.second}" else if (left > 0) "$left to buy" else "",
            if (left > 0) "Open Ember to see the rest" else "Nothing to buy",
            undo?.let { WidgetTicks.intent(context, it.first, it.second, false, of) },
        )
    }

    /// Undo runs out.
    override fun nextChange(context: Context, now: Long) = WidgetTicks.undoUntil(context, of)?.takeIf { it > now }
}

/// "Habits": today's, each with a circle to tick and to take back.
class HabitsWidgetProvider : ListWidgetProvider() {
    override val of = WidgetTicks.HABIT
    override val title = "Habits"
    override val page = "habit"
    override val code = 5

    private fun day(at: Long) = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date(at))

    override fun read(context: Context, lines: JSONObject): Shown {
        val now = Calendar.getInstance()
        val today = day(now.timeInMillis)
        // Monday first, as Ember keeps them.
        val weekday = (now.get(Calendar.DAY_OF_WEEK) + 5) % 7
        val ticks = WidgetTicks.habits(context, today)
        val list = lines.getJSONArray(of)
        val rows = (0 until list.length()).map { list.getJSONObject(it) }
            .filter { it.optString("w").let { w -> w.length != 7 || w[weekday] == '1' } }
            .map {
                val gid = it.optString("id")
                // Ticked here or on its reminder, the last one of the two; otherwise as Ember knew it, on that day.
                val here = ticks.entries.lastOrNull { t -> t.key == gid || t.key == "#${it.optInt("n")}" }?.value
                Row(gid, it.optString("t"), "", here ?: (it.optBoolean("done") && lines.optString("date") == today))
            }
        return Shown(
            rows,
            if (rows.isEmpty()) "" else "${rows.count { it.done }} of ${rows.size}",
            if (list.length() == 0) "No habits yet" else "None today",
        )
    }

    /// For the day it shows, also when it is tapped just after midnight.
    override fun tick(context: Context, row: Row): PendingIntent =
        WidgetTicks.intent(context, row.gid, row.title, !row.done, of, day(System.currentTimeMillis()))

    /// Tomorrow has habits of its own.
    override fun nextChange(context: Context, now: Long): Long = tomorrow(now)
}

/// A small bar: talk to Ember, a new task, a new note. It shows nothing of what is in Ember.
class TalkWidgetProvider : SizedWidgetProvider() {
    private class Button(val cell: Int, val label: Int, val long: String, val short: String, val share: Float)

    private val buttons = listOf(
        Button(R.id.bar_talk, R.id.bar_talk_label, "Talk to Ember", "Talk", 1.4f),
        Button(R.id.bar_task, R.id.bar_task_label, "New task", "Task", 1f),
        Button(R.id.bar_note, R.id.bar_note_label, "New note", "Note", 1f),
    )

    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.talk_widget)
        // An average letter is a bit over half as wide as the text is high; the icon and the edges take 44 dp.
        fun fits(label: (Button) -> String) = buttons.all {
            textDp(context, 13f) * 0.58f * label(it).length + 44 <= (width - 12) * it.share / 3.4f
        }
        val label: ((Button) -> String)? = when {
            fits { it.long } -> { b -> b.long }
            fits { it.short } -> { b -> b.short }
            else -> null
        }
        for (b in buttons) {
            views.setViewVisibility(b.label, if (label == null) View.GONE else View.VISIBLE)
            views.setTextViewText(b.label, label?.invoke(b) ?: "")
            views.setContentDescription(b.cell, b.long)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val talk = Intent(context, TalkActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        views.setOnClickPendingIntent(R.id.bar_talk, PendingIntent.getActivity(context, 0, talk, flags))
        for ((i, what) in listOf(QuickPlugin.TASK, QuickPlugin.NOTE).withIndex()) {
            // Codes of their own: the tile "Add task" has 0, and Android does not tell them apart by what they open.
            val open = PendingIntent.getActivity(context, 10 + i, QuickPlugin.open(context, what), flags)
            views.setOnClickPendingIntent(if (i == 0) R.id.bar_task else R.id.bar_note, open)
        }
        return views
    }
}

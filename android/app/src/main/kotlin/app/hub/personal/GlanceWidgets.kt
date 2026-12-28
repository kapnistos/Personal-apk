package app.hub.personal

import android.app.PendingIntent
import android.content.Context
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// The home screen widgets that are only looked at: what is left to spend, payments, a note and the week. Ember works them
// out in lib/shell/glance_widgets.dart. And "Quick add", which has only buttons.

/// Days as Ember sends them, "2026-12-28", which sort as text.
private object Day {
    fun of(at: Long): String = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date(at))

    fun plus(at: Long, days: Int): String =
        of(Calendar.getInstance().apply { timeInMillis = at; add(Calendar.DAY_OF_MONTH, days) }.timeInMillis)

    /// "Today", "Tomorrow", or the date.
    fun name(day: String, now: Long): String = when (day) {
        of(now) -> "Today"
        plus(now, 1) -> "Tomorrow"
        else -> try {
            SimpleDateFormat("EEE d MMM", Locale.UK).format(SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).parse(day)!!)
        } catch (_: Throwable) {
            day
        }
    }
}

/// "Left to spend": of this month's target, with the bills still to come taken off, or what was spent without a target.
class SpendWidgetProvider : LiveWidgetProvider() {
    private class Line(val view: Int, val text: String, val high: Float)

    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.spend_widget)
        views.setOnClickPendingIntent(R.id.glance_root, TodayWidgetProvider.openIntent(context, "wallet", 2))
        val now = System.currentTimeMillis()
        val (lines, missing) = lines(context, "spend")
        val spend = lines?.optJSONObject("spend")
        val day = spend?.optString("day").orEmpty()
        // Another month has a target of its own to spend.
        val old = day.take(7) != Day.of(now).take(7)
        val shown = spend != null && !old
        views.setTextViewText(R.id.spend_title, if (shown && !spend!!.has("used")) "This month" else "Left to spend")
        views.setViewVisibility(R.id.spend_big, if (shown) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.spend_big, if (shown) spend!!.optString("big") else "")
        views.setTextViewText(
            R.id.spend_sub,
            if (shown) spend!!.optString("sub") else missing.ifEmpty { "Open Ember to load this month" },
        )

        // What else fits, the most useful first. As in res/layout/spend_widget.xml: the edges, the title, the amount.
        val small = textDp(context, 12.5f) * 1.4f
        val head = maxOf(32f, textDp(context, 13f) * 1.4f)
        var room = height - 20 - head - textDp(context, 26f) * 1.2f - small
        // One row high: the line under the amount says what it is, so the title makes room for it.
        val short = room < 0
        if (short) room += head
        views.setViewVisibility(R.id.spend_title, if (short) View.GONE else View.VISIBLE)
        val hint = when {
            !shown -> ""
            // Spent since then, maybe, on another phone or not yet typed in.
            day != Day.of(now) -> "As of ${Day.name(day, now)}"
            else -> spend!!.optString("hint")
        }
        val warn = shown && spend!!.optBoolean("warn") && day == Day.of(now)
        val more = listOf(
            Line(R.id.spend_bar, if (shown && spend!!.has("used")) "bar" else "", 20f),
            Line(R.id.spend_today, if (shown && day == Day.of(now) && !spend!!.isNull("today")) spend.optString("today") else "", small),
            Line(if (warn) R.id.spend_warn else R.id.spend_hint, hint, small),
        )
        for (view in listOf(R.id.spend_bar, R.id.spend_today, R.id.spend_hint, R.id.spend_warn)) {
            views.setViewVisibility(view, View.GONE)
        }
        for (line in more) {
            if (line.text.isEmpty()) continue
            if (line.high > room) break
            room -= line.high
            views.setViewVisibility(line.view, View.VISIBLE)
            if (line.view != R.id.spend_bar) views.setTextViewText(line.view, line.text)
        }
        if (shown) views.setProgressBar(R.id.spend_bar, 100, spend!!.optInt("used"), false)
        return views
    }

    /// Tomorrow has another amount a day.
    override fun nextChange(context: Context, now: Long): Long = tomorrow(now)
}

/// Lines with a day before them, as many as fit.
abstract class RowsWidgetProvider : LiveWidgetProvider() {
    /// One line: its [day] ("2026-12-28"), and the [color] of its calendar if it has one.
    protected class Row(val day: String, val title: String, val right: String, val color: Int?)

    /// The [rows], the line at the top right, and the one in place of rows when there are none.
    protected class Shown(val rows: List<Row>, val status: String, val note: String)

    protected abstract val key: String
    protected abstract val title: String

    /// Whether a day is named only on its first line.
    protected abstract val byDay: Boolean

    protected abstract fun read(lines: JSONObject, now: Long): Shown

    /// Opens what the widget is about.
    protected abstract fun open(context: Context): PendingIntent

    /// Opens what [row] is about.
    protected open fun open(context: Context, row: Row): PendingIntent = open(context)

    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val now = System.currentTimeMillis()
        val (lines, missing) = lines(context, key)
        val shown = try {
            if (lines == null) Shown(emptyList(), "", missing) else read(lines, now)
        } catch (_: Throwable) {
            Shown(emptyList(), "", "Open Ember to load this")
        }
        val views = RemoteViews(context.packageName, R.layout.glance_list_widget)
        views.setOnClickPendingIntent(R.id.glance_root, open(context))
        views.setTextViewText(R.id.glance_title, title)
        views.setTextViewText(R.id.glance_note, shown.note)
        views.setViewVisibility(R.id.glance_note, if (shown.rows.isEmpty()) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.glance_rows, if (shown.rows.isEmpty()) View.GONE else View.VISIBLE)
        views.removeAllViews(R.id.glance_rows)

        // As in res/layout/glance_list_widget.xml and glance_row.xml: the edges, the top line, and rows of 34 dp or more.
        val room = height - 20 - maxOf(32f, textDp(context, 13f) * 1.4f)
        val fits = (room / maxOf(34f, textDp(context, 14f) * 1.4f)).toInt().coerceIn(1, 20)
        val hidden = shown.rows.size - fits
        views.setTextViewText(
            R.id.glance_status,
            if (hidden > 0 && byDay) "$hidden more" else shown.status,
        )
        var before = ""
        for (r in shown.rows.take(fits)) {
            val row = RemoteViews(context.packageName, R.layout.glance_row)
            val name = Day.name(r.day, now)
            row.setTextViewText(R.id.glance_day, if (byDay && r.day == before) "" else name)
            before = r.day
            row.setViewVisibility(R.id.glance_stripe, if (r.color == null) View.GONE else View.VISIBLE)
            if (r.color != null) row.setInt(R.id.glance_stripe, "setColorFilter", r.color)
            row.setTextViewText(R.id.glance_name, r.title)
            row.setTextViewText(R.id.glance_right, r.right)
            row.setContentDescription(R.id.glance_row, "$name, ${r.title}, ${r.right}")
            row.setOnClickPendingIntent(R.id.glance_row, open(context, r))
            views.addView(R.id.glance_rows, row)
        }
        return views
    }

    protected fun rows(list: org.json.JSONArray): List<JSONObject> = (0 until list.length()).map { list.getJSONObject(it) }
}

/// "Upcoming payments": bills and subscriptions of the next 30 days.
class BillsWidgetProvider : RowsWidgetProvider() {
    override val key = "bills"
    override val title = "Upcoming payments"
    override val byDay = false

    override fun open(context: Context) = TodayWidgetProvider.openIntent(context, "bills", 7)

    override fun read(lines: JSONObject, now: Long): Shown {
        val bills = lines.getJSONObject(key)
        val today = Day.of(now)
        val built = bills.optString("day")
        // Older than the days it knows.
        if (built < Day.plus(now, -30)) return Shown(emptyList(), "", "Open Ember to load this")
        val rows = rows(bills.getJSONArray("rows")).filter { it.optString("day") >= today }
            .map { Row(it.optString("day"), it.optString("t"), it.optString("s"), null) }
        return Shown(
            rows,
            // The sum was made for the day Ember sent it.
            if (built == today) bills.optString("sum") else "",
            if (built == today) "Nothing to pay in the next 30 days" else "Open Ember to load what is next",
        )
    }

    /// What was due today is behind us.
    override fun nextChange(context: Context, now: Long): Long = tomorrow(now)
}

/// "Agenda": the events of the next 7 days. One that is over leaves it.
class AgendaWidgetProvider : RowsWidgetProvider() {
    override val key = "agenda"
    override val title = "Agenda"
    override val byDay = true

    override fun open(context: Context) = TodayWidgetProvider.openIntent(context, "event", 1)

    /// The calendar on that day. A code for each day of the year: Android does not tell them apart by the page.
    override fun open(context: Context, row: Row): PendingIntent =
        TodayWidgetProvider.openIntent(context, "day:${row.day}", 1000 + row.day.drop(5).filter { it.isDigit() }.toInt())

    override fun read(lines: JSONObject, now: Long): Shown {
        // Ember sends two weeks, so for a week after that the widget is right by itself.
        if (lines.optString("date") < Day.plus(now, -7)) return Shown(emptyList(), "", "Open Ember to load this week")
        val end = Day.plus(now, 7)
        val rows = rows(lines.getJSONArray(key)).filter { it.optLong("end") > now && it.optString("day") < end }
            .map { Row(it.optString("day"), it.optString("t"), it.optString("s"), it.optInt("c")) }
        return Shown(
            rows,
            SimpleDateFormat("EEE d MMM", Locale.UK).format(Date(now)),
            "Nothing planned in the next 7 days",
        )
    }

    /// An event ends, or the day does.
    override fun nextChange(context: Context, now: Long): Long {
        val ends = try {
            lines(context, key).first?.getJSONArray(key)?.let { rows(it) }.orEmpty().map { it.optLong("end") }
        } catch (_: Throwable) {
            emptyList()
        }
        return (ends.filter { it > now } + tomorrow(now)).min()
    }
}

/// "Pinned note": the note that is pinned in Ember; with more than one, the one edited last.
class NoteWidgetProvider : LiveWidgetProvider() {
    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val (lines, missing) = lines(context, "note")
        val note = lines?.optJSONObject("note")
        val id = note?.optInt("id", -1) ?: -1
        val views = RemoteViews(context.packageName, R.layout.note_widget)
        views.setTextViewText(R.id.note_title, if (id >= 0) note!!.optString("t") else "Pinned note")
        views.setTextViewText(
            R.id.note_body,
            if (id >= 0) note!!.optString("b") else missing.ifEmpty { "Pin a note in Ember to see it here" },
        )
        // As in res/layout/note_widget.xml: whole lines only, and "…" on the last one when there is more.
        val room = height - 20 - maxOf(32f, textDp(context, 13f) * 1.4f)
        views.setInt(R.id.note_body, "setMaxLines", (room / (textDp(context, 14f) * 1.32f)).toInt().coerceIn(1, 60))
        views.setOnClickPendingIntent(
            R.id.glance_root,
            TodayWidgetProvider.openIntent(context, if (id >= 0) "note:$id" else "note", 6),
        )
        return views
    }

    /// Only an edit changes it.
    override fun nextChange(context: Context, now: Long): Long? = null
}

/// "Quick add": a new task, note, expense or event. It shows nothing of what is in Ember.
class QuickAddWidgetProvider : SizedWidgetProvider() {
    private class Button(val cell: Int, val label: Int, val what: String, val code: Int)

    /// 10 and 11 are the same as on the bar of [TalkWidgetProvider].
    private val buttons = listOf(
        Button(R.id.quick_task, R.id.quick_task_label, QuickPlugin.TASK, 10),
        Button(R.id.quick_note, R.id.quick_note_label, QuickPlugin.NOTE, 11),
        Button(R.id.quick_expense, R.id.quick_expense_label, QuickPlugin.EXPENSE, 12),
        Button(R.id.quick_event, R.id.quick_event_label, QuickPlugin.EVENT, 13),
    )

    override fun build(context: Context, width: Float, height: Float): RemoteViews {
        val square = width < 240 && height >= 100
        val views = RemoteViews(context.packageName, if (square) R.layout.quick_widget_square else R.layout.quick_widget)
        // The icon, the space under it and the word; "Expense" is the longest.
        val cellHigh = (height - 12) / (if (square) 2 else 1)
        val cellWide = (width - 12) / (if (square) 2 else 4)
        val words = cellHigh >= 28 + textDp(context, 12.5f) * 1.4f && cellWide >= textDp(context, 12.5f) * 0.6f * 7
        for (b in buttons) {
            views.setViewVisibility(b.label, if (words) View.VISIBLE else View.GONE)
            val open = PendingIntent.getActivity(
                context,
                b.code,
                QuickPlugin.open(context, b.what),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(b.cell, open)
        }
        return views
    }
}

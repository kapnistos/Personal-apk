package app.hub.personal

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject

/// What was ticked off on the home screen: tasks, shopping and habits. A widget never touches Ember's database: a tick is
/// kept here until Ember takes it, at once when it runs and otherwise the next time it opens. Meanwhile the widget leaves
/// ticked tasks and shopping out, and shows the habit as done.
object WidgetTicks {
    /// What a tick is about ("of"). One without it is a task.
    const val TODO = "todo"
    const val SHOPPING = "shopping"
    const val HABIT = "habit"

    private const val KEY_TICKS = "ticks"
    private const val KEY_LAST = "last_tick"

    /// How long the widget offers to undo the last tick.
    private const val UNDO_MS = 30 * 60 * 1000L

    private fun prefs(context: Context) =
        context.getSharedPreferences(TodayWidgetProvider.PREFS, Context.MODE_PRIVATE)

    /// Up to when Ember was given the ticks, in this run. It may be doing them right now.
    private var taken = 0L

    /// Gives Ember what is waiting. It says "ticksDone" once it did them ([clear]).
    @Synchronized
    fun take(context: Context): String {
        val all = waiting(context)
        for (i in 0 until all.length()) taken = maxOf(taken, all.getJSONObject(i).optLong("at"))
        return all.toString()
    }

    /// What Ember still has to do, oldest first: [{"gid", "done", "at"}] from a widget, with "of" for shopping and habits
    /// and "day" for habits, and from a reminder "todo" or "habit" and "day" in place of the gid, with "done" or "snooze"
    /// (the time it rings again).
    @Synchronized
    fun waiting(context: Context): JSONArray = try {
        JSONArray(prefs(context).getString(KEY_TICKS, "[]"))
    } catch (_: Throwable) {
        JSONArray()
    }

    /// The tasks and shopping that are ticked here but not yet in Ember.
    fun ticked(context: Context): Set<String> {
        val out = mutableSetOf<String>()
        val all = waiting(context)
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            if (!t.has("gid") || t.optString("of") == HABIT) continue
            if (t.optBoolean("done")) out.add(t.optString("gid")) else out.remove(t.optString("gid"))
        }
        return out
    }

    /// The habits ticked (true) or taken back (false) for [day] but not yet in Ember: by gid from the widget, and by
    /// "#" and the number Ember knows it by from a reminder.
    fun habits(context: Context, day: String): Map<String, Boolean> {
        val out = mutableMapOf<String, Boolean>()
        val all = waiting(context)
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            if (t.optString("day") != day || !t.has("done")) continue
            val key = if (t.has("gid")) t.optString("gid") else "#${t.optInt("habit")}"
            // In order, so that the last one counts, whichever way it came.
            out.remove(key)
            out[key] = t.optBoolean("done")
        }
        return out
    }

    /// Adds what was answered on a reminder ([about]: "todo" or "habit", with "done" or "snooze"). A task the widget
    /// shows goes in as a tick there, so it leaves the widget at once and can be undone.
    @Synchronized
    fun answer(context: Context, about: JSONObject, at: Long) {
        val task = if (about.has("todo") && about.optBoolean("done")) shown(context, about.optInt("todo")) else null
        if (task != null) return add(context, task.first, task.second, true)
        val next = waiting(context).put(about.put("at", at))
        prefs(context).edit().putString(KEY_TICKS, next.toString()).apply()
    }

    /// The gid and title of the task Ember knows as [id], when it is among the lines of the widget.
    private fun shown(context: Context, id: Int): Pair<String, String>? = try {
        val lines = JSONObject(prefs(context).getString(TodayWidgetProvider.KEY_TODAY, null) ?: "{}")
        val todo = lines.optJSONArray("todo") ?: JSONArray()
        (0 until todo.length()).map { todo.getJSONObject(it) }.firstOrNull { it.optInt("n", -1) == id }
            ?.let { Pair(it.getString("id"), it.optString("t")) }
    } catch (_: Throwable) {
        null
    }

    /// Whether the task Ember knows as [id] was ticked off here.
    fun tickedTodo(context: Context, id: Int?): Boolean {
        val gid = shown(context, id ?: return false)?.first ?: return false
        return gid in ticked(context)
    }

    /// Adds a tick (or with [done] false takes one back) and remembers it for Undo. [day] is the day a habit is for.
    @Synchronized
    fun add(context: Context, gid: String, title: String, done: Boolean, of: String = TODO, day: String = "") {
        val now = System.currentTimeMillis()
        val all = waiting(context)
        val next = JSONArray()
        var unseen = false
        // Always later than what is there, also when the clock was set back: Ember forgets ticks by their time.
        var at = maxOf(now, taken + 1)
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            at = maxOf(at, t.optLong("at") + 1)
            if (t.optString("gid") != gid || t.optString("day") != day) {
                next.put(t)
            } else if (t.optLong("at") > taken) {
                unseen = true
            }
        }
        // Ticked and unticked before Ember saw either: nothing to do. A habit has more than one way to be ticked, so its
        // last word is always passed on.
        if (done || !unseen || of == HABIT) {
            val tick = JSONObject().put("gid", gid).put("done", done).put("at", at)
            if (of != TODO) tick.put("of", of)
            if (day.isNotEmpty()) tick.put("day", day)
            next.put(tick)
        }
        val edit = prefs(context).edit().putString(KEY_TICKS, next.toString())
        if (of != HABIT) {
            val last = if (done) JSONObject().put("gid", gid).put("title", title).put("at", now).toString() else null
            edit.putString(lastKey(of), last)
        }
        edit.apply()
    }

    private fun lastKey(of: String) = if (of == TODO) KEY_LAST else "${KEY_LAST}_$of"

    /// Ember did everything up to [at].
    @Synchronized
    fun clear(context: Context, at: Long) {
        val all = waiting(context)
        val next = JSONArray()
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            if (t.optLong("at") > at) next.put(t)
        }
        prefs(context).edit().putString(KEY_TICKS, next.toString()).apply()
    }

    /// The task (or shopping) that was ticked just now, to offer Undo: its gid and title.
    fun undoable(context: Context, of: String = TODO): Pair<String, String>? = try {
        val j = JSONObject(prefs(context).getString(lastKey(of), null) ?: "{}")
        if (System.currentTimeMillis() - j.optLong("at") > UNDO_MS) null
        else Pair(j.getString("gid"), j.optString("title"))
    } catch (_: Throwable) {
        null
    }

    /// When that offer ends, or null when nothing was ticked.
    fun undoUntil(context: Context, of: String = TODO): Long? = try {
        prefs(context).getString(lastKey(of), null)?.let { JSONObject(it).getLong("at") + UNDO_MS }
    } catch (_: Throwable) {
        null
    }

    fun intent(
        context: Context,
        gid: String,
        title: String,
        done: Boolean,
        of: String = TODO,
        day: String = "",
    ): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, WidgetTickReceiver::class.java)
                // Makes every task's intent its own: Android tells them apart by this, not by their extras.
                .setData(Uri.fromParts("ember-widget", "$of/$gid/$day/$done", null))
                .putExtra("gid", gid)
                .putExtra("title", title)
                .putExtra("done", done)
                .putExtra("of", of)
                .putExtra("day", day),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
}

/// A tapped circle (or Undo) on a widget. Not exported: only Ember's own widgets reach it.
class WidgetTickReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val gid = intent.getStringExtra("gid") ?: return
        WidgetTicks.add(
            context,
            gid,
            intent.getStringExtra("title") ?: "",
            intent.getBooleanExtra("done", true),
            intent.getStringExtra("of") ?: WidgetTicks.TODO,
            intent.getStringExtra("day") ?: "",
        )
        EmberWidgets.updateAll(context)
        WidgetPlugin.live?.onTick()
    }
}

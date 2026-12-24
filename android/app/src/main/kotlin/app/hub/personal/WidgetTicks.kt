package app.hub.personal

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject

/// Tasks ticked off on the home screen. The widget never touches Ember's database: a tick is kept here until Ember
/// takes it, at once when it runs and otherwise the next time it opens. The widget leaves ticked tasks out meanwhile.
object WidgetTicks {
    private const val KEY_TICKS = "ticks"
    private const val KEY_LAST = "last_tick"

    /// How long the widget offers to undo the last tick.
    private const val UNDO_MS = 30 * 60 * 1000L

    private fun prefs(context: Context) =
        context.getSharedPreferences(TodayWidgetProvider.PREFS, Context.MODE_PRIVATE)

    /// What Ember still has to do, oldest first: [{"gid", "done", "at"}] from the widget, and from a reminder "todo" or
    /// "habit" and "day" in place of the gid, with "done" or "snooze" (the time it rings again).
    @Synchronized
    fun waiting(context: Context): JSONArray = try {
        JSONArray(prefs(context).getString(KEY_TICKS, "[]"))
    } catch (_: Throwable) {
        JSONArray()
    }

    /// The tasks that are ticked here but not yet in Ember.
    fun ticked(context: Context): Set<String> {
        val out = mutableSetOf<String>()
        val all = waiting(context)
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            if (!t.has("gid")) continue
            if (t.optBoolean("done")) out.add(t.optString("gid")) else out.remove(t.optString("gid"))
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

    /// Adds a tick (or with [done] false takes one back) and remembers it for Undo.
    @Synchronized
    fun add(context: Context, gid: String, title: String, done: Boolean) {
        val at = System.currentTimeMillis()
        val all = waiting(context)
        val next = JSONArray()
        var taken = false
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            // Ticked and unticked before Ember saw either: nothing to do.
            if (t.optString("gid") == gid) taken = true else next.put(t)
        }
        if (done || !taken) next.put(JSONObject().put("gid", gid).put("done", done).put("at", at))
        val last = if (done) JSONObject().put("gid", gid).put("title", title).put("at", at).toString() else null
        prefs(context).edit().putString(KEY_TICKS, next.toString()).putString(KEY_LAST, last).apply()
    }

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

    /// The task that was ticked just now, to offer Undo: its gid and title.
    fun undoable(context: Context): Pair<String, String>? = try {
        val j = JSONObject(prefs(context).getString(KEY_LAST, null) ?: "{}")
        if (System.currentTimeMillis() - j.optLong("at") > UNDO_MS) null
        else Pair(j.getString("gid"), j.optString("title"))
    } catch (_: Throwable) {
        null
    }

    /// When that offer ends, or null when nothing was ticked.
    fun undoUntil(context: Context): Long? = try {
        prefs(context).getString(KEY_LAST, null)?.let { JSONObject(it).getLong("at") + UNDO_MS }
    } catch (_: Throwable) {
        null
    }

    fun intent(context: Context, gid: String, title: String, done: Boolean): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, WidgetTickReceiver::class.java)
                // Makes every task's intent its own: Android tells them apart by this, not by their extras.
                .setData(Uri.fromParts("ember-widget", "$gid/$done", null))
                .putExtra("gid", gid)
                .putExtra("title", title)
                .putExtra("done", done),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
}

/// A tapped circle (or Undo) on the widget. Not exported: only Ember's own widget reaches it.
class WidgetTickReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val gid = intent.getStringExtra("gid") ?: return
        WidgetTicks.add(context, gid, intent.getStringExtra("title") ?: "", intent.getBooleanExtra("done", true))
        TodayWidgetProvider.updateAll(context)
        WidgetPlugin.live?.onTick()
    }
}

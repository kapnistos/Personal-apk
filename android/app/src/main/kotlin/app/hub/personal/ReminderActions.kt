package app.hub.personal

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.core.app.AppComponentFactory
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject

/// Done and Snooze on a task or habit reminder, without opening Ember. The notifications plugin would start a second
/// Flutter to answer them; [EmberComponentFactory] puts [ReminderActionReceiver] in the place of its receiver. Nothing
/// here touches the database: what was tapped waits in [WidgetTicks] until Ember takes it.
object ReminderActions {
    /// The notifications plugin's receiver, as its buttons name it.
    const val PLUGIN_RECEIVER = "com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver"
    const val TAPPED = "$PLUGIN_RECEIVER.ACTION_TAPPED"

    const val SNOOZE_MS = 10 * 60 * 1000L

    /// Whether Android uses the factory (Android 9 and later). Until it does, Ember leaves the buttons opening it.
    @Volatile
    var ready = false

    fun manager(context: Context): NotificationManager = context.getSystemService(NotificationManager::class.java)
}

@Keep
@RequiresApi(Build.VERSION_CODES.P)
class EmberComponentFactory : AppComponentFactory() {
    init {
        ReminderActions.ready = true
    }

    override fun instantiateReceiverCompat(cl: ClassLoader, className: String, intent: Intent?): BroadcastReceiver =
        if (className == ReminderActions.PLUGIN_RECEIVER) ReminderActionReceiver()
        else super.instantiateReceiverCompat(cl, className, intent)
}

/// A tapped Done or Snooze. The payload says what it is about: "todo:12" or "habit:3:2026-12-24".
class ReminderActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ReminderActions.TAPPED) return
        val id = intent.getIntExtra("notificationId", -1)
        val payload = intent.getStringExtra("payload") ?: ""
        val parts = payload.split(":")
        val about = JSONObject()
        when (parts.firstOrNull()) {
            "todo" -> about.put("todo", parts.getOrNull(1)?.toIntOrNull() ?: return)
            "habit" -> about.put("habit", parts.getOrNull(1)?.toIntOrNull() ?: return).put("day", parts.getOrNull(2))
            else -> return
        }
        val now = System.currentTimeMillis()
        when (intent.getStringExtra("actionId")) {
            "done" -> {
                ReminderSnoozes.drop(context, id)
                WidgetTicks.answer(context, about.put("done", true), now)
            }
            "snooze" -> {
                val until = now + ReminderActions.SNOOZE_MS
                // Read off the notification before it goes.
                ReminderSnoozes.add(context, id, payload, now, until)
                WidgetTicks.answer(context, about.put("snooze", until), now)
            }
            else -> return
        }
        ReminderActions.manager(context).cancel(id)
        TodayWidgetProvider.updateAll(context)
        WidgetPlugin.live?.onTick()
    }
}

/// Reminders that ring again by themselves, even when Ember is never opened. Once Ember has a snooze in its own
/// schedule ("planMade") it is dropped here.
object ReminderSnoozes {
    private const val PREFS = "ember_snoozes"
    private const val KEY = "waiting"
    const val ACTION_RING = "app.hub.personal.RING_SNOOZE"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /// [{"id", "tapped", "until", "payload", "title", "text", "channel"}]
    private fun all(context: Context): List<JSONObject> = try {
        val list = JSONArray(prefs(context).getString(KEY, "[]"))
        (0 until list.length()).map { list.getJSONObject(it) }
    } catch (_: Throwable) {
        emptyList()
    }

    private fun save(context: Context, list: List<JSONObject>) =
        prefs(context).edit().putString(KEY, JSONArray(list).toString()).apply()

    fun add(context: Context, id: Int, payload: String, tapped: Long, until: Long) {
        val shown = try {
            ReminderActions.manager(context).activeNotifications.firstOrNull { it.id == id }?.notification
        } catch (_: Throwable) {
            null
        }
        val habit = payload.startsWith("habit")
        val channel = shown?.let { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) it.channelId else null }
        val entry = JSONObject()
            .put("id", id)
            .put("tapped", tapped)
            .put("until", until)
            .put("payload", payload)
            .put("title", shown?.extras?.getCharSequence("android.title")?.toString() ?: "Reminder")
            .put("text", shown?.extras?.getCharSequence("android.text")?.toString() ?: "")
            .put("channel", channel ?: if (habit) "automations" else "reminders")
        save(context, all(context).filter { it.optInt("id") != id } + entry)
        arm(context, id, until)
    }

    /// It was done, or Ember rings it from now on.
    fun drop(context: Context, id: Int) {
        val list = all(context)
        if (list.none { it.optInt("id") == id }) return
        save(context, list.filter { it.optInt("id") != id })
        alarms(context).cancel(ringIntent(context, id))
    }

    /// Ember's own schedule is up to date: drops what it knows about, which is all that no longer waits in the queue.
    /// One whose time has passed is not in that schedule: it rings from here (a restart held it up, say).
    fun settle(context: Context) {
        val waiting = WidgetTicks.waiting(context)
        val unknown = (0 until waiting.length()).map { waiting.getJSONObject(it) }
            .filter { it.has("snooze") }.map { it.optLong("at") }.toSet()
        val now = System.currentTimeMillis()
        for (s in all(context)) {
            if (s.optLong("until") > now && s.optLong("tapped") !in unknown) drop(context, s.optInt("id"))
        }
    }

    /// After a restart or an update the phone has forgotten its alarms. One whose time has passed rings at once.
    fun armAll(context: Context) {
        for (s in all(context)) arm(context, s.optInt("id"), s.optLong("until"))
    }

    private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)

    private fun ringIntent(context: Context, id: Int): PendingIntent = PendingIntent.getBroadcast(
        context,
        id,
        Intent(context, ReminderRingReceiver::class.java).setAction(ACTION_RING).putExtra("id", id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun arm(context: Context, id: Int, at: Long) {
        val alarms = alarms(context)
        val ring = ringIntent(context, id)
        val exact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarms.canScheduleExactAlarms()
        try {
            if (exact) alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, ring)
            else alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, ring)
        } catch (_: SecurityException) {
            alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, ring)
        }
    }

    fun ring(context: Context, id: Int) {
        val s = all(context).firstOrNull { it.optInt("id") == id } ?: return
        save(context, all(context).filter { it.optInt("id") != id })
        val payload = s.optString("payload")
        // Ticked off on the widget meanwhile.
        if (payload.startsWith("todo:") && WidgetTicks.tickedTodo(context, payload.substring(5).toIntOrNull())) return
        val habit = payload.startsWith("habit")
        val n = NotificationCompat.Builder(context, s.optString("channel"))
            .setSmallIcon(R.drawable.ic_stat_hub)
            .setColor(0xFF1F6F54.toInt())
            .setContentTitle(s.optString("title"))
            .setContentText(s.optString("text"))
            .setAutoCancel(true)
            .setPriority(if (habit) NotificationCompat.PRIORITY_DEFAULT else NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setContentIntent(open(context, id, payload, null, id))
            .addAction(0, "Done", answer(context, id, payload, "done", id * 16))
            .addAction(0, "Snooze 10 min", answer(context, id, payload, "snooze", id * 16 + 1))
        if (!habit) n.addAction(0, "Later", open(context, id, payload, "later", id * 16 + 2))
        try {
            ReminderActions.manager(context).notify(id, n.build())
        } catch (_: SecurityException) {
            // Notifications were switched off meanwhile.
        }
    }

    // The buttons below are the plugin's own (same intents), so Ember reads a tap on this one like on any reminder.

    private fun Intent.about(id: Int, payload: String, action: String?): Intent {
        putExtra("notificationId", id)
        putExtra("payload", payload)
        if (action != null) putExtra("actionId", action).putExtra("cancelNotification", true)
        return this
    }

    private fun answer(context: Context, id: Int, payload: String, action: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            code,
            Intent(ReminderActions.TAPPED).setClassName(context, ReminderActions.PLUGIN_RECEIVER)
                .about(id, payload, action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun open(context: Context, id: Int, payload: String, action: String?, code: Int): PendingIntent? {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return null
        launch.action = if (action == null) "SELECT_NOTIFICATION" else "SELECT_FOREGROUND_NOTIFICATION"
        return PendingIntent.getActivity(
            context,
            code,
            launch.about(id, payload, action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

/// Rings a snoozed reminder. After a restart or an update PlanReceiver sets them again. Not exported.
class ReminderRingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ReminderSnoozes.ACTION_RING) ReminderSnoozes.ring(context, intent.getIntExtra("id", -1))
    }
}

package app.hub.personal

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver
import com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/// The numbers of lib/core/notification_ids.dart that matter here (test/plan_keeper_test.dart compares them).
object NotificationIds {
    const val AUTOMATIONS = 500000
    const val AUTOMATIONS_END = 590000
    const val TIMER = 590002
    const val SNOOZES = 592000
    const val SNOOZES_END = 596001

    /// "Wake me before my first event".
    const val WAKE = 597000
    const val WAKE_END = 597020
    const val DAILY = 600000
    const val DAILY_END = 700000
    const val ALARMS = 800000

    /// Rings like an alarm clock.
    fun rings(id: Int) =
        id == TIMER || id in SNOOZES until SNOOZES_END || id in WAKE until WAKE_END || id >= ALARMS

    /// Belongs to a time on the clock ("07:00, wherever I am"). The rest belongs to a moment: a timer, a snooze, an
    /// event and what rings before it.
    fun onTheClock(id: Int) =
        id in AUTOMATIONS until AUTOMATIONS_END || id in DAILY until DAILY_END || id >= ALARMS
}

/// Looks after what waits to ring while Ember is closed. The notifications plugin keeps the schedule and sets it again
/// after a restart or an update; this corrects it first, for what the plugin does not know about: another time zone,
/// and the permission for exact alarms taken back or given. Everything runs on the main thread, like the plugin.
object PlanKeeper {
    private const val PREFS = "ember_plan"
    private const val KEY_ZONE = "zone"
    private const val KEY_MADE = "made"

    // Where the plugin keeps its schedule.
    private const val PLUGIN = "scheduled_notifications"

    private const val STALE_MS = 12 * 60 * 60 * 1000L
    private const val ID_OPEN_ME = 590003

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /// Ember starts making its schedule, on the clock as it is now.
    fun started(context: Context) = note(context, ZoneId.systemDefault().id)

    private fun note(context: Context, zone: String) =
        prefs(context).edit().putString(KEY_ZONE, zone).putLong(KEY_MADE, System.currentTimeMillis()).apply()

    /// Ember's schedule is complete.
    fun made(context: Context) {
        LockedAlarms.keep(context, waiting(context))
        context.getSystemService(android.app.NotificationManager::class.java).cancel(ID_OPEN_ME)
    }

    /// What waits: id and moment.
    private fun waiting(context: Context): List<Pair<Int, Long>> = try {
        val list = JSONArray(context.getSharedPreferences(PLUGIN, Context.MODE_PRIVATE).getString(PLUGIN, "[]"))
        (0 until list.length()).mapNotNull { i ->
            val e = list.getJSONObject(i)
            moment(e)?.let { Pair(e.getInt("id"), it.toEpochMilli()) }
        }
    } catch (_: Throwable) {
        emptyList()
    }

    private fun moment(e: JSONObject): Instant? = try {
        LocalDateTime.parse(e.getString("scheduledDateTime")).atZone(ZoneId.of(e.getString("timeZoneName"))).toInstant()
    } catch (_: Throwable) {
        null
    }

    /// Corrects the plugin's [json]: returns the new list and the ids that must not ring any more.
    ///  - in another time zone, what belongs to a time on the clock keeps that time. What is past there is dropped;
    ///  - without permission for exact alarms the plugin would throw an alarm away: it rings as near as Android allows;
    ///  - an alarm of half a day ago or more, or one that [rang] before the phone was unlocked, does not ring now.
    fun corrected(
        json: String,
        from: ZoneId,
        to: ZoneId,
        now: Instant,
        exact: Boolean,
        rang: Set<Int> = emptySet(),
    ): Pair<String, List<Int>> {
        val list = JSONArray(json)
        val out = JSONArray()
        val dropped = mutableListOf<Int>()
        for (i in 0 until list.length()) {
            val e = list.getJSONObject(i)
            val id = e.optInt("id")
            var at = moment(e)
            if (at == null) {
                out.put(e)
                continue
            }
            if (from != to && NotificationIds.onTheClock(id)) {
                val there = at.atZone(from).toLocalDateTime().atZone(to)
                at = there.toInstant()
                e.put("scheduledDateTime", there.toLocalDateTime().toString()).put("timeZoneName", to.id)
                if (!at.isAfter(now)) {
                    dropped.add(id)
                    continue
                }
            }
            val rings = NotificationIds.rings(id)
            if (id in rang || rings && at.isBefore(now.minus(STALE_MS, ChronoUnit.MILLIS))) {
                dropped.add(id)
                continue
            }
            val mode = e.optString("scheduleMode")
            if (!exact) {
                e.put("scheduleMode", "inexactAllowWhileIdle")
            } else if (mode.startsWith("inexact")) {
                e.put("scheduleMode", if (rings) "alarmClock" else "exactAllowWhileIdle")
            }
            out.put(e)
        }
        return Pair(out.toString(), dropped)
    }

    /// Corrects the schedule and sets all of it again. [zone]: the time zone the phone is in now.
    fun restore(context: Context, zone: String) {
        try {
            val store = context.getSharedPreferences(PLUGIN, Context.MODE_PRIVATE)
            val json = store.getString(PLUGIN, null)
            if (json != null) {
                val to = ZoneId.of(zone)
                val from = prefs(context).getString(KEY_ZONE, null)?.let { ZoneId.of(it) } ?: to
                val (next, dropped) = corrected(json, from, to, Instant.now(), exact(context), LockedAlarms.rang(context))
                store.edit().putString(PLUGIN, next).apply()
                dropped.forEach { cancel(context, it) }
            }
            if (prefs(context).contains(KEY_ZONE)) prefs(context).edit().putString(KEY_ZONE, zone).apply()
        } catch (_: Throwable) {
            // Then it is set again as it was.
        }
        try {
            ScheduledNotificationBootReceiver().onReceive(context, Intent(Intent.ACTION_BOOT_COMPLETED))
        } catch (_: Throwable) {
            // Ember makes it again when it opens.
        }
        LockedAlarms.keep(context, waiting(context))
    }

    /// The zone the schedule was made in, or null before the first one.
    fun zone(context: Context): String? = prefs(context).getString(KEY_ZONE, null)

    /// Whether the clock was set back to before the schedule was made: what rang since then does not wait any more.
    fun setBack(context: Context): Boolean {
        val made = prefs(context).getLong(KEY_MADE, 0)
        if (System.currentTimeMillis() >= made - 60_000) return false
        prefs(context).edit().putLong(KEY_MADE, System.currentTimeMillis()).apply()
        return true
    }

    fun exact(context: Context) = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
        context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    /// The same intent as the plugin's own.
    private fun cancel(context: Context, id: Int) {
        val ring = PendingIntent.getBroadcast(
            context,
            id,
            Intent(context, ScheduledNotificationReceiver::class.java),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        ) ?: return
        context.getSystemService(AlarmManager::class.java).cancel(ring)
    }

    /// Only Ember can work out the whole schedule again: it does so now when it runs, and otherwise it is asked for,
    /// when an alarm waits that could be wrong.
    fun makeAgain(context: Context, why: String) {
        val app = WidgetPlugin.live
        if (app != null) return app.onClock()
        if (waiting(context).none { NotificationIds.rings(it.first) }) return
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val open = PendingIntent.getActivity(
            context,
            ID_OPEN_ME,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(context, "reminders")
            .setSmallIcon(R.drawable.ic_stat_hub)
            .setColor(0xFF1F6F54.toInt())
            .setContentTitle(why)
            .setContentText("Open Ember once, so your alarms are right.")
            .setAutoCancel(true)
            .setContentIntent(open)
        try {
            ReminderActions.manager(context).notify(ID_OPEN_ME, n.build())
        } catch (_: SecurityException) {
            // Without that permission no alarm shows either, and the Clock page says so.
        }
    }
}

/// After a restart, an update, another time zone, another time, or permission for exact alarms. Not exported: only
/// Android sends these.
class PlanReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // It may be another day now, for the widgets too.
        EmberWidgets.updateAll(context)
        when (intent.action) {
            Intent.ACTION_TIMEZONE_CHANGED -> {
                val zone = intent.getStringExtra("time-zone") ?: ZoneId.systemDefault().id
                if (zone == PlanKeeper.zone(context)) return
                PlanKeeper.restore(context, zone)
                PlanKeeper.makeAgain(context, "Another time zone")
            }
            Intent.ACTION_TIME_CHANGED ->
                if (PlanKeeper.setBack(context)) PlanKeeper.makeAgain(context, "The clock was changed")
            else -> {
                val zone = ZoneId.systemDefault().id
                val moved = PlanKeeper.zone(context).let { it != null && it != zone }
                LockedAlarms.disarm(context)
                PlanKeeper.restore(context, zone)
                ReminderSnoozes.armAll(context)
                if (moved) PlanKeeper.makeAgain(context, "Another time zone")
            }
        }
    }
}

/// Alarms after a restart in the night, before the phone is unlocked. Until then Android keeps everything of Ember
/// locked away, the schedule too. So the times of the alarms alone, without a name, are kept where they can be read, and
/// ring as "Alarm".
object LockedAlarms {
    private const val PREFS = "ember_locked_alarms"
    private const val KEY = "waiting"
    private const val KEY_RANG = "rang"
    const val RING = "app.hub.personal.RING_LOCKED"
    const val STOP = "app.hub.personal.STOP_LOCKED"

    private fun prefs(context: Context) =
        context.createDeviceProtectedStorageContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun keep(context: Context, waiting: List<Pair<Int, Long>>) {
        val list = JSONArray()
        for ((id, at) in waiting) if (NotificationIds.rings(id)) list.put(JSONObject().put("id", id).put("at", at))
        prefs(context).edit().putString(KEY, list.toString()).remove(KEY_RANG).apply()
    }

    /// Which of them rang before the phone was unlocked.
    fun rang(context: Context): Set<Int> =
        prefs(context).getStringSet(KEY_RANG, emptySet()).orEmpty().mapNotNull { it.toIntOrNull() }.toSet()

    private fun all(context: Context): List<Pair<Int, Long>> = try {
        val list = JSONArray(prefs(context).getString(KEY, "[]"))
        (0 until list.length()).map { list.getJSONObject(it) }.map { Pair(it.getInt("id"), it.getLong("at")) }
    } catch (_: Throwable) {
        emptyList()
    }

    private fun intent(context: Context, action: String, id: Int): PendingIntent = PendingIntent.getBroadcast(
        context,
        id,
        Intent(context, LockedAlarmReceiver::class.java).setAction(action).putExtra("id", id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    /// One that came up while the phone was restarting rings at once.
    fun arm(context: Context) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        val since = System.currentTimeMillis() - 30 * 60 * 1000L
        for ((id, at) in all(context)) {
            if (at < since) continue
            val ring = intent(context, RING, id)
            try {
                if (PlanKeeper.exact(context)) alarms.setAlarmClock(AlarmManager.AlarmClockInfo(at, null), ring)
                else alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, ring)
            } catch (_: SecurityException) {
                alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, ring)
            }
        }
    }

    /// Unlocked: the full schedule is set again.
    fun disarm(context: Context) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        for ((id, _) in all(context)) alarms.cancel(intent(context, RING, id))
    }

    fun ring(context: Context, id: Int) {
        val at = all(context).firstOrNull { it.first == id }?.second ?: return
        val p = prefs(context)
        p.edit().putStringSet(KEY_RANG, p.getStringSet(KEY_RANG, emptySet()).orEmpty() + "$id").commit()
        val n = NotificationCompat.Builder(context, "alarms")
            .setSmallIcon(R.drawable.ic_stat_hub)
            .setColor(0xFFC96442.toInt())
            .setContentTitle("Alarm")
            .setContentText(android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date(at)))
            .setWhen(at)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setOngoing(true)
            .setTimeoutAfter(10 * 60 * 1000L)
            .addAction(0, "Stop", intent(context, STOP, id))
            .build()
        // The sound repeats until it is answered, like every alarm of Ember.
        n.flags = n.flags or android.app.Notification.FLAG_INSISTENT
        try {
            ReminderActions.manager(context).notify(id, n)
        } catch (_: SecurityException) {
        }
    }
}

/// Runs before the phone is unlocked, so it may only use [LockedAlarms]. Not exported.
class LockedAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra("id", -1)
        when (intent.action) {
            Intent.ACTION_LOCKED_BOOT_COMPLETED -> LockedAlarms.arm(context)
            LockedAlarms.RING -> LockedAlarms.ring(context, id)
            LockedAlarms.STOP -> ReminderActions.manager(context).cancel(id)
        }
    }
}

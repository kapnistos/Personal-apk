package app.hub.personal

import android.Manifest
import android.content.Context
import android.content.ContentUris
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.database.Cursor
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Instances
import android.provider.CalendarContract.Reminders
import androidx.core.app.ActivityCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone
import java.util.concurrent.Executors

/**
 * The calendars already on this phone (Google, Outlook, Samsung), read and written through Android's own calendar
 * storage. It decides nothing: lib/apps/calendar/phone_calendars.dart does. Accounts keep syncing the way they do now.
 */
class PhoneCalendarPlugin(context: Context, engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    companion object {
        const val PERMISSION_CODE = 7304
        private val PERMISSIONS = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
    }

    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "ember/calendar")
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor()
    private val app = context.applicationContext
    private val resolver = app.contentResolver
    private var pending: MethodChannel.Result? = null
    private var watching = false

    private val observer = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) = channel.invokeMethod("changed", null)
    }

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        if (watching) resolver.unregisterContentObserver(observer)
        watching = false
        work.shutdown()
    }

    private fun allowed() = PERMISSIONS.all { app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    fun onPermissionResult(code: Int): Boolean {
        if (code != PERMISSION_CODE) return false
        pending?.success(allowed())
        pending = null
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "access" -> return result.success(allowed())
            "ask" -> {
                if (allowed()) return result.success(true)
                pending?.success(false)
                pending = null
                // Out of sight there is nobody to ask.
                val activity = EmberEngine.activity ?: return result.success(false)
                pending = result
                return ActivityCompat.requestPermissions(activity, PERMISSIONS, PERMISSION_CODE)
            }
        }
        if (!allowed()) return result.error("permission", "Ember may not use this phone's calendars", null)
        if (!watching) {
            watching = true
            resolver.registerContentObserver(CalendarContract.CONTENT_URI, true, observer)
        }
        work.execute {
            try {
                val out = run(call)
                main.post { result.success(out) }
            } catch (e: NotImplementedError) {
                main.post { result.notImplemented() }
            } catch (e: Exception) {
                main.post { result.error("calendar", e.message, null) }
            }
        }
    }

    private fun run(call: MethodCall): Any? = when (call.method) {
        "calendars" -> calendars()
        "events" -> events(id(call, "calendar"), id(call, "since"))
        "instances" -> instances(id(call, "id"), id(call, "from"), id(call, "to"))
        "insert" -> insert(call.argument<Map<String, Any?>>("values")!!, call.argument<List<Int>>("alerts")!!)
        "update" -> update(id(call, "id"), call.argument<Map<String, Any?>>("values")!!, call.argument<List<Int>>("alerts"))
        "skip" -> skip(id(call, "id"), id(call, "at"))
        "remove" -> resolver.delete(ContentUris.withAppendedId(Events.CONTENT_URI, id(call, "id")), null, null)
        else -> throw NotImplementedError()
    }

    private fun id(call: MethodCall, name: String) = call.argument<Number>(name)!!.toLong()

    /** Every row of [c] as a map, with the names the Dart side uses. */
    private fun rows(c: Cursor?, names: List<String>): List<MutableMap<String, Any?>> = c?.use {
        val out = ArrayList<MutableMap<String, Any?>>(it.count)
        while (it.moveToNext()) {
            val m = HashMap<String, Any?>()
            for ((i, n) in names.withIndex()) {
                m[n] = when (it.getType(i)) {
                    Cursor.FIELD_TYPE_NULL -> null
                    Cursor.FIELD_TYPE_INTEGER -> it.getLong(i)
                    else -> it.getString(i)
                }
            }
            out.add(m)
        }
        out
    } ?: emptyList()

    private fun calendars() = rows(
        resolver.query(
            Calendars.CONTENT_URI,
            arrayOf(
                Calendars._ID, Calendars.CALENDAR_DISPLAY_NAME, Calendars.ACCOUNT_NAME, Calendars.CALENDAR_COLOR,
                Calendars.CALENDAR_ACCESS_LEVEL,
            ),
            null, null, "${Calendars.ACCOUNT_NAME}, ${Calendars.CALENDAR_DISPLAY_NAME}",
        ),
        listOf("id", "name", "account", "color", "access"),
    )

    /** The events of a calendar that end after [since] or repeat, with the dates of a series that were changed. */
    private fun events(calendar: Long, since: Long): List<Map<String, Any?>> {
        val out = rows(
            resolver.query(
                Events.CONTENT_URI,
                arrayOf(
                    Events._ID, Events.TITLE, Events.EVENT_LOCATION, Events.DESCRIPTION, Events.DTSTART, Events.DTEND,
                    Events.DURATION, Events.ALL_DAY, Events.EVENT_TIMEZONE, Events.RRULE, Events.RDATE, Events.EXRULE,
                    Events.EXDATE, Events.STATUS, Events.ORIGINAL_ID, Events.ORIGINAL_INSTANCE_TIME, Events.EVENT_COLOR,
                    Events.IS_ORGANIZER, Events.GUESTS_CAN_MODIFY,
                ),
                "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 0 AND (${Events.RRULE} IS NOT NULL OR " +
                    "${Events.RDATE} IS NOT NULL OR ${Events.ORIGINAL_ID} IS NOT NULL OR ${Events.DTEND} >= ?)",
                arrayOf("$calendar", "$since"), null,
            ),
            listOf(
                "id", "title", "place", "notes", "start", "end", "duration", "allDay", "zone", "rule", "rdate", "exrule",
                "exdate", "status", "original", "originalStart", "color", "organizer", "guestsModify",
            ),
        )
        val alerts = HashMap<Long, MutableList<Long>>()
        val all = rows(
            resolver.query(
                Reminders.CONTENT_URI, arrayOf(Reminders.EVENT_ID, Reminders.MINUTES),
                "${Reminders.METHOD} IN (${Reminders.METHOD_ALERT}, ${Reminders.METHOD_DEFAULT}) AND ${Reminders.EVENT_ID} " +
                    "IN (SELECT _id FROM Events WHERE calendar_id = ?)",
                arrayOf("$calendar"), null,
            ),
            listOf("event", "minutes"),
        )
        for (r in all) alerts.getOrPut(r["event"] as Long) { ArrayList() }.add(r["minutes"] as? Long ?: -1)
        for (e in out) e["alerts"] = alerts[e["id"]] ?: emptyList<Long>()
        return out
    }

    private fun instances(event: Long, from: Long, to: Long): List<Map<String, Any?>> {
        val at = Instances.CONTENT_URI.buildUpon()
        ContentUris.appendId(at, from)
        ContentUris.appendId(at, to)
        return rows(
            resolver.query(
                at.build(), arrayOf(Instances.BEGIN, Instances.END), "${Instances.EVENT_ID} = ?", arrayOf("$event"), null,
            ),
            listOf("start", "end"),
        )
    }

    private val columns = mapOf(
        "calendar" to Events.CALENDAR_ID, "title" to Events.TITLE, "place" to Events.EVENT_LOCATION,
        "notes" to Events.DESCRIPTION, "start" to Events.DTSTART, "end" to Events.DTEND, "duration" to Events.DURATION,
        "allDay" to Events.ALL_DAY, "zone" to Events.EVENT_TIMEZONE, "rule" to Events.RRULE, "status" to Events.STATUS,
    )

    private fun values(from: Map<String, Any?>) = ContentValues().apply {
        for ((k, v) in from) {
            val name = columns.getValue(k)
            when (v) {
                null -> if (k == "zone") put(name, TimeZone.getDefault().id) else putNull(name)
                is Number -> put(name, v.toLong())
                else -> put(name, v.toString())
            }
        }
    }

    private fun insert(from: Map<String, Any?>, alerts: List<Int>): Long {
        val id = ContentUris.parseId(resolver.insert(Events.CONTENT_URI, values(from))!!)
        remind(id, alerts)
        return id
    }

    private fun update(id: Long, from: Map<String, Any?>, alerts: List<Int>?): Int {
        val n = if (from.isEmpty()) 1 else resolver.update(ContentUris.withAppendedId(Events.CONTENT_URI, id), values(from), null, null)
        if (alerts != null) {
            // Reminders by mail stay as they are.
            resolver.delete(
                Reminders.CONTENT_URI,
                "${Reminders.EVENT_ID} = ? AND ${Reminders.METHOD} IN (${Reminders.METHOD_ALERT}, ${Reminders.METHOD_DEFAULT})",
                arrayOf("$id"),
            )
            remind(id, alerts)
        }
        return n
    }

    private fun remind(id: Long, minutes: List<Int>) {
        for (m in minutes) {
            resolver.insert(
                Reminders.CONTENT_URI,
                ContentValues().apply {
                    put(Reminders.EVENT_ID, id)
                    put(Reminders.MINUTES, m)
                    put(Reminders.METHOD, Reminders.METHOD_ALERT)
                },
            )
        }
    }

    /** Takes one date out of a series. */
    private fun skip(id: Long, at: Long) = resolver.insert(
        ContentUris.withAppendedId(Events.CONTENT_EXCEPTION_URI, id),
        ContentValues().apply {
            put(Events.ORIGINAL_INSTANCE_TIME, at)
            put(Events.STATUS, Events.STATUS_CANCELED)
        },
    ) != null
}

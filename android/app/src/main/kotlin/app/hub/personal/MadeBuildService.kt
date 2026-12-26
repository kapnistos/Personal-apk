package app.hub.personal

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Lets Ember go on building an app while another app is in front or the screen is off. It does no work
 * itself: the build runs in Dart (lib/apps/made/made_builder.dart), and this keeps the process awake with one
 * quiet notification until the build ends.
 */
class MadeBuildService : Service() {
    companion object {
        private const val CHANNEL = "building"
        private const val ID = 7303
        private const val MAX_MS = 30 * 60 * 1000L

        private var text: String? = null
        private var started = false

        /** Whether an app is being built now. */
        val building get() = text != null

        /** The bridge from lib/apps/made/made_background.dart: the title and text to show, on two lines, or
         * null when nothing is building. */
        fun connect(context: Context, engine: FlutterEngine) {
            val app = context.applicationContext
            MethodChannel(engine.dartExecutor.binaryMessenger, "ember/building").setMethodCallHandler { call, result ->
                if (call.method == "show") {
                    show(app, call.arguments as? String)
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        }

        fun show(c: Context, line: String?) {
            text = line
            val i = Intent(c, MadeBuildService::class.java)
            try {
                when {
                    line != null && Build.VERSION.SDK_INT >= 26 -> c.startForegroundService(i)
                    line != null -> c.startService(i)
                    // Stopped before it showed its notification, Android would end the app, so a service that is
                    // still starting stops itself.
                    started -> c.stopService(i)
                }
            } catch (_: Exception) {
                // Android refuses a start from the background. The build goes on while the process lives.
            }
        }
    }

    private var wake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Building apps", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shows while Ember builds an app for you"
                    setShowBadge(false)
                },
            )
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val line = text
        try {
            val n = build(line ?: "Done")
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(ID, n)
            }
            started = true
        } catch (_: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (line == null) {
            stopSelf()
        } else if (wake == null) {
            wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ember:building").apply {
                    setReferenceCounted(false)
                    acquire(MAX_MS)
                }
        }
        return START_NOT_STICKY
    }

    /** Ember was swiped away, and the build with it. It starts again when Ember opens. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        text = null
        stopSelf()
    }

    /** Android gives this kind of work a few hours a day. */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        started = false
        wake?.release()
        wake = null
        super.onDestroy()
    }

    private fun build(line: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else
            @Suppress("DEPRECATION") Notification.Builder(this)
        return b.setSmallIcon(R.drawable.ic_stat_hub)
            .setContentTitle(line.substringBefore('\n'))
            .setContentText(line.substringAfter('\n', ""))
            .setContentIntent(open)
            .setProgress(0, 0, true)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .build()
    }
}

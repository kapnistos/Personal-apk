package app.hub.personal

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/**
 * Keeps the AirPods channel open while Ember is closed (only when "Stay connected" is on), so ear
 * detection keeps pausing media. Reconnects when the saved AirPods connect to the phone again.
 * Shows one quiet notification with the battery.
 */
class AirPodsService : Service(), AirPodsLink.Listener {
    companion object {
        private const val CHANNEL = "airpods"
        private const val ID = 7301
        const val PREFS = "ember_airpods"

        fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun sync(c: Context) {
            val p = prefs(c)
            // Android 14 refuses this kind of service without the Bluetooth permission, which can be taken back in its
            // settings, and may end the app over a service that was started but could not show its notification.
            val allowed = Build.VERSION.SDK_INT < 31 ||
                c.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
            val want = allowed && p.getBoolean("background", false) && p.getString("address", null) != null
            val i = Intent(c, AirPodsService::class.java)
            if (want) {
                try {
                    if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i) else c.startService(i)
                } catch (_: Exception) {
                    // Android refuses a start from the background; the next app open retries.
                }
            } else {
                c.stopService(i)
            }
        }
    }

    private val main = Handler(Looper.getMainLooper())

    private val acl = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(c: Context, intent: Intent) {
            val dev: BluetoothDevice? = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
            } else {
                @Suppress("DEPRECATION") intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
            }
            val saved = prefs(c).getString("address", null) ?: return
            if (dev?.address != saved) return
            when (intent.action) {
                // The audio link comes up a moment before the AirPods accept the control channel.
                BluetoothDevice.ACTION_ACL_CONNECTED -> main.postDelayed({ AirPodsLink.connect(c, saved) }, 1500)
                BluetoothDevice.ACTION_ACL_DISCONNECTED -> AirPodsLink.close()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        AirPodsLink.appContext = applicationContext
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "AirPods", NotificationManager.IMPORTANCE_MIN).apply {
                    description = "Keeps AirPods controls working while Ember is closed"
                    setShowBadge(false)
                },
            )
        }
        val f = IntentFilter().apply {
            addAction(BluetoothDevice.ACTION_ACL_CONNECTED)
            addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED)
        }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(acl, f, Context.RECEIVER_EXPORTED) else registerReceiver(acl, f)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = build()
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(ID, n)
            }
        } catch (_: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        AirPodsLink.removeListener(this)
        AirPodsLink.addListener(this)
        val saved = prefs(this).getString("address", null)
        if (saved != null && !AirPodsLink.isUp) AirPodsLink.connect(this, saved)
        return START_STICKY
    }

    override fun onDestroy() {
        AirPodsLink.removeListener(this)
        try { unregisterReceiver(acl) } catch (_: Exception) {}
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onPacket(data: ByteArray) {
        if (data.size > 4 && (data[4].toInt() == 0x04)) main.post { refresh() }
    }

    override fun onLink(state: String, address: String?, error: String?) {
        main.post { refresh() }
    }

    private fun refresh() {
        getSystemService(NotificationManager::class.java).notify(ID, build())
    }

    private fun build(): Notification {
        val text = when (AirPodsLink.state) {
            "connected" -> AirPodsLink.batteryLine() ?: "Connected"
            "connecting" -> "Connecting…"
            else -> "Waiting for your AirPods"
        }
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else
            @Suppress("DEPRECATION") Notification.Builder(this)
        return b.setSmallIcon(R.drawable.ic_stat_hub)
            .setContentTitle("AirPods")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .build()
    }
}

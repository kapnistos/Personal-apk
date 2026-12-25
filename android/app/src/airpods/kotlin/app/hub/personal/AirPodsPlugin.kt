package app.hub.personal

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import androidx.core.app.ActivityCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** The bridge between lib/apps/airpods/airpods_link.dart and [AirPodsLink]. */
class AirPodsPlugin(context: Context, engine: FlutterEngine) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler, AirPodsLink.Listener, EnginePart {

    companion object {
        const val PERMISSION_CODE = 7302
        private val AAP_UUID: ParcelUuid = ParcelUuid.fromString("74ec2172-0bad-4d01-8f77-997b2be0722a")
    }

    private val ctx = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var pendingPermission: MethodChannel.Result? = null
    private var connected = emptySet<String>()

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "ember/airpods").setMethodCallHandler(this)
        EventChannel(engine.dartExecutor.binaryMessenger, "ember/airpods/events").setStreamHandler(this)
        AirPodsLink.appContext = ctx
        AirPodsLink.autoPause = AirPodsService.prefs(ctx).getBoolean("autoPause", true)
        watchConnected()
    }

    private fun hasPermission(): Boolean =
        Build.VERSION.SDK_INT < 31 ||
            ctx.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

    /** Which paired devices are connected for audio right now, so the page can pick the AirPods in use. */
    @SuppressLint("MissingPermission")
    private fun watchConnected() {
        if (!hasPermission()) return
        val adapter = ctx.getSystemService(BluetoothManager::class.java)?.adapter ?: return
        try {
            adapter.getProfileProxy(ctx, object : BluetoothProfile.ServiceListener {
                override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
                    connected = try { proxy.connectedDevices.map { it.address }.toSet() } catch (_: Exception) { emptySet() }
                    adapter.closeProfileProxy(profile, proxy)
                }
                override fun onServiceDisconnected(profile: Int) {}
            }, BluetoothProfile.A2DP)
        } catch (_: Exception) {}
    }

    override fun onPermissionResult(code: Int, grants: IntArray): Boolean {
        if (code != PERMISSION_CODE) return false
        val ok = grants.isNotEmpty() && grants.all { it == PackageManager.PERMISSION_GRANTED }
        if (ok) watchConnected()
        pendingPermission?.success(ok)
        pendingPermission = null
        return true
    }

    @SuppressLint("MissingPermission")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val prefs = AirPodsService.prefs(ctx)
        when (call.method) {
            "status" -> {
                watchConnected()
                val adapter = ctx.getSystemService(BluetoothManager::class.java)?.adapter
                val devices = mutableListOf<Map<String, Any?>>()
                if (adapter != null && hasPermission()) {
                    try {
                        val bonded = adapter.bondedDevices
                        var matched = bonded.filter { looksLikeAirPods(it) }
                        if (matched.isEmpty()) {
                            matched = bonded.filter {
                                it.bluetoothClass?.majorDeviceClass == BluetoothClass.Device.Major.AUDIO_VIDEO
                            }
                        }
                        for (d in matched) {
                            devices.add(
                                mapOf(
                                    "name" to (d.name ?: "AirPods"),
                                    "address" to d.address,
                                    "connected" to isDeviceConnected(d),
                                ),
                            )
                        }
                    } catch (_: SecurityException) {}
                }
                result.success(
                    mapOf(
                        "bluetooth" to (adapter != null),
                        "enabled" to (adapter?.isEnabled == true),
                        "permission" to hasPermission(),
                        "devices" to devices,
                        "saved" to prefs.getString("address", null),
                        "background" to prefs.getBoolean("background", false),
                        "autoPause" to prefs.getBoolean("autoPause", true),
                        "sdk" to Build.VERSION.SDK_INT,
                    ),
                )
            }
            "requestPermission" -> {
                if (hasPermission()) return result.success(true)
                pendingPermission?.success(false)
                pendingPermission = null
                // Out of sight there is nobody to ask.
                val activity = EmberEngine.activity ?: return result.success(false)
                pendingPermission = result
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(Manifest.permission.BLUETOOTH_CONNECT),
                    PERMISSION_CODE,
                )
            }
            "connect" -> {
                val mac = call.argument<String>("address") ?: return result.error("args", "address", null)
                if (!hasPermission()) return result.error("permission", "Bluetooth permission is off", null)
                prefs.edit().putString("address", mac).apply()
                AirPodsLink.connect(ctx, mac)
                AirPodsService.sync(ctx)
                result.success(true)
            }
            "disconnect" -> {
                AirPodsLink.close()
                result.success(true)
            }
            "forget" -> {
                AirPodsLink.close()
                prefs.edit().remove("address").apply()
                AirPodsService.sync(ctx)
                result.success(true)
            }
            "send" -> {
                val data = call.argument<ByteArray>("data") ?: return result.error("args", "data", null)
                result.success(AirPodsLink.send(data))
            }
            "setOptions" -> {
                val e = prefs.edit()
                call.argument<Boolean>("background")?.let { e.putBoolean("background", it) }
                call.argument<Boolean>("autoPause")?.let {
                    e.putBoolean("autoPause", it)
                    AirPodsLink.autoPause = it
                }
                e.apply()
                AirPodsService.sync(ctx)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("MissingPermission")
    private fun isDeviceConnected(d: BluetoothDevice): Boolean {
        if (d.address in connected) return true
        return try {
            BluetoothDevice::class.java.getMethod("isConnected").invoke(d) == true
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun looksLikeAirPods(d: BluetoothDevice): Boolean {
        val uuids = try { d.uuids } catch (_: Exception) { null }
        if (uuids?.contains(AAP_UUID) == true) return true
        val n = (d.name ?: "").lowercase()
        return "airpods" in n || "beats" in n || "pods" in n
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        AirPodsLink.removeListener(this)
        AirPodsLink.addListener(this)
        // Picks up the saved AirPods when Ember opens, if the channel is not open yet.
        val saved = AirPodsService.prefs(ctx).getString("address", null)
        if (saved != null && !AirPodsLink.isUp && hasPermission()) AirPodsLink.connect(ctx, saved)
        AirPodsService.sync(ctx)
    }

    override fun onCancel(arguments: Any?) {
        AirPodsLink.removeListener(this)
        sink = null
    }

    override fun dispose() {
        AirPodsLink.removeListener(this)
        sink = null
    }

    override fun onPacket(data: ByteArray) {
        main.post { sink?.success(mapOf("kind" to "packet", "data" to data)) }
    }

    override fun onLink(state: String, address: String?, error: String?) {
        main.post { sink?.success(mapOf("kind" to "link", "state" to state, "address" to address, "error" to error)) }
    }
}

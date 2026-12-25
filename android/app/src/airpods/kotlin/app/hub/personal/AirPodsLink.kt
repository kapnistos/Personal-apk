package app.hub.personal

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.media.AudioManager
import android.os.ParcelUuid
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/**
 * The one AirPods control channel (AAP over Bluetooth Classic L2CAP, PSM 0x1001) for the whole app.
 *
 * It only opens the channel, moves bytes and remembers the last message of each kind, so the Flutter
 * side (lib/apps/airpods) can be closed and reopened without losing the state. The protocol itself is
 * read in Dart. Two things are handled here because they must also work while Ember is closed:
 * pausing media when a bud comes out of an ear, and the battery line in the background notification.
 *
 * Protocol facts come from the LibrePods project's documentation (github.com/kavishdevar/librepods).
 */
object AirPodsLink {
    private const val TAG = "EmberAirPods"
    private val AAP_UUID: ParcelUuid = ParcelUuid.fromString("74ec2172-0bad-4d01-8f77-997b2be0722a")
    private const val PSM = 0x1001
    private const val TYPE_L2CAP = 3

    interface Listener {
        fun onPacket(data: ByteArray)
        fun onLink(state: String, address: String?, error: String?)
    }

    private val listeners = CopyOnWriteArraySet<Listener>()
    private val writer = Executors.newSingleThreadExecutor()
    private val lock = Any()

    @Volatile private var socket: BluetoothSocket? = null
    @Volatile var address: String? = null
        private set
    @Volatile var state: String = "closed"
        private set
    @Volatile var lastError: String? = null
        private set

    /** Last message per kind (opcode, or 0x900 + id for control commands), replayed to new listeners. */
    private val cache = ConcurrentHashMap<Int, ByteArray>()

    // Ear detection pause and resume.
    @Volatile var autoPause = true
    private var lastInEar = -1
    private var pausedAtInEar = -1

    fun addListener(l: Listener) {
        listeners.add(l)
        l.onLink(state, address, lastError)
        for (p in cache.values) l.onPacket(p)
    }

    fun removeListener(l: Listener) {
        listeners.remove(l)
    }

    private fun setState(s: String, error: String? = null) {
        state = s
        lastError = error
        for (l in listeners) l.onLink(s, address, error)
    }

    val isUp: Boolean get() = state == "connected" || state == "connecting"

    /** Opens the channel to [mac] on a background thread. Does nothing if it is already open to it. */
    @SuppressLint("MissingPermission")
    fun connect(context: Context, mac: String) {
        synchronized(lock) {
            if (isUp && address == mac) return
            closeLocked()
            address = mac
            cache.clear()
            lastInEar = -1
            pausedAtInEar = -1
            setState("connecting")
        }
        val app = context.applicationContext
        Thread({ open(app, mac) }, "ember-airpods").start()
    }

    @SuppressLint("MissingPermission")
    private fun open(context: Context, mac: String) {
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null || !adapter.isEnabled) {
            fail(mac, "Bluetooth is off")
            return
        }
        var s: BluetoothSocket? = null
        var connectErr: Exception? = null
        val device = adapter.getRemoteDevice(mac)
        for (attempt in 0..1) {
            if (address != mac) return
            val candidate = try {
                createSocket(adapter, device)
            } catch (e: Exception) {
                Log.w(TAG, "socket", e)
                fail(mac, "This phone does not allow the AirPods channel (${e.javaClass.simpleName})")
                return
            }
            try {
                candidate.connect()
                s = candidate
                break
            } catch (e: Exception) {
                Log.w(TAG, "connect attempt $attempt", e)
                try { candidate.close() } catch (_: Exception) {}
                connectErr = e
                if (attempt == 0 && address == mac) SystemClock.sleep(1200)
            }
        }
        if (s == null) {
            fail(mac, connectErr?.message ?: "Could not reach the AirPods")
            return
        }
        synchronized(lock) {
            if (address != mac) {
                try { s.close() } catch (_: Exception) {}
                return
            }
            socket = s
            setState("connected")
        }
        // The opening messages: handshake, host features, ask for every notification.
        val opening = listOf(
            bytes(0x00, 0x00, 0x04, 0x00, 0x01, 0x00, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0),
            bytes(0x04, 0x00, 0x04, 0x00, 0x4D, 0x00, 0xD7, 0, 0, 0, 0, 0, 0, 0),
            bytes(0x04, 0x00, 0x04, 0x00, 0x0F, 0x00, 0xFF, 0xFF, 0xFF, 0xFF),
        )
        writer.execute {
            for (p in opening) {
                write(s, p)
                SystemClock.sleep(200)
            }
        }
        read(s, mac)
    }

    private fun read(s: BluetoothSocket, mac: String) {
        val buf = ByteArray(1024)
        try {
            val input = s.inputStream
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (n == 0) continue
                val data = buf.copyOf(n)
                handle(data)
                for (l in listeners) l.onPacket(data)
            }
        } catch (e: Exception) {
            Log.i(TAG, "read ended: ${e.message}")
        }
        synchronized(lock) {
            if (socket === s) {
                socket = null
                try { s.close() } catch (_: Exception) {}
                setState("closed")
            }
        }
    }

    private fun fail(mac: String, msg: String) {
        synchronized(lock) {
            if (address == mac) setState("failed", msg)
        }
    }

    /** Sends one message. Returns false when the channel is not open. */
    fun send(data: ByteArray): Boolean {
        val s = socket ?: return false
        writer.execute { write(s, data) }
        return true
    }

    private fun write(s: BluetoothSocket, data: ByteArray) {
        try {
            s.outputStream.write(data)
            s.outputStream.flush()
        } catch (e: Exception) {
            Log.w(TAG, "write failed: ${e.message}")
        }
    }

    fun close() {
        synchronized(lock) {
            closeLocked()
            address = null
            setState("closed")
        }
    }

    private fun closeLocked() {
        val s = socket
        socket = null
        if (s != null) try { s.close() } catch (_: Exception) {}
    }

    // --- What has to work without the Flutter side -----------------------------------------------------

    private fun handle(p: ByteArray) {
        if (p.size < 6 || p[0].toInt() != 0x04) return
        val op = p[4].toInt() and 0xFF
        val key = if (op == 0x09 && p.size > 6) 0x900 + (p[6].toInt() and 0xFF) else op
        // Speaking levels and head tracking stream constantly and are not state.
        if (op != 0x4B && op != 0x17 && op != 0x19) cache[key] = p
        if (op == 0x06 && p.size >= 8) earChanged(p[6].toInt(), p[7].toInt())
    }

    @Volatile var appContext: Context? = null

    private fun earChanged(primary: Int, secondary: Int) {
        val inEar = (if (primary == 0) 1 else 0) + (if (secondary == 0) 1 else 0)
        val before = lastInEar
        lastInEar = inEar
        val ctx = appContext ?: return
        if (!autoPause || before < 0) return
        val audio = ctx.getSystemService(AudioManager::class.java) ?: return
        if (inEar < before && audio.isMusicActive) {
            media(audio, KeyEvent.KEYCODE_MEDIA_PAUSE)
            pausedAtInEar = before
        } else if (pausedAtInEar > 0 && inEar >= pausedAtInEar) {
            pausedAtInEar = -1
            media(audio, KeyEvent.KEYCODE_MEDIA_PLAY)
        } else if (inEar == 0) {
            pausedAtInEar = -1
        }
    }

    private fun media(audio: AudioManager, code: Int) {
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
    }

    /** "L 80% · R 78% · Case 40%", or null before the first battery message. */
    fun batteryLine(): String? {
        val p = cache[0x04] ?: return null
        if (p.size < 7) return null
        val parts = mutableListOf<String>()
        val count = p[6].toInt()
        var o = 7
        for (i in 0 until count) {
            if (o + 3 >= p.size) break
            val name = when (p[o].toInt()) { 0x04 -> "L"; 0x02 -> "R"; 0x08 -> "Case"; 0x01 -> ""; else -> null }
            val level = p[o + 2].toInt() and 0xFF
            val status = p[o + 3].toInt()
            if (name != null && status != 0x04 && level <= 100) {
                parts.add(("$name $level%" + if (status == 0x01) " ⚡" else "").trim())
            }
            o += 5
        }
        return if (parts.isEmpty()) null else parts.joinToString(" · ")
    }

    // --- Socket ------------------------------------------------------------------------------------------

    /**
     * Android has no public call for a Classic L2CAP channel with a specific PSM + UUID, so try
     * createL2capSocket first and then hidden BluetoothSocket constructors across Android versions
     * (with fd = -1 and Android 14/15/16 signatures included).
     */
    @SuppressLint("DiscouragedPrivateApi", "MissingPermission")
    private fun createSocket(adapter: BluetoothAdapter, device: BluetoothDevice): BluetoothSocket {
        for (name in listOf("createL2capSocket", "createInsecureL2capSocket")) {
            try {
                val m = BluetoothDevice::class.java.getMethod(name, Integer.TYPE)
                m.isAccessible = true
                val sock = m.invoke(device, PSM) as? BluetoothSocket
                if (sock != null) return sock
            } catch (_: Exception) {}
        }
        val b = java.lang.Boolean.TYPE
        val i = Integer.TYPE
        val tries: List<Pair<Array<Class<*>>, Array<Any>>> = listOf(
            arrayOf<Class<*>>(i, i, b, b, BluetoothDevice::class.java, i, ParcelUuid::class.java, b, b) to
                arrayOf<Any>(TYPE_L2CAP, -1, true, true, device, PSM, AAP_UUID, false, false),
            arrayOf<Class<*>>(i, i, b, b, BluetoothDevice::class.java, i, ParcelUuid::class.java) to
                arrayOf<Any>(TYPE_L2CAP, -1, true, true, device, PSM, AAP_UUID),
            arrayOf<Class<*>>(BluetoothAdapter::class.java, BluetoothDevice::class.java, i, b, b, i, ParcelUuid::class.java) to
                arrayOf<Any>(adapter, device, TYPE_L2CAP, true, true, PSM, AAP_UUID),
            arrayOf<Class<*>>(BluetoothDevice::class.java, i, i, b, b, i, ParcelUuid::class.java) to
                arrayOf<Any>(device, TYPE_L2CAP, -1, true, true, PSM, AAP_UUID),
            arrayOf<Class<*>>(BluetoothDevice::class.java, i, b, b, i, ParcelUuid::class.java) to
                arrayOf<Any>(device, TYPE_L2CAP, true, true, PSM, AAP_UUID),
            arrayOf<Class<*>>(i, b, b, BluetoothDevice::class.java, i, ParcelUuid::class.java) to
                arrayOf<Any>(TYPE_L2CAP, true, true, device, PSM, AAP_UUID),
        )
        var last: Exception? = null
        for ((types, args) in tries) {
            try {
                val c = BluetoothSocket::class.java.getDeclaredConstructor(*types)
                c.isAccessible = true
                return c.newInstance(*args) as BluetoothSocket
            } catch (e: Exception) {
                last = e
            }
        }
        throw last ?: IllegalStateException("no BluetoothSocket constructor")
    }

    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
}

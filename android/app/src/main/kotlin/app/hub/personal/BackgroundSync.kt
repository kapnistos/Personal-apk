package app.hub.personal

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/// Syncing a few times a day while Ember is closed (Settings, Sync; off by default). The Dart side is
/// lib/shell/background_sync.dart.
///
/// Only one Flutter ever has the database open. Everything here runs on the main thread of Ember's one process, so
/// these two rules are enough:
///  - when the app's Flutter exists, the job asks it to sync and starts nothing itself;
///  - when the app starts during a job, the job is told to stop, and the app waits ("claim", in main.dart) until the
///    job's Flutter has closed the database before it opens it.
class BackgroundSyncJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        if (getSystemService(PowerManager::class.java).isPowerSaveMode) return false
        val app = BackgroundPlugin.live
        if (app != null) {
            app.sync { jobFinished(params, false) }
            return true
        }
        if (BackgroundRun.current != null) return false
        BackgroundRun(applicationContext) { jobFinished(params, false) }.start()
        return true
    }

    /// Wi-Fi went away, or Android wants the phone to rest. The next one comes by itself.
    override fun onStopJob(params: JobParameters): Boolean {
        BackgroundRun.current?.stop()
        return false
    }

    companion object {
        private const val ID = 8787
        private const val EVERY_MS = 4 * 60 * 60 * 1000L

        fun schedule(context: Context, on: Boolean) {
            val jobs = context.getSystemService(JobScheduler::class.java) ?: return
            if (!on) return jobs.cancel(ID)
            // Setting it again would start the four hours over at every launch.
            if (jobs.allPendingJobs.any { it.id == ID && it.intervalMillis == EVERY_MS }) return
            val job = JobInfo.Builder(ID, ComponentName(context, BackgroundSyncJob::class.java))
                .setPeriodic(EVERY_MS)
                .setPersisted(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                job.setRequiredNetwork(
                    NetworkRequest.Builder()
                        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                        // Wi-Fi with Tailscale on top counts too.
                        .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                        .build(),
                )
            } else {
                job.setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) job.setRequiresBatteryNotLow(true)
            jobs.schedule(job.build())
        }
    }
}

/// One background sync: a Flutter without a screen that opens the database, syncs, closes it and goes.
class BackgroundRun(private val context: Context, private val onDone: () -> Unit) {
    companion object {
        /// The one that runs now. Only touched on the main thread.
        var current: BackgroundRun? = null
            private set

        private const val LIMIT_MS = 3 * 60 * 1000L
        private const val GRACE_MS = 60 * 1000L
    }

    private val main = Handler(Looper.getMainLooper())
    private val waiting = mutableListOf<() -> Unit>()
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var widget: WidgetPlugin? = null
    private var stopped = false
    private var finished = false

    fun start() {
        current = this
        main.postDelayed({ stop() }, LIMIT_MS)
        // Only for a run that hangs: it had a minute to close the database after being told to stop.
        main.postDelayed({ finish() }, LIMIT_MS + GRACE_MS)
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(context)
        loader.ensureInitializationCompleteAsync(context, null, main) {
            if (stopped || finished) finish() else run(loader.findAppBundlePath())
        }
    }

    private fun run(bundle: String) {
        val e = FlutterEngine(context)
        engine = e
        // The bank keys and the app lock live in secure storage: out of reach here.
        e.plugins.remove(FlutterSecureStoragePlugin::class.java)
        widget = WidgetPlugin(context, e, background = true)
        channel = MethodChannel(e.dartExecutor.binaryMessenger, BackgroundPlugin.CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Asked right before the database is opened.
                    "begin" -> result.success(!stopped)
                    // The database is closed again. An argument of false: this device should not sync by itself.
                    "finished" -> {
                        if (call.arguments == false) BackgroundSyncJob.schedule(context, false)
                        result.success(null)
                        main.post { finish() }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(bundle, "backgroundSync"))
    }

    /// Asks the run to close the database and end; it says "finished" when it has.
    fun stop() {
        if (stopped) return
        stopped = true
        channel?.invokeMethod("stop", null)
    }

    /// Calls [then] once this run is over.
    fun whenOver(then: () -> Unit) {
        if (finished) then() else waiting.add(then)
    }

    private fun finish() {
        if (finished) return
        finished = true
        main.removeCallbacksAndMessages(null)
        channel?.setMethodCallHandler(null)
        widget?.dispose()
        engine?.destroy()
        engine = null
        if (current === this) current = null
        waiting.forEach { it() }
        onDone()
    }
}

/// The app's end: made with its Flutter and gone with it.
class BackgroundPlugin(context: Context, engine: FlutterEngine) {
    companion object {
        const val CHANNEL = "app.hub.personal/background"
        private const val SYNC_LIMIT_MS = 2 * 60 * 1000L

        /// The running app, if there is one.
        var live: BackgroundPlugin? = null
            private set
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
    private var over: (() -> Unit)? = null

    init {
        live = this
        BackgroundRun.current?.stop()
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "claim" -> {
                    val run = BackgroundRun.current
                    if (run == null) result.success(null) else run.whenOver { result.success(null) }
                }
                "schedule" -> {
                    BackgroundSyncJob.schedule(app, call.arguments == true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Has the running app sync, and calls [then] once, when it is done or takes too long.
    fun sync(then: () -> Unit) {
        over?.invoke()
        var told = false
        val once = {
            if (!told) {
                told = true
                over = null
                then()
            }
        }
        over = once
        main.postDelayed({ once() }, SYNC_LIMIT_MS)
        channel.invokeMethod("sync", null, object : MethodChannel.Result {
            override fun success(result: Any?) = once()
            override fun error(code: String, message: String?, details: Any?) = once()
            override fun notImplemented() = once()
        })
    }

    fun dispose() {
        if (live === this) live = null
        channel.setMethodCallHandler(null)
        over?.invoke()
    }
}

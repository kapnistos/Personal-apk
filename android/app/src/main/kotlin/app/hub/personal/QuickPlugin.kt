package app.hub.personal

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/// Quick capture: the shortcuts on a long press of the Ember icon (QuickActivity) and the "Add task" tile in Quick
/// Settings (QuickTileService) open MainActivity with one of [TASK], [NOTE] or [EXPENSE], and the buttons on the home screen
/// widgets with those or [EVENT]; the volume buttons and the "Talk to Ember" tile (TalkActivity) with [TALK]. This passes it to
/// lib/core/launch_actions.dart; one that comes before the app is ready waits here until Dart asks with "initial".
class QuickPlugin(engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    companion object {
        const val ACTION = "app.hub.personal.QUICK"
        const val EXTRA_WHAT = "what"
        const val TASK = "task"
        const val NOTE = "note"
        const val EXPENSE = "expense"
        const val EVENT = "event"
        const val TALK = "talk"
        private const val CHANNEL = "app.hub.personal/quick"

        /// Opens the one MainActivity with [what]: started if needed, brought forward if running.
        fun open(context: Context, what: String): Intent = Intent(context, MainActivity::class.java).apply {
            action = ACTION
            putExtra(EXTRA_WHAT, what)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }

        /// The long-press shortcuts. They go through QuickActivity: the launcher clears the task of a shortcut it
        /// starts, which would restart Ember if they pointed at MainActivity itself.
        fun publishShortcuts(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) return
            val manager = context.getSystemService(ShortcutManager::class.java) ?: return
            fun shortcut(what: String, label: String, icon: Int, rank: Int) = ShortcutInfo.Builder(context, what)
                .setShortLabel(label)
                .setLongLabel(label)
                .setIcon(Icon.createWithResource(context, icon))
                .setRank(rank)
                .setIntent(
                    Intent(context, QuickActivity::class.java).apply {
                        action = ACTION
                        putExtra(EXTRA_WHAT, what)
                    },
                )
                .build()
            try {
                manager.dynamicShortcuts = listOf(
                    shortcut(TASK, "New task", R.drawable.ic_shortcut_task, 0),
                    shortcut(NOTE, "New note", R.drawable.ic_shortcut_note, 1),
                    shortcut(EXPENSE, "Add expense", R.drawable.ic_shortcut_expense, 2),
                )
            } catch (_: Exception) {
                // Some launchers limit how often shortcuts change; the ones set last time stay.
            }
        }
    }

    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
    private var pending: String? = null
    private var listening = false

    init {
        channel.setMethodCallHandler(this)
    }

    /// Called with the intent that started the activity and with every later one.
    fun handle(intent: Intent?) {
        if (intent == null || intent.action != ACTION) return
        // Reopened from Recents: it was already dealt with.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val what = intent.getStringExtra(EXTRA_WHAT) ?: return
        // Taken, so turning the phone or coming back to the app doesn't open it again.
        intent.action = Intent.ACTION_MAIN
        intent.removeExtra(EXTRA_WHAT)
        if (listening) channel.invokeMethod("open", what) else pending = what
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initial" -> {
                listening = true
                result.success(pending)
                pending = null
            }
            // The panel over another app closed.
            "leave" -> {
                (EmberEngine.activity as? TalkOverActivity)?.finish()
                result.success(null)
            }
            "shortcutSettings" -> {
                try {
                    EmberEngine.activity?.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                } catch (_: ActivityNotFoundException) {
                    // A device without that page.
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /// Tells Ember whether only its talk panel shows, over another app.
    fun over(on: Boolean) = channel.invokeMethod("over", on)

    /// Tells Ember that it left its window, and what belonged to that window is gone: a fingerprint prompt, a web page.
    fun left() = channel.invokeMethod("left", null)

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}

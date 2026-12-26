package app.hub.personal

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterFragmentActivity

/// What Ember's two windows share: both show the one running Ember, and tell [EmberEngine] while they wait for an answer
/// from another screen (a chosen file, a permission), as that answer comes to this window alone.
/// A FragmentActivity so the app lock can show the system fingerprint and face prompt (local_auth).
abstract class EmberWindow : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        EmberEngine.prepare(this)
        super.onCreate(savedInstanceState)
    }

    override fun getCachedEngineId(): String = EmberEngine.ID

    @Deprecated("Deprecated in Java")
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        // Below zero nobody waits for a result: a plain startActivity comes through here too.
        if (requestCode >= 0) EmberEngine.asked(this, requestCode)
        try {
            @Suppress("DEPRECATION")
            super.startActivityForResult(intent, requestCode, options)
        } catch (e: RuntimeException) {
            // No app for it, say.
            EmberEngine.answered(this, requestCode)
            throw e
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        EmberEngine.answered(this, requestCode)
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        EmberEngine.answered(this, requestCode, permission = true)
        if (EmberEngine.onPermissionResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}

package app.hub.personal

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/// The "Talk to Ember" tile in Quick Settings: opens the same panel as holding both volume buttons, over the app that is
/// in front (see [TalkActivity]).
class TalkTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        qsTile?.apply {
            state = Tile.STATE_INACTIVE
            updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        // On the lock screen the phone is unlocked first; Ember's own app lock still asks after that.
        if (isLocked) unlockAndRun { talk() } else talk()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun talk() {
        val open = Intent(this, TalkActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, open, flags))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(open)
        }
    }
}

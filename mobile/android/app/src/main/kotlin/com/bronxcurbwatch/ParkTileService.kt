package com.bronxcurbwatch

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile "Save parking spot". Confirm-only: tapping it opens the app, which asks before saving anything.
 * The tile has a fixed label and no state, so a locked phone's shade shows nothing about where you are or where you parked.
 * It must be exported for the system to bind it; BIND_QUICK_SETTINGS_TILE restricts binding to the system.
 */
class ParkTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        qsTile?.let {
            it.state = Tile.STATE_INACTIVE
            it.updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        // Needs an unlocked phone: the confirmation and the position reading happen only after you unlock it.
        unlockAndRun { launchConfirm() }
    }

    private fun launchConfirm() {
        val i = Intent(this, MainActivity::class.java)
            .setAction(MainActivity.ACTION_CONFIRM_PARK)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (Build.VERSION.SDK_INT >= 34) {
            val pi = PendingIntent.getActivity(this, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(i)
        }
    }
}

package com.marvelapps.convoy.location

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Starts sharing as soon as the car (and its Android user) boots, so cars that nobody opens the
 * app on still report where they are. Needs background location ("Allow all the time").
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val bg = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_BACKGROUND_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        if (!bg) {
            Log.i("BootReceiver", "No background location permission; sharing starts when the app is opened")
            return
        }
        runCatching { LocationShareService.start(context) }
            .onFailure { Log.w("BootReceiver", "Could not start location sharing", it) }
    }
}

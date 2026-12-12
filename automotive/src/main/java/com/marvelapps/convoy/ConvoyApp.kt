package com.marvelapps.convoy

import android.app.Application
import com.google.firebase.Firebase
import com.google.firebase.database.database
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.maplibre.android.MapLibre

class ConvoyApp : Application() {

    /** Lives as long as the process; the fleet sync and location sharing hang off this. */
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    override fun onCreate() {
        super.onCreate()
        // Keep last-known pins and queue location writes while the car has no signal (garages, tunnels).
        Firebase.database.setPersistenceEnabled(true)
        MapLibre.getInstance(this)
    }
}

package com.marvelapps.convoy

import android.annotation.SuppressLint
import android.app.Application
import android.provider.Settings
import com.google.firebase.Firebase
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.auth.auth
import com.google.firebase.functions.functions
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
        deviceKey = hashedDeviceKey()
        if (BuildConfig.EMULATOR_HOST.isNotEmpty()) useLocalEmulators(BuildConfig.EMULATOR_HOST)
        // Keep last-known pins and queue location writes while the car has no signal (garages, tunnels).
        Firebase.database.setPersistenceEnabled(true)
        MapLibre.getInstance(this)
        com.marvelapps.convoy.data.ServerClock.start()
        com.marvelapps.convoy.net.Connectivity.start(this)
        com.marvelapps.convoy.data.Diagnostics.start(this, appScope)
        com.marvelapps.convoy.alerts.RequestAlerts.start(this, appScope)
    }

    /**
     * Screenshots build only: the same app, on the local Firebase emulators (project demo-convoy,
     * the ports in ios-native/tools/emulators.sh). FirebaseInitProvider is removed from that build's
     * manifest, so Firebase starts here, before anything touches it.
     */
    private fun useLocalEmulators(host: String) {
        val real = FirebaseOptions.fromResource(this) ?: error("google-services.json values missing")
        val local = FirebaseOptions.Builder(real)
            .setProjectId("demo-convoy")
            .setApiKey("AIzaSyLOCAL-EMULATOR-ONLY-0000000000000")
            // Straight at the emulator, namespace in the URL (as friends.js does): with a
            // *.firebaseio.com URL and useEmulator, the emulator drops the car's connection.
            .setDatabaseUrl("http://$host:9010?ns=demo-convoy")
            .build()
        FirebaseApp.initializeApp(this, local)
        Firebase.auth.useEmulator(host, 9109)
        Firebase.functions.useEmulator(host, 5011)
    }

    /**
     * A hash of this install's ANDROID_ID: the same car keeps the same key across reinstalls and
     * cleared data (unlike the anonymous sign-in), so the server can spot a re-added car. Hashed so
     * the raw ID never leaves the car.
     */
    @SuppressLint("HardwareIds")
    private fun hashedDeviceKey(): String? {
        val raw = Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: return null
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest("convoy:$raw".toByteArray())
        return digest.joinToString("") { "%02x".format(it) }.take(32)
    }

    companion object {
        @Volatile var deviceKey: String? = null
            private set
    }
}

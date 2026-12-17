package com.marvelapps.convoy.location

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleService
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.ConvoyApp
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Follows this car's GNSS position while the head unit is on. The position only leaves the car
 * while the driver is sharing and this car is the session's publisher (ConvoyBackend.publish);
 * otherwise it is used only to show this car on its own map.
 */
class LocationShareService : LifecycleService(), LocationListener {

    private var lastSent: Location? = null
    private var listening = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)
        Log.i(TAG, "onStartCommand: fine location granted=${hasLocationPermission(this)}")
        if (!hasLocationPermission(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        ServiceCompat.startForeground(
            this, NOTIF_ID, buildNotification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        )
        if (!listening) {
            listening = true
            ConvoyBackend.start((application as ConvoyApp).appScope)
            lifecycleScope.launch {
                ConvoyBackend.uid.filterNotNull().first()
                startUpdates()
            }
            // Keep the notification's buttons in step with sharing: start one, or +1 hour / Stop.
            lifecycleScope.launch {
                combine(ConvoyBackend.grants, ConvoyBackend.blocked) { g, _ -> g }.collect {
                    getSystemService(NotificationManager::class.java).notify(NOTIF_ID, buildNotification())
                }
            }
        }
        return START_STICKY
    }

    @Suppress("MissingPermission")
    private fun startUpdates() {
        val lm = getSystemService(LocationManager::class.java)
        val all = lm.allProviders
        Log.i(TAG, "Location enabled=${runCatching { lm.isLocationEnabled }.getOrNull()} providers=" +
            all.joinToString { "$it:${runCatching { lm.isProviderEnabled(it) }.getOrDefault(false)}" })
        // Always listen to GPS, even if it reports "off" right now: updates start once it's turned on.
        val wanted = listOf(LocationManager.GPS_PROVIDER, "fused", LocationManager.NETWORK_PROVIDER).filter { it in all }
        if (wanted.isEmpty()) Log.w(TAG, "No usable location provider on this device")
        wanted.forEach { p ->
            runCatching {
                lm.getLastKnownLocation(p)?.let { onLocationChanged(it) }
                lm.requestLocationUpdates(p, MIN_INTERVAL_MS, 0f, this, Looper.getMainLooper())
            }.onFailure { Log.w(TAG, "Couldn't listen to $p", it) }
        }
    }

    override fun onProviderDisabled(provider: String) {
        Log.w(TAG, "Provider $provider turned off")
    }

    override fun onProviderEnabled(provider: String) {
        Log.i(TAG, "Provider $provider turned on")
    }

    override fun onLocationChanged(location: Location) {
        Log.d(TAG, "Fix from ${location.provider}: ${location.latitude}, ${location.longitude} ±${location.accuracy}m")
        ConvoyBackend.reportLocalFix(location)
        if (!ConvoyBackend.isPublisher) { lastSent = null; return }
        val prev = lastSent
        val elapsed = if (prev == null) Long.MAX_VALUE else location.time - prev.time
        val moved = if (prev == null) Float.MAX_VALUE else prev.distanceTo(location)
        val worseFix = prev != null && location.accuracy > prev.accuracy * 3 && elapsed < HEARTBEAT_MS
        if (worseFix) return
        // Real time while driving, quiet while parked.
        if (elapsed >= MIN_INTERVAL_MS && (moved >= MIN_DISTANCE_M || elapsed >= HEARTBEAT_MS)) {
            ConvoyBackend.publish(location)
            lastSent = location
        }
    }

    override fun onDestroy() {
        getSystemService(LocationManager::class.java).removeUpdates(this)
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        // Low, not min: min-importance notifications hide their buttons on most head units.
        nm.deleteNotificationChannel(OLD_CHANNEL)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.notif_channel), NotificationManager.IMPORTANCE_LOW)
        )
        val grants = ConvoyBackend.grants.value
        val builder = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_car)
            .setContentTitle(getString(R.string.app_name))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
        if (grants.isEmpty()) {
            builder.setContentText(getString(R.string.notif_text))
                .addAction(0, getString(R.string.notif_share_drive), ShareActions.pending(this, ShareActions.DRIVE))
                .addAction(0, getString(R.string.notif_share_hour), ShareActions.pending(this, ShareActions.HOUR))
        } else {
            val hourly = grants.values.filter { it.scope == "hour" }
            builder.setContentText(getString(if (hourly.isEmpty()) R.string.notif_sharing_drive else R.string.notif_sharing_hour, grants.size))
            if (hourly.isNotEmpty()) {
                // Counts down to the first 1-hour share ending.
                builder.setShowWhen(true).setWhen(hourly.minOf { it.expiresAt })
                    .setUsesChronometer(true).setChronometerCountDown(true)
                    .addAction(0, getString(R.string.notif_add_hour), ShareActions.pending(this, ShareActions.EXTEND))
            }
            builder.addAction(0, getString(R.string.stop), ShareActions.pending(this, ShareActions.STOP))
        }
        return builder.build()
    }

    companion object {
        private const val TAG = "LocationShare"
        private const val OLD_CHANNEL = "location_share"
        private const val CHANNEL = "convoy_status"
        private const val NOTIF_ID = 42
        private const val MIN_INTERVAL_MS = 2_000L
        private const val MIN_DISTANCE_M = 10f
        private const val HEARTBEAT_MS = 60_000L

        fun hasLocationPermission(ctx: Context) =
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED

        fun start(ctx: Context) {
            if (!hasLocationPermission(ctx)) return
            ContextCompat.startForegroundService(ctx, Intent(ctx, LocationShareService::class.java))
        }
    }
}

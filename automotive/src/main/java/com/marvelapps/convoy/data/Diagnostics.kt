package com.marvelapps.convoy.data

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import com.google.firebase.Firebase
import com.google.firebase.database.DatabaseReference
import com.google.firebase.database.ServerValue
import com.google.firebase.database.database
import com.marvelapps.convoy.BuildConfig
import com.marvelapps.convoy.net.Connectivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * A small health report each car keeps on the server, so a car that can't be plugged in (no adb,
 * not a debug build) can still be diagnosed: `diag/{acct}/{deviceUid}`. Written when the car
 * connects, when something important changes, and once a minute while the app runs. Only the
 * server can read it (see firebase/tools/diag.sh). Nothing in it is a position.
 */
object Diagnostics {
    private const val TAG = "Diagnostics"

    @Volatile private var lastFixAt = 0L          // server clock
    @Volatile private var lastFixAccuracy = -1f
    @Volatile private var fixes = 0
    @Volatile private var lastPublishOkAt = 0L     // server clock
    @Volatile private var publishFailures = 0
    @Volatile private var lastError: String? = null
    @Volatile private var lastErrorAt = 0L
    private val startedAt = SystemClock.elapsedRealtime()
    @Volatile private var started = false

    fun fix(accuracy: Float) { lastFixAt = ServerClock.now(); lastFixAccuracy = accuracy; fixes++ }
    fun publishOk() { lastPublishOkAt = ServerClock.now() }
    fun error(what: String, e: Throwable?) {
        lastError = "$what: ${e?.javaClass?.simpleName ?: ""} ${e?.message ?: ""}".take(300)
        lastErrorAt = ServerClock.now()
        if (what.startsWith("publish")) publishFailures++
        Log.w(TAG, lastError!!)
    }

    fun start(ctx: Context, scope: CoroutineScope) {
        if (started) return
        started = true
        val app = ctx.applicationContext
        scope.launch {
            // Report at once on anything important, and once a minute regardless.
            launch {
                combine(ConvoyBackend.account, ConvoyBackend.session, ConvoyBackend.pending, Connectivity.status) { a, s, p, o -> "$a|${s?.id}|${p?.id}|$o" }
                    .distinctUntilChanged()
                    .collect { write(app) }
            }
            while (isActive) { delay(60_000); write(app) }
        }
    }

    private var onDisconnectSetFor: String? = null

    private fun write(ctx: Context) {
        val acct = (ConvoyBackend.account.value as? ConvoyBackend.Account.Ready)?.acct ?: return
        val uid = ConvoyBackend.uid.value ?: return
        val ref: DatabaseReference = Firebase.database.getReference("diag/$acct/$uid")
        if (onDisconnectSetFor != "$acct/$uid") {
            // The server records when this car drops off, even if the app never gets to say so.
            ref.child("connected").onDisconnect().setValue(false)
            ref.child("disconnectedAt").onDisconnect().setValue(ServerValue.TIMESTAMP)
            onDisconnectSetFor = "$acct/$uid"
        }
        val session = ConvoyBackend.session.value
        val report = mapOf(
            "at" to ServerValue.TIMESTAMP,
            "connected" to true,
            "app" to "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            "device" to "${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}",
            "clockOffsetMs" to (ServerClock.now() - System.currentTimeMillis()),
            "online" to Connectivity.online.value,
            "connection" to Connectivity.status.value.name,
            "network" to Connectivity.transports.ifEmpty { "none" },
            "networkValidated" to Connectivity.validated,
            "locationFine" to granted(ctx, Manifest.permission.ACCESS_FINE_LOCATION),
            "locationBackground" to granted(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION),
            "fixes" to fixes,
            "lastFixAt" to lastFixAt,
            "lastFixAccuracy" to lastFixAccuracy.toDouble(),
            "sessionId" to session?.id,
            "isPublisher" to ConvoyBackend.isPublisher,
            "sessionPublisher" to session?.publisher,
            "lastPublishOkAt" to lastPublishOkAt,
            "publishFailures" to publishFailures,
            "pending" to ConvoyBackend.pending.value?.let { "${it.action} ${it.id}" },
            "lastError" to lastError,
            "lastErrorAt" to lastErrorAt,
            "uptimeMin" to ((SystemClock.elapsedRealtime() - startedAt) / 60_000),
        )
        ref.setValue(report).addOnFailureListener { Log.w(TAG, "Couldn't write the health report", it) }
    }

    private fun granted(ctx: Context, perm: String) =
        ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
}

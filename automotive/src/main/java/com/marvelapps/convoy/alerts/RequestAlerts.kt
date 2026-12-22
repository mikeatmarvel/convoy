package com.marvelapps.convoy.alerts

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.util.Log
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.marvelapps.convoy.BuildConfig
import com.marvelapps.convoy.ConvoyApp
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await

/**
 * The one notification the server sends this car: someone wants to connect. Same rules and words as
 * the iPhone app's.
 *
 * Android Automotive only pops up calls, messages and navigation, and this is none of those, so it
 * waits quietly in the car's notification list. With Convoy on screen Android shows none at all; the
 * request is a row on the main screen. Tapping the notification opens Convoy with [requestFrom]'s extras.
 */
object RequestAlerts {
    /** Also in the manifest, as Firebase Messaging's default channel. */
    private const val CHANNEL = "requests"
    private const val TAG = "RequestAlerts"
    private const val ADDRESS = "address"
    private var scope: CoroutineScope? = null

    fun start(ctx: Context, appScope: CoroutineScope) {
        ctx.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, ctx.getString(R.string.alerts_channel), NotificationManager.IMPORTANCE_DEFAULT)
        )
        scope = appScope
        appScope.launch {
            combine(ConvoyBackend.account, ConvoyBackend.uid) { account, uid -> account to uid }.collect { refresh(ctx) }
        }
    }

    fun allowed(ctx: Context) = ctx.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    /**
     * Tells the server where to send this car's notifications, or takes that back when they're off or
     * the @name left this car. Call it whenever either may have changed.
     */
    fun refresh(ctx: Context) {
        // Firebase Messaging can't reach the local emulators.
        if (BuildConfig.EMULATOR_HOST.isNotEmpty()) return
        val uid = ConvoyBackend.uid.value ?: return
        val account = ConvoyBackend.account.value
        if (account is ConvoyBackend.Account.Loading) return
        val prefs = ctx.getSharedPreferences("alerts", Context.MODE_PRIVATE)
        val old = prefs.getString(ADDRESS, null)
        if (account is ConvoyBackend.Account.None || !allowed(ctx)) {
            if (old != null) { ConvoyBackend.setAlertAddress(uid, old, false); prefs.edit().remove(ADDRESS).apply() }
            return
        }
        scope?.launch {
            val address = runCatching { FirebaseMessaging.getInstance().token.await() }
                .onFailure { Log.w(TAG, "No notification address", it) }.getOrNull() ?: return@launch
            // The @name may have left while Firebase answered.
            if (ConvoyBackend.account.value !is ConvoyBackend.Account.Ready) return@launch
            if (old != null && old != address) ConvoyBackend.setAlertAddress(uid, old, false)
            ConvoyBackend.setAlertAddress(uid, address, true)
            prefs.edit().putString(ADDRESS, address).apply()
        }
    }

    /** Convoy is open and shows the requests itself. Leaves the sharing notification alone. */
    fun clear(ctx: Context) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.activeNotifications.filter { it.notification.channelId == CHANNEL }.forEach { nm.cancel(it.tag, it.id) }
    }

    /** Who a tapped notification is about, or null for any other way of opening Convoy. */
    fun requestFrom(intent: Intent?): String? = requestFrom(intent?.getStringExtra("type"), intent?.getStringExtra("acct"))

    fun requestFrom(type: String?, acct: String?): String? = acct?.takeIf { type == "request" && it.isNotBlank() }
}

class AlertService : FirebaseMessagingService() {
    /** Firebase gave this car a new address. */
    override fun onNewToken(token: String) {
        val app = application as ConvoyApp
        app.appScope.launch { RequestAlerts.refresh(app) }
    }
}

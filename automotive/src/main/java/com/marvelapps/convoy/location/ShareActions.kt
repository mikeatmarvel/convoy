package com.marvelapps.convoy.location

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import android.widget.Toast
import com.marvelapps.convoy.ConvoyApp
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.launch

/**
 * Who "Share" reaches. By default everyone this car is connected to (they follow each other);
 * the driver can switch people off in Settings › Share with, and that choice is kept on the car.
 * Shares are always for this drive.
 */
object ShareDefaults {
    private const val PREFS = "share"
    private const val EXCLUDED = "excluded"

    fun excluded(ctx: Context): Set<String> = prefs(ctx).getStringSet(EXCLUDED, emptySet())?.toSet() ?: emptySet()

    fun isIncluded(ctx: Context, acct: String) = acct !in excluded(ctx)

    fun setIncluded(ctx: Context, acct: String, on: Boolean) {
        val now = if (on) excluded(ctx) - acct else excluded(ctx) + acct
        prefs(ctx).edit().putStringSet(EXCLUDED, now).apply()
    }

    /** Everyone Share will reach right now. */
    fun audience(ctx: Context): List<String> =
        (ConvoyBackend.connections.value - excluded(ctx) - ConvoyBackend.blocked.value).toList()

    /**
     * Share this drive with the default audience. Returns at once: the request goes straight to the
     * database (queued if offline) and the answer arrives on ConvoyBackend.answers.
     * @return false when there's nobody to share with.
     */
    fun shareNow(ctx: Context): Boolean {
        val who = audience(ctx)
        if (who.isEmpty()) return false
        LocationShareService.start(ctx)
        ConvoyBackend.requestShare(who)
        return true
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

/** The buttons on Convoy's notification: "Share this drive" when not sharing, "Stop" while sharing. */
object ShareActions {
    const val DRIVE = "com.marvelapps.convoy.action.SHARE_DRIVE"
    const val STOP = "com.marvelapps.convoy.action.STOP"

    fun pending(ctx: Context, action: String): PendingIntent {
        val broadcast = Intent(ctx, ShareActionReceiver::class.java).setAction(action)
        return PendingIntent.getBroadcast(ctx, action.hashCode(), broadcast, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}

class ShareActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as ConvoyApp
        val done = goAsync()
        ConvoyBackend.start(app.appScope)
        app.appScope.launch {
            try {
                when (intent.action) {
                    ShareActions.DRIVE -> toast(
                        app,
                        when {
                            !ShareDefaults.shareNow(app) -> app.getString(R.string.share_nobody)
                            !com.marvelapps.convoy.net.Connectivity.online.value -> app.getString(R.string.share_when_online)
                            else -> app.getString(R.string.share_starting)
                        },
                    )
                    ShareActions.STOP -> {
                        ConvoyBackend.requestStop()
                        toast(app, app.getString(R.string.notif_stopped))
                    }
                }
            } catch (e: Exception) {
                Log.w("ShareActions", "Notification action failed", e)
            } finally {
                done.finish()
            }
        }
    }

    private fun toast(ctx: Context, text: String) = Toast.makeText(ctx, text, Toast.LENGTH_LONG).show()
}

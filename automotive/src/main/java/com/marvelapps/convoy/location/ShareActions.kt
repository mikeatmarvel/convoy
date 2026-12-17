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

    data class Outcome(val active: Int, val invited: Int, val nobody: Boolean, val limited: Boolean)

    /** Share this drive with the default audience. */
    suspend fun shareNow(ctx: Context): Outcome {
        val who = audience(ctx)
        if (who.isEmpty()) return Outcome(0, 0, nobody = true, limited = false)
        val results = ConvoyBackend.startShare(who, "drive")
        val active = results.values.count { it == "active" }
        val invited = results.values.count { it == "invited" }
        if (active + invited > 0) LocationShareService.start(ctx)
        return Outcome(active, invited, nobody = false, limited = results.values.any { it == "rate-limited" })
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
                    ShareActions.DRIVE -> {
                        val o = runCatching { ShareDefaults.shareNow(app) }.getOrNull()
                        toast(
                            app,
                            when {
                                o == null -> app.getString(R.string.share_failed)
                                o.nobody -> app.getString(R.string.share_nobody)
                                o.active > 0 -> app.getString(R.string.shared_with_n, o.active)
                                o.invited > 0 -> app.getString(R.string.invite_sent)
                                o.limited -> app.getString(R.string.invites_limited)
                                else -> app.getString(R.string.share_failed)
                            },
                        )
                    }
                    ShareActions.STOP -> runCatching { ConvoyBackend.stopShare(null) }
                        .onSuccess { toast(app, app.getString(R.string.notif_stopped)) }
                        .onFailure { toast(app, app.getString(R.string.try_again)) }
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

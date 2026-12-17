package com.marvelapps.convoy.location

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import android.widget.Toast
import androidx.car.app.activity.CarAppActivity
import com.marvelapps.convoy.ConvoyApp
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.launch

/**
 * The buttons on Convoy's notification: "This drive" and "1 hour" when not sharing, "+1 hour" and
 * "Stop" while sharing. A share from the notification goes to the same people as the last share
 * from the car screen; until there is a last share, the buttons open the Share screen instead.
 */
object ShareActions {
    const val DRIVE = "com.marvelapps.convoy.action.SHARE_DRIVE"
    const val HOUR = "com.marvelapps.convoy.action.SHARE_HOUR"
    const val EXTEND = "com.marvelapps.convoy.action.EXTEND"
    const val STOP = "com.marvelapps.convoy.action.STOP"

    /** Extra on the car app's launch intent: open the Share screen with this scope picked. */
    const val EXTRA_SHARE_SCOPE = "convoy_share_scope"

    private const val PREFS = "share"
    private const val LAST = "last_recipients"

    /** Who the car shared with last time (accounts), kept on the car only. */
    fun lastRecipients(ctx: Context): Set<String> =
        prefs(ctx).getStringSet(LAST, emptySet())?.toSet() ?: emptySet()

    fun remember(ctx: Context, who: Collection<String>) {
        if (who.isNotEmpty()) prefs(ctx).edit().putStringSet(LAST, who.toSet()).apply()
    }

    /** The intent for one of the buttons. */
    fun pending(ctx: Context, action: String): PendingIntent {
        val scope = when (action) { DRIVE -> "drive"; HOUR -> "hour"; else -> null }
        val usable = lastRecipients(ctx) - ConvoyBackend.blocked.value
        return if (scope != null && usable.isEmpty()) {
            // Nobody to share with yet: open the Share screen on the car so the driver picks.
            val open = Intent(ctx, CarAppActivity::class.java)
                .setAction(action)
                .putExtra(EXTRA_SHARE_SCOPE, scope)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            PendingIntent.getActivity(ctx, action.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        } else {
            val broadcast = Intent(ctx, ShareActionReceiver::class.java).setAction(action)
            PendingIntent.getBroadcast(ctx, action.hashCode(), broadcast, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
    }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

class ShareActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext as ConvoyApp
        val done = goAsync()
        ConvoyBackend.start(app.appScope)
        app.appScope.launch {
            try {
                when (intent.action) {
                    ShareActions.DRIVE, ShareActions.HOUR -> {
                        val scope = if (intent.action == ShareActions.HOUR) "hour" else "drive"
                        val who = (ShareActions.lastRecipients(app) - ConvoyBackend.blocked.value).toList()
                        val results = runCatching { ConvoyBackend.startShare(who, scope) }.getOrDefault(emptyMap())
                        val active = results.values.count { it == "active" }
                        val invited = results.values.count { it == "invited" }
                        if (active + invited > 0) LocationShareService.start(app)
                        toast(
                            app,
                            when {
                                active > 0 -> app.getString(R.string.shared_with_n, active)
                                invited > 0 -> app.getString(R.string.invite_sent)
                                else -> app.getString(R.string.share_failed)
                            },
                        )
                    }
                    ShareActions.EXTEND -> runCatching { ConvoyBackend.extendShare() }
                        .onSuccess { toast(app, app.getString(R.string.notif_added_hour)) }
                        .onFailure { toast(app, app.getString(R.string.try_again)) }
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

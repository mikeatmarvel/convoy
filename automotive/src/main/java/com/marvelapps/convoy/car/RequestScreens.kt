package com.marvelapps.convoy.car

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.alerts.RequestAlerts
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.net.Connectivity
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch

/**
 * Someone added this car and waits for an answer: Approve or No thanks, as on iPhone. Approving
 * connects both ways, so Share reaches them from then on. Someone who only offered to share gets
 * [InviteScreen] instead.
 */
class RequestScreen(carContext: CarContext, private val from: String) : Screen(carContext) {
    private var busy = false
    /** Opened by a notification, the lists may still be on their way. */
    private var waited = false

    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    merge(ConvoyBackend.followers, ConvoyBackend.following, ConvoyBackend.invites, ConvoyBackend.profiles).collect { update() }
                }
                launch { delay(LOADING_MS); waited = true; invalidate() }
            }
        }
    }

    private fun update() {
        if (busy) return
        if (from !in ConvoyBackend.waiting() && from in ConvoyBackend.invites.value) {
            screenManager.push(InviteScreen(carContext, from))
            finish()
        } else invalidate()
    }

    override fun onGetTemplate(): Template {
        val title = carContext.getString(R.string.request_title)
        val waiting = from in ConvoyBackend.waiting()
        val profile = ConvoyBackend.profiles.value[from]
        if (busy || ((!waiting || profile == null) && !waited)) {
            return MessageTemplate.Builder(title).setLoading(true).setTitle(title).setHeaderAction(Action.BACK).build()
        }
        if (!waiting || profile == null) {
            val text = if (Connectivity.online.value) R.string.request_gone else R.string.offline_text
            return MessageTemplate.Builder(carContext.getString(text)).setTitle(title).setHeaderAction(Action.BACK).build()
        }
        val who = listOfNotNull(profile.at, profile.driverFirst).joinToString(" · ")
        return MessageTemplate.Builder(carContext.getString(R.string.request_text, who))
            .setTitle(title)
            .setHeaderAction(Action.BACK)
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.decline)).setOnClickListener { answer(approve = false) }.build()
            )
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.approve))
                    .setFlags(Action.FLAG_PRIMARY).setBackgroundColor(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
                    .setOnClickListener { answer(approve = true) }
                    .build()
            )
            .build()
    }

    private fun answer(approve: Boolean) {
        if (busy) return
        busy = true
        invalidate()
        val name = ConvoyBackend.profiles.value[from]?.let { it.driverFirst ?: it.at } ?: "…"
        lifecycleScope.launch {
            runCatching {
                val offered = from in ConvoyBackend.invites.value
                if (approve) {
                    // An offer that ended in the meantime doesn't matter: they also asked to connect.
                    if (offered) runCatching { ConvoyBackend.acceptInvite(from) }
                    ConvoyBackend.follow(from)
                } else {
                    if (offered) ConvoyBackend.declineInvite(from)
                    ConvoyBackend.removeFollower(from)
                }
            }.onSuccess {
                if (approve) CarToast.makeText(carContext, carContext.getString(R.string.request_approved, name), CarToast.LENGTH_SHORT).show()
                finish()
            }.onFailure {
                busy = false
                CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show()
                invalidate()
            }
        }
    }

    private companion object { const val LOADING_MS = 6_000L }
}

/** Everyone waiting for an answer, when there's more than one. */
class RequestsScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.followers, ConvoyBackend.following, ConvoyBackend.profiles, ConvoyBackend.blocked).collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val list = ItemList.Builder().setNoItemsMessage(carContext.getString(R.string.requests_none))
        ConvoyBackend.waiting().mapNotNull { a -> ConvoyBackend.profiles.value[a]?.let { a to it } }.sortedBy { it.second.handle }.forEach { (acct, p) ->
            list.addItem(
                Row.Builder()
                    .setTitle(listOfNotNull(p.at, p.driverFirst).joinToString(" · "))
                    .addText(carContext.getString(R.string.invite_row_text))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(RequestScreen(carContext, acct)) }
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.request_title))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

/** Settings › Notifications, while they're off. Android's question once, then only its settings can change it. */
fun turnOnNotifications(carContext: CarContext, done: () -> Unit) {
    val prefs = carContext.getSharedPreferences("consent", Context.MODE_PRIVATE)
    if (Build.VERSION.SDK_INT >= 33 && !prefs.getBoolean("notif_asked", false)) {
        prefs.edit().putBoolean("notif_asked", true).apply()
        carContext.requestPermissions(listOf(Manifest.permission.POST_NOTIFICATIONS)) { _, _ ->
            RequestAlerts.refresh(carContext.applicationContext)
            done()
        }
        return
    }
    val notifications = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, carContext.packageName)
    val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", carContext.packageName, null))
    for (intent in listOf(notifications, details)) {
        if (runCatching { carContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess) return
    }
    CarToast.makeText(carContext, R.string.alerts_settings_hint, CarToast.LENGTH_LONG).show()
}

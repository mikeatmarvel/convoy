package com.marvelapps.convoy.car

import com.marvelapps.convoy.location.ShareDefaults
import androidx.activity.OnBackPressedCallback
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.model.Toggle
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch

private val CarContext.brandColor get() = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)

/**
 * Someone wants to share their location with this car. Accepting only lets this car see them;
 * sharing back is a separate tap ("Share back").
 */
class InviteScreen(carContext: CarContext, private val owner: String) : Screen(carContext) {
    private var accepted = false
    private var busy = false

    override fun onGetTemplate(): Template {
        val profile = ConvoyBackend.profiles.value[owner]
        val who = listOfNotNull(profile?.at, profile?.driverFirst).joinToString(" · ").ifBlank { "…" }
        val name = profile?.let { it.driverFirst ?: it.at } ?: "…"
        if (busy) return MessageTemplate.Builder(carContext.getString(R.string.invite_title)).setLoading(true)
            .setTitle(carContext.getString(R.string.invite_title)).setHeaderAction(Action.BACK).build()

        if (accepted) {
            return MessageTemplate.Builder(carContext.getString(R.string.accepted_text, name))
                .setTitle(carContext.getString(R.string.accepted_title, name))
                .setHeaderAction(Action.BACK)
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.share_mine))
                        .setOnClickListener {
                            screenManager.pop()
                            if (LocationConsent.nextStep(carContext) == LocationConsent.Step.FOREGROUND) {
                                screenManager.push(LocationPermissionScreen(carContext))
                            } else {
                                screenManager.push(ShareScreen(carContext, preselect = owner))
                            }
                        }
                        .build()
                )
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.done))
                        .setFlags(Action.FLAG_PRIMARY).setBackgroundColor(carContext.brandColor)
                        .setOnClickListener { screenManager.pop() }
                        .build()
                )
                .build()
        }

        return MessageTemplate.Builder(carContext.getString(R.string.invite_text, who))
            .setTitle(carContext.getString(R.string.invite_title))
            .setHeaderAction(Action.BACK)
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.decline))
                    .setOnClickListener { answer(accept = false) }
                    .build()
            )
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.accept, name))
                    .setFlags(Action.FLAG_PRIMARY).setBackgroundColor(carContext.brandColor)
                    .setOnClickListener { answer(accept = true) }
                    .build()
            )
            .build()
    }

    private fun answer(accept: Boolean) {
        if (busy) return
        busy = true
        invalidate()
        lifecycleScope.launch {
            val r = runCatching { if (accept) ConvoyBackend.acceptInvite(owner) else ConvoyBackend.declineInvite(owner) }
            busy = false
            r.onSuccess {
                if (accept) { accepted = true; invalidate() } else screenManager.pop()
            }.onFailure { e ->
                val gone = (e as? ConvoyBackend.CallFailed)?.reason == "invite-gone"
                CarToast.makeText(carContext, if (gone) R.string.invite_gone else R.string.try_again, CarToast.LENGTH_LONG).show()
                if (gone) screenManager.pop() else invalidate()
            }
        }
    }
}

/** Block, after one plain confirmation. */
class BlockConfirmScreen(carContext: CarContext, private val acct: String, private val handle: String) : Screen(carContext) {
    private var busy = false

    override fun onGetTemplate(): Template {
        if (busy) return MessageTemplate.Builder(carContext.getString(R.string.block_text)).setLoading(true)
            .setTitle(carContext.getString(R.string.block_title, handle)).setHeaderAction(Action.BACK).build()
        return MessageTemplate.Builder(carContext.getString(R.string.block_text))
            .setTitle(carContext.getString(R.string.block_title, handle))
            .setHeaderAction(Action.BACK)
            .addAction(Action.Builder().setTitle(carContext.getString(R.string.cancel)).setOnClickListener { screenManager.pop() }.build())
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.block))
                    .setFlags(Action.FLAG_PRIMARY)
                    .setBackgroundColor(CarColor.RED)
                    .setOnClickListener(ParkedOnlyOnClickListener.create {
                        busy = true
                        invalidate()
                        lifecycleScope.launch {
                            runCatching { ConvoyBackend.block(acct) }
                                .onSuccess {
                                    CarToast.makeText(carContext, R.string.blocked_done, CarToast.LENGTH_SHORT).show()
                                    screenManager.popToRoot()
                                }
                                .onFailure {
                                    busy = false
                                    CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show()
                                    invalidate()
                                }
                        }
                    })
                    .build()
            )
            .build()
    }
}

/** Report a car: pick a reason. Reports carry the public profile only, never location. */
class ReportScreen(carContext: CarContext, private val acct: String, private val handle: String) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        listOf(
            "spam" to R.string.report_spam, "harassment" to R.string.report_harassment,
            "impersonation" to R.string.report_impersonation, "other" to R.string.report_other,
        ).forEach { (reason, label) ->
            list.addItem(
                Row.Builder().setTitle(carContext.getString(label))
                    .setOnClickListener(ParkedOnlyOnClickListener.create { send(reason) })
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.report_title, handle))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }

    private fun send(reason: String) {
        lifecycleScope.launch {
            runCatching { ConvoyBackend.report(acct, reason) }
                .onSuccess { CarToast.makeText(carContext, R.string.report_done, CarToast.LENGTH_LONG).show(); screenManager.pop() }
                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show() }
        }
    }
}

/** Settings, kept short in the car. Phone number and drivers come in later stages. */
class SettingsScreen(carContext: CarContext, private val leave: (Screen) -> Unit) : Screen(carContext) {
    init {
        carContext.onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = leave(this@SettingsScreen)
        })
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.blocked, ConvoyBackend.myName, ConvoyBackend.followers, ConvoyBackend.grants, ConvoyBackend.invited, ConvoyBackend.connections, ConvoyBackend.profile).collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val n = ConvoyBackend.blocked.value.size
        val name = ConvoyBackend.myName.value
        val followers = ConvoyBackend.followers.value.size
        val list = ItemList.Builder()
            .addItem(
                // This car's @name: the driver's name, the number that keeps it, and taking it off this car.
                Row.Builder()
                    .setTitle(ConvoyBackend.profile.value?.at ?: carContext.getString(R.string.your_name))
                    .addText(listOfNotNull(name.first, name.last).joinToString(" ").ifBlank { carContext.getString(R.string.name_not_added) })
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(NameScreen(carContext)) }
                    .build()
            )
            .apply {
                val sharing = ConvoyBackend.grants.value.size + ConvoyBackend.invited.value.size
                if (sharing > 0) addItem(
                    Row.Builder()
                        .setTitle(carContext.getString(R.string.shared_with_n, ConvoyBackend.grants.value.size))
                        .addText(carContext.getString(R.string.sharing_with_text))
                        .setBrowsable(true)
                        .setOnClickListener { screenManager.push(SharingWithScreen(carContext)) }
                        .build()
                )
            }
            .addItem(
                // This car's pin color on everyone's map.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.pin_color_title))
                    .addText(pinColorName())
                    .setImage(
                        MapPins.swatch(ConvoyBackend.profile.value?.handle, myColor()),
                        Row.IMAGE_TYPE_SMALL, // an ICON is tinted one color by the host: the swatch went white
                    )
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(PinColorScreen(carContext)) }
                    .build()
            )
            .addItem(
                // Who ▶ on the main screen shares with: everyone connected, minus anyone switched off.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.share_with_title))
                    .addText(
                        ConvoyBackend.connections.value.let { all ->
                            val on = ShareDefaults.audience(carContext).size
                            when {
                                all.isEmpty() -> carContext.getString(R.string.share_with_nobody)
                                on == all.size -> carContext.getString(R.string.share_with_everyone, on)
                                else -> carContext.getString(R.string.share_with_some, on, all.size)
                            }
                        }
                    )
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ShareScreen(carContext)) }
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.followers_title))
                    .addText(carContext.resources.getQuantityString(R.plurals.followers_count, followers, followers))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(FollowersScreen(carContext)) }
                    .build()
            )
            .addItem(
            Row.Builder()
                .setTitle(carContext.getString(R.string.blocked_title))
                .addText(if (n == 0) carContext.getString(R.string.blocked_none) else carContext.getString(R.string.blocked_count, n))
                .setBrowsable(true)
                .setOnClickListener { screenManager.push(BlockedScreen(carContext)) }
                .build()
        )
            .apply {
                // Only while they're off: on needs no row.
                if (!com.marvelapps.convoy.alerts.RequestAlerts.allowed(carContext)) addItem(
                    Row.Builder()
                        .setTitle(carContext.getString(R.string.alerts_off_title))
                        .addText(carContext.getString(R.string.alerts_off_text))
                        .setOnClickListener(ParkedOnlyOnClickListener.create { turnOnNotifications(carContext) { invalidate() } })
                        .build()
                )
            }
            .addItem(
                // Tap to cycle: Automatic → Car's map → Convoy map.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.map_title))
                    .addText(
                        carContext.getString(
                            when (DisplayPrefs.mapMode(carContext)) {
                                "car" -> R.string.map_car
                                "convoy" -> R.string.map_convoy
                                else -> if (DisplayPrefs.hasGoogleMaps(carContext)) R.string.map_auto_car else R.string.map_auto_convoy
                            }
                        )
                    )
                    .setOnClickListener {
                        val next = when (DisplayPrefs.mapMode(carContext)) { "auto" -> "car"; "car" -> "convoy"; else -> "auto" }
                        DisplayPrefs.setMapMode(carContext, next)
                        invalidate()
                    }
                    .build()
            )
            .addItem(
                // Google Play wants the policy reachable inside the app, not only on the listing.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.privacy_title))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(PrivacyScreen(carContext)) }
                    .build()
            )
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.settings))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

private fun SettingsScreen.myColor(): Int {
    val acct = (ConvoyBackend.account.value as? ConvoyBackend.Account.Ready)?.acct ?: "self"
    return MapPins.colorOf(acct, ConvoyBackend.profile.value?.color)
}

private fun SettingsScreen.pinColorName(): String {
    val hex = PinColors.hex(myColor())
    return PinColors.PALETTE.firstOrNull { it.second.equals(hex, ignoreCase = true) }?.first ?: hex
}

/** The privacy policy, as a code to scan: many cars have no browser to open a link in. */
class PrivacyScreen(carContext: CarContext) : Screen(carContext) {
    private val url = carContext.getString(R.string.privacy_url)
    private val qr = qrIcon(url)

    override fun onGetTemplate(): Template {
        val pane = Pane.Builder()
            .setImage(qr)
            .addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.privacy_scan))
                    .addText(carContext.getString(R.string.secure_or_visit, url.substringAfter("://").trimEnd('/')))
                    .build()
            )
            .addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.privacy_location))
                    .addText(carContext.getString(R.string.privacy_location_text))
                    .build()
            )
        return PaneTemplate.Builder(pane.build())
            .setTitle(carContext.getString(R.string.privacy_title))
            .setHeaderAction(Action.BACK)
            .build()
    }
}

/** Pick this car's pin color: the same color on every car's map. */
class PinColorScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) { ConvoyBackend.profile.collect { invalidate() } }
        }
    }

    override fun onGetTemplate(): Template {
        val handle = ConvoyBackend.profile.value?.handle
        val acct = (ConvoyBackend.account.value as? ConvoyBackend.Account.Ready)?.acct ?: "self"
        val current = PinColors.hex(MapPins.colorOf(acct, ConvoyBackend.profile.value?.color))
        val list = ItemList.Builder()
        PinColors.PALETTE.forEach { (name, hex) ->
            val selected = hex.equals(current, ignoreCase = true)
            list.addItem(
                Row.Builder()
                    .setTitle(name)
                    .apply { if (selected) addText(carContext.getString(R.string.pin_color_current)) }
                    .setImage(MapPins.swatch(handle, android.graphics.Color.parseColor(hex)), Row.IMAGE_TYPE_SMALL) // not ICON: tinted
                    .setOnClickListener {
                        if (selected) return@setOnClickListener
                        // App scope: this screen closes right away, the change finishes anyway.
                        (carContext.applicationContext as com.marvelapps.convoy.ConvoyApp).appScope.launch {
                            runCatching { ConvoyBackend.setColor(hex) }
                                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_SHORT).show() }
                        }
                        screenManager.pop()
                    }
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.pin_color_title))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

/** Everyone this car blocked, with a switch to unblock. */
class BlockedScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.blocked, ConvoyBackend.profiles).collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val list = ItemList.Builder().setNoItemsMessage(carContext.getString(R.string.blocked_none))
        ConvoyBackend.blocked.value.sortedBy { ConvoyBackend.profiles.value[it]?.handle ?: it }.forEach { acct ->
            list.addItem(
                Row.Builder()
                    .setTitle(ConvoyBackend.profiles.value[acct]?.at ?: "…")
                    .addText(carContext.getString(R.string.unblock_note))
                    .setToggle(Toggle.Builder { on ->
                        if (!on) lifecycleScope.launch {
                            runCatching { ConvoyBackend.unblock(acct) }
                                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show(); invalidate() }
                        }
                    }.setChecked(true).build())
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.blocked_title))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

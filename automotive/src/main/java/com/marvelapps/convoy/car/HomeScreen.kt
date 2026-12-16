package com.marvelapps.convoy.car

import android.os.SystemClock
import androidx.car.app.AppManager
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.MapController
import androidx.car.app.navigation.model.MapWithContentTemplate
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.data.ConvoyBackend.Account
import com.marvelapps.convoy.data.Freshness
import com.marvelapps.convoy.data.Vehicle
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The main screen. The list answers three things at a glance — who is driving, who can see this
 * car, and how to stop — then lists the people sharing with this car. The map shows this car and
 * everyone sharing with it whose position is fresh.
 *
 *   @antaranfamily · Michael
 *   24 followers · Sharing with 3
 *   This drive · 12 min        Tap to stop sharing
 */
class HomeScreen(carContext: CarContext) : Screen(carContext) {

    private val renderer = MapRenderer(carContext)
    private var lastSignature = ""
    private var lastInvalidateAt = 0L
    private var pendingInvalidate: Job? = null
    private var offeredSetup = false

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onCreate(owner: LifecycleOwner) {
                carContext.getCarService(AppManager::class.java).setSurfaceCallback(renderer)
            }

            override fun onResume(owner: LifecycleOwner) = invalidate()

            override fun onDestroy(owner: LifecycleOwner) {
                carContext.getCarService(AppManager::class.java).setSurfaceCallback(null)
                renderer.release()
            }
        })

        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    merge(
                        ConvoyBackend.account, ConvoyBackend.profile, ConvoyBackend.grants, ConvoyBackend.session,
                        ConvoyBackend.shared, ConvoyBackend.profiles, ConvoyBackend.localFix,
                        ConvoyBackend.invited, ConvoyBackend.invites,
                    ).collect {
                        renderer.setVehicles(pins())
                        offerSetupOnce()
                        maybeInvalidate()
                    }
                }
                launch {
                    // Keep "Updated 4 min ago" and sharing durations honest.
                    while (isActive) {
                        delay(20_000)
                        renderer.setVehicles(pins())
                        maybeInvalidate()
                    }
                }
            }
        }
    }

    fun onDayNightChanged() = renderer.onDayNightChanged()

    /** No account yet: open setup once per app start. The list keeps a row for it after that. */
    private fun offerSetupOnce() {
        if (offeredSetup || ConvoyBackend.account.value !is Account.None) return
        offeredSetup = true
        Onboarding.start(carContext)
    }

    /** This car plus everyone sharing with it whose position is fresh. Offline positions never show. */
    private fun pins(): List<Vehicle> {
        val now = System.currentTimeMillis()
        val profiles = ConvoyBackend.profiles.value
        val me = ConvoyBackend.localFix.value?.let {
            Vehicle(id = "self", name = ConvoyBackend.profile.value?.at ?: "", lat = it.latitude, lng = it.longitude,
                ts = it.time, isThisCar = true, speedMps = it.speed)
        }
        val others = ConvoyBackend.shared.value.values
            .filter { it.expiresAt > now && Freshness.of(it.ts, now) != Freshness.OFFLINE }
            .map { s -> Vehicle(id = s.owner, name = profiles[s.owner]?.at ?: "", lat = s.lat, lng = s.lng, ts = s.ts) }
        return listOfNotNull(me) + others
    }

    private fun signature(): String {
        val now = System.currentTimeMillis()
        return "${ConvoyBackend.account.value}|${ConvoyBackend.profile.value}|${ConvoyBackend.grants.value.keys}|" +
            "${ConvoyBackend.invited.value.keys}|${ConvoyBackend.invites.value.keys}|" +
            "${ConvoyBackend.session.value?.id}|${durationText(now)}|${LocationConsent.nextStep(carContext)}|" +
            ConvoyBackend.shared.value.values.joinToString { "${it.owner}:${statusText(it, now)}" } +
            ConvoyBackend.profiles.value.keys
    }

    private fun maybeInvalidate() {
        val sig = signature()
        if (sig == lastSignature) return
        val wait = MIN_REFRESH_MS - (SystemClock.elapsedRealtime() - lastInvalidateAt)
        if (wait <= 0) doInvalidate(sig)
        else if (pendingInvalidate?.isActive != true) pendingInvalidate = lifecycleScope.launch {
            delay(wait); doInvalidate(signature())
        }
    }

    private fun doInvalidate(sig: String) {
        lastSignature = sig
        lastInvalidateAt = SystemClock.elapsedRealtime()
        invalidate()
    }

    private fun statusText(s: ConvoyBackend.Shared, now: Long): String {
        val source = carContext.getString(if (s.source == "car") R.string.from_car else R.string.from_phone)
        return when (Freshness.of(s.ts, now)) {
            Freshness.LIVE -> "${carContext.getString(R.string.live)} · $source"
            Freshness.RECENT -> "${carContext.getString(R.string.updated_ago, Freshness.minutesAgo(s.ts, now))} · $source"
            Freshness.OFFLINE -> carContext.getString(R.string.offline)
        }
    }

    /** "This drive · 12 min" or "1 hour · 48 min left", or null when not sharing. */
    private fun durationText(now: Long): String? {
        val session = ConvoyBackend.session.value ?: return null
        val grants = ConvoyBackend.grants.value.values
        if (grants.isEmpty()) {
            val waiting = ConvoyBackend.invited.value.size
            return if (waiting > 0) carContext.getString(R.string.sharing_waiting, waiting) else null
        }
        return if (grants.all { it.scope == "hour" }) {
            carContext.getString(R.string.sharing_hour, minutes(grants.maxOf { it.expiresAt } - now))
        } else {
            carContext.getString(R.string.sharing_drive, minutes(now - session.startedAt))
        }
    }

    private fun minutes(ms: Long): String {
        val m = (ms.coerceAtLeast(0) / 60_000).toInt()
        return if (m < 60) carContext.getString(R.string.duration_min, m)
        else carContext.getString(R.string.duration_h_min, m / 60, m % 60)
    }

    override fun onGetTemplate(): Template {
        val now = System.currentTimeMillis()
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val account = ConvoyBackend.account.value
        val content = ListTemplate.Builder().setTitle(carContext.getString(R.string.app_name)).setHeaderAction(Action.APP_ICON)

        if (account is Account.Loading || (account is Account.Ready && ConvoyBackend.profile.value == null)) {
            return mapTemplate(content.setLoading(true).build(), sharing = false, ready = false)
        }

        val list = ItemList.Builder()
        if (account is Account.None) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.setup_row_title))
                    .addText(carContext.getString(R.string.setup_row_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { Onboarding.start(carContext) }
                    .build()
            )
            return mapTemplate(content.setSingleList(list.build()).build(), sharing = false, ready = false)
        }

        val profile = ConvoyBackend.profile.value!!
        val grants = ConvoyBackend.grants.value

        // List folded away: one short row to bring it back, so the map gets the screen.
        if (DisplayPrefs.listHidden(carContext)) {
            val sharers = ConvoyBackend.shared.value.values.count { it.expiresAt > now }
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.list_show))
                    .addText(carContext.getString(R.string.list_summary, grants.size, sharers))
                    .setImage(icon(R.drawable.ic_list, brand), Row.IMAGE_TYPE_ICON)
                    .setOnClickListener { DisplayPrefs.setListHidden(carContext, false); invalidate() }
                    .build()
            )
            content.setSingleList(list.build())
            val sharingNow = ConvoyBackend.session.value != null && (grants.isNotEmpty() || ConvoyBackend.invited.value.isNotEmpty())
            return mapTemplate(content.build(), sharingNow, ready = true)
        }
        val sharingNow = ConvoyBackend.session.value != null && (grants.isNotEmpty() || ConvoyBackend.invited.value.isNotEmpty())
        val followers = carContext.resources.getQuantityString(R.plurals.followers_count, profile.followers, profile.followers)

        // @antaranfamily · Michael / 24 followers · Sharing with 3
        list.addItem(
            Row.Builder()
                .setTitle(carContext.getString(R.string.header_title, profile.handle, profile.driverFirst ?: ""))
                .addText(
                    if (grants.isNotEmpty()) carContext.getString(R.string.header_sharing, followers, grants.size)
                    else carContext.getString(R.string.header_not_sharing, followers)
                )
                .setImage(icon(R.drawable.ic_car, brand), Row.IMAGE_TYPE_ICON)
                .setBrowsable(sharingNow)
                .apply { if (sharingNow) setOnClickListener { screenManager.push(SharingWithScreen(carContext)) } }
                .build()
        )

        // Share, or how long it has been sharing and a one-tap stop.
        list.addItem(
            if (sharingNow) Row.Builder()
                .setTitle(durationText(now) ?: carContext.getString(R.string.stop_sharing))
                .addText(carContext.getString(R.string.tap_to_stop))
                .setOnClickListener { stopAll() }
                .build()
            else Row.Builder()
                .setTitle(carContext.getString(R.string.share_row_title))
                .addText(carContext.getString(R.string.share_row_text))
                .setBrowsable(true)
                .setOnClickListener { openShare() }
                .build()
        )

        // Invites waiting for this car's answer.
        ConvoyBackend.invites.value.values.sortedByDescending { it.since }.forEach { inv ->
            val handle = ConvoyBackend.profiles.value[inv.owner]?.handle ?: return@forEach
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.invite_row_title, handle))
                    .addText(carContext.getString(R.string.invite_row_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(InviteScreen(carContext, inv.owner)) }
                    .build()
            )
        }

        val shared = ConvoyBackend.shared.value.values.filter { it.expiresAt > now }.sortedByDescending { it.ts }
        if (shared.isEmpty() && ConvoyBackend.connections.value.isEmpty() && ConvoyBackend.invites.value.isEmpty()) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.empty_title))
                    .addText(carContext.getString(R.string.empty_text))
                    .setImage(icon(R.drawable.ic_search, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(FindScreen(carContext)) }
                    .build()
            )
        }
        val profiles = ConvoyBackend.profiles.value
        shared.forEach { s ->
            val p = profiles[s.owner]
            val who = listOfNotNull(p?.at, s.driverFirst).joinToString(" · ").ifBlank { "…" }
            list.addItem(
                Row.Builder()
                    .setTitle(who)
                    .addText(statusText(s, now))
                    .setImage(icon(R.drawable.ic_car, brand), Row.IMAGE_TYPE_ICON)
                    .setOnClickListener { renderer.focus(s.owner) }
                    .build()
            )
        }

        content.setSingleList(list.build())
        return mapTemplate(content.build(), sharingNow, ready = true)
    }

    private fun mapTemplate(content: ListTemplate, sharing: Boolean, ready: Boolean): Template {
        val strip = ActionStrip.Builder()
        if (ready) {
            val hidden = DisplayPrefs.listHidden(carContext)
            strip.addAction(
                // Fold the list away for the whole map, or bring it back.
                Action.Builder().setIcon(icon(if (hidden) R.drawable.ic_list else R.drawable.ic_map_full)).setOnClickListener {
                    DisplayPrefs.setListHidden(carContext, !hidden); invalidate()
                }.build()
            )
            strip.addAction(
                Action.Builder().setIcon(icon(R.drawable.ic_search)).setOnClickListener {
                    screenManager.push(FindScreen(carContext))
                }.build()
            )
            strip.addAction(
                Action.Builder().setIcon(icon(R.drawable.ic_settings)).setOnClickListener {
                    screenManager.push(SettingsScreen(carContext))
                }.build()
            )
            strip.addAction(
                if (sharing) Action.Builder().setTitle(carContext.getString(R.string.stop)).setOnClickListener { stopAll() }.build()
                else Action.Builder().setTitle(carContext.getString(R.string.share)).setOnClickListener { openShare() }.build()
            )
        } else {
            strip.addAction(Action.Builder().setIcon(icon(R.drawable.ic_fit)).setOnClickListener { renderer.fitAll(animate = true) }.build())
        }
        val mapActions = ActionStrip.Builder()
            .addAction(Action.PAN)
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_in)).setOnClickListener { renderer.zoomBy(1.0) }.build())
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_out)).setOnClickListener { renderer.zoomBy(-1.0) }.build())
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_fit)).setOnClickListener { renderer.fitAll(animate = true) }.build())
            .build()
        return MapWithContentTemplate.Builder()
            .setContentTemplate(content)
            .setActionStrip(strip.build())
            .setMapController(MapController.Builder().setMapActionStrip(mapActions).setPanModeListener { }.build())
            .build()
    }

    private fun openShare() {
        // Ask for location in context, the moment sharing needs it.
        if (LocationConsent.nextStep(carContext) == LocationConsent.Step.FOREGROUND) {
            screenManager.push(LocationPermissionScreen(carContext))
        } else {
            screenManager.push(ShareScreen(carContext))
        }
    }

    private fun stopAll() {
        lifecycleScope.launch {
            runCatching { ConvoyBackend.stopShare(null) }
                .onSuccess { CarToast.makeText(carContext, R.string.sharing_stopped, CarToast.LENGTH_SHORT).show() }
                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show() }
        }
    }

    private fun icon(res: Int, tint: CarColor = CarColor.DEFAULT): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()

    private companion object {
        const val MIN_REFRESH_MS = 3_000L
    }
}

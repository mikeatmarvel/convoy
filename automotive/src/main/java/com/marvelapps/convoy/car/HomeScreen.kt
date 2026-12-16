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

    /** Shares that end by the clock: 1-hour shares, accepted or still waiting for an answer. */
    private fun hourShares() =
        (ConvoyBackend.grants.value.values + ConvoyBackend.invited.value.values).filter { it.scope == "hour" }

    /** What's left: "1 h 48 min left" for 1-hour shares, "This drive" otherwise; null when not sharing. */
    private fun durationText(now: Long): String? {
        ConvoyBackend.session.value ?: return null
        val hour = hourShares()
        if (hour.isNotEmpty()) return carContext.getString(R.string.time_left, minutes(hour.maxOf { it.expiresAt } - now))
        if (ConvoyBackend.grants.value.isNotEmpty()) return carContext.getString(R.string.scope_drive)
        val waiting = ConvoyBackend.invited.value.size
        return if (waiting > 0) carContext.getString(R.string.sharing_waiting, waiting) else null
    }

    /** 1-hour shares already at the 12-hour limit for one drive. */
    private fun atCap(): Boolean {
        val session = ConvoyBackend.session.value ?: return false
        val until = hourShares().maxOfOrNull { it.expiresAt } ?: return false
        return until >= session.startedAt + 12 * 3_600_000L - 60_000L
    }

    /** "1 h 48 min left · Sharing with 3". */
    private fun withCount(text: String, n: Int) =
        if (n > 0) "$text · ${carContext.getString(R.string.shared_with_n, n)}" else text

    private fun addHour() {
        lifecycleScope.launch {
            runCatching { ConvoyBackend.extendShare() }
                .onSuccess { CarToast.makeText(carContext, R.string.hour_added, CarToast.LENGTH_SHORT).show() }
                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show() }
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
        // The list's title is who this car is: "@mmoa1 · Michael". No extra row, more map.
        content.setTitle(profile.driverFirst?.let { carContext.getString(R.string.header_title, profile.handle, it) } ?: profile.at)
        val grants = ConvoyBackend.grants.value

        // Nothing to list (not sharing, nobody sharing with you, no invites): one short row, so the
        // panel stays as small as the car allows. An empty-list message would fill the whole panel.
        val nothingToList = (ConvoyBackend.session.value == null || (grants.isEmpty() && ConvoyBackend.invited.value.isEmpty())) &&
            ConvoyBackend.shared.value.values.none { it.expiresAt > now } && ConvoyBackend.invites.value.isEmpty()
        if (nothingToList) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.nobody_sharing))
                    .addText(carContext.getString(R.string.tap_share_to_start))
                    .build()
            )
            content.setSingleList(list.build())
            return mapTemplate(content.build(), sharing = false, ready = true)
        }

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

        // While sharing: what's left (a 1-hour share adds an hour per tap). Not sharing: no row, more map;
        // Share is in the top buttons. Stop is there too.
        listOfNotNull(
            if (sharingNow && hourShares().isNotEmpty()) Row.Builder()
                .setTitle(withCount(durationText(now) ?: "", grants.size))
                .addText(carContext.getString(if (atCap()) R.string.at_cap else R.string.tap_add_hour))
                .setImage(icon(R.drawable.ic_add, brand), Row.IMAGE_TYPE_ICON)
                .apply { if (!atCap()) setOnClickListener { addHour() } }
                .build()
            else if (sharingNow) Row.Builder()
                .setTitle(withCount(durationText(now) ?: carContext.getString(R.string.scope_drive), grants.size))
                .addText(carContext.getString(R.string.until_drive_ends))
                .setBrowsable(true)
                .setOnClickListener { screenManager.push(SharingWithScreen(carContext)) }
                .build()
            else null
        ).forEach { list.addItem(it) }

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
            // First tap: zoom to this car. Tap again: back out to everyone.
            .addAction(
                Action.Builder().setIcon(icon(if (renderer.isFollowing("self")) R.drawable.ic_fit else R.drawable.ic_my_location))
                    .setOnClickListener {
                        if (renderer.isFollowing("self")) renderer.fitAll(animate = true) else renderer.focus("self")
                        invalidate()
                    }.build()
            )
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

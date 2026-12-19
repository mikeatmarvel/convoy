package com.marvelapps.convoy.car

import com.marvelapps.convoy.data.ServerClock
import com.marvelapps.convoy.net.Connectivity
import androidx.car.app.model.ParkedOnlyOnClickListener
import android.content.Intent
import com.marvelapps.convoy.location.ShareDefaults
import android.location.Location
import android.os.SystemClock
import android.text.SpannableString
import android.text.Spanned
import androidx.car.app.constraints.ConstraintManager
import androidx.car.app.model.Distance
import androidx.car.app.model.DistanceSpan
import androidx.car.app.AppManager
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.CarLocation
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.navigation.model.MapController
import androidx.car.app.navigation.model.MapWithContentTemplate
import androidx.car.app.model.Metadata
import androidx.car.app.model.Place
import androidx.car.app.model.PlaceListMapTemplate
import androidx.car.app.model.PlaceMarker
import androidx.car.app.model.Row
import androidx.car.app.model.Template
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

    private var lastSignature = ""
    private var lastInvalidateAt = 0L
    private var pendingInvalidate: Job? = null
    private var offeredSetup = false

    /**
     * Two maps. With Google Maps on the head unit, the car draws the map itself (PlaceListMapTemplate).
     * Without it (some head units and dev units), Convoy draws its own MapLibre map on a surface
     * (MapWithContentTemplate), which always works. Settings › Map can force either one.
     */
    private val renderer = MapRenderer(carContext)
    private var surfaceSet = false

    /** Hooks the surface up for Convoy's own map, or releases it for the car's map. @return own map? */
    private fun applyMapMode(): Boolean {
        val own = !DisplayPrefs.useCarMap(carContext)
        val app = carContext.getCarService(AppManager::class.java)
        if (own && !surfaceSet) { app.setSurfaceCallback(renderer); surfaceSet = true; renderer.setVehicles(pins()) }
        else if (!own && surfaceSet) { app.setSurfaceCallback(null); surfaceSet = false }
        return own
    }

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) = invalidate()

            override fun onDestroy(owner: LifecycleOwner) {
                if (surfaceSet) carContext.getCarService(AppManager::class.java).setSurfaceCallback(null)
                renderer.release()
            }
        })

        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    merge(
                        ConvoyBackend.account, ConvoyBackend.profile, ConvoyBackend.grants, ConvoyBackend.session,
                        ConvoyBackend.shared, ConvoyBackend.profiles, ConvoyBackend.localFix,
                        ConvoyBackend.invited, ConvoyBackend.invites, ConvoyBackend.security,
                        ConvoyBackend.pending, Connectivity.status,
                    ).collect {
                        if (surfaceSet) renderer.setVehicles(pins())
                        offerSetupOnce()
                        maybeInvalidate()
                    }
                }
                launch { ConvoyBackend.answers.collect { onAnswer(it) } }
                launch {
                    // Keep "Updated 4 min ago" and sharing durations honest.
                    while (isActive) {
                        delay(20_000)
                        if (surfaceSet) renderer.setVehicles(pins())
                        maybeInvalidate()
                    }
                }
            }
        }
    }

    fun onDayNightChanged() {
        if (surfaceSet) renderer.onDayNightChanged()
        invalidate()
    }

    /** This car's own pin color (picked in Settings, else from its account). */
    private fun myPinColor(): Int {
        val acct = (ConvoyBackend.account.value as? Account.Ready)?.acct ?: "self"
        return MapPins.colorOf(acct, ConvoyBackend.profile.value?.color)
    }

    /** For Convoy's own map: this car plus everyone sharing with it whose position is fresh. */
    private fun pins(): List<Vehicle> {
        val now = ServerClock.now()
        val profiles = ConvoyBackend.profiles.value
        val me = ConvoyBackend.localFix.value?.let {
            Vehicle(id = "self", name = ConvoyBackend.profile.value?.at ?: "", lat = it.latitude, lng = it.longitude,
                ts = ServerClock.fromLocal(it.time), isThisCar = true, speedMps = it.speed, color = PinColors.hex(myPinColor()))
        }
        val others = ConvoyBackend.shared.value.values
            .filter { it.expiresAt > now && Freshness.of(it.ts, now) != Freshness.OFFLINE }
            .map { s ->
                Vehicle(
                    id = s.owner, name = profiles[s.owner]?.at ?: "", lat = s.lat, lng = s.lng, ts = s.ts,
                    color = PinColors.hex(MapPins.colorOf(s.owner, profiles[s.owner]?.color)),
                )
            }
        return listOfNotNull(me) + others
    }

    /** No account yet: open setup once per app start. The list keeps a row for it after that. */
    private fun offerSetupOnce() {
        if (offeredSetup || ConvoyBackend.account.value !is Account.None) return
        offeredSetup = true
        Onboarding.start(carContext)
    }

    private fun signature(): String {
        val now = ServerClock.now()
        return "${ConvoyBackend.account.value}|${ConvoyBackend.profile.value}|${ConvoyBackend.grants.value.keys}|" +
            "${ConvoyBackend.invited.value.keys}|${ConvoyBackend.invites.value.keys}|" +
            "${ConvoyBackend.session.value?.id}|${durationText(now)}|${ConvoyBackend.security.value}|${ConvoyBackend.pending.value}|${Connectivity.status.value}|${secureTimeText(carContext)}|${LocationConsent.nextStep(carContext)}|" +
            ConvoyBackend.shared.value.values.joinToString { "${it.owner}:${it.lat}:${it.lng}:${statusText(it, now)}" } +
            ConvoyBackend.profiles.value.toString() + ConvoyBackend.localFix.value.toString()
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
        val ownMap = applyMapMode()
        val now = ServerClock.now()
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val account = ConvoyBackend.account.value
        val limit = carContext.getCarService(ConstraintManager::class.java)
            .getContentLimit(ConstraintManager.CONTENT_LIMIT_TYPE_PLACE_LIST)
        var rowCount = 0
        val list = ItemList.Builder()
        fun addRow(row: Row) {
            if (rowCount < limit) {
                list.addItem(row)
                rowCount++
            }
        }

        if (account is Account.Loading || (account is Account.Ready && ConvoyBackend.profile.value == null)) {
            if (ownMap) return ownMapTemplate(
                ListTemplate.Builder().setTitle(carContext.getString(R.string.app_name)).setHeaderAction(Action.APP_ICON)
                    .setLoading(true).build(), sharing = false, ready = false,
            )
            return PlaceListMapTemplate.Builder()
                .setTitle(carContext.getString(R.string.app_name))
                .setHeaderAction(Action.APP_ICON)
                .setLoading(true)
                .build()
        }

        if (account is Account.None) {
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.setup_row_title))
                    .addText(carContext.getString(R.string.setup_row_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { Onboarding.start(carContext) }
                    .build()
            )
            return mapTemplate(carContext.getString(R.string.app_name), list.build(), sharing = false, ready = false)
        }

        val profile = ConvoyBackend.profile.value!!
        val title = profile.driverFirst?.let { carContext.getString(R.string.header_title, profile.handle, it) } ?: profile.at
        val grants = ConvoyBackend.grants.value
        val online = Connectivity.online.value
        val pending = ConvoyBackend.pending.value

        // No internet: say so first, and offer the car's Wi-Fi settings (parked only) to join a hotspot.
        if (!online) {
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(offlineTitle()))
                    .addText(carContext.getString(offlineText()))
                    .setImage(icon(R.drawable.ic_wifi_off, CarColor.createCustom(ConvoyTokens.DANGER, ConvoyTokens.DANGER_DARK)), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener(ParkedOnlyOnClickListener.create { openWifiSettings() })
                    .build()
            )
        }

        // Tapped play and the server hasn't answered yet: show it's happening.
        if (pending?.action == "start") {
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(if (online) R.string.share_starting else R.string.share_when_online))
                    .addText(carContext.getString(R.string.share_starting_text, ShareDefaults.audience(carContext).size))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ShareScreen(carContext)) }
                    .build()
            )
        }

        // Not secured yet: first row, with the minutes left before the @name is released.
        if (ConvoyBackend.security.value?.secured == false) {
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.secure_title, profile.handle.let { "@$it" }))
                    .addText(secureTimeText(carContext))
                    .setImage(icon(R.drawable.ic_person, CarColor.createCustom(ConvoyTokens.DANGER, ConvoyTokens.DANGER_DARK)), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(SecureScreen(carContext)) }
                    .build()
            )
        }

        // Nothing to list (not sharing, nobody sharing with you, no invites): one short row, so the
        // panel stays as small as the car allows. An empty-list message would fill the whole panel.
        val nothingToList = pending?.action != "start" && (ConvoyBackend.session.value == null || (grants.isEmpty() && ConvoyBackend.invited.value.isEmpty())) &&
            ConvoyBackend.shared.value.values.none { it.expiresAt > now } && ConvoyBackend.invites.value.isEmpty()
        if (nothingToList) {
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.nobody_sharing))
                    .addText(carContext.getString(R.string.tap_share_to_start))
                    .setBrowsable(true)
                    .setOnClickListener { openShare() }
                    .build()
            )
            return mapTemplate(title, list.build(), sharing = ConvoyBackend.sharingShown, ready = true)
        }

        // A tapped stop hides the sharing row straight away.
        val sharingNow = pending?.action != "stop" && ConvoyBackend.session.value != null &&
            (grants.isNotEmpty() || ConvoyBackend.invited.value.isNotEmpty())

        // While sharing: show remaining time and provide sharing controls. Not sharing: no row;
        // Share is in the top buttons. Stop is there too.
        listOfNotNull(
            if (sharingNow && hourShares().isNotEmpty()) Row.Builder()
                .setTitle(withCount(durationText(now) ?: "", grants.size))
                .addText(carContext.getString(if (atCap()) R.string.at_cap else R.string.tap_add_hour))
                .setImage(icon(R.drawable.ic_add, brand), Row.IMAGE_TYPE_ICON)
                .setBrowsable(true)
                .setOnClickListener { if (!atCap()) addHour() else screenManager.push(SharingWithScreen(carContext)) }
                .build()
            else if (sharingNow) Row.Builder()
                .setTitle(withCount(durationText(now) ?: carContext.getString(R.string.scope_drive), grants.size))
                .addText(carContext.getString(R.string.until_drive_ends))
                .setBrowsable(true)
                .setOnClickListener { screenManager.push(SharingWithScreen(carContext)) }
                .build()
            else null
        ).forEach { addRow(it) }

        // Invites waiting for this car's answer.
        ConvoyBackend.invites.value.values.sortedByDescending { it.since }.forEach { inv ->
            val handle = ConvoyBackend.profiles.value[inv.owner]?.handle ?: return@forEach
            addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.invite_row_title, handle))
                    .addText(carContext.getString(R.string.invite_row_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(InviteScreen(carContext, inv.owner)) }
                    .build()
            )
        }

        val shared = ConvoyBackend.shared.value.values.filter { it.expiresAt > now && Freshness.of(it.ts, now) != Freshness.OFFLINE }.sortedByDescending { it.ts }
        val profiles = ConvoyBackend.profiles.value
        shared.forEach { s ->
            val p = profiles[s.owner]
            val who = listOfNotNull(p?.at, s.driverFirst).joinToString(" · ").ifBlank { "…" }
            // Convoy's own badge: their color and the first letters of their @name (the car's map
            // allows no longer label, and no color with an image marker).
            val placeMarker = PlaceMarker.Builder()
                .setIcon(
                    MapPins.person(p?.handle, MapPins.colorOf(s.owner, p?.color), Freshness.of(s.ts, now) == Freshness.LIVE),
                    PlaceMarker.TYPE_IMAGE,
                )
                .build()
            val place = Place.Builder(CarLocation.create(s.lat, s.lng))
                .setMarker(placeMarker)
                .build()

            addRow(
                Row.Builder()
                    .setTitle(who)
                    .apply {
                        if (ownMap) {
                            // Convoy's map draws the pins itself; the row keeps its icon.
                            addText(statusText(s, now))
                            setImage(icon(R.drawable.ic_car, brand), Row.IMAGE_TYPE_ICON)
                        } else {
                            addText(placeStatus(s, now))
                            // No row image: the place's marker already carries the car icon on the map, and
                            // the place-list template refuses rows that have both a marker icon and an image.
                            setMetadata(Metadata.Builder().setPlace(place).build())
                        }
                    }
                    .setBrowsable(true)
                    .setOnClickListener {
                        screenManager.push(
                            SharerDetailScreen(carContext, s.owner, onFocusMap = if (ownMap) { id -> renderer.focus(id) } else null)
                        )
                    }
                    .build()
            )
        }

        return mapTemplate(title, list.build(), ConvoyBackend.sharingShown, ready = true)
    }

    /** A host-rendered distance span keeps units consistent with the vehicle's settings. */
    private fun placeStatus(shared: ConvoyBackend.Shared, now: Long): CharSequence {
        val fix = ConvoyBackend.localFix.value ?: return statusText(shared, now)
        val result = FloatArray(1)
        Location.distanceBetween(fix.latitude, fix.longitude, shared.lat, shared.lng, result)
        return SpannableString("  · ${statusText(shared, now)}").apply {
            setSpan(DistanceSpan.create(Distance.create(result[0].toDouble(), Distance.UNIT_METERS)),
                0, 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }

    private fun mapTemplate(title: String, itemList: ItemList, sharing: Boolean, ready: Boolean): Template {
        if (surfaceSet) {
            return ownMapTemplate(
                ListTemplate.Builder().setTitle(title).setHeaderAction(Action.APP_ICON).setSingleList(itemList).build(),
                sharing, ready,
            )
        }
        val strip = topActions(sharing, ready)

        val builder = PlaceListMapTemplate.Builder()
            .setTitle(title)
            .setHeaderAction(Action.APP_ICON)
            .setItemList(itemList)
            .apply { if (ready) setActionStrip(strip) }
            .setOnContentRefreshListener { invalidate() }

        ConvoyBackend.localFix.value?.let { fix ->
            val anchorMarker = PlaceMarker.Builder()
                .setIcon(MapPins.me(carContext, myPinColor()), PlaceMarker.TYPE_IMAGE)
                .build()
            val anchorPlace = Place.Builder(CarLocation.create(fix.latitude, fix.longitude))
                .setMarker(anchorMarker)
                .build()
            builder.setAnchor(anchorPlace)
        }

        return builder.build()
    }

    /** Search, Settings, and Share or Stop: the same top buttons on either map. */
    private fun topActions(sharing: Boolean, ready: Boolean): ActionStrip {
        val strip = ActionStrip.Builder()
        if (ready) {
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
                // The icon shows what a tap will do, not the current state: play starts sharing
                // (brand blue, the primary action), stop ends it (danger red).
                if (sharing) Action.Builder()
                    .setIcon(icon(R.drawable.ic_stop, CarColor.createCustom(ConvoyTokens.DANGER, ConvoyTokens.DANGER_DARK)))
                    .setOnClickListener { stopAll() }.build()
                else Action.Builder()
                    .setIcon(icon(R.drawable.ic_play, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)))
                    .setOnClickListener { openShare() }.build()
            )
        } else {
            strip.addAction(Action.Builder().setIcon(icon(R.drawable.ic_fit)).setOnClickListener { renderer.fitAll(animate = true) }.build())
        }
        return strip.build()
    }

    /** Convoy's own MapLibre map with the list beside it, for head units without Google Maps. */
    private fun ownMapTemplate(content: ListTemplate, sharing: Boolean, ready: Boolean): Template {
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
            .setActionStrip(topActions(sharing, ready))
            .setMapController(MapController.Builder().setMapActionStrip(mapActions).setPanModeListener { }.build())
            .build()
    }

    /**
     * Play: share this drive with everyone switched on in Settings › Share with (by default, every
     * connection). No picker in the way; the choice is made once in Settings.
     */
    private fun openShare() {
        // Ask for location in context, the moment sharing needs it.
        if (LocationConsent.nextStep(carContext) == LocationConsent.Step.FOREGROUND) {
            screenManager.push(LocationPermissionScreen(carContext))
            return
        }
        // Instant: the button flips now; the server's answer comes back on ConvoyBackend.answers.
        if (!ShareDefaults.shareNow(carContext)) {
            CarToast.makeText(carContext, R.string.share_nobody, CarToast.LENGTH_LONG).show()
            screenManager.push(ShareScreen(carContext))
            return
        }
        if (!Connectivity.online.value) CarToast.makeText(carContext, R.string.share_when_online, CarToast.LENGTH_LONG).show()
        askNotificationsOnce(carContext)
        doInvalidate(signature())
    }

    private fun stopAll() {
        ConvoyBackend.requestStop()
        doInvalidate(signature())
    }

    /** The server answered a tap: confirm briefly, or explain and leave the button as it really is. */
    private fun onAnswer(a: ConvoyBackend.ShareAnswer) {
        val text = when {
            a.error == null && a.action == "stop" -> carContext.getString(R.string.sharing_stopped)
            a.error == null && a.active > 0 -> carContext.getString(R.string.shared_with_n, a.active + a.invited)
            a.error == null && a.invited > 0 -> carContext.getString(R.string.invite_sent)
            a.error == null && a.limited -> carContext.getString(R.string.invites_limited)
            a.error == "stale" -> carContext.getString(R.string.share_stale)
            a.error == "publisher-elsewhere" -> carContext.getString(R.string.share_elsewhere)
            else -> carContext.getString(R.string.share_failed)
        }
        CarToast.makeText(carContext, text, CarToast.LENGTH_SHORT).show()
        doInvalidate(signature())
    }

    /** No network at all, or a network that can't reach Convoy (the fix is the same: a hotspot). */
    private fun offlineTitle() =
        if (Connectivity.status.value == Connectivity.Status.SERVER_UNREACHABLE) R.string.unreachable_title else R.string.offline_title

    private fun offlineText() =
        if (Connectivity.status.value == Connectivity.Status.SERVER_UNREACHABLE) R.string.unreachable_text else R.string.offline_text

    private fun openWifiSettings() {
        val tries = listOf(Intent(android.provider.Settings.ACTION_WIFI_SETTINGS), Intent(android.provider.Settings.ACTION_WIRELESS_SETTINGS))
        for (intent in tries) {
            if (runCatching { carContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess) return
        }
        CarToast.makeText(carContext, R.string.offline_settings_hint, CarToast.LENGTH_LONG).show()
    }

    private fun icon(res: Int, tint: CarColor = CarColor.DEFAULT): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()

    private companion object {
        const val MIN_REFRESH_MS = 3_000L
    }
}

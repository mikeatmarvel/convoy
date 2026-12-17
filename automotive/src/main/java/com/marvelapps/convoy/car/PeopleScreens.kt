package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.SearchTemplate
import androidx.car.app.model.SectionedItemList
import androidx.car.app.model.Template
import androidx.car.app.model.Toggle
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.data.Freshness
import com.marvelapps.convoy.location.LocationShareService
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

private val CarContext.brand get() = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)

/** Find a car by @name. The car's keyboard works only while parked; the host enforces that. */
class FindScreen(carContext: CarContext) : Screen(carContext) {
    private var query = ""
    private var results: List<ConvoyBackend.SearchResult> = emptyList()
    private var loading = false
    private var searchJob: Job? = null

    override fun onGetTemplate(): Template {
        val callback = object : SearchTemplate.SearchCallback {
            override fun onSearchTextChanged(text: String) = search(text, delayMs = 350)
            override fun onSearchSubmitted(text: String) = search(text, delayMs = 0)
        }
        val builder = SearchTemplate.Builder(callback)
            .setHeaderAction(Action.BACK)
            .setSearchHint(carContext.getString(R.string.find_hint))
            .setInitialSearchText(query)
            // Not by default: on some head units (and the AAOS emulator) the host asks for the keyboard before
                // its surface has input focus, the request is dropped ("view is not served") and it never retries.
                // Tapping the search bar asks again once the surface is focused, which works everywhere.
                .setShowKeyboardByDefault(false)
        if (loading) return builder.setLoading(true).build()
        val list = ItemList.Builder().setNoItemsMessage(
            carContext.getString(if (query.trim().removePrefix("@").length < 2) R.string.find_type_more else R.string.find_empty)
        )
        results.forEach { r ->
            val followers = carContext.resources.getQuantityString(R.plurals.followers_count, r.followers, r.followers)
            val relation = when {
                r.following && r.followsYou -> carContext.getString(R.string.connected)
                r.followsYou -> carContext.getString(R.string.follows_you)
                else -> null
            }
            list.addItem(
                Row.Builder()
                    .setTitle("@${r.handle}")
                    .addText(listOfNotNull(r.driverFirst, followers, relation).joinToString(" · "))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ProfileScreen(carContext, r)) }
                    .build()
            )
        }
        return builder.setItemList(list.build()).build()
    }

    private fun search(text: String, delayMs: Long) {
        query = text
        searchJob?.cancel()
        if (text.trim().removePrefix("@").length < 2) { results = emptyList(); invalidate(); return }
        searchJob = lifecycleScope.launch {
            delay(delayMs)
            loading = results.isEmpty(); if (loading) invalidate()
            results = runCatching { ConvoyBackend.search(text) }.getOrElse {
                CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_SHORT).show(); emptyList()
            }
            loading = false
            invalidate()
        }
    }
}

/** A car's public profile: @name, who's driving, followers. Follow, unfollow, and share once connected. */
class ProfileScreen(carContext: CarContext, private var car: ConvoyBackend.SearchResult) : Screen(carContext) {
    private var busy = false

    override fun onGetTemplate(): Template {
        if (busy) {
            return PaneTemplate.Builder(Pane.Builder().setLoading(true).build())
                .setTitle("@${car.handle}").setHeaderAction(Action.BACK).build()
        }
        val connected = car.following && car.followsYou
        val followers = carContext.resources.getQuantityString(R.plurals.followers_count, car.followers, car.followers)
        val pane = Pane.Builder()
            .addRow(
                Row.Builder().setTitle("@${car.handle}")
                    .addText(listOfNotNull(car.driverFirst?.let { carContext.getString(R.string.profile_first, it) }, followers).joinToString(" · "))
                    .build()
            )
        when {
            connected -> pane.addRow(Row.Builder().setTitle(carContext.getString(R.string.connected)).build())
            car.followsYou -> pane.addRow(Row.Builder().setTitle(carContext.getString(R.string.follows_you)).build())
        }
        pane.addRow(Row.Builder().setTitle(carContext.getString(R.string.follow_note)).build())
        pane.addAction(
            Action.Builder()
                .setTitle(carContext.getString(if (car.following) R.string.unfollow else R.string.follow))
                .apply { if (!car.following) setFlags(Action.FLAG_PRIMARY).setBackgroundColor(carContext.brand) }
                .setOnClickListener { toggleFollow() }
                .build()
        )
        // Anyone can be offered a share: a connection gets it, anyone else gets an invite.
        pane.addAction(
            Action.Builder().setTitle(carContext.getString(R.string.share))
                .setOnClickListener {
                    if (LocationConsent.nextStep(carContext) == LocationConsent.Step.FOREGROUND) {
                        screenManager.push(LocationPermissionScreen(carContext))
                    } else {
                        screenManager.push(ShareScreen(carContext, preselect = car.acct, preselectHandle = car.handle))
                    }
                }
                .build()
        )
        // A Pane's action strip allows only one text button, so Block and Report share one.
        val strip = ActionStrip.Builder()
            .addAction(Action.Builder().setTitle(carContext.getString(R.string.more))
                .setOnClickListener { screenManager.push(BlockOrReportScreen(carContext, car.acct, car.handle, car.followsYou)) }.build())
            .build()
        return PaneTemplate.Builder(pane.build()).setTitle("@${car.handle}").setHeaderAction(Action.BACK)
            .setActionStrip(strip).build()
    }

    private fun toggleFollow() {
        if (busy) return
        busy = true
        invalidate()
        lifecycleScope.launch {
            val follow = !car.following
            runCatching { if (follow) ConvoyBackend.follow(car.acct) else ConvoyBackend.unfollow(car.acct) }
                .onSuccess {
                    car = car.copy(following = follow, followers = (car.followers + if (follow) 1 else -1).coerceAtLeast(0))
                }
                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_SHORT).show() }
            busy = false
            invalidate()
        }
    }
}

/**
 * Share location: choose how long (this drive or 1 hour) and who. Only people you follow who follow
 * you back are listed; each share is one direction and nobody is picked in advance.
 */
class ShareScreen(
    carContext: CarContext,
    private val preselect: String? = null,
    private val preselectHandle: String? = null,
) : Screen(carContext) {
    private var scope = "drive"
    private val picked = mutableSetOf<String>().apply { preselect?.let { add(it) } }
    private var busy = false

    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.connections, ConvoyBackend.profiles, ConvoyBackend.shared).collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val builder = ListTemplate.Builder().setTitle(carContext.getString(R.string.share_title)).setHeaderAction(Action.BACK)
        if (busy) return builder.setLoading(true).build()

        fun scopeRow(value: String, title: Int, text: Int) = Row.Builder()
            .setTitle(carContext.getString(title)).addText(carContext.getString(text))
            .setToggle(Toggle.Builder { on -> if (on) scope = value; invalidate() }.setChecked(scope == value).build())
            .build()
        val forList = ItemList.Builder()
            .addItem(scopeRow("drive", R.string.scope_drive, R.string.scope_drive_text))
            .addItem(scopeRow("hour", R.string.scope_hour, R.string.scope_hour_text))
            .build()

        val profiles = ConvoyBackend.profiles.value
        // Connections, plus anyone sharing with this car (to share back), plus whoever was picked
        // from a profile (they get an invite if they aren't a connection).
        val candidates = ConvoyBackend.connections.value + ConvoyBackend.shared.value.keys + picked
        val people = (candidates - ConvoyBackend.blocked.value).mapNotNull { a ->
            val p = profiles[a] ?: if (a == preselect && preselectHandle != null) ConvoyBackend.Profile(preselectHandle, null, 0, 0) else null
            p?.let { a to it }
        }.sortedBy { it.second.handle }
        val withList = ItemList.Builder()
        if (people.isEmpty()) {
            // No connections yet: say why, and offer Find.
            withList.addItem(
                Row.Builder().setTitle(carContext.getString(R.string.share_none))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(FindScreen(carContext)) }
                    .build()
            )
        }
        people.forEach { (acct, p) ->
            withList.addItem(
                Row.Builder()
                    .setTitle(p.at)
                    .apply { p.driverFirst?.let { addText(it) } }
                    .setToggle(Toggle.Builder { on -> if (on) picked += acct else picked -= acct }.setChecked(acct in picked).build())
                    .build()
            )
        }
        builder.addSectionedList(SectionedItemList.create(forList, carContext.getString(R.string.share_for)))
        builder.addSectionedList(SectionedItemList.create(withList.build(), carContext.getString(R.string.share_with)))
        builder.setActionStrip(
            ActionStrip.Builder().addAction(
                Action.Builder().setTitle(carContext.getString(R.string.share)).setOnClickListener { share() }.build()
            ).build()
        )
        return builder.build()
    }

    private fun share() {
        val who = (picked - ConvoyBackend.blocked.value).toList()
        if (who.isEmpty()) { CarToast.makeText(carContext, R.string.share_pick, CarToast.LENGTH_SHORT).show(); return }
        busy = true
        invalidate()
        lifecycleScope.launch {
            runCatching { ConvoyBackend.startShare(who, scope) }
                .onSuccess { results ->
                    val active = results.values.count { it == "active" }
                    val invited = results.values.count { it == "invited" }
                    if (active + invited > 0) {
                        LocationShareService.start(carContext)
                        CarToast.makeText(
                            carContext,
                            if (invited > 0) carContext.getString(R.string.invite_sent) else carContext.getString(R.string.shared_with_n, active),
                            CarToast.LENGTH_LONG,
                        ).show()
                        screenManager.popToRoot()
                        return@launch
                    }
                    val limited = results.values.any { it == "rate-limited" }
                    CarToast.makeText(carContext, if (limited) R.string.invites_limited else R.string.share_failed, CarToast.LENGTH_LONG).show()
                }
                .onFailure { CarToast.makeText(carContext, R.string.share_failed, CarToast.LENGTH_LONG).show() }
            busy = false
            invalidate()
        }
    }
}

/** Who can see this car right now, with a switch to stop each one, and Stop all sharing. */
class SharingWithScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.grants, ConvoyBackend.invited, ConvoyBackend.profiles).collect {
                    if (ConvoyBackend.grants.value.isEmpty() && ConvoyBackend.invited.value.isEmpty()) screenManager.pop() else invalidate()
                }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val grants = ConvoyBackend.grants.value.values.sortedBy { ConvoyBackend.profiles.value[it.viewer]?.handle ?: it.viewer }
        val time = DateFormat.getTimeInstance(DateFormat.SHORT)
        val list = ItemList.Builder().setNoItemsMessage(carContext.getString(R.string.not_sharing))
        grants.forEach { g ->
            val p = ConvoyBackend.profiles.value[g.viewer]
            list.addItem(
                Row.Builder()
                    .setTitle(listOfNotNull(p?.at, p?.driverFirst).joinToString(" · ").ifBlank { "…" })
                    .addText(
                        if (g.scope == "hour") carContext.getString(R.string.until_time, time.format(Date(g.expiresAt)))
                        else carContext.getString(R.string.scope_drive)
                    )
                    .setToggle(Toggle.Builder { on -> if (!on) stop(g.viewer) }.setChecked(true).build())
                    .build()
            )
        }
        ConvoyBackend.invited.value.values.forEach { g ->
            val p = ConvoyBackend.profiles.value[g.viewer]
            list.addItem(
                Row.Builder()
                    .setTitle(p?.at ?: "…")
                    .addText(carContext.getString(R.string.invited_waiting))
                    .setToggle(Toggle.Builder { on -> if (!on) stop(g.viewer) }.setChecked(true).build())
                    .build()
            )
        }
        if (grants.isNotEmpty() || ConvoyBackend.invited.value.isNotEmpty()) list.addItem(
            Row.Builder().setTitle(carContext.getString(R.string.stop_all)).setOnClickListener { stop(null) }.build()
        )
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.sharing_with_title, grants.size))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }

    private fun stop(viewer: String?) {
        lifecycleScope.launch {
            runCatching { ConvoyBackend.stopShare(viewer) }
                .onSuccess { if (viewer == null) CarToast.makeText(carContext, R.string.sharing_stopped, CarToast.LENGTH_SHORT).show() }
                .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show(); invalidate() }
        }
    }
}

/** More for a car: remove it as a follower, block, or report. */
class BlockOrReportScreen(
    carContext: CarContext, private val acct: String, private val handle: String, private val followsYou: Boolean = false,
) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        if (followsYou) list.addItem(
            Row.Builder().setTitle(carContext.getString(R.string.remove_follower))
                .addText(carContext.getString(R.string.remove_follower_text))
                .setOnClickListener {
                    lifecycleScope.launch {
                        runCatching { ConvoyBackend.removeFollower(acct) }
                            .onSuccess { CarToast.makeText(carContext, R.string.follower_removed, CarToast.LENGTH_SHORT).show(); screenManager.popToRoot() }
                            .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show() }
                    }
                }
                .build()
        )
        list.addItem(
                Row.Builder().setTitle(carContext.getString(R.string.block))
                    .addText(carContext.getString(R.string.block_text))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(BlockConfirmScreen(carContext, acct, handle)) }
                    .build()
            )
        list.addItem(
                Row.Builder().setTitle(carContext.getString(R.string.report))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ReportScreen(carContext, acct, handle)) }
                    .build()
            )
        return ListTemplate.Builder().setTitle("@$handle").setHeaderAction(Action.BACK).setSingleList(list.build()).build()
    }
}

/** Everyone following this car. Following never shares location; tap someone to follow back, share or remove them. */
class FollowersScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.followers, ConvoyBackend.following, ConvoyBackend.profiles).collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val profiles = ConvoyBackend.profiles.value
        val following = ConvoyBackend.following.value
        val list = ItemList.Builder().setNoItemsMessage(carContext.getString(R.string.followers_none))
        ConvoyBackend.followers.value.mapNotNull { a -> profiles[a]?.let { a to it } }.sortedBy { it.second.handle }.forEach { (acct, p) ->
            val mutual = acct in following
            list.addItem(
                Row.Builder()
                    .setTitle(listOfNotNull(p.at, p.driverFirst).joinToString(" · "))
                    .addText(carContext.getString(if (mutual) R.string.connected else R.string.follows_you))
                    .setBrowsable(true)
                    .setOnClickListener {
                        screenManager.push(ProfileScreen(carContext, ConvoyBackend.SearchResult(
                            acct, p.handle, p.driverFirst, p.followers, following = mutual, followsYou = true,
                        )))
                    }
                    .build()
            )
        }
        val n = ConvoyBackend.followers.value.size
        return ListTemplate.Builder()
            .setTitle(carContext.resources.getQuantityString(R.plurals.followers_count, n, n))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

/** Vehicle detail screen for a vehicle sharing its location. Provides directions via GBI driving task view. */
class SharerDetailScreen(
    carContext: CarContext,
    private val owner: String,
    private val onFocusMap: ((String) -> Unit)? = null,
) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val now = System.currentTimeMillis()
        val shared = ConvoyBackend.shared.value[owner]
        val profile = ConvoyBackend.profiles.value[owner]

        if (shared == null) {
            return MessageTemplate.Builder(carContext.getString(R.string.not_sharing))
                .setHeaderAction(Action.BACK)
                .build()
        }

        val who = listOfNotNull(profile?.at, shared.driverFirst).joinToString(" · ").ifBlank { "@${owner.take(8)}" }

        val pane = Pane.Builder()
            .addRow(
                Row.Builder()
                    .setTitle(who)
                    .addText(statusText(shared, now))
                    .build()
            )

        // Primary Action: Directions via Google Built-in driving task view
        pane.addAction(
            Action.Builder()
                .setTitle(carContext.getString(R.string.directions))
                .setFlags(Action.FLAG_PRIMARY)
                .setBackgroundColor(carContext.brand)
                .setOnClickListener {
                    NavigationHelper.navigateTo(carContext, shared.lat, shared.lng, who)
                }
                .build()
        )

        // Secondary Action: Show on map
        onFocusMap?.let { callback ->
            pane.addAction(
                Action.Builder()
                    .setTitle(carContext.getString(R.string.list_show))
                    .setOnClickListener {
                        callback(owner)
                        screenManager.popToRoot()
                    }
                    .build()
            )
        }

        return PaneTemplate.Builder(pane.build())
            .setTitle(who)
            .setHeaderAction(Action.BACK)
            .build()
    }

    private fun statusText(s: ConvoyBackend.Shared, now: Long): String {
        val source = carContext.getString(if (s.source == "car") R.string.from_car else R.string.from_phone)
        return when (Freshness.of(s.ts, now)) {
            Freshness.LIVE -> "${carContext.getString(R.string.live)} · $source"
            Freshness.RECENT -> "${carContext.getString(R.string.updated_ago, Freshness.minutesAgo(s.ts, now))} · $source"
            Freshness.OFFLINE -> carContext.getString(R.string.offline)
        }
    }
}


package com.marvelapps.convoy.car

import androidx.core.content.ContextCompat
import android.os.Build
import android.content.pm.PackageManager
import android.Manifest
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
import com.marvelapps.convoy.location.ShareActions
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

private val CarContext.brand get() = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)

/**
 * Find people, typeahead style (how Instagram and X do it):
 *  - Every keystroke answers at once from people this car already knows (follows, followers,
 *    sharers), whose profiles are already in memory.
 *  - The public search index is asked in parallel, straight from the database (no function), and
 *    each answer is cached by prefix. Once a prefix came back complete, longer prefixes are
 *    filtered from it locally, so typing on and backspacing never wait on the network.
 *  - Ranked by relationship first (mutual, following, follows you), then exact match, then
 *    followers. With nothing typed, it suggests people to follow back and people you follow.
 * The car's keyboard works only while parked; the host enforces that.
 */
class FindScreen(carContext: CarContext) : Screen(carContext) {
    private var query = ""
    private val cache = HashMap<String, List<ConvoyBackend.IndexHit>>()
    private var fetchJob: Job? = null

    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.following, ConvoyBackend.followers, ConvoyBackend.profiles, ConvoyBackend.blocked)
                    .collect { invalidate() }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val callback = object : SearchTemplate.SearchCallback {
            override fun onSearchTextChanged(text: String) = onType(text)
            override fun onSearchSubmitted(text: String) = onType(text)
        }
        val builder = SearchTemplate.Builder(callback)
            .setHeaderAction(Action.BACK)
            .setSearchHint(carContext.getString(R.string.find_hint))
            .setInitialSearchText(query)
            // Not by default: on some head units (and the AAOS emulator) the host asks for the keyboard
            // before its surface has input focus, the request is dropped and never retried. Tapping
            // the search bar asks again once the surface is focused, which works everywhere.
            .setShowKeyboardByDefault(false)

        val token = ConvoyBackend.searchToken(query)
        val rows = if (token.isEmpty()) suggestions() else ranked(token)
        val list = ItemList.Builder().setNoItemsMessage(
            carContext.getString(
                when {
                    token.isEmpty() -> R.string.find_type_more
                    fetchJob?.isActive == true -> R.string.find_searching
                    else -> R.string.find_empty
                }
            )
        )
        rows.take(MAX_ROWS).forEach { r ->
            val followers = carContext.resources.getQuantityString(R.plurals.followers_count, r.followers, r.followers)
            val relation = when {
                r.following && r.followsYou -> carContext.getString(R.string.connected)
                r.followsYou -> carContext.getString(R.string.follows_you)
                r.following -> carContext.getString(R.string.following_label)
                else -> null
            }
            list.addItem(
                Row.Builder()
                    .setTitle("@${r.handle}")
                    .addText(listOfNotNull(r.driverFirst, relation, followers).joinToString(" · "))
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ProfileScreen(carContext, r)) }
                    .build()
            )
        }
        return builder.setItemList(list.build()).build()
    }

    private fun onType(text: String) {
        query = text
        val token = ConvoyBackend.searchToken(text)
        invalidate() // local answers right away
        if (token.isEmpty() || covered(token) != null) { fetchJob?.cancel(); return }
        fetchJob?.cancel()
        fetchJob = lifecycleScope.launch {
            delay(DEBOUNCE_MS)
            val hits = runCatching { ConvoyBackend.searchIndex(token) }.getOrNull()
            if (hits != null) cache[token] = hits
            if (ConvoyBackend.searchToken(query) == token || hits == null) invalidate()
        }
    }

    /** Index hits for [token] without asking the network: cached exactly, or narrowed from a complete shorter prefix. */
    private fun covered(token: String): List<ConvoyBackend.IndexHit>? {
        cache[token]?.let { return it }
        for (n in token.length - 1 downTo 1) {
            val shorter = cache[token.substring(0, n)] ?: continue
            if (shorter.size < ConvoyBackend.INDEX_PAGE) return shorter.filter { it.token.startsWith(token) }
        }
        return null
    }

    /** Best known index hits for [token] while a lookup is in flight: the closest cached prefix, narrowed. */
    private fun bestEffort(token: String): List<ConvoyBackend.IndexHit> {
        covered(token)?.let { return it }
        for (n in token.length - 1 downTo 1) {
            val shorter = cache[token.substring(0, n)] ?: continue
            return shorter.filter { it.token.startsWith(token) }
        }
        return emptyList()
    }

    private fun ranked(token: String): List<ConvoyBackend.SearchResult> {
        val me = (ConvoyBackend.account.value as? ConvoyBackend.Account.Ready)?.acct
        val blocked = ConvoyBackend.blocked.value
        val byAcct = LinkedHashMap<String, ConvoyBackend.SearchResult>()
        // People already known: matched on the @name, its parts, or the first name.
        ConvoyBackend.knownPeople().forEach { (acct, p) ->
            if (matches(token, p.handle, p.driverFirst)) byAcct[acct] = result(acct, p.handle, p.driverFirst, p.followers)
        }
        bestEffort(token).forEach { h ->
            if (h.acct !in byAcct) byAcct[h.acct] = result(h.acct, h.handle, h.driverFirst, h.followers)
        }
        val exact = token.replace(',', '.')
        return byAcct.values
            .filter { it.acct != me && it.acct !in blocked }
            .sortedWith(
                compareByDescending<ConvoyBackend.SearchResult> { it.handle == exact }
                    .thenByDescending { relationScore(it) }
                    .thenByDescending { it.handle.startsWith(exact) }
                    .thenByDescending { it.followers }
                    .thenBy { it.handle }
            )
    }

    private fun suggestions(): List<ConvoyBackend.SearchResult> {
        val blocked = ConvoyBackend.blocked.value
        return ConvoyBackend.knownPeople()
            .filter { (acct, _) -> acct !in blocked && (acct in ConvoyBackend.followers.value || acct in ConvoyBackend.following.value) }
            .map { (acct, p) -> result(acct, p.handle, p.driverFirst, p.followers) }
            // Follow-backs first: someone who follows you and you don't follow yet.
            .sortedWith(compareByDescending<ConvoyBackend.SearchResult> { it.followsYou && !it.following }.thenBy { it.handle })
    }

    private fun matches(token: String, handle: String, first: String?): Boolean {
        val h = ConvoyBackend.searchToken(handle)
        if (h.startsWith(token)) return true
        if (h.split(',', '_').drop(1).any { it.startsWith(token) }) return true
        val f = first?.let { ConvoyBackend.searchToken(it.replace(" ", "")) } ?: return false
        if (f.startsWith(token)) return true
        return first.split(' ').any { ConvoyBackend.searchToken(it).startsWith(token) }
    }

    private fun result(acct: String, handle: String, first: String?, followers: Int) = ConvoyBackend.SearchResult(
        acct, handle, first, followers,
        following = acct in ConvoyBackend.following.value,
        followsYou = acct in ConvoyBackend.followers.value,
    )

    private fun relationScore(r: ConvoyBackend.SearchResult) = when {
        r.following && r.followsYou -> 3
        r.following -> 2
        r.followsYou -> 1
        else -> 0
    }

    private companion object {
        const val DEBOUNCE_MS = 90L
        const val MAX_ROWS = 12
    }
}

/** A car's public profile: @name, who's driving, followers. Follow, unfollow, and share once connected. */
class ProfileScreen(carContext: CarContext, private var car: ConvoyBackend.SearchResult) : Screen(carContext) {
    private var busy = false

    init {
        // Follow state comes from this car's live lists, so it is right everywhere at once.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.following, ConvoyBackend.followers).collect {
                    car = car.copy(
                        following = car.acct in ConvoyBackend.following.value,
                        followsYou = car.acct in ConvoyBackend.followers.value,
                    )
                    invalidate()
                }
            }
        }
    }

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
        // Shows at once; ConvoyBackend undoes it if the server says no.
        val follow = !(car.acct in ConvoyBackend.following.value)
        car = car.copy(following = follow, followers = (car.followers + if (follow) 1 else -1).coerceAtLeast(0))
        invalidate()
        lifecycleScope.launch {
            runCatching { if (follow) ConvoyBackend.follow(car.acct) else ConvoyBackend.unfollow(car.acct) }
                .onFailure {
                    car = car.copy(following = !follow, followers = (car.followers + if (follow) -1 else 1).coerceAtLeast(0))
                    CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_SHORT).show()
                    invalidate()
                }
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
    initialScope: String = "drive",
) : Screen(carContext) {
    private var scope = initialScope

    /**
     * Switches act the moment they are slid: on shares (or invites) right away, off stops. This
     * holds what was just slid until the server's live lists catch up, so the switch never flickers.
     */
    private val pending = HashMap<String, Boolean>()

    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(
                    ConvoyBackend.connections, ConvoyBackend.profiles, ConvoyBackend.shared,
                    ConvoyBackend.grants, ConvoyBackend.invited, ConvoyBackend.blocked,
                ).collect { invalidate() }
            }
        }
    }

    /** Shared with now, or invited: what the switch shows unless a slide is still on its way. */
    private fun isOn(acct: String) =
        pending[acct] ?: (acct in ConvoyBackend.grants.value || acct in ConvoyBackend.invited.value)

    override fun onGetTemplate(): Template {
        val builder = ListTemplate.Builder().setTitle(carContext.getString(R.string.share_title)).setHeaderAction(Action.BACK)

        fun scopeRow(value: String, title: Int, text: Int) = Row.Builder()
            .setTitle(carContext.getString(title)).addText(carContext.getString(text))
            .setToggle(Toggle.Builder { on -> if (on) scope = value; invalidate() }.setChecked(scope == value).build())
            .build()
        val forList = ItemList.Builder()
            .addItem(scopeRow("drive", R.string.scope_drive, R.string.scope_drive_text))
            .addItem(scopeRow("hour", R.string.scope_hour, R.string.scope_hour_text))
            .build()

        val profiles = ConvoyBackend.profiles.value
        // Connections, anyone sharing with this car (to share back), anyone already shared with or
        // invited, and whoever was opened from a profile (they get an invite if not a connection).
        val candidates = ConvoyBackend.connections.value + ConvoyBackend.shared.value.keys +
            ConvoyBackend.grants.value.keys + ConvoyBackend.invited.value.keys + listOfNotNull(preselect)
        val people = (candidates - ConvoyBackend.blocked.value).mapNotNull { a ->
            val p = profiles[a] ?: if (a == preselect && preselectHandle != null) ConvoyBackend.Profile(preselectHandle, null, 0, 0) else null
            p?.let { a to it }
        }.sortedWith(compareByDescending<Pair<String, ConvoyBackend.Profile>> { it.first == preselect }.thenBy { it.second.handle })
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
            val invited = acct in ConvoyBackend.invited.value && pending[acct] == null
            withList.addItem(
                Row.Builder()
                    .setTitle(p.at)
                    .apply {
                        listOfNotNull(p.driverFirst, if (invited) carContext.getString(R.string.share_invited) else null)
                            .takeIf { it.isNotEmpty() }?.let { addText(it.joinToString(" · ")) }
                    }
                    .setToggle(Toggle.Builder { on -> slide(acct, on) }.setChecked(isOn(acct)).build())
                    .build()
            )
        }
        builder.addSectionedList(SectionedItemList.create(forList, carContext.getString(R.string.share_for)))
        builder.addSectionedList(SectionedItemList.create(withList.build(), carContext.getString(R.string.share_with)))
        // Everything already happened as it was slid; this just closes the screen.
        builder.setActionStrip(
            ActionStrip.Builder().addAction(
                Action.Builder().setTitle(carContext.getString(R.string.done)).setOnClickListener { screenManager.popToRoot() }.build()
            ).build()
        )
        return builder.build()
    }

    /** A switch was slid: share with (or invite) this person now, or stop sharing with them now. */
    private fun slide(acct: String, on: Boolean) {
        if (acct in ConvoyBackend.blocked.value) return
        pending[acct] = on
        invalidate()
        lifecycleScope.launch {
            if (on) {
                val result = runCatching { ConvoyBackend.startShare(listOf(acct), scope)[acct] }.getOrNull()
                when (result) {
                    "active", "invited" -> {
                        // The notification's "Share this drive" / "Share 1 hour" reuse these people.
                        ShareActions.remember(carContext, ConvoyBackend.grants.value.keys + acct)
                        LocationShareService.start(carContext)
                        askNotificationsOnce()
                        if (result == "invited") CarToast.makeText(carContext, R.string.invite_sent, CarToast.LENGTH_SHORT).show()
                    }
                    "rate-limited" -> CarToast.makeText(carContext, R.string.invites_limited, CarToast.LENGTH_LONG).show()
                    else -> CarToast.makeText(carContext, R.string.share_failed, CarToast.LENGTH_LONG).show()
                }
            } else {
                runCatching { ConvoyBackend.stopShare(acct) }
                    .onFailure { CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_SHORT).show() }
            }
            // Let the live lists decide from here (they have the server's answer by now, or soon).
            pending.remove(acct)
            invalidate()
        }
    }

    /**
     * The notification carries the quick share buttons, so after the first share (the moment it
     * becomes useful) ask once to show notifications. Never asked again.
     */
    private fun askNotificationsOnce() {
        if (Build.VERSION.SDK_INT < 33) return
        val perm = Manifest.permission.POST_NOTIFICATIONS
        if (ContextCompat.checkSelfPermission(carContext, perm) == PackageManager.PERMISSION_GRANTED) return
        val prefs = carContext.getSharedPreferences("consent", android.content.Context.MODE_PRIVATE)
        if (prefs.getBoolean("notif_asked", false)) return
        prefs.edit().putBoolean("notif_asked", true).apply()
        runCatching { carContext.requestPermissions(listOf(perm)) { _, _ -> } }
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


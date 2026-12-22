package com.marvelapps.convoy.data

import android.location.Location
import android.util.Log
import com.google.firebase.Firebase
import com.google.firebase.auth.auth
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.DatabaseReference
import com.google.firebase.database.ValueEventListener
import com.google.firebase.database.database
import com.google.firebase.functions.FirebaseFunctionsException
import com.google.firebase.functions.functions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await

/**
 * This car's Convoy identity and everything it shares and sees, from the new backend
 * (firebase/functions/convoy). The car signs in anonymously; that sign-in is this device's
 * credential, and `devices/{uid}` points it at the car's account.
 *
 * The car only ever writes its own position to `publish/{acct}`, and only while it is the
 * session's publisher. Everything else goes through Cloud Functions, which enforce who may see what.
 */
object ConvoyBackend {
    private const val TAG = "ConvoyBackend"
    /** Sharing that is on until stopped. The server also knows "drive" and "hour", from older versions. */
    private const val OPEN = "open"

    sealed interface Account {
        data object Loading : Account
        data object None : Account
        data class Ready(val acct: String) : Account
    }

    data class Profile(
        val handle: String, val driverFirst: String?, val followers: Int, val following: Int,
        /** Pin color the car picked ("#1A73E8"); null until it picks one. */
        val color: String? = null,
    ) {
        val at: String get() = "@$handle"
    }

    /** Someone who sees this car, until either side stops it. */
    data class Grant(val viewer: String)

    data class Session(val id: String, val publisher: String, val source: String, val startedAt: Long)

    /** A position someone is sharing with this car right now. */
    data class Shared(
        val owner: String, val lat: Double, val lng: Double, val ts: Long,
        val source: String, val driverFirst: String?, val expiresAt: Long,
    )

    data class SearchResult(
        val acct: String, val handle: String, val driverFirst: String?,
        val followers: Int, val following: Boolean, val followsYou: Boolean,
    )

    /** One entry of the public search index: what the app needs to draw a row, nothing private. */
    data class IndexHit(val token: String, val acct: String, val handle: String, val driverFirst: String?, val followers: Int)

    /**
     * Whether this car's @name is secured (a phone number verified). [secureBy] is when an unsecured
     * @name is released; null while sharing (the clock starts again when sharing ends).
     */
    data class Security(val secured: Boolean, val secureBy: Long?)

    data class SecureCode(val code: String, val url: String)

    /** A start or stop the driver tapped that the server hasn't answered yet. */
    data class Pending(val id: String, val action: String, val at: Long)

    /** The server's answer to a start or stop: who it reached; or a stable error reason. */
    data class ShareAnswer(val action: String, val active: List<String>, val invited: List<String>, val limited: Boolean, val error: String?)

    /** A failed call, with the server's stable reason ("taken", "not-connection", …) when it gave one. */
    class CallFailed(val reason: String?, message: String?) : Exception(message)

    private val db by lazy { Firebase.database }
    private val fns by lazy { Firebase.functions }

    private val _uid = MutableStateFlow<String?>(null)
    val uid: StateFlow<String?> = _uid

    private val _account = MutableStateFlow<Account>(Account.Loading)
    val account: StateFlow<Account> = _account

    private val _pending = MutableStateFlow<Pending?>(null)
    /** Set the moment the driver taps play or stop, so the screen changes at once; cleared by the answer. */
    val pending: StateFlow<Pending?> = _pending

    private val _answers = kotlinx.coroutines.flow.MutableSharedFlow<ShareAnswer>(extraBufferCapacity = 4)
    val answers: kotlinx.coroutines.flow.SharedFlow<ShareAnswer> = _answers

    /** What the play/stop button should show: the tap's intent while on its way, else the server's state. */
    val sharingShown: Boolean get() = _pending.value?.let { it.action == "start" } ?: (_session.value != null)

    private val _security = MutableStateFlow<Security?>(null)
    val security: StateFlow<Security?> = _security

    private val _profile = MutableStateFlow<Profile?>(null)
    val profile: StateFlow<Profile?> = _profile

    private val _following = MutableStateFlow<Set<String>>(emptySet())
    private val _followers = MutableStateFlow<Set<String>>(emptySet())
    /** Both follow each other: the only people a share can go to for now. */
    private val _connections = MutableStateFlow<Set<String>>(emptySet())
    val connections: StateFlow<Set<String>> = _connections
    val following: StateFlow<Set<String>> = _following
    /** Everyone following this car. Following never shares location. */
    val followers: StateFlow<Set<String>> = _followers

    data class MyName(val first: String?, val last: String?)

    private val _myName = MutableStateFlow(MyName(null, null))
    /** The current driver's name as saved (last name is private to this account). */
    val myName: StateFlow<MyName> = _myName
    private var driversSnap: DataSnapshot? = null
    private var activeDriver: String? = null

    private val _grants = MutableStateFlow<Map<String, Grant>>(emptyMap())
    /** Active grants: who can see this car right now. */
    val grants: StateFlow<Map<String, Grant>> = _grants

    private val _invited = MutableStateFlow<Map<String, Grant>>(emptyMap())
    /** Invites this car sent that are waiting for an answer. Those people see nothing yet. */
    val invited: StateFlow<Map<String, Grant>> = _invited

    data class Invite(val owner: String, val since: Long)

    private val _invites = MutableStateFlow<Map<String, Invite>>(emptyMap())
    /** Invites to see someone else's location, waiting for this car's answer. */
    val invites: StateFlow<Map<String, Invite>> = _invites

    private val _blocked = MutableStateFlow<Set<String>>(emptySet())
    val blocked: StateFlow<Set<String>> = _blocked

    /** People who added this car and wait for a yes or no. */
    fun waiting(): Set<String> = waiting(_followers.value, _following.value, _blocked.value)

    fun waiting(followers: Set<String>, following: Set<String>, blocked: Set<String>): Set<String> = followers - following - blocked

    private val _session = MutableStateFlow<Session?>(null)
    val session: StateFlow<Session?> = _session

    private val _shared = MutableStateFlow<Map<String, Shared>>(emptyMap())
    /** People sharing with this car, keyed by their account. */
    val shared: StateFlow<Map<String, Shared>> = _shared

    private val _profiles = MutableStateFlow<Map<String, Profile>>(emptyMap())
    /** Public profiles of the other accounts on screen (connections, sharers, viewers). */
    val profiles: StateFlow<Map<String, Profile>> = _profiles

    private val _localFix = MutableStateFlow<Location?>(null)
    val localFix: StateFlow<Location?> = _localFix

    private var started = false
    private var accountSubs = listOf<() -> Unit>()
    private val profileSubs = mutableMapOf<String, () -> Unit>()
    private var checkedLeftoverSession = false

    /** This device is the one allowed to send the car's position. */
    val isPublisher: Boolean get() = _session.value?.let { it.publisher == _uid.value } ?: false

    fun start(scope: CoroutineScope) {
        if (started) return
        started = true
        scope.launch {
            val id = signInWithRetry()
            _uid.value = id
            listen(db.getReference("devices/$id/acct")) { s ->
                val acct = s.getValue(String::class.java)
                if (acct == null) {
                    if (_account.value !is Account.None) onAccount(null)
                } else if ((_account.value as? Account.Ready)?.acct != acct) {
                    onAccount(acct)
                }
            }
        }
    }

    private suspend fun signInWithRetry(): String {
        var wait = 2_000L
        while (true) {
            try {
                Firebase.auth.currentUser?.let { return it.uid }
                return Firebase.auth.signInAnonymously().await().user!!.uid
            } catch (e: Exception) {
                Log.w(TAG, "Sign-in failed, retrying in ${wait / 1000}s", e)
                delay(wait)
                wait = (wait * 2).coerceAtMost(60_000L)
            }
        }
    }

    private fun onAccount(acct: String?) {
        accountSubs.forEach { it() }
        accountSubs = emptyList()
        profileSubs.values.forEach { it() }
        profileSubs.clear()
        _profile.value = null
        _security.value = null
        _following.value = emptySet(); _followers.value = emptySet(); _connections.value = emptySet()
        _grants.value = emptyMap(); _invited.value = emptyMap(); _invites.value = emptyMap(); _blocked.value = emptySet()
        _session.value = null; _shared.value = emptyMap(); _profiles.value = emptyMap()
        if (acct == null) { _account.value = Account.None; return }
        _account.value = Account.Ready(acct)

        accountSubs = listOf(
            listen(db.getReference("profiles/$acct")) { s -> _profile.value = parseProfile(s) },
            listen(db.getReference("accounts/$acct/activeDriver")) { s -> activeDriver = s.getValue(String::class.java); refreshMyName() },
            listen(db.getReference("accounts/$acct")) { s ->
                _security.value = if (!s.exists()) null else Security(
                    secured = s.child("securedAt").exists(),
                    secureBy = s.child("secureBy").getValue(Long::class.java),
                )
            },
            listen(db.getReference("drivers/$acct")) { s -> driversSnap = s; refreshMyName() },
            listen(db.getReference("follows/$acct")) { s ->
                _following.value = s.children.mapNotNull { it.key }.toSet(); refreshConnections()
            },
            listen(db.getReference("followers/$acct")) { s ->
                _followers.value = s.children.mapNotNull { it.key }.toSet(); refreshConnections()
            },
            listen(db.getReference("grants/$acct")) { s ->
                fun pick(state: String) = s.children.mapNotNull { g ->
                    val viewer = g.key ?: return@mapNotNull null
                    if (g.child("state").getValue(String::class.java) != state) return@mapNotNull null
                    viewer to Grant(viewer)
                }.toMap()
                _grants.value = pick("active")
                _invited.value = pick("invited")
                watchProfiles()
            },
            listen(db.getReference("incoming/$acct")) { s ->
                _invites.value = s.children.mapNotNull { i ->
                    val owner = i.key ?: return@mapNotNull null
                    if (i.child("state").getValue(String::class.java) != "invited") return@mapNotNull null
                    owner to Invite(owner, i.long("since"))
                }.toMap()
                watchProfiles()
            },
            listen(db.getReference("blocks/$acct")) { s ->
                _blocked.value = s.children.mapNotNull { it.key }.toSet()
                watchProfiles()
            },
            listen(db.getReference("sessions/$acct")) { s ->
                _session.value = if (!s.exists()) null else Session(
                    id = s.child("id").getValue(String::class.java) ?: "",
                    publisher = s.child("publisher").getValue(String::class.java) ?: "",
                    source = s.child("source").getValue(String::class.java) ?: "car",
                    startedAt = s.long("startedAt"),
                )
                endLeftoverDrive(acct)
                // A share just started from this car: send where it is now rather than waiting.
                if (isPublisher) {
                    _pending.value?.let { Perf.since("tap-${it.action}", it.id, "drive started on the server") }
                    _localFix.value?.let { publish(it) }
                }
            },
            listen(db.getReference("shareResults/$acct")) { s -> onShareResult(s) },
            listen(db.getReference("feeds/$acct")) { s ->
                _shared.value = s.children.mapNotNull { f ->
                    val owner = f.key ?: return@mapNotNull null
                    val lat = f.double("lat") ?: return@mapNotNull null
                    val lng = f.double("lng") ?: return@mapNotNull null
                    owner to Shared(
                        owner, lat, lng, f.long("ts"), f.child("source").getValue(String::class.java) ?: "car",
                        f.child("driverFirst").getValue(String::class.java), f.long("expiresAt"),
                    )
                }.toMap()
                watchProfiles()
            },
        )
    }

    /**
     * Sharing stays on until it's stopped, so a share picked up after a restart carries on. The
     * exception is one started by an earlier version of this app as "This drive": a new app process
     * is a new drive, so that one ends here, as the driver was told it would.
     */
    private fun endLeftoverDrive(acct: String) {
        if (checkedLeftoverSession) return
        checkedLeftoverSession = true
        if (!isPublisher) return
        db.getReference("grants/$acct").get().addOnSuccessListener { grants ->
            val current = grants.children.filter { it.child("state").getValue(String::class.java) in setOf("active", "invited") }
            if (current.isEmpty() || current.any { it.child("scope").getValue(String::class.java) == OPEN }) return@addOnSuccessListener
            Log.i(TAG, "Ending a drive share left over from before this start")
            CoroutineScope(kotlinx.coroutines.Dispatchers.Main).launch { runCatching { stopShare(null) } }
        }
    }

    private fun refreshMyName() {
        val d = activeDriver?.let { driversSnap?.child(it) }
        _myName.value = MyName(
            d?.child("first")?.getValue(String::class.java), d?.child("last")?.getValue(String::class.java),
        )
    }

    private fun refreshConnections() {
        _connections.value = _following.value intersect _followers.value
        watchProfiles()
    }

    private fun watchProfiles() {
        val wanted = _connections.value + _following.value + _followers.value + _shared.value.keys + _grants.value.keys + _invited.value.keys +
            _invites.value.keys + _blocked.value
        (profileSubs.keys - wanted).forEach { gone ->
            profileSubs.remove(gone)?.invoke()
            _profiles.update { it - gone }
        }
        (wanted - profileSubs.keys).forEach { acct ->
            profileSubs[acct] = listen(db.getReference("profiles/$acct")) { s ->
                val p = parseProfile(s)
                _profiles.update { if (p == null) it - acct else it + (acct to p) }
            }
        }
    }

    // ---- Calls -------------------------------------------------------------------------------

    private suspend fun call(name: String, data: Map<String, Any?> = emptyMap()): Map<*, *> {
        try {
            return fns.getHttpsCallable(name).call(data).await().data as? Map<*, *> ?: emptyMap<String, Any>()
        } catch (e: FirebaseFunctionsException) {
            val reason = (e.details as? Map<*, *>)?.get("reason") as? String
            throw CallFailed(reason, e.message)
        }
    }

    data class HandleCheck(val available: Boolean, val handle: String?, val reason: String?)

    suspend fun checkHandle(handle: String): HandleCheck {
        val r = call("checkHandle", mapOf("handle" to handle))
        return HandleCheck(r["available"] == true, r["handle"] as? String, r["reason"] as? String)
    }

    data class CarDetails(val make: String, val model: String, val year: Int?, val fromCar: Boolean)

    suspend fun createAccount(handle: String, firstName: String, lastName: String, vehicle: CarDetails?) {
        call("createAccount", mapOf(
            "handle" to handle, "firstName" to firstName, "lastName" to lastName, "kind" to "aaos",
            "vehicle" to vehicle?.let {
                mapOf("make" to it.make, "model" to it.model, "year" to it.year, "source" to if (it.fromCar) "car" else "manual")
            },
        ))
    }

    // ---- Search ------------------------------------------------------------------------------

    /** Turns typed text into the index's token form: lowercase, no accents, "." stored as ",". */
    fun searchToken(text: String): String {
        val t = java.text.Normalizer.normalize(text.trim().removePrefix("@").lowercase(), java.text.Normalizer.Form.NFKD)
            .replace(Regex("\\p{Mn}+"), "")
            .substringBefore(' ')
        return t.filter { it.isLetterOrDigit() || it == '_' || it == '.' }.replace('.', ',')
    }

    const val INDEX_PAGE = 20

    /**
     * Prefix lookup straight on the public index (one database round trip, no function, no cold
     * start). The database connection is already open, so this usually answers in well under 200 ms.
     */
    suspend fun searchIndex(token: String): List<IndexHit> {
        if (token.isEmpty()) return emptyList()
        val snap = db.getReference("search").orderByKey().startAt(token).endAt(token + "\uf8ff")
            .limitToFirst(INDEX_PAGE).get().await()
        return snap.children.mapNotNull { c ->
            val key = c.key ?: return@mapNotNull null
            IndexHit(
                token = key.substringBeforeLast('~'),
                acct = c.child("a").getValue(String::class.java) ?: return@mapNotNull null,
                handle = c.child("h").getValue(String::class.java) ?: return@mapNotNull null,
                driverFirst = c.child("f").getValue(String::class.java),
                followers = (c.child("n").getValue(Long::class.java) ?: 0L).toInt(),
            )
        }
    }

    /** People this car already knows (follows, followers, sharers), with their profiles loaded. */
    fun knownPeople(): Map<String, Profile> = _profiles.value

    /** Old path through the searchHandle function; kept for reference and older servers. */
    suspend fun search(query: String): List<SearchResult> {
        val list = call("searchHandle", mapOf("query" to query))["results"] as? List<*> ?: return emptyList()
        return list.mapNotNull { r ->
            val m = r as? Map<*, *> ?: return@mapNotNull null
            SearchResult(
                acct = m["acct"] as? String ?: return@mapNotNull null,
                handle = m["handle"] as? String ?: return@mapNotNull null,
                driverFirst = m["driverFirst"] as? String,
                followers = (m["followers"] as? Number)?.toInt() ?: 0,
                following = m["following"] == true,
                followsYou = m["followsYou"] == true,
            )
        }
    }

    /**
     * Follow and unfollow show straight away (like Instagram and X): the change is applied to this
     * car's lists first and undone if the server refuses. The live listener then confirms it.
     */
    suspend fun follow(acct: String) = optimistic(acct, add = true) { call("follow", mapOf("acct" to acct)) }
    suspend fun unfollow(acct: String) = optimistic(acct, add = false) { call("unfollow", mapOf("acct" to acct)) }

    private suspend fun optimistic(acct: String, add: Boolean, work: suspend () -> Unit) {
        val before = _following.value
        _following.value = if (add) before + acct else before - acct
        refreshConnections()
        try {
            work()
        } catch (e: Exception) {
            _following.value = if (add) _following.value - acct else _following.value + acct
            refreshConnections()
            throw e
        }
    }

    /** @return each recipient's result: "active", "invited", "unavailable" or "rate-limited". */
    suspend fun startShare(recipients: List<String>): Map<String, String> {
        val r = call("startShare", mapOf("recipients" to recipients, "scope" to OPEN))
        @Suppress("UNCHECKED_CAST")
        return (r["results"] as? Map<String, String>) ?: emptyMap()
    }

    // ---- Start / stop sharing (instant) -------------------------------------------------------

    /**
     * Start sharing with [recipients] until it's stopped. Written straight to the database over the open
     * connection: the screen flips at once, the write is queued if the car is offline, and the
     * server answers in shareResults/{acct}. No function call in the driver's way.
     */
    fun requestShare(recipients: List<String>) = request("start", recipients)

    /** Stop sharing, the same instant way. */
    fun requestStop() = request("stop", emptyList())

    private fun request(action: String, recipients: List<String>) {
        val acct = (_account.value as? Account.Ready)?.acct ?: return
        val uid = _uid.value ?: return
        val id = db.getReference("shareRequests").push().key ?: return
        val t = ServerClock.now()
        _pending.value = Pending(id, action, t)
        Perf.mark("tap-$action", id)
        val body = mutableMapOf<String, Any>("id" to id, "uid" to uid, "action" to action, "ts" to t)
        if (action == "start") body["scope"] = OPEN
        if (recipients.isNotEmpty()) body["recipients"] = recipients.withIndex().associate { (i, a) -> i.toString() to a }
        db.getReference("shareRequests/$acct").setValue(body)
            .addOnSuccessListener { Perf.since("tap-$action", id, "request reached the server") }
            .addOnFailureListener { e ->
                Log.w(TAG, "Share request refused", e)
                Diagnostics.error("request-$action", e)
                if (_pending.value?.id == id) _pending.value = null
                _answers.tryEmit(ShareAnswer(action, emptyList(), emptyList(), false, "failed"))
            }
        // Online and no answer within 20 s: give the button back so the driver can try again.
        CoroutineScope(kotlinx.coroutines.Dispatchers.Main).launch {
            delay(20_000)
            val p = _pending.value
            if (p?.id == id && com.marvelapps.convoy.net.Connectivity.online.value) {
                _pending.value = null
                _answers.tryEmit(ShareAnswer(action, emptyList(), emptyList(), false, "timeout"))
            }
        }
    }

    private fun onShareResult(s: DataSnapshot) {
        val id = s.child("id").getValue(String::class.java) ?: return
        val p = _pending.value ?: return
        if (p.id != id) return
        Perf.since("tap-${p.action}", id, "server answered")
        val results = s.child("results").children.associate { (it.key ?: "") to it.getValue(String::class.java) }
        _pending.value = null
        _answers.tryEmit(
            ShareAnswer(
                p.action, results.filterValues { it == "active" }.keys.sorted(), results.filterValues { it == "invited" }.keys.sorted(),
                results.containsValue("rate-limited"), s.child("error").getValue(String::class.java),
            )
        )
    }

    /** "Sarah" when they gave a first name, else "@sarah"; in the same order everywhere. */
    fun names(accts: Collection<String>): List<String> =
        accts.mapNotNull { a -> profiles.value[a]?.let { it.driverFirst ?: it.at } }.sorted()

    /** A code for the car to show as a QR code; null when the @name is already secured. */
    suspend fun startSecure(): SecureCode? {
        val r = call("startSecure")
        if (r["secured"] == true) return null
        return SecureCode(r["code"] as String, r["url"] as String)
    }

    /**
     * A code for a car with no @name to show as a QR code. The phone that keeps a car @name scans it,
     * picks the name, and the server links it to this car: [account] changes to Ready by itself.
     */
    suspend fun startCarSignIn(): SecureCode {
        val r = call("startCarSignIn")
        return SecureCode(r["code"] as String, r["url"] as String)
    }

    /**
     * This car lets go of its @name. The name and its people stay, kept with the phone number, so it
     * can sign in again. Sharing from this car stops. Refused ("not-secured") until the name has a number.
     */
    suspend fun signOut() {
        call("signOut")
        // The server removes devices/{uid}; the listener then sets None. Don't wait for it.
        onAccount(null)
    }

    /** This car's pin color on everyone's map. Shows here at once; the server confirms. */
    suspend fun setColor(hex: String) {
        val before = _profile.value
        _profile.value = before?.copy(color = hex)
        try { call("setColor", mapOf("color" to hex)) } catch (e: Exception) { _profile.value = before; throw e }
    }

    suspend fun setName(first: String, last: String) { call("setName", mapOf("firstName" to first, "lastName" to last)) }
    suspend fun removeFollower(acct: String) { call("removeFollower", mapOf("acct" to acct)) }
    suspend fun acceptInvite(owner: String) { call("acceptInvite", mapOf("owner" to owner)) }
    suspend fun declineInvite(owner: String) { call("declineInvite", mapOf("owner" to owner)) }
    suspend fun block(acct: String) { call("block", mapOf("acct" to acct)) }
    suspend fun unblock(acct: String) { call("unblock", mapOf("acct" to acct)) }
    suspend fun report(acct: String, reason: String) { call("report", mapOf("acct" to acct, "reason" to reason)) }

    /** Stop sharing with one viewer, or with everyone when [viewer] is null. */
    suspend fun stopShare(viewer: String?) {
        call("stopShare", if (viewer == null) emptyMap() else mapOf("viewer" to viewer))
    }

    // ---- Notifications ------------------------------------------------------------------------

    /** Where the server sends this car's notifications (alerts/RequestAlerts). Only the server can read it. */
    fun setAlertAddress(uid: String, address: String, on: Boolean) {
        db.getReference("fcmTokens/$uid/$address").setValue(if (on) true else null)
            .addOnFailureListener { Log.w(TAG, "Notification address not saved", it) }
    }

    // ---- Position ----------------------------------------------------------------------------

    fun reportLocalFix(location: Location) { _localFix.value = location; Diagnostics.fix(location.accuracy) }

    /** Sends this car's position, only while it is sharing and is the session's publisher. */
    fun publish(location: Location) {
        val acct = (_account.value as? Account.Ready)?.acct ?: return
        val session = _session.value ?: return
        if (!isPublisher) return
        db.getReference("publish/$acct").setValue(
            mapOf(
                "lat" to location.latitude, "lng" to location.longitude,
                "acc" to location.accuracy.toDouble().coerceAtLeast(0.0),
                // On the server's clock, so a car whose own clock is wrong still shows as live.
                "ts" to minOf(ServerClock.fromLocal(location.time), ServerClock.now()),
                "sessionId" to session.id,
            )
        ).addOnSuccessListener { Diagnostics.publishOk() }
            .addOnFailureListener { Log.w(TAG, "Position not accepted", it); Diagnostics.error("publish", it) }
    }

    // ---- Helpers -----------------------------------------------------------------------------

    private fun parseProfile(s: DataSnapshot): Profile? {
        val handle = s.child("handle").getValue(String::class.java) ?: return null
        return Profile(
            handle, s.child("driverFirst").getValue(String::class.java),
            s.long("followers").toInt(), s.long("following").toInt(),
            s.child("color").getValue(String::class.java),
        )
    }

    private fun DataSnapshot.long(key: String) = (child(key).value as? Number)?.toLong() ?: 0L
    private fun DataSnapshot.double(key: String) = (child(key).value as? Number)?.toDouble()

    private fun listen(ref: DatabaseReference, onData: (DataSnapshot) -> Unit): () -> Unit {
        val l = object : ValueEventListener {
            override fun onDataChange(snapshot: DataSnapshot) = onData(snapshot)
            override fun onCancelled(error: DatabaseError) {
                // Access ended (a share stopped or expired): treat it as empty.
                Log.w(TAG, "Listen ${ref.path} cancelled: ${error.message}")
            }
        }
        ref.addValueEventListener(l)
        return { ref.removeEventListener(l) }
    }
}

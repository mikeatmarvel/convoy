package com.marvelapps.convoy.data

import android.location.Location
import android.util.Log
import androidx.annotation.MainThread
import com.google.firebase.Firebase
import com.google.firebase.auth.auth
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.DatabaseReference
import com.google.firebase.database.ServerValue
import com.google.firebase.database.ValueEventListener
import com.google.firebase.database.database
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeout
import java.security.SecureRandom

/**
 * Realtime fleet state.
 *
 * Identity model (no login on the car):
 *  - Each car signs in anonymously; its Firebase uid IS its carId.
 *  - An owner is a phone-number account (Firebase phone auth on the phone, via the QR claim page).
 *  - Every car linked to the same owner can see every other car's location.
 *
 * Database layout:
 *  /cars/{carId}            { owner, name, addedAt }
 *  /owners/{uid}/cars/{id}  true
 *  /locations/{carId}       { lat, lng, bearing, speed, acc, ts }
 *  /claims/{code}           { carId, name, createdAt }   short-lived pairing codes
 */
object FleetRepository {
    private const val TAG = "FleetRepository"
    private const val CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789" // no 0/O/1/I/L

    private val db by lazy { Firebase.database }
    private val random = SecureRandom()

    private val _thisCarId = MutableStateFlow<String?>(null)
    val thisCarId: StateFlow<String?> = _thisCarId

    private val _ownerId = MutableStateFlow<String?>(null)
    val ownerId: StateFlow<String?> = _ownerId

    private val _vehicles = MutableStateFlow<Map<String, Vehicle>>(emptyMap())
    val vehicles: StateFlow<Map<String, Vehicle>> = _vehicles

    private var started = false
    private var ownerSub: Subscription? = null
    private var fleetSub: Subscription? = null
    private var visibleSub: Subscription? = null
    private val carSubs = mutableMapOf<String, List<Subscription>>()
    private val personSubs = mutableMapOf<String, Subscription>()
    private var namesSub: Subscription? = null
    private var ownerCarIds = emptySet<String>()

    /** The owner's convoys (id → name), for the "Showing:" switcher. */
    private val _convoys = MutableStateFlow<Map<String, String>>(emptyMap())
    val convoys: StateFlow<Map<String, String>> = _convoys

    /** Which of the owner's convoys each person/car is visible through. */
    private val _membership = MutableStateFlow<Map<String, Set<String>>>(emptyMap())
    val membership: StateFlow<Map<String, Set<String>>> = _membership

    /** The convoy the car is showing; null = all of them. Viewing only: it never changes who sees what. */
    val selectedConvoy = MutableStateFlow<String?>(null)
    private var circleCarIds = emptySet<String>()
    private var followedCarIds = emptySet<String>()

    suspend fun ensureSignedIn(): String {
        Firebase.auth.currentUser?.let { return it.uid }
        return Firebase.auth.signInAnonymously().await().user!!.uid
    }

    private suspend fun signInWithRetry(): String {
        var backoff = 5_000L
        while (true) {
            try {
                return ensureSignedIn()
            } catch (e: Exception) {
                Log.w(TAG, "Anonymous sign-in failed, retrying", e)
                delay(backoff)
                backoff = (backoff * 2).coerceAtMost(120_000L)
            }
        }
    }

    /** Idempotent. Retries sign-in until the car gets connectivity. */
    @MainThread
    fun start(scope: CoroutineScope) {
        if (started) return
        started = true
        scope.launch {
            val id = signInWithRetry()
            Log.i(TAG, "Car signed in as $id")
            _thisCarId.value = id
            // Lets the server recognize this car if it's added again under a new sign-in.
            com.marvelapps.convoy.ConvoyApp.deviceKey?.let { db.getReference("cars/$id/device").setValue(it) }
            watchHidden(id)
            watchViewers(id)
            watchInbox(id)
            watchFollowed(id)
            watchCar(id)
            ownerSub = db.getReference("cars/$id/owner").listen { snap ->
                onOwnerChanged(snap.getValue(String::class.java))
            }
        }
    }

    private fun onOwnerChanged(owner: String?) {
        if (owner == _ownerId.value && fleetSub != null) return
        _ownerId.value = owner
        fleetSub?.remove()
        visibleSub?.remove()
        namesSub?.remove()
        fleetSub = null
        visibleSub = null
        namesSub = null
        _convoys.value = emptyMap()
        _membership.value = emptyMap()
        selectedConvoy.value = null
        ownerCarIds = emptySet()
        circleCarIds = emptySet()
        if (owner == null) {
            lastPeople = emptyMap()
            lastOwnerPhones = emptySet()
            syncPeople(lastPeople, lastOwnerPhones)
            refreshCars()
            return
        }
        // The owner's own cars
        fleetSub = db.getReference("owners/$owner/cars").listen { snap ->
            ownerCarIds = snap.children.mapNotNull { it.key }.toSet()
            refreshCars()
        }
        namesSub = db.getReference("convoyNames/$owner").listen { snap ->
            _convoys.value = snap.children.mapNotNull { c -> c.key?.let { it to (c.getValue(String::class.java) ?: "Convoy") } }.toMap()
            if (selectedConvoy.value !in _convoys.value.keys) selectedConvoy.value = null
        }
        // Everything the owner can see through convoys: people sharing with them (and the owner's
        // own phone if they share), plus cars other members added to those circles.
        visibleSub = db.getReference("visibleTo/$owner").listen { snap ->
            val people = mutableMapOf<String, String>()
            val ownerPhones = mutableSetOf<String>()
            val cars = mutableSetOf<String>()
            val inConvoys = mutableMapOf<String, Set<String>>()
            snap.children.forEach { c ->
                val id = c.key ?: return@forEach
                inConvoys[id] = c.child("in").children.mapNotNull { it.key }.toSet()
                when (c.child("t").getValue(String::class.java)) {
                    "p" -> {
                        people[id] = c.child("name").getValue(String::class.java) ?: "Member"
                        if (c.child("self").getValue(Boolean::class.java) == true) ownerPhones += id
                    }
                    "c" -> {
                        cars += id
                        val ownerName = c.child("ownerName").getValue(String::class.java)
                        updateVehicle(id) { it.copy(ownerName = ownerName) }
                    }
                }
            }
            circleCarIds = cars
            _membership.value = inConvoys
            refreshCars()
            lastPeople = people
            lastOwnerPhones = ownerPhones
            syncPeople(people, ownerPhones)
        }
    }

    // People who chose not to share their location with this car. Read by the car itself only.
    private var lastPeople: Map<String, String> = emptyMap()
    private var lastOwnerPhones: Set<String> = emptySet()
    private var hiddenFromThisCar: Set<String> = emptySet()
    private var followerPeople: Map<String, String> = emptyMap()

    /** Cars this car follows (their codes were typed here, or they typed this car's): visibleTo/{self}. */
    private fun watchFollowed(self: String) {
        db.getReference("visibleTo/$self").listen { snap ->
            // Followers who turned on "Show me on this car".
            followerPeople = snap.children.filter { it.child("t").getValue(String::class.java) == "p" }
                .mapNotNull { p -> p.key?.let { it to (p.child("name").getValue(String::class.java) ?: "Someone") } }
                .toMap() - self
            syncPeople(lastPeople, lastOwnerPhones)
            followedCarIds = snap.children.filter { it.child("t").getValue(String::class.java) == "c" }.mapNotNull { c ->
                c.key?.also { id ->
                    val ownerName = c.child("ownerName").getValue(String::class.java)
                    if (ownerName != null) updateVehicle(id) { it.copy(ownerName = ownerName) }
                }
            }.toSet() - self
            refreshCars()
        }
    }

    /**
     * Tells the server this car's model ("2026 Nissan Rogue", or "" if the car won't say). The first
     * time, the server gives the car a unique name from it, like "Nissan Rogue Falcon".
     */
    fun reportModel(scope: CoroutineScope, model: String?) {
        scope.launch {
            val id = thisCarId.filterNotNull().first()
            db.getReference("cars/$id/model").setValue((model ?: "").take(60))
        }
    }

    /** Someone (a phone or a car) this car is shared with. */
    data class Follower(val id: String, val name: String, val isCar: Boolean)

    private val _followers = MutableStateFlow<List<Follower>?>(null)
    /** Everyone this car is shared with because they scanned or typed its code. Null until loaded. */
    val followers: StateFlow<List<Follower>?> = _followers

    /** This car is shared with someone, or has an owner: past first-run setup. */
    fun isSetUp() = _ownerId.value != null || !_followers.value.isNullOrEmpty()

    /** Stop sharing this car with one follower. */
    fun removeFollower(viewerId: String) {
        val self = _thisCarId.value ?: return
        _followers.value = _followers.value?.filterNot { it.id == viewerId } // show it right away
        db.getReference("carFollowerRemove/$self/$viewerId").setValue(true)
    }

    /** One convoy this car is in, as the car's "Who can see this car" screen shows it. */
    data class ConvoyViewers(val name: String, val people: String, val count: Int)

    private val _viewers = MutableStateFlow<Map<String, ConvoyViewers>?>(null)
    /** Convoys this car is in, by id. Null until loaded. */
    val viewers: StateFlow<Map<String, ConvoyViewers>?> = _viewers

    private fun watchViewers(self: String) {
        db.getReference("carViewers/$self").listen { snap ->
            _followers.value = snap.child("_followers").children.mapNotNull { f ->
                val id = f.key ?: return@mapNotNull null
                Follower(id, f.child("name").getValue(String::class.java) ?: "Someone", f.child("kind").getValue(String::class.java) == "c")
            }.sortedBy { it.name.lowercase() }
            if (!snap.exists()) { _viewers.value = emptyMap(); return@listen }
            _viewers.value = snap.children.filter { it.key?.startsWith("_") == false }.associate { c ->
                c.key!! to ConvoyViewers(
                    name = c.child("name").getValue(String::class.java) ?: "Convoy",
                    people = c.child("people").getValue(String::class.java) ?: "",
                    count = (c.child("count").value as? Number)?.toInt() ?: 0,
                )
            }
        }
    }

    /** Add this car to one of the owner's convoys, or take it out. The server checks and applies it. */
    fun setInConvoy(convoyId: String, on: Boolean) {
        val self = _thisCarId.value ?: return
        _viewers.value?.let { cur ->
            // Show the change right away; the server's answer replaces this.
            _viewers.value = if (on) cur + (convoyId to ConvoyViewers(_convoys.value[convoyId] ?: "Convoy", "", 0)) else cur - convoyId
        }
        db.getReference("carConvoyRequest/$self/$convoyId").setValue(on)
    }

    private fun watchHidden(self: String) {
        db.getReference("hiddenFromCar/$self").listen { snap ->
            hiddenFromThisCar = snap.children.mapNotNull { it.key }.toSet()
            syncPeople(lastPeople, lastOwnerPhones)
        }
    }

    /** Set this car's color for everyone ("#RRGGBB"), or null for the default. */
    fun setThisCarColor(hex: String?) {
        val self = _thisCarId.value ?: return
        db.getReference("cars/$self/color").setValue(hex)
    }

    /** Send a preset message. kind: "p" a person, "c" a car, "convoy" everyone in a convoy. */
    fun sendPreset(to: String, kind: String, preset: Int) {
        val self = _thisCarId.value ?: return
        db.getReference("outbox/$self").push().setValue(
            mapOf("to" to to, "kind" to kind, "preset" to preset, "ts" to ServerValue.TIMESTAMP)
        )
    }

    data class Incoming(val from: String, val text: String)

    private val _incoming = kotlinx.coroutines.flow.MutableSharedFlow<Incoming>(extraBufferCapacity = 8)
    /** Messages sent to this car. Each arrives once, then is removed from the server. */
    val incoming: kotlinx.coroutines.flow.SharedFlow<Incoming> = _incoming

    private fun watchInbox(self: String) {
        db.getReference("inbox/$self").addChildEventListener(object : com.google.firebase.database.ChildEventListener {
            override fun onChildAdded(s: DataSnapshot, previous: String?) {
                val text = s.child("text").getValue(String::class.java)
                if (text != null) _incoming.tryEmit(Incoming(s.child("from").getValue(String::class.java) ?: "Convoy", text))
                s.ref.removeValue()
            }
            override fun onChildChanged(s: DataSnapshot, previous: String?) {}
            override fun onChildRemoved(s: DataSnapshot) {}
            override fun onChildMoved(s: DataSnapshot, previous: String?) {}
            override fun onCancelled(e: com.google.firebase.database.DatabaseError) {}
        })
    }

    /** Add another car by the code it shows under its QR. The answer arrives on [addResult]. */
    fun addCarByCode(code: String) {
        val self = _thisCarId.value ?: return
        db.getReference("carAddResult/$self").removeValue()
        db.getReference("carAddRequest/$self").setValue(mapOf("code" to code, "ts" to ServerValue.TIMESTAMP))
    }

    data class AddResult(val result: String, val name: String?)

    /** Listens once for the server's answer to [addCarByCode], then clears it. */
    fun watchAddResult(onResult: (AddResult) -> Unit): () -> Unit {
        val self = _thisCarId.value ?: return {}
        val ref = db.getReference("carAddResult/$self")
        val l = object : com.google.firebase.database.ValueEventListener {
            override fun onDataChange(s: DataSnapshot) {
                val r = s.child("result").getValue(String::class.java) ?: return
                onResult(AddResult(r, s.child("name").getValue(String::class.java)))
                ref.removeValue()
            }
            override fun onCancelled(e: com.google.firebase.database.DatabaseError) {}
        }
        ref.addValueEventListener(l)
        return { ref.removeEventListener(l) }
    }

    /** "Sold this car?": the server takes it off the owner's account and every map. */
    fun releaseThisCar() {
        val self = _thisCarId.value ?: return
        db.getReference("releaseCar/$self").setValue(ServerValue.TIMESTAMP)
    }

    private fun refreshCars() {
        val self = _thisCarId.value ?: return
        syncCars(ownerCarIds + circleCarIds + followedCarIds + self)
    }

    private fun syncCars(ids: Set<String>) {
        (carSubs.keys - ids).forEach { gone ->
            carSubs.remove(gone)?.forEach { it.remove() }
            _vehicles.update { it - gone }
        }
        (ids - carSubs.keys).forEach { watchCar(it) }
    }

    private fun syncPeople(allPeople: Map<String, String>, ownerPhones: Set<String>) {
        val people = (followerPeople + allPeople) - hiddenFromThisCar
        (personSubs.keys - people.keys).forEach { gone ->
            personSubs.remove(gone)?.remove()
            _vehicles.update { it - gone }
        }
        people.forEach { (id, name) ->
            updateVehicle(id) { it.copy(name = name, isPerson = true, isOwnerPhone = id in ownerPhones) }
            if (personSubs.containsKey(id)) return@forEach
            personSubs[id] = db.getReference("presence/$id").listen { s ->
                if (!s.exists()) {
                    _vehicles.update { m -> m[id]?.let { m + (id to it.copy(lat = null, lng = null)) } ?: m }
                    return@listen
                }
                val lat = (s.child("lat").value as? Number)?.toDouble() ?: return@listen
                val lng = (s.child("lng").value as? Number)?.toDouble() ?: return@listen
                updateVehicle(id) {
                    it.copy(
                        lat = lat,
                        lng = lng,
                        speedMps = (s.child("speed").value as? Number)?.toFloat() ?: 0f,
                        ts = (s.child("ts").value as? Number)?.toLong() ?: 0L,
                        battery = (s.child("battery").value as? Number)?.toInt(),
                        isPerson = true,
                    )
                }
            }
        }
    }

    private fun watchCar(id: String) {
        if (carSubs.containsKey(id)) return
        carSubs[id] = listOf(
            db.getReference("cars/$id/name").listen { s ->
                val name = s.getValue(String::class.java)
                if (name != null) updateVehicle(id) { it.copy(name = name) }
            },
            db.getReference("cars/$id/color").listen { s ->
                updateVehicle(id) { it.copy(color = s.getValue(String::class.java)) }
            },
            db.getReference("locations/$id").listen { s ->
                if (!s.exists()) return@listen
                val lat = (s.child("lat").value as? Number)?.toDouble() ?: return@listen
                val lng = (s.child("lng").value as? Number)?.toDouble() ?: return@listen
                updateVehicle(id) {
                    it.copy(
                        lat = lat,
                        lng = lng,
                        bearing = (s.child("bearing").value as? Number)?.toFloat() ?: 0f,
                        speedMps = (s.child("speed").value as? Number)?.toFloat() ?: 0f,
                        ts = (s.child("ts").value as? Number)?.toLong() ?: 0L,
                    )
                }
            },
        )
    }

    private fun updateVehicle(id: String, fn: (Vehicle) -> Vehicle) {
        _vehicles.update { map ->
            val current = map[id] ?: Vehicle(id = id, isThisCar = id == _thisCarId.value)
            map + (id to fn(current))
        }
    }

    // ---- This car's GNSS -------------------------------------------------------------------

    /** Show our own pin immediately, even with no network. */
    fun reportLocalFix(loc: Location) {
        val id = _thisCarId.value ?: return
        updateVehicle(id) {
            it.copy(lat = loc.latitude, lng = loc.longitude, bearing = loc.bearing, speedMps = loc.speed, ts = loc.time)
        }
    }

    fun publishLocation(loc: Location) {
        val id = _thisCarId.value ?: return Unit.also { Log.w(TAG, "Fix dropped: car not signed in yet") }
        db.getReference("locations/$id").setValue(
            mapOf(
                "lat" to loc.latitude,
                "lng" to loc.longitude,
                "bearing" to loc.bearing.toDouble(),
                "speed" to loc.speed.toDouble(),
                "acc" to loc.accuracy.toDouble(),
                "ts" to loc.time,
                "source" to "car", // the car's own GPS: always preferred over a phone's
            )
        ).addOnSuccessListener { Log.d(TAG, "Location saved") }
            .addOnFailureListener { Log.e(TAG, "Location write refused: ${it.message}") }
    }

    // ---- Pairing ---------------------------------------------------------------------------

    /** Creates a short-lived code the owner's phone redeems after phone-number sign-in. */
    suspend fun createClaim(carName: String): String {
        val carId = ensureSignedIn()
        repeat(5) {
            val code = randomCode()
            try {
                withTimeout(15_000) {
                    db.getReference("claims/$code").setValue(
                        mapOf("carId" to carId, "name" to carName, "createdAt" to ServerValue.TIMESTAMP)
                    ).await()
                }
                return code
            } catch (e: Exception) {
                Log.w(TAG, "Claim code $code failed (collision or offline)", e)
                if (e is kotlinx.coroutines.CancellationException) throw e
            }
        }
        error("Could not create a pairing code")
    }

    fun deleteClaim(code: String) {
        db.getReference("claims/$code").removeValue()
    }

    fun claimRef(code: String): DatabaseReference = db.getReference("claims/$code")

    private fun randomCode(): String =
        (1..8).map { CODE_ALPHABET[random.nextInt(CODE_ALPHABET.length)] }.joinToString("")
}

class Subscription(private val ref: DatabaseReference, private val listener: ValueEventListener) {
    fun remove() = ref.removeEventListener(listener)
}

fun DatabaseReference.listen(onData: (DataSnapshot) -> Unit): Subscription {
    val listener = object : ValueEventListener {
        override fun onDataChange(snapshot: DataSnapshot) = onData(snapshot)
        override fun onCancelled(error: DatabaseError) {
            Log.w("FleetRepository", "Listener on $this cancelled: ${error.message}")
        }
    }
    addValueEventListener(listener)
    return Subscription(this, listener)
}

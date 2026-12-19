package com.marvelapps.convoy.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.firebase.Firebase
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.ValueEventListener
import com.google.firebase.database.database
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Can Convoy reach its server? The answer that matters is Firebase's own connection: when it's
 * up, sharing works, whatever Android thinks of the network. Android's view only explains why
 * it's down:
 *  - NO_NETWORK: the car has no connection at all.
 *  - SERVER_UNREACHABLE: the car has a connection, but Convoy's server can't be reached on it.
 *    Common with a carmaker's built-in data plan that only serves the carmaker's own apps.
 *
 * Android's "internet works" check (VALIDATED) is not required: some car networks never pass it
 * even though they work, which made Convoy say "No internet" while it was connected.
 */
object Connectivity {
    private const val TAG = "Connectivity"
    private const val STARTUP_GRACE_MS = 15_000L

    enum class Status { ONLINE, NO_NETWORK, SERVER_UNREACHABLE }

    private val _status = MutableStateFlow(Status.ONLINE)
    val status: StateFlow<Status> = _status

    private val _online = MutableStateFlow(true)
    /** True when Convoy's server is reachable right now. */
    val online: StateFlow<Boolean> = _online

    /** For the health report: what Android says about the network. */
    @Volatile var networkUp = false; private set
    @Volatile var validated = false; private set
    @Volatile var transports = ""; private set

    @Volatile private var dbUp = false
    @Volatile private var graceOver = false
    @Volatile private var started = false

    fun start(ctx: Context) {
        if (started) return
        started = true
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        recheck(cm)
        val request = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        cm.registerNetworkCallback(request, object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) { recheck(cm) }
            override fun onLost(network: Network) { recheck(cm) }
            override fun onAvailable(network: Network) { recheck(cm) }
        })
        Firebase.database.getReference(".info/connected").addValueEventListener(object : ValueEventListener {
            override fun onDataChange(s: DataSnapshot) {
                dbUp = s.getValue(Boolean::class.java) == true
                update()
            }
            override fun onCancelled(e: DatabaseError) {}
        })
        // Firebase takes a moment to connect at start: don't flash a warning for that.
        Handler(Looper.getMainLooper()).postDelayed({ graceOver = true; update() }, STARTUP_GRACE_MS)
    }

    @Suppress("DEPRECATION")
    private fun recheck(cm: ConnectivityManager) {
        val caps = cm.allNetworks.mapNotNull { cm.getNetworkCapabilities(it) }
            .filter { it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) }
        networkUp = caps.isNotEmpty()
        validated = caps.any { it.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) }
        transports = caps.joinToString(",") { c ->
            when {
                c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                c.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                else -> "other"
            } + if (c.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) "" else "(unvalidated)"
        }
        update()
    }

    private fun update() {
        val s = when {
            dbUp -> Status.ONLINE
            !graceOver && networkUp -> Status.ONLINE // still connecting
            !networkUp -> Status.NO_NETWORK
            else -> Status.SERVER_UNREACHABLE
        }
        if (s != _status.value) Log.i(TAG, "$s (network=$networkUp [$transports], firebase=$dbUp)")
        _status.value = s
        _online.value = s == Status.ONLINE
    }
}

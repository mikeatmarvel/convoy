package com.marvelapps.convoy.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.util.Log
import com.google.firebase.Firebase
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.ValueEventListener
import com.google.firebase.database.database
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Is the car online? Two signals: Android says a network can reach the internet (validated), and
 * Firebase's own connection is up. The car is shown as online only when both are true, so a
 * captive Wi-Fi or a dead cellular link is caught quickly.
 */
object Connectivity {
    private const val TAG = "Connectivity"

    private val _online = MutableStateFlow(true)
    val online: StateFlow<Boolean> = _online

    @Volatile private var netUp = true
    @Volatile private var dbUp = true
    @Volatile private var started = false
    private var dbSeenOnce = false

    fun start(ctx: Context) {
        if (started) return
        started = true
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        netUp = cm.getNetworkCapabilities(cm.activeNetwork)?.let { validated(it) } ?: false
        update()
        val request = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        cm.registerNetworkCallback(request, object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) { recheck(cm) }
            override fun onLost(network: Network) { recheck(cm) }
            override fun onAvailable(network: Network) { recheck(cm) }
        })
        Firebase.database.getReference(".info/connected").addValueEventListener(object : ValueEventListener {
            override fun onDataChange(s: DataSnapshot) {
                val up = s.getValue(Boolean::class.java) == true
                // Firebase reports "not connected" for a moment at every start: don't flash offline for it.
                if (!up && !dbSeenOnce) return
                dbSeenOnce = dbSeenOnce || up
                dbUp = up
                update()
            }
            override fun onCancelled(e: DatabaseError) {}
        })
    }

    private fun recheck(cm: ConnectivityManager) {
        netUp = cm.allNetworks.any { n -> cm.getNetworkCapabilities(n)?.let { validated(it) } == true }
        update()
    }

    private fun validated(c: NetworkCapabilities) =
        c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)

    private fun update() {
        val now = netUp && dbUp
        if (now != _online.value) Log.i(TAG, "online=$now (network=$netUp, database=$dbUp)")
        _online.value = now
    }
}

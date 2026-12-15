package com.marvelapps.convoy.car

import android.graphics.Bitmap
import android.graphics.Color
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.provider.Settings
import android.net.NetworkCapabilities
import android.util.Log
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.hardware.CarHardwareManager
import androidx.car.app.hardware.common.CarValue
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.core.graphics.set
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import com.marvelapps.convoy.BuildConfig
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import com.marvelapps.convoy.data.Subscription
import com.marvelapps.convoy.data.listen
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/**
 * Puts a QR code on the car screen. Every decision happens on the phone that scans it; the car
 * makes no choices. The same code serves three purposes, which only change the words here:
 *  - ADD: this car isn't on an account yet.
 *  - TRANSFER: a new owner scans and confirms "Move to my account" on their phone.
 */
class AddVehicleScreen(carContext: CarContext, private val mode: Mode = Mode.ADD) : Screen(carContext) {

    enum class Mode(val title: Int, val scanText: Int) {
        ADD(R.string.add_title, R.string.add_scan_text),
        TRANSFER(R.string.transfer_title, R.string.transfer_scan_text),
    }

    private var code: String? = null
    private var qr: Bitmap? = null
    private var failed = false
    private var claimSub: Subscription? = null
    private var expiryJob: Job? = null
    private var deletingCode: String? = null

    private val claimHost = BuildConfig.CLAIM_BASE_URL.trimEnd('/')

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onDestroy(owner: LifecycleOwner) {
                discardCode()
                unwatchNetwork()
            }
        })
        watchNetwork()
        newCode()
    }

    private fun newCode() {
        discardCode()
        failed = false
        invalidate()
        lifecycleScope.launch {
            try {
                val name = fetchCarName()
                val c = FleetRepository.createClaim(name)
                code = c
                qr = qrBitmap("$claimHost/c/$c")
                watchClaim(c)
                expiryJob = lifecycleScope.launch {
                    delay(CODE_TTL_MS - 30_000) // codes live 10 min server-side; rotate a bit early
                    newCode()
                }
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                Log.w("AddVehicleScreen", "Pairing code failed", e)
                failed = true
            }
            invalidate()
        }
    }

    /** The cloud function deletes the claim when the phone redeems it — that's our success signal. */
    private fun watchClaim(c: String) {
        var seen = false
        var result: String? = null
        var by: String? = null
        claimSub = FleetRepository.claimRef(c).listen { snap ->
            if (snap.exists()) {
                seen = true
                snap.child("result").getValue(String::class.java)?.let { result = it }
                snap.child("by").getValue(String::class.java)?.let { by = it }
            } else if (seen && c == code && deletingCode != c) {
                // Say what actually happened, whichever screen the code was shown from.
                val message = when (result) {
                    "followed" -> carContext.getString(R.string.shared_with, by ?: "them")
                    "already" -> carContext.getString(R.string.already_shared_with, by ?: "They")
                    "moved" -> carContext.getString(R.string.claim_moved)
                    else -> carContext.getString(R.string.add_success)
                }
                CarToast.makeText(carContext, message, CarToast.LENGTH_LONG).show()
                code = null
                screenManager.pop()
                // The moment sharing becomes useful: ask for location now, in context.
                if (result == "followed" && LocationConsent.nextStep(carContext) == LocationConsent.Step.FOREGROUND) {
                    screenManager.push(LocationPermissionScreen(carContext))
                }
            }
        }
    }

    private fun discardCode() {
        expiryJob?.cancel()
        claimSub?.remove()
        claimSub = null
        code?.let {
            deletingCode = it
            FleetRepository.deleteClaim(it)
        }
        code = null
        qr = null
    }

    // ---- Internet -------------------------------------------------------------------------

    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    /** When the car comes online (for example after joining a phone hotspot), retry automatically. */
    private fun watchNetwork() {
        val cm = carContext.getSystemService(ConnectivityManager::class.java) ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                    lifecycleScope.launch { if (failed) newCode() }
                }
            }
        }
        runCatching { cm.registerDefaultNetworkCallback(cb) }.onSuccess { networkCallback = cb }
    }

    private fun unwatchNetwork() {
        val cm = carContext.getSystemService(ConnectivityManager::class.java) ?: return
        networkCallback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        networkCallback = null
    }

    /** Opens the car's Wi-Fi settings so the driver can join a phone hotspot. Parked only. */
    private fun openWifiSettings() {
        val intents = listOf(
            Settings.ACTION_WIFI_SETTINGS,
            Settings.ACTION_WIRELESS_SETTINGS,
            Settings.ACTION_SETTINGS,
        )
        for (action in intents) {
            val ok = runCatching {
                carContext.startActivity(Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }.isSuccess
            if (ok) return
        }
        CarToast.makeText(carContext, R.string.wifi_settings_unavailable, CarToast.LENGTH_LONG).show()
    }

    /** True when Android says this app has a working (validated) internet connection. */
    private fun hasInternet(): Boolean {
        val cm = carContext.getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    override fun onGetTemplate(): Template {
        if (failed) {
            val offline = !hasInternet()
            val msg = if (offline) {
                carContext.getString(R.string.add_no_internet)
            } else {
                carContext.getString(R.string.add_server_error)
            }
            val builder = MessageTemplate.Builder(msg)
                .setTitle(carContext.getString(mode.title))
                .setHeaderAction(Action.BACK)
            if (offline) {
                builder.addAction(
                    Action.Builder()
                        .setTitle(carContext.getString(R.string.connect_hotspot))
                        .setFlags(Action.FLAG_PRIMARY)
                        .setOnClickListener(ParkedOnlyOnClickListener.create { openWifiSettings() })
                        .build()
                )
            }
            return builder
                .addAction(Action.Builder().setTitle(carContext.getString(R.string.retry)).setOnClickListener { newCode() }.build())
                .build()
        }

        val pane = Pane.Builder()
        val c = code
        val bmp = qr
        if (c == null || bmp == null) {
            pane.setLoading(true)
        } else {
            pane.setImage(CarIcon.Builder(IconCompat.createWithBitmap(bmp)).build())
            pane.addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.add_scan_title))
                    .addText(carContext.getString(mode.scanText))
                    .build()
            )
            pane.addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.add_manual_title, claimHost.removePrefix("https://")))
                    .addText(carContext.getString(R.string.add_manual_text, c.chunked(4).joinToString("-")))
                    .build()
            )
            pane.addAction(
                Action.Builder()
                    .setTitle(carContext.getString(R.string.add_new_code))
                    .setOnClickListener { newCode() }
                    .build()
            )
        }

        return PaneTemplate.Builder(pane.build())
            .setTitle(carContext.getString(mode.title))
            .setHeaderAction(Action.BACK)
            .build()
    }

    /** "2025 Make Model" from the vehicle's own properties; the owner can rename on the phone. */
    private suspend fun fetchCarName(): String = withTimeoutOrNull(3_000) {
        suspendCancellableCoroutine { cont ->
            try {
                val info = carContext.getCarService(CarHardwareManager::class.java).carInfo
                info.fetchModel(ContextCompat.getMainExecutor(carContext)) { model ->
                    val parts = listOf(model.year, model.manufacturer, model.name).mapNotNull { v ->
                        v.value?.toString()?.takeIf { v.status == CarValue.STATUS_SUCCESS && it.isNotBlank() }
                    }
                    if (cont.isActive) cont.resume(parts.joinToString(" ").ifBlank { "My car" })
                }
            } catch (e: Exception) {
                if (cont.isActive) cont.resume("My car")
            }
        }
    } ?: "My car"

    private fun qrBitmap(text: String, size: Int = 600): Bitmap {
        val matrix = QRCodeWriter().encode(
            text, BarcodeFormat.QR_CODE, size, size,
            mapOf(EncodeHintType.MARGIN to 2, EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M),
        )
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        for (x in 0 until size) for (y in 0 until size) {
            bmp[x, y] = if (matrix[x, y]) Color.BLACK else Color.WHITE
        }
        return bmp
    }

    private companion object {
        const val CODE_TTL_MS = 10 * 60_000L
    }
}

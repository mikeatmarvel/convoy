package com.marvelapps.convoy.car

import com.marvelapps.convoy.data.ServerClock
import android.graphics.Bitmap
import android.graphics.Color
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * "Keep @name yours": a QR code the driver scans with their phone, which opens a page that
 * verifies their phone number by text message. An @name not secured within 10 minutes is
 * released (the clock pauses while sharing). Closes by itself once secured.
 */
class SecureScreen(carContext: CarContext) : Screen(carContext) {
    private var code: ConvoyBackend.SecureCode? = null
    private var qr: CarIcon? = null
    private var failed = false

    init {
        lifecycleScope.launch { load() }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    merge(ConvoyBackend.security, ConvoyBackend.account, ConvoyBackend.profile).collect {
                        if (ConvoyBackend.account.value is ConvoyBackend.Account.None) { screenManager.popToRoot(); return@collect }
                        if (ConvoyBackend.security.value?.secured == true) {
                            CarToast.makeText(carContext, carContext.getString(R.string.secure_done, handle()), CarToast.LENGTH_LONG).show()
                            screenManager.pop()
                            return@collect
                        }
                        invalidate()
                    }
                }
                launch { while (isActive) { delay(30_000); invalidate() } } // minutes left
            }
        }
    }

    private suspend fun load() {
        failed = false
        val c = runCatching { ConvoyBackend.startSecure() }.getOrElse { failed = true; invalidate(); return }
        if (c == null) { screenManager.pop(); return } // already secured
        code = c
        qr = qrIcon(c.url)
        invalidate()
    }

    private fun handle() = ConvoyBackend.profile.value?.at ?: "@name"

    override fun onGetTemplate(): Template {
        val title = carContext.getString(R.string.secure_title, handle())
        val c = code
        val icon = qr
        if (c == null || icon == null) {
            if (failed) {
                return PaneTemplate.Builder(
                    Pane.Builder()
                        .addRow(Row.Builder().setTitle(carContext.getString(R.string.try_again)).build())
                        .addAction(Action.Builder().setTitle(carContext.getString(R.string.retry))
                            .setOnClickListener { lifecycleScope.launch { load() } }.build())
                        .build()
                ).setTitle(title).setHeaderAction(Action.BACK).build()
            }
            return PaneTemplate.Builder(Pane.Builder().setLoading(true).build()).setTitle(title).setHeaderAction(Action.BACK).build()
        }
        val pane = Pane.Builder()
            .setImage(icon)
            .addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.secure_scan))
                    .addText(timeText())
                    .build()
            )
            .addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.secure_or_visit, c.url.substringAfter("://").substringBeforeLast('/')))
                    .addText(carContext.getString(R.string.secure_code, c.code.chunked(4).joinToString(" ")))
                    .build()
            )
        return PaneTemplate.Builder(pane.build()).setTitle(title).setHeaderAction(Action.BACK).build()
    }

    private fun timeText(): String = secureTimeText(carContext)
}

/** A QR code for the phone to scan, black on white so every phone camera reads it. */
internal fun qrIcon(text: String): CarIcon {
    val size = 512
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size, mapOf(EncodeHintType.MARGIN to 2))
    val pixels = IntArray(size * size) { i -> if (matrix.get(i % size, i / size)) Color.BLACK else Color.WHITE }
    val bmp = Bitmap.createBitmap(pixels, size, size, Bitmap.Config.ARGB_8888)
    return CarIcon.Builder(IconCompat.createWithBitmap(bmp)).build()
}

/** "Held for 7 more min", or that the clock waits while sharing. Shared with the main screen row. */
fun secureTimeText(carContext: CarContext): String {
    val by = ConvoyBackend.security.value?.secureBy ?: return carContext.getString(R.string.secure_paused)
    val min = ((by - ServerClock.now()).coerceAtLeast(0) + 59_999) / 60_000
    return carContext.getString(R.string.secure_left, min.toInt())
}

package com.marvelapps.convoy.car

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.LongMessageTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Template
import androidx.core.content.ContextCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.marvelapps.convoy.R
import com.marvelapps.convoy.location.LocationShareService

/**
 * Location permission, following Apple's Human Interface Guidelines for privacy prompts:
 *  - Ask in context: only after the driver adds this car to an account (the moment sharing becomes
 *    useful), or when they tap the location row on the map. Never on launch.
 *  - One permission per ask. "While using" first; "all the time" is a separate, later ask, offered
 *    once right after the first share starts (see [askAfterShare]). Notifications are not bundled in.
 *  - Google Play's prominent disclosure (what's collected, why, and that it continues when the app
 *    is closed), then "Agree", then Android's own dialog straight after. Only "Agree" is consent;
 *    "Not now" and Back ask for nothing.
 *  - Once Android stops showing its dialog (denied twice), offer "Open Settings" instead.
 *
 * Android's dialog isn't allowed while driving, so the main button is parked-only.
 */
class LocationPermissionScreen(carContext: CarContext) : Screen(carContext) {

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) {
                // Granted in Settings while this screen was open: nothing left to ask.
                val step = LocationConsent.nextStep(carContext)
                if (step != LocationConsent.Step.FOREGROUND) LocationShareService.start(carContext)
                if (step == LocationConsent.Step.DONE) screenManager.pop() else invalidate()
            }
        })
    }

    override fun onGetTemplate(): Template {
        val step = LocationConsent.nextStep(carContext)
        val background = step == LocationConsent.Step.BACKGROUND
        val blocked = LocationConsent.isBlocked(carContext, background)

        val title: Int
        val message: Int
        val button: Int
        when {
            blocked -> { title = R.string.perm_off_title; message = R.string.perm_off_message; button = R.string.perm_open_settings }
            background -> { title = R.string.perm_bg_title; message = R.string.perm_bg_message; button = R.string.perm_agree }
            else -> { title = R.string.perm_title; message = R.string.perm_message; button = R.string.perm_agree }
        }
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)

        val primary = Action.Builder()
            .setTitle(carContext.getString(button))
            .setFlags(Action.FLAG_PRIMARY)
            .setBackgroundColor(brand)
            .setOnClickListener(ParkedOnlyOnClickListener.create {
                if (blocked) openSettings() else request(background)
            })
            .build()
        val later = Action.Builder()
            .setTitle(carContext.getString(R.string.perm_not_now))
            // LongMessageTemplate takes parked-only buttons only; Back still leaves while driving.
            .setOnClickListener(ParkedOnlyOnClickListener.create { screenManager.pop() })
            .build()

        // A long message: the car shows all of it (scrolling if needed) instead of cutting it off
        // after two lines like MessageTemplate does. Play needs the whole disclosure readable.
        return LongMessageTemplate.Builder(carContext.getString(message))
            .setTitle(carContext.getString(title))
            .setHeaderAction(Action.BACK)
            .addAction(primary)
            .addAction(later)
            .build()
    }

    private fun request(background: Boolean) {
        val perms = if (background) {
            listOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        carContext.requestPermissions(perms) { granted, _ ->
            val wanted = if (background) Manifest.permission.ACCESS_BACKGROUND_LOCATION else Manifest.permission.ACCESS_FINE_LOCATION
            if (wanted in granted) {
                LocationShareService.start(carContext)
                CarToast.makeText(carContext, R.string.perm_done, CarToast.LENGTH_SHORT).show()
            } else {
                LocationConsent.recordDenial(carContext, background)
            }
            // One ask per visit: "all the time" is offered later from the map, never chained here.
            screenManager.pop()
        }
    }

    private fun openSettings() {
        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", carContext.packageName, null))
        for (intent in listOf(details, Intent(Settings.ACTION_SETTINGS))) {
            if (runCatching { carContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess) return
        }
        CarToast.makeText(carContext, R.string.perm_settings_hint, CarToast.LENGTH_LONG).show()
    }
}

/** Where the car is in the location consent flow. */
object LocationConsent {
    enum class Step { FOREGROUND, BACKGROUND, DONE }

    private const val PREFS = "consent"
    private const val KEY_BG_OFFERED = "bg_offered"

    fun nextStep(ctx: Context): Step = when {
        !granted(ctx, Manifest.permission.ACCESS_FINE_LOCATION) -> Step.FOREGROUND
        Build.VERSION.SDK_INT >= 29 && !granted(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION) -> Step.BACKGROUND
        else -> Step.DONE
    }

    /** Android stops showing its dialog after two denials; from then on only Settings can change it. */
    fun isBlocked(ctx: Context, background: Boolean): Boolean = denials(ctx, background) >= 2

    /**
     * True once: the first time a share has started and "all the time" isn't granted yet.
     * Declined or not, it's never offered again on its own; Settings can still turn it on.
     */
    fun offerBackgroundOnce(ctx: Context): Boolean {
        if (nextStep(ctx) != Step.BACKGROUND) return false
        val p = prefs(ctx)
        if (p.getBoolean(KEY_BG_OFFERED, false)) return false
        p.edit().putBoolean(KEY_BG_OFFERED, true).apply()
        return true
    }

    fun recordDenial(ctx: Context, background: Boolean) {
        val p = prefs(ctx)
        p.edit().putInt(key(background), denials(ctx, background) + 1).apply()
    }

    private fun denials(ctx: Context, background: Boolean) = prefs(ctx).getInt(key(background), 0)
    private fun key(background: Boolean) = if (background) "denied_bg" else "denied_fg"
    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun granted(ctx: Context, perm: String) =
        ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
}

/**
 * Right after a share starts: the first time, offer to keep sharing when Convoy is closed
 * ("Allow all the time"); otherwise ask once for notifications. One ask at a time, never both.
 */
fun askAfterShare(carContext: CarContext, screenManager: androidx.car.app.ScreenManager) {
    if (LocationConsent.offerBackgroundOnce(carContext)) {
        screenManager.push(LocationPermissionScreen(carContext))
    } else {
        askNotificationsOnce(carContext)
    }
}

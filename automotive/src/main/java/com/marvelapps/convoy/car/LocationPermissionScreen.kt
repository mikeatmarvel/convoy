package com.marvelapps.convoy.car

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Template
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.marvelapps.convoy.R
import com.marvelapps.convoy.location.LocationShareService

/**
 * Explains location sharing before Android's permission dialog appears, in two steps:
 *  1. While using the app (fine location), which starts sharing right away.
 *  2. All the time (background location), so convoys still see the car after it restarts.
 *
 * Android's permission dialog isn't allowed while driving, so Allow is parked-only: while the car
 * moves, the host greys it out and says why. The rest of the app keeps working either way.
 */
class LocationPermissionScreen(carContext: CarContext) : Screen(carContext) {

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) {
                // Granted elsewhere (for example in Settings) while this screen was open.
                if (LocationConsent.nextStep(carContext) == LocationConsent.Step.DONE) {
                    LocationShareService.start(carContext)
                    screenManager.pop()
                }
            }
        })
    }

    override fun onGetTemplate(): Template {
        val background = LocationConsent.nextStep(carContext) != LocationConsent.Step.FOREGROUND
        val title = carContext.getString(if (background) R.string.perm_bg_title else R.string.perm_title)
        val message = carContext.getString(if (background) R.string.perm_bg_message else R.string.perm_message)

        val allow = Action.Builder()
            .setTitle(carContext.getString(if (background) R.string.perm_bg_allow else R.string.perm_allow))
            .setFlags(Action.FLAG_PRIMARY)
            .setBackgroundColor(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
            .setOnClickListener(ParkedOnlyOnClickListener.create { request(background) })
            .build()
        val later = Action.Builder()
            .setTitle(carContext.getString(R.string.perm_not_now))
            .setOnClickListener {
                LocationConsent.markAsked(carContext)
                screenManager.pop()
            }
            .build()

        return MessageTemplate.Builder(message)
            .setTitle(title)
            .setHeaderAction(Action.BACK)
            .setIcon(
                CarIcon.Builder(IconCompat.createWithResource(carContext, R.drawable.ic_car))
                    .setTint(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
                    .build()
            )
            .addAction(allow)
            .addAction(later)
            .build()
    }

    private fun request(background: Boolean) {
        LocationConsent.markAsked(carContext)
        val perms = if (background) {
            listOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        } else {
            buildList {
                add(Manifest.permission.ACCESS_FINE_LOCATION)
                add(Manifest.permission.ACCESS_COARSE_LOCATION)
                // Lets the "sharing location" notification show; sharing works without it.
                if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        carContext.requestPermissions(perms) { granted, _ ->
            android.util.Log.i("LocationShare", "Permission result: granted=$granted")
            when {
                Manifest.permission.ACCESS_FINE_LOCATION in granted -> {
                    LocationShareService.start(carContext)
                    invalidate() // moves on to the "all the time" step, or closes
                }
                Manifest.permission.ACCESS_BACKGROUND_LOCATION in granted -> {
                    CarToast.makeText(carContext, R.string.perm_done, CarToast.LENGTH_LONG).show()
                    screenManager.pop()
                }
                else -> {
                    CarToast.makeText(carContext, R.string.perm_denied, CarToast.LENGTH_LONG).show()
                    screenManager.pop()
                }
            }
        }
    }
}

/** Where the car is in the location consent flow, and whether we've already asked once. */
object LocationConsent {
    enum class Step { FOREGROUND, BACKGROUND, DONE }

    private const val PREFS = "consent"
    private const val ASKED = "location_asked"

    fun nextStep(ctx: Context): Step = when {
        !granted(ctx, Manifest.permission.ACCESS_FINE_LOCATION) -> Step.FOREGROUND
        Build.VERSION.SDK_INT >= 29 && !granted(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION) -> Step.BACKGROUND
        else -> Step.DONE
    }

    /** Show the explanation by itself only the first time; after that the map offers a row instead. */
    fun shouldPromptOnLaunch(ctx: Context): Boolean =
        nextStep(ctx) != Step.DONE && !ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(ASKED, false)

    fun markAsked(ctx: Context) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(ASKED, true).apply()
    }

    private fun granted(ctx: Context, perm: String) =
        ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
}

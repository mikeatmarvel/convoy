package com.marvelapps.convoy.car

import android.content.Context
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * First-run welcome: one screen, one promise, one action. Shown once, only before the car is on an
 * account. No permission asks here; location is asked after the car is added.
 */
class WelcomeScreen(carContext: CarContext) : Screen(carContext) {

    init {
        Welcome.markSeen(carContext)
        // Already shared (for example after a reinstall): skip straight to the map.
        lifecycleScope.launch {
            kotlinx.coroutines.flow.combine(FleetRepository.ownerId, FleetRepository.followers) { o, f -> o != null || !f.isNullOrEmpty() }
                .first { it }
            screenManager.pop()
        }
    }

    override fun onGetTemplate(): Template {
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        return MessageTemplate.Builder(carContext.getString(R.string.welcome_message))
            .setTitle(carContext.getString(R.string.welcome_title))
            .setHeaderAction(Action.APP_ICON)
            .setIcon(CarIcon.Builder(IconCompat.createWithResource(carContext, R.drawable.ic_car)).setTint(brand).build())
            .addAction(
                Action.Builder()
                    .setTitle(carContext.getString(R.string.welcome_add))
                    .setFlags(Action.FLAG_PRIMARY)
                    .setBackgroundColor(brand)
                    .setOnClickListener {
                        screenManager.pop()
                        screenManager.push(AddVehicleScreen(carContext))
                    }
                    .build()
            )
            .addAction(
                Action.Builder()
                    .setTitle(carContext.getString(R.string.welcome_later))
                    .setOnClickListener { screenManager.pop() }
                    .build()
            )
            .build()
    }
}

object Welcome {
    private const val PREFS = "onboarding"
    private const val SEEN = "welcome_seen"

    fun shouldShow(ctx: Context): Boolean =
        !ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(SEEN, false)

    fun markSeen(ctx: Context) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(SEEN, true).apply()
    }
}

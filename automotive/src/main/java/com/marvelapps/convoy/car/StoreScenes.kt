package com.marvelapps.convoy.car

import android.content.Intent
import androidx.car.app.CarContext
import androidx.car.app.ScreenManager
import com.marvelapps.convoy.BuildConfig
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.location.ShareDefaults
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * Store screenshots only (the "screenshots" build, BuildConfig.STORE_SCENES). tools/car-screenshots.js
 * opens screens with adb instead of tapping, so the shots come out the same on any emulator profile:
 *
 *   adb shell am start -n com.marvelapps.convoy/androidx.car.app.activity.CarAppActivity \
 *       --es scene find --es query be
 *
 * Scenes: setup (handle, first, color), home, play, share, sharing-with, find (query), invite,
 * settings, pin-color. Every other build ignores the extras.
 */
object StoreScenes {
    const val EXTRA = "scene"

    fun handle(intent: Intent?, carContext: CarContext, screens: ScreenManager, scope: CoroutineScope) {
        if (!BuildConfig.STORE_SCENES) return
        val scene = intent?.getStringExtra(EXTRA) ?: return
        fun arg(name: String) = intent.getStringExtra(name)
        when (scene) {
            "setup" -> scope.launch {
                runCatching {
                    if (ConvoyBackend.profile.value == null) {
                        ConvoyBackend.createAccount(arg("handle") ?: "bluevan", arg("first") ?: "", "", null)
                    }
                    arg("color")?.let { ConvoyBackend.setColor(it) }
                }.onFailure { android.util.Log.e("StoreScenes", "setup failed", it) }
            }
            "home" -> screens.popToRoot()
            "play" -> { screens.popToRoot(); ShareDefaults.shareNow(carContext) }
            "share" -> open(screens, ShareScreen(carContext))
            "sharing-with" -> open(screens, SharingWithScreen(carContext))
            "find" -> open(screens, FindScreen(carContext, arg("query") ?: ""))
            "invite" -> ConvoyBackend.invites.value.keys.firstOrNull()?.let { open(screens, InviteScreen(carContext, it)) }
            "settings" -> open(screens, SettingsScreen(carContext) { screens.pop() })
            "pin-color" -> open(screens, PinColorScreen(carContext))
        }
    }

    /** One level above home, so every shot has the same back stack. */
    private fun open(screens: ScreenManager, screen: androidx.car.app.Screen) {
        screens.popToRoot()
        screens.push(screen)
    }
}

package com.marvelapps.convoy.car

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import androidx.car.app.CarAppService
import androidx.car.app.Screen
import androidx.car.app.ScreenManager
import androidx.car.app.Session
import androidx.car.app.validation.HostValidator
import com.marvelapps.convoy.ConvoyApp
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.location.LocationShareService

class ConvoyCarAppService : CarAppService() {

    override fun createHostValidator(): HostValidator {
        val debuggable = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        return if (debuggable) {
            HostValidator.ALLOW_ALL_HOSTS_VALIDATOR
        } else {
            HostValidator.Builder(applicationContext)
                .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
                .build()
        }
    }

    override fun onCreateSession(): Session = ConvoySession()
}

class ConvoySession : Session() {

    private var home: HomeScreen? = null

    override fun onCreateScreen(intent: Intent): Screen {
        val scope = (carContext.applicationContext as ConvoyApp).appScope
        ConvoyBackend.start(scope)
        // Location is asked for in context, when the driver first shares. If it's already allowed,
        // start the service so the map shows this car; nothing is sent until the driver shares.
        if (LocationShareService.hasLocationPermission(carContext)) LocationShareService.start(carContext)
        return newHome()
    }

    /** The main screen makes its own replacement when the map is changed in Settings. */
    private fun newHome(): HomeScreen = HomeScreen(carContext) { newHome() }.also { home = it }

    override fun onNewIntent(intent: Intent) {
        StoreScenes.handle(intent, carContext, carContext.getCarService(ScreenManager::class.java),
            (carContext.applicationContext as ConvoyApp).appScope)
    }

    override fun onCarConfigurationChanged(newConfiguration: Configuration) {
        home?.onDayNightChanged()
    }
}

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
import com.marvelapps.convoy.alerts.RequestAlerts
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
        val main = newHome()
        opened()
        // Opened by a "wants to connect" notification: the request, with the main screen behind it.
        val from = RequestAlerts.requestFrom(intent) ?: return main
        carContext.getCarService(ScreenManager::class.java).push(main)
        return RequestScreen(carContext, from)
    }

    /** Notifications may have been switched on or off since last time, and Convoy now shows requests itself. */
    private fun opened() {
        val app = carContext.applicationContext
        RequestAlerts.refresh(app)
        RequestAlerts.clear(app)
    }

    /** The main screen makes its own replacement when the map is changed in Settings. */
    private fun newHome(): HomeScreen = HomeScreen(carContext) { newHome() }.also { home = it }

    override fun onNewIntent(intent: Intent) {
        opened()
        RequestAlerts.requestFrom(intent)?.let { from ->
            val screens = carContext.getCarService(ScreenManager::class.java)
            screens.popToRoot()
            home?.replaceIfMapChanged() // before the request covers it: Back must not show the old map
            screens.push(RequestScreen(carContext, from))
            return
        }
        StoreScenes.handle(intent, carContext, carContext.getCarService(ScreenManager::class.java),
            (carContext.applicationContext as ConvoyApp).appScope)
    }

    override fun onCarConfigurationChanged(newConfiguration: Configuration) {
        home?.onDayNightChanged()
    }
}

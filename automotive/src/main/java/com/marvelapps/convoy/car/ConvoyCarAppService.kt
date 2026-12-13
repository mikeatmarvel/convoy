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
import com.marvelapps.convoy.data.FleetRepository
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

    private var mapScreen: FleetMapScreen? = null

    override fun onCreateScreen(intent: Intent): Screen {
        FleetRepository.start((carContext.applicationContext as ConvoyApp).appScope)
        val map = FleetMapScreen(carContext).also { mapScreen = it }
        // Already allowed: start sharing. Never asked: explain first, with the map underneath.
        if (LocationShareService.hasLocationPermission(carContext)) LocationShareService.start(carContext)
        if (LocationConsent.shouldPromptOnLaunch(carContext)) {
            carContext.getCarService(ScreenManager::class.java).push(map)
            return LocationPermissionScreen(carContext)
        }
        return map
    }

    override fun onCarConfigurationChanged(newConfiguration: Configuration) {
        mapScreen?.onDayNightChanged()
    }
}

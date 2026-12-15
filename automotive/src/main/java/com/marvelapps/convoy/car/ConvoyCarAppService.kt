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
import kotlinx.coroutines.launch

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
        val scope = (carContext.applicationContext as ConvoyApp).appScope
        FleetRepository.start(scope)
        scope.launch { FleetRepository.reportModel(scope, CarModel.fetch(carContext)) }
        val map = FleetMapScreen(carContext).also { mapScreen = it }
        // Already allowed: start sharing. Not allowed: no prompt on launch; we ask when the car is
        // added to an account, and the map offers a quiet row meanwhile.
        if (LocationShareService.hasLocationPermission(carContext)) LocationShareService.start(carContext)
        // First run: one welcome screen over the map, then never again.
        if (Welcome.shouldShow(carContext)) {
            carContext.getCarService(ScreenManager::class.java).push(map)
            return WelcomeScreen(carContext)
        }
        return map
    }

    override fun onCarConfigurationChanged(newConfiguration: Configuration) {
        mapScreen?.onDayNightChanged()
    }
}

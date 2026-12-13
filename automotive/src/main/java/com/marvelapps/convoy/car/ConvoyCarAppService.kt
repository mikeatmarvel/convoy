package com.marvelapps.convoy.car

import android.Manifest
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.os.Build
import androidx.car.app.CarAppService
import androidx.car.app.Screen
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
        requestLocationThenShare()
        return FleetMapScreen(carContext).also { mapScreen = it }
    }

    override fun onCarConfigurationChanged(newConfiguration: Configuration) {
        mapScreen?.onDayNightChanged()
    }

    private fun requestLocationThenShare() {
        if (LocationShareService.hasLocationPermission(carContext)) {
            android.util.Log.i("LocationShare", "Session: permission already granted, starting sharing")
            LocationShareService.start(carContext)
            requestBackgroundIfNeeded()
            return
        }
        carContext.requestPermissions(
            listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        ) { granted, rejected ->
            android.util.Log.i("LocationShare", "Session: permission granted=$granted rejected=$rejected")
            if (Manifest.permission.ACCESS_FINE_LOCATION in granted) {
                LocationShareService.start(carContext)
                requestBackgroundIfNeeded()
            }
        }
    }

    /** "Allow all the time" lets the car report its position after boot without opening the app. */
    private fun requestBackgroundIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val perm = Manifest.permission.ACCESS_BACKGROUND_LOCATION
        if (carContext.checkSelfPermission(perm) == android.content.pm.PackageManager.PERMISSION_GRANTED) return
        carContext.requestPermissions(listOf(perm)) { _, _ -> }
    }
}

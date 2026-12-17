package com.marvelapps.convoy.car

import android.content.Intent
import android.net.Uri
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import com.marvelapps.convoy.R

object NavigationHelper {
    /**
     * Launches turn-by-turn navigation targeting the Google Built-in driving task view host.
     */
    fun navigateTo(carContext: CarContext, lat: Double, lng: Double, label: String?) {
        val encodedLabel = label?.let { Uri.encode(it) } ?: "$lat,$lng"
        val geoUri = Uri.parse("geo:$lat,$lng?q=$lat,$lng($encodedLabel)")

        val navIntent = Intent(CarContext.ACTION_NAVIGATE, geoUri)
        runCatching {
            carContext.startCarApp(navIntent)
        }.onFailure {
            val viewIntent = Intent(Intent.ACTION_VIEW, geoUri)
            runCatching {
                carContext.startCarApp(viewIntent)
            }.onFailure {
                CarToast.makeText(carContext, R.string.no_nav_app, CarToast.LENGTH_SHORT).show()
            }
        }
    }
}

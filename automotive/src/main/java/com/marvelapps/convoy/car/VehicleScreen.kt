package com.marvelapps.convoy.car

import android.content.Intent
import android.net.Uri
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.MapController
import androidx.car.app.navigation.model.MapWithContentTemplate
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import kotlinx.coroutines.launch

/**
 * Tap someone in the list: the map stays, and a card offers Directions and Message.
 */
class VehicleScreen(carContext: CarContext, private val renderer: MapRenderer, private val id: String) : Screen(carContext) {

    init {
        lifecycleScope.launch { FleetRepository.vehicles.collect { invalidate() } }
    }

    override fun onGetTemplate(): Template {
        val v = FleetRepository.vehicles.value[id]
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val pane = Pane.Builder()
        if (v == null) {
            pane.setLoading(true)
        } else {
            val tint = PinColors.of(v, DisplayPrefs.autoColors(carContext))
            pane.addRow(
                Row.Builder()
                    .setTitle(v.status(System.currentTimeMillis(), carContext.getString(R.string.waiting_gps)))
                    .setImage(icon(if (v.isPerson) R.drawable.ic_person else R.drawable.ic_car, CarColor.createCustom(tint, tint)), Row.IMAGE_TYPE_ICON)
                    .build()
            )
            if (v.hasFix && !v.isThisCar) {
                pane.addAction(
                    Action.Builder()
                        .setTitle(carContext.getString(R.string.directions))
                        .setFlags(Action.FLAG_PRIMARY)
                        .setBackgroundColor(brand)
                        .setOnClickListener { directions(v.lat!!, v.lng!!, v.label) }
                        .build()
                )
            }
            if (!v.isThisCar) {
                pane.addAction(
                    Action.Builder()
                        .setTitle(carContext.getString(R.string.message))
                        .setOnClickListener { screenManager.push(MessageScreen(carContext, id)) }
                        .build()
                )
            }
        }
        val title = v?.let { if (it.isThisCar) "${it.name} (${carContext.getString(R.string.this_car)})" else it.label } ?: ""
        val content = PaneTemplate.Builder(pane.build())
            .setTitle(title)
            .setHeaderAction(Action.BACK)
            .build()
        return MapWithContentTemplate.Builder()
            .setContentTemplate(content)
            .setMapController(
                MapController.Builder()
                    .setMapActionStrip(
                        ActionStrip.Builder()
                            .addAction(Action.PAN)
                            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_in)).setOnClickListener { renderer.zoomBy(1.0) }.build())
                            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_out)).setOnClickListener { renderer.zoomBy(-1.0) }.build())
                            .build()
                    )
                    .build()
            )
            .build()
    }

    /** Hand the spot to the car's navigation app. */
    private fun directions(lat: Double, lng: Double, label: String) {
        val intent = Intent(CarContext.ACTION_NAVIGATE).setData(Uri.parse("geo:0,0?q=$lat,$lng(${Uri.encode(label)})"))
        runCatching { carContext.startCarApp(intent) }
            .onFailure { CarToast.makeText(carContext, R.string.no_nav_app, CarToast.LENGTH_LONG).show() }
    }

    private fun icon(res: Int, tint: CarColor = CarColor.DEFAULT): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()
}

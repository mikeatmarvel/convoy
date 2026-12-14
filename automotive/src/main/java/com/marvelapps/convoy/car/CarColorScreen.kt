package com.marvelapps.convoy.car

import android.graphics.Color
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository

/** Pick this car's color. Everyone who can see the car sees it in this color. */
class CarColorScreen(carContext: CarContext) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val current = FleetRepository.vehicles.value[FleetRepository.thisCarId.value]?.color
        val list = ItemList.Builder()
        PinColors.PALETTE.forEach { (name, hex) ->
            val c = Color.parseColor(hex)
            list.addItem(
                Row.Builder()
                    .setTitle(if (hex.equals(current, ignoreCase = true)) "$name ✓" else name)
                    .setImage(CarIcon.Builder(IconCompat.createWithResource(carContext, R.drawable.ic_car)).setTint(CarColor.createCustom(c, c)).build(), Row.IMAGE_TYPE_ICON)
                    .setOnClickListener {
                        FleetRepository.setThisCarColor(hex)
                        screenManager.pop()
                    }
                    .build()
            )
        }
        list.addItem(
            Row.Builder()
                .setTitle(carContext.getString(R.string.color_default))
                .addText(carContext.getString(R.string.color_default_text))
                .setOnClickListener {
                    FleetRepository.setThisCarColor(null)
                    screenManager.pop()
                }
                .build()
        )
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.car_color))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

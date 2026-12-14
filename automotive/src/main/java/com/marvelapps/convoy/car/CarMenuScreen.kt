package com.marvelapps.convoy.car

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

/**
 * This car's settings (the gear, once the car is on an account). Who sees the car is chosen on the
 * phone; "Sold this car?" takes it off every map right away.
 */
class CarMenuScreen(carContext: CarContext) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val list = ItemList.Builder()
            .addItem(
                // Guidance only: choosing who sees the car happens on the phone, no code needed.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_share_title))
                    .addText(carContext.getString(R.string.menu_share_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_transfer_title))
                    .addText(carContext.getString(R.string.menu_transfer_text))
                    .setImage(icon(R.drawable.ic_car, CarColor.DEFAULT), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(SoldCarScreen(carContext)) }
                    .build()
            )
            .build()

        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.settings_title))
            .setHeaderAction(Action.BACK)
            .setSingleList(list)
            .build()
    }

    private fun icon(res: Int, tint: CarColor): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()
}

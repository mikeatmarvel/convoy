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
 * What + offers once this car is on an account. Three plain choices; the first and last just show a
 * QR code, and the phone that scans it does the deciding.
 */
class CarMenuScreen(carContext: CarContext) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val list = ItemList.Builder()
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_share_title))
                    .addText(carContext.getString(R.string.menu_share_text))
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(AddVehicleScreen(carContext, AddVehicleScreen.Mode.SHARE)) }
                    .build()
            )
            .addItem(
                // Information only: a car can't add a different car. That car shows its own code.
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_add_title))
                    .addText(carContext.getString(R.string.menu_add_text))
                    .setImage(icon(R.drawable.ic_add, brand), Row.IMAGE_TYPE_ICON)
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_transfer_title))
                    .addText(carContext.getString(R.string.menu_transfer_text))
                    .setImage(icon(R.drawable.ic_car, CarColor.DEFAULT), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(AddVehicleScreen(carContext, AddVehicleScreen.Mode.TRANSFER)) }
                    .build()
            )
            .build()

        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.app_name))
            .setHeaderAction(Action.BACK)
            .setSingleList(list)
            .build()
    }

    private fun icon(res: Int, tint: CarColor): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()
}

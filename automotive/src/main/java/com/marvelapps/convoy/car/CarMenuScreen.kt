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
import androidx.car.app.model.Toggle
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import kotlinx.coroutines.launch

/**
 * This car's settings (the gear, once the car is on an account): who can see it, display options, and
 * a one-time "Remove car" at the bottom.
 */
class CarMenuScreen(carContext: CarContext) : Screen(carContext) {

    init {
        lifecycleScope.launch { FleetRepository.viewers.collect { invalidate() } }
    }

    override fun onGetTemplate(): Template {
        val brand = CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)
        val list = ItemList.Builder()
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_share_title))
                    .addText(summary())
                    .setImage(icon(R.drawable.ic_person, brand), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(CarViewersScreen(carContext)) }
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.pref_status_first))
                    .addText(carContext.getString(R.string.pref_status_first_text))
                    .setToggle(
                        Toggle.Builder { on -> DisplayPrefs.setStatusFirst(carContext, on) }
                            .setChecked(DisplayPrefs.statusFirst(carContext))
                            .build()
                    )
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.pref_hide_list))
                    .addText(carContext.getString(R.string.pref_hide_list_text))
                    .setToggle(
                        Toggle.Builder { on -> DisplayPrefs.setListHidden(carContext, on) }
                            .setChecked(DisplayPrefs.listHidden(carContext))
                            .build()
                    )
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.menu_transfer_title))
                    .addText(carContext.getString(R.string.menu_transfer_text))
                    .setImage(icon(R.drawable.ic_car, CarColor.RED), Row.IMAGE_TYPE_ICON)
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

    /** "Family, Hockey carpool" or "Only you". */
    private fun summary(): String {
        val v = FleetRepository.viewers.value ?: return carContext.getString(R.string.loading)
        return if (v.isEmpty()) carContext.getString(R.string.viewers_only_you) else v.values.joinToString(", ") { it.name }
    }

    private fun icon(res: Int, tint: CarColor): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()
}

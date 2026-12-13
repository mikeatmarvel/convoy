package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository

/** "Show on this car": pick which convoy the map shows. Changes the view only, never who sees this car. */
class ConvoyPickerScreen(carContext: CarContext) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val convoys = FleetRepository.convoys.value.entries.sortedBy { it.value.lowercase() }
        val ids = listOf<String?>(null) + convoys.map { it.key }
        val list = ItemList.Builder()
            .addItem(Row.Builder().setTitle(carContext.getString(R.string.all_convoys)).build())
        convoys.forEach { list.addItem(Row.Builder().setTitle(it.value).build()) }
        list.setSelectedIndex(ids.indexOf(FleetRepository.selectedConvoy.value).coerceAtLeast(0))
        list.setOnSelectedListener { index ->
            FleetRepository.selectedConvoy.value = ids.getOrNull(index)
            screenManager.pop()
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.pick_convoy_title))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

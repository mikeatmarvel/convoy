package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.model.Toggle
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * Who can see this car, right in the car: one row per convoy of the owner's, with the people in it
 * and a switch to add or remove the car. Changes go to the server, which checks them.
 */
class CarViewersScreen(carContext: CarContext) : Screen(carContext) {

    init {
        lifecycleScope.launch {
            combine(FleetRepository.viewers, FleetRepository.convoys, FleetRepository.followers) { a, b, c -> Triple(a, b, c) }
                .collect { invalidate() }
        }
    }

    override fun onGetTemplate(): Template {
        val viewers = FleetRepository.viewers.value
        val convoys = FleetRepository.convoys.value
        val builder = ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.menu_share_title))
            .setHeaderAction(Action.BACK)
        if (viewers == null) return builder.setLoading(true).build()

        val list = ItemList.Builder()
        // People and cars that scanned or typed this car's code. Switch one off to stop sharing with them.
        for (f in FleetRepository.followers.value.orEmpty()) {
            list.addItem(
                Row.Builder()
                    .setTitle(f.name)
                    .addText(carContext.getString(if (f.isCar) R.string.follower_car else R.string.follower_person))
                    .setToggle(Toggle.Builder { on -> if (!on) FleetRepository.removeFollower(f.id) }.setChecked(true).build())
                    .build()
            )
        }
        // Convoys: only a car with an owner is shared through the owner's convoys.
        val ids = if (FleetRepository.ownerId.value == null) emptyList()
        else (convoys.keys + viewers.keys).distinct().sortedBy { (convoys[it] ?: viewers[it]?.name ?: "").lowercase() }
        if (ids.isEmpty() && FleetRepository.followers.value.isNullOrEmpty()) {
            list.setNoItemsMessage(carContext.getString(R.string.viewers_none_yet))
        }
        for (id in ids) {
            val inIt = viewers.containsKey(id)
            val people = viewers[id]?.people.orEmpty()
            list.addItem(
                Row.Builder()
                    .setTitle(convoys[id] ?: viewers[id]?.name ?: "Convoy")
                    .addText(
                        when {
                            !inIt -> carContext.getString(R.string.viewers_off)
                            people.isEmpty() -> carContext.getString(R.string.viewers_on)
                            else -> people
                        }
                    )
                    .setToggle(Toggle.Builder { on -> FleetRepository.setInConvoy(id, on) }.setChecked(inIt).build())
                    .build()
            )
        }
        return builder.setSingleList(list.build()).build()
    }
}

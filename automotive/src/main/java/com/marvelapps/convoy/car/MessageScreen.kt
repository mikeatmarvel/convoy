package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository

/**
 * One tap to send a preset message. The first row says who gets it; tap it to switch between this
 * person (or car) and each convoy you share with them.
 */
class MessageScreen(carContext: CarContext, private val id: String) : Screen(carContext) {

    private data class Target(val to: String, val kind: String, val label: String)

    private val targets: List<Target> by lazy {
        val v = FleetRepository.vehicles.value[id]
        val name = v?.label ?: "Them"
        val convoys = FleetRepository.convoys.value
        val shared = FleetRepository.membership.value[id].orEmpty().filter { it in convoys }
        listOf(Target(id, if (v?.isPerson == true) "p" else "c", name)) +
            shared.map { Target(it, "convoy", carContext.getString(R.string.to_everyone_in, convoys[it])) }
    }
    private var target = 0

    override fun onGetTemplate(): Template {
        val t = targets[target]
        val list = ItemList.Builder()
        list.addItem(
            Row.Builder()
                .setTitle(carContext.getString(R.string.to_who, t.label))
                .addText(carContext.getString(if (targets.size > 1) R.string.to_switch else R.string.to_only))
                .setOnClickListener {
                    if (targets.size > 1) { target = (target + 1) % targets.size; invalidate() }
                }
                .build()
        )
        Presets.ALL.forEachIndexed { i, res ->
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(res))
                    .setOnClickListener {
                        FleetRepository.sendPreset(t.to, t.kind, i)
                        CarToast.makeText(carContext, carContext.getString(R.string.sent_to, t.label), CarToast.LENGTH_SHORT).show()
                        screenManager.popToRoot()
                    }
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.message))
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

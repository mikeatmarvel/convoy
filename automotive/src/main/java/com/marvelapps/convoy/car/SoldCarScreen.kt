package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Template
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository

/**
 * "Sold this car?": one confirmation, then the car leaves its owner's account and disappears from
 * every phone and car it was shared with. No code needed. Parked only.
 */
class SoldCarScreen(carContext: CarContext) : Screen(carContext) {

    override fun onGetTemplate(): Template {
        val remove = Action.Builder()
            .setTitle(carContext.getString(R.string.sold_remove))
            .setFlags(Action.FLAG_PRIMARY)
            .setBackgroundColor(CarColor.RED)
            .setOnClickListener(ParkedOnlyOnClickListener.create {
                FleetRepository.releaseThisCar()
                CarToast.makeText(carContext, R.string.sold_done, CarToast.LENGTH_LONG).show()
                screenManager.popToRoot()
            })
            .build()
        val cancel = Action.Builder()
            .setTitle(carContext.getString(R.string.sold_cancel))
            .setOnClickListener { screenManager.pop() }
            .build()

        return MessageTemplate.Builder(carContext.getString(R.string.sold_message))
            .setTitle(carContext.getString(R.string.sold_title))
            .setHeaderAction(Action.BACK)
            .addAction(remove)
            .addAction(cancel)
            .build()
    }
}

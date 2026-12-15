package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.Row
import androidx.car.app.model.SearchTemplate
import androidx.car.app.model.Template
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository

/**
 * Add another car from this one. Cars can't scan, so: open Convoy in the other car, tap +, and type
 * the code shown under its QR here. That car joins this account and this car's convoys, so the two
 * cars see each other. Typing works only while parked (the car's keyboard rule).
 */
class AddByCodeScreen(carContext: CarContext) : Screen(carContext) {

    private var typed = ""
    private var sending = false
    private var stopWatching: () -> Unit = {}

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onCreate(owner: LifecycleOwner) {
                stopWatching = FleetRepository.watchAddResult { r ->
                    sending = false
                    val message = when (r.result) {
                        "added" -> carContext.getString(R.string.addcode_added, r.name ?: "Car")
                        "already" -> carContext.getString(R.string.addcode_already, r.name ?: "That car")
                        "expired" -> carContext.getString(R.string.addcode_expired)
                        "self" -> carContext.getString(R.string.addcode_self)
                        "other_account" -> carContext.getString(R.string.addcode_other)
                        else -> carContext.getString(R.string.addcode_not_found)
                    }
                    CarToast.makeText(carContext, message, CarToast.LENGTH_LONG).show()
                    if (r.result == "added" || r.result == "already") screenManager.pop() else invalidate()
                }
            }
            override fun onDestroy(owner: LifecycleOwner) = stopWatching()
        })
    }

    private fun clean(s: String) = s.uppercase().filter { it.isLetterOrDigit() }

    override fun onGetTemplate(): Template {
        val code = clean(typed)
        val list = ItemList.Builder()
        list.addItem(
            Row.Builder()
                .setTitle(carContext.getString(R.string.addcode_how_title))
                .addText(carContext.getString(R.string.addcode_how_text))
                .build()
        )
        if (code.length == 8) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(if (sending) R.string.addcode_adding else R.string.addcode_add, "${code.take(4)}-${code.drop(4)}"))
                    .setOnClickListener { submit(code) }
                    .build()
            )
        }
        return SearchTemplate.Builder(object : SearchTemplate.SearchCallback {
            override fun onSearchTextChanged(searchText: String) {
                typed = searchText
                invalidate()
            }
            override fun onSearchSubmitted(searchText: String) {
                typed = searchText
                submit(clean(searchText))
            }
        })
            .setHeaderAction(Action.BACK)
            .setSearchHint(carContext.getString(R.string.addcode_hint))
            .setInitialSearchText(typed)
            .setShowKeyboardByDefault(true)
            .setItemList(list.build())
            .build()
    }

    private fun submit(code: String) {
        if (code.length != 8) {
            CarToast.makeText(carContext, R.string.addcode_not_found, CarToast.LENGTH_SHORT).show()
            return
        }
        if (sending) return
        sending = true
        FleetRepository.addCarByCode(code)
        invalidate()
    }
}

package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.data.ConvoyBackend.Account
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch

/**
 * "Get your @name back": a QR code for a car with no @name. The phone scans it, enters the number
 * the name is kept with, picks the name, and it moves to this car. Closes by itself when that happens.
 * Codes last 10 minutes; a new one is made when this screen opens again.
 */
class CarSignInScreen(carContext: CarContext) : Screen(carContext) {
    private var code: ConvoyBackend.SecureCode? = null
    private var qr: CarIcon? = null
    private var failed = false

    init {
        lifecycleScope.launch { load() }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.account, ConvoyBackend.profile).collect {
                    val handle = ConvoyBackend.profile.value?.at
                    if (ConvoyBackend.account.value is Account.Ready && handle != null) {
                        CarToast.makeText(carContext, carContext.getString(R.string.signin_done, handle), CarToast.LENGTH_LONG).show()
                        screenManager.popToRoot()
                    }
                }
            }
        }
    }

    private suspend fun load() {
        failed = false
        val c = runCatching { ConvoyBackend.startCarSignIn() }.getOrElse {
            // "has-account": this car has its @name already (another screen finished it). Nothing to show.
            if ((it as? ConvoyBackend.CallFailed)?.reason == "has-account") { screenManager.popToRoot(); return }
            failed = true; invalidate(); return
        }
        code = c
        qr = qrIcon(c.url)
        invalidate()
    }

    override fun onGetTemplate(): Template {
        val title = carContext.getString(R.string.signin_title)
        val c = code
        val icon = qr
        if (c == null || icon == null) {
            if (failed) {
                return PaneTemplate.Builder(
                    Pane.Builder()
                        .addRow(Row.Builder().setTitle(carContext.getString(R.string.try_again)).build())
                        .addAction(Action.Builder().setTitle(carContext.getString(R.string.retry))
                            .setOnClickListener { lifecycleScope.launch { load() } }.build())
                        .build()
                ).setTitle(title).setHeaderAction(Action.BACK).build()
            }
            return PaneTemplate.Builder(Pane.Builder().setLoading(true).build()).setTitle(title).setHeaderAction(Action.BACK).build()
        }
        val pane = Pane.Builder()
            .setImage(icon)
            .addRow(Row.Builder().setTitle(carContext.getString(R.string.signin_scan)).build())
            .addRow(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.secure_or_visit, c.url.substringAfter("://").substringBeforeLast('/')))
                    .addText(carContext.getString(R.string.secure_code, c.code.chunked(4).joinToString(" ")))
                    .build()
            )
        return PaneTemplate.Builder(pane.build()).setTitle(title).setHeaderAction(Action.BACK).build()
    }
}

/**
 * Settings › @name, in the iPhone's order and words: Your name, then "Kept with your number" or
 * "Keep @name yours", then "Take @name off this car" (the car's counterpart to "it leaves that one").
 */
class NameScreen(carContext: CarContext) : Screen(carContext) {
    init {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                merge(ConvoyBackend.account, ConvoyBackend.profile, ConvoyBackend.myName, ConvoyBackend.security).collect {
                    if (ConvoyBackend.account.value is Account.None) { screenManager.popToRoot(); return@collect }
                    invalidate()
                }
            }
        }
    }

    override fun onGetTemplate(): Template {
        val handle = ConvoyBackend.profile.value?.at ?: "@name"
        val name = ConvoyBackend.myName.value
        val secured = ConvoyBackend.security.value?.secured == true
        val list = ItemList.Builder()
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.your_name))
                    .addText(listOfNotNull(name.first, name.last).joinToString(" ").ifBlank { carContext.getString(R.string.name_not_added) })
                    .setBrowsable(true)
                    .setOnClickListener(ParkedOnlyOnClickListener.create { Onboarding.editName(carContext) })
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(if (secured) R.string.phone_kept else R.string.phone_not_added, handle))
                    .addText(carContext.getString(if (secured) R.string.phone_kept_text else R.string.phone_not_added_text, handle))
                    .apply {
                        if (!secured) setBrowsable(true).setOnClickListener { screenManager.push(SecureScreen(carContext)) }
                    }
                    .build()
            )
            .addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.sign_out, handle))
                    .addText(carContext.getString(if (secured) R.string.sign_out_text else R.string.sign_out_needs_number, handle))
                    .setBrowsable(true)
                    .setOnClickListener(ParkedOnlyOnClickListener.create {
                        screenManager.push(if (secured) SignOutScreen(carContext) else SecureScreen(carContext))
                    })
                    .build()
            )
        return ListTemplate.Builder()
            .setTitle(handle)
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

/** "Take @name off this car?": says what happens, then the car lets go of the name. */
class SignOutScreen(carContext: CarContext) : Screen(carContext) {
    private var busy = false

    override fun onGetTemplate(): Template {
        val handle = ConvoyBackend.profile.value?.at ?: "@name"
        val builder = MessageTemplate.Builder(carContext.getString(R.string.sign_out_body, handle))
            .setTitle(carContext.getString(R.string.sign_out_title, handle))
            .setHeaderAction(Action.BACK)
        if (busy) return builder.setLoading(true).build()
        return builder
            .addAction(
                Action.Builder().setTitle(carContext.getString(R.string.sign_out_confirm))
                    .setFlags(Action.FLAG_PRIMARY)
                    .setBackgroundColor(CarColor.RED)
                    .setOnClickListener(ParkedOnlyOnClickListener.create { signOut(handle) })
                    .build()
            )
            .build()
    }

    private fun signOut(handle: String) {
        if (busy) return
        busy = true
        invalidate()
        lifecycleScope.launch {
            runCatching { ConvoyBackend.signOut() }
                .onSuccess {
                    CarToast.makeText(carContext, carContext.getString(R.string.signed_out, handle), CarToast.LENGTH_LONG).show()
                    screenManager.popToRoot()
                }
                .onFailure { e ->
                    busy = false
                    if ((e as? ConvoyBackend.CallFailed)?.reason == "not-secured") {
                        screenManager.pop(); screenManager.push(SecureScreen(carContext))
                    } else {
                        CarToast.makeText(carContext, R.string.try_again, CarToast.LENGTH_LONG).show()
                        invalidate()
                    }
                }
        }
    }
}

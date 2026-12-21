package com.marvelapps.convoy.car

import androidx.activity.OnBackPressedCallback
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.ScreenManager
import androidx.car.app.model.Action
import androidx.car.app.model.CarColor
import androidx.car.app.model.InputCallback
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.ParkedOnlyOnClickListener
import androidx.car.app.model.Row
import androidx.car.app.model.ItemList
import androidx.car.app.model.SearchTemplate
import androidx.car.app.model.Template
import androidx.car.app.model.signin.InputSignInMethod
import androidx.car.app.model.signin.SignInTemplate
import androidx.lifecycle.lifecycleScope
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.ConvoyBackend
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Calendar

/**
 * First-run setup, all typed while parked (the car's keyboard only works then):
 * welcome → name this car → first name → last name → the car → "Keep @name yours".
 *
 * Each step replaces the one before it instead of stacking, so the flow stays inside the car's
 * limit on how many screens deep an app may go. Back goes to the previous step.
 */
object Onboarding {
    private data class Draft(
        var handle: String = "", var first: String = "", var last: String = "",
        var reported: CarModelInfo? = null, var carChecked: Boolean = false,
    )

    private var draft = Draft()

    enum class Step { WELCOME, HANDLE, FIRST, LAST, CAR }

    fun start(carContext: CarContext) {
        draft = Draft()
        carContext.getCarService(ScreenManager::class.java).push(screenFor(carContext, Step.WELCOME))
    }

    fun go(carContext: CarContext, step: Step) {
        val sm = carContext.getCarService(ScreenManager::class.java)
        sm.pop()
        sm.push(screenFor(carContext, step))
    }

    private fun screenFor(c: CarContext, step: Step): Screen = when (step) {
        Step.WELCOME -> WelcomeScreen(c)
        Step.HANDLE -> TextStepScreen(
            c, R.string.handle_title, R.string.handle_hint, R.string.handle_rules, draft.handle,
            back = Step.WELCOME,
            live = { text -> handleStatus(c, text) },
            submit = { text ->
                val check = runCatching { ConvoyBackend.checkHandle(text) }.getOrNull()
                    ?: return@TextStepScreen c.getString(R.string.cant_check)
                if (!check.available) return@TextStepScreen reasonText(c, check.reason, check.handle ?: text)
                draft.handle = check.handle ?: text
                go(c, Step.FIRST); null
            },
        )
        Step.FIRST -> TextStepScreen(
            c, R.string.first_title, R.string.first_hint, R.string.first_note, draft.first,
            back = Step.HANDLE, skip = true,
            submit = { text -> draft.first = text.trim(); go(c, Step.LAST); null },
        )
        Step.LAST -> TextStepScreen(
            c, R.string.last_title, R.string.last_hint, R.string.last_note, draft.last,
            back = Step.FIRST, skip = true,
            submit = { text -> draft.last = text.trim(); go(c, Step.CAR); null },
        )
        Step.CAR -> CarConfirmScreen(c)
    }

    /** Add or change the name later, from Settings: first name, then last name. Either can be blank. */
    fun editName(c: CarContext) {
        val sm = c.getCarService(ScreenManager::class.java)
        val current = ConvoyBackend.myName.value
        sm.push(TextStepScreen(
            c, R.string.first_title, R.string.first_hint, R.string.first_note, current.first ?: "",
            back = null, skip = true,
            submit = { first ->
                sm.pop()
                sm.push(TextStepScreen(
                    c, R.string.last_title, R.string.last_hint, R.string.last_note, current.last ?: "",
                    back = null, skip = true,
                    submit = { last ->
                        runCatching { ConvoyBackend.setName(first.trim(), last.trim()) }
                            .onSuccess { CarToast.makeText(c, R.string.name_saved, CarToast.LENGTH_SHORT).show(); sm.pop() }
                            .onFailure { CarToast.makeText(c, R.string.try_again, CarToast.LENGTH_LONG).show() }
                        null
                    },
                ))
                null
            },
        ))
    }

    /** "@x is free", or why it can't be used. */
    private suspend fun handleStatus(c: CarContext, text: String): String? {
        if (text.trim().removePrefix("@").length < 3) return null
        val check = runCatching { ConvoyBackend.checkHandle(text) }.getOrNull() ?: return null
        return if (check.available) c.getString(R.string.handle_available, check.handle)
        else reasonText(c, check.reason, check.handle ?: text)
    }

    private fun reasonText(c: CarContext, reason: String?, handle: String) = c.getString(
        when (reason) {
            "taken" -> R.string.handle_taken
            "too-short", "empty" -> R.string.handle_too_short
            "too-long" -> R.string.handle_too_long
            "characters" -> R.string.handle_characters
            "dots" -> R.string.handle_dots
            "reserved" -> R.string.handle_reserved
            else -> R.string.cant_check
        },
        handle.trim().removePrefix("@").lowercase(),
    )

    /** The car exactly as it reported itself. Not editable: it comes from the car, not the driver. */
    private fun car(): ConvoyBackend.CarDetails? =
        draft.reported?.let { ConvoyBackend.CarDetails(it.make ?: "", it.model ?: "", it.year, fromCar = true) }

    /** Confirm the car, then create the account. */
    class CarConfirmScreen(carContext: CarContext) : Screen(carContext) {
        private var loadingCar = !draft.carChecked
        private var creating = false

        init {
            backTo(this, Step.LAST)
            if (loadingCar) lifecycleScope.launch {
                draft.reported = CarModel.fetch(carContext)
                draft.carChecked = true
                loadingCar = false
                invalidate()
            }
        }

        override fun onGetTemplate(): Template {
            if (loadingCar || creating) {
                val text = if (creating) carContext.getString(R.string.creating, draft.handle) else carContext.getString(R.string.car_title)
                return MessageTemplate.Builder(text).setLoading(true).setTitle(carContext.getString(R.string.car_title))
                    .setHeaderAction(Action.BACK).build()
            }
            val details = car()
            val described = details?.let { listOfNotNull(it.year?.toString(), it.make.ifBlank { null }, it.model.ifBlank { null }).joinToString(" ") }
            val pane = Pane.Builder()
                .addRow(
                    Row.Builder()
                        .setTitle(described?.ifBlank { null } ?: carContext.getString(R.string.car_none))
                        .addText(carContext.getString(R.string.car_private))
                        .build()
                )
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.car_right))
                        .setFlags(Action.FLAG_PRIMARY)
                        .setBackgroundColor(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
                        .setOnClickListener(ParkedOnlyOnClickListener.create { create() })
                        .build()
                )
                .build()
            return PaneTemplate.Builder(pane)
                .setTitle(carContext.getString(R.string.car_title))
                .setHeaderAction(Action.BACK)
                .build()
        }

        private fun create() {
            if (creating) return
            creating = true
            invalidate()
            lifecycleScope.launch {
                val result = runCatching { ConvoyBackend.createAccount(draft.handle, draft.first, draft.last, car()) }
                val sm = screenManager
                result.onSuccess {
                    sm.popToRoot()
                    // The @name is held for 10 minutes without a phone number: straight to the QR code.
                    sm.push(SecureScreen(carContext))
                }.onFailure { e ->
                    creating = false
                    val reason = (e as? ConvoyBackend.CallFailed)?.reason
                    if (reason == "taken") {
                        // Someone took the @name in the meantime: choose another.
                        CarToast.makeText(carContext, reasonText(carContext, reason, draft.handle), CarToast.LENGTH_LONG).show()
                        go(carContext, Step.HANDLE)
                    } else {
                        CarToast.makeText(carContext, R.string.create_failed, CarToast.LENGTH_LONG).show()
                        invalidate()
                    }
                }
            }
        }
    }

    /** What Convoy is, in one line, before the first question. */
    class WelcomeScreen(carContext: CarContext) : Screen(carContext) {
        override fun onGetTemplate(): Template =
            MessageTemplate.Builder(carContext.getString(R.string.tagline))
                .setTitle(carContext.getString(R.string.app_name))
                .setHeaderAction(Action.BACK)
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.get_started))
                        .setFlags(Action.FLAG_PRIMARY)
                        .setBackgroundColor(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
                        .setOnClickListener(ParkedOnlyOnClickListener.create { go(carContext, Step.HANDLE) })
                        .build()
                )
                .addAction(
                    // An @name kept with a phone number (signed out here, or from another car).
                    Action.Builder().setTitle(carContext.getString(R.string.signin_have_name))
                        .setOnClickListener {
                            screenManager.pop()
                            screenManager.push(CarSignInScreen(carContext))
                        }
                        .build()
                )
                .build()
    }

    /** Back goes to [step] instead of leaving setup. Null: back leaves setup. */
    private fun backTo(screen: Screen, step: Step?) {
        if (step == null) return
        screen.carContext.onBackPressedDispatcher.addCallback(screen, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = go(screen.carContext, step)
        })
    }

    /**
     * One line of typing. [submit] returns an error to show, or null when it moved on.
     * [live] (optional) gives feedback while typing, such as "@x is free".
     *
     * Built on the search box rather than the sign-in template: the search keyboard is the one every
     * car host supports (some head units don't deliver typing to sign-in fields), and moving on is a
     * tap on a "Use …" row, so no Enter key is needed.
     */
    class TextStepScreen(
        carContext: CarContext,
        private val title: Int,
        private val hint: Int,
        private val note: Int,
        initial: String,
        back: Step?,
        private val skip: Boolean = false,
        @Suppress("unused") private val numeric: Boolean = false,
        private val live: (suspend (String) -> String?)? = null,
        private val submit: suspend (String) -> String?,
    ) : Screen(carContext) {
        private var text = initial
        private var error: String? = null
        private var status: String? = null
        private var liveJob: Job? = null
        private var busy = false

        init { backTo(this, back) }

        private fun send(value: String) {
            if (busy) return
            busy = true
            invalidate()
            lifecycleScope.launch {
                val e = submit(value)
                busy = false
                if (e != null) { error = e; invalidate() }
            }
        }

        override fun onGetTemplate(): Template {
            val callback = object : SearchTemplate.SearchCallback {
                override fun onSearchTextChanged(value: String) {
                    text = value
                    error = null
                    invalidate()
                    val check = live ?: return
                    liveJob?.cancel()
                    liveJob = lifecycleScope.launch {
                        delay(450)
                        val s = check(value)
                        if (s != status) { status = s; invalidate() }
                    }
                }

                override fun onSearchSubmitted(value: String) { text = value; send(value) }
            }
            val builder = SearchTemplate.Builder(callback)
                .setHeaderAction(Action.BACK)
                .setSearchHint(carContext.getString(title))
                .setInitialSearchText(text)
                // Not by default: on some head units (and the AAOS emulator) the host asks for the keyboard before
                // its surface has input focus, the request is dropped ("view is not served") and it never retries.
                // Tapping the search bar asks again once the surface is focused, which works everywhere.
                .setShowKeyboardByDefault(false)
            if (busy) return builder.setLoading(true).build()

            val list = ItemList.Builder()
            val typed = text.trim()
            // What happens next, always as a row to tap.
            if (typed.isNotEmpty()) {
                list.addItem(
                    Row.Builder()
                        .setTitle(carContext.getString(R.string.use_value, typed))
                        .addText(error ?: (if (live != null) status else null) ?: carContext.getString(note))
                        .setBrowsable(true)
                        .setOnClickListener { send(typed) }
                        .build()
                )
            } else {
                list.addItem(Row.Builder().setTitle(carContext.getString(hint)).addText(carContext.getString(note)).build())
            }
            if (skip) list.addItem(
                Row.Builder().setTitle(carContext.getString(R.string.car_skip)).setOnClickListener { send("") }.build()
            )
            return builder.setItemList(list.build()).build()
        }
    }
}

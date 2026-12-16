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
 * @name → first name → last name → the car → "Protect your @name".
 *
 * Each step replaces the one before it instead of stacking, so the flow stays inside the car's
 * limit on how many screens deep an app may go. Back goes to the previous step.
 */
object Onboarding {
    private data class Draft(
        var handle: String = "", var first: String = "", var last: String = "",
        var make: String = "", var model: String = "", var year: String = "",
        var reported: CarModelInfo? = null, var askedCar: Boolean = false,
    )

    private var draft = Draft()

    enum class Step { HANDLE, FIRST, LAST, CAR, MAKE, MODEL, YEAR }

    fun start(carContext: CarContext) {
        draft = Draft()
        carContext.getCarService(ScreenManager::class.java).push(screenFor(carContext, Step.HANDLE))
    }

    fun go(carContext: CarContext, step: Step) {
        val sm = carContext.getCarService(ScreenManager::class.java)
        sm.pop()
        sm.push(screenFor(carContext, step))
    }

    private fun screenFor(c: CarContext, step: Step): Screen = when (step) {
        Step.HANDLE -> TextStepScreen(
            c, R.string.handle_title, R.string.handle_hint, R.string.handle_rules, draft.handle,
            back = null,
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
            back = Step.HANDLE,
            submit = { text ->
                if (text.isBlank()) return@TextStepScreen c.getString(R.string.first_needed)
                draft.first = text.trim(); go(c, Step.LAST); null
            },
        )
        Step.LAST -> TextStepScreen(
            c, R.string.last_title, R.string.last_hint, R.string.last_note, draft.last,
            back = Step.FIRST,
            submit = { text -> draft.last = text.trim(); go(c, Step.CAR); null },
        )
        Step.CAR -> CarConfirmScreen(c)
        Step.MAKE -> TextStepScreen(
            c, R.string.make_title, R.string.make_hint, R.string.car_private, draft.make,
            back = Step.CAR, skip = true,
            submit = { text -> draft.make = text.trim(); go(c, Step.MODEL); null },
        )
        Step.MODEL -> TextStepScreen(
            c, R.string.model_title, R.string.model_hint, R.string.car_private, draft.model,
            back = Step.MAKE, skip = true,
            submit = { text -> draft.model = text.trim(); go(c, Step.YEAR); null },
        )
        Step.YEAR -> TextStepScreen(
            c, R.string.year_title, R.string.year_hint, R.string.car_private, draft.year,
            back = Step.MODEL, skip = true, numeric = true,
            submit = { text ->
                val y = text.trim()
                val max = Calendar.getInstance().get(Calendar.YEAR) + 2
                if (y.isNotEmpty() && (y.toIntOrNull() == null || y.toInt() !in 1950..max)) {
                    return@TextStepScreen c.getString(R.string.year_invalid)
                }
                draft.year = y; draft.reported = null; draft.askedCar = true
                go(c, Step.CAR); null
            },
        )
    }

    /** "@x is available", or why it can't be used. */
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

    /** The car as it will be saved: typed values, else what the car reported. */
    private fun car(): ConvoyBackend.CarDetails? {
        val r = draft.reported
        if (r != null && !draft.askedCar) {
            return ConvoyBackend.CarDetails(r.make ?: "", r.model ?: "", r.year, fromCar = true)
        }
        if (draft.make.isBlank() && draft.model.isBlank() && draft.year.isBlank()) return null
        return ConvoyBackend.CarDetails(draft.make, draft.model, draft.year.toIntOrNull(), fromCar = false)
    }

    /** Confirm the car, then create the account. */
    class CarConfirmScreen(carContext: CarContext) : Screen(carContext) {
        private var loadingCar = draft.reported == null && !draft.askedCar
        private var creating = false

        init {
            backTo(this, Step.LAST)
            if (loadingCar) lifecycleScope.launch {
                draft.reported = CarModel.fetch(carContext)
                loadingCar = false
                // The car didn't say: go straight to typing it.
                if (draft.reported == null) { draft.askedCar = true; go(carContext, Step.MAKE) } else invalidate()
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
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.car_change))
                        .setOnClickListener(ParkedOnlyOnClickListener.create {
                            draft.reported?.let { r ->
                                if (!draft.askedCar) {
                                    draft.make = r.make ?: ""; draft.model = r.model ?: ""; draft.year = r.year?.toString() ?: ""
                                }
                            }
                            draft.askedCar = true
                            go(carContext, Step.MAKE)
                        })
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
                    sm.push(ProtectScreen(carContext))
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

    /** Optional phone number, explained once. "Later" is always fine. */
    class ProtectScreen(carContext: CarContext) : Screen(carContext) {
        override fun onGetTemplate(): Template =
            MessageTemplate.Builder(carContext.getString(R.string.protect_text))
                .setTitle(carContext.getString(R.string.protect_title))
                .setHeaderAction(Action.BACK)
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.protect_add))
                        .setOnClickListener {
                            // Phone sign-in comes with the iPhone app (stage 5); nothing is pretended here.
                            CarToast.makeText(carContext, R.string.protect_add_iphone, CarToast.LENGTH_LONG).show()
                        }
                        .build()
                )
                .addAction(
                    Action.Builder().setTitle(carContext.getString(R.string.protect_later))
                        .setFlags(Action.FLAG_PRIMARY)
                        .setBackgroundColor(CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK))
                        .setOnClickListener { screenManager.pop() }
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
     * [live] (optional) gives feedback while typing, such as "@x is available".
     */
    class TextStepScreen(
        carContext: CarContext,
        private val title: Int,
        private val hint: Int,
        private val note: Int,
        initial: String,
        back: Step?,
        private val skip: Boolean = false,
        private val numeric: Boolean = false,
        private val live: (suspend (String) -> String?)? = null,
        private val submit: suspend (String) -> String?,
    ) : Screen(carContext) {
        private var text = initial
        private var error: String? = null
        private var status: String? = null
        private var liveJob: Job? = null
        private var busy = false

        init { backTo(this, back) }

        override fun onGetTemplate(): Template {
            val callback = object : InputCallback {
                override fun onInputTextChanged(value: String) {
                    text = value
                    val check = live ?: return
                    liveJob?.cancel()
                    liveJob = lifecycleScope.launch {
                        delay(450)
                        val s = check(value)
                        if (s != status || error != null) { status = s; error = null; invalidate() }
                    }
                }

                override fun onInputSubmitted(value: String) {
                    text = value
                    if (busy) return
                    busy = true
                    lifecycleScope.launch {
                        val e = submit(value)
                        busy = false
                        if (e != null) { error = e; invalidate() }
                    }
                }
            }
            val method = InputSignInMethod.Builder(callback)
                .setHint(carContext.getString(hint))
                .setInputType(InputSignInMethod.INPUT_TYPE_DEFAULT)
                .setKeyboardType(if (numeric) InputSignInMethod.KEYBOARD_NUMBER else InputSignInMethod.KEYBOARD_DEFAULT)
                .setDefaultValue(text)
                .setShowKeyboardByDefault(true)
                .apply { error?.let { setErrorMessage(it) } }
                .build()
            val builder = SignInTemplate.Builder(method)
                .setTitle(carContext.getString(title))
                .setHeaderAction(Action.BACK)
                .setInstructions(status ?: carContext.getString(note))
            if (skip) builder.addAction(
                Action.Builder().setTitle(carContext.getString(R.string.car_skip))
                    .setOnClickListener {
                        lifecycleScope.launch { submit("") }
                    }
                    .build()
            )
            return builder.build()
        }
    }
}

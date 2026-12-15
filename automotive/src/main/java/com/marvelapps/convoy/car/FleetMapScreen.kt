package com.marvelapps.convoy.car

import android.os.SystemClock
import androidx.car.app.AppManager
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarIcon
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.MapController
import androidx.car.app.navigation.model.MapWithContentTemplate
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.FleetRepository
import com.marvelapps.convoy.data.Vehicle
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The whole app: a MapLibre map with everyone in the owner's convoys as live pins, a compact list
 * headed by "Showing: <convoy>", and a + button. The car never decides who sees what; + only shows
 * QR codes, and the phone that scans one makes the choice.
 */
class FleetMapScreen(carContext: CarContext) : Screen(carContext) {

    private val renderer = MapRenderer(carContext)
    private var allVehicles: List<Vehicle> = emptyList()
    private var vehicles: List<Vehicle> = emptyList()

    // Pins move every fix on the surface; the template (list text) refreshes sparingly.
    private var lastSignature = ""
    private var lastInvalidateAt = 0L
    private var pendingInvalidate: Job? = null

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onCreate(owner: LifecycleOwner) {
                carContext.getCarService(AppManager::class.java).setSurfaceCallback(renderer)
            }

            override fun onDestroy(owner: LifecycleOwner) {
                carContext.getCarService(AppManager::class.java).setSurfaceCallback(null)
                renderer.release()
            }
        })

        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    combine(
                        FleetRepository.vehicles,
                        FleetRepository.membership,
                        FleetRepository.selectedConvoy,
                    ) { map, membership, selected -> Triple(map, membership, selected) }
                        .collect { (map, membership, selected) ->
                            allVehicles = map.values.sortedWith(
                                compareByDescending<Vehicle> { it.isThisCar }.thenBy { it.isPerson }.thenBy { it.name.lowercase() }
                            )
                            // "Showing: Family" narrows the view. This car and the owner's phone always show;
                            // so do the owner's own cars that aren't in any convoy.
                            vehicles = if (selected == null) allVehicles else allVehicles.filter { v ->
                                v.isThisCar || v.isOwnerPhone || membership[v.id]?.contains(selected) ?: true
                            }
                            renderer.setVehicles(vehicles)
                            maybeInvalidate()
                        }
                }
                launch {
                    FleetRepository.convoys.collect { maybeInvalidate() }
                }
                launch {
                    FleetRepository.ownerId.collect { maybeInvalidate() }
                }
                launch {
                    FleetRepository.followers.collect { maybeInvalidate() }
                }
                launch {
                    // Keep "Parked · 5 min ago" honest.
                    while (isActive) {
                        delay(30_000)
                        maybeInvalidate()
                    }
                }
            }
        }
    }

    fun onDayNightChanged() = renderer.onDayNightChanged()

    init {
        // Messages to this car show as an alert over whatever screen is open.
        lifecycleScope.launch {
            FleetRepository.incoming.collect { m ->
                runCatching {
                    carContext.getCarService(AppManager::class.java).showAlert(
                        androidx.car.app.model.Alert.Builder(m.hashCode(), androidx.car.app.model.CarText.create(m.from), 10_000)
                            .setSubtitle(androidx.car.app.model.CarText.create(m.text))
                            .setIcon(icon(R.drawable.ic_car, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)))
                            .build()
                    )
                }.onFailure { androidx.car.app.CarToast.makeText(carContext, "${m.from}: ${m.text}", androidx.car.app.CarToast.LENGTH_LONG).show() }
            }
        }
        lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
            override fun onResume(owner: androidx.lifecycle.LifecycleOwner) = invalidate() // settings may have changed
        })
    }

    private fun signature(): String {
        val now = System.currentTimeMillis()
        return "${FleetRepository.isSetUp()}:${LocationConsent.nextStep(carContext)}:" +
            "${FleetRepository.selectedConvoy.value}:${FleetRepository.convoys.value}|" +
            vehicles.joinToString("|") { "${it.id}:${it.name}:${it.color}:${it.status(now, "")}" }
    }

    private fun maybeInvalidate() {
        val sig = signature()
        if (sig == lastSignature) return
        val wait = MIN_REFRESH_MS - (SystemClock.elapsedRealtime() - lastInvalidateAt)
        if (wait <= 0) {
            doInvalidate(sig)
        } else if (pendingInvalidate?.isActive != true) {
            pendingInvalidate = lifecycleScope.launch {
                delay(wait)
                doInvalidate(signature())
            }
        }
    }

    private fun doInvalidate(sig: String) {
        lastSignature = sig
        lastInvalidateAt = SystemClock.elapsedRealtime()
        invalidate()
    }

    override fun onGetTemplate(): Template {
        val now = System.currentTimeMillis()
        val waiting = carContext.getString(R.string.waiting_gps)
        val hidden = DisplayPrefs.listHidden(carContext)
        val statusFirst = DisplayPrefs.statusFirst(carContext)

        val list = ItemList.Builder().setNoItemsMessage(carContext.getString(R.string.empty_fleet))

        // List hidden: one row to bring it back, so the map gets the screen.
        if (hidden) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.list_show))
                    .addText(carContext.getString(R.string.showing_counts,
                        vehicles.count { it.isPerson && !it.isOwnerPhone }, vehicles.count { !it.isPerson }))
                    .setImage(icon(R.drawable.ic_list, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)), Row.IMAGE_TYPE_ICON)
                    .setOnClickListener { DisplayPrefs.setListHidden(carContext, false); invalidate() }
                    .build()
            )
        }

        // Not on an account yet: the one thing to do is add the car.
        val onAccount = FleetRepository.isSetUp()
        if (!hidden && !onAccount) {
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.onboard_row_title))
                    .addText(carContext.getString(R.string.onboard_row_text))
                    .setImage(icon(R.drawable.ic_add, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(AddVehicleScreen(carContext)) }
                    .build()
            )
        }

        // Location off, or only while the app is open: a quiet row, shown once the car is on an account.
        val consent = LocationConsent.nextStep(carContext)
        if (!hidden && onAccount && consent != LocationConsent.Step.DONE) {
            val off = consent == LocationConsent.Step.FOREGROUND
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(if (off) R.string.perm_row_off else R.string.perm_row_partial))
                    .addText(carContext.getString(if (off) R.string.perm_row_off_text else R.string.perm_row_partial_text))
                    .setImage(icon(R.drawable.ic_car, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(LocationPermissionScreen(carContext)) }
                    .build()
            )
        }

        // Which convoy the map is showing. Tapping it switches the view, never who can see this car.
        val convoys = FleetRepository.convoys.value
        if (!hidden && convoys.isNotEmpty()) {
            val selected = FleetRepository.selectedConvoy.value
            val label = selected?.let { convoys[it] } ?: carContext.getString(R.string.all_convoys)
            val people = vehicles.count { it.isPerson && !it.isOwnerPhone }
            val cars = vehicles.count { !it.isPerson }
            list.addItem(
                Row.Builder()
                    .setTitle(carContext.getString(R.string.showing, label))
                    .addText(carContext.getString(R.string.showing_counts, people, cars))
                    .setImage(icon(R.drawable.ic_person, CarColor.createCustom(ConvoyTokens.BRAND, ConvoyTokens.BRAND_DARK)), Row.IMAGE_TYPE_ICON)
                    .setBrowsable(true)
                    .setOnClickListener { screenManager.push(ConvoyPickerScreen(carContext)) }
                    .build()
            )
        }
        if (!hidden) vehicles.forEach { v ->
            val title = when {
                v.isThisCar -> "${v.name} (${carContext.getString(R.string.this_car)})"
                v.isOwnerPhone -> "${v.name} (you)"
                else -> v.label
            }
            // Same color as the pin: chosen car color, auto colors, or the design-system defaults.
            val pin = PinColors.of(v, DisplayPrefs.autoColors(carContext), now)

            list.addItem(
                Row.Builder()
                    // Either "Family SUV / Parked · 5 min ago" or, with "Status first" on, the reverse.
                    .setTitle(if (statusFirst) v.status(now, waiting) else title)
                    .addText(if (statusFirst) title else v.status(now, waiting))
                    .setImage(PinColors.icon(carContext, if (v.isPerson) R.drawable.ic_person else R.drawable.ic_car, pin), Row.IMAGE_TYPE_SMALL)
                    .setOnClickListener {
                        renderer.focus(v.id)
                        screenManager.push(VehicleScreen(carContext, renderer, v.id))
                    }
                    .build()
            )
        }

        val content = ListTemplate.Builder()
            .setTitle(carContext.getString(R.string.app_name))
            .setHeaderAction(Action.APP_ICON)
            .setSingleList(list.build())
            .build()

        // The one primary action: + (add this car) or ⚙ (this car's settings)
        val actionStrip = ActionStrip.Builder()
            .addAction(
                // Fold the list away for the whole map, or bring it back.
                Action.Builder()
                    .setIcon(icon(if (hidden) R.drawable.ic_list else R.drawable.ic_map_full))
                    .setOnClickListener { DisplayPrefs.setListHidden(carContext, !hidden); invalidate() }
                    .build()
            )
            .addAction(
                Action.Builder()
                    // Not added yet: + adds this car. Added: a gear for this car's settings.
                    .setIcon(icon(if (!FleetRepository.isSetUp()) R.drawable.ic_add else R.drawable.ic_settings))
                    .setOnClickListener {
                        // Not on an account yet: straight to the QR. Otherwise: share / add another / sold.
                        screenManager.push(
                            if (!FleetRepository.isSetUp()) AddVehicleScreen(carContext) else CarMenuScreen(carContext)
                        )
                    }
                    .build()
            )
            .build()

        val mapActions = ActionStrip.Builder()
            .addAction(Action.PAN)
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_in)).setOnClickListener { renderer.zoomBy(1.0) }.build())
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_zoom_out)).setOnClickListener { renderer.zoomBy(-1.0) }.build())
            .addAction(Action.Builder().setIcon(icon(R.drawable.ic_fit)).setOnClickListener { renderer.fitAll(animate = true) }.build())
            .build()

        return MapWithContentTemplate.Builder()
            .setContentTemplate(content)
            .setActionStrip(actionStrip)
            .setMapController(
                MapController.Builder()
                    .setMapActionStrip(mapActions)
                    .setPanModeListener { /* gestures arrive via SurfaceCallback */ }
                    .build()
            )
            .build()
    }

    private fun icon(res: Int, tint: CarColor = CarColor.DEFAULT): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).setTint(tint).build()

    private companion object {
        const val MIN_REFRESH_MS = 5_000L
    }
}

package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.hardware.CarHardwareManager
import androidx.car.app.hardware.common.CarValue
import androidx.core.content.ContextCompat
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/** What the car reports about itself. Any part can be missing; the driver can always type it. */
data class CarModelInfo(val make: String?, val model: String?, val year: Int?) {
    val isEmpty get() = make == null && model == null && year == null
    override fun toString() = listOfNotNull(year?.toString(), make, model).joinToString(" ")
}

object CarModel {
    /** Make, model and year from the car (needs android.car.permission.CAR_INFO), or null. */
    suspend fun fetch(carContext: CarContext): CarModelInfo? = withTimeoutOrNull(3_000) {
        suspendCancellableCoroutine<CarModelInfo?> { cont ->
            try {
                val info = carContext.getCarService(CarHardwareManager::class.java).carInfo
                info.fetchModel(ContextCompat.getMainExecutor(carContext)) { model ->
                    fun <T> CarValue<T>.ok(): T? = value.takeIf { status == CarValue.STATUS_SUCCESS }
                    val result = CarModelInfo(
                        make = model.manufacturer.ok()?.toString()?.trim()?.ifBlank { null },
                        model = model.name.ok()?.toString()?.trim()?.ifBlank { null },
                        year = model.year.ok()?.toInt(),
                    )
                    if (cont.isActive) cont.resume(result.takeUnless { it.isEmpty })
                }
            } catch (e: Exception) {
                if (cont.isActive) cont.resume(null)
            }
        }
    }
}

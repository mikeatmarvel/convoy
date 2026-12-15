package com.marvelapps.convoy.car

import androidx.car.app.CarContext
import androidx.car.app.hardware.CarHardwareManager
import androidx.car.app.hardware.common.CarValue
import androidx.core.content.ContextCompat
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/** The car's year, make and model ("2026 Nissan Rogue"), or null if the car won't say. */
object CarModel {
    suspend fun fetch(carContext: CarContext): String? = withTimeoutOrNull(3_000) {
        suspendCancellableCoroutine<String?> { cont ->
            try {
                val info = carContext.getCarService(CarHardwareManager::class.java).carInfo
                info.fetchModel(ContextCompat.getMainExecutor(carContext)) { model ->
                    val parts = listOf(model.year, model.manufacturer, model.name).mapNotNull { v ->
                        v.value?.toString()?.takeIf { v.status == CarValue.STATUS_SUCCESS && it.isNotBlank() }
                    }
                    if (cont.isActive) cont.resume(parts.joinToString(" ").ifBlank { null })
                }
            } catch (e: Exception) {
                if (cont.isActive) cont.resume(null)
            }
        }
    }
}

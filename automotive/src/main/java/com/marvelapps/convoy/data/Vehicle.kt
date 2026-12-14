package com.marvelapps.convoy.data

import java.util.Locale
import kotlin.math.roundToInt

data class Vehicle(
    val id: String,
    val name: String = "Car",
    val lat: Double? = null,
    val lng: Double? = null,
    val bearing: Float = 0f,
    val speedMps: Float = 0f,
    /** GNSS fix time (car clock, ms). */
    val ts: Long = 0L,
    val isThisCar: Boolean = false,
    /** A circle member's phone (from the Flutter app) rather than a car. */
    val isPerson: Boolean = false,
    /** The car owner's own phone (shown as "you", in pin-me purple). */
    val isOwnerPhone: Boolean = false,
    val battery: Int? = null,
    /** First name of the owner, for other people's cars: "Angelo's Nissan Rogue". */
    val ownerName: String? = null,
    /** A car's chosen color ("#1A73E8"), set by its owner. */
    val color: String? = null,
) {
    val label: String get() = if (!isPerson && ownerName != null) "$ownerName's $name" else name

    val hasFix: Boolean get() = lat != null && lng != null

    fun isMoving(now: Long = System.currentTimeMillis()): Boolean =
        speedMps > 1.5f && now - ts < 60_000

    /** "Moving · 34 mph", "Parked · 12 min ago", … */
    fun status(now: Long = System.currentTimeMillis(), waitingText: String): String {
        if (!hasFix) return waitingText
        if (isMoving(now)) {
            val verb = if (isPerson) "Driving" else "Moving"
            return if (usesMiles()) "$verb · ${(speedMps * 2.23694f).roundToInt()} mph"
            else "$verb · ${(speedMps * 3.6f).roundToInt()} km/h"
        }
        val mins = ((now - ts).coerceAtLeast(0) / 60_000).toInt()
        if (isPerson) {
            val updated = if (mins < 1) "Updated just now" else if (mins < 60) "Updated $mins min ago" else "Updated ${mins / 60} h ago"
            return if (battery != null) "$updated · $battery%" else updated
        }
        val ago = when {
            mins < 1 -> "just now"
            mins < 60 -> "$mins min ago"
            mins < 48 * 60 -> "${mins / 60} h ago"
            else -> "${mins / (60 * 24)} d ago"
        }
        return "Parked · $ago"
    }

    private fun usesMiles() = Locale.getDefault().country in setOf("US", "GB", "LR", "MM")
}

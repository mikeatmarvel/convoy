package com.marvelapps.convoy.car

import android.graphics.Color
import com.marvelapps.convoy.data.Vehicle

/** The colors a car can be, and how each pin's color is picked. */
object PinColors {
    /** Owner-chosen car colors. Saved as hex on the car, so every phone and car shows the same one. */
    val PALETTE = listOf(
        "Blue" to "#1A73E8",
        "Red" to "#D93025",
        "Green" to "#188038",
        "Orange" to "#F29900",
        "Purple" to "#9334E6",
        "Teal" to "#12B5CB",
        "Pink" to "#E52592",
        "Gray" to "#5F6368",
    )

    /**
     * A pin's color. With "Auto colors" on (this screen only), everyone and every car gets its own
     * color from the palette so they're easy to tell apart. Otherwise: a car's chosen color, or the
     * usual moving/parked/person colors.
     */
    fun of(v: Vehicle, autoColors: Boolean, now: Long = System.currentTimeMillis()): Int {
        if (v.isOwnerPhone) return ConvoyTokens.PIN_ME
        if (autoColors) return Color.parseColor(PALETTE[Math.floorMod(v.id.hashCode(), PALETTE.size)].second)
        v.color?.let { return runCatching { Color.parseColor(it) }.getOrNull() ?: ConvoyTokens.PIN_CAR_PARKED }
        return when {
            v.isPerson -> ConvoyTokens.PIN_PERSON
            v.isMoving(now) -> ConvoyTokens.PIN_CAR_MOVING
            else -> ConvoyTokens.PIN_CAR_PARKED
        }
    }

    fun hex(color: Int) = String.format("#%06X", 0xFFFFFF and color)
}

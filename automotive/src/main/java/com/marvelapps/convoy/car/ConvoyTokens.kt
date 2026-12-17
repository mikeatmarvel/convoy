package com.marvelapps.convoy.car

import android.graphics.Color

/**
 * Convoy design system tokens (design/tokens.json) used by the car app.
 * Pin colours are the same in both themes: pins always sit on a white ring.
 */
object ConvoyTokens {
    val PIN_ME = Color.parseColor("#7B1FA2")          // the owner's own phone
    val PIN_PERSON = Color.parseColor("#1A73E8")      // other people in the owner's convoys
    val PIN_CAR_MOVING = Color.parseColor("#188038")  // a car driving
    val PIN_CAR_PARKED = Color.parseColor("#F29900")  // a parked car (ink text on it, never white)
    val PIN_RING = Color.WHITE

    val BRAND = Color.parseColor("#1A73E8")
    val BRAND_DARK = Color.parseColor("#8AB4F8")

    /** Destructive actions and errors (design token "danger"). */
    val DANGER = Color.parseColor("#C5221F")
    val DANGER_DARK = Color.parseColor("#F28B82")

    val INK_LIGHT = Color.parseColor("#1B1F24")
    val INK_DARK = Color.parseColor("#E8EAED")
    val SURFACE_LIGHT = Color.WHITE
    val SURFACE_DARK = Color.parseColor("#121417")
}

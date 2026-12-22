package com.marvelapps.convoy.car

/**
 * Changes the main screen from one map to the other without breaking the car's back rule.
 *
 * Each map is its own type of template. When a driver goes back to a screen, the car expects the
 * type it last showed there, and closes the app if it gets another one (BackFlowViolationException).
 * So after Settings › Map changes, the main screen first comes back on the map it had, then changes.
 */
class MapSwitch {
    private var shown: Boolean? = null
    private var ready = false

    /** Which map this template must use, given the one the driver [wants] (true: Convoy's own). */
    fun next(wants: Boolean): Boolean {
        val use = shown.takeUnless { ready } ?: wants
        ready = false
        shown = use
        return use
    }

    /** The template just returned is still on the old map. @return true if a refresh should follow. */
    fun allow(wants: Boolean): Boolean {
        ready = shown != null && shown != wants
        return ready
    }

    /** The driver left the screen: coming back starts on the map last shown. */
    fun left() { ready = false }
}

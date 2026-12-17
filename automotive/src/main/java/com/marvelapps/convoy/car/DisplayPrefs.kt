package com.marvelapps.convoy.car

import android.content.Context
import android.content.pm.PackageManager

/** How the car shows its list. Kept on the car; nothing leaves it. */
object DisplayPrefs {
    private const val PREFS = "display"

    /** Rows show "Parked · 5 min ago" as the title and the car's name under it. */
    fun statusFirst(ctx: Context) = prefs(ctx).getBoolean("status_first", false)
    fun setStatusFirst(ctx: Context, on: Boolean) = prefs(ctx).edit().putBoolean("status_first", on).apply()

    /** List folded down to one row so the whole map shows. */
    fun listHidden(ctx: Context) = prefs(ctx).getBoolean("list_hidden", false)
    fun setListHidden(ctx: Context, on: Boolean) = prefs(ctx).edit().putBoolean("list_hidden", on).apply()

    /** Every car and person gets its own color, on this screen only. */
    fun autoColors(ctx: Context) = prefs(ctx).getBoolean("auto_colors", false)
    fun setAutoColors(ctx: Context, on: Boolean) = prefs(ctx).edit().putBoolean("auto_colors", on).apply()

    /** Which map the main screen uses: "auto" (default), "car" (the car's own map) or "convoy" (ours). */
    fun mapMode(ctx: Context) = prefs(ctx).getString("map_mode", "auto") ?: "auto"
    fun setMapMode(ctx: Context, mode: String) = prefs(ctx).edit().putString("map_mode", mode).apply()

    /**
     * Use the car's own map (drawn by the car's templates host with Google Maps)? Automatic mode uses
     * it only when Google Maps is installed; head units without it get Convoy's own map, which
     * always draws.
     */
    fun useCarMap(ctx: Context): Boolean = when (mapMode(ctx)) {
        "car" -> true
        "convoy" -> false
        else -> hasGoogleMaps(ctx)
    }

    fun hasGoogleMaps(ctx: Context): Boolean = try {
        ctx.packageManager.getPackageInfo(GOOGLE_MAPS, 0)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    const val GOOGLE_MAPS = "com.google.android.apps.maps"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

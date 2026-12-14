package com.marvelapps.convoy.car

import android.content.Context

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

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

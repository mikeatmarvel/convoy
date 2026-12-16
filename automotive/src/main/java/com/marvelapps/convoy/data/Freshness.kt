package com.marvelapps.convoy.data

/**
 * How current a shared position is. Old positions are never shown as live: after 2 minutes the
 * row says when it last updated, and after 10 minutes the pin is taken off the map.
 */
enum class Freshness { LIVE, RECENT, OFFLINE;
    companion object {
        const val LIVE_MS = 2 * 60_000L
        const val OFFLINE_MS = 10 * 60_000L

        fun of(ts: Long, now: Long = System.currentTimeMillis()): Freshness = when {
            now - ts < LIVE_MS -> LIVE
            now - ts < OFFLINE_MS -> RECENT
            else -> OFFLINE
        }

        fun minutesAgo(ts: Long, now: Long = System.currentTimeMillis()) = ((now - ts).coerceAtLeast(0) / 60_000).toInt()
    }
}

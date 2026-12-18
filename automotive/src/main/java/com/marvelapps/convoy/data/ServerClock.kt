package com.marvelapps.convoy.data

import android.util.Log
import com.google.firebase.Firebase
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.ValueEventListener
import com.google.firebase.database.database

/**
 * The server's clock, as seen from this car. Every time Convoy stores or compares is epoch
 * milliseconds (UTC), so time zones never matter; what matters is a car whose clock is simply
 * wrong. Firebase measures this car's offset from its servers (.info/serverTimeOffset) each time
 * it connects, and everything Convoy timestamps or compares goes through [now].
 */
object ServerClock {
    @Volatile private var offsetMs = 0L
    @Volatile private var started = false

    fun start() {
        if (started) return
        started = true
        Firebase.database.getReference(".info/serverTimeOffset").addValueEventListener(object : ValueEventListener {
            override fun onDataChange(s: DataSnapshot) {
                val o = (s.getValue(Double::class.java) ?: 0.0).toLong()
                if (kotlin.math.abs(o - offsetMs) > 1_000) Log.i("ServerClock", "This car's clock is off by ${o / 1000} s; correcting")
                offsetMs = o
            }
            override fun onCancelled(e: DatabaseError) {}
        })
    }

    /** Now, by the server's clock. */
    fun now(): Long = System.currentTimeMillis() + offsetMs

    /** A time from this car's own clock (a GPS fix's time, say), moved onto the server's clock. */
    fun fromLocal(localMs: Long): Long = localMs + offsetMs
}

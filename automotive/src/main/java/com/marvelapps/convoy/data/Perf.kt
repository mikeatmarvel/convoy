package com.marvelapps.convoy.data

import android.os.SystemClock
import android.util.Log

/**
 * Timing for what the driver feels, in logcat under "ConvoyPerf":
 *   ConvoyPerf: tap-start +142 ms request reached the server
 *   ConvoyPerf: tap-start +611 ms drive started on the server
 * Filter logcat by "ConvoyPerf" on the head unit to see where the time goes.
 */
object Perf {
    private const val TAG = "ConvoyPerf"
    private val marks = HashMap<String, Long>()

    fun mark(name: String, id: String = "") {
        synchronized(marks) { marks["$name:$id"] = SystemClock.elapsedRealtime() }
        Log.i(TAG, "$name start")
    }

    fun since(name: String, id: String = "", what: String) {
        val t0 = synchronized(marks) { marks["$name:$id"] } ?: return
        Log.i(TAG, "$name +${SystemClock.elapsedRealtime() - t0} ms $what")
    }
}

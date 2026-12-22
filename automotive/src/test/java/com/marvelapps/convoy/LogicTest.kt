package com.marvelapps.convoy

import com.marvelapps.convoy.car.MapSwitch
import com.marvelapps.convoy.data.ConvoyBackend
import com.marvelapps.convoy.data.Freshness
import org.junit.Assert.assertEquals
import org.junit.Test

/** Logic the car relies on that needs no device. Run: ./gradlew :automotive:testDebugUnitTest */
class LogicTest {

    @Test fun freshness_live_recent_offline() {
        val now = 1_000_000_000L
        assertEquals(Freshness.LIVE, Freshness.of(now - 60_000, now))
        assertEquals(Freshness.RECENT, Freshness.of(now - 2 * 60_000, now))
        assertEquals(Freshness.RECENT, Freshness.of(now - 9 * 60_000, now))
        assertEquals(Freshness.OFFLINE, Freshness.of(now - 10 * 60_000, now))
        assertEquals(5, Freshness.minutesAgo(now - 5 * 60_000 - 10, now))
        assertEquals(0, Freshness.minutesAgo(now + 60_000, now)) // a fix "from the future" is just now
    }

    @Test fun search_tokens_match_the_server_index() {
        // Must stay in step with searchTokens() in firebase/functions/convoy/core.js.
        assertEquals("mantaran", ConvoyBackend.searchToken("@Mantaran"))
        assertEquals("carol,car", ConvoyBackend.searchToken("carol.car"))
        assertEquals("jose", ConvoyBackend.searchToken("  José "))
        assertEquals("ma", ConvoyBackend.searchToken("ma ria"))
        assertEquals("", ConvoyBackend.searchToken("@"))
    }

    @Test fun map_change_comes_back_on_the_old_map_first() {
        // true is Convoy's own map, false the car's. A new type right after going back closes the app.
        val m = MapSwitch()
        assertEquals(false, m.next(wants = false))
        assertEquals(false, m.next(wants = true)) // back from Settings: still the map it had
        assertEquals(true, m.allow(wants = true))
        assertEquals(true, m.next(wants = true)) // the refresh after it changes the map
        assertEquals(false, m.allow(wants = true)) // nothing left to change

        // Left again before the refresh arrived: the next return starts on the old map too.
        assertEquals(true, m.next(wants = false))
        assertEquals(true, m.allow(wants = false))
        m.left()
        assertEquals(true, m.next(wants = false))
    }
}

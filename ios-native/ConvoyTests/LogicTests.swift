import CoreLocation
import UserNotifications
import XCTest
@testable import Convoy

final class LogicTests: XCTestCase {
    func testFreshnessMatchesTheCar() {
        let now: Int64 = 10_000_000
        XCTAssertEqual(Freshness.of(now - 119_999, now: now), .live)
        XCTAssertEqual(Freshness.of(now - 120_000, now: now), .recent)
        XCTAssertEqual(Freshness.of(now - 600_000, now: now), .offline)
        XCTAssertEqual(Freshness.text(now - 4 * 60_000, now: now), "Updated 4 min ago")
        XCTAssertEqual(Freshness.text(now + 5_000, now: now), "Live", "a fix slightly ahead of the clock is live")
    }

    func testSearchTokensMatchTheServer() {
        XCTAssertEqual(PeopleSearch.token("@Antaran.Family"), "antaran,family")
        XCTAssertEqual(PeopleSearch.token("  José María"), "jose")
        XCTAssertEqual(PeopleSearch.token("a!b#c_1"), "abc_1")
        XCTAssertTrue(PeopleSearch.matches("fam", handle: "antaran.family", first: nil))
        XCTAssertTrue(PeopleSearch.matches("mar", handle: "x_y", first: "José María"))
        XCTAssertFalse(PeopleSearch.matches("zed", handle: "antaran.family", first: "Al"))
    }

    func testPinColorsMatchTheCar() {
        XCTAssertEqual(PinPalette.hex(acct: "-OabcXYZ", chosen: "#e52592"), "#E52592")
        XCTAssertEqual(PinPalette.hex(acct: "a", chosen: nil), PinPalette.all[97 % 8].hex)
        XCTAssertEqual(PinPalette.hex(acct: "hello", chosen: nil), PinPalette.all[99162322 % 8].hex)
        // "polygenelubricants".hashCode() is Int.MIN_VALUE: floorMod must not go negative.
        XCTAssertEqual(PinPalette.hex(acct: "polygenelubricants", chosen: nil), PinPalette.all[0].hex)
        XCTAssertEqual(PinPalette.hex(acct: "a", chosen: "red"), PinPalette.all[1].hex, "a bad color falls back")
        XCTAssertEqual(PinPalette.initials("m.antaran"), "MA")
        XCTAssertEqual(PinPalette.initials(nil), "?")
    }

    func testOnlyARequestNotificationOpensPeople() {
        XCTAssertTrue(RequestAlerts.isRequest(["type": "request", "acct": "a"]))
        XCTAssertFalse(RequestAlerts.isRequest(["requestId": "a"]))
        XCTAssertTrue(RequestAlerts.isLocate(["type": "locate"]))
        XCTAssertEqual(RequestAlerts.shareBack(["type": "shareback", "acct": "a"]), "a")
        XCTAssertNil(RequestAlerts.shareBack(["type": "request", "acct": "a"]))
        XCTAssertFalse(RequestAlerts.isLocate(["type": "request", "acct": "a"]))
        XCTAssertTrue(RequestAlerts.allows(.authorized))
        XCTAssertFalse(RequestAlerts.allows(.denied))
        XCTAssertFalse(RequestAlerts.allows(nil))
    }

    func testNotificationButtonsAnswerOnlyRequests() {
        let request: [AnyHashable: Any] = ["type": "request", "acct": "a"]
        XCTAssertEqual(RequestAlerts.answer("approve", request)?.acct, "a")
        XCTAssertEqual(RequestAlerts.answer("approve", request)?.yes, true)
        XCTAssertEqual(RequestAlerts.answer("no-thanks", request)?.yes, false)
        XCTAssertNil(RequestAlerts.answer(UNNotificationDefaultActionIdentifier, request), "a tap only opens it")
        XCTAssertNil(RequestAlerts.answer("approve", ["type": "request"]))
        XCTAssertNil(RequestAlerts.answer("approve", ["type": "other", "acct": "a"]))
        XCTAssertEqual(RequestAlerts.buttons.identifier, "request", "the server sends this name (wire.js)")
        XCTAssertTrue(RequestAlerts.buttons.actions.allSatisfy { $0.options.contains(.authenticationRequired) && !$0.options.contains(.foreground) })
    }

    func testDistanceUnits() {
        let us = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        XCTAssertEqual(Format.distance(100, locale: us), "350 ft")
        XCTAssertEqual(Format.distance(1609.344 * 2.34, locale: us), "2.3 mi")
        XCTAssertEqual(Format.distance(1609.344 * 48.2, locale: us), "48 mi")
        XCTAssertEqual(Format.distance(1609.344 * 2.34, locale: Locale(identifier: "en_GB")), "2.3 mi")
        XCTAssertEqual(Format.distance(344, locale: de), "340 m")
        XCTAssertEqual(Format.distance(3440, locale: de), "3,4 km")
    }

    func testDirectionsURL() {
        XCTAssertEqual(Directions.url(lat: 42.3314, lng: -83.0458).absoluteString, "maps://?daddr=42.331400,-83.045800&dirflg=d")
    }

    func testPhoneNumbers() {
        XCTAssertEqual(PhoneSecurer.e164("(313) 555-0123"), "+13135550123")
        XCTAssertEqual(PhoneSecurer.e164("1 313 555 0123"), "+13135550123")
        XCTAssertEqual(PhoneSecurer.e164("+44 7700 900123"), "+447700900123")
        XCTAssertNil(PhoneSecurer.e164("555-0123"))
        XCTAssertEqual(PhoneSecurer.display("+12485550123"), "(248) 555-0123")
        XCTAssertEqual(PhoneSecurer.display("+447700900123"), "+447700900123")
    }

    func testWhenAPositionIsSent() {
        func fix(_ lat: Double, _ t: TimeInterval, acc: Double = 5) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: -83), altitude: 0, horizontalAccuracy: acc, verticalAccuracy: 1, timestamp: Date(timeIntervalSince1970: t))
        }
        let a = fix(42, 1000)
        XCTAssertTrue(ConvoyStore.shouldSend(a, after: nil))
        XCTAssertFalse(ConvoyStore.shouldSend(fix(42.001, 1001), after: a), "at most every 2 seconds")
        XCTAssertTrue(ConvoyStore.shouldSend(fix(42.001, 1002), after: a), "moved")
        XCTAssertFalse(ConvoyStore.shouldSend(fix(42.00001, 1030), after: a), "parked: quiet")
        XCTAssertTrue(ConvoyStore.shouldSend(fix(42, 1060), after: a), "parked: heartbeat")
        XCTAssertFalse(ConvoyStore.shouldSend(fix(42.001, 1010, acc: 60), after: a), "much worse fix")

        // 0.0002 degrees is about 22 m.
        XCTAssertTrue(ConvoyStore.shouldSend(fix(42.0002, 1015), after: a), "walking, Convoy open")
        XCTAssertFalse(ConvoyStore.shouldSend(fix(42.0002, 1015), after: a, onScreen: false), "walking, phone put away: wait")
        XCTAssertTrue(ConvoyStore.shouldSend(fix(42.0003, 1021), after: a, onScreen: false), "every 20 seconds")
        XCTAssertTrue(ConvoyStore.shouldSend(fix(42.0003, 1002), after: a, onScreen: false), "driving: as it happens")
    }

    private func fix(_ meters: Double, _ t: TimeInterval, acc: Double = 5) -> CLLocation {
        CLLocation(coordinate: .init(latitude: 42 + meters / 111_195, longitude: -83), altitude: 0, horizontalAccuracy: acc,
                   verticalAccuracy: 1, timestamp: Date(timeIntervalSince1970: t))
    }

    func testAPhoneRestsAfterFiveMinutesInOnePlace() {
        func at(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: t) }
        var s = Stillness()
        s.hear(fix(0, 1000))
        s.hear(fix(200, 1100))
        s.hear(fix(200, 1390))
        XCTAssertFalse(s.parked, "moved less than five minutes ago")
        s.hear(fix(230, 1400))
        XCTAssertTrue(s.parked, "wandering in one place")

        XCTAssertEqual(s.here(at(1900))?.timestamp, at(1900), "still there, as of now")
        XCTAssertEqual(s.here(at(1900))!.distance(from: fix(200, 0)), 0, accuracy: 1, "at the place, not the wandering")
        XCTAssertNil(s.here(at(2100)), "ten minutes of silence: not claimed")

        s.hear(fix(700, 2000, acc: 800))
        XCTAssertTrue(s.parked, "a cell tower's guess isn't a move")
        s.hear(fix(280, 2010))
        XCTAssertTrue(s.parked, "across the parking lot")
        s.hear(fix(500, 2020, acc: 100))
        XCTAssertFalse(s.parked, "drove off, seen by Wi-Fi")
        s.hear(fix(500, 2030))
        XCTAssertFalse(s.parked, "and five minutes start over")
        XCTAssertNil(s.here(at(2100)), "a moving phone's old place isn't sent as new")
    }

    func testDrivingNeverRests() {
        var s = Stillness()
        for t in stride(from: 0.0, through: 1800, by: 10) {
            s.hear(fix(t * 13, 1000 + t))
            XCTAssertFalse(s.parked)
        }
    }

    func testWhenGPSIsOn() {
        func acc(_ sharing: Bool, _ onScreen: Bool, _ parked: Bool, _ quiet: TimeInterval, _ liveQuiet: TimeInterval) -> Double {
            LocationService.accuracy(sharing: sharing, onScreen: onScreen, parked: parked, quiet: quiet, liveQuiet: liveQuiet)
        }
        let best = kCLLocationAccuracyBest, rough = kCLLocationAccuracyHundredMeters
        XCTAssertEqual(acc(true, true, true, 0, 0), best, "looking at the map")
        XCTAssertEqual(acc(true, false, true, 300, .infinity), rough, "parked")
        XCTAssertEqual(acc(true, false, true, 490, .infinity), best, "parked and silent: check")
        XCTAssertEqual(acc(true, false, true, 600, .infinity), rough, "but only for a minute")
        XCTAssertEqual(acc(true, false, true, 970, .infinity), best, "and again later")
        XCTAssertEqual(acc(true, false, false, 600, 600), rough, "silent before it ever rested: the same")
        XCTAssertEqual(acc(true, false, false, 1, 1), rough, "moving: live updates have it")
        XCTAssertEqual(acc(true, false, false, 1, 60), best, "moving and live updates stopped: take over")
        XCTAssertEqual(acc(true, false, false, .infinity, .infinity), best, "a share just started")
    }

    func testARoughPositionDoesNotReplaceARecentPreciseOne() {
        let last = fix(0, 1000)
        XCTAssertFalse(LocationService.worthReporting(fix(80, 1010, acc: 100), after: last))
        XCTAssertTrue(LocationService.worthReporting(fix(80, 1040, acc: 100), after: last), "nothing better came")
        XCTAssertTrue(LocationService.worthReporting(fix(80, 1010, acc: 20), after: last))
        XCTAssertTrue(LocationService.worthReporting(fix(80, 1010, acc: 100), after: nil))
    }

    func testServerAnswersInPlainWords() {
        let name = { (a: String) in ["s": "Sarah", "d": "Dad", "m": "Mia"][a] ?? a }
        func say(_ a: ShareAnswer) -> String { Reason.answer(a, name: name) }
        XCTAssertEqual(say(ShareAnswer(action: .start, active: ["s"], invited: ["m"])), "Sarah can see you now")
        XCTAssertEqual(say(ShareAnswer(action: .start, results: ["m": "invited", "x": "unavailable"])), "Waiting for Mia to say yes")
        XCTAssertEqual(say(ShareAnswer(action: .stop)), "Paused. Nobody can see you now.")
        XCTAssertEqual(Format.names(["Dad", "Mia", "Sam", "Sarah"]), "Dad, Mia and 2 more")
        XCTAssertFalse(ShareAnswer(action: .start).succeeded, "a start that reached no one is a failure")
        XCTAssertEqual(say(ShareAnswer(action: .start, error: "publisher-elsewhere")), "You're already sharing from somewhere else")
        XCTAssertTrue(ShareAnswer(action: .stop).succeeded)
    }
}

final class CarPlayModelTests: XCTestCase {
    private func person(_ acct: String, meters: Double?, onMap: Bool = true, freshness: String = "Live") -> CarPlayModel.PersonRow {
        .init(acct: acct, title: acct, initials: "AA", hex: "#1A73E8", live: true, onMap: onMap, freshness: freshness, source: "from the car",
              distance: meters.map { "\($0) m" }, meters: meters, lat: 1, lng: 1, seesMe: false)
    }

    func testMapShowsTheTwelveNearestWithARecentPosition() {
        var m = CarPlayModel()
        m.people = (1...20).map { person("p\($0)", meters: Double(100 - $0)) } + [person("old", meters: 1, onMap: false)]
        XCTAssertEqual(m.pins.count, 12)
        XCTAssertEqual(m.pins.first?.acct, "p20")
        XCTAssertFalse(m.pins.contains { $0.acct == "old" })
    }

    func testMovingIsNotAnEventButStartingIs() {
        var a = CarPlayModel(), b = CarPlayModel()
        a.people = [person("x", meters: 100)]
        b.people = [person("x", meters: 900, freshness: "Updated 3 min ago")]
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.events, b.events, "distance and age wait for Apple's 10 second minimum")
        XCTAssertEqual(a.pinEvents, b.pinEvents)
        b.people.append(person("y", meters: 5))
        XCTAssertNotEqual(a.events, b.events)
        XCTAssertNotEqual(a.pinEvents, b.pinEvents)
    }

    func testRefreshLimitsAreApples() {
        XCTAssertGreaterThanOrEqual(CarPlayModel.listRefresh, 10)
        XCTAssertGreaterThanOrEqual(CarPlayModel.mapRefresh, 60)
    }

    func testWhatSiriSays() {
        let now: Int64 = 100_000_000
        func at(_ minutes: Int64) -> SharedPosition { SharedPosition(owner: "s", lat: 42, lng: -83, ts: now - minutes * 60_000, expiresAt: .max) }
        let place = "near Main St in Royal Oak"
        XCTAssertEqual(Spoken.whereabouts("Sarah", at(0), now: now, place: place), "Sarah is near Main St in Royal Oak.")
        XCTAssertEqual(Spoken.whereabouts("Sarah", at(5), now: now, place: place), "Sarah was near Main St in Royal Oak 5 minutes ago.")
        XCTAssertEqual(Spoken.whereabouts("Sarah", at(25), now: now, place: place), "Sarah is offline. The last update was 25 minutes ago.",
                       "an old place is never given")
        XCTAssertEqual(Spoken.whereabouts("Sarah", nil, now: now, place: nil), "Sarah isn't sharing with you right now.")
        XCTAssertEqual(Spoken.place(street: "Main St", city: nil, region: "Michigan"), "near Main St in Michigan")
        XCTAssertEqual(Spoken.place(street: nil, city: "Royal Oak", region: nil), "in Royal Oak")
        XCTAssertNil(Spoken.place(street: "", city: nil, region: nil))
        XCTAssertEqual(Spoken.sharing([]), "Nobody is sharing with you right now.")
        XCTAssertEqual(Spoken.sharing(["Dad", "Mia", "Sarah"]), "Dad, Mia and Sarah are sharing with you.")
        XCTAssertEqual(Spoken.ago(1), "1 minute ago")
        XCTAssertEqual(Spoken.ago(130), "2 hours ago")
    }
}

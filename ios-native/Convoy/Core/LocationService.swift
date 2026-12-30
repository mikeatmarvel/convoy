import CoreLocation
import Foundation
import Observation
import UIKit

/// Follows this phone's position while Convoy is on a screen (iPhone or CarPlay), and in the
/// background only while a share this phone started is running.
///
/// "While Using the App" is enough to share: a background activity session keeps a running share
/// going when the phone is locked, another app is open or Convoy was closed, with the system's
/// blue indicator visible the whole time. Live updates are what let iOS open Convoy again in the
/// background after it was closed (by iOS, or swiped away), and Apple asks that both be
/// recreated the moment the app launches, so a share is remembered on this phone and picked up
/// before the server has answered. "Always" adds one more way back: moving a few hundred meters
/// reopens Convoy. Nothing runs in the background when you aren't sharing.
///
/// Battery: precise positions come from the live updates, which iOS rests when the phone lies still.
/// The location manager runs beside them only to keep Convoy going, on Wi-Fi and cell towers, and
/// turns GPS on just while someone looks at the map or the live updates go quiet. After five minutes
/// in one place (`Stillness`) the phone rests: people keep seeing it where it is, without GPS.
@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var authorization: CLAuthorizationStatus
    private(set) var precise = true

    var allowed: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }
    var refused: Bool { authorization == .denied || authorization == .restricted }

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let store: ConvoyStore
    @ObservationIgnored private var background: CLBackgroundActivitySession?
    @ObservationIgnored private var updating = false
    @ObservationIgnored private var live: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    private static let resumeKey = "location.sharing"
    @ObservationIgnored private var screens: Set<String> = []
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var stillness = Stillness()
    /// When live updates last gave a position.
    @ObservationIgnored private var liveHeard: Date?

    init(store: ConvoyStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        precise = manager.accuracyAuthorization == .fullAccuracy
        store.onScreen = false // until a screen says so: iOS can start Convoy with none
        watchSharing()
        apply() // at launch: a share this phone was running carries on at once
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(3)) // iOS can join it with other work
                self?.beat()
            }
        }
    }

    /// Only after the in-app explanation says what's shared, with whom and how to stop.
    func askPermission() { manager.requestWhenInUseAuthorization() }
    /// Only after sharing has started and the app has said why.
    func askAlways() { manager.requestAlwaysAuthorization() }

    /// A screen that shows this phone's position came or went ("iphone", "carplay").
    func screen(_ id: String, visible: Bool) {
        if visible { screens.insert(id) } else { screens.remove(id) }
        store.onScreen = !screens.isEmpty
        apply()
    }

    private func watchSharing() {
        withObservationTracking { _ = store.isPublisher; _ = store.account; _ = store.sessionKnown } onChange: { [weak self] in
            Task { @MainActor in self?.apply(); self?.watchSharing() }
        }
    }

    /// Sharing from this phone, as far as it knows. Right after a launch the server hasn't answered
    /// yet, so the last known answer stands; once it answers, its answer is kept for next time.
    private var sharing: Bool {
        let known: Bool? = switch store.account {
        case .none: false
        case .ready: store.sessionKnown ? store.isPublisher : nil
        case .loading: nil
        }
        if let known, known != defaults.bool(forKey: Self.resumeKey) { defaults.set(known, forKey: Self.resumeKey) }
        return allowed && (known ?? defaults.bool(forKey: Self.resumeKey))
    }

    /// In one place for a while, with nobody looking at this phone's map.
    private var resting: Bool { stillness.parked && screens.isEmpty }

    private func apply() {
        let sharing = sharing
        if !sharing { stillness = Stillness(); liveHeard = nil }
        if sharing, background == nil {
            background = CLBackgroundActivitySession()
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        } else if !sharing, background != nil {
            background?.invalidate()
            background = nil
            manager.allowsBackgroundLocationUpdates = false
        }
        // Wakes Convoy after iOS closed it. Needs "Always"; without it this does nothing.
        if sharing, authorization == .authorizedAlways { manager.startMonitoringSignificantLocationChanges() }
        else if store.account != .loading { manager.stopMonitoringSignificantLocationChanges() }
        let accuracy = Self.accuracy(sharing: sharing, onScreen: !screens.isEmpty, parked: stillness.parked,
                                     quiet: Self.age(stillness.heard), liveQuiet: Self.age(liveHeard))
        if manager.desiredAccuracy != accuracy { manager.desiredAccuracy = accuracy }
        let want = allowed && (sharing || !screens.isEmpty)
        if want, !updating { manager.startUpdatingLocation() } else if !want, updating { manager.stopUpdatingLocation() }
        updating = want
        // Resting, live updates can still hold GPS on: a phone carried around the house never lies still.
        // Without "Always" they stay, because then only they can reopen Convoy after it was closed.
        let follow = sharing && !(resting && authorization == .authorizedAlways)
        if follow, live == nil { live = followLive() } else if !follow, let task = live { task.cancel(); live = nil }
    }

    /// What the location manager is asked for. 100 m is Wi-Fi and cell towers, and the coarsest that
    /// iOS keeps a background app running for (since 16.4). `quiet` is how long nothing was heard at
    /// all, `liveQuiet` how long live updates gave nothing.
    nonisolated static func accuracy(sharing: Bool, onScreen: Bool, parked: Bool, quiet: TimeInterval, liveQuiet: TimeInterval) -> CLLocationAccuracy {
        guard sharing else { return kCLLocationAccuracyNearestTenMeters }
        if onScreen { return kCLLocationAccuracyBest }
        // Silent for long: a minute of GPS now and then, never GPS until something comes.
        if quiet.isFinite, quiet > Stillness.checkAfter {
            return quiet.truncatingRemainder(dividingBy: Stillness.checkAfter) < 60 ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
        }
        return !parked && liveQuiet > 45 ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
    }

    private static func age(_ d: Date?) -> TimeInterval { d.map { -$0.timeIntervalSinceNow } ?? .infinity }

    /// Runs beside the location manager while sharing: the precise positions while moving, and what iOS
    /// uses to reopen Convoy after it was closed mid-share.
    private func followLive() -> Task<Void, Never> {
        Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.automotiveNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    if let fix = update.location { self.liveHeard = Date(); self.hear(fix) }
                }
            } catch { log("Live updates: \(error.localizedDescription)") }
            // Ended by itself: the next beat starts it again.
            if !Task.isCancelled { self?.live = nil }
        }
    }

    private func hear(_ fix: CLLocation) {
        guard sharing else { store.report(fix: fix); return }
        let before = resting
        stillness.hear(fix)
        // Resting, only the beat sends: indoors a position wanders by itself.
        if !resting, Self.worthReporting(fix, after: store.latestFix) { store.report(fix: fix) }
        if resting != before { apply() }
    }

    /// A rough position from Wi-Fi or a cell tower doesn't replace a recent precise one.
    nonisolated static func worthReporting(_ fix: CLLocation, after last: CLLocation?) -> Bool {
        guard let last, fix.horizontalAccuracy > 65 else { return true }
        return fix.horizontalAccuracy <= last.horizontalAccuracy || fix.timestamp.timeIntervalSince(last.timestamp) > 30
    }

    /// Twice a minute while sharing: turns GPS on if positions stopped coming, and keeps a phone that
    /// lies still from looking offline to people.
    private func beat() {
        guard store.isPublisher, allowed else { return }
        apply()
        // iOS can stop reporting a phone that lies perfectly still. Starting over makes it say where that is,
        // which is also how the phone gets to rest.
        if updating, Self.age(stillness.heard) > 45, manager.desiredAccuracy == kCLLocationAccuracyBest {
            manager.stopUpdatingLocation()
            manager.startUpdatingLocation()
        }
        if store.sinceSent > 75 { sayStillHere() }
    }

    @discardableResult
    private func sayStillHere() -> Bool {
        guard let here = stillness.here(Date()) else { return false }
        store.report(fix: here)
        return true
    }

    /// Someone this phone shares with opened Convoy, and iOS woke it to answer: send where it is now.
    /// Does nothing unless a share from this phone is running. True once the server has the position.
    /// iOS gives about 30 seconds.
    func answer() async -> Bool {
        let asked = Date()
        guard sharing else { return false }
        store.reconnect()
        while -asked.timeIntervalSinceNow < 8, !store.sessionKnown { try? await Task.sleep(for: .milliseconds(250)) }
        apply()
        guard store.isPublisher, allowed else { return false }
        // Resting: where it is is known. Otherwise a new position.
        if !(resting && sayStillHere()) { manager.requestLocation() }
        while -asked.timeIntervalSinceNow < 24 {
            if let at = store.acceptedAt, at > asked { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated {
            authorization = m.authorizationStatus
            precise = m.accuracyAuthorization == .fullAccuracy
            // Location was turned off mid-share: end the share rather than leave people an old pin.
            if refused, store.isPublisher { store.requestStop() }
            apply()
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { if let fix = locations.last { hear(fix) } }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        log("Location: \(error.localizedDescription)")
    }
}

/// Whether this phone has stayed in one place, judged by its positions alone. (iOS has its own
/// "stationary" flag, but it can miss, and a phone in a pocket never gets it.)
struct Stillness: Equatable {
    /// The best position known for this place.
    private(set) var place: CLLocation?
    private(set) var since: Date?
    /// The time of the newest position, however rough.
    private(set) var heard: Date?
    private(set) var parked = false

    /// This long within `radius` meters counts as parked; more than `leave` meters away ends it.
    static let settleAfter: TimeInterval = 5 * 60
    static let radius: CLLocationDistance = 50
    static let leave: CLLocationDistance = 100
    /// How long a parked phone's place holds with nothing heard, and when it's checked with GPS before that.
    static let trust: TimeInterval = 10 * 60
    static let checkAfter: TimeInterval = 8 * 60

    mutating func hear(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, fix.timestamp >= heard ?? .distantPast else { return }
        heard = fix.timestamp
        guard let place else { start(at: fix); return }
        // A rough position only counts as moving when even its nearest edge is away.
        if fix.distance(from: place) - fix.horizontalAccuracy > (parked ? Self.leave : Self.radius) { start(at: fix) }
        else {
            if fix.horizontalAccuracy < place.horizontalAccuracy { self.place = fix }
            // Judged by positions, not the clock: silence in a tunnel isn't standing still.
            if let since, fix.timestamp.timeIntervalSince(since) >= Self.settleAfter { parked = true }
        }
    }

    private mutating func start(at fix: CLLocation) { place = fix; since = fix.timestamp; parked = false }

    /// This place as a position from now, while that's still known to be true.
    func here(_ now: Date) -> CLLocation? {
        guard let place, let heard, now.timeIntervalSince(heard) <= (parked ? Self.trust : 60) else { return nil }
        return CLLocation(coordinate: place.coordinate, altitude: place.altitude, horizontalAccuracy: place.horizontalAccuracy,
                          verticalAccuracy: place.verticalAccuracy, timestamp: now)
    }
}

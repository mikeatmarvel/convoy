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

    init(store: ConvoyStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        precise = manager.accuracyAuthorization == .fullAccuracy
        watchSharing()
        apply() // at launch: a share this phone was running carries on at once
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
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

    private func apply() {
        let sharing = sharing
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
        manager.desiredAccuracy = sharing ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        let want = allowed && (sharing || !screens.isEmpty)
        if want, !updating { manager.startUpdatingLocation() } else if !want, updating { manager.stopUpdatingLocation() }
        updating = want
        if sharing, live == nil { live = followLive() } else if !sharing, let task = live { task.cancel(); live = nil }
    }

    /// Runs beside the location manager while sharing. The manager keeps fixes coming while parked;
    /// live updates are what iOS uses to reopen Convoy after it was closed mid-share.
    private func followLive() -> Task<Void, Never> {
        Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.automotiveNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    if let fix = update.location { self.store.report(fix: fix) }
                }
            } catch { log("Live updates: \(error.localizedDescription)") }
        }
    }

    /// Parked phones can go quiet: ask for a fresh fix so people don't see it as offline.
    private func beat() {
        guard store.isPublisher, allowed else { return }
        if let fix = store.localFix, -fix.timestamp.timeIntervalSinceNow < 45 { return }
        manager.requestLocation()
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
        manager.requestLocation()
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
        MainActor.assumeIsolated { if let fix = locations.last { store.report(fix: fix) } }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        log("Location: \(error.localizedDescription)")
    }
}

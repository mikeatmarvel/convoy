import CoreLocation
import Foundation
import Observation
import UIKit

/// Follows this phone's position while Convoy is on a screen (iPhone or CarPlay), and in the
/// background only while a share this phone started is running.
///
/// "While Using the App" is enough to share: a background activity session keeps a running share
/// going when the phone is locked or another app is open, with the system's blue indicator visible
/// the whole time. Once sharing has started Convoy offers "Always", which only adds this: if iOS
/// closes the app or the phone restarts, moving brings the share back. Nothing runs in the
/// background when you aren't sharing.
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
    @ObservationIgnored private var screens: Set<String> = []
    @ObservationIgnored private var heartbeat: Task<Void, Never>?

    init(store: ConvoyStore) {
        self.store = store
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        precise = manager.accuracyAuthorization == .fullAccuracy
        watchSharing()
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
        withObservationTracking { _ = store.isPublisher; _ = store.account } onChange: { [weak self] in
            Task { @MainActor in self?.apply(); self?.watchSharing() }
        }
    }

    private func apply() {
        let sharing = store.isPublisher && allowed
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
    }

    /// Parked phones can go quiet: ask for a fresh fix so people don't see it as offline.
    private func beat() {
        guard store.isPublisher, allowed else { return }
        if let fix = store.localFix, -fix.timestamp.timeIntervalSinceNow < 45 { return }
        manager.requestLocation()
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

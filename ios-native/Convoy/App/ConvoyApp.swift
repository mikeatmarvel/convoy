import FirebaseAuth
import FirebaseCore
import SwiftUI
import UIKit

/// The one store and location service behind every screen. Started with the process rather than a
/// window, because CarPlay can launch Convoy with no iPhone window at all.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let store: ConvoyStore
    let location: LocationService
    let securer: PhoneSecurer
    let alerts: RequestAlerts

    private init() {
        store = ConvoyStore(backend: Backend(config: .current))
        location = LocationService(store: store)
        securer = PhoneSecurer(store: store)
        alerts = RequestAlerts(store: store)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Unit tests load the app as their host; they open their own connections.
    static let isTestHost = NSClassFromString("XCTestCase") != nil

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !Self.isTestHost {
            AppServices.shared.alerts.start()
            AppServices.shared.store.start()
        }
        return true
    }

    /// Phone sign-in refuses to start unless this reaches Firebase Auth: it checks first with a
    /// notification of its own. Convoy's visible notifications (RequestAlerts) don't come through here;
    /// its silent one does, when someone this phone shares with wants to see where it is.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        if RequestAlerts.isLocate(info), !Self.isTestHost {
            Task { @MainActor in done(await AppServices.shared.location.answer() ? .newData : .noData) }
            return
        }
        for app in (FirebaseApp.allApps ?? [:]).values where Auth.auth(app: app).canHandleNotification(info) { break }
        done(.noData)
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        if !Self.isTestHost { AppServices.shared.alerts.registered(token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        log("No notifications: \(error.localizedDescription)")
    }
}

@main
struct ConvoyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            if AppDelegate.isTestHost {
                Color.clear
            } else {
                RootView()
                    .environment(AppServices.shared.store)
                    .environment(AppServices.shared.location)
                    .environment(AppServices.shared.alerts)
                    .onOpenURL { _ = AppServices.shared.securer.canHandle($0) }
                    // Siri listens for the names it was last told about.
                    .onChange(of: AppServices.shared.store.people.map(AppServices.shared.store.name).sorted()) {
                        ConvoyShortcuts.updateAppShortcutParameters()
                    }
                    .onChange(of: phase, initial: true) { _, p in
                        AppServices.shared.location.screen("iphone", visible: p == .active)
                        if p == .active {
                            AppServices.shared.store.refresh()
                            AppServices.shared.store.findPeople()
                            AppServices.shared.alerts.clear()
                            Task { await AppServices.shared.alerts.refresh() }
                        }
                    }
            }
        }
    }
}

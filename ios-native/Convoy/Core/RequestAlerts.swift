import FirebaseMessaging
import Foundation
import Observation
import UIKit
import UserNotifications

/// The one notification Convoy sends: someone wants to connect with you.
///
/// This phone registers for it only after iOS says it's allowed, and only with the real server
/// (Firebase Messaging can't reach a local one). The address it gets goes to `fcmTokens/{uid}`, which
/// only the server reads. Tapping the notification opens People, where the request waits.
@MainActor
@Observable
final class RequestAlerts: NSObject, UNUserNotificationCenterDelegate, MessagingDelegate {
    /// Nil until iOS has answered.
    private(set) var status: UNAuthorizationStatus?
    /// A notification was tapped: show the requests. The map clears it once People is open.
    var openRequests = false

    var canAsk: Bool { status == .notDetermined }
    var on: Bool { Self.allows(status) }

    @ObservationIgnored private let store: ConvoyStore
    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    private var usesRealServer: Bool { store.backend.config.emulatorHost == nil }

    init(store: ConvoyStore) {
        self.store = store
        super.init()
    }

    /// Before the app finishes launching, or a tap that launched it is lost.
    func start() {
        center.delegate = self
        if usesRealServer { Messaging.messaging().delegate = self }
    }

    /// Reads the setting again; it can change in iPhone Settings at any time.
    func refresh() async {
        status = await center.notificationSettings().authorizationStatus
        if on { UIApplication.shared.registerForRemoteNotifications() }
        else if status == .denied { store.alertAddress = nil }
    }

    /// iOS's own question. Only after Convoy has said what it sends.
    func ask() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refresh()
    }

    /// Convoy is open: the request shows on the map, so the notification has done its job.
    func clear() { center.removeAllDeliveredNotifications() }

    /// Apple's address for this phone. Phone sign-in asks for it too, before notifications are allowed.
    func registered(_ token: Data) {
        guard usesRealServer else { return }
        Messaging.messaging().apnsToken = token
        guard on else { return }
        Messaging.messaging().register { error in
            if let error { log("Notifications not registered: \(error.localizedDescription)") }
        }
    }

    nonisolated static func allows(_ status: UNAuthorizationStatus?) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    nonisolated static func isRequest(_ info: [AnyHashable: Any]) -> Bool { info["type"] as? String == "request" }

    // MARK: Callbacks

    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistration installationId: String?) {
        Task { @MainActor in if self.on, let installationId { self.store.alertAddress = installationId } }
    }

    /// With Convoy on the iPhone's screen the map already says it. CarPlay alone doesn't count: the
    /// phone may be locked.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            let onScreen = UIApplication.shared.connectedScenes.contains { $0.session.role == .windowApplication && $0.activationState == .foregroundActive }
            done(onScreen ? [] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let opens = response.actionIdentifier == UNNotificationDefaultActionIdentifier && Self.isRequest(response.notification.request.content.userInfo)
        Task { @MainActor in
            if opens { self.openRequests = true }
            done()
        }
    }
}

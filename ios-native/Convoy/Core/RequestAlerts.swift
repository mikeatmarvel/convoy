import FirebaseMessaging
import Foundation
import Observation
import UIKit
import UserNotifications

/// The two notifications Convoy sends: someone wants to connect with you, or is sharing with you and
/// you don't share back.
///
/// This phone gives its address for it only after iOS says it's allowed, and only with the real server
/// (Firebase Messaging can't reach a local one). The address it gets goes to `fcmTokens/{uid}`, which
/// only the server reads. Tapping one opens People, where the request waits, or asks about sharing back.
///
/// The same address also goes to `wakeTokens/{uid}`, allowed or not: a silent push there shows nothing.
/// It wakes Convoy to send where this phone is, while it's sharing (LocationService.answer).
@MainActor
@Observable
final class RequestAlerts: NSObject, UNUserNotificationCenterDelegate, MessagingDelegate {
    /// Nil until iOS has answered.
    private(set) var status: UNAuthorizationStatus?
    /// A notification was tapped: show the requests. The map clears it once People is open.
    var openRequests = false
    /// Tapped "Michael is sharing with you": who it was. The map clears it once it has asked.
    var openShareBack: String?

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
        if usesRealServer { UIApplication.shared.registerForRemoteNotifications() } // silent ones need no permission
        if on, let address = store.wakeAddress { store.alertAddress = address }
        if status == .denied { store.alertAddress = nil }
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
        Messaging.messaging().register { error in
            if let error { log("Notifications not registered: \(error.localizedDescription)") }
        }
    }

    nonisolated static func allows(_ status: UNAuthorizationStatus?) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    nonisolated static func shareBack(_ info: [AnyHashable: Any]) -> String? {
        info["type"] as? String == "shareback" ? (info["acct"] as? String)?.nonEmpty : nil
    }
    nonisolated static func isLocate(_ info: [AnyHashable: Any]) -> Bool { info["type"] as? String == "locate" }
    nonisolated static func isRequest(_ info: [AnyHashable: Any]) -> Bool { info["type"] as? String == "request" }

    // MARK: Callbacks

    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistration installationId: String?) {
        Task { @MainActor in
            guard let installationId else { return }
            self.store.wakeAddress = installationId
            if self.on { self.store.alertAddress = installationId }
        }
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
        let tapped = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let info = response.notification.request.content.userInfo
        let opens = tapped && Self.isRequest(info)
        let back = tapped ? Self.shareBack(info) : nil
        Task { @MainActor in
            if opens { self.openRequests = true }
            if let back { self.openShareBack = back }
            done()
        }
    }
}

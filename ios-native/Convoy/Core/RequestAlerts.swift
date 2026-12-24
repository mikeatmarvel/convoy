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
/// A request's Approve and No thanks buttons answer without opening Convoy, once the iPhone is unlocked.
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
        center.setNotificationCategories([Self.buttons])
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

    // MARK: Buttons

    nonisolated static let approve = "approve", noThanks = "no-thanks"

    /// Approving can share this phone's location, so both ask for the iPhone to be unlocked: whoever
    /// picks up a locked one can't answer. The server names this category in the notification.
    nonisolated static let buttons = UNNotificationCategory(identifier: "request", actions: [
        UNNotificationAction(identifier: approve, title: "Approve", options: .authenticationRequired),
        UNNotificationAction(identifier: noThanks, title: "No thanks", options: [.authenticationRequired, .destructive]),
    ], intentIdentifiers: [])

    /// Whose request a button answered, and how. Nil for a plain tap or anything else.
    nonisolated static func answer(_ action: String, _ info: [AnyHashable: Any]) -> (acct: String, yes: Bool)? {
        guard isRequest(info), let acct = info["acct"] as? String, !acct.isEmpty, [approve, noThanks].contains(action) else { return nil }
        return (acct, action == approve)
    }

    /// iOS takes the notification away when a button is pressed and gives Convoy about 30 seconds.
    private func answer(_ acct: String, yes: Bool, title: String) async {
        let app = UIApplication.shared
        var time = UIBackgroundTaskIdentifier.invalid
        time = app.beginBackgroundTask { app.endBackgroundTask(time); time = .invalid }
        defer { if time != .invalid { app.endBackgroundTask(time) } }
        do { try await store.answerRequest(acct, yes: yes) } catch {
            log("Answer from a notification failed: \(error.localizedDescription)")
            // The person thinks they answered. Put it back, buttons included, so they can try again.
            let again = UNMutableNotificationContent()
            again.title = title
            again.body = "Your answer didn't go through. Try again."
            again.sound = .default
            again.threadIdentifier = "requests"
            again.categoryIdentifier = Self.buttons.identifier
            again.userInfo = ["type": "request", "acct": acct]
            try? await center.add(UNNotificationRequest(identifier: "request-\(acct)", content: again, trigger: nil))
        }
    }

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
        let content = response.notification.request.content, title = content.title, info = content.userInfo
        let tapped = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let opens = tapped && Self.isRequest(info)
        let back = tapped ? Self.shareBack(info) : nil
        let answer = Self.answer(response.actionIdentifier, info)
        Task { @MainActor in
            if opens { self.openRequests = true }
            if let back { self.openShareBack = back }
            if let answer { await self.answer(answer.acct, yes: answer.yes, title: title) }
            done()
        }
    }
}

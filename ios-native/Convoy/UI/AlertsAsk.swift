import SwiftUI

/// What Convoy's notification is for, right before iOS asks.
struct AlertsAsk: View {
    let done: () -> Void
    @Environment(RequestAlerts.self) private var alerts
    @State private var busy = false

    var body: some View {
        Page(title: "Know when someone wants to connect",
             text: "Convoy can send a notification when someone adds you, or shares with you and you don't share back. Nothing else.") {
        } action: {
            Button("Continue") { busy = true; Task { await alerts.ask(); done() } }
                .buttonStyle(PrimaryButton()).disabled(busy).accessibilityIdentifier("allow-alerts")
            Button("Not now", action: done).buttonStyle(TonalButton()).disabled(busy).accessibilityIdentifier("alerts-not-now")
        }
    }
}

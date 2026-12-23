import SwiftUI

/// Shown once, when sharing first starts: sharing carries on with the phone locked or Convoy
/// closed, then iOS's "Always" question. Sharing works either way.
struct KeepsGoingView: View {
    @Environment(LocationService.self) private var location
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Page(title: "Sharing keeps going until you pause",
             text: "Even with your phone locked or Convoy closed. You'll see the blue arrow at the top of the screen while it's on.") {
            if location.authorization != .authorizedAlways {
                Text("Next, iOS asks if Convoy can always use your location. That helps sharing pick up again after your iPhone restarts.")
                    .text(.body).foregroundStyle(Color.inkMuted)
            }
        } action: {
            if location.authorization == .authorizedAlways {
                Button("Got it") { dismiss() }.buttonStyle(PrimaryButton())
            } else {
                Button("Continue") { location.askAlways(); dismiss() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("ask-always")
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Someone shares with this phone and it doesn't share with them. One tap and they see each other,
/// until either pauses. Never on by itself: being seen is always this person's own yes.
struct ShareBackAsk: View {
    let acct: String
    let share: () -> Void
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = store.name(acct)
        Page(title: "\(name) is sharing with you",
             text: "Share back and \(name) sees you on the map too. It stays on until you pause, even with your phone locked or Convoy closed.") {
        } action: {
            Button("Share back") { share(); dismiss() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("share-back")
            Button("Not now") { store.answerBack([acct]); dismiss() }.buttonStyle(TonalButton()).accessibilityIdentifier("share-back-not-now")
        }
        .presentationDetents([.medium, .large])
    }
}

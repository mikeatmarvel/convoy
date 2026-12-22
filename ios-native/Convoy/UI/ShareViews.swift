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

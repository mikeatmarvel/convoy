import SwiftUI

struct RootView: View {
    @Environment(ConvoyStore.self) private var store
    @State private var settingUp = false

    var body: some View {
        Group {
            if settingUp || store.account == .none {
                OnboardingView(settingUp: $settingUp)
            } else if store.account == .loading {
                VStack(spacing: 16) {
                    Text("Convoy").text(.display).foregroundStyle(Color.ink)
                    ProgressView()
                    if !store.online {
                        Text("Can't reach Convoy. It keeps trying.").text(.body).foregroundStyle(Color.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.surface)
            } else {
                HomeView()
            }
        }
        .tint(.brand)
        .overlay(alignment: .top) { NoticeBanner() }
    }
}

/// A short message that leaves by itself: "Sarah can see you now".
struct NoticeBanner: View {
    var edge: Edge = .top
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        ZStack {
            if let n = store.notice {
                Label(n.text, systemImage: n.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .text(.label)
                    .foregroundStyle(n.isError ? Color.danger : Color.ink)
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .floating(Capsule())
                    .padding(.vertical, 8).padding(.horizontal, 16)
                    .transition(.move(edge: edge).combined(with: .opacity))
                    .id(n.id)
                    .task(id: n.id) {
                        UIAccessibility.post(notification: .announcement, argument: n.text)
                        try? await Task.sleep(for: .seconds(3.5))
                        if store.notice?.id == n.id { store.notice = nil }
                    }
            }
        }
        .animation(.snappy, value: store.notice)
    }
}

extension ConvoyStore {
    /// Runs a call from a button: says what went wrong, in plain words.
    func perform(_ success: String? = nil, _ work: @escaping (ConvoyStore) async throws -> Void) {
        Task {
            do {
                try await work(self)
                if let success { say(success) }
            } catch {
                switch (error as? CallFailed)?.reason {
                case "invite-gone": say("This invite has ended.", error: true)
                case "rate-limited": say("Too many tries. Wait a bit and try again.", error: true)
                case "unavailable": say("That person isn't available.", error: true)
                default: say(online ? "Something went wrong. Try again." : "No internet. Try again when you're connected.", error: true)
                }
            }
        }
    }
}

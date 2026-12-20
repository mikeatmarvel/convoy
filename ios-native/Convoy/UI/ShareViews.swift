import SwiftUI

/// "Who can see you?": one switch per person. Before sharing, the switches choose and the button
/// starts. While sharing, each switch takes effect as it's tapped.
struct ShareView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    /// What was just switched, held until the server's list catches up.
    @State private var switching: [String: Bool] = [:]
    @State private var live = false
    @State private var busy = false

    private var people: [(String, Profile)] {
        store.connections.union(store.shared.map(\.owner)).union(store.grants.keys).union(store.invited.keys).subtracting(store.blocked)
            .compactMap { a in store.profiles[a].map { (a, $0) } }.sorted { $0.1.handle < $1.1.handle }
    }

    var body: some View {
        SheetPage(title: "Who can see you?") {
            List {
                Section {
                    if people.isEmpty {
                        Text("No one to share with yet. Find someone by @name first.").text(.body).foregroundStyle(Color.inkMuted)
                    }
                    ForEach(people, id: \.0) { acct, p in
                        Toggle(isOn: Binding(get: { isOn(acct) }, set: { set(acct, $0) })) {
                            PersonLabel(acct: acct, profile: p, note: live ? note(acct) : nil)
                        }
                        .tint(.brand).disabled(switching[acct] != nil).accessibilityIdentifier("share-\(p.handle)")
                    }
                } header: {
                    Text("Only the people you switch on. You can stop any time.").text(.status).foregroundStyle(Color.inkMuted).textCase(nil)
                }
                if live, store.isSharing {
                    Section { Button("Stop sharing with everyone", role: .destructive) { store.requestStop(); dismiss() } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !live {
                    Button(action: start) {
                        if busy { ProgressView().tint(Color.onBrand) } else { Text(chosen.isEmpty ? "Choose someone" : "Share with \(chosen.count)") }
                    }
                    .buttonStyle(PrimaryButton()).disabled(chosen.isEmpty || busy).padding(16).background(.bar)
                    .accessibilityIdentifier("start-share")
                }
            }
        }
        .onAppear { live = store.isSharing; chosen = Set(store.audience) }
    }

    private func isOn(_ acct: String) -> Bool {
        live ? switching[acct] ?? (store.grants[acct] != nil || store.invited[acct] != nil) : chosen.contains(acct)
    }

    private func note(_ acct: String) -> String {
        store.grants[acct] != nil ? "Sees you" : store.invited[acct] != nil ? "Waiting for a yes" : "Doesn't see you"
    }

    private func set(_ acct: String, _ on: Bool) {
        guard live else { if on { chosen.insert(acct) } else { chosen.remove(acct) }; return }
        switching[acct] = on
        store.remember(acct, on)
        store.perform { s in
            defer { switching[acct] = nil }
            if on { s.say(try await s.startShare([acct])) } else { try await s.stopShare(acct); s.say("\(s.name(acct)) no longer sees you") }
        }
    }

    private func start() {
        busy = true
        for (acct, _) in people { store.remember(acct, chosen.contains(acct)) }
        Task {
            defer { busy = false }
            do { store.say(try await store.startShare(Array(chosen))) } catch {
                store.say(ShareAnswer(action: .start, error: (error as? CallFailed)?.reason ?? "failed"))
            }
            dismiss()
        }
    }
}

struct PersonLabel: View {
    let acct: String
    let profile: Profile
    var note: String?

    var body: some View {
        HStack(spacing: 12) {
            Badge(acct: acct, handle: profile.handle, color: profile.color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.at).text(.title).foregroundStyle(Color.ink).lineLimit(1)
                let line = [profile.driverFirst, note].compactMap { $0 }.joined(separator: " · ")
                if !line.isEmpty { Text(line).text(.status).foregroundStyle(Color.inkMuted) }
            }
        }
        .frame(minHeight: 48)
    }
}

/// Shown once, when sharing first starts: what happens with the phone locked, then iOS's "Always"
/// question. Sharing works either way.
struct KeepsGoingView: View {
    @Environment(LocationService.self) private var location
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Page(title: "Sharing keeps going when your phone is locked",
             text: "You'll see the blue arrow at the top of the screen while it's on.") {
            if location.authorization != .authorizedAlways {
                Text("Next, iOS asks if Convoy can always use your location, so people you share with still see you when your phone is locked.")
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

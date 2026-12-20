import SwiftUI

struct SettingsView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.openURL) private var openURL
    @State private var stopping = false

    var body: some View {
        let name = store.profile?.at ?? "your @name"
        SheetPage(title: "Settings") {
            List {
                Section {
                    if let p = store.profile, let me = store.account.acct { PersonLabel(acct: me, profile: p) }
                    NavigationLink("Your name") { NameView() }
                    NavigationLink("Pin color") { ColorView() }
                    if store.security?.secured == true { LabeledContent("Kept with your number") { Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.success) } }
                    else { NavigationLink("Keep \(name) yours") { KeepPage() } }
                }
                if store.isSharing {
                    Section { Button("Stop sharing with everyone", role: .destructive) { stopping = true } }
                }
                Section {
                    NavigationLink { AudienceView() } label: {
                        LabeledContent("Share with", value: store.connections.isEmpty ? "No one yet" : "\(store.audience.count) of \(store.connections.count)")
                    }
                } footer: { Text("Who's switched on when you tap Share, here or in CarPlay.") }
                Section {
                    NavigationLink { FollowersView() } label: { LabeledContent("Followers", value: "\(store.followers.count)") }
                    NavigationLink { BlockedView() } label: { LabeledContent("Blocked", value: "\(store.blocked.count)") }
                }
                Section {
                    LabeledContent("Location", value: location.allowed ? (!location.precise ? "Approximate" : location.authorization == .authorizedAlways ? "Always" : "While using Convoy") : "Off")
                    if !location.allowed || !location.precise {
                        Button("Open iPhone Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                } footer: { Text("Your location leaves this iPhone only while you're sharing.") }
                Section { Link("Privacy", destination: URL(string: "https://convoy-c1dbd.web.app/privacy.html")!) }
                Section { NavigationLink("Delete \(name)") { DeleteView() } }
            }
            .confirmationDialog("Stop sharing with everyone?", isPresented: $stopping, titleVisibility: .visible) {
                Button("Stop sharing", role: .destructive) { store.requestStop() }
            } message: { Text("Nobody will see you until you share again.") }
        }
    }
}

private struct KeepPage: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { KeepNameView { dismiss() } }
}

/// Deletes the account. The app never calls it that: people know it by its @name.
private struct DeleteView: View {
    @Environment(ConvoyStore.self) private var store
    @State private var asking = false
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        let name = store.profile?.at ?? "your @name"
        List {
            Section {
                Text("Deletes this name, your followers and everything Convoy keeps for it. Sharing stops right away.").text(.body)
                Text("After that anyone can take \(name). This can't be undone.").text(.body)
            }
            Section {
                Button(role: .destructive) { asking = true } label: { if busy { ProgressView() } else { Text("Delete \(name)") } }
                    .disabled(busy || !store.online).accessibilityIdentifier("delete-account")
            } footer: {
                if !store.online { Text("You need an internet connection to delete \(name).") }
                else if failed { Text("\(name) wasn't deleted. Try again.").foregroundStyle(Color.danger) }
            }
        }
        .navigationTitle("Delete \(name)")
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
        .confirmationDialog("Delete \(name)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Delete \(name)", role: .destructive, action: delete)
        } message: { Text("This can't be undone.") }
    }

    private func delete() {
        busy = true; failed = false
        Task {
            let name = store.profile?.at ?? "Your @name"
            do { try await store.deleteAccount(); store.say("\(name) is deleted") } catch { failed = true }
            busy = false
        }
    }
}

private struct NameView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var first = ""
    @State private var last = ""

    var body: some View {
        Form {
            Section { TextField("First name", text: $first).textContentType(.givenName) } footer: { Text("People see it next to your @name.") }
            Section { TextField("Last name", text: $last).textContentType(.familyName) } footer: { Text("Kept private.") }
            Button("Save") { store.perform("Name saved") { try await $0.setName(first: first, last: last) }; dismiss() }
        }
        .navigationTitle("Your name")
        .onAppear { first = store.myName.first ?? ""; last = store.myName.last ?? "" }
    }
}

private struct ColorView: View {
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        let current = PinPalette.hex(acct: store.account.acct ?? "", chosen: store.profile?.color)
        List(PinPalette.all, id: \.hex) { c in
            Button { store.perform { try await $0.setColor(c.hex) } } label: {
                HStack(spacing: 12) {
                    Badge(acct: "", handle: store.profile?.handle, color: c.hex, live: true, size: 44)
                    Text(c.name).text(.title).foregroundStyle(Color.ink)
                    Spacer()
                    if c.hex == current { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                }
            }
            .accessibilityAddTraits(c.hex == current ? .isSelected : [])
        }
        .navigationTitle("Pin color")
    }
}

private struct AudienceView: View {
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        List {
            if store.connections.isEmpty { Text("People you follow who follow you back show up here.").text(.body).foregroundStyle(Color.inkMuted) }
            ForEach(store.connections.sorted(), id: \.self) { acct in
                if let p = store.profiles[acct] {
                    Toggle(isOn: Binding(get: { !store.excluded.contains(acct) }, set: { store.setIncluded(acct, $0) })) { PersonLabel(acct: acct, profile: p) }.tint(.brand)
                }
            }
        }
        .navigationTitle("Share with")
    }
}

private struct FollowersView: View {
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        List {
            if store.followers.isEmpty { Text("No one follows you yet.").text(.body).foregroundStyle(Color.inkMuted) }
            ForEach(store.followers.sorted(), id: \.self) { acct in
                if let p = store.profiles[acct] {
                    NavigationLink { PersonDetail(acct: acct, fallback: nil) } label: { PersonLabel(acct: acct, profile: p) }
                }
            }
        }
        .navigationTitle("Followers")
    }
}

private struct BlockedView: View {
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        List {
            if store.blocked.isEmpty { Text("You haven't blocked anyone.").text(.body).foregroundStyle(Color.inkMuted) }
            ForEach(store.blocked.sorted(), id: \.self) { acct in
                if let p = store.profiles[acct] {
                    HStack {
                        PersonLabel(acct: acct, profile: p)
                        Spacer()
                        Button("Unblock") { store.perform { try await $0.unblock(acct) } }.buttonStyle(TonalButton())
                    }
                }
            }
        }
        .navigationTitle("Blocked")
    }
}

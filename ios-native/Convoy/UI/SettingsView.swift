import SwiftUI

struct SettingsView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.openURL) private var openURL

    var body: some View {
        SheetPage(title: "Settings") {
            List {
                Section {
                    if let p = store.profile, let me = store.account.acct { PersonLabel(acct: me, profile: p) }
                    NavigationLink("Your name") { NameView() }
                    NavigationLink("Pin color") { ColorView() }
                    if store.security?.secured == true { LabeledContent("Secured with your phone number") { Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.success) } }
                    else { NavigationLink("Secure your @name") { SecureForm() } }
                }
                Section {
                    NavigationLink { AudienceView() } label: {
                        LabeledContent("Share with", value: store.connections.isEmpty ? "No connections yet" : "\(store.audience.count) of \(store.connections.count)")
                    }
                } footer: { Text("Who's switched on when you start a share here or in CarPlay.") }
                Section {
                    NavigationLink { FollowersView() } label: { LabeledContent("Followers", value: "\(store.followers.count)") }
                    NavigationLink { BlockedView() } label: { LabeledContent("Blocked", value: "\(store.blocked.count)") }
                }
                Section {
                    LabeledContent("Location", value: location.allowed ? (location.precise ? "While using Convoy" : "Approximate") : "Off")
                    if !location.allowed || !location.precise {
                        Button("Open iPhone Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                } footer: { Text("Your location leaves this phone only while you're sharing.") }
                Section { Link("Privacy", destination: URL(string: "https://convoy-c1dbd.web.app/privacy.html")!) }
                Section { NavigationLink("Delete account") { DeleteAccountView() } }
            }
        }
    }
}

private struct DeleteAccountView: View {
    @Environment(ConvoyStore.self) private var store
    @State private var asking = false
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        let name = store.profile?.at ?? "your @name"
        List {
            Section {
                Text("This deletes \(name), your name, who you follow and who follows you. Any sharing stops right away.").text(.body)
                Text("\(name) becomes free for anyone to choose. This can't be undone.").text(.body)
            }
            Section {
                Button(role: .destructive) { asking = true } label: { if busy { ProgressView() } else { Text("Delete account") } }
                    .disabled(busy || !store.online).accessibilityIdentifier("delete-account")
            } footer: {
                if !store.online { Text("You need an internet connection to delete your account.") }
                else if failed { Text("Your account wasn't deleted. Try again.").foregroundStyle(Color.danger) }
            }
        }
        .navigationTitle("Delete account")
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
        .confirmationDialog("Delete \(name)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Delete account", role: .destructive, action: delete)
        } message: { Text("This can't be undone.") }
    }

    private func delete() {
        busy = true; failed = false
        Task {
            do { try await store.deleteAccount(); store.say("Your account is deleted") } catch { failed = true }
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
            Section { TextField("First name", text: $first).textContentType(.givenName) } footer: { Text("Shown to others with your @name.") }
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
            if store.connections.isEmpty { Text("When you and someone follow each other, they show up here.").text(.body).foregroundStyle(Color.inkMuted) }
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

struct SecureView: View {
    var body: some View { SheetPage(title: "Secure your @name") { SecureForm() } }

    static func timeText(_ store: ConvoyStore) -> String {
        guard let by = store.security?.secureBy else { return "10 min to secure it once you stop sharing" }
        return "\((max(0, by - store.now) + 59_999) / 60_000) min left, or it's released"
    }
}

/// A phone number keeps the @name. Same server flow as the car's QR code page.
private struct SecureForm: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                if sent {
                    TextField("6-digit code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).accessibilityIdentifier("sms-code")
                } else {
                    TextField("(313) 555-0123", text: $number).keyboardType(.phonePad).textContentType(.telephoneNumber).accessibilityIdentifier("phone-number")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(sent ? "Sent to \(number)." : "We text you a code to check the number is yours. It's never shown to anyone. An @name not secured within 10 minutes is released.")
                    if let problem { Text(problem).foregroundStyle(Color.danger) }
                }
            }
            Button(action: submit) { if busy { ProgressView() } else { Text(sent ? "Verify" : "Text me a code") } }
                .disabled(busy || (sent ? code.count != 6 : PhoneSecurer.e164(number) == nil)).accessibilityIdentifier("secure-submit")
            if sent { Button("Use a different number") { sent = false; code = ""; problem = nil }.disabled(busy) }
        }
        .navigationTitle("Secure your @name")
    }

    private func submit() {
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do {
                if sent {
                    try await AppServices.shared.securer.confirm(sms: code)
                    store.say("\(store.profile?.at ?? "Your @name") is secured")
                    dismiss()
                } else if let e164 = PhoneSecurer.e164(number) {
                    try await AppServices.shared.securer.sendCode(to: e164)
                    sent = true
                }
            } catch { problem = PhoneSecurer.message(error) }
        }
    }
}

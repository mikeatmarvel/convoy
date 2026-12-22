import MapKit
import SwiftUI

/// Everything about people, behind the + on the map: who's asking, who your people are and whether
/// each one sees you, and adding someone new.
struct PeopleView: View {
    /// Set when Share was tapped with nobody switched on: choosing here leads straight to sharing.
    var start: (() -> Void)?
    /// Off when a notification opened this: the request may still be on its way, and the keyboard would cover it.
    var searchesWhenEmpty = true
    @Environment(ConvoyStore.self) private var store
    @State private var search: PeopleSearch?

    var body: some View {
        SheetPage(title: "People") {
            if let search { PeopleList(search: search, start: start, searchesWhenEmpty: searchesWhenEmpty) } else { Color.surface.onAppear { search = PeopleSearch(store: store) } }
        }
    }
}

private struct PeopleList: View {
    @Bindable var search: PeopleSearch
    let start: (() -> Void)?
    let searchesWhenEmpty: Bool
    @Environment(ConvoyStore.self) private var store
    @Environment(RequestAlerts.self) private var alerts
    @Environment(\.dismiss) private var dismiss
    @State private var searching = false
    @State private var askingAlerts = false

    private var typing: Bool { !PeopleSearch.token(search.query).isEmpty }

    var body: some View {
        List {
            if typing { results } else {
                if !store.requests.isEmpty { requests }
                if !store.people.isEmpty { people }
                if store.requests.isEmpty, store.people.isEmpty { empty }
                invite
            }
        }
        .searchable(text: $search.query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Add by @name or first name")
        .scrollDismissesKeyboard(.immediately)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationDestination(for: String.self) { acct in
            PersonDetail(acct: acct, fallback: search.results.first { $0.acct == acct }.map { Profile(handle: $0.handle, driverFirst: $0.driverFirst, followers: $0.followers) })
        }
        .safeAreaInset(edge: .bottom) {
            if let start, !store.sharingShown, !typing, !store.people.isEmpty {
                Button(store.audience.isEmpty ? "Switch someone on to share" : "Share with \(store.names(store.audience))") { dismiss(); start() }
                    .buttonStyle(PrimaryButton()).lineLimit(1).disabled(store.audience.isEmpty)
                    .padding(16).background(.bar).accessibilityIdentifier("start-share")
            }
        }
        .onAppear { if searchesWhenEmpty, store.requests.isEmpty, store.people.isEmpty { searching = true } }
        .sheet(isPresented: $askingAlerts) { AlertsAsk { askingAlerts = false }.presentationDetents([.medium, .large]) }
    }

    private var requests: some View {
        Section {
            ForEach(store.requests, id: \.self) { RequestRow(acct: $0) }
        } header: { Text("Wants to connect").text(.label).textCase(nil) } footer: {
            Text(store.isSharing ? "You're sharing now, so people you approve see you right away."
                 : "People you approve see you only while you're sharing.")
        }
    }

    private var people: some View {
        Section {
            ForEach(store.people, id: \.self) { acct in
                if let p = store.profiles[acct] { PersonRow(acct: acct, profile: p) }
            }
        } header: {
            HStack { Text("Your people"); Spacer(); Text("Sees you") }.text(.label).textCase(nil)
        } footer: {
            Text(store.isSharing ? "Switching someone on or off takes effect right away." : "You're not sharing, so nobody sees you now. This is who will when you tap Share.")
        }
    }

    private var empty: some View {
        Text("Search for someone you know. Once they say yes, you can see each other on the map.")
            .text(.body).foregroundStyle(Color.inkMuted).listRowBackground(Color.clear)
    }

    private var invite: some View {
        Section {
            if let at = store.profile?.at {
                ShareLink(item: "Add me on Convoy. I'm \(at).") { Label("Send someone your @name", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("send-name")
            }
            if alerts.canAsk {
                Button { askingAlerts = true } label: { Label("Know when someone adds you", systemImage: "bell") }
                    .accessibilityIdentifier("ask-alerts")
            }
        } footer: { if let at = store.profile?.at { Text("You're \(at).") } }
    }

    @ViewBuilder private var results: some View {
        ForEach(search.results) { p in
            HStack {
                NavigationLink(value: p.acct) {
                    PersonLabel(acct: p.acct, profile: store.profiles[p.acct] ?? Profile(handle: p.handle, driverFirst: p.driverFirst))
                }
                AddButton(acct: p.acct, handle: p.handle) { search.query = ""; searching = false }
            }
        }
        if search.results.isEmpty {
            Text(search.loading ? "Searching…" : "No one found").text(.body).foregroundStyle(Color.inkMuted)
        }
    }
}

/// Add, Approve, or where that stands. One button for every way two people can connect.
private struct AddButton: View {
    let acct: String
    let handle: String
    var done: () -> Void = {}
    @Environment(ConvoyStore.self) private var store
    @State private var busy = false

    var body: some View {
        if store.requests.contains(acct) {
            button("Approve")
        } else if store.waiting(acct) {
            Text("Waiting").text(.label).foregroundStyle(Color.inkMuted)
        } else if store.people.contains(acct) {
            Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.success).accessibilityLabel("One of your people")
        } else {
            button("Add")
        }
    }

    private func button(_ title: String) -> some View {
        Button(title) { busy = true; store.perform { s in defer { busy = false }; try await s.connect(acct); done() } }
            .buttonStyle(TonalButton()).disabled(busy).accessibilityIdentifier("\(title.lowercased())-\(handle)")
    }
}

private struct RequestRow: View {
    let acct: String
    @Environment(ConvoyStore.self) private var store
    @State private var busy = false

    var body: some View {
        if let p = store.profiles[acct] {
            VStack(alignment: .leading, spacing: 10) {
                PersonLabel(acct: acct, profile: p)
                HStack(spacing: 10) {
                    Button("Approve") { answer { try await $0.connect(acct) } }
                        .buttonStyle(PrimaryButton(compact: true)).accessibilityIdentifier("approve-\(p.handle)")
                    Button("No thanks") { answer { try await $0.decline(acct) } }
                        .buttonStyle(TonalButton()).accessibilityIdentifier("decline-\(p.handle)")
                }
                .disabled(busy)
            }
            .padding(.vertical, 4)
        }
    }

    private func answer(_ work: @escaping (ConvoyStore) async throws -> Void) {
        busy = true
        store.perform { s in
            defer { busy = false }
            try await work(s)
        }
    }
}

/// Someone you're connected to: where they are, and whether they see you.
private struct PersonRow: View {
    let acct: String
    let profile: Profile
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            NavigationLink(value: acct) { PersonLabel(acct: acct, profile: profile, note: store.whereabouts(acct), short: true) }
            if !store.waiting(acct) { SeesYou(acct: acct).labelsHidden() }
        }
    }
}

/// Whether one person sees you. While sharing it takes effect at once; otherwise it's who Share
/// will reach.
struct SeesYou: View {
    let acct: String
    @Environment(ConvoyStore.self) private var store
    /// What was just switched, held until the server's list catches up.
    @State private var switching: Bool?

    var body: some View {
        Toggle("Sees you", isOn: Binding(get: { switching ?? store.seesMe(acct) }, set: set))
            .tint(.brand).disabled(switching != nil || store.pending != nil)
            .accessibilityLabel("\(store.name(acct)) sees you")
            .accessibilityIdentifier("sees-\(store.profiles[acct]?.handle ?? "")")
    }

    private func set(_ on: Bool) {
        guard store.isSharing else { store.remember(acct, on); return }
        switching = on
        store.perform { s in
            defer { switching = nil }
            if on { s.say(try await s.startShare([acct])) } else { try await s.stopShare(acct); s.say("\(s.name(acct)) no longer sees you") }
            s.remember(acct, on)
        }
    }
}

struct PersonLabel: View {
    let acct: String
    let profile: Profile
    var note: String?
    /// The first name is enough: these are people you know.
    var short = false

    var body: some View {
        HStack(spacing: 12) {
            Badge(acct: acct, handle: profile.handle, color: profile.color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.driverFirst ?? profile.at).text(.title).foregroundStyle(Color.ink).lineLimit(1)
                if profile.driverFirst != nil, !short { Text(profile.at).text(.status).foregroundStyle(Color.inkMuted).lineLimit(1) }
                if let note { Text(note).text(.status).foregroundStyle(Color.inkMuted) }
            }
        }
        .frame(minHeight: 48)
    }
}

struct PersonView: View {
    let acct: String
    @Environment(ConvoyStore.self) private var store
    var body: some View { SheetPage(title: store.profiles[acct]?.at ?? "") { PersonDetail(acct: acct, fallback: nil) } }
}

/// One person: where they are if they're sharing, directions, and everything you can do.
struct PersonDetail: View {
    let acct: String
    let fallback: Profile?
    @Environment(ConvoyStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var blocking = false
    @State private var reporting = false
    @State private var removing = false

    private var position: SharedPosition? { store.shared.first { $0.owner == acct } }
    private var profile: Profile? { store.profiles[acct] ?? fallback }
    private var name: String { profile?.driverFirst ?? profile?.at ?? "them" }

    var body: some View {
        List {
            if let p = profile { Section { PersonLabel(acct: acct, profile: p) } }
            if let s = position { whereabouts(s) }
            connection
            Section {
                if store.people.contains(acct) { Button("Remove \(name)") { removing = true }.accessibilityIdentifier("remove") }
                Button("Report") { reporting = true }
                Button("Block", role: .destructive) { blocking = true }
            }
        }
        .confirmationDialog("Remove \(name)?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { store.perform("\(name) is removed") { try await $0.remove(acct) }; dismiss() }
        } message: {
            Text(position == nil ? "You won't see each other any more. Either of you can ask again."
                 : "\(name) won't see you any more. You still see \(name) until they stop sharing.")
        }
        .confirmationDialog("Block \(profile?.at ?? "")?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) { store.perform("Blocked") { try await $0.block(acct) }; dismiss() }
        } message: { Text("They can't add you or share with you. If you see each other now, that stops.") }
        .confirmationDialog("Report \(profile?.at ?? "")", isPresented: $reporting, titleVisibility: .visible) {
            ForEach([("Spam", "spam"), ("Harassment", "harassment"), ("Pretending to be someone", "impersonation"), ("Something else", "other")], id: \.1) { r in
                Button(r.0) { store.perform("Thanks. We'll look into it.") { try await $0.report(acct, reason: r.1) } }
            }
        }
    }

    @ViewBuilder private func whereabouts(_ s: SharedPosition) -> some View {
        let fresh = Freshness.of(s.ts, now: store.now)
        Section {
            if fresh != .offline {
                Map(position: .constant(.region(MKCoordinateRegion(center: s.coordinate, latitudinalMeters: 1200, longitudinalMeters: 1200))), interactionModes: []) {
                    Annotation("", coordinate: s.coordinate) { Badge(acct: acct, handle: profile?.handle, color: profile?.color, live: fresh == .live, size: 46) }
                }
                .frame(height: 170).listRowInsets(EdgeInsets()).accessibilityHidden(true)
            }
            LabeledContent("Position", value: "\(Freshness.text(s.ts, now: store.now)) · \(Format.sourceText(s.source))")
            if fresh != .offline, let d = store.distance(to: s) { LabeledContent("Distance", value: "\(Format.distance(d)) in a straight line") }
            if fresh != .offline {
                Button { openURL(Directions.url(lat: s.lat, lng: s.lng)) } label: { Label("Directions in Apple Maps", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                    .accessibilityIdentifier("directions")
            }
        }
    }

    @ViewBuilder private var connection: some View {
        if store.requests.contains(acct) {
            Section { RequestRow(acct: acct) } footer: { Text("If you approve, \(name) sees you while you're sharing.") }
        } else if store.waiting(acct) {
            Section { Text("Waiting for \(name) to say yes").text(.body) } footer: { Text("\(name) doesn't see you yet.") }
        } else if store.people.contains(acct) {
            Section { SeesYou(acct: acct) } footer: {
                if !store.isSharing { Text("You're not sharing, so \(name) doesn't see you now.") }
            }
        } else if let p = profile {
            Section { AddButton(acct: acct, handle: p.handle) } footer: { Text("\(name) is asked first. Once they say yes, you can see each other on the map.") }
        }
    }
}

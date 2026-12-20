import MapKit
import SwiftUI

/// Find people by @name or first name.
struct FindView: View {
    @Environment(ConvoyStore.self) private var store
    @State private var search: PeopleSearch?

    var body: some View {
        SheetPage(title: "Find people") {
            if let search { FindList(search: search) } else { Color.surface.onAppear { search = PeopleSearch(store: store) } }
        }
    }
}

private struct FindList: View {
    @Bindable var search: PeopleSearch
    @Environment(ConvoyStore.self) private var store
    @State private var shown = false

    var body: some View {
        List {
            Text("Following someone doesn't share your location. Sharing is always its own choice.")
                .text(.status).foregroundStyle(Color.inkMuted).listRowSeparator(.hidden)
            ForEach(search.results) { p in
                HStack {
                    NavigationLink(value: p.acct) {
                        PersonLabel(acct: p.acct, profile: store.profiles[p.acct] ?? Profile(handle: p.handle, driverFirst: p.driverFirst), note: relation(p))
                    }
                    Button(p.following ? "Following" : p.followsYou ? "Follow back" : "Follow") {
                        store.perform { try await $0.setFollowing(p.acct, !p.following) }
                    }
                    .buttonStyle(TonalButton()).accessibilityIdentifier("follow-\(p.handle)")
                }
            }
            if search.results.isEmpty {
                Text(search.loading ? "Searching…" : search.query.isEmpty ? "Search for someone you know by @name or first name." : "No one found")
                    .text(.body).foregroundStyle(Color.inkMuted)
            }
        }
        .listStyle(.plain)
        .searchable(text: $search.query, isPresented: $shown, placement: .navigationBarDrawer(displayMode: .always), prompt: "@name or first name")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationDestination(for: String.self) { acct in
            PersonDetail(acct: acct, fallback: search.results.first { $0.acct == acct }.map { Profile(handle: $0.handle, driverFirst: $0.driverFirst, followers: $0.followers) })
        }
        .onAppear { shown = true }
    }

    private func relation(_ p: Person) -> String? {
        p.connected ? "You follow each other" : p.followsYou ? "Follows you" : nil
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
    @Environment(LocationService.self) private var location
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var blocking = false
    @State private var reporting = false
    @State private var asking = false

    private var position: SharedPosition? { store.shared.first { $0.owner == acct } }
    private var profile: Profile? { store.profiles[acct] ?? fallback }

    var body: some View {
        List {
            if let p = profile {
                Section { PersonLabel(acct: acct, profile: p, note: "\(p.followers) \(p.followers == 1 ? "follower" : "followers")") }
            }
            if let s = position { whereabouts(s) }
            sharing
            Section {
                let on = store.following.contains(acct)
                Button(on ? "Unfollow" : store.followers.contains(acct) ? "Follow back" : "Follow") {
                    store.perform { try await $0.setFollowing(acct, !on) }
                }
                if store.followers.contains(acct) {
                    Button("Remove follower") { store.perform("Follower removed") { try await $0.removeFollower(acct) } }
                }
            }
            Section {
                Button("Report") { reporting = true }
                Button("Block", role: .destructive) { blocking = true }
            }
        }
        .confirmationDialog("Block \(profile?.at ?? "")?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) { store.perform("Blocked") { try await $0.block(acct) }; dismiss() }
        } message: { Text("They can't follow you or share with you. If you see each other now, that stops.") }
        .confirmationDialog("Report \(profile?.at ?? "")", isPresented: $reporting, titleVisibility: .visible) {
            ForEach([("Spam", "spam"), ("Harassment", "harassment"), ("Pretending to be someone", "impersonation"), ("Something else", "other")], id: \.1) { r in
                Button(r.0) { store.perform("Thanks. We'll look into it.") { try await $0.report(acct, reason: r.1) } }
            }
        }
        .sheet(isPresented: $asking) { LocationAsk { asking = false } }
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

    private var sharing: some View {
        let name = profile?.driverFirst ?? profile?.at ?? "them"
        return Section {
            if store.grants[acct] != nil {
                Text("Sees you").text(.body)
                Button("Stop sharing with \(name)", role: .destructive) { store.remember(acct, false); store.perform("\(name) no longer sees you") { try await $0.stopShare(acct) } }
            } else if store.invited[acct] != nil {
                Text("Waiting for \(name) to say yes").text(.body)
                Button("Take back", role: .destructive) { store.remember(acct, false); store.perform { try await $0.stopShare(acct) } }
            } else {
                Text("Doesn't see you").text(.body)
                Button("Share with \(name)", action: share).accessibilityIdentifier("share-with")
            }
        } footer: {
            if store.grants[acct] == nil, store.invited[acct] == nil, !store.connections.contains(acct), position == nil {
                Text("You don't follow each other, so \(name) is asked first and sees you only after saying yes.")
            }
        }
    }

    private func share() {
        guard location.allowed else { asking = true; return }
        store.remember(acct, true)
        store.perform { s in s.say(try await s.startShare([acct])) }
    }
}

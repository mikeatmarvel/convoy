import SwiftUI

/// Who and for how long. Nothing is shared until Start is tapped.
struct ShareView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ShareScope.drive
    @State private var chosen: Set<String> = []
    @State private var busy = false

    private var people: [(String, Profile)] {
        store.connections.union(store.shared.map(\.owner)).subtracting(store.blocked)
            .compactMap { a in store.profiles[a].map { (a, $0) } }.sorted { $0.1.handle < $1.1.handle }
    }

    var body: some View {
        SheetPage(title: "Share my location") {
            List {
                Section {
                    Picker("For", selection: $scope) { ForEach(ShareScope.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).listRowSeparator(.hidden)
                } header: { Text("For") } footer: {
                    Text(scope == .hour ? "Stops after 1 hour. You can add time or stop sooner." : "Keeps going until you stop. It also ends after 10 minutes without your location, or 12 hours at most.")
                }
                Section {
                    if people.isEmpty {
                        Text("No one to share with yet. Find someone by @name and invite them.").text(.body).foregroundStyle(Color.inkMuted)
                    }
                    ForEach(people, id: \.0) { acct, p in
                        Toggle(isOn: Binding(get: { chosen.contains(acct) }, set: { if $0 { chosen.insert(acct) } else { chosen.remove(acct) } })) {
                            PersonLabel(acct: acct, profile: p)
                        }
                        .tint(.brand)
                    }
                } header: { Text("With") } footer: { Text("Only the people switched on see you, and only while this share lasts.") }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: start) {
                    if busy { ProgressView().tint(Color.onBrand) } else { Text(chosen.isEmpty ? "Choose at least one person" : "Share with \(chosen.count)") }
                }
                .buttonStyle(PrimaryButton()).disabled(chosen.isEmpty || busy).padding(16).background(.bar)
                .accessibilityIdentifier("start-share")
            }
        }
        .onAppear { chosen = Set(store.audience) }
    }

    private func start() {
        busy = true
        Task {
            defer { busy = false }
            do {
                store.say(Reason.answer(try await store.startShare(Array(chosen), scope: scope)))
                dismiss()
            } catch {
                dismiss()
                store.say(Reason.answer(ShareAnswer(action: .start, error: (error as? CallFailed)?.reason ?? "failed")), error: true)
            }
        }
    }
}

/// Everyone who can see you now, with a way to stop each one.
struct SharingWithView: View {
    @Environment(ConvoyStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetPage(title: "Sharing with \(store.grants.count)") {
            List {
                if !store.isSharing { Text("You're not sharing your location.").text(.body) }
                if !store.grants.isEmpty { section("Can see you", store.grants, waiting: false) }
                if !store.invited.isEmpty { section("Waiting for an answer", store.invited, waiting: true) }
                if store.isSharing {
                    Section {
                        if store.hasHourShare { Button("Add 1 hour") { store.perform("Added 1 hour") { try await $0.extendShare() } } }
                        Button("Stop all sharing", role: .destructive) { store.requestStop(); dismiss() }
                    }
                }
            }
        }
    }

    private func section(_ title: String, _ grants: [String: Grant], waiting: Bool) -> some View {
        Section(title) {
            ForEach(grants.values.sorted { $0.viewer < $1.viewer }, id: \.viewer) { g in
                HStack {
                    if let p = store.profiles[g.viewer] {
                        PersonLabel(acct: g.viewer, profile: p, note: waiting ? "Sees nothing yet" : g.scope == .hour ? "Until \(Format.time(g.expiresAt))" : "This drive")
                    }
                    Spacer()
                    Button("Stop") { store.perform { try await $0.stopShare(g.viewer) } }.buttonStyle(TonalButton(danger: true))
                }
            }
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

/// Says what's shared, with whom and how to stop, before iOS asks.
struct LocationConsentView: View {
    @Environment(LocationService.self) private var location
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(location.refused ? "Location is off" : "Share where you are?").text(.titleLg).foregroundStyle(Color.ink)
            point("person.2.fill", "Only people you choose", "Nobody else sees your location, and following someone never shares it.")
            point("clock.fill", "Only while you share", "It ends when you stop, when the time is up, or after 12 hours at most.")
            point("iphone", "Keeps going in the background", "A share you started continues with the phone locked. iOS shows the blue location indicator the whole time.")
            Spacer(minLength: 0)
            if location.refused {
                Text("Turn on location for Convoy in Settings to share.").text(.status).foregroundStyle(Color.inkMuted)
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(PrimaryButton())
            } else {
                Button("Continue") { location.askPermission() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("allow-location")
            }
            Button("Not now") { dismiss() }.buttonStyle(TonalButton()).frame(maxWidth: .infinity)
        }
        .padding(24).padding(.top, 12)
        .background(Color.surface)
        .presentationDetents([.large])
        .onChange(of: location.authorization) { _, _ in dismiss() }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.brand).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).text(.title).foregroundStyle(Color.ink)
                Text(text).text(.body).foregroundStyle(Color.inkMuted)
            }
        }
    }
}

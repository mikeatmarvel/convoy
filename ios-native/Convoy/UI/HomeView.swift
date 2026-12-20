import MapKit
import SwiftUI

/// The map is the product: everyone sharing with you, and you, with the list on a panel over it.
struct HomeView: View {
    enum Sheet: Identifiable {
        case find, settings, share, sharingWith, secure, location
        case person(String)
        var id: String { if case .person(let a) = self { return a } else { return "\(self)" } }
    }

    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var camera: MapCameraPosition = .automatic
    @State private var framed = false
    @State private var sheet: Sheet?
    @State private var tall = false
    /// How tall the panel's content is: the panel never takes more of the map than it needs.
    @State private var content: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    /// What to do once location is allowed: the share that was tapped.
    @State private var afterPermission = false

    var body: some View {
        GeometryReader { geo in
            // An invite's buttons should show without scrolling.
            let most = geo.size.height * (tall ? 0.78 : typeSize.isAccessibilitySize ? 0.42 : store.invites.isEmpty ? 0.28 : 0.36)
            let panel = min(most, PeoplePanel.handle + content + geo.safeAreaInsets.bottom)
            ZStack(alignment: .bottom) {
                map(bottomInset: panel)
                PeoplePanel(sheet: $sheet, tall: $tall, content: $content, bottom: geo.safeAreaInsets.bottom, share: share, focus: focus)
                    .frame(height: panel)
                mapButtons.padding(.trailing, 12).padding(.bottom, panel + 12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .overlay(alignment: .top) { header }
        }
        .ignoresSafeArea(edges: .bottom)
        .animation(.snappy, value: tall)
        .animation(.snappy, value: content)
        .sheet(item: $sheet) { s in
            switch s {
            case .find: FindView()
            case .settings: SettingsView()
            case .share: ShareView()
            case .sharingWith: SharingWithView()
            case .secure: SecureView()
            case .location: LocationConsentView().onDisappear { if location.allowed, afterPermission { sheet = .share }; afterPermission = false }
            case .person(let acct): PersonView(acct: acct)
            }
        }
        .onChange(of: store.visible.map(\.owner).sorted()) { _, _ in if !framed { fit() } }
        .onChange(of: store.localFix != nil, initial: true) { _, has in if has, !framed { fit() } }
    }

    // MARK: Map

    private func map(bottomInset: CGFloat) -> some View {
        Map(position: $camera) {
            if let me = store.localFix {
                Annotation("Me", coordinate: me.coordinate) {
                    MyPin(hex: PinPalette.hex(acct: store.account.acct ?? "", chosen: store.profile?.color))
                }.annotationTitles(.hidden)
            }
            ForEach(store.visible) { s in
                let p = store.profiles[s.owner]
                Annotation(p?.driverFirst ?? p?.at ?? "", coordinate: s.coordinate) {
                    Button { sheet = .person(s.owner) } label: {
                        Badge(acct: s.owner, handle: p?.handle, color: p?.color, live: Freshness.of(s.ts, now: store.now) == .live, size: 46)
                    }
                    .accessibilityLabel("\(store.title(s.owner, first: s.driverFirst)), \(Freshness.text(s.ts, now: store.now))")
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls { }
        .safeAreaPadding(.bottom, bottomInset)
        .safeAreaPadding(.top, 64)
    }

    private var header: some View {
        HStack(spacing: 10) {
            roundButton("gearshape.fill", "Settings") { sheet = .settings }
            Spacer(minLength: 0)
            Text([store.profile?.at, store.profile?.driverFirst].compactMap { $0 }.joined(separator: " · "))
                .text(.label).foregroundStyle(Color.ink).lineLimit(1)
                .padding(.horizontal, 16).frame(height: 48)
                .floating(Capsule())
                .accessibilityIdentifier("me")
            Spacer(minLength: 0)
            roundButton("magnifyingglass", "Find people") { sheet = .find }
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private var mapButtons: some View {
        VStack(spacing: 10) {
            if store.localFix != nil { roundButton("location.fill", "Show where I am") { focusMe() } }
            roundButton("arrow.up.left.and.arrow.down.right", "Show everyone") { fit() }
        }
    }

    private func roundButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ink).frame(width: 48, height: 48)
        }
        .floating(Circle()).accessibilityLabel(label)
    }

    private func focusMe() {
        guard let c = store.localFix?.coordinate else { return }
        withAnimation { camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 900, longitudinalMeters: 900)) }
    }

    private func focus(_ s: SharedPosition) {
        tall = false
        withAnimation { camera = .region(MKCoordinateRegion(center: s.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500)) }
    }

    private func fit() {
        let points = store.visible.map(\.coordinate) + [store.localFix?.coordinate].compactMap { $0 }
        guard !points.isEmpty else { return }
        // Your own position usually arrives first: keep framing until someone else is on the map.
        framed = !store.visible.isEmpty
        var rect = points.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint($1), size: .init(width: 0, height: 0))) }
        let pad = max(rect.width, rect.height, 4000) * 0.25
        rect = rect.insetBy(dx: -pad, dy: -pad)
        withAnimation { camera = .rect(rect) }
    }

    /// Share: ask for location first, in context, the moment sharing needs it.
    private func share() {
        if location.allowed { sheet = .share } else { afterPermission = true; sheet = .location }
    }
}

/// Takes its color as a value: MapKit doesn't pass the environment's objects to annotations.
private struct MyPin: View {
    let hex: String
    @Environment(\.displayScale) private var scale

    var body: some View {
        Image(uiImage: PinImage.render(.me, hex: hex, live: true, size: 46, scale: scale))
            .accessibilityLabel("Me")
    }
}

/// Who can see you and how to stop, then the people sharing with you.
private struct PeoplePanel: View {
    @Binding var sheet: HomeView.Sheet?
    static let handle: CGFloat = 28
    @Binding var tall: Bool
    @Binding var content: CGFloat
    let bottom: CGFloat
    let share: () -> Void
    let focus: (SharedPosition) -> Void
    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location

    var body: some View {
        VStack(spacing: 0) {
            Button { tall.toggle() } label: {
                Capsule().fill(Color.hairline).frame(width: 40, height: 5).frame(maxWidth: .infinity).frame(height: Self.handle).contentShape(Rectangle())
            }
            .accessibilityLabel(tall ? "Show more map" : "Show more of the list")
            .simultaneousGesture(DragGesture(minimumDistance: 10).onEnded { tall = $0.translation.height < 0 })

            ScrollView {
                VStack(spacing: 12) {
                    if !store.online { offline }
                    if store.security?.secured == false { secureRow }
                    sharingCard
                    ForEach(store.invites) { InviteCard(invite: $0) }
                    people
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { content = $0 }
            }
            .contentMargins(.bottom, bottom, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.surface, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .shadow(color: .black.opacity(0.16), radius: 12, y: -2)
    }

    private var offline: some View {
        banner("wifi.slash", store.connection == .noNetwork ? "No internet" : "Can't reach Convoy",
               "Positions update when you're back online", .pausedBg, .ink)
    }

    private var secureRow: some View {
        Button { sheet = .secure } label: {
            banner("lock.open.fill", "Secure \(store.profile?.at ?? "your @name")", SecureView.timeText(store), .pausedBg, .danger)
        }
        .buttonStyle(.plain).accessibilityIdentifier("secure")
    }

    private func banner(_ symbol: String, _ title: String, _ text: String, _ bg: Color, _ tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).text(.title).foregroundStyle(Color.ink)
                Text(text).text(.status).foregroundStyle(Color.ink.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
        .padding(14).background(bg, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var sharingCard: some View {
        if store.sharingShown || store.pending != nil {
            VStack(alignment: .leading, spacing: 12) {
                // Side by side to leave room for the map; stacked when large text doesn't fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { sharingStatus.lineLimit(1); Spacer(minLength: 0); stop }
                    VStack(alignment: .leading, spacing: 12) { sharingStatus; stop }
                }
                if location.refused || (!location.allowed && store.isPublisher) {
                    Text("Location is off, so people can't see where you are.").text(.status).foregroundStyle(Color.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
        } else {
            Button(action: share) { Label("Share my location", systemImage: "location.fill") }
                .buttonStyle(PrimaryButton()).accessibilityIdentifier("share")
        }
    }

    private var sharingStatus: some View {
        Button { sheet = .sharingWith } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).text(.title).foregroundStyle(Color.ink)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.inkMuted)
                }
                if let s = store.shareStatus, store.pending == nil { Text(s).text(.status).foregroundStyle(Color.inkMuted) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(store.pending != nil).accessibilityIdentifier("sharing-with")
    }

    private var stop: some View {
        Button("Stop sharing") { store.requestStop() }
            .buttonStyle(PrimaryButton(danger: true, compact: true)).disabled(store.pending != nil).accessibilityIdentifier("stop")
    }

    private var title: String {
        switch store.pending?.action {
        case .start: return store.online ? "Starting to share…" : "Will share when connected"
        case .stop: return store.online ? "Stopping…" : "Will stop when connected"
        case nil: return store.grants.isEmpty ? "Invite sent" : "Sharing with \(store.grants.count)"
        }
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sharing with you").text(.label).foregroundStyle(Color.inkMuted).padding(.top, 8).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            if store.shared.isEmpty {
                // "Find people" is always at the top of the map.
                Text("Nobody is sharing with you right now.").text(.body).foregroundStyle(Color.ink).padding(.bottom, 8)
            }
            ForEach(store.shared) { s in
                SharerRow(position: s, open: { sheet = .person(s.owner) }, locate: { focus(s) })
                if s.id != store.shared.last?.id { Divider().overlay(Color.hairline).padding(.leading, 60) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SharerRow: View {
    let position: SharedPosition
    let open: () -> Void
    let locate: () -> Void
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        let p = store.profiles[position.owner]
        let fresh = Freshness.of(position.ts, now: store.now)
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Badge(acct: position.owner, handle: p?.handle, color: p?.color, live: fresh == .live, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.title(position.owner, first: position.driverFirst)).text(.title).foregroundStyle(Color.ink).lineLimit(1)
                        Text("\(Freshness.text(position.ts, now: store.now)) · \(Format.sourceText(position.source))")
                            .text(.status).foregroundStyle(fresh == .live ? Color.success : Color.inkMuted)
                    }
                    Spacer(minLength: 0)
                    if fresh != .offline, let d = store.distance(to: position) {
                        Text(Format.distance(d)).text(.label).foregroundStyle(Color.ink)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if fresh != .offline {
                Button(action: locate) { Image(systemName: "scope").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 48) }
                    .accessibilityLabel("Show on map")
            }
        }
        .frame(minHeight: 64)
        .accessibilityIdentifier("sharer-\(p?.handle ?? "")")
    }
}

private struct InviteCard: View {
    let invite: Invite
    @Environment(ConvoyStore.self) private var store
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(store.profiles[invite.owner]?.at ?? "Someone") wants to share their location").text(.title).foregroundStyle(Color.ink)
            Text("See where they are \(invite.scope == .hour ? "for 1 hour" : "for this drive"). You don't share yours unless you choose.")
                .text(.status).foregroundStyle(Color.inkMuted)
            HStack {
                Button("Accept") { answer("You can see them now") { try await $0.acceptInvite(invite.owner) } }.buttonStyle(TonalButton())
                Button("Decline") { answer(nil) { try await $0.declineInvite(invite.owner) } }.buttonStyle(TonalButton(danger: true))
            }
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
    }

    private func answer(_ done: String?, _ work: @escaping (ConvoyStore) async throws -> Void) {
        busy = true
        store.perform(done) { s in
            defer { busy = false }
            try await work(s)
        }
    }
}

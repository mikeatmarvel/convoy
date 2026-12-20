import MapKit
import SwiftUI

/// The map is the product: everyone sharing with you, and you, with the list on a panel over it.
struct HomeView: View {
    enum Sheet: Identifiable {
        case find, settings, share, secure, location, keepsGoing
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
    @State private var afterPermission: (() -> Void)?
    @AppStorage("explainedKeepsGoing") private var explainedKeepsGoing = false

    var body: some View {
        GeometryReader { geo in
            // Folded, the panel is one line, plus anything that needs an answer.
            let most = geo.size.height * (tall ? 0.78 : typeSize.isAccessibilitySize ? 0.42 : 0.36)
            let panel = min(most, PeoplePanel.handle + content + geo.safeAreaInsets.bottom)
            ZStack(alignment: .bottom) {
                map(bottomInset: panel)
                PeoplePanel(sheet: $sheet, tall: $tall, content: $content, bottom: geo.safeAreaInsets.bottom, shareBack: shareBack, focus: focus)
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
            case .secure: SheetPage(title: "") { KeepNameView { sheet = nil } }
            case .location: LocationAsk { sheet = nil }.onDisappear { if location.allowed { afterPermission?() }; afterPermission = nil }
            case .keepsGoing: KeepsGoingView()
            case .person(let acct): PersonView(acct: acct)
            }
        }
        .onChange(of: store.visible.map(\.owner).sorted()) { _, _ in if !framed { fit() } }
        .onChange(of: sheet == nil && store.isPublisher) { _, on in
            if on, !explainedKeepsGoing { explainedKeepsGoing = true; sheet = .keepsGoing }
        }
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
            Button(action: choose) {
                VStack(spacing: 0) {
                    Text([store.profile?.at, store.profile?.driverFirst].compactMap { $0 }.joined(separator: " · "))
                        .text(.label).foregroundStyle(Color.ink)
                    Text(status).text(.status).foregroundStyle(store.sharingShown ? Color.success : Color.inkMuted)
                }
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal, 18).frame(height: 52)
                .floating(Capsule())
            }
            .buttonStyle(.plain).accessibilityHint("Shows who can see you").accessibilityIdentifier("me")
            Spacer(minLength: 0)
            roundButton("magnifyingglass", "Find people") { sheet = .find }
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private var mapButtons: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if store.localFix != nil { roundButton("location.fill", "Show where I am") { focusMe() } }
            roundButton("arrow.up.left.and.arrow.down.right", "Show everyone") { fit() }
            ShareControl(share: share, choose: choose)
        }
    }

    private var status: String {
        switch store.pending?.action {
        case .start: return store.online ? "Starting to share…" : "Will share when connected"
        case .stop: return store.online ? "Stopping…" : "Will stop when connected"
        case nil: break
        }
        guard store.isSharing else { return "Not sharing" }
        return store.grants.isEmpty ? store.waitingText : "Sharing with \(store.grants.count == 1 ? store.names(store.grants.keys) : "\(store.grants.count)")"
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

    /// One tap shares again with the same people. The first time, or when someone new would be
    /// included, it asks who. Location comes first, the moment sharing needs it.
    private func share() {
        withLocation { if store.canShareAgain { store.requestShare() } else { sheet = .share } }
    }

    private func choose() { if store.sharingShown { sheet = .share } else { withLocation { sheet = .share } } }

    private func shareBack(_ acct: String) {
        withLocation { store.remember(acct, true); store.perform { s in s.say(try await s.startShare([acct])) } }
    }

    private func withLocation(_ then: @escaping () -> Void) {
        if location.allowed { then() } else { afterPermission = then; sheet = .location }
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

/// Share or stop in one tap, as in the car: the icon is what a tap does. While sharing, the number
/// beside it is how many people see you, and opens the list of them.
private struct ShareControl: View {
    let share: () -> Void
    let choose: () -> Void
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        let on = store.sharingShown
        HStack(spacing: 0) {
            if on, store.pending == nil {
                Button(action: choose) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2.fill").font(.system(size: 15, weight: .semibold))
                        Text("\(store.grants.count)").text(.title).monospacedDigit()
                    }
                    .foregroundStyle(Color.ink).padding(.leading, 18).padding(.trailing, 12).frame(minHeight: 64).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.grants.isEmpty ? store.waitingText : "\(store.names(store.grants.keys)) can see you")
                .accessibilityIdentifier("sharing-with")
            }
            Button { if on { store.requestStop() } else { share() } } label: {
                Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: 22, weight: .bold))
                    .foregroundStyle(on ? Color(light: "#FFFFFF", dark: "#121417") : Color.onBrand)
                    .frame(width: 56, height: 56).background(on ? Color.danger : Color.brand, in: Circle())
                    .opacity(store.pending == nil ? 1 : 0.6)
                    .padding(4)
            }
            .buttonStyle(.plain).disabled(store.pending != nil)
            .accessibilityLabel(on ? "Stop sharing" : "Share").accessibilityIdentifier(on ? "stop" : "share")
        }
        .floating(Capsule())
        .animation(.snappy, value: on)
    }
}

/// Anything that needs an answer, then the people sharing with you, folded to one line until opened.
private struct PeoplePanel: View {
    @Binding var sheet: HomeView.Sheet?
    static let handle: CGFloat = 28
    @Binding var tall: Bool
    @Binding var content: CGFloat
    let bottom: CGFloat
    let shareBack: (String) -> Void
    let focus: (SharedPosition) -> Void
    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    /// Someone whose share was just accepted here, and who doesn't see you.
    @State private var accepted: String?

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
                    if location.refused || (!location.allowed && store.isPublisher) { locationOff }
                    ForEach(store.invites) { i in InviteCard(invite: i) { accepted = i.owner } }
                    if let accepted, store.grants[accepted] == nil, store.invited[accepted] == nil { shareBackCard(accepted) }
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
            banner("person.crop.circle.badge.checkmark", "Keep \(store.profile?.at ?? "your @name") yours", keepText, .pausedBg, .ink)
        }
        .buttonStyle(.plain).accessibilityIdentifier("secure")
    }

    /// Says how long the name is held, because after that it really is free for others.
    private var keepText: String {
        guard let by = store.security?.secureBy else { return "Add your number. We hold the name while you share." }
        return "Add your number. We hold the name for \((max(0, by - store.now) + 59_999) / 60_000) more min."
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

    private var locationOff: some View {
        Button { sheet = .location } label: {
            banner("location.slash.fill", "Convoy can't use your location", "Nobody sees where you are.", .pausedBg, .danger)
        }
        .buttonStyle(.plain)
    }

    private func shareBackCard(_ acct: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Want \(store.name(acct)) to see you too?").text(.title).foregroundStyle(Color.ink)
            HStack {
                Button("Share back") { accepted = nil; shareBack(acct) }.buttonStyle(TonalButton()).accessibilityIdentifier("share-back")
                Button("Not now") { accepted = nil }.buttonStyle(TonalButton())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
    }

    private var nobody: some View { Text("No one is sharing with you yet.").text(.body).foregroundStyle(Color.ink) }
    private var find: some View {
        Button("Find people") { sheet = .find }.buttonStyle(TonalButton()).accessibilityIdentifier("find-people")
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.shared.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { nobody.lineLimit(1); Spacer(minLength: 0); find }
                    VStack(alignment: .leading, spacing: 8) { nobody; find }
                }
            } else {
                Button { tall.toggle() } label: {
                    HStack(spacing: 8) {
                        Text("\(store.shared.count) sharing with you").text(.title).foregroundStyle(Color.ink)
                        Spacer(minLength: 0)
                        Image(systemName: tall ? "chevron.down" : "chevron.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.inkMuted)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(tall ? "Folds the list" : "Opens the list").accessibilityIdentifier("people")
            }
            if tall {
                ForEach(store.shared) { s in
                    SharerRow(position: s, open: { sheet = .person(s.owner) }, locate: { focus(s) })
                    if s.id != store.shared.last?.id { Divider().overlay(Color.hairline).padding(.leading, 60) }
                }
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
    let accepted: () -> Void
    @Environment(ConvoyStore.self) private var store
    @State private var busy = false

    var body: some View {
        let name = store.name(invite.owner)
        VStack(alignment: .leading, spacing: 10) {
            Text("\(store.title(invite.owner)) wants to share where they are with you").text(.title).foregroundStyle(Color.ink)
            Text("They won't see you.").text(.status).foregroundStyle(Color.inkMuted)
            HStack {
                Button("See \(name)") { answer { try await $0.acceptInvite(invite.owner); accepted() } }.buttonStyle(TonalButton()).accessibilityIdentifier("accept")
                Button("No thanks") { answer { try await $0.declineInvite(invite.owner) } }.buttonStyle(TonalButton(danger: true))
            }
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
    }

    private func answer(_ work: @escaping (ConvoyStore) async throws -> Void) {
        busy = true
        store.perform { s in
            defer { busy = false }
            try await work(s)
        }
    }
}

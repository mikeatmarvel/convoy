import MapKit
import SwiftUI

/// The map is the product, edge to edge. Over it: settings, one line when something needs you, and
/// at the bottom where you are, Share, and + for people.
struct HomeView: View {
    enum Sheet: Identifiable {
        case people, requests, choose, settings, secure, location, keepsGoing
        case person(String), shareBack(String)
        var id: String { if case .person(let a) = self { return a } else { return "\(self)" } }
    }

    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(RequestAlerts.self) private var alerts
    @State private var camera: MapCameraPosition = .automatic
    @State private var framed = false
    /// The map shows this phone up close; the button next goes back to everyone.
    @State private var close = false
    @State private var sheet: Sheet?
    /// What to do once location is allowed: the share that was tapped.
    @State private var afterPermission: (() -> Void)?
    /// Sharing to start once the sheet that led to it is gone.
    @State private var afterSheet: (() -> Void)?
    @AppStorage("explainedKeepsGoing") private var explainedKeepsGoing = false

    var body: some View {
        map
            .overlay(alignment: .top) { top }
            .overlay(alignment: .bottom) { controls }
            .sheet(item: $sheet, onDismiss: { let next = afterSheet; afterSheet = nil; next?() }) { s in
                switch s {
                case .people: PeopleView()
                case .requests: PeopleView(searchesWhenEmpty: false)
                case .choose: PeopleView(start: { afterSheet = share })
                case .settings: SettingsView()
                case .secure: SheetPage(title: "") { KeepNameView { sheet = nil } }
                case .location: LocationAsk { sheet = nil }.onDisappear { if location.allowed { afterPermission?() }; afterPermission = nil }
                case .keepsGoing: KeepsGoingView()
                case .person(let acct): PersonView(acct: acct)
                case .shareBack(let acct): ShareBackAsk(acct: acct) { afterSheet = { withLocation { store.perform { try await $0.shareBack(acct) } } } }
                }
            }
            .onChange(of: store.visible.map(\.owner).sorted()) { old, new in
                // Never moves a map that's being looked at; someone just approved behind a sheet is brought into view.
                if !framed || (sheet != nil && !Set(new).isSubset(of: old)) { fit() }
            }
            .onChange(of: sheet == nil && store.isPublisher) { _, on in
                if on, !explainedKeepsGoing { explainedKeepsGoing = true; sheet = .keepsGoing }
            }
            .onChange(of: alerts.openRequests, initial: true) { _, open in
                if open { alerts.openRequests = false; sheet = .requests }
            }
            .onChange(of: alerts.openShareBack, initial: true) { _, acct in
                if let acct { alerts.openShareBack = nil; sheet = .shareBack(acct) }
            }
            .onChange(of: store.localFix != nil, initial: true) { _, has in if has, !framed { fit() } }
    }

    // MARK: Map

    private var map: some View {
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
        .safeAreaPadding(.bottom, 76)
        .safeAreaPadding(.top, 64)
    }

    // MARK: Over the map

    private var top: some View {
        HStack(spacing: 10) {
            roundButton("gearshape.fill", "Settings") { sheet = .settings }
            Spacer(minLength: 0)
            if let a = alert {
                Button { if let s = a.opens { sheet = s } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: a.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(a.tint)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(a.title).text(.label).foregroundStyle(Color.ink)
                            if let d = a.detail { Text(d).text(.status).foregroundStyle(Color.inkMuted) }
                        }
                        if a.opens != nil { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkMuted) }
                    }
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.horizontal, 16).frame(height: 52)
                    .floating(Capsule())
                }
                .buttonStyle(.plain).disabled(a.opens == nil).accessibilityIdentifier("alert")
                Spacer(minLength: 0)
                Color.clear.frame(width: 1, height: 48)
            }
        }
        .padding(.horizontal, 12).padding(.top, 4)
        .animation(.snappy, value: alert?.title)
    }

    private struct Alert { let symbol: String, title: String; var detail: String?; var tint = Color.ink; var opens: Sheet? }

    /// The one thing that matters most right now, or nothing at all.
    private var alert: Alert? {
        if !store.online {
            return Alert(symbol: "wifi.slash", title: store.connection == .noNetwork ? "No internet" : "Can't reach Convoy", detail: "Positions update when you're back")
        }
        if location.refused || (!location.allowed && store.isPublisher) {
            return Alert(symbol: "location.slash.fill", title: "Location is off", detail: "Nobody sees where you are", tint: .danger, opens: .location)
        }
        if let first = store.requests.first {
            let n = store.requests.count
            return Alert(symbol: "person.fill.questionmark", title: n == 1 ? "\(store.name(first)) wants to connect" : "\(n) people want to connect", tint: .brand, opens: .people)
        }
        if let first = store.askBack.first {
            return Alert(symbol: "person.2.fill", title: "\(store.name(first)) is sharing with you", detail: "Share back?", tint: .brand, opens: .shareBack(first))
        }
        if store.security?.secured == false { return Alert(symbol: "checkmark.seal", title: "Keep \(store.profile?.at ?? "your @name") yours", detail: keepText, opens: .secure) }
        return nil
    }

    /// Says how long the name is held, because after that it really is free for others.
    private var keepText: String {
        guard let by = store.security?.secureBy else { return "Add your number" }
        return "Held for \((max(0, by - store.now) + 59_999) / 60_000) more min"
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if store.localFix != nil, !close || store.visible.isEmpty {
                roundButton("location.fill", "Show where I am", size: 56) { focusMe() }
            } else {
                roundButton("arrow.up.left.and.arrow.down.right", "Show everyone", size: 56) { fit() }
            }
            Spacer(minLength: 0)
            ShareButton(share: share)
            Spacer(minLength: 0)
            roundButton("plus", "People", size: 56) { sheet = .people }
                .accessibilityValue(store.requests.isEmpty ? "" : "\(store.requests.count) waiting for your answer")
                .accessibilityIdentifier("people")
                .overlay(alignment: .topTrailing) {
                    if !store.requests.isEmpty {
                        Text("\(store.requests.count)").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.onBrand)
                            .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22).background(Color.brand, in: Capsule())
                            .overlay(Capsule().stroke(Color.surface, lineWidth: 2)).offset(x: 4, y: -4)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    private func roundButton(_ symbol: String, _ label: String, size: CGFloat = 48, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ink).frame(width: size, height: size)
        }
        .floating(Circle()).accessibilityLabel(label)
    }

    private func focusMe() {
        guard let c = store.localFix?.coordinate else { return }
        close = true
        withAnimation { camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 900, longitudinalMeters: 900)) }
    }

    private func fit() {
        let points = store.visible.map(\.coordinate) + [store.localFix?.coordinate].compactMap { $0 }
        guard !points.isEmpty else { return }
        // Your own position usually arrives first: keep framing until someone else is on the map.
        framed = !store.visible.isEmpty
        close = false
        var rect = points.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint($1), size: .init(width: 0, height: 0))) }
        let pad = max(rect.width, rect.height, 30_000) * 0.25
        rect = rect.insetBy(dx: -pad, dy: -pad)
        withAnimation { camera = .rect(rect) }
    }

    /// One tap shares with everyone switched on. With nobody switched on it opens People, and
    /// choosing there leads on to sharing. Location is asked for the moment sharing needs it.
    private func share() {
        if store.audience.isEmpty { sheet = .choose } else { withLocation { store.requestShare() } }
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

/// Share or pause in one tap. The icon is what a tap does, the words are how things are now.
private struct ShareButton: View {
    let share: () -> Void
    @Environment(ConvoyStore.self) private var store

    var body: some View {
        let on = store.sharingShown
        Button { if on { store.requestStop() } else { share() } } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "pause.fill" : "play.fill").font(.system(size: 22, weight: .bold)).contentTransition(.symbolEffect(.replace))
                ViewThatFits(in: .horizontal) {
                    Text(words).text(.title).lineLimit(1)
                    if store.isSharing, store.pending == nil, !store.grants.isEmpty {
                        Label("\(store.grants.count)", systemImage: "person.2.fill").text(.title).lineLimit(1) // the largest text
                    }
                    Text(words).text(.title).lineLimit(1).minimumScaleFactor(0.4)
                }
            }
            .foregroundStyle(on ? Color(light: "#FFFFFF", dark: "#121417") : Color.onBrand)
            .padding(.horizontal, 24).frame(height: 60)
            .background(on ? Color.success : Color.brand, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .opacity(store.pending == nil ? 1 : 0.7)
        }
        .buttonStyle(.plain).disabled(store.pending != nil)
        .animation(.snappy, value: on)
        .sensoryFeedback(.impact, trigger: on)
        .accessibilityLabel(on ? "Pause sharing" : "Share")
        .accessibilityValue(!on ? "Nobody can see you" : store.grants.isEmpty ? store.waitingText : "\(store.names(store.grants.keys)) can see you")
        .accessibilityIdentifier(on ? "pause" : "share")
    }

    private var words: String {
        switch store.pending?.action {
        case .start: return store.online ? "Starting…" : "Shares when connected"
        case .stop: return store.online ? "Pausing…" : "Pauses when connected"
        case nil: break
        }
        guard store.isSharing else { return "Share" }
        return store.grants.isEmpty ? store.waitingText : "Sharing with \(store.grants.count)"
    }
}

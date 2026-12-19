import CoreLocation
import Foundation

/// Everything CarPlay shows, as plain values built from the shared store. No CarPlay types here,
/// so what the driver sees is unit-tested without a car.
///
/// Apple's rules for driving task apps shape it (CarPlay Developer Guide, October 2026): only
/// Apple's templates, nothing about setup or settings, no asking the driver to pick up the iPhone,
/// list data refreshed at most every 10 seconds and points of interest at most every 60.
struct CarPlayModel: Equatable {
    static let listRefresh: TimeInterval = 10
    static let mapRefresh: TimeInterval = 60
    static let maxPins = 12

    struct Share: Equatable {
        enum State: Equatable { case off, starting, stopping, on }
        var state: State
        var title: String
        var detail: String
        var canStart: Bool
        var canExtend: Bool
    }

    struct InviteRow: Equatable {
        let owner: String
        let title: String
        let detail: String
    }

    struct PersonRow: Equatable {
        let acct: String
        let title: String
        let initials: String
        let hex: String
        let live: Bool
        let onMap: Bool
        let freshness: String
        let source: String
        let distance: String?
        let meters: CLLocationDistance?
        let lat: Double
        let lng: Double
        let until: String
        let seesMe: Bool

        var detail: String { [distance, freshness].compactMap { $0 }.joined(separator: " · ") }
    }

    /// A row that only informs: loading, no @name yet, no connection, location off.
    var message: Message?
    var share: Share?
    var invites: [InviteRow] = []
    var people: [PersonRow] = []

    struct Message: Equatable {
        let title: String
        let detail: String
    }

    /// The people with a position recent enough for the map, nearest first.
    var pins: [PersonRow] {
        Array(people.filter(\.onMap).sorted { ($0.meters ?? .infinity) < ($1.meters ?? .infinity) }.prefix(Self.maxPins))
    }

    /// What changes because something happened (someone started sharing, a tap was answered) and is
    /// shown at once. Distances, ages and countdowns are left out: those wait for the next refresh.
    var events: [String] {
        [message.map { $0.title } ?? "", share.map { "\($0.state)\($0.canStart)\($0.canExtend)" } ?? ""]
            + invites.map { "i\($0.owner)" } + people.map { "p\($0.acct)\($0.title)\($0.seesMe)\($0.onMap)" }.sorted()
    }

    var pinEvents: [String] { pins.map { "\($0.acct)\($0.title)\($0.hex)" }.sorted() }

    @MainActor
    static func build(_ store: ConvoyStore, locationAllowed: Bool) -> CarPlayModel {
        var m = CarPlayModel()
        switch store.account {
        case .loading:
            m.message = Message(title: "Connecting to Convoy…", detail: "")
            return m
        case .none:
            m.message = Message(title: "Convoy isn't set up yet", detail: "Choose an @name before your next drive")
            return m
        case .ready:
            break
        }
        switch store.connection {
        case .online: break
        case .noNetwork: m.message = Message(title: "No internet", detail: "Positions update when you're back online")
        case .serverUnreachable: m.message = Message(title: "Can't reach Convoy", detail: "Trying again")
        }
        if m.message == nil, !locationAllowed {
            m.message = Message(title: "Location is off for Convoy", detail: "You can see others but can't share this drive")
        }
        m.share = share(store, locationAllowed: locationAllowed)
        m.invites = store.invites.compactMap { i in
            guard let p = store.profiles[i.owner] else { return nil }
            return InviteRow(owner: i.owner, title: "\(p.at) wants to share with you", detail: i.scope == .hour ? "For 1 hour" : "For this drive")
        }
        m.people = store.shared.compactMap { s in
            guard let p = store.profiles[s.owner] else { return nil }
            let meters = store.distance(to: s)
            return PersonRow(
                acct: s.owner, title: s.driverFirst ?? p.driverFirst ?? p.at, initials: PinPalette.initials(p.handle),
                hex: PinPalette.hex(acct: s.owner, chosen: p.color), live: Freshness.of(s.ts, now: store.now) == .live,
                onMap: Freshness.of(s.ts, now: store.now) != .offline, freshness: Freshness.text(s.ts, now: store.now),
                source: Format.sourceText(s.source), distance: meters.map { Format.distance($0) }, meters: meters,
                lat: s.lat, lng: s.lng, until: Format.time(s.expiresAt), seesMe: store.grants[s.owner] != nil
            )
        }.sorted { ($0.onMap ? 0 : 1, $0.meters ?? .infinity, $0.title) < ($1.onMap ? 0 : 1, $1.meters ?? .infinity, $1.title) }
        return m
    }

    @MainActor
    private static func share(_ store: ConvoyStore, locationAllowed: Bool) -> Share {
        let n = store.grants.count
        if let p = store.pending {
            return p.action == .start
                ? Share(state: .starting, title: "Starting to share…", detail: "", canStart: false, canExtend: false)
                : Share(state: .stopping, title: "Stopping…", detail: "", canStart: false, canExtend: false)
        }
        if store.isSharing {
            return Share(state: .on, title: n > 0 ? "Sharing with \(n)" : "Invite sent", detail: store.shareStatus ?? "",
                         canStart: false, canExtend: store.hasHourShare)
        }
        let who = store.audience.count
        if who == 0 { return Share(state: .off, title: "Not sharing", detail: "No connections to share with yet", canStart: false, canExtend: false) }
        return Share(state: .off, title: "Share my location", detail: who == 1 ? "With 1 person" : "With \(who) people",
                     canStart: locationAllowed, canExtend: false)
    }
}

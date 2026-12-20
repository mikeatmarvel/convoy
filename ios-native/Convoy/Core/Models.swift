import CoreLocation
import Foundation

// The Firebase contract, as defined by firebase/functions/convoy/core.js and database.rules.json.
// These mirror the Android Automotive app's ConvoyBackend types.

enum AccountState: Equatable {
    case loading
    /// Signed in, but no @name on this device yet.
    case none
    case ready(acct: String)

    var acct: String? { if case .ready(let a) = self { return a } else { return nil } }
}

struct Profile: Equatable {
    var handle: String
    var driverFirst: String?
    var followers = 0
    var following = 0
    /// Pin color picked by its owner ("#1A73E8"); nil until they pick one.
    var color: String?

    var at: String { "@\(handle)" }

    init(handle: String, driverFirst: String? = nil, followers: Int = 0, following: Int = 0, color: String? = nil) {
        self.handle = handle; self.driverFirst = driverFirst
        self.followers = followers; self.following = following; self.color = color
    }

    init?(_ value: Any?) {
        guard let d = value as? [String: Any], let handle = d["handle"] as? String else { return nil }
        self.init(handle: handle, driverFirst: d["driverFirst"] as? String, followers: d.int("followers"),
                  following: d.int("following"), color: d["color"] as? String)
    }
}

/// One person who can see (active) or was asked to see (invited) this phone. It stays that way
/// until someone stops it. `expiresAt` is only for shares older app builds started with an end.
struct Grant: Equatable {
    let viewer: String
    let expiresAt: Int64
}

struct ShareSession: Equatable {
    let id: String
    let publisher: String
    let startedAt: Int64
}

/// A position someone is sharing with this phone right now.
struct SharedPosition: Equatable, Identifiable {
    let owner: String
    let lat: Double
    let lng: Double
    let ts: Int64
    let source: String
    let driverFirst: String?
    let expiresAt: Int64

    var id: String { owner }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

    init(owner: String, lat: Double, lng: Double, ts: Int64, source: String = "car", driverFirst: String? = nil, expiresAt: Int64) {
        self.owner = owner; self.lat = lat; self.lng = lng; self.ts = ts
        self.source = source; self.driverFirst = driverFirst; self.expiresAt = expiresAt
    }

    init?(owner: String, _ value: Any?) {
        guard let d = value as? [String: Any], let lat = d.double("lat"), let lng = d.double("lng"),
              CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lng)) else { return nil }
        self.init(owner: owner, lat: lat, lng: lng, ts: d.int64("ts"), source: d["source"] as? String ?? "car",
                  driverFirst: d["driverFirst"] as? String, expiresAt: d.int64("expiresAt"))
    }
}

/// Someone asking this phone to accept seeing their location.
struct Invite: Equatable, Identifiable {
    let owner: String
    let since: Int64
    let expiresAt: Int64
    var id: String { owner }
}

/// Whether this @name is secured with a phone number. `secureBy` is when an unsecured one is
/// released; nil while sharing (the clock starts again when sharing ends).
struct Security: Equatable {
    let secured: Bool
    let secureBy: Int64?
}

struct MyName: Equatable {
    var first: String?
    var last: String?
}

/// A start or stop that was tapped and the server hasn't answered yet.
struct PendingShare: Equatable {
    enum Action: String { case start, stop }
    let id: String
    let action: Action
}

struct ShareAnswer: Equatable {
    let action: PendingShare.Action
    /// Who sees this phone now, and who was asked first.
    var active: [String] = []
    var invited: [String] = []
    var limited = false
    var error: String?

    init(action: PendingShare.Action, active: [String] = [], invited: [String] = [], limited: Bool = false, error: String? = nil) {
        self.action = action; self.active = active; self.invited = invited; self.limited = limited; self.error = error
    }

    /// The server's answer per person: "active", "invited", "unavailable" or "rate-limited".
    init(action: PendingShare.Action, results: [String: String], error: String? = nil) {
        self.init(action: action, active: results.filter { $0.value == "active" }.keys.sorted(),
                  invited: results.filter { $0.value == "invited" }.keys.sorted(),
                  limited: results.values.contains("rate-limited"), error: error)
    }

    var succeeded: Bool { error == nil && (action == .stop || !(active.isEmpty && invited.isEmpty)) }
}

struct HandleCheck: Equatable {
    let available: Bool
    let handle: String?
    let reason: String?
}

/// One entry of the public search index: what a row needs, nothing private.
struct IndexHit: Equatable {
    let token: String
    let acct: String
    let handle: String
    let driverFirst: String?
    let followers: Int
}

struct Person: Equatable, Identifiable {
    let acct: String
    let handle: String
    let driverFirst: String?
    let followers: Int
    let following: Bool
    let followsYou: Bool

    var id: String { acct }
    var at: String { "@\(handle)" }
    var connected: Bool { following && followsYou }
}

/// Pin colors a driver can pick: the server accepts only these (PIN_COLORS in core.js).
enum PinPalette {
    static let all: [(name: String, hex: String)] = [
        ("Blue", "#1A73E8"), ("Red", "#D93025"), ("Green", "#188038"), ("Orange", "#F29900"),
        ("Purple", "#9334E6"), ("Teal", "#12B5CB"), ("Pink", "#E52592"), ("Gray", "#5F6368"),
    ]

    /// The chosen color, else one picked from the account the same way the car app does
    /// (Java's String.hashCode), so a person has the same color on every screen.
    static func hex(acct: String, chosen: String?) -> String {
        if let chosen, chosen.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil { return chosen.uppercased() }
        let h = acct.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }
        let n = Int32(all.count)
        return all[Int(((h % n) + n) % n)].hex
    }

    /// The badge text: the first two letters of the @name ("mantaran" → "MA").
    static func initials(_ handle: String?) -> String {
        let clean = (handle ?? "").filter { $0.isLetter || $0.isNumber }.uppercased()
        return clean.isEmpty ? "?" : String(clean.prefix(2))
    }
}

extension Dictionary where Key == String, Value == Any {
    func int64(_ k: String) -> Int64 { (self[k] as? NSNumber)?.int64Value ?? 0 }
    func int(_ k: String) -> Int { (self[k] as? NSNumber)?.intValue ?? 0 }
    func double(_ k: String) -> Double? { (self[k] as? NSNumber)?.doubleValue }
}

import CoreLocation
import Foundation

/// What Siri says. The same rules as the screens: an old position is never given as where someone is.
enum Spoken {
    static func whereabouts(_ name: String, _ s: SharedPosition?, now: Int64, place: String?) -> String {
        guard let s else { return "\(name) isn't sharing with you right now." }
        let minutes = Freshness.minutesAgo(s.ts, now: now)
        switch Freshness.of(s.ts, now: now) {
        case .offline: return "\(name) is offline. The last update was \(ago(minutes))."
        case .live: return place.map { "\(name) is \($0)." } ?? "\(name) is sharing, but I can't tell what's nearby. Open Convoy to see the map."
        case .recent: return place.map { "\(name) was \($0) \(ago(minutes))." } ?? "\(name) is sharing, but I can't tell what's nearby. Open Convoy to see the map."
        }
    }

    static func sharing(_ names: [String]) -> String {
        switch names.count {
        case 0: return "Nobody is sharing with you right now."
        case 1: return "\(names[0]) is sharing with you."
        default: return "\(names.dropLast().joined(separator: ", ")) and \(names.last!) are sharing with you."
        }
    }

    static func ago(_ minutes: Int) -> String {
        if minutes < 60 { return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? "1 hour ago" : "\(hours) hours ago" }
        return "more than a day ago"
    }

    /// "near Main St in Royal Oak". Never a house number.
    static func place(street: String?, city: String?, region: String?) -> String? {
        switch (street?.nonEmpty, city?.nonEmpty ?? region?.nonEmpty) {
        case let (s?, c?): return "near \(s) in \(c)"
        case let (s?, nil): return "near \(s)"
        case let (nil, c?): return "in \(c)"
        default: return nil
        }
    }

    /// Apple turns the position into a street and a town, as it already does for the app's maps.
    static func place(_ s: SharedPosition) async -> String? {
        let mark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: s.lat, longitude: s.lng)).first
        return place(street: mark?.thoroughfare, city: mark?.locality, region: mark?.administrativeArea)
    }
}

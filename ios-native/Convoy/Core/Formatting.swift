import CoreLocation
import Foundation

/// How current a shared position is. Old positions are never shown as live: after 2 minutes the
/// row says when it last updated, and after 10 minutes the pin leaves the map.
enum Freshness: Equatable {
    case live, recent, offline

    static let liveMs: Int64 = 2 * 60_000
    static let offlineMs: Int64 = 10 * 60_000

    static func of(_ ts: Int64, now: Int64) -> Freshness {
        let age = now - ts
        return age < liveMs ? .live : age < offlineMs ? .recent : .offline
    }

    static func minutesAgo(_ ts: Int64, now: Int64) -> Int { Int(max(0, now - ts) / 60_000) }

    static func text(_ ts: Int64, now: Int64) -> String {
        switch of(ts, now: now) {
        case .live: return "Live"
        case .recent: return "Updated \(minutesAgo(ts, now: now)) min ago"
        case .offline: return "Offline"
        }
    }
}

enum Format {
    static func sourceText(_ s: String) -> String { s == "car" ? "from the car" : "from a phone" }

    /// "Sarah", "Sarah and Dad", "Sarah, Dad and 2 more".
    static func names(_ n: [String]) -> String {
        switch n.count {
        case 0: return "nobody"
        case 1: return n[0]
        case 2: return "\(n[0]) and \(n[1])"
        default: return "\(n[0]), \(n[1]) and \(n.count - 2) more"
        }
    }

    /// In the units the person's region drives in: "0.3 mi", "12 mi", "850 m". Straight-line distance.
    static func distance(_ meters: CLLocationDistance, locale: Locale = .current) -> String {
        let metric = locale.measurementSystem == .metric
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        func n(_ v: Double, _ digits: Int) -> String {
            f.maximumFractionDigits = digits
            return f.string(from: NSNumber(value: v)) ?? "\(v)"
        }
        if metric {
            if meters < 950 { return "\(n((meters / 10).rounded() * 10, 0)) m" }
            let km = meters / 1000
            return "\(n(km, km < 10 ? 1 : 0)) km"
        }
        let miles = meters / 1609.344
        if miles < 0.1 { return "\(n((meters * 3.28084 / 50).rounded() * 50, 0)) ft" }
        return "\(n(miles, miles < 10 ? 1 : 0)) mi"
    }
}

/// Opens Apple Maps with driving directions to where someone is now.
enum Directions {
    static func url(lat: Double, lng: Double) -> URL {
        var c = URLComponents(string: "maps://")!
        c.queryItems = [
            URLQueryItem(name: "daddr", value: String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), lat, lng)),
            URLQueryItem(name: "dirflg", value: "d"),
        ]
        return c.url!
    }
}

/// Plain words for the server's stable reasons, matching the car app's wording.
enum Reason {
    static func handle(_ reason: String?, _ handle: String) -> String {
        switch reason {
        case "taken": return "@\(handle) is taken"
        case "too-short", "empty": return "At least 3 characters"
        case "too-long": return "20 characters at most"
        case "characters": return "Use letters, numbers, _ and . only"
        case "dots": return "A dot can't start or end it, or come twice in a row"
        case "reserved": return "That @name is reserved"
        default: return "Can't check right now. Check your connection."
        }
    }

    static func answer(_ a: ShareAnswer, name: (String) -> String) -> String {
        if a.error == nil {
            if a.action == .stop { return "Paused. Nobody can see you now." }
            if !a.active.isEmpty { return "\(Format.names(a.active.map(name).sorted())) can see you now" }
            if !a.invited.isEmpty { return "Waiting for \(Format.names(a.invited.map(name).sorted())) to say yes" }
            if a.limited { return "Too many invites today. Try again tomorrow." }
            return "Couldn't share. Try again."
        }
        switch a.error {
        case "stale": return "Didn't share: it waited too long without internet"
        case "publisher-elsewhere": return "You're already sharing from somewhere else"
        default: return a.action == .stop ? "Couldn't stop. Try again." : "Couldn't share. Try again."
        }
    }
}

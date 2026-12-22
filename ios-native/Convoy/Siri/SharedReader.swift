import FirebaseAuth
import Foundation

/// Reads who is sharing with this phone straight from the server, for Siri.
///
/// Siri can run Convoy in the background after hours asleep, when the open database connection may
/// be dead without knowing it and still hold someone who has since paused. A plain request can't:
/// the server checks its rules and answers with what is true now, or the question fails.
struct SharedReader {
    struct Someone: Equatable {
        let acct: String
        let handle: String
        let first: String?
        var name: String { first ?? "@\(handle)" }
    }

    struct Answer {
        let shared: [SharedPosition]
        /// The server's clock when it answered, so a phone with a wrong clock still gets ages right.
        let now: Int64
    }

    enum Failure: Error { case noName, unreachable }

    let backend: Backend

    /// Everyone sharing with this phone now.
    func shared() async throws -> Answer {
        let acct = try await account()
        let (value, now) = try await get("feeds/\(acct)")
        let all = (value as? [String: Any] ?? [:]).compactMap { SharedPosition(owner: $0.key, $0.value) }
        return Answer(shared: all.filter { $0.expiresAt > now }.sorted { $0.owner < $1.owner }, now: now)
    }

    /// People someone might ask about: those sharing with this phone and those it added.
    func people() async throws -> [Someone] {
        let acct = try await account()
        async let follows = get("follows/\(acct)")
        async let sharing = shared()
        let added = Set((try await follows.0 as? [String: Any] ?? [:]).keys)
        return try await someone(Array(added.union(try await sharing.shared.map(\.owner))))
            .sorted { ($0.name.lowercased(), $0.acct) < ($1.name.lowercased(), $1.acct) }
    }

    /// Public profiles. Someone who deleted their @name is left out.
    func someone(_ accts: [String]) async throws -> [Someone] {
        try await withThrowingTaskGroup(of: Someone?.self) { group in
            for acct in accts {
                group.addTask {
                    Profile(try await get("profiles/\(acct)").0).map {
                        Someone(acct: acct, handle: $0.handle, first: $0.driverFirst?.nonEmpty)
                    }
                }
            }
            return try await group.reduce(into: []) { if let s = $1 { $0.append(s) } }
        }
    }

    private func account() async throws -> String {
        guard let uid = await backend.auth.currentUser?.uid else { throw Failure.noName }
        guard let acct = try await get("devices/\(uid)/acct").0 as? String else { throw Failure.noName }
        return acct
    }

    private func get(_ path: String) async throws -> (Any?, Int64) {
        guard let user = await backend.auth.currentUser, let base = await backend.config.options.databaseURL,
              var url = URLComponents(string: base) else { throw Failure.noName }
        do {
            url.path = "/\(path).json"
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "auth", value: try await user.getIDToken())]
            var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.unreachable }
            let value = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            let date = http.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate.date) ?? Date()
            return (value is NSNull ? nil : value, Int64(date.timeIntervalSince1970 * 1000))
        } catch {
            throw Failure.unreachable
        }
    }

    /// Keeps nothing on the phone: answers hold people's locations.
    private static let session = URLSession(configuration: .ephemeral)

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
}

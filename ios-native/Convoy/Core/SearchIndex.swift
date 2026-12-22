import Foundation

/// Typeahead over the public search index, the way the car does it: every keystroke answers at
/// once from people already known and from cached prefixes, while the index is asked in parallel.
@MainActor
@Observable
final class PeopleSearch {
    static let page = 20

    var query = "" { didSet { if query != oldValue { typed() } } }
    private(set) var loading = false

    private let store: ConvoyStore
    private var cache: [String: [IndexHit]] = [:]
    private var fetch: Task<Void, Never>?

    init(store: ConvoyStore) { self.store = store }

    /// Typed text in the index's form: lowercase, no accents, first word, "." stored as ",".
    nonisolated static func token(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("@") { t.removeFirst() }
        t = t.lowercased().decomposedStringWithCompatibilityMapping
        t = String(t.prefix { $0 != " " })
        let kept = t.unicodeScalars.filter { CharacterSet.alphanumerics.subtracting(.nonBaseCharacters).contains($0) || $0 == "_" || $0 == "." }
        return String(String.UnicodeScalarView(kept)).replacingOccurrences(of: ".", with: ",")
    }

    nonisolated static func matches(_ token: String, handle: String, first: String?) -> Bool {
        let h = Self.token(handle)
        if h.hasPrefix(token) { return true }
        if h.split(whereSeparator: { $0 == "," || $0 == "_" }).dropFirst().contains(where: { $0.hasPrefix(token) }) { return true }
        guard let first else { return false }
        if Self.token(first.replacingOccurrences(of: " ", with: "")).hasPrefix(token) { return true }
        return first.split(separator: " ").contains { Self.token(String($0)).hasPrefix(token) }
    }

    var results: [Person] {
        let token = Self.token(query)
        if token.isEmpty { return suggestions }
        var byAcct: [String: Person] = [:]
        for (acct, p) in store.profiles where Self.matches(token, handle: p.handle, first: p.driverFirst) {
            byAcct[acct] = store.person(acct, p)
        }
        for hit in bestEffort(token) where byAcct[hit.acct] == nil {
            byAcct[hit.acct] = store.person(hit.acct, Profile(handle: hit.handle, driverFirst: hit.driverFirst, followers: hit.followers))
        }
        let exact = token.replacingOccurrences(of: ",", with: ".")
        func rank(_ p: Person) -> [Int] {
            [p.handle == exact ? 1 : 0, p.connected ? 3 : p.following ? 2 : p.followsYou ? 1 : 0,
             p.handle.hasPrefix(exact) ? 1 : 0, p.followers]
        }
        return byAcct.values
            .filter { $0.acct != store.account.acct && !store.myOtherNames.contains($0.acct) && !store.blocked.contains($0.acct) }
            .sorted { a, b in
                let (ra, rb) = (rank(a), rank(b))
                return ra == rb ? a.handle < b.handle : rb.lexicographicallyPrecedes(ra)
            }
    }

    private var suggestions: [Person] {
        store.profiles
            .filter { !store.blocked.contains($0.key) && (store.followers.contains($0.key) || store.following.contains($0.key)) }
            .map { store.person($0.key, $0.value) }
            .sorted { a, b in
                let (fa, fb) = (a.followsYou && !a.following, b.followsYou && !b.following)
                return fa == fb ? a.handle < b.handle : fa
            }
    }

    private func typed() {
        fetch?.cancel()
        let token = Self.token(query)
        guard !token.isEmpty, covered(token) == nil else { loading = false; return }
        loading = true
        fetch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled else { return }
            let hits = try? await self.store.searchIndex(token)
            if let hits { self.cache[token] = hits }
            if !Task.isCancelled { self.loading = false }
        }
    }

    /// Hits without asking the network: cached exactly, or narrowed from a complete shorter prefix.
    private func covered(_ token: String) -> [IndexHit]? {
        if let hit = cache[token] { return hit }
        var t = token
        while t.count > 1 {
            t.removeLast()
            if let shorter = cache[t], shorter.count < Self.page { return shorter.filter { $0.token.hasPrefix(token) } }
        }
        return nil
    }

    private func bestEffort(_ token: String) -> [IndexHit] {
        if let c = covered(token) { return c }
        var t = token
        while t.count > 1 {
            t.removeLast()
            if let shorter = cache[t] { return shorter.filter { $0.token.hasPrefix(token) } }
        }
        return []
    }
}

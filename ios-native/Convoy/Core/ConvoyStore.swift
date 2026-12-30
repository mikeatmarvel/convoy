import CoreLocation
import FirebaseAuth
import FirebaseDatabase
import Foundation
import Network
import Observation

/// This phone's Convoy identity and everything it shares and sees. The single source of truth for
/// both the iPhone screens and CarPlay; neither talks to Firebase itself.
///
/// The phone signs in anonymously; that sign-in is this device's credential, and `devices/{uid}`
/// points it at its account (the same identity model as the Android Automotive app). The phone
/// only ever writes its own position, to `publish/{acct}`, and only while it is the session's
/// publisher. Everything else goes through Cloud Functions, which enforce who may see what.
@MainActor
@Observable
final class ConvoyStore {
    enum Connection: Equatable { case online, noNetwork, serverUnreachable }

    // MARK: State

    private(set) var uid: String?
    private(set) var account: AccountState = .loading
    private(set) var profile: Profile?
    private(set) var myName = MyName()
    private(set) var security: Security?
    /// Your other phone names kept with the same number. Search leaves them out, like your own.
    private(set) var myOtherNames: Set<String> = []

    private(set) var following: Set<String> = []
    /// Everyone following this phone. Following never shares location.
    private(set) var followers: Set<String> = []
    private(set) var blocked: Set<String> = []
    /// Public profiles of the other accounts on screen.
    private(set) var profiles: [String: Profile] = [:]

    private(set) var session: ShareSession?
    /// The server has said whether this account is sharing (false until its first answer after launch).
    private(set) var sessionKnown = false
    private var grantsRaw: [String: Grant] = [:]
    private var invitedRaw: [String: Grant] = [:]
    private var sharedRaw: [String: SharedPosition] = [:]
    private var invitesRaw: [String: Invite] = [:]

    /// Set the moment start or stop is tapped, so the screen changes at once; cleared by the answer.
    private(set) var pending: PendingShare?
    /// The last answer or message worth a short banner. The iPhone shows it and clears it; CarPlay
    /// shows only failures of something tapped there.
    var notice: Notice?

    struct Notice: Equatable, Identifiable {
        let id = UUID()
        let text: String
        var isError = false
    }

    func say(_ text: String, error: Bool = false) { notice = Notice(text: text, isError: error) }

    private(set) var connection: Connection = .online
    /// Where this phone is, for a screen. Stands still while no screen shows Convoy, so a locked phone
    /// doesn't redraw its map every second; `latestFix` is always current.
    private(set) var localFix: CLLocation?
    @ObservationIgnored private(set) var latestFix: CLLocation?
    /// The server's time, refreshed every few seconds so ages, countdowns and expiry stay honest.
    private(set) var now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)

    // MARK: Derived

    /// They follow each other: a share reaches them at once, without an invite.
    var connections: Set<String> { following.intersection(followers) }
    /// Who can see this phone right now.
    var grants: [String: Grant] { grantsRaw.filter { $0.value.expiresAt > now } }
    /// Invites this phone sent that wait for an answer. Those people see nothing yet.
    var invited: [String: Grant] { invitedRaw.filter { $0.value.expiresAt > now } }
    /// Invites to see someone else, newest first.
    var invites: [Invite] {
        invitesRaw.values.filter { $0.expiresAt > now && !blocked.contains($0.owner) }.sorted { $0.since > $1.since }
    }
    /// People sharing with this phone whose share hasn't ended.
    var shared: [SharedPosition] {
        sharedRaw.values.filter { $0.expiresAt > now && !blocked.contains($0.owner) }.sorted { ($0.ts, $0.owner) > ($1.ts, $1.owner) }
    }
    /// The ones recent enough to place on a map.
    var visible: [SharedPosition] { shared.filter { Freshness.of($0.ts, now: now) != .offline } }

    var online: Bool { connection == .online }
    var isPublisher: Bool { session != nil && session?.publisher == uid }
    var isSharing: Bool { session != nil && !(grants.isEmpty && invited.isEmpty) }
    /// What the start/stop button shows: the tap's intent while on its way, else the server's state.
    var sharingShown: Bool { pending.map { $0.action == .start } ?? isSharing }

    /// "Sarah" when they gave a first name, else "@sarah".
    func name(_ acct: String) -> String { profiles[acct].map { $0.driverFirst ?? $0.at } ?? "someone" }
    /// "Sarah and Dad", in the same order everywhere.
    func names(_ accts: some Collection<String>) -> String { Format.names(accts.map(name).sorted()) }
    /// "Waiting for Sarah to say yes".
    var waitingText: String { "Waiting for \(names(invited.keys)) to say yes" }

    func person(_ acct: String, _ p: Profile) -> Person {
        Person(acct: acct, handle: p.handle, driverFirst: p.driverFirst, followers: p.followers,
               following: following.contains(acct), followsYou: followers.contains(acct))
    }

    func distance(to s: SharedPosition) -> CLLocationDistance? {
        localFix.map { $0.distance(from: CLLocation(latitude: s.lat, longitude: s.lng)) }
    }

    /// "@sam · Sam".
    func title(_ acct: String, first: String? = nil) -> String {
        let p = profiles[acct]
        return [p?.at, first ?? p?.driverFirst].compactMap { $0 }.joined(separator: " · ").nonEmpty ?? "…"
    }

    // MARK: People

    /// People who added this phone, or offer to share with it, and wait for an answer. Newest offers first.
    var requests: [String] {
        let offers = invites.map(\.owner)
        return offers + followers.subtracting(following).subtracting(blocked).subtracting(offers).sorted { handle($0) < handle($1) }
    }

    /// Everyone you added or approved, or who shares with you or sees you. On the map first, then by name.
    var people: [String] {
        let here = Set(visible.map(\.owner))
        return following.union(shared.map(\.owner)).union(grants.keys).union(invited.keys)
            .subtracting(blocked).subtracting(requests)
            .sorted { (here.contains($0) ? 0 : 1, name($0).lowercased(), $0) < (here.contains($1) ? 0 : 1, name($1).lowercased(), $1) }
    }

    private func handle(_ acct: String) -> String { profiles[acct]?.handle ?? "" }

    /// Added, and hasn't said yes.
    func waiting(_ acct: String) -> Bool {
        !followers.contains(acct) && grants[acct] == nil && (following.contains(acct) || invited[acct] != nil)
            && !shared.contains { $0.owner == acct }
    }

    /// One line on where someone is: "1.5 mi · Live", "Not sharing", "Waiting for a yes".
    func whereabouts(_ acct: String) -> String {
        if waiting(acct) { return "Waiting for a yes" }
        guard let s = shared.first(where: { $0.owner == acct }) else { return "Not sharing now" }
        let far = Freshness.of(s.ts, now: now) == .offline ? nil : distance(to: s).map { Format.distance($0) }
        return [far, Freshness.text(s.ts, now: now)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Add someone or say yes to them: the same step from either side. They're asked unless they
    /// asked first. They're switched on for sharing, and see this phone now only if it's sharing.
    func connect(_ acct: String) async throws {
        let asked = followers.contains(acct)
        if invitesRaw[acct] != nil {
            // An offer that ended in the meantime doesn't matter if they also added this phone.
            do { try await acceptInvite(acct) } catch { if !asked { throw error } }
        }
        try await setFollowing(acct, true)
        remember(acct, true)
        if answeredBack.remove(acct) != nil { saveAnsweredBack() } // starting over: fine to ask again
        if isSharing { say(try await startShare([acct])) }
        else { say(asked || shared.contains { $0.owner == acct } ? "\(name(acct)) is one of your people now" : "Waiting for \(name(acct)) to say yes") }
    }

    /// No to a request. They can ask again, and nothing tells them.
    func decline(_ acct: String) async throws {
        if invitesRaw[acct] != nil { try await declineInvite(acct) }
        if followers.contains(acct) { try await removeFollower(acct) }
    }

    /// An answer from the notification's buttons: the same steps as `connect` and `decline`. iOS may have
    /// just started Convoy for it, or woken it after hours, so what's on hand can be missing or old.
    /// This asks the server where things stand, and waits only as long as iOS lets it run.
    func answerRequest(_ acct: String, yes: Bool) async throws {
        let r = try await SharedReader(backend: backend).request(from: acct)
        func call(_ name: String, _ data: [String: Any]) async throws -> [String: Any] {
            try await backend.call(name, data, timeout: 8)
        }
        guard yes else {
            if r.offered { _ = try await call("declineInvite", ["owner": acct]) }
            // Someone approved in the meantime stays.
            if r.asked, !r.added { _ = try await call("removeFollower", ["acct": acct]) }
            return
        }
        // Taken back since: approving now would be asking them.
        guard r.asked || r.offered else { return say("That request isn't there any more", error: true) }
        if r.offered {
            do { _ = try await call("acceptInvite", ["owner": acct]) } catch { if !r.asked { throw error } }
        }
        _ = try await call("follow", ["acct": acct])
        remember(approved: acct, for: r.me)
        if r.sharing {
            let results = try await call("startShare", ["recipients": [acct], "scope": Self.openScope])["results"] as? [String: String] ?? [:]
            let answer = ShareAnswer(action: .start, results: results)
            if !answer.succeeded { say(answer) }
        }
    }

    /// Ends the connection both ways. Someone sharing with this phone stays visible until they stop.
    func remove(_ acct: String) async throws {
        remember(acct, false)
        if grants[acct] != nil || invited[acct] != nil { try await stopShare(acct) }
        if following.contains(acct) { try await setFollowing(acct, false) }
        if followers.contains(acct) { try await removeFollower(acct) }
    }

    // MARK: Who Share reaches

    /// Everyone switched on under "Sees you". Nobody is in it without having been added, approved
    /// or switched on from this phone.
    private(set) var chosen: Set<String> = []

    /// Who Share reaches, here and in CarPlay. Someone who hasn't said yes is asked, and sees nothing until then.
    var audience: [String] { chosen.intersection(following.union(shared.map(\.owner))).subtracting(blocked).sorted() }

    func remember(_ acct: String, _ on: Bool) {
        if on { chosen.insert(acct) } else { chosen.remove(acct); answerBack([acct]) }
        if let me = account.acct { defaults.set(Array(chosen), forKey: "chosen.\(me)") }
    }

    /// What `connect` remembers, also before this phone's account has loaded: that reads the saved lists.
    private func remember(approved acct: String, for me: String) {
        if account.acct == me {
            remember(acct, true)
            if answeredBack.remove(acct) != nil { saveAnsweredBack() }
            return
        }
        defaults.set(Array(Set(defaults.stringArray(forKey: "chosen.\(me)") ?? []).union([acct])), forKey: "chosen.\(me)")
        defaults.set((defaults.stringArray(forKey: "answeredBack.\(me)") ?? []).filter { $0 != acct }, forKey: "answeredBack.\(me)")
    }

    // MARK: Sharing back

    /// People this phone has shared with, switched off, or said "Not now" to: not asked about again.
    private var answeredBack: Set<String> = []

    /// They share with this phone, and it has never shared with them. Asked once each, never assumed.
    var askBack: [String] {
        shared.map(\.owner).filter { !answeredBack.contains($0) && !seesNow($0) && !requests.contains($0) }.sorted { name($0) < name($1) }
    }

    func answerBack(_ accts: some Collection<String>) {
        guard !Set(accts).isSubset(of: answeredBack) else { return }
        answeredBack.formUnion(accts)
        saveAnsweredBack()
    }

    private func saveAnsweredBack() { if let me = account.acct { defaults.set(Array(answeredBack), forKey: "answeredBack.\(me)") } }

    /// Starts sharing with this one person, and with nobody else who isn't already seeing this phone.
    func shareBack(_ acct: String) async throws {
        let answer = try await startShare([acct])
        if answer.succeeded { remember(acct, true); answerBack([acct]) }
        say(answer)
    }

    private func seesNow(_ acct: String) -> Bool { grants[acct] != nil || invited[acct] != nil }

    /// The switch beside someone: who sees this phone while sharing, who will when it isn't.
    func seesMe(_ acct: String) -> Bool { isSharing ? grants[acct] != nil || invited[acct] != nil : chosen.contains(acct) }

    // MARK: Notifications

    /// Where the server sends this phone's notifications (RequestAlerts). Nil when they're off.
    /// Remembered, so that turning them off can take the last one back.
    var alertAddress: String? {
        get { defaults.string(forKey: "alertAddress") }
        set {
            let old = alertAddress
            if let old, old != newValue { saveAlertAddress(old, nil) }
            defaults.set(newValue, forKey: "alertAddress")
            if let newValue { saveAlertAddress(newValue, true) }
        }
    }

    /// Where the server can ask this phone for a fresh position while it's sharing. Shows nothing, so it
    /// doesn't need notifications to be allowed.
    var wakeAddress: String? {
        get { defaults.string(forKey: "wakeAddress") }
        set {
            let old = wakeAddress
            if let old, old != newValue { saveAddress("wakeTokens", old, nil) }
            defaults.set(newValue, forKey: "wakeAddress")
            if let newValue { saveAddress("wakeTokens", newValue, true) }
        }
    }

    private func saveAlertAddress(_ address: String, _ value: Bool?) { saveAddress("fcmTokens", address, value) }

    /// Only for a phone with a name: deleting the name deletes the address, and the next name saves it again.
    private func saveAddress(_ list: String, _ address: String, _ value: Bool?) {
        guard let uid, account.acct != nil else { return }
        backend.db.reference(withPath: "\(list)/\(uid)/\(address)").setValue(value) { error, _ in
            if let error { log("Notification address not saved: \(error.localizedDescription)") }
        }
    }

    // MARK: Plumbing

    let backend: Backend
    private let defaults: UserDefaults
    private var serverOffsetMs: Int64 = 0
    private var started = false
    private var rootSubs: [() -> Void] = []
    private var accountSubs: [() -> Void] = []
    private var profileSubs: [String: () -> Void] = [:]
    /// Other people's positions. Only while a screen shows them: someone driving sends one every 2 seconds.
    private var feedSub: (() -> Void)?
    private var activeDriver: String?
    private var driversValue: [String: Any] = [:]
    private var lastSent: CLLocation?
    /// When the server last accepted a position from this phone.
    private(set) var acceptedAt: Date?
    private var askedPeopleAt: Date?
    private var networkUp = true
    private var databaseUp = false
    private var graceOver = false
    private let pathMonitor = NWPathMonitor()
    private var ticker: Task<Void, Never>?

    init(backend: Backend, defaults: UserDefaults = .standard) {
        self.backend = backend
        self.defaults = defaults
    }

    func start() {
        guard !started else { return }
        started = true
        watchConnection()
        startTicking()
        Task { [weak self] in
            guard let self else { return }
            let id = await self.signInWithRetry()
            self.uid = id
            self.rootSubs.append(self.listen("devices/\(id)/acct") { [weak self] v in
                guard let self else { return }
                if let acct = v as? String {
                    if self.account.acct != acct { self.onAccount(acct) }
                } else if self.account != .none {
                    self.onAccount(nil)
                }
            })
        }
    }

    /// Stops every listener (tests only; the app keeps one store for its whole life).
    func shutdown() {
        ticker?.cancel()
        pathMonitor.cancel()
        onAccount(nil)
        rootSubs.forEach { $0() }
        rootSubs = []
    }

    func serverNow() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) + serverOffsetMs }

    private func tick() { now = serverNow() }

    /// A screen shows Convoy (iPhone or CarPlay). Ages on a screen nobody sees don't need the time.
    var onScreen = true {
        didSet {
            guard onScreen != oldValue else { return }
            if onScreen { localFix = latestFix }
            if started { startTicking() }
            watchFeeds()
        }
    }

    /// Off screen the last positions stay, getting older, until a screen comes back and they're fetched anew.
    private func watchFeeds() {
        guard onScreen, let acct = account.acct else { feedSub?(); feedSub = nil; return }
        guard feedSub == nil else { return }
        feedSub = {} // a cached value can answer before listen() returns
        feedSub = listen("feeds/\(acct)") { [weak self] v in
            guard let self else { return }
            self.tick()
            self.sharedRaw = (v as? [String: Any] ?? [:]).reduce(into: [:]) { $0[$1.key] = SharedPosition(owner: $1.key, $1.value) }
            self.watchProfiles()
        }
    }

    private func startTicking() {
        ticker?.cancel()
        tick()
        let every: Duration = onScreen ? .seconds(5) : .seconds(60)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                if !Task.isCancelled { self?.tick() }
            }
        }
    }

    private func signInWithRetry() async -> String {
        var wait = 2.0
        while true {
            do {
                if let u = backend.auth.currentUser { return u.uid }
                return try await backend.auth.signInAnonymously().user.uid
            } catch {
                log("Sign-in failed, retrying in \(Int(wait)) s: \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 60)
            }
        }
    }

    private func onAccount(_ acct: String?) {
        accountSubs.forEach { $0() }
        accountSubs = []
        feedSub?()
        feedSub = nil
        profileSubs.values.forEach { $0() }
        profileSubs = [:]
        profile = nil; security = nil; myOtherNames = []; myName = MyName(); driversValue = [:]; activeDriver = nil
        following = []; followers = []; blocked = []; profiles = [:]
        session = nil; sessionKnown = false; grantsRaw = [:]; invitedRaw = [:]; sharedRaw = [:]; invitesRaw = [:]
        pending = nil; lastSent = nil
        guard let acct else { account = .none; return }
        account = .ready(acct: acct)
        if let alertAddress { saveAlertAddress(alertAddress, true) }
        if let wakeAddress { saveAddress("wakeTokens", wakeAddress, true) }
        chosen = Set(defaults.stringArray(forKey: "chosen.\(acct)") ?? [])
        answeredBack = Set(defaults.stringArray(forKey: "answeredBack.\(acct)") ?? [])
        // Builds up to 5 kept who was switched off in a list of its own.
        if let off = defaults.stringArray(forKey: "excluded.\(acct)") {
            chosen.subtract(off)
            defaults.set(Array(chosen), forKey: "chosen.\(acct)")
            defaults.removeObject(forKey: "excluded.\(acct)")
        }

        accountSubs = [
            listen("profiles/\(acct)") { [weak self] in self?.profile = Profile($0) },
            listen("accounts/\(acct)") { [weak self] v in
                guard let self else { return }
                let d = v as? [String: Any]
                let wasSecured = self.security?.secured == true
                self.security = d.map { Security(secured: $0["securedAt"] != nil, secureBy: ($0["secureBy"] as? NSNumber)?.int64Value) }
                if self.security?.secured == true, !wasSecured { self.loadMyOtherNames(for: acct) }
                self.activeDriver = d?["activeDriver"] as? String
                self.refreshMyName()
            },
            listen("drivers/\(acct)") { [weak self] v in
                self?.driversValue = v as? [String: Any] ?? [:]
                self?.refreshMyName()
            },
            listen("follows/\(acct)") { [weak self] in self?.following = Self.keys($0); self?.watchProfiles() },
            listen("followers/\(acct)") { [weak self] in self?.followers = Self.keys($0); self?.watchProfiles() },
            listen("blocks/\(acct)") { [weak self] in self?.blocked = Self.keys($0); self?.watchProfiles() },
            listen("grants/\(acct)") { [weak self] v in
                guard let self else { return }
                self.tick()
                self.grantsRaw = Self.grants(v, state: "active")
                self.invitedRaw = Self.grants(v, state: "invited")
                self.answerBack(self.grantsRaw.keys)
                self.watchProfiles()
            },
            listen("incoming/\(acct)") { [weak self] v in
                guard let self else { return }
                self.tick()
                self.invitesRaw = (v as? [String: Any] ?? [:]).reduce(into: [:]) { out, e in
                    guard let d = e.value as? [String: Any], d["state"] as? String == "invited" else { return }
                    out[e.key] = Invite(owner: e.key, since: d.int64("since"), expiresAt: d.int64("expiresAt"))
                }
                self.watchProfiles()
            },
            listen("sessions/\(acct)") { [weak self] v in
                guard let self else { return }
                let before = self.session
                defer { self.sessionKnown = true }
                self.session = (v as? [String: Any]).map {
                    ShareSession(id: $0["id"] as? String ?? "", publisher: $0["publisher"] as? String ?? "", startedAt: $0.int64("startedAt"))
                }
                guard self.session?.id != before?.id else { return }
                self.lastSent = nil
                // A share just started from this phone: send where it is now rather than waiting.
                if self.isPublisher, let fix = self.latestFix { self.publish(fix) }
            },
            listen("shareResults/\(acct)") { [weak self] in self?.onShareResult($0) },
        ]
        watchFeeds()
    }

    /// A server without this answers with an error; search then just shows them, as before.
    private func loadMyOtherNames(for acct: String) {
        Task { [weak self] in
            guard let self, let r = try? await self.backend.call("myOtherNames") else { return }
            if self.account.acct == acct { self.myOtherNames = Set(r["accts"] as? [String] ?? []) }
        }
    }

    private func refreshMyName() {
        let d = activeDriver.flatMap { driversValue[$0] as? [String: Any] }
        myName = MyName(first: d?["first"] as? String, last: d?["last"] as? String)
    }

    private func watchProfiles() {
        var wanted = following.union(followers).union(blocked)
        wanted.formUnion(sharedRaw.keys); wanted.formUnion(grantsRaw.keys)
        wanted.formUnion(invitedRaw.keys); wanted.formUnion(invitesRaw.keys)
        for gone in Set(profileSubs.keys).subtracting(wanted) {
            profileSubs.removeValue(forKey: gone)?()
            profiles[gone] = nil
        }
        for acct in wanted where profileSubs[acct] == nil {
            profileSubs[acct] = {} // a cached value can answer before listen() returns
            profileSubs[acct] = listen("profiles/\(acct)") { [weak self] in self?.profiles[acct] = Profile($0) }
        }
    }

    private static func keys(_ v: Any?) -> Set<String> { Set((v as? [String: Any] ?? [:]).keys) }

    private static func grants(_ v: Any?, state: String) -> [String: Grant] {
        (v as? [String: Any] ?? [:]).reduce(into: [:]) { out, e in
            guard let d = e.value as? [String: Any], d["state"] as? String == state else { return }
            out[e.key] = Grant(viewer: e.key, expiresAt: d.int64("expiresAt"))
        }
    }

    private func listen(_ path: String, _ onValue: @escaping @MainActor (Any?) -> Void) -> () -> Void {
        let ref = backend.db.reference(withPath: path)
        // Firebase calls back on the main queue.
        let handle = ref.observe(.value, with: { snap in
            MainActor.assumeIsolated { onValue(snap.value is NSNull ? nil : snap.value) }
        }, withCancel: { error in
            log("Listening to \(path.split(separator: "/").first ?? "") ended: \(error.localizedDescription)")
            MainActor.assumeIsolated { onValue(nil) } // access ended: treat it as empty
        })
        return { ref.removeObserver(withHandle: handle) }
    }

    // MARK: Connection

    private func watchConnection() {
        rootSubs.append(listen(".info/serverTimeOffset") { [weak self] v in
            self?.serverOffsetMs = (v as? NSNumber)?.int64Value ?? 0
            self?.tick()
        })
        rootSubs.append(listen(".info/connected") { [weak self] v in
            self?.databaseUp = (v as? NSNumber)?.boolValue ?? false
            self?.updateConnection()
        })
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.networkUp = up; self?.updateConnection() }
        }
        pathMonitor.start(queue: .global(qos: .utility))
        // Firebase takes a moment to connect at launch: don't flash a warning for that.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.graceOver = true
            self?.updateConnection()
        }
    }

    private func updateConnection() {
        let c: Connection = databaseUp || (!graceOver && networkUp) ? .online : networkUp ? .serverUnreachable : .noNetwork
        if c != connection { connection = c }
    }

    /// Reconnects now instead of waiting for Firebase's back-off ("Refresh").
    func refresh() {
        tick()
        if !databaseUp {
            backend.db.goOffline()
            backend.db.goOnline()
        }
    }

    /// Convoy came on screen: the server asks the phones of everyone sharing with you for where they
    /// are now. Their answers arrive like any other position. Nobody has to touch those phones.
    func findPeople() {
        guard askedPeopleAt.map({ -$0.timeIntervalSinceNow > 30 }) ?? true else { return }
        askedPeopleAt = Date()
        Task { [weak self] in
            // Right after a launch this phone's own account isn't known yet.
            for _ in 0..<20 where self?.account == .loading { try? await Task.sleep(for: .milliseconds(500)) }
            guard let self, self.account.acct != nil else { self?.askedPeopleAt = nil; return }
            do { _ = try await self.backend.call("refreshPeople") } catch {
                log("People not asked: \(error.localizedDescription)")
                self.askedPeopleAt = nil // offline, say: try again next time it comes on screen
            }
        }
    }

    /// Woken by iOS after a while asleep: the old connection may be dead without knowing it.
    func reconnect() {
        backend.db.goOffline()
        backend.db.goOnline()
        tick()
    }

    // MARK: Identity

    func checkHandle(_ handle: String) async throws -> HandleCheck {
        let r = try await backend.call("checkHandle", ["handle": handle])
        return HandleCheck(available: r["available"] as? Bool ?? false, handle: r["handle"] as? String, reason: r["reason"] as? String)
    }

    func createAccount(handle: String, first: String, last: String) async throws {
        _ = try await backend.call("createAccount", ["handle": handle, "firstName": first, "lastName": last, "kind": "iphone"])
    }

    /// Takes back a name kept with a phone number (PhoneSecurer.findNames), with its people. The
    /// listener on this phone's account then finds it.
    func reclaim(_ handle: String, code: String) async throws {
        _ = try await backend.call("reclaimName", ["handle": handle, "code": code])
    }

    /// Deletes the account and everything about it. The listener on this phone's account then finds
    /// nothing there, which returns every screen to choosing an @name.
    func deleteAccount() async throws {
        let acct = account.acct
        _ = try await backend.call("deleteAccount")
        if let acct { defaults.removeObject(forKey: "chosen.\(acct)"); defaults.removeObject(forKey: "answeredBack.\(acct)") }
    }

    func setName(first: String, last: String) async throws {
        _ = try await backend.call("setName", ["firstName": first, "lastName": last])
    }

    func setColor(_ hex: String) async throws {
        let before = profile
        profile?.color = hex
        do { _ = try await backend.call("setColor", ["color": hex]) } catch { profile = before; throw error }
    }

    // MARK: People

    func searchIndex(_ token: String) async throws -> [IndexHit] {
        guard !token.isEmpty else { return [] }
        let snap = try await backend.db.reference(withPath: "search").queryOrderedByKey()
            .queryStarting(atValue: token).queryEnding(atValue: token + "\u{f8ff}")
            .queryLimited(toFirst: UInt(PeopleSearch.page)).getData()
        return (snap.value as? [String: Any] ?? [:]).compactMap { key, value in
            guard let d = value as? [String: Any], let a = d["a"] as? String, let h = d["h"] as? String else { return nil }
            let token = key.lastIndex(of: "~").map { String(key[..<$0]) } ?? key
            return IndexHit(token: token, acct: a, handle: h, driverFirst: d["f"] as? String, followers: d.int("n"))
        }
    }

    /// Shows straight away and is undone if the server refuses; the live listener then confirms it.
    func setFollowing(_ acct: String, _ on: Bool) async throws {
        if on { following.insert(acct) } else { following.remove(acct) }
        watchProfiles()
        do { _ = try await backend.call(on ? "follow" : "unfollow", ["acct": acct]) } catch {
            if on { following.remove(acct) } else { following.insert(acct) }
            watchProfiles()
            throw error
        }
    }

    func removeFollower(_ acct: String) async throws { _ = try await backend.call("removeFollower", ["acct": acct]) }
    func block(_ acct: String) async throws { _ = try await backend.call("block", ["acct": acct]) }
    func unblock(_ acct: String) async throws { _ = try await backend.call("unblock", ["acct": acct]) }
    func report(_ acct: String, reason: String) async throws { _ = try await backend.call("report", ["acct": acct, "reason": reason]) }

    // MARK: Sharing

    /// Share with chosen people until it's stopped. Someone who isn't a connection is asked first
    /// and sees nothing until they say yes.
    @discardableResult
    func startShare(_ recipients: [String]) async throws -> ShareAnswer {
        let r = try await backend.call("startShare", ["recipients": recipients, "scope": Self.openScope])
        return ShareAnswer(action: .start, results: r["results"] as? [String: String] ?? [:])
    }

    /// On until stopped. The server also knows "drive" and "hour", for older app builds.
    private static let openScope = "open"

    func say(_ a: ShareAnswer) { say(Reason.answer(a, name: name), error: !a.succeeded) }

    /// Stop sharing with one person, or with everyone.
    func stopShare(_ viewer: String? = nil) async throws {
        _ = try await backend.call("stopShare", viewer.map { ["viewer": $0] } ?? [:])
    }

    func acceptInvite(_ owner: String) async throws { _ = try await backend.call("acceptInvite", ["owner": owner]) }
    func declineInvite(_ owner: String) async throws { _ = try await backend.call("declineInvite", ["owner": owner]) }

    /// Share with the usual audience. Written straight to the database over the open
    /// connection, so it's instant and queued while offline. False when there's no one to share with.
    @discardableResult
    func requestShare() -> Bool {
        let who = audience
        guard !who.isEmpty else { say("No one to share with yet", error: true); return false }
        request(.start, Array(who.prefix(50)))
        return true
    }

    func requestStop() { request(.stop, []) }

    private func request(_ action: PendingShare.Action, _ recipients: [String]) {
        guard let acct = account.acct, let uid else { return }
        let ref = backend.db.reference(withPath: "shareRequests/\(acct)")
        guard let id = ref.childByAutoId().key else { return }
        pending = PendingShare(id: id, action: action)
        if action == .stop { lastSent = nil }
        var body: [String: Any] = ["id": id, "uid": uid, "action": action.rawValue, "ts": serverNow()]
        if action == .start { body["scope"] = Self.openScope }
        if !recipients.isEmpty {
            body["recipients"] = Dictionary(uniqueKeysWithValues: recipients.enumerated().map { ("\($0.offset)", $0.element) })
        }
        ref.setValue(body) { [weak self] error, _ in
            guard let error else { return }
            log("Share request refused: \(error.localizedDescription)")
            MainActor.assumeIsolated { self?.finish(id, ShareAnswer(action: action, error: "failed")) }
        }
        // Online and no answer within 20 s: give the button back so it can be tried again.
        Task { [weak self] in
            repeat { try? await Task.sleep(for: .seconds(20)) } while self?.pending?.id == id && self?.online == false
            self?.finish(id, ShareAnswer(action: action, error: "timeout"))
        }
    }

    private func onShareResult(_ value: Any?) {
        guard let d = value as? [String: Any], let id = d["id"] as? String, let p = pending, p.id == id else { return }
        finish(id, ShareAnswer(action: p.action, results: d["results"] as? [String: String] ?? [:], error: d["error"] as? String))
    }

    private func finish(_ id: String, _ answer: ShareAnswer) {
        guard pending?.id == id else { return }
        pending = nil
        say(answer)
    }

    // MARK: Position

    nonisolated static let minInterval: TimeInterval = 2
    nonisolated static let minDistance: CLLocationDistance = 10
    nonisolated static let heartbeat: TimeInterval = 60
    /// On foot with the phone put away: sending every few steps would keep its radio on for the whole walk.
    nonisolated static let walkingInterval: TimeInterval = 20
    nonisolated static let walkingSpeed: CLLocationSpeed = 3

    /// Seconds since a position was last sent.
    var sinceSent: TimeInterval { lastSent.map { -$0.timestamp.timeIntervalSinceNow } ?? .infinity }

    /// A new fix from Core Location. Leaves the phone only while sharing and publishing.
    func report(fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0 else { return }
        latestFix = fix
        if onScreen { localFix = fix }
        guard isPublisher, pending?.action != .stop else { lastSent = nil; return }
        if Self.shouldSend(fix, after: lastSent, onScreen: onScreen) { publish(fix) }
    }

    /// Real time while driving, quiet while parked. The heartbeat keeps a parked phone
    /// from looking offline to the people it shares with.
    nonisolated static func shouldSend(_ fix: CLLocation, after prev: CLLocation?, onScreen: Bool = true) -> Bool {
        guard let prev else { return true }
        let elapsed = fix.timestamp.timeIntervalSince(prev.timestamp)
        if elapsed >= heartbeat { return true }
        if fix.horizontalAccuracy > prev.horizontalAccuracy * 3 { return false } // much worse fix: wait
        let distance = fix.distance(from: prev)
        guard elapsed >= minInterval, distance >= minDistance else { return false }
        let speed = fix.speed >= 0 ? fix.speed : distance / elapsed
        return onScreen || speed >= walkingSpeed || elapsed >= walkingInterval
    }

    private func publish(_ fix: CLLocation) {
        guard let acct = account.acct, let session, isPublisher else { return }
        lastSent = fix
        // On the server's clock, so a phone whose own clock is wrong still shows as live.
        let ts = min(Int64(fix.timestamp.timeIntervalSince1970 * 1000) + serverOffsetMs, serverNow())
        backend.db.reference(withPath: "publish/\(acct)").setValue([
            "lat": fix.coordinate.latitude, "lng": fix.coordinate.longitude,
            "acc": max(0, fix.horizontalAccuracy), "ts": ts, "sessionId": session.id,
        ]) { [weak self] error, _ in
            if let error { log("Position not accepted: \(error.localizedDescription)"); return }
            MainActor.assumeIsolated { self?.acceptedAt = Date() }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

func log(_ message: String) {
    #if DEBUG
    print("[Convoy] \(message)")
    #endif
}

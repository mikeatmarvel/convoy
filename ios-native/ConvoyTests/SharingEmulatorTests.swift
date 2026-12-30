import CoreLocation
import FirebaseDatabase
import XCTest
@testable import Convoy

/// The app's own store against the repo's real rules and functions on the local emulators:
/// several simulated phones in one process. Skipped unless run with the "Convoy Local" scheme
/// while tools/emulators.sh is running. Never touches a real Firebase project.
@MainActor
final class SharingEmulatorTests: XCTestCase {
    private var stores: [ConvoyStore] = []
    private let config = BackendConfig(emulatorHost: ProcessInfo.processInfo.environment["CONVOY_EMULATOR"])

    override func setUp() async throws {
        try XCTSkipIf(config.emulatorHost == nil, "needs the local emulators")
    }

    override func tearDown() async throws {
        for s in stores { try? await s.stopShare(); s.shutdown() }
        stores = []
    }

    // MARK: Helpers

    private func install() async throws -> ConvoyStore {
        let id = UUID().uuidString.prefix(8).lowercased()
        let backend = Backend(config: config, name: "test-\(id)")
        try? backend.auth.signOut()
        let s = ConvoyStore(backend: backend, defaults: UserDefaults(suiteName: "test-\(id)")!)
        stores.append(s)
        s.start()
        try await wait("signed in") { s.account == .none }
        return s
    }

    private func phone(_ first: String) async throws -> ConvoyStore {
        let s = try await install()
        let handle = "t\(first.lowercased())_\(UUID().uuidString.prefix(8).lowercased())"
        let check = try await s.checkHandle(handle)
        XCTAssertTrue(check.available)
        try await s.createAccount(handle: handle, first: first, last: "Private")
        try await wait("account") { s.profile?.handle == handle && s.myName.last == "Private" }
        return s
    }

    private func newNumber() -> String { "+1555\(Int.random(in: 1_000_000...9_999_999))" }

    /// Asks for a code and reads the text the emulator "sent".
    private func text(_ number: String, _ securer: PhoneSecurer) async throws -> String {
        try await securer.sendCode(to: number)
        let url = URL(string: "http://\(config.emulatorHost!):\(BackendConfig.authPort)/emulator/v1/projects/demo-convoy/verificationCodes")!
        let body = try JSONSerialization.jsonObject(with: try await URLSession.shared.data(from: url).0) as? [String: Any]
        let codes = body?["verificationCodes"] as? [[String: Any]] ?? []
        return try XCTUnwrap(codes.last { $0["phoneNumber"] as? String == number }?["code"] as? String)
    }

    private func connect(_ a: ConvoyStore, _ b: ConvoyStore) async throws {
        try await a.setFollowing(b.account.acct!, true)
        try await b.setFollowing(a.account.acct!, true)
        try await wait("connected") { a.connections.contains(b.account.acct!) && b.connections.contains(a.account.acct!) }
    }

    private func wait(_ what: String, _ seconds: Double = 20, _ ok: @MainActor () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ok() {
            if Date() > end { XCTFail("timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func fix(_ lat: Double, _ lng: Double) -> CLLocation {
        CLLocation(coordinate: .init(latitude: lat, longitude: lng), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())
    }

    /// The emulator's admin access, for moving time along.
    private func admin(_ updates: [String: Any]) async throws {
        var r = URLRequest(url: URL(string: "http://\(config.emulatorHost!):\(BackendConfig.databasePort)/.json?ns=demo-convoy")!)
        r.httpMethod = "PATCH"
        r.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
        r.httpBody = try JSONSerialization.data(withJSONObject: updates)
        let (_, response) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: Tests

    func testShareMoveAndStop() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await connect(al, bea)

        al.report(fix: fix(42.33, -83.05)) // known before sharing starts, and kept on the phone
        XCTAssertTrue(bea.shared.isEmpty)
        al.remember(b, true)
        XCTAssertTrue(al.requestShare())
        XCTAssertTrue(al.sharingShown, "the button flips on the tap")
        try await wait("Bea sees Al") { bea.shared.first?.lat == 42.33 }
        XCTAssertNotNil(al.grants[b])
        try await wait("answer") { al.pending == nil }
        XCTAssertEqual(al.notice?.text, "Bea can see you now")

        // Simulated movement, as CarPlay would show it.
        bea.report(fix: fix(42.33, -83.05))
        try await Task.sleep(for: .seconds(2.1))
        al.report(fix: fix(42.36, -83.05))
        try await wait("the move arrives") { bea.shared.first?.lat == 42.36 }
        let row = try XCTUnwrap(CarPlayModel.build(bea, locationAllowed: true).people.first)
        XCTAssertEqual(row.acct, a)
        XCTAssertEqual(row.title, "Al")
        XCTAssertEqual(row.freshness, "Live")
        XCTAssertEqual(row.meters ?? 0, 3332, accuracy: 15)
        XCTAssertTrue(row.onMap)

        al.requestStop()
        XCTAssertFalse(al.sharingShown)
        try await wait("Bea stops seeing Al") { bea.shared.isEmpty && al.session == nil }
        al.report(fix: fix(42.40, -83.05))
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(bea.shared.isEmpty, "nothing leaves the phone after Stop")
    }

    /// A locked phone that shares keeps its connection, but people driving don't wake it every 2 seconds.
    func testOtherPeoplesPositionsWaitForAScreen() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await connect(al, bea)
        al.report(fix: fix(42.33, -83.05))
        try await al.startShare([b])
        try await bea.startShare([a])
        try await wait("Bea sees Al") { bea.shared.first?.lat == 42.33 }

        bea.onScreen = false
        try await Task.sleep(for: .seconds(2.1))
        al.report(fix: fix(42.36, -83.05))
        bea.report(fix: fix(42.50, -83.05))
        try await wait("Bea still sends hers") { al.shared.first?.lat == 42.50 }
        try await wait("the server has Al's move") { al.acceptedAt != nil }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(bea.shared.first?.lat, 42.33, "nothing arrives with no screen")
        XCTAssertNil(bea.localFix, "nor is Bea's own map redrawn")

        bea.onScreen = true
        XCTAssertEqual(bea.localFix?.coordinate.latitude, 42.50)
        try await wait("the move is there when Bea looks") { bea.shared.first?.lat == 42.36 }
        bea.onScreen = false
        try await al.stopShare()
        bea.onScreen = true
        try await wait("so is Al's stop") { bea.shared.isEmpty }
    }

    /// Siri's own reader, which asks the server each time.
    func testSiriSeesOnlyWhoIsSharingNow() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await connect(al, bea)
        let beas = SharedReader(backend: bea.backend), cys = SharedReader(backend: cy.backend)
        var seen = try await beas.shared().shared
        XCTAssertTrue(seen.isEmpty, "added, but not sharing")
        let known = try await beas.people()
        XCTAssertEqual(known.map(\.name), ["Al"])

        al.report(fix: fix(42.33, -83.05))
        try await al.startShare([b])
        try await wait("Bea sees Al") { bea.shared.first?.lat == 42.33 }
        let answer = try await beas.shared()
        XCTAssertEqual(answer.shared.map(\.owner), [a])
        XCTAssertEqual(Freshness.of(answer.shared[0].ts, now: answer.now), .live)
        seen = try await cys.shared().shared
        XCTAssertTrue(seen.isEmpty, "nobody shares with Cy")

        // The open connection sleeps, as it does in the background. Al pauses meanwhile.
        bea.backend.db.goOffline()
        try await al.stopShare()
        XCTAssertFalse(bea.shared.isEmpty, "the sleeping connection still holds the old position")
        seen = try await beas.shared().shared
        XCTAssertTrue(seen.isEmpty, "Siri doesn't")
        bea.backend.db.goOnline()
    }

    func testRevokeOnePersonOnly() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy")
        try await connect(al, bea); try await connect(al, cy)
        al.report(fix: fix(42.1, -83))
        let answer = try await al.startShare([bea.account.acct!, cy.account.acct!])
        XCTAssertEqual(answer.active.count, 2)
        try await wait("both see Al") { !bea.shared.isEmpty && !cy.shared.isEmpty }
        try await al.stopShare(bea.account.acct!)
        try await wait("Bea doesn't") { bea.shared.isEmpty }
        XCTAssertEqual(Set(al.grants.keys), [cy.account.acct!])
        XCTAssertFalse(cy.shared.isEmpty)
    }

    func testInviteNeedsAcceptingAndCanBeDeclined() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy")
        al.report(fix: fix(42.2, -83))
        let answer = try await al.startShare([bea.account.acct!, cy.account.acct!])
        XCTAssertEqual(answer.invited.count, 2, "not connections: they're asked first")
        try await wait("invites arrive") { bea.invites.count == 1 && cy.invites.count == 1 }
        XCTAssertTrue(bea.shared.isEmpty)
        try await wait("CarPlay lists it once Al's @name is known") { CarPlayModel.build(bea, locationAllowed: true).invites.count == 1 }
        try await bea.acceptInvite(al.account.acct!)
        try await wait("Bea sees Al") { bea.shared.count == 1 && bea.invites.isEmpty }
        try await cy.declineInvite(al.account.acct!)
        try await wait("Cy's invite is gone") { cy.invites.isEmpty && al.invited.isEmpty }
        XCTAssertTrue(cy.shared.isEmpty)
    }

    func testOneTapShareNeverIncludesSomeoneNew() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy")
        let (b, c) = (bea.account.acct!, cy.account.acct!)
        try await connect(al, bea)
        try await connect(al, cy)
        XCTAssertEqual(al.audience, [], "nobody was picked on this phone")
        al.remember(b, true)
        XCTAssertTrue(al.requestShare())
        try await wait("Bea only") { al.grants[b] != nil && al.pending == nil }
        XCTAssertNil(al.grants[c])
    }

    /// Add, approve, share, pause, share again: the whole flow behind + and the Share button.
    func testAddApproveShareAndPause() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await al.connect(b)
        try await wait("asked") { bea.requests == [a] && al.waiting(b) && al.people == [b] }
        XCTAssertNil(al.session, "adding someone shares nothing")

        al.requestShare()
        try await wait("still asking") { al.invited[b] != nil && al.pending == nil }
        al.report(fix: fix(42.33, -83.04))
        XCTAssertTrue(bea.shared.isEmpty, "nothing to see before the yes")
        XCTAssertEqual(bea.requests, [a], "one request, not two")

        try await bea.connect(a)
        try await wait("Bea sees Al") { bea.shared.first?.owner == a && al.grants[b] != nil }
        try await wait("no request left") { bea.requests.isEmpty && bea.people == [a] && !al.waiting(b) }
        XCTAssertNil(bea.session, "approving while paused shares nothing")

        bea.requestShare()
        try await wait("Al's grant") { bea.grants[a] != nil && bea.pending == nil }
        al.requestStop()
        try await wait("paused") { bea.shared.isEmpty && al.grants.isEmpty && al.pending == nil }
        al.requestShare()
        try await wait("on again, same people") { al.grants[b] != nil && al.pending == nil }

        try await al.remove(b)
        try await wait("apart") { al.grants.isEmpty && al.following.isEmpty && al.followers.isEmpty && al.audience.isEmpty && bea.following.isEmpty }
    }

    func testShareBackIsAskedOnceAndNeverAssumed() async throws {
        let a = try await phone("Ann"), b = try await phone("Ben")
        try await connect(a, b)
        let ann = a.account.acct!, ben = b.account.acct!
        try await a.startShare([ben])
        try await wait("sharing") { a.isPublisher }
        a.report(fix: fix(42.3314, -83.0458))
        try await wait("asked") { b.askBack == [ann] }
        XCTAssertFalse(b.isSharing, "being shared with never starts a share")

        try await b.shareBack(ann)
        try await wait("both ways") { b.isPublisher && b.grants[ann] != nil }
        XCTAssertEqual(b.askBack, [])
        try await b.stopShare()
        try await wait("paused") { !b.isSharing }
        XCTAssertEqual(b.askBack, [], "pausing is an answer too")
    }

    func testDeclinedRequestIsNotAskedAgain() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await al.connect(b)
        al.requestShare()
        try await wait("asked") { bea.invites.count == 1 && bea.followers == [a] }
        try await bea.decline(a)
        try await wait("gone on both sides") { bea.requests.isEmpty && al.people.isEmpty && al.audience.isEmpty && !al.isSharing }
        XCTAssertTrue(bea.grants.isEmpty)
    }

    func testApprovingWhileSharingShowsYouAtOnce() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy")
        let (a, b, c) = (al.account.acct!, bea.account.acct!, cy.account.acct!)
        try await connect(al, bea)
        al.remember(b, true)
        al.requestShare()
        try await wait("sharing") { al.grants[b] != nil && al.pending == nil }
        try await cy.connect(a)
        try await wait("asked") { al.requests == [c] }
        XCTAssertNil(al.grants[c])
        try await al.connect(c)
        try await wait("Cy sees Al") { al.grants[c] != nil && al.requests.isEmpty }
    }

    func testSharingStaysOnUntilStopped() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        try await connect(al, bea)
        al.report(fix: fix(42.3, -83))
        try await al.startShare([b])
        try await wait("Bea sees Al") { !bea.shared.isEmpty }
        XCTAssertGreaterThan(try XCTUnwrap(al.grants[b]).expiresAt, al.serverNow() + 10 * 365 * 86_400_000, "no end")

        // A month later (moved along by the emulator's admin access) the next position still arrives.
        let start = al.serverNow() - 30 * 86_400_000
        try await admin(["sessions/\(a)/startedAt": start, "grants/\(a)/\(b)/since": start])
        try await Task.sleep(for: .seconds(2.1))
        al.report(fix: fix(42.31, -83))
        try await wait("still arriving") { bea.shared.first?.lat == 42.31 }
        XCTAssertTrue(al.isSharing)
    }

    func testOfflineAndBack() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        try await connect(al, bea)
        al.report(fix: fix(42.5, -83))

        al.remember(bea.account.acct!, true)
        al.backend.db.goOffline() // a tap in a dead zone waits for the connection
        XCTAssertTrue(al.requestShare())
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(al.pending?.action, .start)
        XCTAssertTrue(bea.shared.isEmpty)
        al.backend.db.goOnline()
        try await wait("starts once back") { bea.shared.first?.lat == 42.5 }

        bea.backend.db.goOffline() // the viewer drops off and catches up
        try await Task.sleep(for: .seconds(2.1))
        al.report(fix: fix(42.6, -83))
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(bea.shared.first?.lat, 42.5)
        bea.refresh()
        try await wait("catches up") { bea.shared.first?.lat == 42.6 }
    }

    func testOthersCantReadAPosition() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), eve = try await phone("Eve")
        try await connect(al, bea)
        al.report(fix: fix(42.7, -83))
        try await al.startShare([bea.account.acct!])
        try await wait("Bea sees Al") { !bea.shared.isEmpty }
        for path in ["publish/\(al.account.acct!)", "feeds/\(bea.account.acct!)", "drivers/\(al.account.acct!)"] {
            do {
                _ = try await eve.backend.db.reference(withPath: path).getData()
                XCTFail("Eve read \(path)")
            } catch {}
        }
        XCTAssertTrue(eve.shared.isEmpty)
    }

    func testDeleteAccount() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let a = al.account.acct!, handle = al.profile!.handle
        try await connect(al, bea)
        al.report(fix: fix(42.9, -83))
        try await al.startShare([bea.account.acct!])
        try await wait("Bea sees Al") { !bea.shared.isEmpty }

        try await al.deleteAccount()
        try await wait("back to choosing an @name") { al.account == .none && al.session == nil }
        XCTAssertFalse(al.isPublisher, "nothing leaves the phone any more")
        try await wait("Al is gone for Bea") { bea.shared.isEmpty && bea.following.isEmpty && bea.followers.isEmpty && bea.profiles[a] == nil }

        let again = try await al.checkHandle(handle)
        XCTAssertTrue(again.available)
        try await al.createAccount(handle: handle, first: "Al", last: "")
        try await wait("starts over") { al.account.acct != nil && al.account.acct != a }
        XCTAssertTrue(al.followers.isEmpty)
    }

    func testNotificationAddressIsKeptWithTheNameAndTakenBack() async throws {
        let al = try await phone("Al")
        let path = "fcmTokens/\(al.uid!)"
        al.alertAddress = "first"
        try await waitForServer(path, ["first"])
        al.alertAddress = "second" // iOS gave this phone a new one
        try await waitForServer(path, ["second"])
        try await al.deleteAccount()
        try await waitForServer(path, [])
        let handle = "tal_\(UUID().uuidString.prefix(8).lowercased())"
        try await wait("no name") { al.account == .none }
        try await al.createAccount(handle: handle, first: "Al", last: "")
        try await waitForServer(path, ["second"]) // a new name on the same phone
        al.alertAddress = nil // notifications turned off
        try await waitForServer(path, [])
    }

    func testAnswersFromANotification() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea"), cy = try await phone("Cy"), dee = try await phone("Dee")
        let (a, b, c, d) = (al.account.acct!, bea.account.acct!, cy.account.acct!, dee.account.acct!)

        // Not sharing: approving connects them and shares nothing.
        try await bea.setFollowing(a, true)
        try await al.answerRequest(b, yes: true)
        try await wait("connected") { al.connections.contains(b) && bea.connections.contains(a) }
        XCTAssertTrue(al.chosen.contains(b))
        XCTAssertNil(al.session)
        XCTAssertTrue(bea.shared.isEmpty)

        // Sharing: the next person sees Al at once, as when approving on the screen.
        al.report(fix: fix(42.33, -83.05))
        try await al.startShare([b])
        try await wait("Bea sees Al") { !bea.shared.isEmpty }
        try await cy.setFollowing(a, true)
        try await al.answerRequest(c, yes: true)
        try await wait("Cy sees Al") { cy.shared.first?.owner == a }

        // No thanks takes the request away and shares nothing.
        try await dee.setFollowing(a, true)
        try await wait("Dee asks") { al.requests.contains(d) }
        try await al.answerRequest(d, yes: false)
        try await wait("no request") { !al.requests.contains(d) && !dee.following.contains(a) }
        XCTAssertTrue(dee.shared.isEmpty)

        // Taken back before the answer: approving doesn't turn into asking them.
        try await al.answerRequest(d, yes: true)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(al.following.contains(d))
        // Someone already approved isn't removed by an old notification.
        try await al.answerRequest(b, yes: false)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(al.connections.contains(b))
    }

    func testApprovingAnOfferFromANotification() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let (a, b) = (al.account.acct!, bea.account.acct!)
        bea.report(fix: fix(42.5, -83))
        try await bea.startShare([a])
        try await wait("offer") { al.requests.contains(b) }
        try await al.answerRequest(b, yes: true)
        try await wait("Al sees Bea") { al.shared.first?.owner == b }
        XCTAssertTrue(al.following.contains(b))
        XCTAssertNil(al.session, "Al still shares nothing")
    }

    /// Waits until the keys at a path only the server can read are these.
    private func waitForServer(_ path: String, _ keys: Set<String>) async throws {
        var r = URLRequest(url: URL(string: "http://\(config.emulatorHost!):\(BackendConfig.databasePort)/\(path).json?ns=demo-convoy")!)
        r.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
        let end = Date().addingTimeInterval(20)
        while true {
            let (data, _) = try await URLSession.shared.data(for: r)
            let now = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? [String: Any] ?? [:]
            if Set(now.keys) == keys { return }
            if Date() > end { XCTFail("timed out: \(path) is \(now.keys), not \(keys)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func testSearchBlockAndSecure() async throws {
        let al = try await phone("Al"), bea = try await phone("Bea")
        let search = PeopleSearch(store: al)
        let handle = bea.profile!.handle
        try await Task.sleep(for: .seconds(2)) // the index follows the profile
        search.query = "@" + String(handle.prefix(9))
        try await wait("found") { search.results.contains { $0.acct == bea.account.acct! } }

        try await connect(al, bea)
        al.report(fix: fix(42.8, -83))
        try await al.startShare([bea.account.acct!])
        try await wait("Bea sees Al") { !bea.shared.isEmpty }
        try await bea.block(al.account.acct!)
        try await wait("blocking ends it") { bea.shared.isEmpty && al.session == nil && al.connections.isEmpty }

        XCTAssertEqual(al.security?.secured, false)
        let securer = PhoneSecurer(store: al)
        let number = newNumber()
        let sms = try await text(number, securer)
        try await securer.confirm(sms: sms)
        try await wait("secured") { al.security?.secured == true }
        XCTAssertNotNil(al.account.acct, "still signed in as this phone")
    }

    func testNameComesBackAfterReinstalling() async throws {
        let old = try await phone("Al"), bea = try await phone("Bea")
        let acct = old.account.acct!, handle = old.profile!.handle
        try await connect(old, bea)
        let number = newNumber()
        let keeper = PhoneSecurer(store: old)
        try await keeper.confirm(sms: try await text(number, keeper))
        try await old.startShare([bea.account.acct!])
        try await wait("sharing") { old.session != nil }

        let fresh = try await install() // the same person's phone, knowing nothing
        let taken = try await fresh.checkHandle(handle)
        XCTAssertEqual(taken.reason, "taken")
        let securer = PhoneSecurer(store: fresh)
        let kept = try await securer.findNames(sms: try await text(number, securer))
        XCTAssertEqual(kept.names, [handle])
        try await fresh.reclaim(handle, code: kept.code)
        try await wait("the name is back, with its people") {
            fresh.account.acct == acct && fresh.profile?.handle == handle && fresh.connections.contains(bea.account.acct!)
                && fresh.security?.secured == true
        }
        XCTAssertNil(fresh.session, "not sharing until asked to")
        try await wait("the old install let go") { old.account == .none }

        let stranger = PhoneSecurer(store: fresh)
        let none = try await stranger.findNames(sms: try await text(newNumber(), stranger))
        XCTAssertEqual(none.names, [])
    }
}

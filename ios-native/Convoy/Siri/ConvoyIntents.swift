import AppIntents

// "Where is Sarah in Convoy?" and "Who's sharing with me in Convoy?", for Siri, Shortcuts and
// Spotlight. They only read, and only what the screens already show. Siri asks for the phone to be
// unlocked first: the answer is where someone is.
//
// Plain App Shortcuts on purpose. Marking an intent as a Siri AI tool (iOS 27.3) turns App
// Shortcuts off in Siri, and Siri AI tools don't work in App Store builds yet.

struct PersonEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Person"
    static let defaultQuery = PersonQuery()

    let id: String
    let name: String
    let handle: String

    init(_ s: SharedReader.Someone) { id = s.acct; name = s.name; handle = s.handle }

    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)", subtitle: "@\(handle)") }
}

struct PersonQuery: EntityStringQuery {
    func entities(for ids: [String]) async throws -> [PersonEntity] {
        try await Siri.reader().someone(ids).map(PersonEntity.init)
    }

    func entities(matching text: String) async throws -> [PersonEntity] {
        try await Siri.reader().people()
            .filter { PeopleSearch.matches(PeopleSearch.token(text), handle: $0.handle, first: $0.first) }
            .map(PersonEntity.init)
    }

    /// Also the names Siri listens for in the phrases below.
    func suggestedEntities() async throws -> [PersonEntity] {
        try await Siri.reader().people().map(PersonEntity.init)
    }
}

struct WhereIsIntent: AppIntent {
    static let title: LocalizedStringResource = "Where Someone Is"
    static let description = IntentDescription("Says where someone who shares with you in Convoy is.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Person", requestValueDialog: "Who do you want to find?")
    var person: PersonEntity

    static var parameterSummary: some ParameterSummary { Summary("Where is \(\.$person)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = await Siri.say {
            let answer = try await Siri.reader().shared()
            let s = answer.shared.first { $0.owner == person.id }
            var place: String?
            if let s, Freshness.of(s.ts, now: answer.now) != .offline { place = await Spoken.place(s) }
            return Spoken.whereabouts(person.name, s, now: answer.now, place: place)
        }
        return .result(dialog: "\(text)")
    }
}

struct WhosSharingIntent: AppIntent {
    static let title: LocalizedStringResource = "Who's Sharing With Me"
    static let description = IntentDescription("Says who is sharing with you in Convoy.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = await Siri.say {
            let reader = await Siri.reader()
            let people = try await reader.someone(try await reader.shared().shared.map(\.owner))
            return Spoken.sharing(people.map(\.name).sorted())
        }
        return .result(dialog: "\(text)")
    }
}

struct ConvoyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: WhereIsIntent(), phrases: [
            "Where is \(\.$person) in \(.applicationName)",
            "Where's \(\.$person) in \(.applicationName)",
            "Where is \(\.$person) on \(.applicationName)",
            "Find \(\.$person) in \(.applicationName)",
            "Ask \(.applicationName) where \(\.$person) is",
            "Find someone in \(.applicationName)",
        ], shortTitle: "Find Someone", systemImageName: "mappin.and.ellipse")
        AppShortcut(intent: WhosSharingIntent(), phrases: [
            "Who's sharing with me in \(.applicationName)",
            "Who is sharing with me in \(.applicationName)",
            "Who's sharing in \(.applicationName)",
        ], shortTitle: "Who's Sharing", systemImageName: "person.2.fill")
    }
}

enum Siri {
    @MainActor static func reader() -> SharedReader { SharedReader(backend: AppServices.shared.store.backend) }

    /// Plain words when the question can't be answered, never an old answer.
    static func say(_ answer: () async throws -> String) async -> String {
        do { return try await answer() } catch SharedReader.Failure.noName { return "Open Convoy and choose your @name first." } catch {
            return "I can't reach Convoy right now. Try again in a moment."
        }
    }
}

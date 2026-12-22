import SwiftUI

/// First run: what Convoy is, then name this iPhone, keep the name with a phone number, and last
/// the location and notification prompts, so people know what they're saying yes to. No email or password: this
/// phone is the sign-in, the same as in the car.
struct OnboardingView: View {
    private enum Step: Int { case welcome, how, handle, mine, name, keep, location, alerts }

    /// True from the moment the name is claimed until the last step, which keeps this on screen.
    @Binding var settingUp: Bool
    @Environment(ConvoyStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(RequestAlerts.self) private var alerts
    @State private var step = Step.welcome
    @State private var handle = ""
    @State private var first = ""
    @State private var last = ""
    @State private var check: HandleCheck?
    /// A free name close to the one that's taken.
    @State private var suggestion: String?
    @State private var checkFailed = false
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    private enum Field { case handle, first, last }

    var body: some View {
        Group {
            switch step {
            case .welcome: welcome
            case .how: how
            case .handle: handleStep
            case .name: nameStep
            case .mine:
                GetNameBackView(wanted: wanted, settingUp: $settingUp, back: { step = .handle }, done: askLocation)
            case .keep: KeepNameView(skippable: true, done: askLocation)
            case .location: LocationAsk(done: askAlerts)
            case .alerts: AlertsAsk(done: finish)
            }
        }
        .background(Color.surface)
        .onChange(of: store.account) { _, a in // the name went back to being free while this waited
            if a == .none, step == .keep || step == .location || step == .alerts { step = .handle; settingUp = false }
        }
    }

    private func askLocation() { if location.authorization == .notDetermined { step = .location } else { askAlerts() } }
    private func askAlerts() { if alerts.canAsk { step = .alerts } else { finish() } }
    private func finish() { settingUp = false }

    private var welcome: some View {
        Page(title: "Your people, on the road.",
             text: "See family and friends on the map when they choose to share with you. You choose who sees you, and you can stop any time.") {
        } action: {
            Button("Get started") { step = .how }.buttonStyle(PrimaryButton()).accessibilityIdentifier("get-started")
        }
    }

    private var how: some View {
        Page(title: "How Convoy works") {
            row("iphone", "Name this iPhone", "People find you by your @name.")
            row("person.2.fill", "Add your people", "Once they say yes, you can see each other on the map.")
            row("playpause.fill", "Share and pause with one tap", "Nobody sees you while you're paused.")
        } action: {
            Button("Continue") { step = .handle }.buttonStyle(PrimaryButton()).accessibilityIdentifier("how-continue")
        }
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.brand).frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).text(.title).foregroundStyle(Color.ink)
                Text(text).text(.body).foregroundStyle(Color.inkMuted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Name this iPhone

    private var handleStep: some View {
        Page(title: "Name this iPhone",
             text: "This is how people find you, like @mja13. When this iPhone is connected to your car with CarPlay, the car shows up on the map with this name.") {
            InputField("@name", text: $handle, focused: focus == .handle)
                .focused($focus, equals: .handle)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .onSubmit { if available { next() } }
                .accessibilityIdentifier("handle")
            status
        } action: {
            Button("Continue", action: next).buttonStyle(PrimaryButton()).disabled(!available).accessibilityIdentifier("continue")
        }
        .onAppear { focus = .handle }
        .task(id: handle) {
            check = nil; checkFailed = false; suggestion = nil
            guard clean.count >= 3 else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do {
                let c = try await store.checkHandle(handle)
                check = c
                if c.reason == "taken" { suggestion = await free(like: clean) }
            } catch { if !Task.isCancelled { checkFailed = true } }
        }
    }

    private var clean: String { handle.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "@", with: "").lowercased() }
    private var available: Bool { check?.available == true }
    /// The taken name that was typed, which may well be this person's own.
    private var wanted: String? { check?.reason == "taken" ? check?.handle ?? clean : nil }

    private func free(like name: String) async -> String? {
        for other in ["\(name).car", "\(name)_1"] where other.count <= 20 {
            if Task.isCancelled { return nil }
            if (try? await store.checkHandle(other))?.available == true { return other }
        }
        return nil
    }

    @ViewBuilder private var status: some View {
        if let check {
            Text(check.available ? "@\(check.handle ?? clean) is free" : Reason.handle(check.reason, check.handle ?? clean))
                .text(.status).foregroundStyle(check.available ? Color.success : Color.danger)
            if let wanted { mine("@\(wanted) is mine") }
            if let suggestion {
                Button("Try @\(suggestion)") { handle = suggestion }.buttonStyle(TonalButton()).accessibilityIdentifier("suggestion")
            }
        } else if checkFailed {
            Text(Reason.handle(nil, clean)).text(.status).foregroundStyle(Color.danger)
        } else {
            Text("Letters, numbers, _ and . · 3 to 20 characters").text(.status).foregroundStyle(Color.inkMuted)
            if clean.isEmpty { mine("I already have a name") }
        }
    }

    private func mine(_ title: String) -> some View {
        Button(title) { step = .mine }.buttonStyle(TonalButton()).accessibilityIdentifier("mine")
    }

    private func next() { step = .name }

    // MARK: Your name

    private var nameStep: some View {
        Page(title: "What should people call you?",
             text: "Optional. People see your first name next to @\(clean). Your last name stays private.") {
            InputField("First name", text: $first, focused: focus == .first).focused($focus, equals: .first)
                .textContentType(.givenName).submitLabel(.next).onSubmit { focus = .last }.accessibilityIdentifier("first")
            InputField("Last name", text: $last, focused: focus == .last).focused($focus, equals: .last)
                .textContentType(.familyName).submitLabel(.done).onSubmit(create)
            if let problem { Text(problem).text(.status).foregroundStyle(Color.danger) }
            Button("Change @\(clean)") { step = .handle }.buttonStyle(TonalButton()).disabled(busy)
        } action: {
            Button(action: create) { if busy { ProgressView().tint(Color.onBrand) } else { Text("Continue") } }
                .buttonStyle(PrimaryButton()).disabled(busy).accessibilityIdentifier("create")
        }
        .onAppear { focus = .first }
    }

    private func create() {
        guard !busy else { return }
        busy = true; problem = nil
        settingUp = true
        Task {
            defer { busy = false }
            do {
                try await store.createAccount(handle: handle, first: first, last: last)
                step = .keep
            } catch {
                settingUp = false
                if (error as? CallFailed)?.reason == "taken" {
                    check = HandleCheck(available: false, handle: clean, reason: "taken"); step = .handle
                } else { problem = "That didn't work. Check your connection and try again." }
            }
        }
    }
}

/// One idea per screen: a title, a line or two, and the next step at the bottom, above the keyboard.
struct Page<Content: View, Action: View>: View {
    let title: String
    var text: String?
    @ViewBuilder let content: Content
    @ViewBuilder let action: Action

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).text(.display).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                if let text { Text(text).text(.body).foregroundStyle(Color.inkMuted) }
                content
            }
            .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 16)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .clipped() // scrolled text stays out from under the clock
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) { action }
                .padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: 520).frame(maxWidth: .infinity).background(Color.surface)
        }
        .background(Color.surface)
    }
}

struct InputField: View {
    let title: String
    @Binding var text: String
    let focused: Bool

    init(_ title: String, text: Binding<String>, focused: Bool) { self.title = title; _text = text; self.focused = focused }

    var body: some View {
        TextField(title, text: $text)
            .text(.titleLg)
            .padding(.horizontal, 16).frame(minHeight: 60)
            .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(focused ? Color.brand : Color.hairline, lineWidth: focused ? 2 : 1))
    }
}

/// "Keep @mja13 yours": a phone number, checked by text message. Same server flow as the car's QR
/// code page. Used in onboarding, from the home screen and in Settings.
struct KeepNameView: View {
    var skippable = false
    let done: () -> Void
    @Environment(ConvoyStore.self) private var store
    @State private var skipping = false

    private var name: String { store.profile?.at ?? "your @name" }

    var body: some View {
        if skipping { skip } else {
            PhoneCheck(title: "Keep \(name) yours",
                       text: "If you get a new iPhone or reinstall Convoy, your phone number brings \(name) back. It's never shown to anyone, and nobody can find you by it.",
                       note: "One number can keep up to 5 names, like this iPhone and your car.",
                       other: skippable ? "Not now" : nil, onOther: { skipping = true }) { code in
                try await AppServices.shared.securer.confirm(sms: code)
                store.say("\(name) is yours to keep")
                done()
            }
        }
    }

    private var skip: some View {
        Page(title: "Skip for now?", text: "We'll hold \(name) for 10 minutes. After that someone else can take it.") {
        } action: {
            Button("Add my number") { skipping = false }.buttonStyle(PrimaryButton())
            Button("Skip anyway", action: done).buttonStyle(TonalButton()).accessibilityIdentifier("skip-anyway")
        }
    }
}

/// After a reinstall or on a new iPhone: the number that keeps a name brings it back, people and all.
struct GetNameBackView: View {
    /// The name that was typed and is taken, if that's how they got here.
    let wanted: String?
    @Binding var settingUp: Bool
    let back: () -> Void
    let done: () -> Void
    @Environment(ConvoyStore.self) private var store
    @State private var found: KeptNames?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        if let found { pick(found) } else {
            PhoneCheck(title: wanted.map { "Get @\($0) back" } ?? "Get your name back",
                       text: "Use the phone number you kept it with. We'll text you a code.",
                       other: "Choose a different name", onOther: back) { code in
                let names = try await AppServices.shared.securer.findNames(sms: code)
                if let wanted, names.names.contains(wanted) {
                    // If taking it fails, the list below offers it again: the texted code is used up.
                    do { try await take(wanted, names) } catch { problem = PhoneSecurer.message(error); found = names }
                } else { found = names }
            }
        }
    }

    @ViewBuilder private func pick(_ kept: KeptNames) -> some View {
        if kept.names.isEmpty {
            Page(title: "No name with that number", text: "Names kept with a different number, or used by a car, don't show up here.") {
            } action: {
                Button("Try another number") { found = nil }.buttonStyle(PrimaryButton())
                Button("Choose a new name", action: back).buttonStyle(TonalButton())
            }
        } else {
            Page(title: "Which one is this iPhone?", text: "The name moves here with your people. If it's on another iPhone, it leaves that one.") {
                if let wanted, !kept.names.contains(wanted) {
                    Text("@\(wanted) isn't kept with that number.").text(.status).foregroundStyle(Color.inkMuted)
                }
                if let problem { Text(problem).text(.status).foregroundStyle(Color.danger) }
                ForEach(kept.names, id: \.self) { name in
                    Button("@\(name)") { choose(name, kept) }.buttonStyle(TonalButton()).disabled(busy)
                }
            } action: {
                Button("Choose a new name", action: back).buttonStyle(TonalButton()).disabled(busy)
            }
        }
    }

    private func choose(_ name: String, _ kept: KeptNames) {
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do { try await take(name, kept) } catch {
                problem = PhoneSecurer.message(error)
                if (error as? CallFailed)?.reason == "expired" { found = nil }
            }
        }
    }

    private func take(_ name: String, _ kept: KeptNames) async throws {
        settingUp = true // stay in these screens once the name lands on this iPhone
        do { try await store.reclaim(name, code: kept.code) } catch { settingUp = false; throw error }
        store.say("Welcome back, @\(name)")
        done()
    }
}

/// A phone number, then the code texted to it. `confirm` gets the code.
struct PhoneCheck: View {
    let title: String
    let text: String
    var note: String?
    /// The quieter button under "Text me a code".
    var other: String?
    var onOther: () -> Void = {}
    let confirm: (String) async throws -> Void
    @Environment(ConvoyStore.self) private var store
    @State private var number = ""
    @State private var code = ""
    @State private var sentTo: String?
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool
    @FocusState private var codeFocused: Bool

    var body: some View {
        if let sentTo { enterCode(sentTo) } else { enterNumber }
    }

    private var enterNumber: some View {
        Page(title: title, text: text) {
            Text("Your phone number").text(.label).foregroundStyle(Color.inkMuted)
            InputField("(313) 555-0123", text: $number, focused: focused).focused($focused)
                .keyboardType(.phonePad).textContentType(.telephoneNumber)
                .accessibilityLabel("Your phone number").accessibilityIdentifier("phone-number")
            if let note { Text(note).text(.status).foregroundStyle(Color.inkMuted) }
            trouble
        } action: {
            submitButton("Text me a code", ready: PhoneSecurer.e164(number) != nil) {
                guard let e164 = PhoneSecurer.e164(number) else { return }
                try await AppServices.shared.securer.sendCode(to: e164)
                code = ""; sentTo = e164
            }
            if let other { Button(other, action: onOther).buttonStyle(TonalButton()).disabled(busy).accessibilityIdentifier("not-now") }
        }
        .onAppear { focused = true }
    }

    private func enterCode(_ to: String) -> some View {
        Page(title: "Enter the code", text: "We texted it to \(PhoneSecurer.display(to)).") {
            InputField("6-digit code", text: $code, focused: codeFocused).focused($codeFocused)
                .keyboardType(.numberPad).textContentType(.oneTimeCode).accessibilityIdentifier("sms-code")
            trouble
            Button("Send it again") { run { try await AppServices.shared.securer.sendCode(to: to); store.say("Code sent") } }
                .buttonStyle(TonalButton()).disabled(busy)
            Button("Use a different number") { sentTo = nil; problem = nil }.buttonStyle(TonalButton()).disabled(busy)
        } action: {
            submitButton("Continue", ready: code.count == 6) { try await confirm(code) }
        }
        .onAppear { codeFocused = true }
    }

    @ViewBuilder private var trouble: some View {
        if let problem { Text(problem).text(.status).foregroundStyle(Color.danger) }
    }

    private func submitButton(_ title: String, ready: Bool, _ work: @escaping () async throws -> Void) -> some View {
        Button { run(work) } label: { if busy { ProgressView().tint(Color.onBrand) } else { Text(title) } }
            .buttonStyle(PrimaryButton()).disabled(busy || !ready).accessibilityIdentifier("secure-submit")
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { problem = PhoneSecurer.message(error) }
        }
    }
}

/// What Convoy does with your location, right before iOS asks. The choice itself is iOS's, as
/// Apple wants it: this screen only leads on to it.
struct LocationAsk: View {
    let done: () -> Void
    @Environment(LocationService.self) private var location
    @Environment(\.openURL) private var openURL

    var body: some View {
        if location.refused {
            Page(title: "Convoy can't use your location", text: "To share, turn on location for Convoy in Settings.") {
            } action: {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(PrimaryButton())
                Button("Not now", action: done).buttonStyle(TonalButton())
            }
            .onChange(of: location.authorization) { _, _ in done() }
        } else {
            Page(title: "Share where you are?",
                 text: "Convoy only sends your location to people you share with. Until you do, nobody sees you.") {
            } action: {
                Button("Continue") { location.askPermission() }.buttonStyle(PrimaryButton()).accessibilityIdentifier("allow-location")
            }
            .onChange(of: location.authorization) { _, _ in done() }
        }
    }
}

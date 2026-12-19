import SwiftUI

/// First run: choose an @name, add a name if you like. No account, email or password: this phone
/// is the sign-in, the same as in the car.
struct OnboardingView: View {
    private enum Step { case handle, name }

    @Environment(ConvoyStore.self) private var store
    @State private var step = Step.handle
    @State private var handle = ""
    @State private var first = ""
    @State private var last = ""
    @State private var check: HandleCheck?
    @State private var checkFailed = false
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    private enum Field { case handle, first, last }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Convoy").text(.title).foregroundStyle(Color.brand).padding(.top, 24)
                switch step {
                case .handle: handleStep
                case .name: nameStep
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .clipped() // scrolled text stays out from under the clock
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { // stays above the keyboard
            action.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: 520).frame(maxWidth: .infinity).background(Color.surface)
        }
        .background(Color.surface)
    }

    @ViewBuilder private var action: some View {
        switch step {
        case .handle:
            VStack(alignment: .leading, spacing: 12) {
                status
                Button("Continue", action: next).buttonStyle(PrimaryButton()).disabled(!available).accessibilityIdentifier("continue")
            }
        case .name:
            Button(action: create) {
                if busy { ProgressView().tint(Color.onBrand) } else { Text("Create @\(clean)") }
            }
            .buttonStyle(PrimaryButton()).disabled(busy).accessibilityIdentifier("create")
        }
    }

    private var handleStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose your @name").text(.display).foregroundStyle(Color.ink)
            Text("It's how people find you. Nobody sees where you are until you share with them.").text(.body).foregroundStyle(Color.inkMuted)
            field("@name", text: $handle, .handle)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .onSubmit { if available { next() } }
                .accessibilityIdentifier("handle")
        }
        .onAppear { focus = .handle }
        .task(id: handle) {
            check = nil; checkFailed = false
            guard clean.count >= 3 else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do { check = try await store.checkHandle(handle) } catch { if !Task.isCancelled { checkFailed = true } }
        }
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What's your name?").text(.display).foregroundStyle(Color.ink)
            Text("Optional. Others see only your first name. Your last name stays private.").text(.body).foregroundStyle(Color.inkMuted)
            field("First name", text: $first, .first).textContentType(.givenName).submitLabel(.next).onSubmit { focus = .last }
                .accessibilityIdentifier("first")
            field("Last name", text: $last, .last).textContentType(.familyName).submitLabel(.done).onSubmit(create)
            if let problem { Text(problem).text(.status).foregroundStyle(Color.danger) }
            Button("Back") { step = .handle }.buttonStyle(TonalButton()).disabled(busy)
        }
        .onAppear { focus = .first }
    }

    private var clean: String { handle.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "@", with: "").lowercased() }
    private var available: Bool { check?.available == true }

    @ViewBuilder private var status: some View {
        if let check {
            Text(check.available ? "@\(check.handle ?? clean) is available" : Reason.handle(check.reason, check.handle ?? clean))
                .text(.status).foregroundStyle(check.available ? Color.success : Color.danger)
        } else if checkFailed {
            Text(Reason.handle(nil, clean)).text(.status).foregroundStyle(Color.danger)
        } else {
            Text("Letters, numbers, _ and . · 3 to 20 characters").text(.status).foregroundStyle(Color.inkMuted)
        }
    }

    private func field(_ title: String, text: Binding<String>, _ id: Field) -> some View {
        TextField(title, text: text)
            .text(.titleLg)
            .focused($focus, equals: id)
            .padding(.horizontal, 16).frame(minHeight: 60)
            .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(focus == id ? Color.brand : Color.hairline, lineWidth: focus == id ? 2 : 1))
    }

    private func next() { step = .name }

    private func create() {
        guard !busy else { return }
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do { try await store.createAccount(handle: handle, first: first, last: last) } catch {
                let reason = (error as? CallFailed)?.reason
                if reason == "taken" { check = HandleCheck(available: false, handle: clean, reason: "taken"); step = .handle }
                else { problem = "Couldn't set up your @name. Try again." }
            }
        }
    }
}

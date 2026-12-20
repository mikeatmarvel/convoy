import FirebaseAuth
import FirebaseCore
import FirebaseFunctions
import Foundation

/// Secures this phone's @name with a verified phone number, using the server's existing flow:
/// the device asks for a code (`startSecure`) and someone signed in with a verified phone
/// redeems it (`completeSecure`). On the car that second step is a web page opened by QR code;
/// here it happens in the app.
///
/// The phone sign-in uses its own FirebaseApp, so it never replaces the anonymous sign-in that
/// is this device's Convoy credential, and it works for a number that secures several @names.
@MainActor
final class PhoneSecurer {
    private let store: ConvoyStore
    private lazy var backend: Backend = {
        let b = Backend(config: store.backend.config, name: "phone-verification")
        if b.config.emulatorHost != nil { b.auth.settings?.isAppVerificationDisabledForTesting = true }
        return b
    }()
    private var verificationID: String?

    init(store: ConvoyStore) { self.store = store }

    func canHandle(_ url: URL) -> Bool { backend.auth.canHandle(url) }

    /// US numbers by default: "(313) 555-0123" → "+13135550123". Nil when it can't be a number.
    nonisolated static func e164(_ raw: String) -> String? {
        let digits = raw.filter(\.isASCIIDigit)
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("+") { return (8...15).contains(digits.count) ? "+\(digits)" : nil }
        if digits.count == 10 { return "+1\(digits)" }
        if digits.count == 11, digits.hasPrefix("1") { return "+\(digits)" }
        return nil
    }

    /// "+12485550123" → "(248) 555-0123"; other countries as they are.
    nonisolated static func display(_ e164: String) -> String {
        guard e164.hasPrefix("+1"), e164.count == 12 else { return e164 }
        let d = Array(e164.dropFirst(2))
        return "(\(String(d[0..<3]))) \(String(d[3..<6]))-\(String(d[6...]))"
    }

    func sendCode(to number: String) async throws {
        verificationID = try await PhoneAuthProvider.provider(auth: backend.auth).verifyPhoneNumber(number, uiDelegate: nil)
    }

    /// Keeps this phone's name with the number the code was texted to.
    func confirm(sms: String) async throws {
        try await signedIn(sms) {
            let r = try await store.backend.call("startSecure")
            guard r["secured"] as? Bool != true, let code = r["code"] as? String else { return }
            _ = try await backend.call("completeSecure", ["code": code])
        }
    }

    /// The names that number already keeps, and the code that lets this phone take one back.
    func findNames(sms: String) async throws -> KeptNames {
        try await signedIn(sms) {
            let r = try await backend.call("findNames")
            return KeptNames(names: r["names"] as? [String] ?? [], code: r["code"] as? String ?? "")
        }
    }

    private func signedIn<T>(_ sms: String, _ work: () async throws -> T) async throws -> T {
        guard let verificationID else { throw CallFailed(reason: "expired", message: "Ask for a new code.") }
        let credential = PhoneAuthProvider.provider(auth: backend.auth).credential(withVerificationID: verificationID, verificationCode: sms)
        _ = try await backend.auth.signIn(with: credential)
        defer { try? backend.auth.signOut() } // the number's job is done; don't stay signed in with it
        return try await work()
    }

    static func message(_ error: Error) -> String {
        switch (error as? CallFailed)?.reason {
        case "expired": return "That took too long. Try again."
        case "released": return "That name went back to being free. Choose one again."
        case "not-yours": return "That name isn't kept with this number."
        case "has-account": return "This iPhone already has a name."
        case "too-many": return "This number already keeps 5 names, the most it can."
        default: break
        }
        switch AuthErrorCode(rawValue: (error as NSError).code) {
        case .invalidVerificationCode: return "That code didn't work. Check the text and try again."
        case .invalidPhoneNumber, .missingPhoneNumber: return "Check the number and try again."
        case .tooManyRequests, .quotaExceeded: return "Too many tries. Wait a few minutes and try again."
        case .networkError: return "Can't reach Convoy. Check your connection."
        default: return "Something went wrong. Try again."
        }
    }
}

struct KeptNames: Equatable {
    let names: [String]
    let code: String
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

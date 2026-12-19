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

    func sendCode(to number: String) async throws {
        verificationID = try await PhoneAuthProvider.provider(auth: backend.auth).verifyPhoneNumber(number, uiDelegate: nil)
    }

    func confirm(sms: String) async throws {
        guard let verificationID else { return }
        let credential = PhoneAuthProvider.provider(auth: backend.auth).credential(withVerificationID: verificationID, verificationCode: sms)
        _ = try await backend.auth.signIn(with: credential)
        defer { try? backend.auth.signOut() } // the number's job is done; don't stay signed in with it
        let r = try await store.backend.call("startSecure")
        guard r["secured"] as? Bool != true, let code = r["code"] as? String else { return }
        _ = try await backend.call("completeSecure", ["code": code])
    }

    static func message(_ error: Error) -> String {
        switch (error as? CallFailed)?.reason {
        case "expired": return "That took too long. Try again."
        case "released": return "That @name was released. Choose one again."
        case "too-many": return "This number already secures the most @names allowed."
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

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

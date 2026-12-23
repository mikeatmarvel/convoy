import FirebaseAuth
import FirebaseCore
import FirebaseDatabase
import FirebaseFunctions
import Foundation

/// Where Convoy's server is: the real Firebase project, or the emulators on this Mac.
///
/// The emulators use their own project ID (`demo-convoy`), which Firebase guarantees can never
/// reach a real project, so a local run can't touch production people or data.
struct BackendConfig {
    let emulatorHost: String?

    static let authPort = 9109
    static let databasePort = 9010
    static let functionsPort = 5011

    /// Set by the "Convoy Local" scheme, or saved with `defaults write` so a launch from the icon or
    /// from CarPlay stays local too (see README). Never honored in a release build.
    static var current: BackendConfig {
        #if DEBUG
        return BackendConfig(emulatorHost: ProcessInfo.processInfo.environment["CONVOY_EMULATOR"]
            ?? UserDefaults.standard.string(forKey: "CONVOY_EMULATOR"))
        #else
        return BackendConfig(emulatorHost: nil)
        #endif
    }

    var options: FirebaseOptions {
        if let host = emulatorHost {
            // The app ID only has to match the phone sign-in URL scheme in Info.plist; with a fake key
            // and project, and every service pointed at `host`, it reaches nothing real.
            let o = FirebaseOptions(googleAppID: "1:1088157819672:ios:20117ba90110add8af346d", gcmSenderID: "1088157819672")
            o.apiKey = "AIzaSyLOCAL-EMULATOR-ONLY-0000000000000"
            o.projectID = "demo-convoy"
            o.bundleID = "com.marvelapps.convoy"
            o.databaseURL = "http://\(host):\(Self.databasePort)?ns=demo-convoy"
            return o
        }
        // The same iOS app registration the Flutter app uses (app/lib/firebase_options.dart).
        let o = FirebaseOptions(googleAppID: "1:1088157819672:ios:20117ba90110add8af346d", gcmSenderID: "1088157819672")
        o.apiKey = "AIzaSyC8NWj2HzqO-SOj1haNNQqKDiMXN8fWk0Q"
        o.projectID = "convoy-c1dbd"
        o.bundleID = "com.marvelapps.convoy"
        o.databaseURL = "https://convoy-c1dbd-default-rtdb.firebaseio.com"
        o.storageBucket = "convoy-c1dbd.firebasestorage.app"
        return o
    }
}

/// One signed-in device's connection to Convoy: auth, database and functions from one FirebaseApp.
@MainActor
final class Backend {
    let app: FirebaseApp
    let auth: Auth
    let db: Database
    let functions: Functions
    let config: BackendConfig

    /// `name` nil is the app's own connection. Tests open several, one per simulated device.
    init(config: BackendConfig, name: String? = nil) {
        self.config = config
        // Sign-ins are kept per app name, so a local one is never offered to the real server.
        if let name = name ?? (config.emulatorHost == nil ? nil : "local") {
            if FirebaseApp.app(name: name) == nil { FirebaseApp.configure(name: name, options: config.options) }
            app = FirebaseApp.app(name: name)!
        } else {
            if FirebaseApp.app() == nil { FirebaseApp.configure(options: config.options) }
            app = FirebaseApp.app()!
        }
        auth = Auth.auth(app: app)
        db = Database.database(app: app)
        functions = Functions.functions(app: app)
        if let host = config.emulatorHost {
            auth.useEmulator(withHost: host, port: BackendConfig.authPort)
            functions.useEmulator(withHost: host, port: BackendConfig.functionsPort)
        }
        // Positions are never written to the phone's storage.
        db.isPersistenceEnabled = false
    }

    /// `timeout` in seconds, for when iOS allows little time; Firebase waits 70.
    func call(_ name: String, _ data: [String: Any] = [:], timeout: TimeInterval? = nil) async throws -> [String: Any] {
        do {
            let callable = functions.httpsCallable(name)
            if let timeout { callable.timeoutInterval = timeout }
            let result = try await callable.call(data)
            return result.data as? [String: Any] ?? [:]
        } catch let e as NSError where e.domain == FunctionsErrorDomain {
            let details = e.userInfo[FunctionsErrorDetailsKey] as? [String: Any]
            throw CallFailed(reason: details?["reason"] as? String, message: e.localizedDescription)
        }
    }
}

/// A refused call, with the server's stable reason ("taken", "invite-gone", …) when it gave one.
struct CallFailed: LocalizedError {
    let reason: String?
    let message: String
    var errorDescription: String? { message }
}

import CoreGraphics
import Foundation
import ServiceManagement

// Stand-ins for the parts of TailRemote.app that make no sense inside T-Utilities. The vendored host refers to
// these types by name, so they let its files stay unmodified.

/// T-Utilities updates itself as a whole, so the host never offers a TailRemote update.
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()
    var onStateChanged: (([String: Any]) -> Void)?

    func checkIfStale() {}
    func installAvailableForRemote() -> Bool { false }
    func remoteStatusPayload() -> [String: Any] { ["current": EmbeddedHost.upstreamVersion, "state": "idle"] }
    func checkForUpdates(manual: Bool, showAlerts: Bool, completion: @escaping @MainActor (String?) -> Void) {
        completion(nil)
    }
}

/// TailRemote's root LaunchDaemon for lock screen input is not included; it needs a Developer ID signature.
enum PrivilegedDaemonService {
    static var service: SMAppService { .daemon(plistName: "com.reddawn.tailremote.daemon.plist") }
}

/// Never forwards, so input during secure entry is posted directly, as without the daemon. (The socket could
/// belong to an installed TailRemote.app, whose daemon would swallow it.)
final class PrivilegedInputClient: Sendable {
    static let shared = PrivilegedInputClient()

    func forward(sessionID: String, display: CGDirectDisplayID, data: Data, willSend: (() -> Void)?) -> Bool { false }
    func release(sessionID: String) {}
}

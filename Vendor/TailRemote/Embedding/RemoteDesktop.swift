import AppKit

/// Another desktop on the tailnet that runs TailRemote (in T-Utilities or as TailRemote itself).
public struct RemoteDesktop: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isOnline: Bool
    public let url: URL?

    /// Asks every desktop on the tailnet whether it runs TailRemote. Offline ones are listed if they were seen before.
    public static func discover() async throws -> [RemoteDesktop] {
        try await withCheckedThrowingContinuation { continuation in
            PeerDiscovery.discover(recent: [:]) { result in
                continuation.resume(with: result.map { peers in
                    peers.map { RemoteDesktop(id: $0.id, name: $0.name, isOnline: $0.available, url: $0.url) }
                })
            }
        }
    }

    /// Browsers with an app mode: a window without tabs, where the page also receives shortcuts like ⌘W.
    private static let chromiumBundleIDs = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi",
    ]

    /// Opens the viewer in a Chromium app window, or in the default browser if there is no such browser.
    @MainActor
    public func open() {
        guard let url else { return }
        let workspace = NSWorkspace.shared
        let defaultBrowser = workspace.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
        let candidates = [defaultBrowser].compactMap { $0 }.filter(Self.chromiumBundleIDs.contains) + Self.chromiumBundleIDs
        guard let executable = candidates.lazy
            .compactMap({ workspace.urlForApplication(withBundleIdentifier: $0) })
            .compactMap({ Bundle(url: $0)?.executableURL }).first
        else {
            workspace.open(url)
            return
        }
        // Run directly: a browser that is already running ignores the arguments of NSWorkspace.openApplication.
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--app=\(url.absoluteString)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { workspace.open(url) }
    }
}

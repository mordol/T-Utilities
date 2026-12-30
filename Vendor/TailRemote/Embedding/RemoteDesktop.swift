import Foundation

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
}

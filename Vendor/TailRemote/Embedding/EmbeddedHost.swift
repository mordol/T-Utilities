import AppKit
import Network
import Observation

/// Runs the TailRemote host inside T-Utilities. Takes the place of TailRemote.app's `AppDelegate`, which holds
/// everything until the app quits; here `stop()` releases it all and undoes the changes to the system.
@MainActor
@Observable
public final class EmbeddedHost {
    public enum State: Equatable, Sendable {
        case stopped, starting, listening
        case failed(String)
    }

    /// The TailRemote release in this directory (VENDORING.md).
    nonisolated static let upstreamVersion = "2.5.1"
    public nonisolated static let defaultPort = TSAccess.localPort

    public static var icon: NSImage? { Bundle.module.url(forResource: "web/icon", withExtension: "svg").flatMap(NSImage.init) }

    public private(set) var state = State.stopped
    /// `https://<this Mac>.ts.net:7443`, once Tailscale Serve forwards to the host.
    public private(set) var tailnetURL: URL?
    /// Why there is no `tailnetURL` (Tailscale is off, HTTPS certificates are disabled…).
    public private(set) var tailnetError: String?
    /// Links with the access code, for devices on the same LAN or VPN. Empty unless direct access is on.
    public private(set) var directLinks: [String] = []
    public private(set) var directError: String?
    /// Names of the connected devices; a direct viewer has no name.
    public private(set) var viewers: [String?] = []

    @ObservationIgnored private var host: HostController?
    @ObservationIgnored private var server: HostHTTPServer?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var recovery: TailnetRecoveryController?
    @ObservationIgnored private var connecting: Task<TSAccess, Error>?
    @ObservationIgnored private var ownsServeRoute = false
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastPathStatus: NWPath.Status?

    public init() {}

    /// Keeps this host's settings (access code, device id, virtual display) apart from an installed TailRemote.app.
    /// Call before anything else in this module.
    public static func useSupportDirectory(_ directory: URL) {
        setenv("TAILREMOTE_SETTINGS_PATH", directory.appending(path: "settings.json").path, 1)
    }

    // MARK: - Lifecycle

    /// `usesTailnet: false` skips Tailscale and display restoring, for tests; they also pass their own `pasteboard`.
    public func start(
        allowsDirect: Bool, port: UInt16 = defaultPort, usesTailnet: Bool = true, pasteboard: NSPasteboard = .general
    ) {
        guard host == nil else { return }
        state = .starting
        let host = HostController(displays: PlatformDisplays(settingsURL: SettingsStore.defaultURL))
        host.transfer.pasteboard = pasteboard
        let server = makeServer(host: host, port: port)
        self.host = host
        self.server = server
        host.onDirectConfigChanged = { [weak server] config, done in
            guard let server else { return done(nil) }
            Task {
                do {
                    try await server.configureDirect(config)
                    done(nil)
                } catch {
                    done(error)
                }
            }
        }
        let onSessionCountChanged = host.media.onSessionCountChanged
        host.media.onSessionCountChanged = { [weak self] count in
            onSessionCountChanged?(count)
            self?.updateViewers(count: count)
        }

        Task { try? await server.run() }  // Its error is also thrown by waitUntilListening().
        startup = Task { [weak self] in
            do {
                try await server.waitUntilListening()
            } catch {
                guard let self, self.server === server else { return }
                state = .failed(Self.describe(error, port: port))
                return
            }
            guard let self, self.server === server else { return }
            state = .listening
            setAllowsDirect(allowsDirect)
            guard usesTailnet else { return }
            startTailnet(host: host, server: server)
            do { try await host.displays.restoreVirtual() } catch { host.displayError = error.localizedDescription }
        }
    }

    /// Disconnects viewers, frees the ports, restores displays and removes the Tailscale Serve route.
    public func stop() async {
        guard let host, let server else { return }
        self.host = nil
        self.server = nil
        state = .stopped
        tailnetURL = nil
        tailnetError = nil
        directLinks = []
        directError = nil

        recovery?.stop()
        recovery = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPathStatus = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil

        await server.stop()
        await startup?.value
        startup = nil
        await Self.closeSessions(of: host)
        viewers = []
        await host.waitForCancelledDisplayRestore()
        await host.displays.restoreMatchedModes()

        // A `tailscale serve` that is still running would add the route after it was removed.
        _ = try? await connecting?.value
        connecting = nil
        if ownsServeRoute { await Self.removeServeRoute() }
        ownsServeRoute = false
    }

    public func disconnectViewers() {
        guard let host else { return }
        Task { await Self.closeSessions(of: host) }
    }

    public func setAllowsDirect(_ allowed: Bool) {
        guard state == .listening, let host else { return }
        host.updateDirect(enabled: allowed) { [weak self] result in self?.showDirect(result) }
    }

    /// Replaces the access code: links that were shared before stop working.
    public func renewDirectCode() {
        guard state == .listening, let host else { return }
        host.updateDirect(rotateToken: true) { [weak self] result in self?.showDirect(result) }
    }

    /// The links hold this Mac's current addresses, so refresh them before showing.
    public func refreshDirectLinks() {
        guard let config = host?.directConfig, state == .listening else { return }
        directLinks = config.enabled
            ? DirectNetwork.interfaces().map { DirectNetwork.shareURL(ip: $0.address, port: config.port, token: config.token) }
            : []
    }

    private func showDirect(_ result: Result<DirectNetworkConfig, Error>) {
        guard host != nil else { return }
        directError = if case .failure(let error) = result { error.localizedDescription } else { nil }
        refreshDirectLinks()
    }

    private func updateViewers(count: Int) {
        guard let host else { return }
        let media = host.media
        let names = (host.access?.peers ?? []).filter { media.isControlled(by: $0.ID) }
            .map { $0.HostName ?? $0.DNSName }
        viewers = Array((names.map(Optional.some) + Array(repeating: nil, count: count)).prefix(count))
    }

    private static func closeSessions(of host: HostController) async {
        for case let id as String in await host.media.sessionSummaries().map({ $0["id"] }) {
            host.media.close(sessionID: id)
        }
    }

    private func makeServer(host: HostController, port: UInt16) -> HostHTTPServer {
        let transfer = host.transfer
        return HostHTTPServer(
            webRoot: Bundle.module.url(forResource: "web", withExtension: nil)!,
            port: port,
            handler: { await host.handle($0) },
            createUpload: { filename, destination, relativePath, transferId, isDirectory, destinationPath in
                try await HTTPFileIO.run {
                    try transfer.createUploadFileWithLease(
                        filename: filename, destination: destination, relativePath: relativePath,
                        transferId: transferId, isDirectory: isDirectory, destinationPath: destinationPath
                    )
                }
            },
            downloadLookup: { token in
                await MainActor.run { transfer.download(for: token).map { ($0.url, $0.name) } }
            },
            localKeyURL: LocalKeyStore.defaultURL
        )
    }

    private static func describe(_ error: Error, port: UInt16) -> String {
        if case .posix(.EADDRINUSE)? = error as? NWError {
            return "포트 \(port)을 다른 앱이 쓰고 있습니다. TailRemote.app이 실행 중이면 종료하세요."
        }
        return error.localizedDescription
    }

    // MARK: - Tailscale

    private func startTailnet(host: HostController, server: HostHTTPServer) {
        let recovery = TailnetRecoveryController(sync: { [weak self] in
            await self?.syncTailnet(host: host, server: server) ?? true
        })
        self.recovery = recovery
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak recovery] _ in
            MainActor.assumeIsolated { recovery?.handleWake() }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let status = path.status
            Task { @MainActor in
                guard let self else { return }
                let isFirst = self.lastPathStatus == nil
                self.lastPathStatus = status
                if !isFirst, status == .satisfied {
                    self.recovery?.handleNetworkSatisfied(isConnected: self.host?.access?.online == true)
                }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        Task { await recovery.performSync() }
    }

    /// One connection attempt; the recovery controller retries while it returns false.
    private func syncTailnet(host: HostController, server: HostHTTPServer) async -> Bool {
        let wasConnected = host.access?.online == true
        do {
            let access = try await TSAccess.connectWithGrace(wasConnected: wasConnected) { [weak self] in
                guard let self, self.host === host else { throw CancellationError() }
                let attempt = Task { try await TSAccess.connect() }
                connecting = attempt
                let access = try await attempt.value
                ownsServeRoute = true
                return access
            }
            guard self.host === host else { return true }
            await server.setRemoteURL(access.url)
            host.access = access
            host.networkError = access.online ? nil : TSAccess.AccessError.reconnecting.errorDescription
        } catch is CancellationError {
            return true
        } catch {
            guard self.host === host else { return true }
            if TSAccess.preservesRemoteOriginOnError(error) {
                await server.markRemoteUnavailable()
            } else {
                await server.setRemoteURL(nil)
            }
            host.access = nil
            host.networkError = error.localizedDescription
        }
        guard self.host === host else { return true }
        tailnetURL = host.access?.url
        tailnetError = host.networkError
        return host.access?.online == true
    }

    /// Turns off only TailRemote's port; other Serve routes belong to the user.
    private static func removeServeRoute() async {
        await Task.detached(priority: .userInitiated) {
            guard let cli = try? TSAccess.cachedExecutable() else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["serve", "--https=\(TSAccess.remotePort)", "off"]
            // Makes Tailscale.app's binary act as the CLI.
            process.environment = ProcessInfo.processInfo.environment.merging(["TERM": "dumb"]) { $1 }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            process.waitUntilExit()
        }.value
    }
}

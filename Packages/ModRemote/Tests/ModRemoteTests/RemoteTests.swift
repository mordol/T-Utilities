import CoreImage
import Darwin
import Foundation
import Testing
import TailRemoteHost
@testable import ModRemote

/// Runs the vendored host on a test port, without Tailscale and without an installed TailRemote's settings.
@MainActor
@Suite(.serialized)
struct EmbeddedHostTests {
    let directory: URL
    let port: UInt16 = 27581
    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init() {
        directory = URL.temporaryDirectory.appending(path: "ModRemoteTests-\(UUID().uuidString)")
        EmbeddedHost.useSupportDirectory(directory)
    }

    private func start(_ host: EmbeddedHost) async throws {
        host.start(allowsDirect: false, port: port, usesTailnet: false)
        for _ in 0..<200 where host.state == .starting { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func get(_ path: String, key: String? = nil) async throws -> (status: Int, body: String) {
        var request = URLRequest(url: base.appending(path: path), cachePolicy: .reloadIgnoringLocalCacheData)
        if let key { request.setValue(key, forHTTPHeaderField: "X-TailRemote-Local") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
    }

    @Test func servesViewerOnlyToAuthorizedClients() async throws {
        let host = EmbeddedHost()
        try await start(host)
        #expect(host.state == .listening)
        #expect(host.directLinks.isEmpty)

        #expect(try await get("/api/device").status == 403)
        let key = try String(contentsOf: directory.appending(path: "local.key"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let device = try await get("/api/device", key: key)
        #expect(device.status == 200)
        #expect(device.body.contains("tailremote"))
        #expect(try await get("/", key: key).body.contains("<title>TailRemote</title>"))
        #expect(try await get("/panels.js", key: key).body.contains("github.com/mordol/T-Utilities"))
        // Translations come from the host, not from upstream's CDN.
        #expect(try await get("/", key: key).body.contains("__TAILREMOTE_I18N_BASE__ = '/i18n'"))
        for language in ["de", "es", "fr", "ja", "ko", "pt", "zh-Hans", "zh-Hant"] {
            let pack = try await get("/i18n/\(language).json", key: key)
            #expect(pack.status == 200 && pack.body.contains("conn.reconnect"))
        }
        #expect(try await get("/i18n/x/ko.json", key: key).status == 404)

        await host.stop()
        #expect(host.state == .stopped)
        await #expect(throws: URLError.self) { try await get("/api/device", key: key) }
    }

    @Test func restartsAfterStop() async throws {
        let host = EmbeddedHost()
        for _ in 0..<3 {
            try await start(host)
            #expect(host.state == .listening)
            await host.stop()
        }
    }

    @Test func reportsPortInUse() async throws {
        let first = EmbeddedHost(), second = EmbeddedHost()
        try await start(first)
        try await start(second)
        guard case .failed(let message) = second.state else {
            Issue.record("expected a failure, got \(second.state)")
            return
        }
        #expect(message.contains("TailRemote.app"))
        await second.stop()
        #expect(first.state == .listening)
        await first.stop()
    }

    @Test func isReleasedAfterStop() async throws {
        weak var released: EmbeddedHost?
        do {
            let host = EmbeddedHost()
            released = host
            try await start(host)
            await host.stop()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(released == nil)
    }
}

struct QRCodeTests {
    @Test func decodesToTheLink() throws {
        let link = "https://my-mac.tail1234.ts.net:7443"
        let code = CIImage(cgImage: try #require(QRCode.image(for: link)))
            .samplingNearest().transformed(by: .init(scaleX: 8, y: 8))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil))
        let found = detector.features(in: code).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [link])
    }
}

struct FirewallTests {
    @Test func parsesSocketFilterOutput() {
        #expect(Firewall.parse(global: "Firewall is disabled. (State = 0)", app: "") == .off)
        let on = "Firewall is enabled. (State = 1)"
        #expect(Firewall.parse(global: on, app: "Incoming connection to /Applications/T-Utilities.app is permitted.") == .allowed)
        #expect(Firewall.parse(global: on, app: "Incoming connection to /Applications/T-Utilities.app is blocked.") == .blocked)
        #expect(Firewall.parse(global: on, app: "The application is not part of the firewall") == .notAsked)
        #expect(Firewall.parse(global: "", app: "") == nil)
    }
}

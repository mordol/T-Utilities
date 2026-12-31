import AppKit
import Network
import TailRemoteHost
import Testing
import WebKit
@testable import ModRemote

/// From this Mac's clipboard through the viewer window to the clipboard of a real host. Both clipboards are private
/// ones, the window is never shown, and "becomes key" is the delegate call AppKit would make.
extension EmbeddedHostTests {
    @MainActor
    final class ClipboardSetup {
        let local = NSPasteboard.withUniqueName()
        let remote = NSPasteboard.withUniqueName()
        let host = EmbeddedHost()
        let proxy: SigningProxy
        let viewer: ViewerWindow

        init(directory: URL, port: UInt16) async throws {
            host.start(allowsDirect: false, port: port, usesTailnet: false, pasteboard: remote)
            for _ in 0..<200 where host.state == .starting { try await Task.sleep(for: .milliseconds(20)) }
            try #require(host.state == .listening)
            let key = try String(contentsOf: directory.appending(path: "local.key"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            proxy = try await SigningProxy(host: URL(string: "http://127.0.0.1:\(port)")!, key: key)
            viewer = ViewerWindow(name: "test", url: proxy.url, pasteboard: local, takesShortcuts: false)
        }

        func copy(_ text: String, marks: [String] = []) {
            local.clearContents()
            local.setString(text, forType: .string)
            for mark in marks { local.setString("", forType: .init(mark)) }
        }

        func pageLoaded() async throws {
            for _ in 0..<250 where viewer.webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!viewer.webView.isLoading)
        }

        func activate() { viewer.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
        func deactivate() { viewer.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }

        /// Waits until the host's clipboard changes; false if it doesn't.
        func remoteChanges(from count: Int) async throws -> Bool {
            for _ in 0..<150 where remote.changeCount == count { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(50))  // clearContents() counts before the content is there.
            return remote.changeCount != count
        }

        func remoteStays(at count: Int) async throws -> Bool {
            try await Task.sleep(for: .milliseconds(500))
            return remote.changeCount == count
        }

        func end() async {
            viewer.close()
            proxy.stop()
            await host.stop()
            local.releaseGlobally()
            remote.releaseGlobally()
        }
    }

    private func withSetup(_ body: (ClipboardSetup) async throws -> Void) async throws {
        let setup = try await ClipboardSetup(directory: directory, port: port)
        do { try await body(setup) } catch {
            await setup.end()
            throw error
        }
        await setup.end()
    }

    @Test func clipboardTextArrivesWhenWindowBecomesKey() async throws {
        try await withSetup { (setup) async throws in
            // Active before the page has loaded, as when a window opens: sent once it has.
            setup.copy("처음 복사한 글 😀\n둘째 줄")
            let first = setup.remote.changeCount
            setup.activate()
            #expect(try await setup.remoteChanges(from: first))
            #expect(setup.remote.string(forType: .string) == "처음 복사한 글 😀\n둘째 줄")

            // Copied in another app: nothing is sent until the window is key again.
            setup.deactivate()
            let second = setup.remote.changeCount
            setup.copy("다른 앱에서 복사")
            #expect(try await setup.remoteStays(at: second))
            setup.activate()
            #expect(try await setup.remoteChanges(from: second))
            #expect(setup.remote.string(forType: .string) == "다른 앱에서 복사")

            // Unchanged: what was copied on the remote since then stays.
            setup.deactivate()
            setup.remote.clearContents()
            setup.remote.setString("원격에서 복사", forType: .string)
            let third = setup.remote.changeCount
            setup.activate()
            #expect(try await setup.remoteStays(at: third))
        }
    }

    @Test(arguments: [NSPasteboard.PasteboardType.png, .tiff])
    func clipboardImageArrives(type: NSPasteboard.PasteboardType) async throws {
        try await withSetup { (setup) async throws in
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 37, pixelsHigh: 21, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let data = try #require(type == .png ? bitmap.representation(using: .png, properties: [:]) : bitmap.tiffRepresentation)
            setup.local.clearContents()
            setup.local.setData(data, forType: type)
            let count = setup.remote.changeCount
            setup.activate()
            #expect(try await setup.remoteChanges(from: count))
            let received = try #require(setup.remote.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
            #expect(received.pixelsWide == 37 && received.pixelsHigh == 21)
            let file = try #require(setup.remote.string(forType: .fileURL).flatMap(URL.init(string:)))
            try FileManager.default.removeItem(at: file)
        }
    }

    @Test func clipboardKeepsSecretsAndFilesHere() async throws {
        try await withSetup { (setup) async throws in
            try await setup.pageLoaded()
            let count = setup.remote.changeCount
            for mark in ["ConcealedType", "TransientType", "AutoGeneratedType"] {
                setup.copy("secret", marks: ["org.nspasteboard.\(mark)"])
                setup.activate()
                setup.deactivate()
            }
            setup.local.clearContents()
            setup.local.writeObjects([directory as NSURL])
            setup.local.setString("report.pdf", forType: .string)  // Finder adds the name.
            setup.activate()
            #expect(try await setup.remoteStays(at: count))
        }
    }

    @Test func clipboardFromRemoteIsNotSentBack() async throws {
        try await withSetup { (setup) async throws in
            try await setup.pageLoaded()
            let count = setup.remote.changeCount
            // What the web viewer does with text copied on the remote (it asks through the same bridge).
            _ = try await setup.viewer.webView.callAsyncJavaScript(
                "webkit.messageHandlers.copy.postMessage('from remote')", contentWorld: .page)
            for _ in 0..<100 where setup.local.string(forType: .string) == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(setup.local.string(forType: .string) == "from remote")
            setup.activate()
            #expect(try await setup.remoteStays(at: count))
        }
    }

    @Test func clipboardIsRetriedAfterFailure() async throws {
        try await withSetup { (setup) async throws in
            try await setup.pageLoaded()
            let count = setup.remote.changeCount
            setup.proxy.isRefusing = true
            setup.copy("again")
            setup.activate()
            #expect(try await setup.remoteStays(at: count))
            setup.deactivate()
            setup.proxy.isRefusing = false
            setup.activate()
            #expect(try await setup.remoteChanges(from: count))
            #expect(setup.remote.string(forType: .string) == "again")
        }
    }

    @Test func clipboardStopsWhenWindowCloses() async throws {
        try await withSetup { (setup) async throws in
            try await setup.pageLoaded()
            let count = setup.remote.changeCount
            setup.viewer.close()
            setup.copy("after close")
            setup.activate()
            #expect(try await setup.remoteStays(at: count))
        }
    }

    @Test func clipboardSkipsTextTheHostRefuses() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(ClipboardContent(pasteboard) == nil)
        pasteboard.setString(String(repeating: "a", count: ClipboardContent.maxTextBytes + 1), forType: .string)
        #expect(ClipboardContent(pasteboard) == nil)
    }
}

/// Stands in for Tailscale Serve: adds what signs a request in to the host, which a web view can't. `/` is an empty
/// page instead of the viewer, which would start capturing the screen.
@MainActor
final class SigningProxy {
    let url: URL
    var isRefusing = false
    private let host: URL
    private let key: String
    private let listener: NWListener

    init(host: URL, key: String) async throws {
        self.host = host
        self.key = key
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let (ports, continuation) = AsyncStream.makeStream(of: UInt16.self)
        listener.stateUpdateHandler = { [listener] state in
            if case .ready = state { continuation.yield(listener.port!.rawValue) }
        }
        let connections = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { connections.continuation.yield($0) }
        listener.start(queue: .main)
        var iterator = ports.makeAsyncIterator()
        url = URL(string: "http://127.0.0.1:\(await iterator.next()!)/")!
        Task { [weak self] in
            for await connection in connections.stream {
                connection.start(queue: .main)
                Task { [weak self] in await self?.serve(connection) }
            }
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) async {
        defer { connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
        var data = Data()
        let separator = Data("\r\n\r\n".utf8)
        while data.range(of: separator) == nil {
            guard let more = await receive(connection) else { return }
            data += more
        }
        let split = data.range(of: separator)!
        let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        var body = Data(data[split.upperBound...])
        var request = URLRequest(url: URL(string: String(start[1]), relativeTo: host)!)
        request.httpMethod = String(start[0])
        for line in lines.dropFirst() {
            let field = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard field.count == 2 else { continue }
            switch field[0].lowercased() {
            case "content-length":
                while body.count < Int(field[1])! {
                    guard let more = await receive(connection) else { return }
                    body += more
                }
            case "host", "connection", "accept-encoding": break
            case "origin": request.setValue(host.absoluteString, forHTTPHeaderField: "Origin")
            default: request.setValue(field[1], forHTTPHeaderField: field[0])
            }
        }
        request.setValue(key, forHTTPHeaderField: "X-TailRemote-Local")
        if !body.isEmpty { request.httpBody = body }

        var (status, type, content) = (200, "text/html", Data("<title>test</title>".utf8))
        if isRefusing {
            (status, content) = (503, Data())
        } else if start[1] != "/", let (data, response) = try? await URLSession.shared.data(for: request),
                  let response = response as? HTTPURLResponse {
            (status, type, content) = (response.statusCode, response.value(forHTTPHeaderField: "Content-Type") ?? "", data)
        }
        let head = "HTTP/1.1 \(status) x\r\nContent-Type: \(type)\r\nContent-Length: \(content.count)\r\nConnection: close\r\n\r\n"
        await withCheckedContinuation { done in
            connection.send(content: Data(head.utf8) + content, completion: .contentProcessed { _ in done.resume() })
        }
    }

    private func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in done.resume(returning: data) }
        }
    }
}

import AppKit
import Carbon.HIToolbox
import TailRemoteHost
import TUCore
import WebKit

/// A window with another desktop's web viewer. Unlike in a browser, the page gets every key first; while the window
/// is key, an event tap also hands it the shortcuts macOS would act on here (⌘Tab, ⌘Space, ⌃←…).
/// The tap needs Accessibility; without it only those system shortcuts stay local.
/// Text or an image copied on this Mac goes to the remote clipboard when the window becomes key.
@MainActor
final class ViewerWindow: NSObject {
    /// Called once the window has closed; the module drops its reference.
    var onClose: (() -> Void)?

    let window: NSWindow
    let webView: WKWebView
    private let url: URL
    private let pasteboard: NSPasteboard
    private let takesShortcuts: Bool
    private var isActive = false
    /// The clipboard the remote already has; nil before the first one was sent.
    private var syncedChangeCount: Int?
    private lazy var tap = SupervisedEventTap(types: [.keyDown, .keyUp], probeType: .keyUp) { [weak self] _, event in
        self?.take(event) ?? false
    }

    /// Tests pass their own `pasteboard` and install no event tap.
    init(name: String, url: URL, pasteboard: NSPasteboard = .general, takesShortcuts: Bool = true) {
        self.url = url
        self.pasteboard = pasteboard
        self.takesShortcuts = takesShortcuts
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // WebKit lets a page write the clipboard only right after a click; text copied on the remote arrives later.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "if (navigator.clipboard) navigator.clipboard.writeText = async (text) => { webkit.messageHandlers.copy.postMessage(String(text)); };",
            injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        // Element fullscreen stays off (the page then hides its button): it would move the page to another window,
        // away from the tap. The window's own fullscreen button does the job.
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init()
        configuration.userContentController.add(self, name: "copy")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        window.title = "\(name) — Remote"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.backgroundColor = .black
        window.delegate = self
        window.contentView = webView
        window.center()
        webView.load(URLRequest(url: url))
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
    }

    func close() {
        window.close()
    }

    // MARK: - Keys

    /// Everything with a modifier, except ⌥⌘Esc: Force Quit stays the way out if the remote hangs.
    static func goesToRemote(keyCode: Int, flags: CGEventFlags) -> Bool {
        if keyCode == kVK_Escape, flags.isSuperset(of: [.maskCommand, .maskAlternate]) { return false }
        return !flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn])
    }

    private func take(_ event: CGEvent) -> Bool {
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard window.isKeyWindow, Self.goesToRemote(keyCode: keyCode, flags: event.flags),
              let key = NSEvent(cgEvent: event) else { return false }
        // Act after the tap returns, so a slow page never stalls input.
        Task { [weak self] in self?.deliver(key) }
        return true
    }

    func deliver(_ key: NSEvent) {
        if key.type == .keyDown, window.performKeyEquivalent(with: key) { return }
        window.sendEvent(key)
    }

    // MARK: - Clipboard

    /// Sends the clipboard to the remote if it changed on this Mac since the last time.
    private func sendClipboard() {
        let changeCount = pasteboard.changeCount
        guard isActive, !webView.isLoading, changeCount != syncedChangeCount else { return }
        let previous = syncedChangeCount
        syncedChangeCount = changeCount
        guard let content = ClipboardContent(pasteboard) else { return }
        Task { [weak self, webView] in
            let script = await content.script()
            do {
                _ = try await webView.callAsyncJavaScript(script.body, arguments: script.arguments, contentWorld: .page)
            } catch {
                // Not signed in yet, or the connection was lost: try again when the window becomes key.
                if let self, syncedChangeCount == changeCount { syncedChangeCount = previous }
            }
        }
    }
}

extension ViewerWindow: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        guard window.contentView === webView else { return }
        if takesShortcuts { tap.start() }
        isActive = true
        sendClipboard()
    }

    func windowDidResignKey(_ notification: Notification) {
        isActive = false
        tap.stop()
    }

    func windowWillClose(_ notification: Notification) {
        isActive = false
        tap.stop()
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        window.contentView = nil
        onClose?()
        onClose = nil
    }
}

extension ViewerWindow: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        syncedChangeCount = pasteboard.changeCount  // It came from the remote: don't send it back.
    }
}

extension ViewerWindow: WKUIDelegate {
    /// target=_blank links open in the default browser.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, url.scheme == "https" { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }
}

extension ViewerWindow: WKNavigationDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
    ) async -> URL? {
        let panel = NSSavePanel()
        panel.directoryURL = .downloadsDirectory
        panel.nameFieldStringValue = suggestedFilename
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        try? FileManager.default.removeItem(at: url)  // The panel asked about replacing; WebKit refuses to overwrite.
        return url
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard (error as? URLError)?.code != .cancelled else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sendClipboard() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as? URLError)?.code != .cancelled, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = "연결할 수 없습니다"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "다시 시도")
        alert.addButton(withTitle: "닫기")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn { webView.load(URLRequest(url: url)) } else { close() }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: url))
    }
}

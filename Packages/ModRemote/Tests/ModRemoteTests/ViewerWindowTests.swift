import AppKit
import Carbon.HIToolbox
import TailRemoteHost
import Testing
import WebKit
@testable import ModRemote

/// The window is never shown, so the tests don't take focus or install the tap.
@MainActor
struct ViewerWindowTests {
    private static let page = """
        data:text/html,<div id=s tabindex=0></div><script>keys=[];s.focus();\
        for(const t of ['keydown','keyup'])s.addEventListener(t,e=>{keys.push(t+':'+e.code+':'+e.metaKey+':'+e.ctrlKey);e.preventDefault()})</script>
        """

    private func key(_ code: Int, _ flags: CGEventFlags, isDown: Bool = true) throws -> NSEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown))
        event.flags = flags
        return try #require(NSEvent(cgEvent: event))
    }

    @Test func pageReceivesSystemShortcuts() async throws {
        let viewer = ViewerWindow(name: "test", url: try #require(URL(string: Self.page)))
        for _ in 0..<250 where viewer.webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        viewer.window.makeFirstResponder(viewer.webView)

        viewer.deliver(try key(kVK_Tab, .maskCommand))
        viewer.deliver(try key(kVK_Tab, .maskCommand, isDown: false))
        viewer.deliver(try key(kVK_ANSI_W, .maskCommand))
        viewer.deliver(try key(kVK_LeftArrow, [.maskControl, .maskSecondaryFn]))
        viewer.deliver(try key(kVK_LeftArrow, [.maskControl, .maskSecondaryFn], isDown: false))

        let expected = [
            "keydown:Tab:true:false", "keyup:Tab:true:false", "keydown:KeyW:true:false",
            "keydown:ArrowLeft:false:true", "keyup:ArrowLeft:false:true",
        ]
        var received: [String] = []
        for _ in 0..<100 where received.count < expected.count {
            try await Task.sleep(for: .milliseconds(20))
            received = try await viewer.webView.evaluateJavaScript("keys") as? [String] ?? []
        }
        #expect(received == expected)
        viewer.close()
    }

    @Test func hasDockIcon() {
        #expect(EmbeddedHost.icon?.isValid == true)
    }

    @Test func takesOnlyShortcuts() {
        #expect(ViewerWindow.goesToRemote(keyCode: kVK_Tab, flags: .maskCommand))
        #expect(ViewerWindow.goesToRemote(keyCode: kVK_Space, flags: .maskControl))
        #expect(ViewerWindow.goesToRemote(keyCode: kVK_F3, flags: .maskSecondaryFn))
        #expect(!ViewerWindow.goesToRemote(keyCode: kVK_ANSI_A, flags: .maskShift))
        #expect(!ViewerWindow.goesToRemote(keyCode: kVK_Escape, flags: [.maskCommand, .maskAlternate]))
    }

    @Test func isReleasedAfterClose() async throws {
        weak var released: ViewerWindow?
        weak var webView: WKWebView?
        var isClosed = false
        do {
            let viewer = ViewerWindow(name: "test", url: try #require(URL(string: "about:blank")))
            released = viewer
            webView = viewer.webView
            viewer.onClose = { isClosed = true }
            viewer.close()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(isClosed)
        #expect(released == nil)
        #expect(webView == nil)
    }
}

import AppKit
import CoreGraphics
import TUCore

// Button actions and scroll transforms adapted from LinearMouse (MIT, © LinearMouse)
// https://github.com/linearmouse/linearmouse — DockKit notifications, reverse and linear scrolling.

public enum MouseAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case passThrough
    case missionControl
    case showDesktop
    case appExpose
    /// Presses the button's `KeyStroke` (`ButtonBinding.key`) while the button is held.
    case keystroke

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .passThrough: "기본 동작"
        case .missionControl: "Mission Control"
        case .showDesktop: "바탕화면 보기"
        case .appExpose: "앱 윈도우"
        case .keystroke: "키 입력…"
        }
    }

    /// Dock notifications used by LinearMouse's DockKit (private `CoreDockSendNotification`).
    private var dockNotification: String? {
        switch self {
        case .passThrough, .keystroke: nil
        case .missionControl: "com.apple.expose.awake"
        case .showDesktop: "com.apple.showdesktop.awake"
        case .appExpose: "com.apple.expose.front.awake"
        }
    }

    @MainActor
    func perform() {
        guard let dockNotification, let send = Self.coreDockSendNotification else { return }
        _ = send(dockNotification as CFString, 0)
    }

    private typealias SendNotification = @convention(c) (CFString, Int32) -> Int32
    @MainActor private static let coreDockSendNotification: SendNotification? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let symbol = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(symbol, to: SendNotification.self)
    }()
}

/// Scroll options for discrete wheels only (trackpads and Magic Mouse send continuous events and are left alone).
struct ScrollOptions: Equatable {
    var reverse: Bool
    /// Lines per wheel notch; 0 keeps macOS' accelerated scrolling.
    var lines: Int

    var isActive: Bool { reverse || lines > 0 }

    /// Vertical delta (in lines) after the transform, or nil when the event should pass unchanged.
    static func transformedLines(delta: Int64, options: ScrollOptions) -> Int64? {
        guard delta != 0, options.isActive else { return nil }
        var result = options.lines > 0 ? delta.signum() * Int64(options.lines) : delta
        if options.reverse { result = -result }
        return result
    }
}

/// One session event tap for side-button mappings and wheel transforms. Runs on the main run loop.
@MainActor
final class MouseEventTap {
    /// Active bindings by button number. Changing them releases any key a button is still holding.
    var buttonActions: [Int: ButtonBinding] = [:] {
        didSet { if buttonActions != oldValue { releaseKeys() } }
    }
    var scroll = ScrollOptions(reverse: false, lines: 0)
    /// Set while Settings waits for "press the button to add": the next button press goes here instead.
    var onLearn: (@MainActor (Int) -> Void)?

    /// Keys pressed for buttons that are still down, released with the button (or when the tap goes away).
    private var heldKeys: [Int: KeyStroke] = [:]
    /// Buttons whose press was taken for learning; their drag/release are swallowed too.
    private var learnedButtons: Set<Int> = []
    private let keySource = CGEventSource(stateID: .hidSystemState)

    private lazy var tap = SupervisedEventTap(
        types: [.otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel], probeType: .scrollWheel
    ) { [weak self] type, event in
        !(self?.handle(type, event) ?? true)
    }

    var onInstalledChange: (@MainActor (Bool) -> Void)? {
        get { tap.onInstalledChange }
        set { tap.onInstalledChange = newValue }
    }

    /// Installs the tap when possible (fails without Accessibility) and removes it as soon as event access is
    /// lost (see `SupervisedEventTap`).
    func start() {
        tap.onUninstall = { [weak self] in self?.releaseKeys() }
        tap.start()
    }

    func stop() {
        tap.stop()
        releaseKeys()
        learnedButtons = []
        onLearn = nil
    }

    /// Nothing may stay pressed once the button can no longer be seen going up.
    func releaseKeys() {
        for stroke in heldKeys.values {
            post(stroke.releaseEvents)
        }
        heldKeys = [:]
    }

    /// Repeated taps are spaced like quick typing (each key held briefly), so apps that detect a double tap see
    /// separate presses, as from a keyboard.
    static let tapInterval: TimeInterval = 0.08
    static let tapHold: TimeInterval = 0.02

    private func post(_ events: [KeyStroke.Event]) {
        for (index, spec) in events.enumerated() {
            // Multi-tap: events come as down/up pairs.
            let delay = events.count <= 1 ? 0 : Double(index / 2) * Self.tapInterval + (index % 2 == 1 ? Self.tapHold : 0)
            if delay == 0 {
                postNow(spec)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.postNow(spec) }
            }
        }
    }

    private func postNow(_ spec: KeyStroke.Event) {
        let event = CGEvent(keyboardEventSource: keySource, virtualKey: CGKeyCode(spec.keyCode), keyDown: spec.isDown)
        if spec.isFlagsChanged { event?.type = .flagsChanged }
        event?.flags = spec.flags
        event?.post(tap: .cghidEventTap)
    }


    /// Mutates `event` in place; returns false to swallow it.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if type == .otherMouseDown, let onLearn {
                self.onLearn = nil
                learnedButtons.insert(button)
                DispatchQueue.main.async { onLearn(button) }
                return false
            }
            if learnedButtons.contains(button) {
                if type == .otherMouseUp { learnedButtons.remove(button) }
                return false
            }
            guard let binding = buttonActions[button] else { break }
            // Swallow the whole press/drag/release so apps don't also see Back/Forward.
            if binding.action == .keystroke, let stroke = binding.key {
                if type == .otherMouseDown {
                    heldKeys[button].map { post($0.releaseEvents) }
                    heldKeys[button] = stroke
                    post(stroke.pressEvents)
                } else if type == .otherMouseUp, let held = heldKeys.removeValue(forKey: button) {
                    post(held.releaseEvents)
                }
            } else if type == .otherMouseDown {
                let action = binding.action
                DispatchQueue.main.async { action.perform() }
            }
            return false
        case .scrollWheel:
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                  let lines = ScrollOptions.transformedLines(
                      delta: event.getIntegerValueField(.scrollWheelEventDeltaAxis1), options: scroll
                  ) else { break }
            // Read every field before writing: setting one delta field can make macOS recompute the others.
            let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let point = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: lines)
            if scroll.lines > 0 {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
            } else {
                // Reverse only: flip the already-accelerated values instead of replacing them.
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
                event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: -point)
            }
        default:
            break
        }
        return true
    }
}

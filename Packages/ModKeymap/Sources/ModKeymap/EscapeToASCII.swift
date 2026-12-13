import Carbon.HIToolbox
import CoreGraphics
import TUCore

/// Switches to the last used ASCII-capable keyboard layout (ABC, U.S., …) when Escape is released, so Vim's
/// normal mode never starts in Korean. Switching on release lets the app handle the Escape press first, in the
/// input source it was typed in. Escape itself is passed on unchanged.
@MainActor
final class EscapeToASCII {
    private var tap: SupervisedEventTap?

    var isWatching: Bool { tap != nil }

    /// Holding Escape repeats key-downs only, so the release fires once.
    static func isTrigger(type: CGEventType, keyCode: Int64) -> Bool {
        type == .keyUp && keyCode == Int64(kVK_Escape)
    }

    func start() {
        guard tap == nil else { return }
        let tap = SupervisedEventTap(types: [.keyUp], probeType: .keyUp) { [weak self] type, event in
            let isTrigger = Self.isTrigger(type: type, keyCode: event.getIntegerValueField(.keyboardEventKeycode))
            // Switch after the tap returns: selecting an input source can take long enough to stall input.
            if isTrigger {
                Task { @MainActor [weak self] in
                    guard self?.isWatching == true else { return }
                    InputSource.selectASCIICapable()
                }
            }
            return false
        }
        self.tap = tap
        tap.start()
    }

    func stop() {
        tap?.stop()
        tap = nil
    }
}

enum InputSource {
    static func currentID() -> String? {
        TISCopyCurrentKeyboardInputSource().map { id(of: $0.takeRetainedValue()) }
    }

    /// Does nothing when the current source already types ASCII. Returns whether a switch happened.
    @discardableResult
    static func selectASCIICapable() -> Bool {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              !bool(current, kTISPropertyInputSourceIsASCIICapable),
              let target = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return false }
        return TISSelectInputSource(target) == noErr
    }

    @discardableResult
    static func select(id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else { return false }
        return TISSelectInputSource(source) == noErr
    }

    private static func id(of source: TISInputSource) -> String {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func bool(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
}

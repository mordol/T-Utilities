import Carbon.HIToolbox
import CoreGraphics
import Foundation
import TUCore

/// Watches key releases and reports the ones in `keyCodes` (virtual key codes). Acting on release lets the app
/// handle the press first, as Karabiner's `to_after_key_up` does. The same tap rewrites key-modifier combos
/// (`remapper`); one tap serves both so a release is always seen before it is rewritten.
@MainActor
final class KeyReleaseWatcher {
    private var tap: SupervisedEventTap?
    private let onRelease: @MainActor (Int64) -> Void
    var keyCodes: Set<Int64> = []
    var remapper = ComboRemapper()

    var isWatching: Bool { tap != nil }

    init(onRelease: @escaping @MainActor (Int64) -> Void) {
        self.onRelease = onRelease
    }

    func start() {
        guard tap == nil else { return }
        let tap = SupervisedEventTap(types: [.keyDown, .keyUp], probeType: .keyUp) { [weak self] type, event in
            // Our own replacement coming back through the tap: already handled.
            guard let self, !ComboRemapper.isReplacement(event) else { return false }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isDown = type == .keyDown
            if !isDown, keyCodes.contains(keyCode) {
                // Act after the tap returns: switching input sources or launching pmset can stall input.
                Task { @MainActor [weak self] in
                    guard let self, isWatching else { return }
                    onRelease(keyCode)
                }
            }
            guard let target = remapper.remap(keyCode: keyCode, flags: event.flags, isDown: isDown),
                  let replacement = ComboRemapper.replacement(for: event, to: target) else { return false }
            replacement.post(tap: .cghidEventTap)
            return true
        }
        self.tap = tap
        tap.start()
    }

    func stop() {
        tap?.stop()
        tap = nil
    }
}

enum ReleaseKey {
    static let escapeKeyCode = Int64(kVK_Escape)
}

/// System actions behind key releases; faked in tests.
struct KeyReleaseActions {
    var selectASCIICapable: @MainActor () -> Void
    var sleepDisplays: @MainActor () -> Void

    static let system = KeyReleaseActions(
        selectASCIICapable: { InputSource.selectASCIICapable() },
        sleepDisplays: {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["displaysleepnow"]
            try? process.run()
        }
    )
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

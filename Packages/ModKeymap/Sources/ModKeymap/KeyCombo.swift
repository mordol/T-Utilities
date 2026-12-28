import CoreGraphics
import Foundation

/// ⇧⌃⌥⌘ as `CGEventFlags` raw bits. Left and right keys are not told apart.
struct ComboModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt64

    static let shift = ComboModifiers(rawValue: CGEventFlags.maskShift.rawValue)
    static let control = ComboModifiers(rawValue: CGEventFlags.maskControl.rawValue)
    static let option = ComboModifiers(rawValue: CGEventFlags.maskAlternate.rawValue)
    static let command = ComboModifiers(rawValue: CGEventFlags.maskCommand.rawValue)

    /// Display order: ⌃⌥⇧⌘, as in menus.
    static let all: [(modifier: ComboModifiers, symbol: String, deviceBits: UInt64)] = [
        (.control, "⌃", 0x1 | 0x2000),
        (.option, "⌥", 0x20 | 0x40),
        (.shift, "⇧", 0x2 | 0x4),
        (.command, "⌘", 0x8 | 0x10),
    ]

    init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    init(flags: CGEventFlags) {
        self.init(rawValue: flags.rawValue & Self.all.reduce(0) { $0 | $1.modifier.rawValue })
    }

    var symbols: String {
        Self.all.filter { contains($0.modifier) }.map(\.symbol).joined()
    }
}

/// A key with the modifiers that must be held with it.
struct KeyChord: Hashable, Codable, Sendable {
    var key: KeyCode
    var modifiers: ComboModifiers = []

    var name: String { modifiers.symbols + key.name }
}

/// Replaces one chord with another. Needs an event tap, so it applies to every keyboard.
struct ComboRule: Hashable, Codable, Sendable {
    var from: KeyChord
    var to: KeyChord

    /// A rule that maps a chord to itself does nothing and is not worth a tap.
    var isActive: Bool { from != to && from.key.virtualKeyCode != nil && to.key.virtualKeyCode != nil }
}

/// Replaces matching key events. A chord matches when exactly its modifiers are held, so `⌃H` does not catch `⌃⇧H`.
/// The key-up (and auto-repeat) of a remapped key follows the key-down even when the modifiers were released
/// first, so a remapped key is never left held down in the target app.
struct ComboRemapper {
    struct Target: Equatable {
        let keyCode: Int64
        let modifiers: ComboModifiers
    }

    private struct Source: Hashable {
        let keyCode: Int64
        let modifiers: ComboModifiers
    }

    private var targets: [Source: Target] = [:]
    /// Physical key code → what its key-down was turned into.
    private var held: [Int64: Target] = [:]

    var isEmpty: Bool { targets.isEmpty }

    /// The first rule wins for a chord listed twice.
    init(rules: [ComboRule] = []) {
        for rule in rules where rule.isActive {
            guard let from = rule.from.key.virtualKeyCode, let to = rule.to.key.virtualKeyCode else { continue }
            let source = Source(keyCode: from, modifiers: rule.from.modifiers)
            if targets[source] == nil { targets[source] = Target(keyCode: to, modifiers: rule.to.modifiers) }
        }
    }

    /// What a key event becomes, or `nil` to leave it alone.
    mutating func remap(keyCode: Int64, flags: CGEventFlags, isDown: Bool) -> Target? {
        if isDown {
            // Auto-repeat after the modifiers were let go still belongs to the remapped press.
            if let target = held[keyCode] ?? targets[Source(keyCode: keyCode, modifiers: ComboModifiers(flags: flags))] {
                held[keyCode] = target
                return target
            }
            return nil
        }
        return held.removeValue(forKey: keyCode)
    }

    /// Marks the events posted here, in `eventSourceUserData`.
    private static let marker: Int64 = 0x5455_4B4D // "TUKM"

    static func isReplacement(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
    }

    /// The event to post instead of `event`. A new one rather than the original changed in place: system
    /// shortcuts (input source on F19) are matched before the tap sees a key, so only a posted event reaches
    /// them. It is also left to work out its own text — a copy keeps the original key's (NUL for ⌃Space), and
    /// writing a string into an event keeps shortcuts from matching it.
    static func replacement(for event: CGEvent, to target: Target) -> CGEvent? {
        guard let new = CGEvent(
            keyboardEventSource: nil, virtualKey: CGKeyCode(target.keyCode), keyDown: event.type == .keyDown
        ) else { return nil }
        // fn and keypad belong to the key, not to what is held: system shortcuts on F-keys require fn.
        let keyFlags: CGEventFlags = [.maskSecondaryFn, .maskNumericPad]
        new.flags = flags(event.flags, for: target).subtracting(keyFlags).union(new.flags.intersection(keyFlags))
        for field in [CGEventField.keyboardEventAutorepeat, .keyboardEventKeyboardType] {
            new.setIntegerValueField(field, value: event.getIntegerValueField(field))
        }
        new.setIntegerValueField(.eventSourceUserData, value: marker)
        return new
    }

    /// `flags` with ⇧⌃⌥⌘ replaced by the target's. The left/right bits of a dropped modifier go with it.
    static func flags(_ flags: CGEventFlags, for target: Target) -> CGEventFlags {
        var raw = flags.rawValue
        for entry in ComboModifiers.all {
            raw &= ~entry.modifier.rawValue
            if !target.modifiers.contains(entry.modifier) { raw &= ~entry.deviceBits }
        }
        return CGEventFlags(rawValue: raw | target.modifiers.rawValue)
    }
}

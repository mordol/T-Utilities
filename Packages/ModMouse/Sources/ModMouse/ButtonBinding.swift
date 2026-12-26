import AppKit
import Foundation
import IOKit.hid

/// A key (with modifiers) a mouse button presses: down with the button, up with it.
struct KeyStroke: Codable, Hashable, Sendable {
    /// macOS virtual key code (same as the Carbon key code).
    var keyCode: Int
    /// `NSEvent.ModifierFlags` raw value (⌘⌥⌃⇧ only); the same bits as `CGEventFlags`.
    var modifiers: UInt

    static let modifierMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    init(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.modifierMask).rawValue
    }

    var flags: CGEventFlags { CGEventFlags(rawValue: UInt64(modifiers)) }
}

/// What one mouse button does. Buttons are numbered like `CGEvent`'s `mouseEventButtonNumber`
/// (0 left, 1 right, 2 middle, 3 back, 4 forward, 5…).
struct ButtonBinding: Codable, Hashable, Identifiable, Sendable {
    var button: Int
    var action: MouseAction
    /// Used when `action == .keystroke`.
    var key: KeyStroke?

    var id: Int { button }

    static let back = 3
    static let forward = 4
    /// Left and right clicks are never taken over.
    static let lowestBindable = 2

    static func title(of button: Int) -> String {
        switch button {
        case 2: "가운데 버튼 (2)"
        case back: "뒤로 버튼 (3)"
        case forward: "앞으로 버튼 (4)"
        default: "버튼 \(button)"
        }
    }

    /// Settings before custom buttons: only back/forward, each stored as an action raw value.
    static func legacy(back: String?, forward: String?) -> [ButtonBinding] {
        [
            ButtonBinding(button: Self.back, action: back.flatMap(MouseAction.init(rawValue:)) ?? .showDesktop),
            ButtonBinding(button: Self.forward, action: forward.flatMap(MouseAction.init(rawValue:)) ?? .missionControl),
        ]
    }

    static func decode(_ data: Data?) -> [ButtonBinding]? {
        data.flatMap { try? JSONDecoder().decode([ButtonBinding].self, from: $0) }
    }

    static func encode(_ bindings: [ButtonBinding]) -> Data? {
        try? JSONEncoder().encode(bindings)
    }

    /// The tap's view: buttons that do something. A keystroke without a key yet does nothing.
    static func activeActions(_ bindings: [ButtonBinding]) -> [Int: ButtonBinding] {
        Dictionary(
            bindings
                .filter { $0.action != .passThrough && ($0.action != .keystroke || $0.key != nil) }
                .map { ($0.button, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

/// A connected mouse and how many buttons its HID descriptor declares.
struct MouseButtonSpec: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// Highest HID button usage. Receivers (e.g. Logitech Unifying/Lightspeed) declare 16 whatever mouse is
    /// paired, so this is an upper bound, not proof the button exists.
    let buttonCount: Int

    /// HID button usage N is `CGEvent` button number N-1.
    func has(button: Int) -> Bool { button < buttonCount }

    /// External mice and pointers; reads the descriptor only (no device open, no permission).
    static func connected() -> [MouseButtonSpec] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Int]] = [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Pointer],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as NSArray as CFArray)
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        var specs: [String: MouseButtonSpec] = [:]
        for device in devices {
            guard (property(device, kIOHIDBuiltInKey) as? Bool) != true else { continue }
            let filter: [String: Int] = [kIOHIDElementUsagePageKey: kHIDPage_Button]
            let elements = (IOHIDDeviceCopyMatchingElements(device, filter as NSDictionary as CFDictionary, 0)
                as? [IOHIDElement]) ?? []
            let count = Int(elements.map(IOHIDElementGetUsage).max() ?? 0)
            guard count > 0 else { continue }
            let name = property(device, kIOHIDProductKey) as? String ?? "마우스"
            let location = property(device, kIOHIDLocationIDKey) as? Int ?? 0
            let id = "\(name)#\(location)"
            // One mouse can expose several HID interfaces; keep the largest declaration.
            if (specs[id]?.buttonCount ?? 0) < count {
                specs[id] = MouseButtonSpec(id: id, name: name, buttonCount: count)
            }
        }
        return specs.values.sorted { $0.name < $1.name }
    }

    private static func property(_ device: IOHIDDevice, _ key: String) -> Any? {
        IOHIDDeviceGetProperty(device, key as CFString)
    }
}

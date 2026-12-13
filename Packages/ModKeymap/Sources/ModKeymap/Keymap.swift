import Foundation

/// A keyboard model, the unit a keymap is kept for. Identical keyboards share one keymap, as in Karabiner-Elements.
/// The built-in keyboard reports vendor/product 0, so the product name is part of the identity.
struct DeviceID: Hashable, Codable, Sendable {
    let vendorID: Int
    let productID: Int
    let product: String

    var title: String {
        vendorID == 0 && productID == 0 ? product : "\(product) [VID: \(vendorID), PID: \(productID)]"
    }

    /// Karabiner-Elements' virtual keyboard: remapping it would change everything Karabiner sends.
    var isIgnored: Bool {
        vendorID == 0x5AC && productID == 0x24F
    }
}

struct KeyRule: Hashable, Codable, Sendable {
    var from: KeyCode
    var to: KeyCode
}

/// Which keymap a rule list belongs to.
enum KeymapTarget: Hashable, Sendable {
    case allDevices
    case device(DeviceID)
}

/// Simple modifications: one list for every keyboard plus one per keyboard. A device rule wins over an
/// all-devices rule for the same key.
struct Keymap: Codable, Equatable, Sendable {
    static let sourceKey = "HIDKeyboardModifierMappingSrc"
    static let destinationKey = "HIDKeyboardModifierMappingDst"

    var allDevices: [KeyRule] = []
    var devices: [DeviceID: [KeyRule]] = [:]

    func rules(for target: KeymapTarget) -> [KeyRule] {
        switch target {
        case .allDevices: allDevices
        case .device(let id): devices[id] ?? []
        }
    }

    mutating func setRules(_ rules: [KeyRule], for target: KeymapTarget) {
        switch target {
        case .allDevices: allDevices = rules
        case .device(let id): devices[id] = rules.isEmpty ? nil : rules
        }
    }

    /// The `UserKeyMapping` value for one keyboard, sorted by source key. Empty when no rule applies.
    func userKeyMapping(for device: DeviceID) -> [[String: UInt64]] {
        guard !device.isIgnored else { return [] }
        var merged: [KeyCode: KeyCode] = [:]
        for rule in allDevices + (devices[device] ?? []) {
            merged[rule.from] = rule.to
        }
        return merged.sorted { $0.key.value < $1.key.value }.map {
            [Self.sourceKey: $0.key.value, Self.destinationKey: $0.value.value]
        }
    }

    // MARK: - Storage

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    static func decoded(_ data: Data?) -> Keymap {
        data.flatMap { try? JSONDecoder().decode(Keymap.self, from: $0) } ?? Keymap()
    }
}

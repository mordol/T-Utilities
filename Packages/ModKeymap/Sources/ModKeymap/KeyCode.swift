/// A key as the HID event system sees it: `usage page << 32 | usage` (the value `UserKeyMapping` takes).
/// Names follow Karabiner-Elements' simple modifications.
struct KeyCode: Hashable, Codable, Sendable {
    let value: UInt64

    init(_ value: UInt64) {
        self.value = value
    }

    /// Keyboard/keypad page (0x07).
    static func keyboard(_ usage: UInt64) -> KeyCode {
        KeyCode(0x7_0000_0000 | usage)
    }

    var name: String {
        Self.names[self] ?? String(format: "0x%llX", value)
    }

    static func named(_ name: String) -> KeyCode? {
        all.first { $0.name == name }
    }

    /// Picker order.
    static let all: [KeyCode] = table.map(\.code)

    private static let names: [KeyCode: String] = Dictionary(uniqueKeysWithValues: table.map { ($0.code, $0.name) })

    private static let table: [(name: String, code: KeyCode)] = {
        var keys: [(String, KeyCode)] = []
        for (offset, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            keys.append((String(letter), .keyboard(0x04 + UInt64(offset))))
        }
        for digit in 1...9 { keys.append(("\(digit)", .keyboard(0x1D + UInt64(digit)))) }
        keys.append(("0", .keyboard(0x27)))
        keys += [
            ("return_or_enter", .keyboard(0x28)),
            ("escape", .keyboard(0x29)),
            ("delete_or_backspace", .keyboard(0x2A)),
            ("tab", .keyboard(0x2B)),
            ("spacebar", .keyboard(0x2C)),
            ("hyphen", .keyboard(0x2D)),
            ("equal_sign", .keyboard(0x2E)),
            ("open_bracket", .keyboard(0x2F)),
            ("close_bracket", .keyboard(0x30)),
            ("backslash", .keyboard(0x31)),
            ("non_us_pound", .keyboard(0x32)),
            ("semicolon", .keyboard(0x33)),
            ("quote", .keyboard(0x34)),
            ("grave_accent_and_tilde", .keyboard(0x35)),
            ("comma", .keyboard(0x36)),
            ("period", .keyboard(0x37)),
            ("slash", .keyboard(0x38)),
            ("caps_lock", .keyboard(0x39)),
        ]
        for number in 1...12 { keys.append(("f\(number)", .keyboard(0x39 + UInt64(number)))) }
        keys += [
            ("print_screen", .keyboard(0x46)),
            ("scroll_lock", .keyboard(0x47)),
            ("pause", .keyboard(0x48)),
            ("insert", .keyboard(0x49)),
            ("home", .keyboard(0x4A)),
            ("page_up", .keyboard(0x4B)),
            ("delete_forward", .keyboard(0x4C)),
            ("end", .keyboard(0x4D)),
            ("page_down", .keyboard(0x4E)),
            ("right_arrow", .keyboard(0x4F)),
            ("left_arrow", .keyboard(0x50)),
            ("down_arrow", .keyboard(0x51)),
            ("up_arrow", .keyboard(0x52)),
            ("keypad_num_lock", .keyboard(0x53)),
            ("keypad_slash", .keyboard(0x54)),
            ("keypad_asterisk", .keyboard(0x55)),
            ("keypad_hyphen", .keyboard(0x56)),
            ("keypad_plus", .keyboard(0x57)),
            ("keypad_enter", .keyboard(0x58)),
        ]
        for digit in 1...9 { keys.append(("keypad_\(digit)", .keyboard(0x58 + UInt64(digit)))) }
        keys += [
            ("keypad_0", .keyboard(0x62)),
            ("keypad_period", .keyboard(0x63)),
            ("non_us_backslash", .keyboard(0x64)),
            ("application", .keyboard(0x65)),
            ("keypad_equal_sign", .keyboard(0x67)),
        ]
        for number in 13...24 { keys.append(("f\(number)", .keyboard(0x5B + UInt64(number)))) }
        keys += [
            ("lang1", .keyboard(0x90)),
            ("lang2", .keyboard(0x91)),
            ("left_control", .keyboard(0xE0)),
            ("left_shift", .keyboard(0xE1)),
            ("left_option", .keyboard(0xE2)),
            ("left_command", .keyboard(0xE3)),
            ("right_control", .keyboard(0xE4)),
            ("right_shift", .keyboard(0xE5)),
            ("right_option", .keyboard(0xE6)),
            ("right_command", .keyboard(0xE7)),
            // Apple vendor top case page.
            ("fn", KeyCode(0xFF_0000_0003)),
        ]
        return keys
    }()
}

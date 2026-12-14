import Carbon.HIToolbox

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

    /// macOS virtual key code, what an event tap sees. `nil` for modifiers (a modifier is released after every
    /// shortcut it was part of) and for keys whose code is not fixed.
    var virtualKeyCode: Int64? {
        Self.virtualKeyCodes[name].map(Int64.init)
    }

    /// Keys a key-release action can watch.
    static let releaseKeys: [KeyCode] = all.filter { $0.virtualKeyCode != nil }

    private static let virtualKeyCodes: [String: Int] = {
        var codes: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        ]
        codes.merge([
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
            "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        ]) { $1 }
        codes.merge([
            "keypad_0": kVK_ANSI_Keypad0, "keypad_1": kVK_ANSI_Keypad1, "keypad_2": kVK_ANSI_Keypad2,
            "keypad_3": kVK_ANSI_Keypad3, "keypad_4": kVK_ANSI_Keypad4, "keypad_5": kVK_ANSI_Keypad5,
            "keypad_6": kVK_ANSI_Keypad6, "keypad_7": kVK_ANSI_Keypad7, "keypad_8": kVK_ANSI_Keypad8,
            "keypad_9": kVK_ANSI_Keypad9,
        ]) { $1 }
        codes.merge([
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
            "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13,
            "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19,
            "f20": kVK_F20,
        ]) { $1 }
        codes.merge([
            "return_or_enter": kVK_Return, "escape": kVK_Escape, "delete_or_backspace": kVK_Delete,
            "tab": kVK_Tab, "spacebar": kVK_Space, "hyphen": kVK_ANSI_Minus, "equal_sign": kVK_ANSI_Equal,
            "open_bracket": kVK_ANSI_LeftBracket, "close_bracket": kVK_ANSI_RightBracket,
            "backslash": kVK_ANSI_Backslash, "semicolon": kVK_ANSI_Semicolon, "quote": kVK_ANSI_Quote,
            "grave_accent_and_tilde": kVK_ANSI_Grave, "comma": kVK_ANSI_Comma, "period": kVK_ANSI_Period,
            "slash": kVK_ANSI_Slash, "non_us_backslash": kVK_ISO_Section,
            "insert": kVK_Help, "home": kVK_Home, "page_up": kVK_PageUp, "delete_forward": kVK_ForwardDelete,
            "end": kVK_End, "page_down": kVK_PageDown, "right_arrow": kVK_RightArrow,
            "left_arrow": kVK_LeftArrow, "down_arrow": kVK_DownArrow, "up_arrow": kVK_UpArrow,
            "keypad_num_lock": kVK_ANSI_KeypadClear, "keypad_slash": kVK_ANSI_KeypadDivide,
            "keypad_asterisk": kVK_ANSI_KeypadMultiply, "keypad_hyphen": kVK_ANSI_KeypadMinus,
            "keypad_plus": kVK_ANSI_KeypadPlus, "keypad_enter": kVK_ANSI_KeypadEnter,
            "keypad_period": kVK_ANSI_KeypadDecimal, "keypad_equal_sign": kVK_ANSI_KeypadEquals,
        ]) { $1 }
        return codes
    }()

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

import Foundation
import Testing
@testable import ModKeymap

struct KeymapTests {
    let split = DeviceID(vendorID: 0x1209, productID: 0x1, product: "Split-keyboard")
    let receiver = DeviceID(vendorID: 0x25A7, productID: 0xFA11, product: "2.4G Wireless Receiver")

    private func key(_ name: String) -> KeyCode {
        KeyCode.named(name)!
    }

    @Test func convertsRuleToUserKeyMapping() {
        var keymap = Keymap()
        keymap.setRules([KeyRule(from: key("right_option"), to: key("f19"))], for: .device(split))
        #expect(keymap.userKeyMapping(for: split) == [
            ["HIDKeyboardModifierMappingSrc": 0x7_0000_00E6, "HIDKeyboardModifierMappingDst": 0x7_0000_006E],
        ])
    }

    @Test func keyTableMatchesHIDUsages() {
        #expect(key("a").value == 0x7_0000_0004)
        #expect(key("1").value == 0x7_0000_001E)
        #expect(key("0").value == 0x7_0000_0027)
        #expect(key("caps_lock").value == 0x7_0000_0039)
        #expect(key("f1").value == 0x7_0000_003A)
        #expect(key("f12").value == 0x7_0000_0045)
        #expect(key("f13").value == 0x7_0000_0068)
        #expect(key("f24").value == 0x7_0000_0073)
        #expect(key("keypad_1").value == 0x7_0000_0059)
        #expect(key("left_control").value == 0x7_0000_00E0)
        #expect(Set(KeyCode.all.map(\.name)).count == KeyCode.all.count)
        #expect(Set(KeyCode.all).count == KeyCode.all.count)
    }

    @Test func deviceRuleWinsOverAllDevicesRule() {
        var keymap = Keymap()
        keymap.setRules([
            KeyRule(from: key("caps_lock"), to: key("escape")),
            KeyRule(from: key("right_option"), to: key("f18")),
        ], for: .allDevices)
        keymap.setRules([KeyRule(from: key("right_option"), to: key("f19"))], for: .device(split))

        #expect(keymap.userKeyMapping(for: split) == [
            [Keymap.sourceKey: key("caps_lock").value, Keymap.destinationKey: key("escape").value],
            [Keymap.sourceKey: key("right_option").value, Keymap.destinationKey: key("f19").value],
        ])
        // Other keyboards get the all-devices rules only.
        #expect(keymap.userKeyMapping(for: receiver) == [
            [Keymap.sourceKey: key("caps_lock").value, Keymap.destinationKey: key("escape").value],
            [Keymap.sourceKey: key("right_option").value, Keymap.destinationKey: key("f18").value],
        ])
    }

    @Test func ignoresKarabinerVirtualKeyboard() {
        let karabiner = DeviceID(vendorID: 0x5AC, productID: 0x24F, product: "Karabiner DriverKit VirtualHIDKeyboard 1.8.0")
        var keymap = Keymap()
        keymap.setRules([KeyRule(from: key("caps_lock"), to: key("escape"))], for: .allDevices)
        #expect(keymap.userKeyMapping(for: karabiner) == [])
    }

    @Test func emptyDeviceRulesAreDropped() {
        var keymap = Keymap()
        keymap.setRules([KeyRule(from: key("a"), to: key("b"))], for: .device(split))
        keymap.setRules([], for: .device(split))
        #expect(keymap.devices.isEmpty)
    }

    @Test func encodesAndDecodes() {
        var keymap = Keymap()
        keymap.setRules([KeyRule(from: key("caps_lock"), to: key("escape"))], for: .allDevices)
        keymap.setRules([KeyRule(from: key("right_option"), to: key("f19"))], for: .device(split))
        #expect(Keymap.decoded(keymap.encoded()) == keymap)
        #expect(Keymap.decoded(nil) == Keymap())
        #expect(Keymap.decoded(Data("garbage".utf8)) == Keymap())
    }
}

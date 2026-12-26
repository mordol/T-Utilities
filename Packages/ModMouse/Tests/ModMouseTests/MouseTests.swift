import AppKit
import Testing
import TUCore
@testable import ModMouse

struct PointerSpeedTests {
    @Test func matchesLinearMouseResolutionScale() {
        #expect(PointerTuner.resolution(forSpeed: 0) == 1200)
        #expect(abs(PointerTuner.resolution(forSpeed: 1) - 40) < 0.0001)
        // The user's LinearMouse speed 0.08.
        #expect(abs(PointerTuner.resolution(forSpeed: 0.08) - 361.45) < 0.01)
    }

    @Test func accelerationKeyFollowsReportedType() {
        #expect(PointerTuner.accelerationKey(reportedType: "HIDMouseAcceleration", hasPointerAcceleration: false) == "HIDMouseAcceleration")
        #expect(PointerTuner.accelerationKey(reportedType: "HIDPointerAcceleration", hasPointerAcceleration: false) == "HIDPointerAcceleration")
        // Trackpads are left to the system.
        #expect(PointerTuner.accelerationKey(reportedType: "HIDTrackpadAcceleration", hasPointerAcceleration: true) == nil)
    }

    @Test func accelerationKeyIsGuessedWhenNotReported() {
        // #23: these mice used to be skipped entirely.
        #expect(PointerTuner.accelerationKey(reportedType: nil, hasPointerAcceleration: true) == "HIDPointerAcceleration")
        #expect(PointerTuner.accelerationKey(reportedType: nil, hasPointerAcceleration: false) == "HIDMouseAcceleration")
    }
}

struct ScrollTransformTests {
    @Test func passesThroughWhenInactiveOrZero() {
        #expect(ScrollOptions.transformedLines(delta: 3, options: .init(reverse: false, lines: 0)) == nil)
        #expect(ScrollOptions.transformedLines(delta: 0, options: .init(reverse: true, lines: 3)) == nil)
    }

    @Test func reversesAndLinearizes() {
        #expect(ScrollOptions.transformedLines(delta: 2, options: .init(reverse: true, lines: 0)) == -2)
        #expect(ScrollOptions.transformedLines(delta: -7, options: .init(reverse: false, lines: 3)) == -3)
        #expect(ScrollOptions.transformedLines(delta: 1, options: .init(reverse: true, lines: 3)) == -3)
    }
}

struct BatteryDecodeTests {
    @Test func batteryStatusFromG304() {
        // Real G304 reply: 90 %, next level 50 %, discharging.
        #expect(BatteryFeature.batteryStatus.decode([0x5A, 0x32, 0x00]) == BatteryReading(level: 90, chargeState: .discharging))
    }

    @Test func unifiedBatteryFallsBackToLevelFlags() {
        #expect(BatteryFeature.unifiedBattery.decode([0, 0x04, 1]) == BatteryReading(level: 50, chargeState: .charging))
    }

    @Test func voltageMapsLinearly() {
        // 3850 mV → 50 %, not charging.
        #expect(BatteryFeature.batteryVoltage.decode([0x0F, 0x0A, 0x00]) == BatteryReading(level: 50, chargeState: .discharging))
        #expect(BatteryFeature.batteryVoltage.decode([0x10, 0x68, 0x83]) == BatteryReading(level: 100, chargeState: .full))
    }

    @Test func shortNameAndSymbol() {
        #expect(MouseModule.shortName("G304 Lightspeed Wireless Gaming Mouse") == "G304")
        #expect(MouseModule.batterySymbol(.init(level: 90, chargeState: .discharging)) == "battery.100percent")
        #expect(MouseModule.batterySymbol(.init(level: 20, chargeState: .discharging)) == "battery.25percent")
    }
}

@MainActor
struct BatteryToggleTests {
    static func makeModule(defaults: UserDefaults = UserDefaults(suiteName: "ModMouseTests.\(UUID().uuidString)")!) -> MouseModule {
        MouseModule(context: ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "mouse"),
            log: ModuleLog(category: "test"),
            popover: PopoverControl()
        ))
    }

    @Test func shownByDefault() {
        let module = Self.makeModule()
        #expect(module.showBattery)
        #expect(module.makePopoverSection() != nil)
    }

    @Test func offIsPersisted() {
        let defaults = UserDefaults(suiteName: "ModMouseTests.\(UUID().uuidString)")!
        Self.makeModule(defaults: defaults).showBattery = false
        #expect(defaults.object(forKey: "module.mouse.showBattery") as? Bool == false)
        #expect(Self.makeModule(defaults: defaults).showBattery == false)
    }

    @Test func offHidesPopoverSection() {
        let module = Self.makeModule()
        module.showBattery = false
        #expect(module.makePopoverSection() == nil)
        module.showBattery = true
        #expect(module.makePopoverSection() != nil)
    }

    @Test func turningOffStopsMonitoring() {
        let module = Self.makeModule()
        module.startBattery()
        #expect(module.isBatteryMonitoring)
        module.showBattery = false
        #expect(!module.isBatteryMonitoring)
        #expect(module.batteries.isEmpty)
    }

    @Test func turningOnBeforeStartDoesNotMonitor() {
        let module = Self.makeModule()
        module.showBattery = false
        module.showBattery = true
        #expect(!module.isBatteryMonitoring)
    }
}

struct ButtonBindingTests {
    @Test func legacySettingsKeepBackAndForward() {
        let bindings = ButtonBinding.legacy(back: "appExpose", forward: nil)
        #expect(bindings == [
            ButtonBinding(button: 3, action: .appExpose),
            ButtonBinding(button: 4, action: .missionControl),
        ])
        #expect(ButtonBinding.legacy(back: "bogus", forward: "passThrough").map(\.action) == [.showDesktop, .passThrough])
    }

    @Test func bindingsRoundTrip() {
        let bindings = [
            ButtonBinding(button: 3, action: .passThrough),
            ButtonBinding(button: 5, action: .keystroke, key: KeyStroke(keyCode: 0x21, modifiers: [.command, .function])),
        ]
        #expect(ButtonBinding.decode(ButtonBinding.encode(bindings)) == bindings)
        // Fn is not a modifier a key press can carry here.
        #expect(bindings[1].key?.modifiers == NSEvent.ModifierFlags.command.rawValue)
        #expect(ButtonBinding.decode(Data("junk".utf8)) == nil)
    }

    @Test func onlyBindingsThatDoSomethingReachTheTap() {
        let active = ButtonBinding.activeActions([
            ButtonBinding(button: 3, action: .passThrough),
            ButtonBinding(button: 4, action: .missionControl),
            ButtonBinding(button: 5, action: .keystroke),
            ButtonBinding(button: 6, action: .keystroke, key: KeyStroke(keyCode: 0x7A, modifiers: [])),
        ])
        #expect(active.keys.sorted() == [4, 6])
    }

    @Test func keyStrokeFlagsMatchCGEventFlags() {
        let stroke = KeyStroke(keyCode: 0x21, modifiers: [.command, .shift])
        #expect(stroke.flags == [.maskCommand, .maskShift])
    }

    @Test func specCountsHIDUsagesFromOne() {
        let fiveButtons = MouseButtonSpec(id: "a", name: "G304", buttonCount: 5)
        #expect(fiveButtons.has(button: 4))
        #expect(!fiveButtons.has(button: 5))
    }
}

struct KeyStrokeTapTests {
    let rightOption = 0x3D

    @Test func doubleTappedRightOptionIsTwoFlagsChangedPairs() {
        let stroke = KeyStroke(keyCode: rightOption, modifiers: [], taps: 2)
        let down = CGEventFlags.maskAlternate.union(CGEventFlags(rawValue: 0x40))
        let tap = [
            KeyStroke.Event(keyCode: rightOption, isDown: true, isFlagsChanged: true, flags: down),
            KeyStroke.Event(keyCode: rightOption, isDown: false, isFlagsChanged: true, flags: []),
        ]
        #expect(stroke.pressEvents == tap + tap)
        #expect(stroke.releaseEvents.isEmpty)
    }

    @Test func singleTapHoldsUntilRelease() {
        let stroke = KeyStroke(keyCode: 0x21, modifiers: [.command])
        #expect(stroke.pressEvents == [KeyStroke.Event(keyCode: 0x21, isDown: true, isFlagsChanged: false, flags: .maskCommand)])
        #expect(stroke.releaseEvents == [KeyStroke.Event(keyCode: 0x21, isDown: false, isFlagsChanged: false, flags: .maskCommand)])
    }

    @Test func settingsFromBeforeTapsDecodeAsOneTap() throws {
        let old = #"[{"button":5,"action":"keystroke","key":{"keyCode":33,"modifiers":1048576}}]"#
        let bindings = try #require(ButtonBinding.decode(Data(old.utf8)))
        #expect(bindings.first?.key?.tapCount == 1)
    }
}

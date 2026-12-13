import Carbon.HIToolbox
import Foundation
import Testing
import TUCore
@testable import ModKeymap

@MainActor
final class ActionLog {
    var asciiSwitches = 0
    var displaySleeps = 0

    var actions: KeyReleaseActions {
        KeyReleaseActions(
            selectASCIICapable: { [unowned self] in asciiSwitches += 1 },
            sleepDisplays: { [unowned self] in displaySleeps += 1 }
        )
    }
}

@MainActor
struct KeyReleaseTests {
    private func makeModule(defaults: UserDefaults, log: ActionLog = ActionLog()) -> KeymapModule {
        let context = ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "keymap"),
            log: ModuleLog(category: "test.keymap"),
            popover: PopoverControl()
        )
        return KeymapModule(context: context, makeBackend: { FakeBackend() }, actions: log.actions)
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "KeyReleaseTests.\(UUID().uuidString)")!
    }

    private func key(_ name: String) -> KeyCode {
        KeyCode.named(name)!
    }

    @Test func releaseKeysUseMacVirtualKeyCodes() {
        #expect(key("f18").virtualKeyCode == 0x4F)
        #expect(key("f13").virtualKeyCode == 0x69)
        #expect(key("f1").virtualKeyCode == 0x7A)
        #expect(key("a").virtualKeyCode == 0x00)
        #expect(key("j").virtualKeyCode == 0x26)
        #expect(key("0").virtualKeyCode == 0x1D)
        #expect(key("spacebar").virtualKeyCode == 0x31)
        #expect(key("escape").virtualKeyCode == ReleaseKey.escapeKeyCode)
        #expect(key("up_arrow").virtualKeyCode == 0x7E)
        #expect(key("keypad_enter").virtualKeyCode == 0x4C)
        let codes = KeyCode.releaseKeys.compactMap(\.virtualKeyCode)
        #expect(Set(codes).count == codes.count)
    }

    @Test func modifiersAndUnfixedKeysCannotBeReleaseKeys() {
        for name in ["left_command", "right_option", "left_shift", "right_control", "caps_lock", "fn", "f21", "lang1"] {
            #expect(key(name).virtualKeyCode == nil, "\(name)")
            #expect(!KeyCode.releaseKeys.contains(key(name)), "\(name)")
        }
        #expect(KeyCode.releaseKeys.contains(key("f18")))
        #expect(KeyCode.releaseKeys.contains(key("page_down")))
    }

    @Test func escapeReleaseSwitchesOnlyWhenOn() {
        let log = ActionLog()
        let module = makeModule(defaults: makeDefaults(), log: log)
        module.keyReleased(ReleaseKey.escapeKeyCode)
        #expect(log.asciiSwitches == 0)
        module.escapeToASCII = true
        module.keyReleased(ReleaseKey.escapeKeyCode)
        module.keyReleased(Int64(kVK_ANSI_A))
        #expect(log.asciiSwitches == 1)
        #expect(log.displaySleeps == 0)
    }

    @Test func displaySleepKeyReleaseSleepsDisplays() {
        let log = ActionLog()
        let module = makeModule(defaults: makeDefaults(), log: log)
        module.keyReleased(key("f18").virtualKeyCode!)
        #expect(log.displaySleeps == 0)                 // no key chosen
        module.displaySleepKey = key("f18")
        module.keyReleased(key("f18").virtualKeyCode!)
        module.keyReleased(key("f19").virtualKeyCode!)
        module.keyReleased(ReleaseKey.escapeKeyCode)
        #expect(log.displaySleeps == 1)
        #expect(log.asciiSwitches == 0)
    }

    @Test func optionsAreOffByDefaultAndPersist() {
        let defaults = makeDefaults()
        let first = makeModule(defaults: defaults)
        #expect(!first.escapeToASCII)
        #expect(first.displaySleepKey == nil)
        first.escapeToASCII = true
        first.displaySleepKey = key("f18")
        let second = makeModule(defaults: defaults)
        #expect(second.escapeToASCII)
        #expect(second.displaySleepKey == key("f18"))
        second.displaySleepKey = nil
        #expect(makeModule(defaults: defaults).displaySleepKey == nil)
    }

    @Test func anyNonModifierKeyCanSleepDisplays() {
        let log = ActionLog()
        let module = makeModule(defaults: makeDefaults(), log: log)
        module.displaySleepKey = key("page_down")
        module.keyReleased(key("page_down").virtualKeyCode!)
        module.keyReleased(key("f18").virtualKeyCode!)
        #expect(log.displaySleeps == 1)
    }

    @Test func storesKeyByNameAndDropsUnwatchableNames() {
        let defaults = makeDefaults()
        defaults.set("f18", forKey: "module.keymap.displaySleepKey")      // also what earlier builds saved
        #expect(makeModule(defaults: defaults).displaySleepKey == key("f18"))
        defaults.set("right_option", forKey: "module.keymap.displaySleepKey")
        #expect(makeModule(defaults: defaults).displaySleepKey == nil)
        defaults.set("nonsense", forKey: "module.keymap.displaySleepKey")
        #expect(makeModule(defaults: defaults).displaySleepKey == nil)
    }

    @Test func watchesOnlyWhileStartedAndAnActionIsOn() async throws {
        let module = makeModule(defaults: makeDefaults())
        module.escapeToASCII = true
        #expect(!module.isWatchingKeys)                 // not started: no tap

        try await module.start()
        #expect(module.isWatchingKeys)
        module.escapeToASCII = false
        #expect(!module.isWatchingKeys)
        module.displaySleepKey = key("f18")
        #expect(module.isWatchingKeys)
        module.displaySleepKey = nil
        #expect(!module.isWatchingKeys)
        module.escapeToASCII = true

        await module.stop()
        #expect(!module.isWatchingKeys)
        module.displaySleepKey = key("f18")                   // changing options after stop must not start a tap
        #expect(!module.isWatchingKeys)
    }

    @Test func startsWatchingWhenSavedOn() async throws {
        let defaults = makeDefaults()
        makeModule(defaults: defaults).displaySleepKey = key("f18")
        let module = makeModule(defaults: defaults)
        try await module.start()
        #expect(module.isWatchingKeys)
        await module.stop()
    }

    @Test func needsAccessibilityOnlyWithAnAction() {
        let module = makeModule(defaults: makeDefaults())
        #expect(module.status == .running)
        module.displaySleepKey = key("f18")
        #expect(module.status == (Permission.accessibility.isGranted ? .running : .needsPermission(.accessibility)))
    }
}

/// Switches the real input source: Korean 2-Set → ABC through the same call the Escape tap makes, then restores
/// the original. Runs only with KEYMAP_LIVE=1 and needs the Korean 2-Set input source enabled.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KEYMAP_LIVE"] == "1"))
struct LiveInputSourceTests {
    @Test func selectsASCIICapableLayoutFromKorean() throws {
        let original = try #require(InputSource.currentID())
        defer { InputSource.select(id: original) }
        try #require(InputSource.select(id: "com.apple.inputmethod.Korean.2SetKorean"), "Korean 2-Set must be enabled")
        #expect(InputSource.currentID() == "com.apple.inputmethod.Korean.2SetKorean")

        #expect(InputSource.selectASCIICapable())
        let now = try #require(InputSource.currentID())
        #expect(now.hasPrefix("com.apple.keylayout."), "\(now)")
        // Already ASCII: nothing to do.
        #expect(!InputSource.selectASCIICapable())
    }
}

import AppKit
import CoreGraphics
import Foundation
import Testing
import TUCore
@testable import ModKeymap

@MainActor
struct KeyComboTests {
    private func chord(_ name: String, _ modifiers: ComboModifiers = []) -> KeyChord {
        KeyChord(key: KeyCode.named(name)!, modifiers: modifiers)
    }

    private func code(_ name: String) -> Int64 {
        KeyCode.named(name)!.virtualKeyCode!
    }

    private func remapper(_ from: KeyChord, _ to: KeyChord) -> ComboRemapper {
        ComboRemapper(rules: [ComboRule(from: from, to: to)])
    }

    @Test func controlHBecomesBackspace() {
        var remapper = remapper(chord("h", .control), chord("delete_or_backspace"))
        let target = remapper.remap(keyCode: code("h"), flags: .maskControl, isDown: true)
        #expect(target == .init(keyCode: code("delete_or_backspace"), modifiers: []))
    }

    @Test func modifiersMustMatchExactly() {
        var remapper = remapper(chord("h", .control), chord("delete_or_backspace"))
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: true) == nil)
        #expect(remapper.remap(keyCode: code("h"), flags: [.maskControl, .maskShift], isDown: true) == nil)
        #expect(remapper.remap(keyCode: code("j"), flags: .maskControl, isDown: true) == nil)
    }

    @Test func nonModifierFlagsAndSideBitsDoNotBreakAMatch() {
        var remapper = remapper(chord("h", .control), chord("delete_or_backspace"))
        let flags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlphaShift.rawValue | 0x1)
        #expect(remapper.remap(keyCode: code("h"), flags: flags, isDown: true) != nil)
    }

    @Test func allFourModifiersCombine() {
        let all: ComboModifiers = [.shift, .control, .option, .command]
        var remapper = remapper(chord("a", all), chord("b", [.command, .shift]))
        let flags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        let target = remapper.remap(keyCode: code("a"), flags: flags, isDown: true)
        #expect(target == .init(keyCode: code("b"), modifiers: [.command, .shift]))
        #expect(ComboRemapper.flags(flags, for: target!) == [.maskCommand, .maskShift])
    }

    @Test func flagsKeepOtherBitsAndDropSideBitsOfRemovedModifiers() {
        let target = ComboRemapper.Target(keyCode: 0, modifiers: .command)
        let held = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1 | CGEventFlags.maskAlphaShift.rawValue)
        #expect(ComboRemapper.flags(held, for: target) == [.maskCommand, .maskAlphaShift])
    }

    @Test func keyUpFollowsKeyDownEvenAfterModifiersAreReleased() {
        var remapper = remapper(chord("h", .control), chord("delete_or_backspace"))
        let target = remapper.remap(keyCode: code("h"), flags: .maskControl, isDown: true)
        #expect(remapper.remap(keyCode: code("h"), flags: .maskControl, isDown: true) == target)
        // Control was let go before h: repeat and release still belong to the remapped press.
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: true) == target)
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: false) == target)
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: false) == nil)
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: true) == nil)
    }

    @Test func plainKeyUpIsLeftAlone() {
        var remapper = remapper(chord("h", .control), chord("delete_or_backspace"))
        #expect(remapper.remap(keyCode: code("h"), flags: [], isDown: false) == nil)
    }

    @Test func firstRuleWinsForTheSameChord() {
        var remapper = ComboRemapper(rules: [
            ComboRule(from: chord("h", .control), to: chord("a")),
            ComboRule(from: chord("h", .control), to: chord("b")),
        ])
        #expect(remapper.remap(keyCode: code("h"), flags: .maskControl, isDown: true)?.keyCode == code("a"))
    }

    @Test func identityAndUnmappableRulesAreInactive() {
        #expect(!ComboRule(from: chord("h", .control), to: chord("h", .control)).isActive)
        #expect(!ComboRule(from: chord("h", .control), to: chord("caps_lock")).isActive)
        #expect(ComboRemapper(rules: [ComboRule(from: chord("h", .control), to: chord("h", .control))]).isEmpty)
    }

    /// A real key event carries the text it types, and changing the key code does not change that text:
    /// ⌃⇧Space → x would still "type" the NUL of ⌃Space.
    @Test(arguments: ["x", "delete_or_backspace", "left_arrow", "f19", "spacebar"])
    func rewrittenEventTypesTheTargetKey(name: String) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code("spacebar")), keyDown: true))
        event.flags = [.maskControl, .maskShift]
        var nul: [UniChar] = [0]
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &nul)

        let replacement = try #require(ComboRemapper.replacement(for: event, to: .init(keyCode: code(name), modifiers: [])))

        let typed = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code(name)), keyDown: true))
        typed.flags = []
        #expect(NSEvent(cgEvent: replacement)?.keyCode == UInt16(code(name)))
        #expect(NSEvent(cgEvent: replacement)?.characters == NSEvent(cgEvent: typed)?.characters)
    }

    /// A real F-key or arrow press carries fn (and keypad) flags, and system shortcuts match on them: the
    /// input source shortcut on F19 is stored as F19 + fn.
    @Test func rewrittenEventCarriesTheTargetKeysOwnFlags() throws {
        func rewritten(from: String, to: String) throws -> CGEventFlags {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code(from)), keyDown: true))
            let replacement = try #require(ComboRemapper.replacement(for: event, to: .init(keyCode: code(to), modifiers: [])))
            return replacement.flags.intersection([.maskSecondaryFn, .maskNumericPad])
        }
        #expect(try rewritten(from: "spacebar", to: "f19") == .maskSecondaryFn)
        #expect(try rewritten(from: "left_arrow", to: "x") == [])
    }

    /// An event with a text string written into it no longer triggers system shortcuts (input source on F19).
    @Test func replacementHasNoWrittenText() throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code("spacebar")), keyDown: true))
        let replacement = try #require(ComboRemapper.replacement(for: event, to: .init(keyCode: code("f19"), modifiers: [])))
        var length = 0
        var text = [UniChar](repeating: 0, count: 4)
        replacement.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &text)
        #expect(length == 0)
    }

    @Test func replacementIsMarkedAndLeavesTheOriginalAlone() throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code("spacebar")), keyDown: true))
        let replacement = try #require(ComboRemapper.replacement(for: event, to: .init(keyCode: code("f19"), modifiers: [])))
        #expect(replacement.getIntegerValueField(.keyboardEventKeycode) == code("f19"))
        #expect(event.getIntegerValueField(.keyboardEventKeycode) == code("spacebar"))
        #expect(ComboRemapper.isReplacement(replacement))
        #expect(!ComboRemapper.isReplacement(event))
    }

    // MARK: - Module

    private func makeModule(defaults: UserDefaults) -> KeymapModule {
        let context = ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "keymap"),
            log: ModuleLog(category: "test.keymap"),
            popover: PopoverControl()
        )
        return KeymapModule(context: context, makeBackend: { FakeBackend() })
    }

    @Test func combosPersistAndNeedTheEventTapOnlyWhenActive() {
        let defaults = UserDefaults(suiteName: "KeyComboTests.\(UUID().uuidString)")!
        let module = makeModule(defaults: defaults)
        #expect(!module.needsEventTap)
        module.setCombos([ComboRule(from: chord("h", .control), to: chord("h", .control))])
        #expect(!module.needsEventTap)
        let rule = ComboRule(from: chord("h", .control), to: chord("delete_or_backspace"))
        module.setCombos([rule])
        #expect(module.needsEventTap)
        #expect(makeModule(defaults: defaults).combos == [rule])
    }
}

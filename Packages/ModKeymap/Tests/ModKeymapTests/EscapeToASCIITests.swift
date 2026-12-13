import Carbon.HIToolbox
import Foundation
import Testing
import TUCore
@testable import ModKeymap

@MainActor
struct EscapeToASCIITests {
    private func makeModule(defaults: UserDefaults) -> KeymapModule {
        let context = ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "keymap"),
            log: ModuleLog(category: "test.keymap"),
            popover: PopoverControl()
        )
        return KeymapModule(context: context, makeBackend: { FakeBackend() })
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "EscapeToASCIITests.\(UUID().uuidString)")!
    }

    @Test func onlyEscapeReleaseTriggers() {
        #expect(EscapeToASCII.isTrigger(type: .keyUp, keyCode: Int64(kVK_Escape)))
        #expect(!EscapeToASCII.isTrigger(type: .keyDown, keyCode: Int64(kVK_Escape)))
        #expect(!EscapeToASCII.isTrigger(type: .keyUp, keyCode: Int64(kVK_ANSI_A)))
        #expect(!EscapeToASCII.isTrigger(type: .keyUp, keyCode: Int64(kVK_Return)))
    }

    @Test func offByDefaultAndPersists() {
        let defaults = makeDefaults()
        let first = makeModule(defaults: defaults)
        #expect(!first.escapeToASCII)
        first.escapeToASCII = true
        #expect(makeModule(defaults: defaults).escapeToASCII)
        #expect(defaults.bool(forKey: "module.keymap.escapeToASCII"))
    }

    @Test func watchesOnlyWhileStartedAndOn() async throws {
        let module = makeModule(defaults: makeDefaults())
        module.escapeToASCII = true
        #expect(!module.isWatchingEscape)       // not started: no tap

        try await module.start()
        #expect(module.isWatchingEscape)
        module.escapeToASCII = false
        #expect(!module.isWatchingEscape)
        module.escapeToASCII = true
        #expect(module.isWatchingEscape)

        await module.stop()
        #expect(!module.isWatchingEscape)
        module.escapeToASCII = true             // toggling after stop must not start a tap
        #expect(!module.isWatchingEscape)
    }

    @Test func startsWatchingWhenSavedOn() async throws {
        let defaults = makeDefaults()
        makeModule(defaults: defaults).escapeToASCII = true
        let module = makeModule(defaults: defaults)
        try await module.start()
        #expect(module.isWatchingEscape)
        await module.stop()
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

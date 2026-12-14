import Foundation
import Testing
import TUCore
@testable import ModKeymap

/// Sets a mapping on the real Split-keyboard (VID 0x1209, PID 0x1) and checks it through `hidutil`, then that
/// stopping the module gives back exactly what was there before (possibly a mapping of the running app). Changes the keyboard for a moment, so it runs only with KEYMAP_LIVE=1.
/// F24 → F23 is used because nearly no keyboard has those keys.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KEYMAP_LIVE"] == "1"))
struct LiveHIDTests {
    static let matching = #"{"VendorID":0x1209,"ProductID":0x1}"#

    private func hidutilMapping() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--matching", Self.matching, "--get", "UserKeyMapping"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func appliesAndRestoresOnRealKeyboard() async throws {
        let backend = IOKitHIDBackend()
        let device = try #require(
            backend.keyboardServices().map(\.device).first { $0.vendorID == 0x1209 && $0.productID == 0x1 },
            "Split-keyboard (0x1209/0x1) must be connected"
        )
        let suite = "LiveHIDTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "keymap"),
            log: ModuleLog(category: "test.keymap.live"),
            popover: PopoverControl()
        )
        let before = try hidutilMapping()
        let module = KeymapModule(context: context)
        module.setRules([KeyRule(from: KeyCode.named("f24")!, to: KeyCode.named("f23")!)], for: .device(device))
        try await module.start()

        let applied = try hidutilMapping()
        await module.stop()
        let restored = try hidutilMapping()

        #expect(applied.contains("HIDKeyboardModifierMappingSrc = 30064771187"), "\(applied)")
        #expect(applied.contains("HIDKeyboardModifierMappingDst = 30064771186"), "\(applied)")
        #expect(restored == before, "before:\n\(before)\nafter:\n\(restored)")
    }
}

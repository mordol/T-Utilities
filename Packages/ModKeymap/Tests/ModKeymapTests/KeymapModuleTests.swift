import Foundation
import Testing
import TUCore
@testable import ModKeymap

@MainActor
final class FakeBackend: HIDBackend {
    var services: [KeyboardService] = []
    var values: [UInt64: UserKeyMapping] = [:]
    var writes: [UInt64] = []
    var onChange: (@MainActor () -> Void)?
    var isWatching = false

    func keyboardServices() -> [KeyboardService] { services }
    func mapping(of registryID: UInt64) -> UserKeyMapping? { values[registryID] }
    func setMapping(_ mapping: UserKeyMapping, of registryID: UInt64) -> Bool {
        values[registryID] = mapping
        writes.append(registryID)
        return true
    }
    func startWatching(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        isWatching = true
    }
    func stopWatching() {
        onChange = nil
        isWatching = false
    }
}

@MainActor
struct KeymapModuleTests {
    let split = DeviceID(vendorID: 0x1209, productID: 0x1, product: "Split-keyboard")
    let receiver = DeviceID(vendorID: 0x25A7, productID: 0xFA11, product: "2.4G Wireless Receiver")
    let karabiner = DeviceID(vendorID: 0x5AC, productID: 0x24F, product: "Karabiner DriverKit VirtualHIDKeyboard 1.8.0")
    let rightOption = KeyCode.named("right_option")!
    let f19 = KeyCode.named("f19")!

    private func makeModule(
        _ backend: FakeBackend,
        defaults: UserDefaults,
        checkInterval: Duration = KeymapModule.checkInterval
    ) -> KeymapModule {
        let context = ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "keymap"),
            log: ModuleLog(category: "test.keymap"),
            popover: PopoverControl()
        )
        return KeymapModule(context: context, makeBackend: { backend }, checkInterval: checkInterval)
    }

    /// Waits until `condition` holds, up to `timeout`.
    private func eventually(timeout: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "KeymapModuleTests.\(UUID().uuidString)")!
    }

    private var splitMapping: UserKeyMapping {
        [[Keymap.sourceKey: rightOption.value, Keymap.destinationKey: f19.value]]
    }

    @Test func appliesDeviceKeymapOnlyToThatDevicesServices() async throws {
        let backend = FakeBackend()
        backend.services = [
            KeyboardService(registryID: 1, device: split),
            KeyboardService(registryID: 2, device: split),
            KeyboardService(registryID: 3, device: receiver),
        ]
        let module = makeModule(backend, defaults: makeDefaults())
        try await module.start()
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))

        #expect(backend.values[1] == splitMapping)
        #expect(backend.values[2] == splitMapping)
        #expect(backend.values[3] == nil)
        #expect(!backend.writes.contains(3))
        await module.stop()
    }

    @Test func stopRestoresOnlyTouchedServices() async throws {
        let backend = FakeBackend()
        let userMapping: UserKeyMapping = [[Keymap.sourceKey: 0x7_0000_0039, Keymap.destinationKey: 0x7_0000_0029]]
        backend.services = [
            KeyboardService(registryID: 1, device: split),
            KeyboardService(registryID: 2, device: split),
            KeyboardService(registryID: 3, device: receiver),
        ]
        backend.values = [2: userMapping, 3: userMapping]
        let defaults = makeDefaults()
        let module = makeModule(backend, defaults: defaults)
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        try await module.start()
        #expect(backend.values[1] == splitMapping)

        await module.stop()
        #expect(backend.values[1] == [])          // was never set
        #expect(backend.values[2] == userMapping) // previous value is back
        #expect(backend.values[3] == userMapping)
        #expect(!backend.writes.contains(3))
        #expect(!backend.isWatching)
    }

    @Test func mappingLeftByACrashIsNotRestored() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 1, device: split)]
        backend.values = [1: splitMapping]  // set by a run that never reached stop()
        let module = makeModule(backend, defaults: makeDefaults())
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        try await module.start()
        await module.stop()
        #expect(backend.values[1] == [])
    }

    @Test func clearingRulesRestoresTheService() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 1, device: split)]
        let module = makeModule(backend, defaults: makeDefaults())
        try await module.start()
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        #expect(backend.values[1] == splitMapping)
        module.setRules([], for: .device(split))
        #expect(backend.values[1] == [])
        await module.stop()
    }

    @Test func keyboardConnectedAfterStartGetsItsKeymap() async throws {
        let backend = FakeBackend()
        let module = makeModule(backend, defaults: makeDefaults())
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        try await module.start()
        #expect(backend.values.isEmpty)

        backend.services = [KeyboardService(registryID: 7, device: split)]
        backend.onChange?()
        #expect(backend.values[7] == splitMapping)
        #expect(module.devices == [split])
        await module.stop()
        #expect(backend.values[7] == [])
    }

    @Test func doesNotTouchKarabinerVirtualKeyboard() async throws {
        let backend = FakeBackend()
        backend.services = [
            KeyboardService(registryID: 1, device: split),
            KeyboardService(registryID: 9, device: karabiner),
        ]
        let module = makeModule(backend, defaults: makeDefaults())
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()
        #expect(backend.values[1] == splitMapping)
        #expect(!backend.writes.contains(9))
        #expect(module.karabinerActive)
        #expect(module.devices == [split])
        await module.stop()
    }

    @Test func keymapPersistsAcrossInstances() async throws {
        let defaults = makeDefaults()
        let first = makeModule(FakeBackend(), defaults: defaults)
        first.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        first.setRules([KeyRule(from: KeyCode.named("caps_lock")!, to: KeyCode.named("escape")!)], for: .allDevices)

        let second = makeModule(FakeBackend(), defaults: defaults)
        #expect(second.keymap == first.keymap)
        #expect(second.keymap.rules(for: .device(split)) == [KeyRule(from: rightOption, to: f19)])
        #expect(defaults.data(forKey: "module.keymap.keymap") != nil)
    }

    @Test func stopWithoutStartIsSafe() async {
        let backend = FakeBackend()
        let module = makeModule(backend, defaults: makeDefaults())
        await module.stop()
        #expect(backend.writes.isEmpty)
    }

    @Test func savedDisconnectedDeviceStaysListed() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 3, device: receiver)]
        let module = makeModule(backend, defaults: makeDefaults())
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .device(split))
        try await module.start()
        #expect(module.targets == [.allDevices, .device(receiver), .device(split)])
        #expect(!module.isConnected(split))
        await module.stop()
    }

    // MARK: - Periodic check

    @Test func periodicCheckAppliesKeymapToKeyboardMissedByRetries() async throws {
        let backend = FakeBackend()
        let module = makeModule(backend, defaults: makeDefaults(), checkInterval: .milliseconds(20))
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()

        // The keyboard's service shows up with no connect notification left to report it.
        backend.services = [KeyboardService(registryID: 7, device: split)]
        #expect(await eventually { backend.values[7] == splitMapping })
        #expect(module.devices == [split])
        await module.stop()
    }

    @Test func periodicCheckRestoresMappingClearedOutsideTheModule() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 1, device: split)]
        let module = makeModule(backend, defaults: makeDefaults(), checkInterval: .milliseconds(20))
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()
        #expect(backend.values[1] == splitMapping)

        backend.values[1] = nil
        #expect(await eventually { backend.values[1] == splitMapping })
        await module.stop()
    }

    @Test func periodicCheckDoesNotRewriteUnchangedMapping() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 1, device: split)]
        let module = makeModule(backend, defaults: makeDefaults(), checkInterval: .milliseconds(20))
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()
        let writes = backend.writes.count

        try await Task.sleep(for: .milliseconds(200))
        #expect(backend.writes.count == writes)
        await module.stop()
    }

    @Test func periodicCheckStopsWithModule() async throws {
        let backend = FakeBackend()
        let module = makeModule(backend, defaults: makeDefaults(), checkInterval: .milliseconds(20))
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()
        await module.stop()
        let writes = backend.writes.count

        backend.services = [KeyboardService(registryID: 8, device: split)]
        try await Task.sleep(for: .milliseconds(200))
        #expect(backend.writes.count == writes)
        #expect(backend.values[8] == nil)
    }

    @Test func reconnectRewritesMappingThatReadsBackAsSet() async throws {
        let backend = FakeBackend()
        backend.services = [KeyboardService(registryID: 1, device: split)]
        let module = makeModule(backend, defaults: makeDefaults())
        module.setRules([KeyRule(from: rightOption, to: f19)], for: .allDevices)
        try await module.start()
        let writes = backend.writes.count

        // Right after a reconnect a mapping can read back as set without taking effect.
        backend.onChange?()
        #expect(backend.writes.count == writes + 1)
        #expect(backend.values[1] == splitMapping)
        await module.stop()
    }
}

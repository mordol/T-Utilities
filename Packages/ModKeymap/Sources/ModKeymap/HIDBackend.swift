import Foundation
import IOKit
import IOKit.hid

/// One HID event service of a keyboard. A keyboard usually has several (keyboard, pointer, consumer keys);
/// a mapping is set on every service of the device, as `hidutil property --matching` does.
struct KeyboardService: Hashable, Sendable {
    let registryID: UInt64
    let device: DeviceID
}

typealias UserKeyMapping = [[String: UInt64]]

/// The system side of the module, faked in tests.
@MainActor
protocol HIDBackend: AnyObject {
    /// Services of devices that have at least one keyboard service.
    func keyboardServices() -> [KeyboardService]
    /// `nil` when the property was never set.
    func mapping(of registryID: UInt64) -> UserKeyMapping?
    @discardableResult func setMapping(_ mapping: UserKeyMapping, of registryID: UInt64) -> Bool
    /// Starts reporting connects and disconnects through `onChange`.
    func startWatching(onChange: @escaping @MainActor () -> Void)
    /// Stops reporting. Safe to call more than once or without `startWatching`.
    func stopWatching()
}

/// `UserKeyMapping` through the HID event system (what `hidutil` uses). Needs no permission.
@MainActor
final class IOKitHIDBackend: HIDBackend {
    private static let mappingKey = "UserKeyMapping" as CFString

    /// Replaced on every `keyboardServices()`: a long-lived client stops seeing services connected later
    /// (a Bluetooth keyboard switched back from another device); a fresh one, like `hidutil`'s, sees them.
    private var client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var onChange: (@MainActor () -> Void)?

    func keyboardServices() -> [KeyboardService] {
        client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let services = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        var all: [(service: KeyboardService, isKeyboard: Bool)] = []
        for service in services {
            guard let registryID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value else { continue }
            let device = DeviceID(
                vendorID: Self.int(service, kIOHIDVendorIDKey),
                productID: Self.int(service, kIOHIDProductIDKey),
                product: IOHIDServiceClientCopyProperty(service, kIOHIDProductKey as CFString) as? String ?? "Keyboard"
            )
            let isKeyboard = IOHIDServiceClientConformsTo(
                service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)
            ) != 0
            all.append((KeyboardService(registryID: registryID, device: device), isKeyboard))
        }
        let keyboards = Set(all.filter(\.isKeyboard).map(\.service.device))
        return all.map(\.service).filter { keyboards.contains($0.device) }
    }

    func mapping(of registryID: UInt64) -> UserKeyMapping? {
        guard let service = service(registryID),
              let value = IOHIDServiceClientCopyProperty(service, Self.mappingKey) as? [[String: Any]] else { return nil }
        return value.map { entry in entry.compactMapValues { ($0 as? NSNumber)?.uint64Value } }
    }

    func setMapping(_ mapping: UserKeyMapping, of registryID: UInt64) -> Bool {
        guard let service = service(registryID) else { return false }
        return IOHIDServiceClientSetProperty(service, Self.mappingKey, mapping as CFArray)
    }

    func startWatching(onChange: @escaping @MainActor () -> Void) {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        self.onChange = onChange
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
            guard let refcon else { return }
            MainActor.assumeIsolated {
                Unmanaged<IOKitHIDBackend>.fromOpaque(refcon).takeUnretainedValue().onChange?()
            }
        }
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port, notification, IOServiceMatching("IOHIDEventService"), callback, refcon, &iterator
            )
            guard result == KERN_SUCCESS else { continue }
            // Arms the notification; existing services are already handled by the caller.
            while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
            iterators.append(iterator)
        }
    }

    func stopWatching() {
        onChange = nil
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let port {
            IONotificationPortDestroy(port)
            self.port = nil
        }
    }

    private func service(_ registryID: UInt64) -> IOHIDServiceClient? {
        let services = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        return services.first { (IOHIDServiceClientGetRegistryID($0) as? NSNumber)?.uint64Value == registryID }
    }

    private static func int(_ service: IOHIDServiceClient, _ key: String) -> Int {
        (IOHIDServiceClientCopyProperty(service, key as CFString) as? NSNumber)?.intValue ?? 0
    }
}

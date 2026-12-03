import CoreAudio
import Foundation

enum AudioDirection: String, CaseIterable, Sendable {
    case output
    case input

    var title: String {
        switch self {
        case .output: "출력"
        case .input: "입력"
        }
    }
}

struct AudioDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    /// Stable across reconnects and reboots; what priorities are stored by.
    let uid: String
    let name: String
    let hasInput: Bool
    let hasOutput: Bool

    func supports(_ direction: AudioDirection) -> Bool {
        direction == .input ? hasInput : hasOutput
    }
}

/// Thin CoreAudio wrapper. Needs no permission: only device lists and the default devices are read or set.
enum CoreAudioSystem {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultSelector(_ direction: AudioDirection) -> AudioObjectPropertySelector {
        direction == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }

    /// Visible devices with at least one input or output stream.
    static func devices() -> [AudioDevice] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty, !isHidden(id) else { return nil }
            let hasInput = hasStreams(id, scope: kAudioObjectPropertyScopeInput)
            let hasOutput = hasStreams(id, scope: kAudioObjectPropertyScopeOutput)
            guard hasInput || hasOutput else { return nil }
            return AudioDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid, hasInput: hasInput, hasOutput: hasOutput)
        }
    }

    static func defaultDevice(_ direction: AudioDirection) -> AudioDeviceID? {
        var address = address(defaultSelector(direction))
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    @discardableResult
    static func setDefaultDevice(_ id: AudioDeviceID, for direction: AudioDirection) -> Bool {
        var address = address(defaultSelector(direction))
        var id = id
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func isHidden(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyIsHidden)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func hasStreams(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}

/// System-object property listeners, delivered on the main queue. Removed in `stop()`.
@MainActor
final class AudioListeners {
    private var registered: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    func add(_ selector: AudioObjectPropertySelector, _ handler: @escaping @MainActor () -> Void) {
        var address = CoreAudioSystem.address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        if AudioObjectAddPropertyListenerBlock(CoreAudioSystem.system, &address, .main, block) == noErr {
            registered.append((address, block))
        }
    }

    func removeAll() {
        for (address, block) in registered {
            var address = address
            AudioObjectRemovePropertyListenerBlock(CoreAudioSystem.system, &address, .main, block)
        }
        registered = []
    }
}

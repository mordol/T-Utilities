import AppKit
import CoreAudio
import SwiftUI
import TUCore
import TUUI

// Idea reference: SoundPin (MIT, © realruian) — https://github.com/realruian/SoundPin

/// Pins the default input/output device to a priority list, so a Bluetooth headset connecting does not take over
/// the microphone (which also drops its audio to call quality). Event driven (CoreAudio notifications), no polling.
///
/// Only switches that follow a device connecting or disconnecting are reverted. A change at any other time is
/// taken as the user's choice (Control Center, Sound settings) and moves that device to the top of the list.
@MainActor
@Observable
public final class AudioModule: TUModule {
    public static let descriptor = ModuleDescriptor(
        id: "audio",
        displayName: "Audio",
        symbol: "speaker.wave.2",
        hasPopoverSection: true,
        enabledByDefault: false,
        isBeta: true
    )

    /// After a device appears or disappears, default changes during this long are macOS' automatic switch.
    static let settleWindow: TimeInterval = 5
    /// Bluetooth devices settle in steps; check the pin again a little later.
    static let recheckDelays: [Duration] = [.seconds(1), .seconds(3)]

    @ObservationIgnored private let settings: ModuleSettings
    @ObservationIgnored private var listeners: AudioListeners?
    @ObservationIgnored private var rechecks: Task<Void, Never>?
    @ObservationIgnored private var settlesUntil: Date?
    private(set) var devices: [AudioDevice] = []
    private(set) var current: [AudioDirection: String] = [:]
    private(set) var priorities: [AudioDirection: [String]]
    /// Names of devices seen before, for listing them while disconnected.
    private(set) var knownNames: [String: String]

    var pinsInput: Bool {
        didSet {
            settings.set(pinsInput, for: "pinsInput")
            enforce(.input)
        }
    }
    var pinsOutput: Bool {
        didSet {
            settings.set(pinsOutput, for: "pinsOutput")
            enforce(.output)
        }
    }
    var isExpanded: Bool {
        didSet { settings.set(isExpanded, for: "expanded") }
    }

    public init(context: ModuleContext) {
        settings = context.settings
        pinsInput = context.settings.value("pinsInput", default: true)
        pinsOutput = context.settings.value("pinsOutput", default: false)
        isExpanded = context.settings.value("expanded", default: false)
        knownNames = context.settings.value("deviceNames", default: [String: String]())
        priorities = [
            .input: context.settings.value("inputPriority", default: [String]()),
            .output: context.settings.value("outputPriority", default: [String]()),
        ]
    }

    public func start() async throws {
        let listeners = AudioListeners()
        listeners.add(kAudioHardwarePropertyDevices) { [weak self] in self?.devicesChanged() }
        listeners.add(kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.defaultChanged(.input) }
        listeners.add(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.defaultChanged(.output) }
        self.listeners = listeners
        refresh()
        AudioDirection.allCases.forEach(enforce)
    }

    public func stop() async {
        listeners?.removeAll()
        listeners = nil
        rechecks?.cancel()
        rechecks = nil
        settlesUntil = nil
        devices = []
        current = [:]
    }

    func pins(_ direction: AudioDirection) -> Bool {
        direction == .input ? pinsInput : pinsOutput
    }

    func devices(for direction: AudioDirection) -> [AudioDevice] {
        devices.filter { $0.supports(direction) }
    }

    func name(of uid: String) -> String {
        devices.first { $0.uid == uid }?.name ?? knownNames[uid] ?? uid
    }

    func isConnected(_ uid: String, _ direction: AudioDirection) -> Bool {
        devices(for: direction).contains { $0.uid == uid }
    }

    // MARK: - Events

    private func devicesChanged() {
        refresh()
        settlesUntil = Date().addingTimeInterval(Self.settleWindow)
        AudioDirection.allCases.forEach(enforce)
        rechecks?.cancel()
        rechecks = Task { [weak self] in
            var elapsed: Duration = .zero
            for delay in Self.recheckDelays {
                try? await Task.sleep(for: delay - elapsed)
                elapsed = delay
                guard !Task.isCancelled, let self, self.listeners != nil else { return }
                self.refresh()
                AudioDirection.allCases.forEach(self.enforce)
            }
        }
    }

    private func defaultChanged(_ direction: AudioDirection) {
        refresh()
        guard pins(direction), let uid = current[direction] else { return }
        if let settlesUntil, Date() < settlesUntil {
            enforce(direction)
        } else if uid != target(direction) {
            setPriority(PinPolicy.promoted(uid, in: priorities[direction] ?? []), for: direction)
        }
    }

    // MARK: - Actions

    /// Popover pick: use it now and rank it first.
    func select(_ device: AudioDevice, for direction: AudioDirection) {
        setPriority(PinPolicy.promoted(device.uid, in: priorities[direction] ?? []), for: direction)
        CoreAudioSystem.setDefaultDevice(device.id, for: direction)
        refresh()
    }

    func move(_ uid: String, by offset: Int, in direction: AudioDirection) {
        var list = priorities[direction] ?? []
        guard let index = list.firstIndex(of: uid), list.indices.contains(index + offset) else { return }
        list.swapAt(index, index + offset)
        setPriority(list, for: direction)
        enforce(direction)
    }

    func forget(_ uid: String, in direction: AudioDirection) {
        setPriority((priorities[direction] ?? []).filter { $0 != uid }, for: direction)
    }

    // MARK: - State

    private func refresh() {
        devices = CoreAudioSystem.devices()
        var names = knownNames
        for device in devices { names[device.uid] = device.name }
        if names != knownNames {
            knownNames = names
            settings.set(names, for: "deviceNames")
        }
        for direction in AudioDirection.allCases {
            let id = CoreAudioSystem.defaultDevice(direction)
            current[direction] = devices.first { $0.id == id }?.uid
            let merged = PinPolicy.merged(
                priority: priorities[direction] ?? [],
                connected: devices(for: direction).map(\.uid),
                current: current[direction]
            )
            if merged != priorities[direction] { setPriority(merged, for: direction) }
        }
    }

    private func target(_ direction: AudioDirection) -> String? {
        PinPolicy.target(priority: priorities[direction] ?? [], connected: Set(devices(for: direction).map(\.uid)))
    }

    private func enforce(_ direction: AudioDirection) {
        guard listeners != nil, pins(direction), let target = target(direction), target != current[direction],
              let device = devices.first(where: { $0.uid == target }) else { return }
        if CoreAudioSystem.setDefaultDevice(device.id, for: direction) {
            current[direction] = target
        }
    }

    private func setPriority(_ list: [String], for direction: AudioDirection) {
        priorities[direction] = list
        settings.set(list, for: direction == .input ? "inputPriority" : "outputPriority")
    }

    // MARK: - TUModule

    public func makePopoverSection() -> AnyView? {
        AnyView(AudioSectionView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AudioSettingsView(module: self))
    }
}

// MARK: - Popover

private struct AudioSectionView: View {
    let module: AudioModule

    var body: some View {
        VStack(spacing: 0) {
            Button { module.isExpanded.toggle() } label: {
                SectionRow(symbol: AudioModule.descriptor.symbol, title: "Audio") {
                    HStack(spacing: 8) {
                        if let input = module.current[.input] {
                            Label(module.name(of: input), systemImage: module.pinsInput ? "mic.fill" : "mic")
                                .lineLimit(1)
                                .frame(maxWidth: 150, alignment: .trailing)
                        }
                        Image(systemName: module.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("입력·출력 장치")

            if module.isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AudioDirection.allCases, id: \.self) { direction in
                        Text(direction.title + (module.pins(direction) ? " · 고정" : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 38)
                            .padding(.top, 4)
                        ForEach(module.devices(for: direction)) { device in
                            Button { module.select(device, for: direction) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark")
                                        .font(.caption)
                                        .opacity(module.current[direction] == device.uid ? 1 : 0)
                                        .frame(width: 14)
                                    Text(device.name).lineLimit(1)
                                    Spacer()
                                }
                                .padding(.leading, 24)
                                .padding(.trailing, 12)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }
}

// MARK: - Settings

private struct AudioSettingsView: View {
    @Bindable var module: AudioModule

    var body: some View {
        Form {
            Section {
                Toggle("입력 장치 고정", isOn: $module.pinsInput)
                Toggle("출력 장치 고정", isOn: $module.pinsOutput)
            } footer: {
                Text("고정하면 블루투스 기기 연결처럼 macOS가 장치를 자동으로 바꿀 때 아래 순서에서 연결된 가장 위 장치로 되돌립니다. 제어 센터 등에서 직접 바꾸면 그 장치가 1순위가 됩니다. 마이크를 내장 마이크로 고정하면 AirPods 같은 블루투스 헤드셋이 통화 음질로 떨어지지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(AudioDirection.allCases, id: \.self) { direction in
                Section("\(direction.title) 우선순위") {
                    let list = module.priorities[direction] ?? []
                    ForEach(Array(list.enumerated()), id: \.element) { index, uid in
                        PriorityRow(module: module, direction: direction, uid: uid, index: index, count: list.count)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PriorityRow: View {
    let module: AudioModule
    let direction: AudioDirection
    let uid: String
    let index: Int
    let count: Int

    var body: some View {
        let connected = module.isConnected(uid, direction)
        HStack {
            Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
            Text(module.name(of: uid)).foregroundStyle(connected ? .primary : .secondary)
            if module.current[direction] == uid {
                Text("사용 중").font(.caption).foregroundStyle(.green)
            } else if !connected {
                Text("연결 안 됨").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button { module.move(uid, by: -1, in: direction) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
            Button { module.move(uid, by: 1, in: direction) } label: { Image(systemName: "chevron.down") }
                .disabled(index == count - 1)
            Button { module.forget(uid, in: direction) } label: { Image(systemName: "minus.circle") }
                .disabled(connected)
                .help("목록에서 지우기 (연결 안 된 장치만)")
        }
        .buttonStyle(.borderless)
    }
}

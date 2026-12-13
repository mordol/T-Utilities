import AppKit
import SwiftUI
import TUCore
import TUUI

// Idea reference: Karabiner-Elements simple modifications (Unlicense) — https://github.com/pqrs-org/Karabiner-Elements

/// Per-keyboard one-to-one key remapping through the HID event system's `UserKeyMapping` (what `hidutil` sets).
/// No event tap and no permission: macOS remaps the keys itself, per device service.
///
/// Only services this module set are touched, and `stop()` gives them back their previous value. A reconnected
/// keyboard is a new service without the mapping, so connects are watched and the keymap is applied again.
@MainActor
@Observable
public final class KeymapModule: TUModule {
    public static let descriptor = ModuleDescriptor(
        id: "keymap",
        displayName: "Keymap",
        symbol: "keyboard",
        enabledByDefault: false,
        isBeta: true
    )

    /// A connected keyboard's services show up in the HID event system a little after IOKit reports them.
    static let reapplyDelays: [Duration] = [.milliseconds(300), .seconds(2)]

    @ObservationIgnored private let settings: ModuleSettings
    @ObservationIgnored private let makeBackend: @MainActor () -> any HIDBackend
    @ObservationIgnored private var backend: (any HIDBackend)?
    /// Services this module set, with the value they had before (`nil` = never set).
    @ObservationIgnored private var originals: [UInt64: UserKeyMapping?] = [:]
    @ObservationIgnored private var reapply: Task<Void, Never>?
    @ObservationIgnored private var escapeWatcher: EscapeToASCII?
    private(set) var keymap: Keymap
    /// Connected keyboards.
    private(set) var devices: [DeviceID] = []
    /// Karabiner-Elements' virtual keyboard is present: keyboards it grabs never reach these mappings.
    private(set) var karabinerActive = false

    /// Escape switches to the ASCII-capable layout (for Vim with a Korean input source). Needs Accessibility.
    var escapeToASCII: Bool {
        didSet {
            settings.set(escapeToASCII, for: "escapeToASCII")
            updateEscapeWatcher()
        }
    }

    var isWatchingEscape: Bool { escapeWatcher?.isWatching == true }

    public var status: ModuleStatus {
        escapeToASCII && !Permission.accessibility.isGranted ? .needsPermission(.accessibility) : .running
    }

    public convenience init(context: ModuleContext) {
        self.init(context: context, makeBackend: { IOKitHIDBackend() })
    }

    init(context: ModuleContext, makeBackend: @escaping @MainActor () -> any HIDBackend) {
        settings = context.settings
        self.makeBackend = makeBackend
        keymap = Keymap.decoded(context.settings.value("keymap", default: Data?.none))
        escapeToASCII = context.settings.value("escapeToASCII", default: false)
    }

    public func start() async throws {
        let backend = makeBackend()
        self.backend = backend
        backend.startWatching { [weak self] in self?.keyboardsChanged() }
        apply()
        updateEscapeWatcher()
    }

    public func stop() async {
        reapply?.cancel()
        reapply = nil
        escapeWatcher?.stop()
        escapeWatcher = nil
        guard let backend else { return }
        backend.stopWatching()
        for (registryID, original) in originals {
            backend.setMapping(original ?? [], of: registryID)
        }
        originals = [:]
        self.backend = nil
        devices = []
    }

    // MARK: - Actions

    var targets: [KeymapTarget] {
        let saved = keymap.devices.keys.filter { !devices.contains($0) }.sorted { $0.title < $1.title }
        return [.allDevices] + (devices + saved).map(KeymapTarget.device)
    }

    func isConnected(_ device: DeviceID) -> Bool {
        devices.contains(device)
    }

    func setRules(_ rules: [KeyRule], for target: KeymapTarget) {
        keymap.setRules(rules, for: target)
        settings.set(keymap.encoded(), for: "keymap")
        apply()
    }

    // MARK: - Applying

    /// Runs the Escape watcher only while the module is started and the option is on.
    private func updateEscapeWatcher() {
        if escapeToASCII && backend != nil {
            if escapeWatcher == nil {
                let watcher = EscapeToASCII()
                watcher.start()
                escapeWatcher = watcher
            }
        } else {
            escapeWatcher?.stop()
            escapeWatcher = nil
        }
    }

    private func keyboardsChanged() {
        apply()
        reapply?.cancel()
        reapply = Task { [weak self] in
            var elapsed: Duration = .zero
            for delay in Self.reapplyDelays {
                try? await Task.sleep(for: delay - elapsed)
                elapsed = delay
                guard !Task.isCancelled, let self else { return }
                self.apply()
            }
        }
    }

    /// Sets each keyboard service to its keymap, and restores services whose keymap became empty.
    private func apply() {
        guard let backend else { return }
        let services = backend.keyboardServices()
        karabinerActive = services.contains { $0.device.isIgnored }
        var seen: [DeviceID] = []
        for service in services where !service.device.isIgnored {
            if !seen.contains(service.device) { seen.append(service.device) }
            let mapping = keymap.userKeyMapping(for: service.device)
            if mapping.isEmpty {
                guard let original = originals.removeValue(forKey: service.registryID) else { continue }
                backend.setMapping(original ?? [], of: service.registryID)
            } else {
                if !originals.keys.contains(service.registryID) {
                    let current = backend.mapping(of: service.registryID)
                    // Already ours: left over from a run that ended without stop() (a crash). Restoring it
                    // would keep the mapping after the module is turned off.
                    originals[service.registryID] = current == mapping ? nil : current
                }
                backend.setMapping(mapping, of: service.registryID)
            }
        }
        let present = Set(services.map(\.registryID))
        originals = originals.filter { present.contains($0.key) }
        devices = seen
    }

    // MARK: - TUModule

    public func makeSettingsView() -> AnyView {
        AnyView(KeymapSettingsView(module: self))
    }
}

// MARK: - Settings

private struct KeymapSettingsView: View {
    let module: KeymapModule
    @State private var target: KeymapTarget = .allDevices
    @State private var accessibilityGranted = Permission.accessibility.isGranted

    var body: some View {
        let rules = module.keymap.rules(for: target)
        Form {
            Section {
                Toggle("ESC를 누르면 영문 입력으로 전환", isOn: Binding(
                    get: { module.escapeToASCII },
                    set: { enabled in
                        module.escapeToASCII = enabled
                        if enabled && !accessibilityGranted { Permission.accessibility.request() }
                    }
                ))
                if module.escapeToASCII && !accessibilityGranted {
                    LabeledContent {
                        Button("허용하기…") { Permission.accessibility.request() }
                    } label: {
                        Label("ESC 감지에는 손쉬운 사용 권한이 필요합니다", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("입력 소스")
            } footer: {
                Text("한글 입력 중 Vim 등에서 ESC를 누르면 마지막으로 쓴 영문 자판(ABC 등)으로 바꿉니다. ESC는 그대로 앱에 전달됩니다. 아래에서 다른 키를 escape로 매핑해도 같이 동작합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("키보드", selection: $target) {
                    ForEach(module.targets, id: \.self) { target in
                        Text(title(of: target)).tag(target)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("키 하나를 다른 키 하나로 바꿉니다. 같은 키에 키보드별 규칙과 \"모든 키보드\" 규칙이 함께 있으면 키보드별 규칙이 우선합니다. 모듈을 끄면 원래대로 돌아갑니다.")
                    if module.karabinerActive {
                        Text("Karabiner-Elements가 실행 중입니다. Karabiner가 잡고 있는 키보드에는 여기 매핑이 적용되지 않습니다(Karabiner 설정 → Devices에서 해제).")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section("매핑") {
                ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                    RuleRow(rule: rule) { updated in
                        var list = rules
                        if let updated { list[index] = updated } else { list.remove(at: index) }
                        module.setRules(list, for: target)
                    }
                }
                Button {
                    module.setRules(rules + [KeyRule(from: KeyCode.all[0], to: KeyCode.all[0])], for: target)
                } label: {
                    Label("항목 추가", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
            }
        }
        .formStyle(.grouped)
        // TCC has no change notification; poll only while this view is visible.
        .task {
            while !Task.isCancelled {
                accessibilityGranted = Permission.accessibility.isGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: module.targets) {
            if !module.targets.contains(target) { target = .allDevices }
        }
    }

    private func title(of target: KeymapTarget) -> String {
        switch target {
        case .allDevices: "모든 키보드"
        case .device(let id): module.isConnected(id) ? id.title : "\(id.title) — 연결 안 됨"
        }
    }
}

private struct RuleRow: View {
    let rule: KeyRule
    /// `nil` deletes the rule.
    let onChange: @MainActor (KeyRule?) -> Void

    var body: some View {
        HStack {
            keyPicker(rule.from) { onChange(KeyRule(from: $0, to: rule.to)) }
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            keyPicker(rule.to) { onChange(KeyRule(from: rule.from, to: $0)) }
            Button(role: .destructive) { onChange(nil) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("삭제")
        }
    }

    private func keyPicker(_ key: KeyCode, set: @escaping @MainActor (KeyCode) -> Void) -> some View {
        Picker("", selection: Binding(get: { key }, set: set)) {
            ForEach(KeyCode.all, id: \.self) { Text($0.name).tag($0) }
        }
        .labelsHidden()
    }
}

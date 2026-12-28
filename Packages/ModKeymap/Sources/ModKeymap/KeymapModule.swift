import AppKit
import SwiftUI
import TUCore
import TUUI

// Idea reference: Karabiner-Elements simple modifications (Unlicense) — https://github.com/pqrs-org/Karabiner-Elements

/// Per-keyboard one-to-one key remapping through the HID event system's `UserKeyMapping` (what `hidutil` sets).
/// No event tap and no permission: macOS remaps the keys itself, per device service.
///
/// Only services this module set are touched, and `stop()` gives them back their previous value. A reconnected
/// keyboard is a new service without the mapping, so connects are watched and the keymap is applied again, and
/// a periodic check catches a service that showed up after those retries.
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

    /// A connected keyboard's services show up in the HID event system a little after IOKit reports them, and a
    /// mapping set right after a reconnect can read back as set yet not take effect, so these always rewrite it.
    static let reapplyDelays: [Duration] = [.milliseconds(300), .seconds(2), .seconds(5)]
    /// How often keyboards are re-checked while running: catches a keyboard whose service appeared after the
    /// reapply delays (a channel switch during a busy moment, wake from sleep) and a mapping cleared by someone else.
    static let checkInterval: Duration = .seconds(3)

    @ObservationIgnored private let settings: ModuleSettings
    @ObservationIgnored private let makeBackend: @MainActor () -> any HIDBackend
    @ObservationIgnored private var backend: (any HIDBackend)?
    /// Services this module set, with the value they had before (`nil` = never set).
    @ObservationIgnored private var originals: [UInt64: UserKeyMapping?] = [:]
    @ObservationIgnored private var reapply: Task<Void, Never>?
    @ObservationIgnored private let checkInterval: Duration
    @ObservationIgnored private var periodicCheck: Task<Void, Never>?
    @ObservationIgnored private let actions: KeyReleaseActions
    @ObservationIgnored private var keyWatcher: KeyReleaseWatcher?
    private(set) var keymap: Keymap
    /// Connected keyboards.
    private(set) var devices: [DeviceID] = []
    /// Karabiner-Elements' virtual keyboard is present: keyboards it grabs never reach these mappings.
    private(set) var karabinerActive = false

    /// Releasing Escape switches to the ASCII-capable layout (for Vim with a Korean input source).
    var escapeToASCII: Bool {
        didSet {
            settings.set(escapeToASCII, for: "escapeToASCII")
            updateKeyWatcher()
        }
    }

    /// Releasing this key puts the displays to sleep.
    var displaySleepKey: KeyCode? {
        didSet {
            settings.set(displaySleepKey?.name, for: "displaySleepKey")
            updateKeyWatcher()
        }
    }

    /// Key-with-modifier remaps (⌃H → Backspace, ⌥J → ⌘←). They need an event tap, so they apply to every keyboard.
    private(set) var combos: [ComboRule]

    /// Key-release actions need an event tap, and so Accessibility.
    var usesKeyRelease: Bool { escapeToASCII || displaySleepKey != nil }

    var usesCombos: Bool { combos.contains(where: \.isActive) }

    var needsEventTap: Bool { usesKeyRelease || usesCombos }

    var isWatchingKeys: Bool { keyWatcher?.isWatching == true }

    public var status: ModuleStatus {
        needsEventTap && !Permission.accessibility.isGranted ? .needsPermission(.accessibility) : .running
    }

    public convenience init(context: ModuleContext) {
        self.init(context: context, makeBackend: { IOKitHIDBackend() })
    }

    init(
        context: ModuleContext,
        makeBackend: @escaping @MainActor () -> any HIDBackend,
        actions: KeyReleaseActions = .system,
        checkInterval: Duration = KeymapModule.checkInterval
    ) {
        settings = context.settings
        self.checkInterval = checkInterval
        self.makeBackend = makeBackend
        self.actions = actions
        keymap = Keymap.decoded(context.settings.value("keymap", default: Data?.none))
        combos = context.settings.value("combos", default: Data?.none)
            .flatMap { try? JSONDecoder().decode([ComboRule].self, from: $0) } ?? []
        escapeToASCII = context.settings.value("escapeToASCII", default: false)
        displaySleepKey = context.settings.value("displaySleepKey", default: String?.none)
            .flatMap(KeyCode.named)
            .flatMap { $0.virtualKeyCode == nil ? nil : $0 }
    }

    public func start() async throws {
        let backend = makeBackend()
        self.backend = backend
        backend.startWatching { [weak self] in self?.keyboardsChanged() }
        apply()
        updateKeyWatcher()
        let interval = checkInterval
        periodicCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.apply()
            }
        }
    }

    public func stop() async {
        reapply?.cancel()
        reapply = nil
        periodicCheck?.cancel()
        periodicCheck = nil
        keyWatcher?.stop()
        keyWatcher = nil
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

    func setCombos(_ rules: [ComboRule]) {
        combos = rules
        settings.set(try? JSONEncoder().encode(rules), for: "combos")
        updateKeyWatcher()
    }

    // MARK: - Applying

    /// Runs the event tap only while the module is started and a key-release action or combo rule is on.
    private func updateKeyWatcher() {
        guard needsEventTap, backend != nil else {
            keyWatcher?.stop()
            keyWatcher = nil
            return
        }
        if keyWatcher == nil {
            let watcher = KeyReleaseWatcher { [weak self] keyCode in self?.keyReleased(keyCode) }
            watcher.start()
            keyWatcher = watcher
        }
        var keyCodes: Set<Int64> = []
        if escapeToASCII { keyCodes.insert(ReleaseKey.escapeKeyCode) }
        if let code = displaySleepKey?.virtualKeyCode { keyCodes.insert(code) }
        keyWatcher?.keyCodes = keyCodes
        keyWatcher?.remapper = ComboRemapper(rules: combos)
    }

    func keyReleased(_ keyCode: Int64) {
        if escapeToASCII && keyCode == ReleaseKey.escapeKeyCode { actions.selectASCIICapable() }
        if let code = displaySleepKey?.virtualKeyCode, keyCode == code { actions.sleepDisplays() }
    }

    private func keyboardsChanged() {
        apply(rewrite: true)
        reapply?.cancel()
        reapply = Task { [weak self] in
            var elapsed: Duration = .zero
            for delay in Self.reapplyDelays {
                try? await Task.sleep(for: delay - elapsed)
                elapsed = delay
                guard !Task.isCancelled, let self else { return }
                self.apply(rewrite: true)
            }
        }
    }

    /// Sets each keyboard service to its keymap, and restores services whose keymap became empty.
    /// `rewrite` sets mappings that already read back as set (after a reconnect); otherwise only differing ones.
    private func apply(rewrite: Bool = false) {
        guard let backend else { return }
        let services = backend.keyboardServices()
        let karabiner = services.contains { $0.device.isIgnored }
        if karabinerActive != karabiner { karabinerActive = karabiner }
        var seen: [DeviceID] = []
        for service in services where !service.device.isIgnored {
            if !seen.contains(service.device) { seen.append(service.device) }
            let mapping = keymap.userKeyMapping(for: service.device)
            if mapping.isEmpty {
                guard let original = originals.removeValue(forKey: service.registryID) else { continue }
                backend.setMapping(original ?? [], of: service.registryID)
            } else {
                let current = backend.mapping(of: service.registryID)
                if !originals.keys.contains(service.registryID) {
                    // Already ours: left over from a run that ended without stop() (a crash). Restoring it
                    // would keep the mapping after the module is turned off.
                    originals[service.registryID] = current == mapping ? nil : current
                }
                // Rewriting an unchanged mapping on every periodic check would be needless churn.
                if rewrite || current != mapping { backend.setMapping(mapping, of: service.registryID) }
            }
        }
        let present = Set(services.map(\.registryID))
        originals = originals.filter { present.contains($0.key) }
        if devices != seen { devices = seen }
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
                Toggle("ESC를 놓으면 영문 입력으로 전환", isOn: Binding(
                    get: { module.escapeToASCII },
                    set: { enabled in
                        module.escapeToASCII = enabled
                        if enabled && !accessibilityGranted { Permission.accessibility.request() }
                    }
                ))
                Picker("디스플레이 끄기 키", selection: Binding(
                    get: { module.displaySleepKey },
                    set: { key in
                        module.displaySleepKey = key
                        if key != nil && !accessibilityGranted { Permission.accessibility.request() }
                    }
                )) {
                    Text("없음").tag(KeyCode?.none)
                    ForEach(KeyCode.releaseKeys, id: \.self) { key in
                        Text(key.name).tag(KeyCode?.some(key))
                    }
                }
                if module.needsEventTap && !accessibilityGranted {
                    LabeledContent {
                        Button("허용하기…") { Permission.accessibility.request() }
                    } label: {
                        Label("키 감지와 조합 매핑에는 손쉬운 사용 권한이 필요합니다", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("키를 놓을 때")
            } footer: {
                Text("ESC를 놓으면 마지막으로 쓴 영문 자판(ABC 등)으로 바꿉니다(한글 입력 중 Vim용). 디스플레이 끄기 키를 놓으면 화면을 끕니다(pmset displaysleepnow). 키는 그대로 앱에 전달되고, 모든 키보드에서 동작합니다. 문자 키처럼 자주 쓰는 키를 지정하면 놓을 때마다 화면이 꺼집니다. 수정키는 단축키마다 눌렸다 놓이므로 지정할 수 없습니다. 한 키보드에서만 쓰려면 아래에서 그 키보드의 키를 여기 지정한 키로 매핑하세요.")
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
            Section {
                ForEach(Array(module.combos.enumerated()), id: \.offset) { index, rule in
                    ComboRuleRow(rule: rule) { updated in
                        var list = module.combos
                        if let updated { list[index] = updated } else { list.remove(at: index) }
                        module.setCombos(list)
                        if list.contains(where: \.isActive) && !accessibilityGranted { Permission.accessibility.request() }
                    }
                }
                Button {
                    let chord = KeyChord(key: KeyCode.releaseKeys[0], modifiers: [.control])
                    module.setCombos(module.combos + [ComboRule(from: chord, to: chord)])
                } label: {
                    Label("조합 추가", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
            } header: {
                Text("키 조합 매핑")
            } footer: {
                Text("⇧⌃⌥⌘ 조합을 다른 키나 조합으로 바꿉니다. 예: ⌃H → delete_or_backspace, ⌥J → ⌘←. 이벤트 탭으로 처리하므로 손쉬운 사용 권한이 필요하고 모든 키보드에 적용됩니다. 위 키 매핑이 먼저 적용된 뒤의 키를 기준으로 하며(예: caps_lock을 f18로 바꾸고 f18을 조합으로 지정), 지정한 수정키가 정확히 눌렸을 때만 동작합니다. 같은 조합이 두 번 있으면 위쪽 규칙이 우선하고, 왼쪽/오른쪽 수정키는 구분하지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        Picker("", selection: Binding(get: { key }, set: { set($0) })) {
            ForEach(KeyCode.all, id: \.self) { Text($0.name).tag($0) }
        }
        .labelsHidden()
    }
}

private struct ComboRuleRow: View {
    let rule: ComboRule
    /// `nil` deletes the rule.
    let onChange: @MainActor (ComboRule?) -> Void

    var body: some View {
        HStack {
            chordPicker(rule.from) { onChange(ComboRule(from: $0, to: rule.to)) }
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            chordPicker(rule.to) { onChange(ComboRule(from: rule.from, to: $0)) }
            Button(role: .destructive) { onChange(nil) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("삭제")
        }
    }

    private func chordPicker(_ chord: KeyChord, set: @escaping @MainActor (KeyChord) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(ComboModifiers.all, id: \.symbol) { entry in
                Toggle(entry.symbol, isOn: Binding(
                    get: { chord.modifiers.contains(entry.modifier) },
                    set: { on in
                        var updated = chord
                        if on { updated.modifiers.insert(entry.modifier) } else { updated.modifiers.remove(entry.modifier) }
                        set(updated)
                    }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
            }
            Picker("", selection: Binding(get: { chord.key }, set: { key in
                var updated = chord
                updated.key = key
                set(updated)
            })) {
                ForEach(KeyCode.releaseKeys, id: \.self) { Text($0.name).tag($0) }
            }
            .labelsHidden()
        }
    }
}

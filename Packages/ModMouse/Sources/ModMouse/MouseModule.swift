import AppKit
import KeyboardShortcuts
import SwiftUI
import TUCore
import TUUI

// Mouse features adapted from LinearMouse (MIT, © LinearMouse) — https://github.com/linearmouse/linearmouse

/// Pointer speed/acceleration, side-button actions, wheel corrections and Logitech HID++ battery.
@MainActor
@Observable
public final class MouseModule: TUModule {
    public static let descriptor = ModuleDescriptor(
        id: "mouse",
        displayName: "Mouse",
        symbol: "computermouse",
        requiredPermissions: [.accessibility],
        hasPopoverSection: true,
        // An event-tap bug can break input, so the user opts in.
        enabledByDefault: false,
        conflictingBundleIDs: ["com.lujjjh.LinearMouse"]
    )

    /// HID++ battery poll; devices also push battery events in between.
    static let batteryPollInterval: Duration = .seconds(300)
    /// Defaults carried over from the user's LinearMouse config.
    static let defaultSpeed = 0.08
    static let defaultAcceleration = 0.9

    @ObservationIgnored private let settings: ModuleSettings
    @ObservationIgnored private let pointer = PointerTuner()
    @ObservationIgnored private let eventTap = MouseEventTap()
    @ObservationIgnored private let battery = LogitechBattery()
    @ObservationIgnored private var batteryPoller: Task<Void, Never>?
    @ObservationIgnored private var reapplyTask: Task<Void, Never>?
    @ObservationIgnored private var isRefreshingBattery = false
    @ObservationIgnored private var isStarted = false

    private(set) var batteries: [MouseBatteryInfo] = []
    private(set) var tapInstalled = false
    /// Mice the last pointer apply reached, for the settings diagnosis line.
    private(set) var pointerDevices: [PointerTuner.DeviceStatus] = []

    /// Off skips HID++ entirely — no device access, no polling, nothing shown.
    var showBattery: Bool {
        didSet {
            settings.set(showBattery, for: "showBattery")
            guard showBattery != oldValue else { return }
            if !showBattery { stopBattery() } else if isStarted { startBattery() }
        }
    }
    var isBatteryMonitoring: Bool { batteryPoller != nil }

    var pointerEnabled: Bool {
        didSet { settings.set(pointerEnabled, for: "pointerEnabled"); applyPointer() }
    }
    var speed: Double {
        didSet { settings.set(speed, for: "speed"); applyPointer() }
    }
    var acceleration: Double {
        didSet { settings.set(acceleration, for: "acceleration"); applyPointer() }
    }
    /// Side/extra button actions, in the order shown. Back and forward are always listed.
    private(set) var buttonBindings: [ButtonBinding] {
        didSet {
            settings.set(ButtonBinding.encode(buttonBindings), for: "buttons")
            applyEventTapConfig()
        }
    }
    /// Connected mice and their declared button counts, for "does my mouse have this button".
    private(set) var buttonSpecs: [MouseButtonSpec] = []
    /// Waiting for the user to press the button to add.
    private(set) var isLearningButton = false
    var reverseScroll: Bool {
        didSet { settings.set(reverseScroll, for: "reverseScroll"); applyEventTapConfig() }
    }
    /// 0 = macOS default (accelerated).
    var scrollLines: Int {
        didSet { settings.set(scrollLines, for: "scrollLines"); applyEventTapConfig() }
    }

    public init(context: ModuleContext) {
        settings = context.settings
        showBattery = context.settings.value("showBattery", default: true)
        pointerEnabled = context.settings.value("pointerEnabled", default: true)
        speed = context.settings.value("speed", default: Self.defaultSpeed)
        acceleration = context.settings.value("acceleration", default: Self.defaultAcceleration)
        buttonBindings = ButtonBinding.decode(context.settings.value("buttons", default: Data?.none))
            ?? ButtonBinding.legacy(
                back: context.settings.value("button3", default: String?.none),
                forward: context.settings.value("button4", default: String?.none)
            )
        reverseScroll = context.settings.value("reverseScroll", default: false)
        scrollLines = context.settings.value("scrollLines", default: 0)
    }

    public func start() async throws {
        applyPointer()
        pointer.watchDevices { [weak self] in self?.devicesChanged() }

        applyEventTapConfig()
        installEventTap()
        refreshButtonSpecs()

        isStarted = true
        if showBattery { startBattery() }
    }

    public func stop() async {
        isStarted = false
        reapplyTask?.cancel()
        reapplyTask = nil
        isLearningButton = false
        eventTap.stop()
        tapInstalled = false
        pointer.stopWatching()
        pointer.restore()
        stopBattery()
    }

    public var status: ModuleStatus {
        tapInstalled ? .running : .needsPermission(.accessibility)
    }

    // MARK: - Pointer

    private func applyPointer() {
        if pointerEnabled {
            pointerDevices = pointer.apply(.init(speed: speed, acceleration: acceleration))
        } else {
            pointer.restore()
            pointerDevices = []
        }
    }

    /// New or re-enumerated mice (receiver replugged, wake from sleep) start with system values.
    private func devicesChanged() {
        reapplyTask?.cancel()
        reapplyTask = Task { [weak self] in
            // A re-enumerated mouse needs a fresh event-system client, and its service may take a moment to
            // accept properties; retry once if a device still rejects the values.
            for delay in [1, 2] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, isStarted else { return }
                pointer.resetClient()
                applyPointer()
                if pointerDevices.allSatisfy(\.applied) { break }
            }
            self?.refreshButtonSpecs()
            await self?.refreshBattery()
        }
    }

    // MARK: - Event tap

    private func applyEventTapConfig() {
        eventTap.buttonActions = ButtonBinding.activeActions(buttonBindings)
        eventTap.scroll = ScrollOptions(reverse: reverseScroll, lines: scrollLines)
    }

    private func installEventTap() {
        eventTap.onInstalledChange = { [weak self] in self?.tapInstalled = $0 }
        eventTap.start()
    }

    // MARK: - Buttons

    func refreshButtonSpecs() {
        buttonSpecs = MouseButtonSpec.connected()
    }

    /// Mice that declare `button`; empty when none of the connected ones do (or none was found).
    func mice(with button: Int) -> [MouseButtonSpec] {
        buttonSpecs.filter { $0.has(button: button) }
    }

    /// Buttons the connected mice declare that are not listed yet.
    var addableButtons: [Int] {
        let highest = buttonSpecs.map(\.buttonCount).max() ?? 0
        let listed = Set(buttonBindings.map(\.button))
        return (ButtonBinding.lowestBindable ..< max(highest, ButtonBinding.lowestBindable)).filter { !listed.contains($0) }
    }

    func setAction(_ action: MouseAction, for button: Int) {
        guard let index = buttonBindings.firstIndex(where: { $0.button == button }) else { return }
        buttonBindings[index].action = action
    }

    func setKey(_ key: KeyStroke?, for button: Int) {
        guard let index = buttonBindings.firstIndex(where: { $0.button == button }) else { return }
        buttonBindings[index].key = key
    }

    func addButton(_ button: Int) {
        guard button >= ButtonBinding.lowestBindable, !buttonBindings.contains(where: { $0.button == button }) else { return }
        buttonBindings.append(ButtonBinding(button: button, action: .keystroke))
    }

    func removeButton(_ button: Int) {
        guard button != ButtonBinding.back, button != ButtonBinding.forward else { return }
        buttonBindings.removeAll { $0.button == button }
    }

    /// The next extra-button press (through the event tap) adds that button.
    func learnButton() {
        guard tapInstalled else { return }
        isLearningButton = true
        eventTap.onLearn = { [weak self] button in
            guard let self, isLearningButton else { return }
            isLearningButton = false
            addButton(button)
        }
    }

    func cancelLearning() {
        isLearningButton = false
        eventTap.onLearn = nil
    }

    // MARK: - Battery

    func startBattery() {
        battery.onChange = { [weak self] in self?.batteries = $0 }
        battery.start()
        batteryPoller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshBattery()
                try? await Task.sleep(for: Self.batteryPollInterval)
            }
        }
    }

    func stopBattery() {
        batteryPoller?.cancel()
        batteryPoller = nil
        battery.onChange = nil
        battery.stop()
        batteries = []
    }

    func refreshBattery() async {
        guard isBatteryMonitoring, !isRefreshingBattery else { return }
        isRefreshingBattery = true
        defer { isRefreshingBattery = false }
        await battery.refresh()
    }

    // MARK: - Shell integration

    public func makePopoverSection() -> AnyView? {
        showBattery ? AnyView(MouseSectionView(module: self)) : nil
    }

    public func makeSettingsView() -> AnyView {
        AnyView(MouseSettingsView(module: self))
    }

    nonisolated static func shortName(_ name: String) -> String {
        // "G304 Lightspeed Wireless Gaming Mouse" → "G304"
        name.split(separator: " ").first.map(String.init) ?? name
    }

    nonisolated static func batterySymbol(_ reading: BatteryReading) -> String {
        if reading.chargeState == .charging { return "battery.100percent.bolt" }
        switch reading.level ?? 0 {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

private struct MouseSectionView: View {
    let module: MouseModule

    var body: some View {
        if module.batteries.isEmpty {
            SectionRow(symbol: "computermouse", title: "Mouse") {
                Text("배터리 정보 없음")
            }
        }
        ForEach(module.batteries) { info in
            SectionRow(symbol: "computermouse", title: MouseModule.shortName(info.name)) {
                HStack(spacing: 4) {
                    Image(systemName: MouseModule.batterySymbol(info.reading))
                        .foregroundStyle((info.reading.level ?? 100) <= 15 ? .red : .secondary)
                    Text(info.reading.level.map { "\($0)%" } ?? "—")
                }
            }
            .help(info.name)
        }
    }
}

private struct MouseSettingsView: View {
    @Bindable var module: MouseModule

    var body: some View {
        Form {
            Section("배터리") {
                Toggle("Logitech 마우스 배터리 표시", isOn: $module.showBattery)
                if module.showBattery {
                    if module.batteries.isEmpty {
                        Text("Logitech HID++ 장치를 찾지 못했습니다 (마우스가 잠들어 있으면 움직인 뒤 새로 고침)")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(module.batteries) { info in
                        LabeledContent(info.name) {
                            HStack(spacing: 4) {
                                Image(systemName: MouseModule.batterySymbol(info.reading))
                                    .foregroundStyle((info.reading.level ?? 100) <= 15 ? .red : .secondary)
                                Text(info.reading.level.map { "\($0)%" } ?? "—").monospacedDigit()
                            }
                        }
                    }
                    Button("새로 고침") { Task { await module.refreshBattery() } }
                }
            }

            if !module.tapInstalled {
                Section {
                    LabeledContent {
                        Button("허용하기…") { Permission.accessibility.request() }
                    } label: {
                        Label("버튼·스크롤 기능에는 손쉬운 사용 권한이 필요합니다", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                Toggle("포인터 설정 적용", isOn: $module.pointerEnabled)
                PointerValueRow(title: "속도", value: $module.speed, range: 0...1)
                    .disabled(!module.pointerEnabled)
                PointerValueRow(title: "가속", value: $module.acceleration, range: 0...3)
                    .disabled(!module.pointerEnabled)
                if module.pointerEnabled {
                    PointerDevicesRow(devices: module.pointerDevices)
                }
                Button("LinearMouse 값으로 되돌리기 (속도 0.08 · 가속 0.9)") {
                    module.speed = MouseModule.defaultSpeed
                    module.acceleration = MouseModule.defaultAcceleration
                }
            } header: {
                Text("포인터")
            } footer: {
                Text("연결된 모든 마우스에 적용됩니다(트랙패드 제외). 모듈을 끄거나 앱을 종료하면 원래 값으로 돌아갑니다. 시스템 설정에서 추적 속도를 바꾸면 그 값이 우선합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ButtonsSection(module: module)

            Section {
                Toggle("스크롤 방향 반전", isOn: $module.reverseScroll)
                Picker("휠 한 칸당", selection: $module.scrollLines) {
                    Text("macOS 기본 (가속)").tag(0)
                    ForEach([1, 2, 3, 4, 5, 6, 8, 10], id: \.self) { Text("\($0)줄").tag($0) }
                }
            } header: {
                Text("스크롤 보정")
            } footer: {
                Text("마우스 휠에만 적용되고 트랙패드에는 적용되지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }
}

/// Slider for coarse moves plus a number field for fine values (#24); typed values are clamped to the range.
private struct PointerValueRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range)
                TextField(title, value: clamped, format: .number.precision(.fractionLength(2...3)))
                    .labelsHidden()
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
            }
        }
    }

    private var clamped: Binding<Double> {
        Binding(get: { value }, set: { value = $0.clamped(range.lowerBound, range.upperBound) })
    }
}

/// Which mice the pointer settings reached, so "speed doesn't change" can be told apart from "no mouse found".
private struct PointerDevicesRow: View {
    let devices: [PointerTuner.DeviceStatus]

    var body: some View {
        if devices.isEmpty {
            Label("감지된 마우스가 없습니다", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else {
            ForEach(devices) { device in
                if device.applied {
                    Label("적용 중: \(device.name)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else {
                    Label("적용 실패: \(device.name) — macOS가 값을 받아들이지 않았습니다", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

// MARK: - Buttons UI

private struct ButtonsSection: View {
    let module: MouseModule

    var body: some View {
        Section {
            ForEach(module.buttonBindings) { binding in
                ButtonBindingRow(module: module, binding: binding)
            }
            HStack {
                if module.isLearningButton {
                    Label("추가할 마우스 버튼을 누르세요", systemImage: "computermouse")
                        .foregroundStyle(.blue)
                    Spacer()
                    Button("취소", action: module.cancelLearning)
                } else {
                    Menu("버튼 추가") {
                        Button("마우스 버튼을 눌러서 추가…", action: module.learnButton)
                            .disabled(!module.tapInstalled)
                        let addable = module.addableButtons
                        if !addable.isEmpty {
                            Divider()
                            ForEach(addable, id: \.self) { button in
                                Button(ButtonBinding.title(of: button)) { module.addButton(button) }
                            }
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Button("마우스 다시 확인", action: module.refreshButtonSpecs)
                }
            }
        } header: {
            Text("측면 버튼")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SpecSummary(specs: module.buttonSpecs)
                Text("키 입력은 버튼을 누르는 동안 그 키를 누르고 있습니다. 버튼 지원 여부는 마우스가 알려 준 버튼 개수로 판단합니다. USB 수신기(Logitech 등)는 연결된 마우스와 관계없이 16개로 알려 주므로, 확실하지 않으면 \"눌러서 추가\"로 확인하세요.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct SpecSummary: View {
    let specs: [MouseButtonSpec]

    var body: some View {
        if specs.isEmpty {
            Text("연결된 외장 마우스를 찾지 못했습니다.")
        } else {
            Text(specs.map { "\($0.name): 버튼 \($0.buttonCount)개" }.joined(separator: " · "))
        }
    }
}

private struct ButtonBindingRow: View {
    let module: MouseModule
    let binding: ButtonBinding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ButtonBinding.title(of: binding.button))
                    support
                }
                Spacer()
                Picker("동작", selection: Binding(
                    get: { binding.action },
                    set: { module.setAction($0, for: binding.button) }
                )) {
                    ForEach(MouseAction.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                if binding.button != ButtonBinding.back, binding.button != ButtonBinding.forward {
                    Button { module.removeButton(binding.button) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("목록에서 지우기")
                }
            }
            if binding.action == .keystroke {
                KeyRecorder(key: binding.key) { module.setKey($0, for: binding.button) }
            }
        }
    }

    @ViewBuilder
    private var support: some View {
        if !module.buttonSpecs.isEmpty {
            let mice = module.mice(with: binding.button)
            if mice.isEmpty {
                Label("연결된 마우스에 없는 버튼", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text("지원: " + mice.map(\.name).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Click, then press a key combination, or a modifier key alone (left/right kept). Esc cancels. Captured with a
/// local monitor while recording only.
private struct KeyRecorder: View {
    let key: KeyStroke?
    let onChange: (KeyStroke?) -> Void
    @State private var monitor: Any?
    /// A modifier key that went down with nothing else pressed; recorded alone if it comes back up first.
    @State private var lone: Int?

    var body: some View {
        HStack {
            Text("보낼 키").foregroundStyle(.secondary)
            Spacer()
            if let key, monitor == nil {
                Picker("횟수", selection: Binding(
                    get: { key.tapCount },
                    set: { var changed = key; changed.taps = $0; onChange(changed) }
                )) {
                    ForEach(KeyStroke.tapChoices, id: \.self) { Text($0 == 1 ? "누르는 동안" : "\($0)번 연속").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("1번: 버튼을 누르는 동안 키를 누름. 2·3번: 버튼을 누를 때 키를 그만큼 빠르게 연속 입력")
            }
            Button(monitor != nil ? "키를 누르세요… (Esc 취소)" : (key.map(Self.describe) ?? "녹화하려면 클릭")) {
                monitor == nil ? startRecording() : stopRecording()
            }
            .monospacedDigit()
            if key != nil, monitor == nil {
                Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("키 지우기")
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        lone = nil
        let taps = key?.tapCount ?? 1
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let modifiers = event.modifierFlags.intersection(KeyStroke.modifierMask)
            if event.type == .flagsChanged {
                let code = Int(event.keyCode)
                guard let modifierKey = KeyStroke.modifierKeys[code] else { return nil }
                let isDown = event.modifierFlags.contains(NSEvent.ModifierFlags(rawValue: UInt(modifierKey.flag.rawValue)))
                if isDown {
                    // Only a modifier pressed on its own can become the key.
                    lone = modifiers == NSEvent.ModifierFlags(rawValue: UInt(modifierKey.flag.rawValue)) ? code : nil
                } else if lone == code {
                    onChange(KeyStroke(keyCode: code, modifiers: [], taps: taps))
                    stopRecording()
                }
                return nil
            }
            lone = nil
            if event.keyCode == 0x35, modifiers.isEmpty {
                stopRecording()
            } else {
                onChange(KeyStroke(keyCode: Int(event.keyCode), modifiers: modifiers, taps: taps))
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        lone = nil
    }

    static func describe(_ key: KeyStroke) -> String {
        if let modifierKey = key.modifierKey {
            return modifierKey.name
        }
        let shortcut = KeyboardShortcuts.Shortcut(
            KeyboardShortcuts.Key(rawValue: key.keyCode),
            modifiers: NSEvent.ModifierFlags(rawValue: key.modifiers)
        )
        return shortcut.description
    }
}

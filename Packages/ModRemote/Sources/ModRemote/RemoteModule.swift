import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import TailRemoteHost
import TUCore
import TUUI

// Host and web viewer are TailRemote (AGPL-3.0, © Lewis Orton) — https://github.com/lewisorton/tailremote

/// Remote control of this Mac from any browser. The vendored TailRemote host streams the screen over WebRTC while
/// "원격 접속 허용" is on; other desktops on the tailnet that run it open in a `ViewerWindow`.
/// Tailscale is the security boundary; access from a LAN is a separate switch with an access code.
@MainActor
@Observable
public final class RemoteModule: TUModule {
    public static let descriptor = ModuleDescriptor(
        id: "remote",
        displayName: "Remote",
        symbol: "display.2",
        requiredPermissions: [.screenRecording, .accessibility],
        hasPopoverSection: true,
        enabledByDefault: false,
        // Same ports and Tailscale Serve route.
        conflictingBundleIDs: ["com.reddawn.tailremote"],
        isBeta: true
    )

    @ObservationIgnored private let settings: ModuleSettings
    @ObservationIgnored private let popover: PopoverControl
    @ObservationIgnored private let log: ModuleLog
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var viewerWindows: [URL: ViewerWindow] = [:] {
        didSet {
            // In the Dock and ⌘Tab like any app, but only while a remote window is open.
            guard viewerWindows.isEmpty != oldValue.isEmpty else { return }
            NSApp.setActivationPolicy(viewerWindows.isEmpty ? .accessory : .regular)
            NSApp.applicationIconImage = viewerWindows.isEmpty ? nil : EmbeddedHost.icon
        }
    }
    @ObservationIgnored private let codes = Keychain(service: "com.taegyu.tutilities.remote")
    let host = EmbeddedHost()
    private(set) var desktops: [RemoteDesktop] = []
    private(set) var discoveryError: String?
    private(set) var isRefreshing = false
    /// macOS Application Firewall, as it applies to this app; read when hosting is turned on and in Settings.
    private(set) var firewall: Firewall.State?

    /// Off by default: nobody can connect until the user turns it on.
    var isListening: Bool {
        didSet {
            settings.set(isListening, for: "listening")
            updateHost()
        }
    }
    /// Also accept viewers from the LAN (plain HTTP signaling, access code). Off by default.
    var allowsDirect: Bool {
        didSet {
            settings.set(allowsDirect, for: "allowsDirect")
            host.setAllowsDirect(allowsDirect)
        }
    }
    var savedAddresses: [SavedAddress] {
        didSet { settings.set(try? JSONEncoder().encode(savedAddresses), for: "savedAddresses") }
    }
    var isExpanded: Bool {
        didSet {
            settings.set(isExpanded, for: "expanded")
            if isExpanded { refreshDesktops() }
        }
    }

    public init(context: ModuleContext) {
        settings = context.settings
        popover = context.popover
        log = context.log
        isListening = context.settings.value("listening", default: false)
        allowsDirect = context.settings.value("allowsDirect", default: false)
        savedAddresses = (try? JSONDecoder().decode(
            [SavedAddress].self, from: context.settings.value("savedAddresses", default: Data())
        )) ?? []
        isExpanded = context.settings.value("expanded", default: false)
    }

    public func start() async throws {
        EmbeddedHost.useSupportDirectory(
            URL.applicationSupportDirectory.appending(path: "T-Utilities/Remote", directoryHint: .isDirectory)
        )
        isStarted = true
        moveCodesToKeychain()
        updateHost()
    }

    public func stop() async {
        isStarted = false
        for viewer in viewerWindows.values { viewer.close() }
        await hostUpdate?.value  // A stop already in progress must finish before the app may quit.
        await host.stop()
        desktops = []
    }

    // MARK: - Host

    @ObservationIgnored private var hostUpdate: Task<Void, Never>?

    /// Applies `isListening`, one change at a time: stopping takes a moment, and the ports are free only after it.
    private func updateHost() {
        let previous = hostUpdate
        hostUpdate = Task { [weak self] in
            await previous?.value
            guard let self, isStarted else { return }
            if isListening {
                host.start(allowsDirect: allowsDirect)
                refreshFirewall()
            } else {
                await host.stop()
            }
        }
    }

    func retryHost() {
        Task { [weak self] in
            await self?.host.stop()
            self?.updateHost()
        }
    }

    func refreshFirewall() {
        Task { [weak self] in
            let state = await Firewall.state()
            self?.firewall = state
        }
    }

    /// "MacBook, LAN 기기", or nil if nobody is connected.
    var viewerNames: String? {
        host.viewers.isEmpty ? nil : host.viewers.map { $0 ?? "LAN 기기" }.joined(separator: ", ")
    }

    // MARK: - Client

    func refreshDesktops() {
        guard isStarted, !isRefreshing else { return }
        isRefreshing = true
        Task { [weak self] in
            let result: Result<[RemoteDesktop], Error>
            do { result = .success(try await RemoteDesktop.discover()) } catch { result = .failure(error) }
            guard let self else { return }
            isRefreshing = false
            guard isStarted else { return }
            switch result {
            case .success(let found):
                desktops = found
                discoveryError = nil
            case .failure(let error):
                desktops = []
                discoveryError = error.localizedDescription
                log.logger.info("discovery failed: \(error.localizedDescription)")
            }
        }
    }

    /// Desktops found on the tailnet, without those already saved.
    var otherDesktops: [RemoteDesktop] {
        let saved = Set(savedAddresses.compactMap { $0.url?.host()?.lowercased() })
        return desktops.filter { desktop in
            guard let host = desktop.url?.host()?.lowercased() else { return true }
            return !saved.contains(host)
        }
    }

    /// Adds the address, or replaces the one with the same id. The access code goes to the Keychain;
    /// returns false, changing nothing in the settings, if that fails.
    @discardableResult
    func save(_ address: SavedAddress) -> Bool {
        var address = address
        let split = address.splitCode
        // An unchanged link without its code means the Keychain couldn't be read: leave the code there.
        if split != nil || !savedAddresses.contains(where: { $0.id == address.id && $0.link == address.link }) {
            guard codes.set(split?.code, for: address.id.uuidString) else { return false }
        }
        if let split { address.link = split.link }
        if let index = savedAddresses.firstIndex(where: { $0.id == address.id }) {
            savedAddresses[index] = address
        } else {
            savedAddresses.append(address)
        }
        return true
    }

    /// Earlier builds kept access codes in the settings.
    func moveCodesToKeychain() {
        for address in savedAddresses where address.splitCode != nil { save(address) }
    }

    func delete(_ address: SavedAddress) {
        codes.set(nil, for: address.id.uuidString)
        savedAddresses.removeAll { $0.id == address.id }
    }

    /// The address with the complete link, to open or edit it. Without its code, the page asks for it.
    func withCode(_ address: SavedAddress) -> SavedAddress {
        var address = address
        address.link += codes.value(for: address.id.uuidString) ?? ""
        return address
    }

    func connect(to url: URL?, name: String) {
        popover.close()
        guard let url else { return }
        let viewer = viewerWindows[url] ?? ViewerWindow(name: name, url: url)
        viewer.onClose = { [weak self] in self?.viewerWindows[url] = nil }
        viewerWindows[url] = viewer
        viewer.show()
    }

    // MARK: - TUModule

    public var status: ModuleStatus {
        guard isListening else { return .running }
        if !Permission.screenRecording.isGranted { return .needsPermission(.screenRecording) }
        if !Permission.accessibility.isGranted { return .needsPermission(.accessibility) }
        if case .failed(let message) = host.state { return .error(message) }
        if host.tailnetError != nil, !allowsDirect { return .degraded("Tailscale 연결 필요") }
        return .running
    }

    public var statusItemText: String? {
        host.viewers.isEmpty ? nil : "원격"
    }

    public func popoverWillShow() {
        if isExpanded { refreshDesktops() }
    }

    public func makeQuickMenuItems() -> [NSMenuItem] {
        guard let names = viewerNames else { return [] }
        return [ClosureMenuItem("원격 세션 끊기 (\(names))") { [weak self] in self?.host.disconnectViewers() }]
    }

    public func makePopoverSection() -> AnyView? {
        AnyView(RemoteSectionView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(RemoteSettingsView(module: self))
    }
}

// MARK: - Popover

private struct RemoteSectionView: View {
    @Bindable var module: RemoteModule

    var body: some View {
        VStack(spacing: 0) {
            SectionRow(symbol: RemoteModule.descriptor.symbol, title: "Remote") {
                HStack(spacing: 8) {
                    if !module.host.viewers.isEmpty {
                        Text("연결됨").foregroundStyle(.green)
                    }
                    Toggle("원격 접속 허용", isOn: $module.isListening)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .help("이 Mac에 원격 접속 허용")
                    Image(systemName: module.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .onTapGesture { module.isExpanded.toggle() }
            .help("접속할 컴퓨터 목록")

            if module.isExpanded {
                RemoteDesktopList(module: module)
            }
        }
    }
}

private struct RemoteDesktopList: View {
    let module: RemoteModule

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let names = module.viewerNames {
                HStack {
                    Label("\(names)에서 이 Mac에 접속 중", systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("끊기", action: module.host.disconnectViewers).controlSize(.small)
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            if module.desktops.isEmpty, module.savedAddresses.isEmpty {
                Text(module.isRefreshing ? "컴퓨터를 찾는 중…" : emptyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            ForEach(module.savedAddresses) { address in
                row(address.displayName, symbol: "bookmark", isOnline: true, url: { module.withCode(address).url })
            }
            ForEach(module.otherDesktops) { desktop in
                row(desktop.name, symbol: "desktopcomputer", isOnline: desktop.isOnline, url: { desktop.url })
            }
        }
        .padding(.bottom, 4)
    }

    private func row(_ name: String, symbol: String, isOnline: Bool, url: @escaping () -> URL?) -> some View {
        Button { module.connect(to: url(), name: name) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(name).lineLimit(1)
                Spacer(minLength: 8)
                if !isOnline {
                    Text("오프라인").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .opacity(isOnline ? 1 : 0.5)
            .padding(.leading, 30)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOnline)
        .help("\(name) 화면 열기")
    }

    private var emptyMessage: String {
        module.discoveryError.map { "Tailscale에서 찾지 못했습니다: \($0)" }
            ?? "접속할 수 있는 컴퓨터가 없습니다. 상대 컴퓨터에서 원격 접속을 허용했는지 확인하세요."
    }
}

// MARK: - Settings

private struct RemoteSettingsView: View {
    @Bindable var module: RemoteModule

    var body: some View {
        Form {
            SavedAddressSection(module: module)

            Section {
                Toggle("이 Mac에 원격 접속 허용", isOn: $module.isListening)
                LabeledContent("상태") { hostState }
                if let names = module.viewerNames {
                    LabeledContent("접속 중") {
                        HStack {
                            Text(names)
                            Button("끊기", action: module.host.disconnectViewers)
                        }
                    }
                }
                FirewallRow(state: module.firewall)
                PermissionRow(permission: .screenRecording, purpose: "화면 보내기")
                PermissionRow(permission: .accessibility, purpose: "마우스·키보드 받기, 시스템 단축키 보내기")
            } header: {
                Text("호스트 (이 Mac)")
            } footer: {
                caption("켜 두면 같은 Tailscale 네트워크(tailnet)의 기기가 승인 없이 브라우저로 이 Mac을 보고 조작할 수 있습니다. Tailscale 관리 콘솔에서 MagicDNS와 HTTPS 인증서를 켜야 합니다.")
            }

            if module.isListening {
                Section("Tailscale 주소") {
                    if let url = module.host.tailnetURL {
                        LinkRow(link: url.absoluteString)
                        QRCodeRow(link: url.absoluteString)
                    } else {
                        Text(module.host.tailnetError ?? "연결 중…").foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Toggle("LAN에서 접속 허용", isOn: $module.allowsDirect)
                if let error = module.host.directError {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(module.host.directLinks, id: \.self) { LinkRow(link: $0) }
                if !module.host.directLinks.isEmpty {
                    Button("접속 코드 새로 만들기", action: module.host.renewDirectCode)
                }
            } header: {
                Text("LAN (Tailscale 없이)")
            } footer: {
                caption("주소에 든 접속 코드를 아는 기기는 이 Mac을 조작할 수 있습니다. 암호화되지 않은 HTTP로 연결을 시작하므로 믿을 수 있는 네트워크에서만 켜세요.")
            }

            Section {
                Link("TailRemote (AGPL-3.0, © Lewis Orton)", destination: URL(string: "https://github.com/lewisorton/tailremote")!)
            } footer: {
                caption("다른 컴퓨터에 접속할 때는 팝오버 목록에서 고르면 창에 화면이 열립니다. 창이 활성화된 동안 ⌘Tab, ⌘Space 같은 시스템 단축키도 상대 컴퓨터로 갑니다(⌥⌘Esc 제외). 이 Mac으로 돌아오려면 다른 창을 클릭하세요. 이 Mac에서 복사한 텍스트와 이미지는 창을 활성화할 때 상대 컴퓨터의 클립보드로 보냅니다(암호 관리자가 숨김으로 표시한 내용 제외). 파일은 창에서 ⌘V를 누르면 전달됩니다. 상대 컴퓨터에는 T-Utilities 새 버전이나 TailRemote가 필요합니다.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            module.refreshFirewall()
            module.host.refreshDirectLinks()
        }
    }

    @ViewBuilder
    private var hostState: some View {
        switch module.host.state {
        case .listening:
            Text("대기 중").foregroundStyle(.green)
        case .starting:
            Text("시작하는 중…").foregroundStyle(.secondary)
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.red)
                Button("다시 시도", action: module.retryHost)
            }
        case .stopped:
            Text("꺼짐").foregroundStyle(.secondary)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

private struct LinkRow: View {
    let link: String

    var body: some View {
        HStack {
            Text(link).textSelection(.enabled)
            Spacer()
            Button("복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            }
        }
    }
}

private struct QRCodeRow: View {
    let link: String

    var body: some View {
        LabeledContent("휴대폰이나 태블릿의 카메라로 찍으면 열립니다. 그 기기도 같은 Tailscale 네트워크에 연결되어 있어야 합니다.") {
            if let image = QRCode.image(for: link) {
                Image(image, scale: 1, label: Text("Tailscale 주소 QR 코드"))
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 120, height: 120)
                    .padding(10)
                    .background(.white, in: .rect(cornerRadius: 8))  // Scanners need a light margin, also in dark mode.
            }
        }
    }
}

enum QRCode {
    /// One pixel per module; scale it up without interpolation.
    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

private struct FirewallRow: View {
    let state: Firewall.State?

    var body: some View {
        switch state {
        case .notAsked:
            hint("macOS 방화벽이 켜져 있습니다. 처음 접속받을 때 나오는 창에서 '허용'을 누르세요.", color: .orange)
        case .blocked:
            hint("macOS 방화벽이 T-Utilities의 연결을 막고 있습니다. 시스템 설정 → 네트워크 → 방화벽 → 옵션에서 T-Utilities를 '들어오는 연결 허용'으로 바꾸세요.", color: .red)
        case .allowed:
            LabeledContent("macOS 방화벽") {
                Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .off, nil:
            EmptyView()
        }
    }

    private func hint(_ text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: "exclamationmark.shield").foregroundStyle(color)
            Button("방화벽 설정 열기") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!)
            }
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let purpose: String

    var body: some View {
        LabeledContent("\(permission.displayName) (\(purpose))") {
            if permission.isGranted {
                Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("허용하기…") { permission.request() }
            }
        }
    }
}

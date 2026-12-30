import Foundation
import SwiftUI

/// An address the user keeps in Settings, for desktops the tailnet search doesn't find (LAN links, other tailnets).
/// Saved without the access code of a LAN link; that is in the Keychain (`RemoteModule.save`).
struct SavedAddress: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var link = ""

    /// The link as a web address; https if no scheme is given. Nil if it can't be opened.
    var url: URL? {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // A LAN link without its code: the start page asks for it.
        if text.lowercased().hasSuffix("/t/") { text.removeLast(2) }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// Splits `http://<ip>:7444/t/<code>` or `…?token=<code>` before the code. Nil if the link has none.
    var splitCode: (link: String, code: String)? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.wholeMatch(of: /((?:[^\/]*\/\/)?[^\/]+\/t\/|[^#]*?[?&]token=)(.+)/.ignoresCase()) else { return nil }
        return (String(match.1), String(match.2))
    }

    var displayName: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? url?.host() ?? link : name
    }
}

struct SavedAddressSection: View {
    @Bindable var module: RemoteModule
    @State private var editing: SavedAddress?

    var body: some View {
        Section {
            ForEach(module.savedAddresses) { address in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(address.displayName)
                        // Host only: a LAN link carries its access code.
                        Text(address.url?.host() ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer()
                    Button("수정") { editing = module.withCode(address) }
                    Button("삭제", role: .destructive) { module.delete(address) }
                }
            }
            Button("주소 추가…") { editing = SavedAddress() }
        } header: {
            Text("접속 주소")
        } footer: {
            Text("저장한 주소는 팝오버 목록에 나옵니다. 같은 Tailscale 네트워크의 컴퓨터는 저장하지 않아도 자동으로 찾습니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { SavedAddressEditor(address: $0, onSave: module.save) }
    }
}

private struct SavedAddressEditor: View {
    @State var address: SavedAddress
    /// Returns false if the access code can't be stored.
    let onSave: (SavedAddress) -> Bool
    @State private var hasFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("이름", text: $address.name, prompt: Text("비워 두면 주소로 표시"))
            TextField("주소", text: $address.link, prompt: Text("https://my-mac.tail1234.ts.net:7443"))
            Text("상대 컴퓨터의 설정 → Remote에 나오는 Tailscale 주소나 LAN 주소를 그대로 붙여 넣으세요.")
                .font(.caption).foregroundStyle(.secondary)
            if hasFailed {
                Text("접속 코드를 Keychain에 저장하지 못했습니다.").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("저장") {
                    if onSave(address) { dismiss() } else { hasFailed = true }
                }
                .disabled(address.url == nil)
            }
        }
    }
}

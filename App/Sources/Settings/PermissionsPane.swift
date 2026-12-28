import SwiftUI
import TUCore

struct PermissionsPane: View {
    let registry: ModuleRegistry
    let permissions: PermissionCenter

    var body: some View {
        Form {
            Section {
                ForEach(Permission.allCases, id: \.self) { permission in
                    let users = registry.visibleDescriptors.filter { $0.requiredPermissions.contains(permission) }
                    LabeledContent {
                        if permissions.isGranted(permission) {
                            Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("허용하기…") { permissions.request(permission) }
                        }
                    } label: {
                        Text(permission.displayName)
                        Text(users.isEmpty ? "사용하는 모듈 없음" : users.map(\.displayName).joined(separator: ", "))
                    }
                }
            } footer: {
                Text("권한은 해당 모듈을 처음 켤 때 요청됩니다. 시스템 설정에서 허용한 뒤 이 화면으로 돌아오면 갱신됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !Permission.allCases.allSatisfy(permissions.isGranted) {
                Section { DragToAllowGuide() }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("권한")
        // TCC has no change notification; poll only while this pane is visible.
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// Privacy lists in System Settings accept an app dropped onto them, same as their "+" button.
private struct DragToAllowGuide: View {
    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                DraggableAppIcon()
                Text("T-Utilities").font(.caption)
            }
            Text("‘허용하기…’로 시스템 설정을 연 뒤, 위 아이콘을 앱 목록에 드래그 앤 드롭해서 추가하고 스위치를 켜세요.")
                .font(.callout).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// AppKit drag source: hands over the bundle's file URL like Finder does.
private struct DraggableAppIcon: NSViewRepresentable {
    func makeNSView(context: Context) -> AppIconDragView {
        let view = AppIconDragView()
        view.image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.toolTip = "시스템 설정의 앱 목록으로 드래그하세요"
        return view
    }

    func updateNSView(_ view: AppIconDragView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AppIconDragView, context: Context) -> CGSize? {
        CGSize(width: 64, height: 64)
    }
}

private final class AppIconDragView: NSImageView, NSDraggingSource {
    // Dragging must not raise this window over the System Settings window being dropped on.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with event: NSEvent) { NSApp.preventWindowOrdering() }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link, .generic]
    }
}

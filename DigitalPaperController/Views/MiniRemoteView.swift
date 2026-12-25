#if os(macOS)
import AppKit
import SwiftUI

/// Non-activating Always-on-Top floating mini remote so the user can click to turn E-Ink pages
/// while typing notes or reading code in another Mac app without losing keyboard focus!
@MainActor
public final class MiniRemoteWindowController {
    private var panel: NSPanel?
    private weak var viewModel: ControllerViewModel?

    public init(viewModel: ControllerViewModel) {
        self.viewModel = viewModel
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    public func show() {
        guard let vm = viewModel else { return }
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 205),
                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel, .resizable],
                backing: .buffered,
                defer: false
            )
            p.title = "电子纸悬浮翻页器 (置顶免切焦点)"
            p.level = .floating
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.minSize = NSSize(width: 280, height: 180)
            p.contentView = NSHostingView(rootView: MiniRemoteView(vm: vm))
            p.center()
            self.panel = p
        }
        panel?.orderFrontRegardless()
    }
}

public struct MiniRemoteView: View {
    @ObservedObject var vm: ControllerViewModel

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(vm.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(vm.activeDocumentTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(vm.currentPage) / \(vm.totalPages)")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }

            // Huge dual click pads
            HStack(spacing: 10) {
                Button {
                    if vm.readingDirection == .leftToRight {
                        vm.previousPage()
                    } else {
                        vm.nextPage()
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.left.circle.fill")
                            .font(.system(size: 24))
                        Text(vm.readingDirection == .leftToRight ? "上一页" : "下一页")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(.secondary)

                Button {
                    if vm.readingDirection == .leftToRight {
                        vm.nextPage()
                    } else {
                        vm.previousPage()
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.right.circle.fill")
                            .font(.system(size: 28))
                        Text(vm.readingDirection == .leftToRight ? "下一页" : "上一页")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 8) {
                Button("-10") { vm.stepPage(by: -10) }
                    .controlSize(.small)
                Button("首页") { vm.firstPage() }
                    .controlSize(.small)
                Spacer()
                if let ms = vm.lastActionLatencyMs {
                    Text("\(ms) ms")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("末页") { vm.lastPage() }
                    .controlSize(.small)
                Button("+10") { vm.stepPage(by: 10) }
                    .controlSize(.small)
            }
        }
        .padding(12)
    }
}
#endif

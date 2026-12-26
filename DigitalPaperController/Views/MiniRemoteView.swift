#if os(macOS)
import AppKit
import SwiftUI

/// Compact, fixed-size Always-on-Top non-activating page-turner pad (`220 × 98`),
/// allowing single-click page turning while working in another Mac app without stealing keyboard focus.
@MainActor
public final class MiniRemoteWindowController {
    private static let fixedSize = NSSize(width: 220, height: 98)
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
                contentRect: NSRect(origin: .zero, size: Self.fixedSize),
                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = String(localized: "Page Turner")
            p.level = .floating
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isRestorable = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentMinSize = Self.fixedSize
            p.contentMaxSize = Self.fixedSize
            p.contentView = NSHostingView(
                rootView: MiniRemoteView(vm: vm)
                    .frame(width: Self.fixedSize.width, height: Self.fixedSize.height)
            )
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
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.isConnected ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(vm.windowDisplayTitle)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(vm.currentPage)/\(vm.totalPages)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    if vm.readingDirection == .leftToRight {
                        vm.previousPage()
                    } else {
                        vm.nextPage()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .bold))
                        Text(vm.readingDirection == .leftToRight ? String(localized: "Previous") : String(localized: "Next"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)

                Button {
                    if vm.readingDirection == .leftToRight {
                        vm.nextPage()
                    } else {
                        vm.previousPage()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(vm.readingDirection == .leftToRight ? String(localized: "Next") : String(localized: "Previous"))
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(10)
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI

/// Native AppKit mouse/scroll/hover capture overlay (`acceptsFirstMouse = true` so even background clicks turn pages immediately!).
public struct MouseCaptureOverlay: NSViewRepresentable {
    public var onLeftClickNormalizedX: (Double) -> Void
    public var onRightClick: () -> Void
    public var onHoverNormalizedX: (Double?) -> Void
    public var onScrollDeltaY: (CGFloat) -> Void

    public init(
        onLeftClickNormalizedX: @escaping (Double) -> Void,
        onRightClick: @escaping () -> Void,
        onHoverNormalizedX: @escaping (Double?) -> Void,
        onScrollDeltaY: @escaping (CGFloat) -> Void
    ) {
        self.onLeftClickNormalizedX = onLeftClickNormalizedX
        self.onRightClick = onRightClick
        self.onHoverNormalizedX = onHoverNormalizedX
        self.onScrollDeltaY = onScrollDeltaY
    }

    public func makeNSView(context: Context) -> InteractiveClickNSView {
        let view = InteractiveClickNSView()
        view.onLeftClickNormalizedX = onLeftClickNormalizedX
        view.onRightClick = onRightClick
        view.onHoverNormalizedX = onHoverNormalizedX
        view.onScrollDeltaY = onScrollDeltaY
        return view
    }

    public func updateNSView(_ nsView: InteractiveClickNSView, context: Context) {
        nsView.onLeftClickNormalizedX = onLeftClickNormalizedX
        nsView.onRightClick = onRightClick
        nsView.onHoverNormalizedX = onHoverNormalizedX
        nsView.onScrollDeltaY = onScrollDeltaY
    }
}

public final class InteractiveClickNSView: NSView {
    public var onLeftClickNormalizedX: ((Double) -> Void)?
    public var onRightClick: (() -> Void)?
    public var onHoverNormalizedX: ((Double?) -> Void)?
    public var onScrollDeltaY: ((CGFloat) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    public override var acceptsFirstResponder: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.width > 1 else { return }
        let normX = Double(pt.x / bounds.width)
        onLeftClickNormalizedX?(normX)
    }

    public override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.width > 1, bounds.contains(pt) else {
            onHoverNormalizedX?(nil)
            return
        }
        onHoverNormalizedX?(Double(pt.x / bounds.width))
    }

    public override func mouseExited(with event: NSEvent) {
        onHoverNormalizedX?(nil)
    }

    public override func scrollWheel(with event: NSEvent) {
        onScrollDeltaY?(event.scrollingDeltaY)
    }
}

public struct InteractiveScreenView: View {
    @ObservedObject var vm: ControllerViewModel
    @State private var hoverX: Double?
    @State private var isPointerIdle: Bool = false
    @State private var idleHideTask: Task<Void, Never>?

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    private var splitRatio: Double {
        vm.readingDirection == .leftToRight ? 0.36 : 0.64
    }

    private var leftBadgeTitle: String {
        vm.readingDirection == .leftToRight ? String(localized: "Previous") : String(localized: "Next")
    }

    private var rightBadgeTitle: String {
        vm.readingDirection == .leftToRight ? String(localized: "Next") : String(localized: "Previous")
    }

    private var showLeftBadge: Bool {
        if vm.clickFlash == .left { return true }
        guard !isPointerIdle, let hoverX else { return false }
        return hoverX < splitRatio
    }

    private var showRightBadge: Bool {
        if vm.clickFlash == .right { return true }
        guard !isPointerIdle, let hoverX else { return false }
        return hoverX >= splitRatio
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .underPageBackgroundColor))

            // Clean, untouched reading page (zero tint/flash/divider lines on the page itself)
            if vm.autoMirrorScreen, let img = vm.screenImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 10, x: 0, y: 4)
                    .padding(12)
            } else {
                pureClickPadSurface
                    .padding(16)
            }

            // Apple Books-style floating edge pill badges:
            // Only the small badge itself appears on hover & highlights on click; auto-fades after 1.6s of pointer inactivity.
            HStack {
                edgeTurnBadge(
                    title: leftBadgeTitle,
                    isLeft: true,
                    isVisible: showLeftBadge,
                    isPressed: vm.clickFlash == .left
                )
                .padding(.leading, 20)

                Spacer()

                edgeTurnBadge(
                    title: rightBadgeTitle,
                    isLeft: false,
                    isVisible: showRightBadge,
                    isPressed: vm.clickFlash == .right
                )
                .padding(.trailing, 20)
            }
            .allowsHitTesting(false)

            // Quiet, compact corner sync indicator
            if vm.isRefreshingScreen {
                VStack {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                            .padding(7)
                            .background(.regularMaterial, in: Circle())
                            .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 1)
                            .padding(16)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Native mouse/scroll capture overlay on top
            MouseCaptureOverlay(
                onLeftClickNormalizedX: { normX in
                    schedulePointerIdleHide()
                    vm.handleCanvasLeftClick(normalizedX: normX)
                },
                onRightClick: {
                    schedulePointerIdleHide()
                    vm.handleCanvasRightClick()
                },
                onHoverNormalizedX: { normX in
                    hoverX = normX
                    if normX != nil {
                        schedulePointerIdleHide()
                    } else {
                        idleHideTask?.cancel()
                        isPointerIdle = false
                    }
                },
                onScrollDeltaY: { dy in
                    vm.handleScrollWheel(deltaY: dy)
                }
            )
        }
    }

    private func schedulePointerIdleHide() {
        if isPointerIdle {
            isPointerIdle = false
        }
        idleHideTask?.cancel()
        idleHideTask = Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.25)) {
                    isPointerIdle = true
                }
            }
        }
    }

    private func edgeTurnBadge(
        title: String,
        isLeft: Bool,
        isVisible: Bool,
        isPressed: Bool
    ) -> some View {
        HStack(spacing: 6) {
            if isLeft {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            if !isLeft {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
            }
        }
        .foregroundStyle(isPressed ? Color.white : Color.primary)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background {
            if isPressed {
                Capsule()
                    .fill(Color.accentColor)
            } else {
                Capsule()
                    .fill(.regularMaterial)
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(
                    isPressed ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.12),
                    lineWidth: 0.8
                )
        )
        .shadow(color: .black.opacity(isPressed ? 0.22 : 0.12), radius: 6, x: 0, y: 2)
        .scaleEffect(isPressed ? 0.94 : 1.0)
        .opacity(isVisible ? 1.0 : 0.0)
        .animation(.easeOut(duration: 0.14), value: isPressed)
        .animation(.easeOut(duration: 0.16), value: isVisible)
    }

    private var pureClickPadSurface: some View {
        VStack(spacing: 18) {
            Image(systemName: vm.autoMirrorScreen ? "doc.text.image" : "hand.tap.fill")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)

            Text(vm.windowDisplayTitle)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 24)

            if vm.activeDocumentId != nil {
                Text("Page \(vm.currentPage) of \(vm.totalPages)")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text(vm.readingDirection == .leftToRight
                     ? String(localized: "Left-Click Left: Previous Page  ·  Click Right: Next Page")
                     : String(localized: "Manga Mode · Left-Click Left: Next Page  ·  Click Right: Previous Page"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Right-click anywhere to go back one page; ← → and Space keys also turn pages")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }
}
#endif

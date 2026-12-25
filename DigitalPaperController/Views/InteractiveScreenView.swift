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

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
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

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    private var splitRatio: Double {
        vm.readingDirection == .leftToRight ? 0.36 : 0.64
    }

    private var leftZoneLabel: String {
        vm.readingDirection == .leftToRight ? "◀ 上一页" : "◀ 下一页"
    }

    private var rightZoneLabel: String {
        vm.readingDirection == .leftToRight ? "下一页 ▶" : "上一页 ▶"
    }

    private var isHoveringLeft: Bool {
        guard let hoverX else { return false }
        return hoverX < splitRatio
    }

    private var isHoveringRight: Bool {
        guard let hoverX else { return false }
        return hoverX >= splitRatio
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .underPageBackgroundColor))

                // Screen image or Pure Click-Pad surface
                if vm.autoMirrorScreen, let img = vm.screenImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
                        .padding(12)
                } else {
                    pureClickPadSurface
                        .padding(16)
                }

                // Hover & Click feedback zones
                HStack(spacing: 0) {
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(zoneFillColor(isLeft: true))
                        if isHoveringLeft || vm.clickFlash == .left {
                            Text(leftZoneLabel)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.62), in: Capsule())
                                .padding(.leading, 18)
                        }
                    }
                    .frame(width: max(60, geo.size.width * splitRatio))

                    Rectangle()
                        .fill(Color.primary.opacity(hoverX != nil ? 0.14 : 0.04))
                        .frame(width: 1)

                    ZStack(alignment: .trailing) {
                        Rectangle()
                            .fill(zoneFillColor(isLeft: false))
                        if isHoveringRight || vm.clickFlash == .right {
                            Text(rightZoneLabel)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.62), in: Capsule())
                                .padding(.trailing, 18)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)

                // Loading badge when refreshing screenshot
                if vm.isRefreshingScreen {
                    VStack {
                        HStack {
                            Spacer()
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("同步画面中...")
                                    .font(.caption)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(16)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Subtle bottom-right mouse hint on hover
                if hoverX != nil {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(vm.readingDirection == .leftToRight
                                 ? "左键点左: 上一页 · 点右: 下一页 · 右键任意处: 上一页"
                                 : "日漫模式 · 左键点左: 下一页 · 点右: 上一页 · 右键: 上一页")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule())
                                .padding(16)
                        }
                    }
                    .allowsHitTesting(false)
                }

                // Native mouse/scroll capture overlay on top
                MouseCaptureOverlay(
                    onLeftClickNormalizedX: { normX in
                        vm.handleCanvasLeftClick(normalizedX: normX)
                    },
                    onRightClick: {
                        vm.handleCanvasRightClick()
                    },
                    onHoverNormalizedX: { normX in
                        hoverX = normX
                    },
                    onScrollDeltaY: { dy in
                        vm.handleScrollWheel(deltaY: dy)
                    }
                )
            }
        }
    }

    private func zoneFillColor(isLeft: Bool) -> Color {
        if isLeft {
            if vm.clickFlash == .left {
                return Color.accentColor.opacity(0.22)
            }
            if isHoveringLeft {
                return Color.primary.opacity(0.05)
            }
        } else {
            if vm.clickFlash == .right {
                return Color.accentColor.opacity(0.22)
            }
            if isHoveringRight {
                return Color.primary.opacity(0.05)
            }
        }
        return .clear
    }

    private var pureClickPadSurface: some View {
        VStack(spacing: 18) {
            Image(systemName: vm.autoMirrorScreen ? "doc.text.image" : "hand.tap.fill")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)

            Text(vm.activeDocumentTitle)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 24)

            if vm.activeDocumentId != nil {
                Text("第 \(vm.currentPage) / \(vm.totalPages) 页")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text(vm.readingDirection == .leftToRight
                     ? "鼠标左键点击左侧 36%：上一页  |  点击右侧 64%：下一页"
                     : "日漫模式 · 鼠标左键点击左侧 64%：下一页  |  点击右侧 36%：上一页")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("小技巧：在画面任意位置直接按「鼠标右键」也可随时返回上一页；支持键盘 ← → / 空格 翻页")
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

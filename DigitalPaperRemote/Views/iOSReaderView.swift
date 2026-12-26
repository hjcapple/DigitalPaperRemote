#if os(iOS)
import SwiftUI
import UIKit

public struct iOSReaderView: View {
    @ObservedObject var vm: ControllerViewModel

    @State private var showTOCSheet: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showJumpAlert: Bool = false
    @State private var jumpPageInput: String = ""
    @State private var shareItem: ShareableURLItem?
    @State private var sliderDragPage: Double? = nil

    // Zoom & pan for inspecting mirrored page on iPhone screen
    @State private var zoomScale: CGFloat = 1.0
    @State private var baseZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var basePanOffset: CGSize = .zero

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    private var leftBadgeTitle: String {
        vm.readingDirection == .leftToRight ? String(localized: "Previous") : String(localized: "Next")
    }

    private var rightBadgeTitle: String {
        vm.readingDirection == .leftToRight ? String(localized: "Next") : String(localized: "Previous")
    }

    private var displayedCurrentPage: Int {
        if let dragged = sliderDragPage {
            return min(max(1, Int(dragged.rounded())), max(1, vm.totalPages))
        }
        return vm.currentPage
    }

    public var body: some View {
        VStack(spacing: 0) {
            interactivePageCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            bottomControlBar
        }
        .navigationTitle(vm.windowDisplayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    vm.autoMirrorScreen.toggle()
                } label: {
                    Image(systemName: vm.autoMirrorScreen ? "eye.fill" : "hand.tap.fill")
                }
                .accessibilityLabel(vm.autoMirrorScreen ? String(localized: "Switch to Touchpad Remote") : String(localized: "Switch to Screen Mirror"))

                Button {
                    showTOCSheet = true
                    Task { await vm.loadTOCForActiveDocumentIfNeeded() }
                } label: {
                    Image(systemName: "list.bullet.indent")
                }
                .accessibilityLabel("Table of Contents")

                // Clean single-level menu (zero nested submenus!)
                Menu {
                    Button {
                        Task { await vm.refreshScreenImage() }
                    } label: {
                        Label("Refresh Screen", systemImage: "arrow.clockwise")
                    }
                    .disabled(!vm.isConnected || vm.isRefreshingScreen)

                    Button {
                        Task {
                            if let url = await vm.captureScreenshotPNGTemporaryURL() {
                                shareItem = ShareableURLItem(url: url)
                            }
                        }
                    } label: {
                        Label("Save / Share HD Screenshot...", systemImage: "camera")
                    }
                    .disabled(!vm.isConnected)

                    Divider()

                    Button {
                        vm.readingDirection = (vm.readingDirection == .leftToRight) ? .rightToLeft : .leftToRight
                    } label: {
                        Label(
                            vm.readingDirection == .leftToRight
                                ? String(localized: "Switch to Manga / RTL (Tap Left for Next)")
                                : String(localized: "Switch to Standard Direction (Tap Right for Next)"),
                            systemImage: "arrow.left.arrow.right"
                        )
                    }

                    Divider()

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Label("Reading & Device Settings...", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showTOCSheet) {
            iOSTOCSheetView(vm: vm)
        }
        .sheet(isPresented: $showSettingsSheet) {
            iOSSettingsView(vm: vm, isModalSheet: true)
        }
        .sheet(item: $shareItem) { item in
            iOSActivityShareSheet(items: [item.url])
        }
        .alert("Go to Page", isPresented: $showJumpAlert) {
            TextField("1 ~ \(vm.totalPages)", text: $jumpPageInput)
                .keyboardType(.numberPad)
            Button("Go") {
                if let p = Int(jumpPageInput.trimmingCharacters(in: .whitespaces)) {
                    fireHaptic()
                    vm.jumpToPage(p)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(vm.totalPages) pages total")
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = vm.keepPhoneAwakeInReader
            if vm.autoMirrorScreen && vm.screenImage == nil {
                Task { await vm.refreshScreenImage() }
            }
        }
        .onChange(of: vm.keepPhoneAwakeInReader) { _, newVal in
            UIApplication.shared.isIdleTimerDisabled = newVal
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: vm.currentPage) { _, _ in
            if zoomScale > 1.01 {
                withAnimation(.easeOut(duration: 0.2)) {
                    zoomScale = 1.0
                    baseZoomScale = 1.0
                    panOffset = .zero
                    basePanOffset = .zero
                }
            }
        }
    }

    // MARK: - Interactive Touch Surface

    private var interactivePageCanvas: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: .secondarySystemBackground)

                if vm.autoMirrorScreen, let uiImg = vm.screenImage {
                    Image(uiImage: uiImg)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
                        .padding(10)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                } else {
                    pureRemoteTouchPad
                        .padding(16)
                }

                HStack {
                    edgePill(title: leftBadgeTitle, isLeft: true, isVisible: vm.clickFlash == .left)
                        .padding(.leading, 14)
                    Spacer()
                    edgePill(title: rightBadgeTitle, isLeft: false, isVisible: vm.clickFlash == .right)
                        .padding(.trailing, 14)
                }
                .allowsHitTesting(false)

                if vm.isRefreshingScreen {
                    VStack {
                        HStack {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                                .padding(14)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard vm.autoMirrorScreen, vm.screenImage != nil else { return }
                withAnimation(.spring(duration: 0.25)) {
                    if zoomScale > 1.05 {
                        zoomScale = 1.0
                        baseZoomScale = 1.0
                        panOffset = .zero
                        basePanOffset = .zero
                    } else {
                        zoomScale = 2.0
                        baseZoomScale = 2.0
                    }
                }
            }
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard zoomScale <= 1.05 else { return }
                        guard geo.size.width > 1 else { return }
                        let normX = Double(value.location.x / geo.size.width)
                        fireHaptic()
                        vm.handleCanvasLeftClick(normalizedX: normX)
                    }
            )
            .gesture(
                DragGesture(minimumDistance: 28)
                    .onChanged { value in
                        if zoomScale > 1.05 {
                            panOffset = CGSize(
                                width: basePanOffset.width + value.translation.width,
                                height: basePanOffset.height + value.translation.height
                            )
                        }
                    }
                    .onEnded { value in
                        if zoomScale > 1.05 {
                            basePanOffset = panOffset
                            return
                        }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy) * 1.2, abs(dx) > 42 else { return }
                        fireHaptic()
                        if vm.readingDirection == .leftToRight {
                            if dx < 0 {
                                vm.nextPage()
                            } else {
                                vm.previousPage()
                            }
                        } else {
                            if dx > 0 {
                                vm.nextPage()
                            } else {
                                vm.previousPage()
                            }
                        }
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        guard vm.autoMirrorScreen, vm.screenImage != nil else { return }
                        let next = min(max(1.0, baseZoomScale * value.magnification), 3.5)
                        zoomScale = next
                    }
                    .onEnded { _ in
                        baseZoomScale = zoomScale
                        if zoomScale <= 1.02 {
                            withAnimation(.easeOut(duration: 0.18)) {
                                zoomScale = 1.0
                                baseZoomScale = 1.0
                                panOffset = .zero
                                basePanOffset = .zero
                            }
                        }
                    }
            )
        }
    }

    private var pureRemoteTouchPad: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Color.accentColor)

            Text(vm.windowDisplayTitle)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 20)

            Text("\(displayedCurrentPage) / \(vm.totalPages)")
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)

            if let ms = vm.lastActionLatencyMs {
                Text("Wireless latency \(ms) ms")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer()

            VStack(spacing: 6) {
                Text(vm.readingDirection == .leftToRight
                     ? String(localized: "Tap Left: Previous Page  ·  Tap Right: Next Page")
                     : String(localized: "Manga Mode · Tap Left: Next Page  ·  Tap Right: Previous Page"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Swipe left or right to turn pages; tap the eye icon above to enable screen mirroring")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
        )
    }

    private func edgePill(title: String, isLeft: Bool, isVisible: Bool) -> some View {
        HStack(spacing: 4) {
            if isLeft {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .bold))
            }
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            if !isLeft {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 5, x: 0, y: 2)
        .scaleEffect(isVisible ? 0.96 : 0.9)
        .opacity(isVisible ? 1.0 : 0.0)
        .animation(.easeOut(duration: 0.15), value: isVisible)
    }

    // MARK: - Bottom Page Bar

    private var bottomControlBar: some View {
        VStack(spacing: 10) {
            if vm.totalPages > 1 {
                Slider(
                    value: Binding(
                        get: { sliderDragPage ?? Double(vm.currentPage) },
                        set: { sliderDragPage = $0 }
                    ),
                    in: 1...Double(max(2, vm.totalPages)),
                    step: 1
                ) { editing in
                    if !editing, let dragged = sliderDragPage {
                        let target = Int(dragged.rounded())
                        sliderDragPage = nil
                        fireHaptic()
                        vm.jumpToPage(target)
                    }
                }
                .disabled(!vm.isConnected || vm.activeDocumentId == nil)
            }

            HStack(spacing: 10) {
                Button("-10") {
                    fireHaptic()
                    vm.stepPage(by: -10)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!vm.isConnected || vm.currentPage <= 1)

                Button {
                    fireHaptic()
                    vm.previousPage()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Previous")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(!vm.isConnected)

                Button {
                    jumpPageInput = "\(vm.currentPage)"
                    showJumpAlert = true
                } label: {
                    Text("\(displayedCurrentPage)/\(vm.totalPages)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                Button {
                    fireHaptic()
                    vm.nextPage()
                } label: {
                    HStack(spacing: 4) {
                        Text("Next")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.isConnected)

                Button("+10") {
                    fireHaptic()
                    vm.stepPage(by: 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private func fireHaptic() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }
}

// MARK: - iOS Bottom Sheet: PDF Table of Contents

private struct iOSTOCSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoadingTOC {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading Table of Contents...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if vm.filteredTocItems.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text(vm.tocItems.isEmpty ? String(localized: "No Table of Contents Found") : String(localized: "No Matching Chapters"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let currentId = vm.activeTocItemId
                    List(vm.filteredTocItems, children: \.children) { item in
                        Button {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.impactOccurred()
                            vm.jumpToPage(item.pageNumber)
                            dismiss()
                        } label: {
                            HStack {
                                if item.id == currentId {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 7, height: 7)
                                }
                                Text(item.title)
                                    .font(.subheadline.weight(item.id == currentId ? .semibold : .regular))
                                    .foregroundStyle(item.id == currentId ? Color.accentColor : .primary)
                                    .lineLimit(2)
                                Spacer()
                                Text("p. \(item.pageNumber)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Table of Contents")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $vm.tocSearchQuery, prompt: "Search chapters")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await vm.loadTOCForActiveDocumentIfNeeded(forceReload: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(vm.isLoadingTOC)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif

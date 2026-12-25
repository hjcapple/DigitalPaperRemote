import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Unlocks AppKit's default 250pt `automaticMaximumThickness` cap on `NSSplitViewItem` sidebars
/// so the user can freely drag the book library divider as wide as they want.
private struct SidebarResizeUnlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = SplitUnlockProbeView()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? SplitUnlockProbeView)?.unlockSplitLimits()
    }

    private final class SplitUnlockProbeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                self?.unlockSplitLimits()
            }
        }

        func unlockSplitLimits() {
            guard let rootVC = window?.contentViewController else { return }
            applyToSplitViewControllers(in: rootVC)
        }

        private func applyToSplitViewControllers(in vc: NSViewController) {
            if let splitVC = vc as? NSSplitViewController, splitVC.splitViewItems.count >= 2 {
                let sidebar = splitVC.splitViewItems[0]
                let detail = splitVC.splitViewItems[1]
                sidebar.minimumThickness = 210
                sidebar.maximumThickness = 1800
                sidebar.automaticMaximumThickness = 1800
                detail.minimumThickness = 340
            }
            for child in vc.children {
                applyToSplitViewControllers(in: child)
            }
        }
    }
}

public struct MainWindowView: View {
    @ObservedObject var vm: ControllerViewModel
    let onToggleMiniRemote: () -> Void

    @State private var jumpPageInput: String = "1"
    @FocusState private var isPageInputFocused: Bool
    @State private var entryPendingDeletion: DPTEntry?

    public init(vm: ControllerViewModel, onToggleMiniRemote: @escaping () -> Void) {
        self.vm = vm
        self.onToggleMiniRemote = onToggleMiniRemote
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 210, ideal: 320, max: 1800)
                .background(SidebarResizeUnlocker().frame(width: 0, height: 0))
        } detail: {
            VStack(spacing: 0) {
                InteractiveScreenView(vm: vm)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                Divider()
                bottomControlBar
            }
            .navigationTitle(vm.windowDisplayTitle)
            .navigationSubtitle(vm.windowDisplaySubtitle)
            .toolbar {
                detailToolbarContent
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
        }
        .onChange(of: vm.focusPageJumpTrigger) { _, _ in
            jumpPageInput = ""
            isPageInputFocused = true
        }
        .sheet(isPresented: $vm.showPairingSheet) {
            PairingSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showWifiSheet) {
            WifiSetupSheetView(vm: vm)
        }
        .confirmationDialog(
            "确定要从电子纸删除此文档吗？",
            isPresented: Binding(
                get: { entryPendingDeletion != nil },
                set: { if !$0 { entryPendingDeletion = nil } }
            ),
            presenting: entryPendingDeletion
        ) { entry in
            Button("从设备删除《\(entry.entryName)》", role: .destructive) {
                Task { await vm.deleteDocumentFromDevice(entry) }
                entryPendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                entryPendingDeletion = nil
            }
        }
    }

    // MARK: - Unified macOS Window Toolbar

    @ToolbarContentBuilder
    private var detailToolbarContent: some ToolbarContent {
        if vm.viewingPanes.count > 1 {
            ToolbarItem(placement: .principal) {
                Picker("分屏目标", selection: Binding(
                    get: { vm.selectedPaneIndex },
                    set: { vm.selectViewingPane(at: $0) }
                )) {
                    ForEach(Array(vm.viewingPanes.enumerated()), id: \.offset) { idx, pane in
                        Text(pane.position == "right" ? "右侧文档" : "左侧文档").tag(idx)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .help("电子纸当前处于双文档分屏模式，选择鼠标翻页要控制哪一侧")
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                vm.promptAndUploadPDF()
            } label: {
                Label("导入 PDF", systemImage: "plus.rectangle.on.folder")
            }
            .disabled(!vm.isConnected || vm.isBusyDocumentOp)
            .help("上传 Mac 上的 PDF 到电子纸并立即打开 (⌘O)")

            Toggle(isOn: $vm.autoMirrorScreen) {
                Label(
                    vm.autoMirrorScreen ? "同步画面" : "纯触控板",
                    systemImage: vm.autoMirrorScreen ? "eye.fill" : "hand.tap.fill"
                )
            }
            .help("开启：翻页后自动同步电子纸画面到 Mac；关闭：纯触控板极速模式（不传图片，适合直接看电子纸实体屏）")

            Button {
                Task { await vm.refreshScreenImage() }
            } label: {
                Label("刷新画面", systemImage: "arrow.clockwise")
            }
            .disabled(!vm.isConnected || vm.isRefreshingScreen)
            .help("立即刷新一次电子纸屏幕画面 (⌘R)")

            Button {
                vm.saveHighResScreenshotPNG()
            } label: {
                Label("保存截图", systemImage: "camera")
            }
            .disabled(!vm.isConnected)
            .help("保存 1650×2200 无损 PNG 截图到 Mac (⇧⌘S)")

            Button {
                onToggleMiniRemote()
            } label: {
                Label("迷你悬浮窗", systemImage: "pip.enter")
            }
            .help("打开置顶迷你翻页悬浮窗，边写笔记边点鼠标翻页且不抢键盘焦点 (⇧⌘M)")

            Menu {
                Section("电子纸快捷控制") {
                    Picker("自动休眠时间", selection: Binding(
                        get: { vm.standbyTimeout },
                        set: { newVal in
                            Task { await vm.updateStandbyTimeout(newVal) }
                        }
                    )) {
                        ForEach(DPTStandbyTimeout.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        vm.showWifiSheet = true
                    } label: {
                        Label("电子纸 Wi-Fi 无线网络配置...", systemImage: "wifi")
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        Task { await vm.syncDeviceClockAndInitFlag() }
                    } label: {
                        Label("同步系统时间与激活状态", systemImage: "clock.arrow.2.circlepath")
                    }
                    .disabled(!vm.isConnected)
                }

                Section("独立配对与密钥备份") {
                    Button {
                        Task { await vm.openPairingWizard() }
                    } label: {
                        Label("配对新设备 / 重新配对...", systemImage: "link.badge.plus")
                    }

                    Button {
                        vm.exportKeyBackup()
                    } label: {
                        Label("导出配对密钥备份 (.dptkey)...", systemImage: "square.and.arrow.down")
                    }

                    Button {
                        vm.importKeyBackup()
                    } label: {
                        Label("导入配对密钥备份...", systemImage: "key.fill")
                    }
                }
            } label: {
                Label("设备工具", systemImage: "slider.horizontal.3")
            }
            .help("电子纸休眠、Wi-Fi、独立配对与密钥备份")

            SettingsLink {
                Label("设置", systemImage: "gearshape")
            }
            .help("打开偏好设置 (⌘,)")
        }
    }

    // MARK: - Left Sidebar (Mac-Native Book Library)

    private var sidebarView: some View {
        VStack(spacing: 0) {
            // Compact search + sort + refresh header
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索书库 (\(vm.filteredDocuments.count))", text: $vm.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !vm.searchQuery.isEmpty {
                        Button {
                            vm.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))

                Menu {
                    Picker("排序方式", selection: $vm.librarySortOrder) {
                        ForEach(ControllerViewModel.LibrarySortOrder.allCases) { order in
                            Text(order.label).tag(order)
                        }
                    }
                    Divider()
                    Button("刷新书库列表") {
                        Task { await vm.refreshDocumentList() }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 22)
                .help("书库排序与刷新")

                Button {
                    vm.promptAndUploadPDF()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(!vm.isConnected || vm.isBusyDocumentOp)
                .help("上传 PDF 并立即在电子纸打开 (⌘O)")
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 8)

            Divider()

            if vm.filteredDocuments.isEmpty {
                emptyLibraryPlaceholder
            } else {
                List(selection: $vm.selectedSidebarEntryId) {
                    ForEach(vm.filteredDocuments) { doc in
                        BookLibraryRow(
                            doc: doc,
                            isCurrentOnDevice: doc.entryId == vm.activeDocumentId,
                            onOpenAtLastPage: {
                                Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                            }
                        )
                        .tag(doc.entryId)
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: String.self) { selectedIds in
                    if let firstId = selectedIds.first,
                       let doc = vm.entries.first(where: { $0.entryId == firstId }) {
                        Button("在电子纸打开（继续第 \(doc.currentPageInt) 页）") {
                            Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                        }
                        if doc.currentPageInt > 1 {
                            Button("从第 1 页重新打开") {
                                Task { await vm.openEntryOnDevice(doc, atLastPage: false) }
                            }
                        }
                        Divider()
                        Button("导出 PDF 到 Mac（含手写批注）...") {
                            vm.exportDocumentToMac(doc)
                        }
                        Divider()
                        Button("从电子纸删除...", role: .destructive) {
                            entryPendingDeletion = doc
                        }
                    }
                } primaryAction: { selectedIds in
                    // Native Mac double-click or Return key on selected book
                    if let firstId = selectedIds.first,
                       let doc = vm.entries.first(where: { $0.entryId == firstId }) {
                        Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                    }
                }
            }

            Divider()
            deviceFooterSummary
        }
    }

    private var emptyLibraryPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text(vm.isConnected ? "没有匹配的 PDF 文档" : "尚未连接到索尼电子纸")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)

            if !vm.isConnected {
                HStack(spacing: 8) {
                    Button("配对设备...") {
                        Task { await vm.openPairingWizard() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("导入密钥...") {
                        vm.importKeyBackup()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Text("将 Mac 上的 PDF 拖入窗口即可上传并自动翻开")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var deviceFooterSummary: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(connectionDotColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(connectionTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)

                if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
                    Text("剩余 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(vm.statusBanner)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if case .needsPairing = vm.connectionState {
                Button("配对") {
                    Task { await vm.openPairingWizard() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            } else if !vm.isConnected {
                Button("重连") {
                    Task { await vm.connectAutomatically() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Button {
                    Task { await vm.connectAutomatically() }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("重新扫描并连接电子纸")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Bottom Page Transport Bar (Clean Preview Style)

    private var bottomControlBar: some View {
        VStack(spacing: 6) {
            if vm.totalPages > 1 {
                Slider(
                    value: Binding(
                        get: { Double(vm.currentPage) },
                        set: { newVal in
                            vm.currentPage = Int(newVal.rounded())
                        }
                    ),
                    in: 1...Double(max(2, vm.totalPages)),
                    step: 1
                ) { editing in
                    if !editing {
                        vm.jumpToPage(vm.currentPage)
                    }
                }
                .controlSize(.small)
                .disabled(!vm.isConnected || vm.activeDocumentId == nil)
                .padding(.horizontal, 4)
            }

            HStack(spacing: 10) {
                // Left: Compact 1-click reading direction toggle
                Button {
                    vm.readingDirection = (vm.readingDirection == .leftToRight) ? .rightToLeft : .leftToRight
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.readingDirection == .leftToRight ? "arrow.right.square" : "arrow.left.square.fill")
                        Text(vm.readingDirection == .leftToRight ? "常规翻页" : "日漫翻页")
                            .font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("点击切换翻页方向：常规（点右下一页） / 日漫古籍（点左下一页）")

                if vm.pageStep > 1 {
                    Text("每次 \(vm.pageStep) 页")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer()

                // Center: Symmetrical page navigation controls
                HStack(spacing: 6) {
                    Button {
                        vm.firstPage()
                    } label: {
                        Image(systemName: "backward.end.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!vm.isConnected || vm.currentPage <= 1)
                    .help("第一页 (Home)")

                    Button("-10") {
                        vm.stepPage(by: -10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!vm.isConnected || vm.currentPage <= 1)
                    .help("向前翻 10 页 (⇧⌘[)")

                    Button {
                        vm.previousPage()
                    } label: {
                        Label("上一页", systemImage: "chevron.left")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!vm.isConnected)
                    .help("上一页 (← / Shift+Space / 画面右键)")

                    HStack(spacing: 4) {
                        TextField("", text: $jumpPageInput)
                            .focused($isPageInputFocused)
                            .frame(width: 50)
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .monospacedDigit()
                            .onAppear {
                                jumpPageInput = "\(vm.currentPage)"
                            }
                            .onChange(of: vm.currentPage) { _, newPage in
                                if !isPageInputFocused {
                                    jumpPageInput = "\(newPage)"
                                }
                            }
                            .onChange(of: isPageInputFocused) { _, focused in
                                if !focused {
                                    jumpPageInput = "\(vm.currentPage)"
                                }
                            }
                            .onSubmit {
                                if let target = Int(jumpPageInput.trimmingCharacters(in: .whitespaces)) {
                                    vm.jumpToPage(target)
                                } else {
                                    jumpPageInput = "\(vm.currentPage)"
                                }
                                isPageInputFocused = false
                                NSApp.keyWindow?.makeFirstResponder(nil)
                            }
                            .help("输入页码按回车直接跳转 (⌘G)")

                        Text("/ \(vm.totalPages)")
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)

                    Button {
                        vm.nextPage()
                    } label: {
                        HStack(spacing: 4) {
                            Text("下一页")
                            Image(systemName: "chevron.right")
                        }
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!vm.isConnected)
                    .help("下一页 (→ / Space / 点击右侧画面)")

                    Button("+10") {
                        vm.stepPage(by: 10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)
                    .help("向后翻 10 页 (⇧⌘])")

                    Button {
                        vm.lastPage()
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)
                    .help("最后一页 (End)")
                }

                Spacer()

                // Right: concise status / scroll indicator
                HStack(spacing: 6) {
                    if vm.scrollWheelTurnsPage {
                        Image(systemName: "computermouse.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("已开启滚轮翻页")
                    }
                    Text(vm.activeDocumentId != nil ? "\(Int((Double(vm.currentPage) / Double(max(1, vm.totalPages))) * 100))%" : "--")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Helpers

    private var connectionDotColor: Color {
        switch vm.connectionState {
        case .connected: return .green
        case .connecting, .needsPairing: return .orange
        case .disconnected, .failed: return .red
        }
    }

    private var connectionTitle: String {
        switch vm.connectionState {
        case .connected(let ep):
            var str = "\(vm.deviceModelName) · \(ep.transport.rawValue)"
            if let bat = vm.battery, let lvl = bat.levelInt {
                str += " · \(lvl)%\(bat.isCharging ? "⚡" : "")"
            }
            return str
        case .connecting:
            return "正在连接..."
        case .needsPairing:
            return "待配对 (\(vm.deviceModelName))"
        case .disconnected:
            return "未连接"
        case .failed:
            return "未检测到连接"
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let u = item as? URL {
                    url = u
                } else {
                    url = nil
                }
                if let url, url.pathExtension.lowercased() == "pdf" {
                    Task { @MainActor in
                        await vm.uploadAndOpenPDFs(urls: [url])
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Mac-Native Sidebar Row (Clean Layout + Hover Quick Action)

private struct BookLibraryRow: View {
    let doc: DPTEntry
    let isCurrentOnDevice: Bool
    let onOpenAtLastPage: () -> Void

    @State private var isHovered: Bool = false

    private var cleanDisplayName: String {
        var name = doc.entryName
        while name.lowercased().hasSuffix(".pdf.pdf") {
            name = String(name.dropLast(4))
        }
        return name
    }

    private var readingProgress: Double {
        guard doc.totalPageInt > 0 else { return 0 }
        return min(1.0, max(0.0, Double(doc.currentPageInt) / Double(doc.totalPageInt)))
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: isCurrentOnDevice ? "book.pages.fill" : "doc.richtext")
                .font(.system(size: 15, weight: isCurrentOnDevice ? .semibold : .regular))
                .foregroundStyle(isCurrentOnDevice ? Color.accentColor : .secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(cleanDisplayName)
                        .font(.system(size: 13, weight: isCurrentOnDevice ? .semibold : .regular))
                        .lineLimit(2)
                        .help(doc.entryPath)

                    if isCurrentOnDevice {
                        Text("阅读中")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    ProgressView(value: readingProgress)
                        .progressViewStyle(.linear)
                        .frame(width: 44)
                        .controlSize(.mini)

                    Text("\(doc.currentPageInt) / \(doc.totalPageInt) 页")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.quaternary)

                    Text(ByteCountFormatter.string(fromByteCount: doc.fileSizeBytes, countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            if isHovered && !isCurrentOnDevice {
                Button("打开") {
                    onOpenAtLastPage()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("在电子纸上打开此书（双击条目或右键菜单同样可操作）")
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

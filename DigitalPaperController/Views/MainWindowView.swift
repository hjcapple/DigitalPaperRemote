import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @ObservedObject var vm: ControllerViewModel
    let onToggleMiniRemote: () -> Void

    @State private var jumpPageInput: String = "1"
    @FocusState private var isPageInputFocused: Bool
    @State private var showSettingsPopover: Bool = false
    @State private var entryPendingDeletion: DPTEntry?

    public init(vm: ControllerViewModel, onToggleMiniRemote: @escaping () -> Void) {
        self.vm = vm
        self.onToggleMiniRemote = onToggleMiniRemote
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 250, ideal: 295, max: 380)
        } detail: {
            VStack(spacing: 0) {
                topHeaderBar
                Divider()
                InteractiveScreenView(vm: vm)
                    .padding(12)
                Divider()
                bottomControlBar
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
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

    // MARK: - Left Sidebar (Document Library & Upload)

    private var sidebarView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("设备书库 (\(vm.filteredDocuments.count))", systemImage: "books.vertical.fill")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await vm.refreshDocumentList() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新电子纸文档列表")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索书名或路径...", text: $vm.searchQuery)
                    .textFieldStyle(.plain)
                if !vm.searchQuery.isEmpty {
                    Button {
                        vm.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(7)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Button {
                vm.promptAndUploadPDF()
            } label: {
                Label("上传 PDF 并立即在电子纸打开", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(!vm.isConnected || vm.isBusyDocumentOp)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Divider()

            if vm.filteredDocuments.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text(vm.isConnected ? "未找到匹配的 PDF 文档" : "连接或配对设备后将显示电子纸书库")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    if !vm.isConnected {
                        HStack(spacing: 8) {
                            Button("配对新设备...") {
                                Task { await vm.openPairingWizard() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("导入密钥备份...") {
                                vm.importKeyBackup()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Text("支持将 Mac 上的 PDF 直接拖入窗口上传并打开")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                    Spacer()
                }
            } else {
                List(vm.filteredDocuments) { doc in
                    documentRow(doc)
                }
                .listStyle(.inset)
            }

            Divider()
            deviceFooterSummary
        }
    }

    private func documentRow(_ doc: DPTEntry) -> some View {
        let isCurrent = (doc.entryId == vm.activeDocumentId)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isCurrent ? "book.fill" : "doc.text")
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(doc.entryName)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text("第 \(doc.currentPageInt)/\(doc.totalPageInt) 页")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: Capsule())

                        Text(ByteCountFormatter.string(fromByteCount: doc.fileSizeBytes, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                } label: {
                    Text(isCurrent ? "正在阅读" : "在电子纸打开")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(isCurrent ? .accentColor : nil)

                if doc.currentPageInt > 1 {
                    Button("从第1页打开") {
                        Task { await vm.openEntryOnDevice(doc, atLastPage: false) }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Menu {
                    Button("在电子纸打开（上次阅读页 \(doc.currentPageInt)）") {
                        Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                    }
                    Button("从第 1 页重新打开") {
                        Task { await vm.openEntryOnDevice(doc, atLastPage: false) }
                    }
                    Divider()
                    Button("导出 PDF 到 Mac（含手写笔记）...") {
                        vm.exportDocumentToMac(doc)
                    }
                    Divider()
                    Button("从电子纸删除...", role: .destructive) {
                        entryPendingDeletion = doc
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 22)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
        }
    }

    private var deviceFooterSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle()
                    .fill(connectionDotColor)
                    .frame(width: 9, height: 9)
                Text(connectionTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if case .needsPairing = vm.connectionState {
                    Button("立即配对") {
                        Task { await vm.openPairingWizard() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                } else {
                    Button("重连") {
                        Task { await vm.connectAutomatically() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            HStack(spacing: 12) {
                if let bat = vm.battery, let lvl = bat.levelInt {
                    Label(
                        "\(lvl)%\(bat.isCharging ? " 充电中" : "")",
                        systemImage: bat.isCharging ? "battery.100.bolt" : "battery.75"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
                    Text("可用 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(vm.activeDocumentTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if vm.viewingPanes.count > 1 {
                        Picker("分屏控制", selection: Binding(
                            get: { vm.selectedPaneIndex },
                            set: { vm.selectViewingPane(at: $0) }
                        )) {
                            ForEach(Array(vm.viewingPanes.enumerated()), id: \.offset) { idx, pane in
                                Text(pane.position == "right" ? "右侧文档" : "左侧文档").tag(idx)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                    }
                }

                Text(vm.statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Toggle(isOn: $vm.autoMirrorScreen) {
                Label("同步画面", systemImage: vm.autoMirrorScreen ? "eye.fill" : "bolt.fill")
            }
            .toggleStyle(.button)
            .help("开启：翻页后自动刷新电子纸画面到 Mac；关闭：纯触控板极速模式（不传图片，适合眼睛直接看电子纸实体屏）")

            Button {
                Task { await vm.refreshScreenImage() }
            } label: {
                Label("刷新画面", systemImage: "arrow.triangle.2.circlepath.camera")
            }
            .disabled(!vm.isConnected || vm.isRefreshingScreen)
            .help("立即拉取一次当前电子纸屏幕画面")

            Button {
                vm.saveHighResScreenshotPNG()
            } label: {
                Label("保存高清截图", systemImage: "camera.aperture")
            }
            .disabled(!vm.isConnected)
            .help("保存 1650×2200 无损 PNG 截图到 Mac")

            Button {
                vm.showWifiSheet = true
            } label: {
                Label("Wi-Fi", systemImage: "wifi")
            }
            .disabled(!vm.isConnected)
            .help("免触屏管理电子纸的 Wi-Fi 开关与无线热点配置")

            Button {
                onToggleMiniRemote()
            } label: {
                Label("迷你悬浮窗", systemImage: "pip.enter")
            }
            .help("打开置顶悬浮小遥控器（点击翻页时不会抢走笔记/编辑器窗口焦点！）")

            Button {
                showSettingsPopover.toggle()
            } label: {
                Image(systemName: "gearshape.fill")
            }
            .popover(isPresented: $showSettingsPopover, arrowEdge: .bottom) {
                settingsPopoverContent
            }
            .help("独立配对、密钥备份、防休眠与阅读设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Bottom Page Navigation Bar

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            if vm.totalPages > 1 {
                HStack(spacing: 10) {
                    Text("1")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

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
                    .disabled(!vm.isConnected || vm.activeDocumentId == nil)

                    Text("\(vm.totalPages)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 10) {
                Button("⏮ 首页") { vm.firstPage() }
                    .disabled(!vm.isConnected || vm.currentPage <= 1)

                Button("-10页") { vm.stepPage(by: -10) }
                    .disabled(!vm.isConnected || vm.currentPage <= 1)

                Button {
                    vm.previousPage()
                } label: {
                    Label("上一页", systemImage: "chevron.left")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!vm.isConnected)

                HStack(spacing: 4) {
                    TextField("", text: $jumpPageInput)
                        .focused($isPageInputFocused)
                        .frame(width: 54)
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .onAppear {
                            jumpPageInput = "\(vm.currentPage)"
                        }
                        .onChange(of: vm.currentPage) { newPage in
                            if !isPageInputFocused {
                                jumpPageInput = "\(newPage)"
                            }
                        }
                        .onChange(of: isPageInputFocused) { focused in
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

                    Text("/ \(vm.totalPages) 页")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)

                Button {
                    vm.nextPage()
                } label: {
                    Label("下一页", systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!vm.isConnected)

                Button("+10页") { vm.stepPage(by: 10) }
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)

                Button("末页 ⏭") { vm.lastPage() }
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)

                Spacer()

                Picker("阅读方向", selection: $vm.readingDirection) {
                    ForEach(ReadingDirection.allCases) { dir in
                        Text(dir.label).tag(dir)
                    }
                }
                .labelsHidden()
                .frame(width: 175)
                .help("切换普通书籍（点右下一页）或日漫竖排（点左下一页）")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Settings Popover

    private var settingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("独立控制与坏屏救急设置")
                .font(.headline)

            GroupBox("独立配对与密钥备份（无需官方 App）") {
                VStack(alignment: .leading, spacing: 8) {
                    if let cred = vm.activeCredentialInfo {
                        HStack(spacing: 6) {
                            Image(systemName: cred.isStandaloneStore ? "lock.shield.fill" : "key.fill")
                                .foregroundStyle(.green)
                            Text(cred.isStandaloneStore ? "当前使用本应用独立密钥库（可安全卸载官方 App）" : "当前使用外部密钥目录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("配对新设备 / 重新配对...") {
                            showSettingsPopover = false
                            Task { await vm.openPairingWizard() }
                        }
                        .controlSize(.small)

                        Button("导出密钥备份 (.dptkey)...") {
                            showSettingsPopover = false
                            vm.exportKeyBackup()
                        }
                        .controlSize(.small)

                        Button("导入密钥备份...") {
                            showSettingsPopover = false
                            vm.importKeyBackup()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(6)
            }

            GroupBox("鼠标与翻页方式") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("点击方向：", selection: $vm.readingDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }

                    Picker("每次翻页步长：", selection: $vm.pageStep) {
                        Text("单页 (每次 1 页)").tag(1)
                        Text("双页跨页 (每次 2 页)").tag(2)
                        Text("快翻 (每次 5 页)").tag(5)
                    }

                    Toggle("允许鼠标滚轮 / 触控板双指上下滑动翻页", isOn: $vm.scrollWheelTurnsPage)
                }
                .padding(6)
            }

            GroupBox("电子纸系统管理（免触屏设置）") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("设备自动休眠：", selection: Binding(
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

                    HStack(spacing: 8) {
                        Button("配置电子纸 Wi-Fi...") {
                            showSettingsPopover = false
                            vm.showWifiSheet = true
                        }
                        .disabled(!vm.isConnected)
                        .controlSize(.small)

                        Button("同步时间与初始化标记") {
                            Task { await vm.syncDeviceClockAndInitFlag() }
                        }
                        .disabled(!vm.isConnected)
                        .controlSize(.small)

                        Spacer()

                        if !vm.firmwareVersion.isEmpty {
                            Text("固件 \(vm.firmwareVersion)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox("无线连接地址") {
                HStack {
                    Text("Wi-Fi 主机：")
                        .font(.caption)
                    TextField("digitalpaper.local 或 IP", text: $vm.wifiHostFallback)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(6)
            }
        }
        .padding(16)
        .frame(width: 420)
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
            return "\(vm.deviceModelName) · \(ep.transport.rawValue)"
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

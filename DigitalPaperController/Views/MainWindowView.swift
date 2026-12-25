#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Unlocks AppKit's default 250pt `automaticMaximumThickness` cap on `NSSplitViewItem` sidebars
/// so the user can freely drag the book library divider as wide as they want.
private struct SidebarResizeUnlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SplitUnlockProbeView()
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
                sidebar.minimumThickness = 220
                sidebar.maximumThickness = 1800
                sidebar.automaticMaximumThickness = 1800
                detail.minimumThickness = 340
                if splitVC.splitViewItems.count >= 3 {
                    let inspector = splitVC.splitViewItems[2]
                    inspector.minimumThickness = 210
                    inspector.maximumThickness = 600
                    inspector.automaticMaximumThickness = 600
                }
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

    // Folder & Rename Dialog State
    @State private var entryPendingDeletion: DPTEntry?
    @State private var showNewFolderAlert: Bool = false
    @State private var newFolderParentId: String? = nil
    @State private var newFolderNameInput: String = ""
    @State private var entryPendingRename: DPTEntry?
    @State private var renameInput: String = ""

    public init(vm: ControllerViewModel, onToggleMiniRemote: @escaping () -> Void) {
        self.vm = vm
        self.onToggleMiniRemote = onToggleMiniRemote
    }

    public var body: some View {
        NavigationSplitView {
            sidebarContainer
                .navigationSplitViewColumnWidth(min: 220, ideal: 330, max: 1800)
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
            .inspector(isPresented: $vm.showTOCInspector) {
                tocInspectorContent
                    .inspectorColumnWidth(min: 220, ideal: 280, max: 540)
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
        // Delete Entry Confirmation
        .confirmationDialog(
            entryPendingDeletion?.isFolder == true
                ? "确定要删除此文件夹及其内部所有文件吗？"
                : "确定要从电子纸删除此文档吗？",
            isPresented: Binding(
                get: { entryPendingDeletion != nil },
                set: { if !$0 { entryPendingDeletion = nil } }
            ),
            presenting: entryPendingDeletion
        ) { entry in
            Button(
                entry.isFolder ? "删除文件夹「\(entry.entryName)」" : "从设备删除《\(entry.entryName)》",
                role: .destructive
            ) {
                Task { await vm.deleteEntryFromDevice(entry) }
                entryPendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                entryPendingDeletion = nil
            }
        }
        // Remote Power Action Confirmation
        .alert(
            vm.pendingPowerAction?.title ?? "电源控制",
            isPresented: Binding(
                get: { vm.pendingPowerAction != nil },
                set: { if !$0 { vm.pendingPowerAction = nil } }
            ),
            presenting: vm.pendingPowerAction
        ) { action in
            Button(action.title, role: action == .shutdown ? .destructive : nil) {
                Task { await vm.performPowerAction(action) }
                vm.pendingPowerAction = nil
            }
            Button("取消", role: .cancel) {
                vm.pendingPowerAction = nil
            }
        } message: { action in
            Text(action.confirmationMessage)
        }
        // New Folder Prompt Alert
        .alert("新建文件夹", isPresented: $showNewFolderAlert) {
            TextField("文件夹名称", text: $newFolderNameInput)
            Button("创建") {
                let name = newFolderNameInput
                let parent = newFolderParentId
                newFolderNameInput = ""
                newFolderParentId = nil
                Task { await vm.createNewFolder(name: name, inParentId: parent) }
            }
            Button("取消", role: .cancel) {
                newFolderNameInput = ""
                newFolderParentId = nil
            }
        } message: {
            Text("将在电子纸中创建新的分类文件夹")
        }
        // Rename Entry Prompt Alert
        .alert(
            entryPendingRename?.isFolder == true ? "重命名文件夹" : "重命名文档",
            isPresented: Binding(
                get: { entryPendingRename != nil },
                set: { if !$0 { entryPendingRename = nil } }
            ),
            presenting: entryPendingRename
        ) { entry in
            TextField("新名称", text: $renameInput)
            Button("保存") {
                let targetName = renameInput
                entryPendingRename = nil
                Task { await vm.renameEntry(entry, to: targetName) }
            }
            Button("取消", role: .cancel) {
                entryPendingRename = nil
            }
        } message: { entry in
            Text("原名称：\(entry.entryName)")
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
                Section("显示与连接维护") {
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

                Section("远程电源控制（免触屏）") {
                    Button {
                        vm.pendingPowerAction = .sleep
                    } label: {
                        Label("立即休眠电子纸...", systemImage: "moon.zzz")
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        vm.pendingPowerAction = .reboot
                    } label: {
                        Label("重启电子纸...", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                    .disabled(!vm.isConnected)

                    Button(role: .destructive) {
                        vm.pendingPowerAction = .shutdown
                    } label: {
                        Label("彻底关闭电子纸电源...", systemImage: "power")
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
                Label("设备控制", systemImage: "slider.horizontal.3")
            }
            .help("远程休眠/重启/关机、自动休眠时间、Wi-Fi 与配对管理")

            SettingsLink {
                Label("设置", systemImage: "gearshape")
            }
            .help("打开偏好设置 (⌘,)")

            Toggle(isOn: $vm.showTOCInspector) {
                Label("目录", systemImage: "list.bullet.indent")
            }
            .help("在阅读区右侧展开/收起当前书籍的章节目录 (⌘T)")
        }
    }

    // MARK: - Left Sidebar (Dedicated Book Library & Folder Management)

    private var sidebarContainer: some View {
        VStack(spacing: 0) {
            librarySidebarContent
            Divider()
            deviceFooterSummary
        }
    }

    private var librarySidebarContent: some View {
        VStack(spacing: 0) {
            // Search + Sort + New Folder + Upload bar
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索书名或文件夹...", text: $vm.searchQuery)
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
                    Picker("浏览方式", selection: $vm.libraryScope) {
                        ForEach(ControllerViewModel.LibraryScope.allCases) { sc in
                            Text(sc.label).tag(sc)
                        }
                    }
                    Divider()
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
                .help("切换「全部书籍 / 文件夹浏览」及排序方式")

                Button {
                    newFolderParentId = (vm.libraryScope == .folders) ? vm.currentFolderId : "root"
                    newFolderNameInput = ""
                    showNewFolderAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!vm.isConnected || vm.isBusyDocumentOp)
                .help("在电子纸上新建分类文件夹")

                Button {
                    vm.promptAndUploadPDF()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(!vm.isConnected || vm.isBusyDocumentOp)
                .help("导入 PDF 到当前文件夹并打开 (⌘O)")
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Scope switcher & Folder breadcrumb bar
            folderScopeAndBreadcrumbBar
                .padding(.horizontal, 10)
                .padding(.bottom, 6)

            Divider()

            let folders = vm.subfoldersInCurrentFolder
            let docs = vm.filteredDocuments

            if folders.isEmpty && docs.isEmpty {
                emptyLibraryPlaceholder
            } else {
                List(selection: $vm.selectedSidebarEntryId) {
                    if !folders.isEmpty {
                        Section(vm.searchQuery.isEmpty ? "文件夹" : "匹配的文件夹") {
                            ForEach(folders) { folder in
                                FolderLibraryRow(
                                    folder: folder,
                                    itemCount: vm.childCount(inFolder: folder.entryId),
                                    onEnter: { vm.enterFolder(folder.entryId) }
                                )
                                .tag(folder.entryId)
                                .contextMenu {
                                    folderContextMenu(for: folder)
                                }
                            }
                        }
                    }

                    Section(folders.isEmpty ? "" : (vm.searchQuery.isEmpty ? "文档 (\(docs.count))" : "匹配的文档 (\(docs.count))")) {
                        ForEach(docs) { doc in
                            BookLibraryRow(
                                doc: doc,
                                isCurrentOnDevice: doc.entryId == vm.activeDocumentId,
                                showFolderBadge: vm.libraryScope == .allBooks,
                                onOpenAtLastPage: {
                                    Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
                                }
                            )
                            .tag(doc.entryId)
                            .contextMenu {
                                documentContextMenu(for: doc)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: String.self) { selectedIds in
                    if let firstId = selectedIds.first,
                       let entry = vm.entries.first(where: { $0.entryId == firstId }) {
                        if entry.isFolder {
                            folderContextMenu(for: entry)
                        } else {
                            documentContextMenu(for: entry)
                        }
                    }
                } primaryAction: { selectedIds in
                    if let firstId = selectedIds.first,
                       let entry = vm.entries.first(where: { $0.entryId == firstId }) {
                        if entry.isFolder {
                            vm.enterFolder(entry.entryId)
                        } else {
                            Task { await vm.openEntryOnDevice(entry, atLastPage: true) }
                        }
                    }
                }
            }
        }
    }

    private var folderScopeAndBreadcrumbBar: some View {
        HStack(spacing: 6) {
            Button {
                vm.libraryScope = (vm.libraryScope == .allBooks) ? .folders : .allBooks
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: vm.libraryScope == .folders ? "folder.fill" : "square.grid.2x2")
                        .font(.system(size: 11))
                    Text(vm.libraryScope == .folders ? "文件夹视图" : "全部书籍")
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    vm.libraryScope == .folders ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help("点击切换「平铺全部书籍」与「按文件夹层级管理」")

            if vm.libraryScope == .folders {
                if vm.currentFolderId != "root" {
                    Button {
                        vm.navigateUpFolder()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.borderless)
                    .help("返回上一级文件夹")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        let crumbs = vm.currentFolderBreadcrumbs
                        ForEach(Array(crumbs.enumerated()), id: \.element.id) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.tertiary)
                            }
                            Button(crumb.name) {
                                vm.enterFolder(crumb.id)
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(idx == crumbs.count - 1 ? .semibold : .regular))
                            .foregroundStyle(idx == crumbs.count - 1 ? .primary : .secondary)
                        }
                    }
                }
            } else {
                Spacer()
                Text("共 \(vm.filteredDocuments.count) 本")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func documentContextMenu(for doc: DPTEntry) -> some View {
        Button("在电子纸打开（继续第 \(doc.currentPageInt) 页）") {
            Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
        }
        if doc.currentPageInt > 1 {
            Button("从第 1 页重新打开") {
                Task { await vm.openEntryOnDevice(doc, atLastPage: false) }
            }
        }
        Divider()
        Button("重命名文档...") {
            renameInput = (doc.entryName as NSString).deletingPathExtension
            entryPendingRename = doc
        }
        Menu("移动到文件夹") {
            ForEach(vm.validMoveTargets(for: doc), id: \.id) { target in
                Button(target.title) {
                    Task { await vm.moveEntry(doc, toParentFolderId: target.id) }
                }
            }
            Divider()
            Button("新建文件夹...") {
                newFolderParentId = doc.parentFolderId ?? "root"
                newFolderNameInput = ""
                showNewFolderAlert = true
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

    @ViewBuilder
    private func folderContextMenu(for folder: DPTEntry) -> some View {
        Button("打开文件夹") {
            vm.enterFolder(folder.entryId)
        }
        Button("在此文件夹内新建子文件夹...") {
            newFolderParentId = folder.entryId
            newFolderNameInput = ""
            showNewFolderAlert = true
        }
        Divider()
        Button("重命名文件夹...") {
            renameInput = folder.entryName
            entryPendingRename = folder
        }
        let targets = vm.validMoveTargets(for: folder)
        if !targets.isEmpty {
            Menu("移动文件夹到") {
                ForEach(targets, id: \.id) { target in
                    Button(target.title) {
                        Task { await vm.moveEntry(folder, toParentFolderId: target.id) }
                    }
                }
            }
        }
        Divider()
        Button("删除文件夹...", role: .destructive) {
            entryPendingDeletion = folder
        }
    }

    // MARK: - Right Reading Area Inspector: PDF Table of Contents (TOC)

    private var tocInspectorContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("章节目录", systemImage: "list.bullet.indent")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    Task { await vm.loadTOCForActiveDocumentIfNeeded(forceReload: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!vm.isConnected || vm.isLoadingTOC || vm.activeDocumentId == nil)
                .help("重新解析本书章节目录")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("筛选章节...", text: $vm.tocSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !vm.tocSearchQuery.isEmpty {
                    Button {
                        vm.tocSearchQuery = ""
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
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider()

            if vm.activeDocumentId == nil {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("请先在书库中打开一本书")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if vm.isLoadingTOC {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                    Text("正在读取并解析本书 PDF 章节目录...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let err = vm.tocErrorMessage {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button("重试") {
                        Task { await vm.loadTOCForActiveDocumentIfNeeded(forceReload: true) }
                    }
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if vm.filteredTocItems.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "doc.questionmark")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(vm.tocItems.isEmpty ? "此 PDF 未内嵌章节书签目录" : "没有匹配的章节")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                let currentChapterId = vm.activeTocItemId
                List(vm.filteredTocItems, children: \.children) { item in
                    TOCRowView(
                        item: item,
                        isActiveChapter: item.id == currentChapterId,
                        onSelect: {
                            vm.jumpToPage(item.pageNumber)
                        }
                    )
                }
                .listStyle(.sidebar)
            }
        }
    }

    private var emptyLibraryPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: vm.libraryScope == .folders ? "folder" : "books.vertical")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text(
                !vm.isConnected
                    ? "尚未连接到索尼电子纸"
                    : (vm.libraryScope == .folders && vm.searchQuery.isEmpty ? "此文件夹为空" : "没有匹配的条目")
            )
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
            } else if vm.libraryScope == .folders && vm.currentFolderId != "root" {
                Button("返回上一级文件夹") {
                    vm.navigateUpFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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

    // MARK: - Bottom Page Transport Bar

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

// MARK: - Sidebar Row Views

private struct FolderLibraryRow: View {
    let folder: DPTEntry
    let itemCount: Int
    let onEnter: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "folder.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.entryName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text("\(itemCount) 项 · \(folder.entryPath)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovered {
                Button("进入") {
                    onEnter()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct BookLibraryRow: View {
    let doc: DPTEntry
    let isCurrentOnDevice: Bool
    let showFolderBadge: Bool
    let onOpenAtLastPage: () -> Void

    @State private var isHovered: Bool = false

    private var cleanDisplayName: String {
        var name = doc.entryName
        while name.lowercased().hasSuffix(".pdf.pdf") {
            name = String(name.dropLast(4))
        }
        return name
    }

    private var shortFolderName: String? {
        guard showFolderBadge else { return nil }
        let dir = doc.folderDisplayPath
        guard dir != "Document", dir != "Document/" else { return nil }
        return (dir as NSString).lastPathComponent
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

                HStack(spacing: 6) {
                    ProgressView(value: readingProgress)
                        .progressViewStyle(.linear)
                        .frame(width: 40)
                        .controlSize(.mini)

                    Text("\(doc.currentPageInt)/\(doc.totalPageInt)页")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if let folderTag = shortFolderName {
                        Text("· \(folderTag)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    } else {
                        Text("· \(ByteCountFormatter.string(fromByteCount: doc.fileSizeBytes, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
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
        .onHover { isHovered = $0 }
    }
}

private struct TOCRowView: View {
    let item: DPTTocItem
    let isActiveChapter: Bool
    let onSelect: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                if isActiveChapter {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(item.title)
                    .font(.system(size: 12.5, weight: isActiveChapter ? .semibold : .regular))
                    .foregroundStyle(isActiveChapter ? Color.accentColor : (isHovered ? .primary : .primary.opacity(0.9)))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 6)

                Text("\(item.pageNumber)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isActiveChapter ? Color.accentColor : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        isActiveChapter ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
#endif

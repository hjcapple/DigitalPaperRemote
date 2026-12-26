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
                sidebar.minimumThickness = 230
                sidebar.maximumThickness = 1800
                sidebar.automaticMaximumThickness = 1800
                detail.minimumThickness = 360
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

    @State private var splitVisibility: NavigationSplitViewVisibility = .all
    @State private var isSidebarDropTargeted: Bool = false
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
        NavigationSplitView(columnVisibility: $splitVisibility) {
            sidebarContainer
                .navigationSplitViewColumnWidth(min: 235, ideal: 330, max: 1800)
                .background(SidebarResizeUnlocker().frame(width: 0, height: 0))
                .toolbar {
                    if splitVisibility != .detailOnly {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                vm.promptAndUploadPDF()
                            } label: {
                                Label("导入 PDF", systemImage: "plus")
                            }
                            .labelStyle(.titleAndIcon)
                            .disabled(!vm.isConnected || vm.isBusyDocumentOp)
                            .help("从 Mac 选择 PDF 导入电子纸并立即打开 (⌘O)")
                        }
                    }
                }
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
        .onChange(of: vm.newFolderPromptTrigger) { _, _ in
            guard vm.isConnected else { return }
            newFolderParentId = (vm.libraryScope == .folders) ? vm.currentFolderId : "root"
            newFolderNameInput = ""
            showNewFolderAlert = true
        }
        // First-run unpaired auto-sheet on MainWindow
        .sheet(isPresented: Binding(
            get: {
                if case .needsPairing = vm.connectionState {
                    return vm.showPairingSheet
                }
                return false
            },
            set: { newVal in
                if !newVal { vm.showPairingSheet = false }
            }
        )) {
            PairingSheetView(vm: vm)
        }
        // Delete Entry Confirmation
        .confirmationDialog(
            entryPendingDeletion?.isFolder == true
                ? String(localized: "确定要删除此文件夹及其内部所有文件吗？")
                : String(localized: "确定要从电子纸删除此文档吗？"),
            isPresented: Binding(
                get: { entryPendingDeletion != nil },
                set: { if !$0 { entryPendingDeletion = nil } }
            ),
            presenting: entryPendingDeletion
        ) { entry in
            Button(
                entry.isFolder ? String(localized: "删除文件夹「\(entry.entryName)」") : String(localized: "从设备删除《\(entry.entryName)》"),
                role: .destructive
            ) {
                Task { await vm.deleteEntryFromDevice(entry) }
                entryPendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                entryPendingDeletion = nil
            }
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
            entryPendingRename?.isFolder == true ? String(localized: "重命名文件夹") : String(localized: "重命名文档"),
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

    // MARK: - Right Reading Area Toolbar (Pure Reading & View Controls + Settings)

    @ToolbarContentBuilder
    private var detailToolbarContent: some ToolbarContent {
        if vm.viewingPanes.count > 1 {
            ToolbarItem(placement: .principal) {
                Picker("分屏目标", selection: Binding(
                    get: { vm.selectedPaneIndex },
                    set: { vm.selectViewingPane(at: $0) }
                )) {
                    ForEach(Array(vm.viewingPanes.enumerated()), id: \.offset) { idx, pane in
                        Text(pane.position == "right" ? String(localized: "右侧文档") : String(localized: "左侧文档")).tag(idx)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .help("电子纸当前处于双文档分屏模式，选择鼠标翻页要控制哪一侧")
            }
        }

        // Group 1: Screen Mirror, Refresh & Capture (3 items)
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $vm.autoMirrorScreen) {
                Label(
                    vm.autoMirrorScreen ? String(localized: "同步画面") : String(localized: "纯触控板"),
                    systemImage: vm.autoMirrorScreen ? "eye.fill" : "hand.tap.fill"
                )
            }
            .help("开启：翻页后自动同步电子纸画面到 Mac；关闭：纯触控板极速模式（不传截图，适合直接看电子纸实体屏）")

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
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        // Group 2: Reading Auxiliary Panels (Mini Floating Remote & Book TOC)
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                onToggleMiniRemote()
            } label: {
                Label("迷你悬浮窗", systemImage: "pip.enter")
            }
            .help("打开置顶迷你翻页悬浮窗，边写笔记边点鼠标翻页且不抢键盘焦点 (⇧⌘M)")

            Toggle(isOn: $vm.showTOCInspector) {
                Label("目录", systemImage: "list.bullet.indent")
            }
            .help("在阅读区右侧展开/收起当前书籍的章节目录 (⌘T)")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        // Group 3: Global Settings
        ToolbarItem(placement: .primaryAction) {
            SettingsLink {
                Label("设置", systemImage: "gearshape")
            }
            .help("打开偏好设置：管理阅读习惯、防休眠、Wi-Fi、配对备份与远程电源 (⌘,)")
        }
    }

    // MARK: - Left Sidebar (Dedicated Book Library Management)

    private var sidebarContainer: some View {
        VStack(spacing: 0) {
            // 1. Segmented Scope Tab (`全部书籍` | `按文件夹`) — aligned with iPhone design
            Picker("浏览范围", selection: $vm.libraryScope) {
                ForEach(ControllerViewModel.LibraryScope.allCases) { sc in
                    Text(sc.label).tag(sc)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // 2. Standalone, uncluttered full-width Search Bar
            HStack(spacing: 6) {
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
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // 3. Folder Breadcrumb Path Bar (shown only when browsing folders)
            if vm.libraryScope == .folders {
                folderBreadcrumbBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            Divider()

            // 4. Book & Folder List
            let folders = vm.subfoldersInCurrentFolder
            let docs = vm.filteredDocuments

            if folders.isEmpty && docs.isEmpty {
                emptyLibraryPlaceholder
            } else {
                List(selection: $vm.selectedSidebarEntryId) {
                    if !folders.isEmpty {
                        Section(vm.searchQuery.isEmpty ? String(localized: "文件夹") : String(localized: "匹配的文件夹")) {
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

                    Section {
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
                    } header: {
                        HStack(spacing: 6) {
                            Text(sectionHeaderTitle(foldersEmpty: folders.isEmpty, docCount: docs.count))
                            Spacer()
                            sortDropdownControl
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

            Divider()

            // 5. Pure Device Connection Status Footer
            deviceFooterSummary
        }
        .overlay {
            if isSidebarDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(4)

                    Label(
                        vm.libraryScope == .folders ? String(localized: "松开导入 PDF 到当前文件夹") : String(localized: "松开导入 PDF 到电子纸"),
                        systemImage: "arrow.down.doc.fill"
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    .shadow(color: .black.opacity(0.2), radius: 6, x: 0, y: 2)
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isSidebarDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    private var folderBreadcrumbBar: some View {
        HStack(spacing: 5) {
            if vm.currentFolderId != "root" {
                Button {
                    vm.navigateUpFolder()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("返回上一级文件夹")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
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
                        .font(.caption.weight(idx == crumbs.count - 1 ? .semibold : .regular))
                        .foregroundStyle(idx == crumbs.count - 1 ? Color.accentColor : .secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                newFolderParentId = vm.currentFolderId
                newFolderNameInput = ""
                showNewFolderAlert = true
            } label: {
                Label("新建文件夹", systemImage: "folder.badge.plus")
                    .font(.caption2)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(!vm.isConnected || vm.isBusyDocumentOp)
            .help("在当前位置新建分类文件夹 (⇧⌘N)")
        }
    }

    private var sortDropdownControl: some View {
        Menu {
            ForEach(ControllerViewModel.LibrarySortOrder.allCases) { order in
                Button {
                    vm.librarySortOrder = order
                } label: {
                    if vm.librarySortOrder == order {
                        Label(order.label, systemImage: "checkmark")
                    } else {
                        Text(order.label)
                    }
                }
            }
            Divider()
            Button {
                Task { await vm.refreshDocumentList() }
            } label: {
                Label("刷新书库列表", systemImage: "arrow.clockwise")
            }
        } label: {
            Text("\(vm.librarySortOrder.label) ▾")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换文档排序规则或刷新列表")
    }

    private func sectionHeaderTitle(foldersEmpty: Bool, docCount: Int) -> String {
        if !vm.searchQuery.isEmpty {
            return String(localized: "匹配的文档 (\(docCount))")
        }
        if vm.libraryScope == .folders {
            return String(localized: "当前文件夹文档 (\(docCount))")
        }
        return String(localized: "全部文档 (\(docCount))")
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
                    Text("请先在左侧书库打开一本书")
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
                    Text(vm.tocItems.isEmpty ? String(localized: "此 PDF 未识别到章节目录") : String(localized: "没有匹配的章节"))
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
                    ? String(localized: "尚未连接到索尼电子纸")
                    : (vm.libraryScope == .folders && vm.searchQuery.isEmpty ? String(localized: "此文件夹为空") : String(localized: "没有匹配的条目"))
            )
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)

            if !vm.isConnected {
                HStack(spacing: 8) {
                    Button("重新连接") {
                        Task { await vm.connectAutomatically() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    SettingsLink {
                        Text("设置与配对...")
                    }
                    .controlSize(.small)
                }
            } else if vm.libraryScope == .folders && vm.currentFolderId != "root" {
                Button("返回上一级文件夹") {
                    vm.navigateUpFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("点击左上方「+ 导入 PDF」或直接将 PDF 拖入书库")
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

            VStack(alignment: .leading, spacing: 1) {
                Text(connectionTitle)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)

                if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
                    Text("可用 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !vm.isConnected {
                Button("重连") {
                    Task { await vm.connectAutomatically() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("打开设备与偏好设置 (⌘,)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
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
                        Text(vm.readingDirection == .leftToRight ? String(localized: "常规翻页") : String(localized: "日漫翻页"))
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
            return String(localized: "正在连接...")
        case .needsPairing:
            return String(localized: "待配对 (\(vm.deviceModelName))")
        case .disconnected:
            return String(localized: "未连接")
        case .failed:
            return String(localized: "未检测到连接")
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

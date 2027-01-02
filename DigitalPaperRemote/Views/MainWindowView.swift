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

    @State private var isSidebarVisible = true
    @State private var isSidebarDropTargeted: Bool = false
    @State private var jumpPageInput: String = "1"
    @State private var sliderDragPage: Double? = nil
    @FocusState private var isPageInputFocused: Bool

    // Folder & Rename Dialog State
    @State private var entryPendingDeletion: DPTEntry?
    @State private var newFolderParentId: String? = nil
    @State private var newFolderNameInput: String = ""
    @State private var entryPendingRename: DPTEntry?
    @State private var renameInput: String = ""

    public init(vm: ControllerViewModel, onToggleMiniRemote: @escaping () -> Void) {
        self.vm = vm
        self.onToggleMiniRemote = onToggleMiniRemote
    }

    private var importButton: some View {
        Button {
            vm.promptAndUploadPDF()
        } label: {
            Label("Import PDF", systemImage: "plus")
        }
        .labelStyle(.titleAndIcon)
        .disabled(!vm.isConnected || vm.isBusyDocumentOp)
        .help("Import PDF from Mac to Digital Paper and open immediately (⌘O)")
    }

    private var reader: some View {
        VStack(spacing: 0) {
            InteractiveScreenView(vm: vm)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            bottomControlBar
        }
    }

    @ViewBuilder
    private var readerWithContents: some View {
        if #available(macOS 14, *) {
            reader.inspector(isPresented: $vm.showTOCInspector) {
                tocInspectorContent.inspectorColumnWidth(min: 220, ideal: 280, max: 540)
            }
        } else {
            HSplitView {
                reader
                if vm.showTOCInspector {
                    tocInspectorContent.frame(minWidth: 220, idealWidth: 280, maxWidth: 540)
                }
            }
        }
    }

    @ViewBuilder
    private var windowLayout: some View {
        let sidebar = sidebarContainer
            .background(SidebarResizeUnlocker().frame(width: 0, height: 0))
        let detail = readerWithContents
            .navigationTitle(vm.windowDisplayTitle)
            .navigationSubtitle(vm.windowDisplaySubtitle)

        if #available(macOS 13, *) {
            NavigationSplitView(columnVisibility: Binding(
                get: { isSidebarVisible ? .all : .detailOnly },
                set: { isSidebarVisible = $0 != .detailOnly }
            )) {
                sidebar
                    .navigationSplitViewColumnWidth(min: 235, ideal: 330, max: 1800)
                    .toolbar {
                        if isSidebarVisible {
                            ToolbarItem(placement: .primaryAction) { importButton }
                        }
                    }
            } detail: {
                detail.toolbar { detailToolbarContent }
            }
        } else {
            NavigationView {
                sidebar
                    .frame(minWidth: 235, idealWidth: 330, maxWidth: 1800)
                detail
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                }
                ToolbarItem(placement: .primaryAction) { importButton }
                // Monterey supports conditional views, but not conditional toolbar items.
                ToolbarItem(placement: .principal) {
                    if vm.viewingPanes.count > 1 { panePicker }
                }
                screenTools
                readingTools
                settingsTool
            }
        }
    }

    private var libraryWindow: some View {
        windowLayout
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                handleDroppedProviders(providers)
            }
            .onChange(of: vm.focusPageJumpTrigger) { _ in
                jumpPageInput = ""
                isPageInputFocused = true
            }
            .onChange(of: vm.newFolderPromptTrigger) { _ in
                guard vm.isConnected else { return }
                newFolderNameInput = ""
                newFolderParentId = (vm.libraryScope == .folders) ? vm.currentFolderId : "root"
            }
    }

    public var body: some View {
        libraryWindow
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
        .alert(
            entryPendingDeletion.map { entry in
                entry.isFolder
                    ? String(localized: "Delete folder “\(entry.entryName)” from Digital Paper?")
                    : String(localized: "Delete “\(entry.entryName)” from Digital Paper?")
            } ?? String(localized: "Delete"),
            isPresented: Binding(
                get: { entryPendingDeletion != nil },
                set: { if !$0 { entryPendingDeletion = nil } }
            ),
            presenting: entryPendingDeletion
        ) { entry in
            Button("Delete", role: .destructive) {
                Task { await vm.deleteEntryFromDevice(entry) }
                entryPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                entryPendingDeletion = nil
            }
        } message: { entry in
            Text(
                entry.isFolder
                    ? String(localized: "All documents and subfolders inside it will also be deleted.")
                    : String(localized: "This action cannot be undone.")
            )
        }
        .namePrompt(
            String(localized: "New Folder"), item: $newFolderParentId,
            field: "Folder Name", text: $newFolderNameInput, confirm: "Create",
            message: { _ in Text("Create a new folder on your Digital Paper") }
        ) { parent, name in
            Task { await vm.createNewFolder(name: name, inParentId: parent) }
        }
        .namePrompt(
            entryPendingRename?.isFolder == true ? String(localized: "Rename Folder") : String(localized: "Rename Document"),
            item: $entryPendingRename,
            field: "New Name", text: $renameInput, confirm: "Save",
            message: { Text("Current name: \($0.entryName)") }
        ) { entry, name in
            Task { await vm.renameEntry(entry, to: name) }
        }
    }

    // MARK: - Right Reading Area Toolbar (Pure Reading & View Controls + Settings)

    @available(macOS 13, *)
    @ToolbarContentBuilder
    private var detailToolbarContent: some ToolbarContent {
        if vm.viewingPanes.count > 1 {
            ToolbarItem(placement: .principal) { panePicker }
        }
        screenTools
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        readingTools
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        settingsTool
    }

    private var panePicker: some View {
        Picker("Split View Target", selection: Binding(
            get: { vm.selectedPaneIndex },
            set: { vm.selectViewingPane(at: $0) }
        )) {
            ForEach(Array(vm.viewingPanes.enumerated()), id: \.offset) { idx, pane in
                Text(pane.position == "right" ? String(localized: "Right Pane") : String(localized: "Left Pane")).tag(idx)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 150)
        .help("Digital Paper is in side-by-side split view; choose which document to control")
    }

    private var screenTools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $vm.autoMirrorScreen) {
                Label(
                    vm.autoMirrorScreen ? String(localized: "Mirror") : String(localized: "Touchpad"),
                    systemImage: vm.autoMirrorScreen ? "eye.fill" : "hand.tap.fill"
                )
            }
            .help("On: Auto-sync E-Ink screen to Mac after page turns; Off: Fast touchpad mode (no screenshot transfer, ideal when looking directly at the E-Ink screen)")

            Button {
                Task { await vm.refreshScreenImage() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(!vm.isConnected || vm.isRefreshingScreen)
            .help("Refresh Digital Paper screen now (⌘R)")

            Button {
                vm.saveHighResScreenshotPNG()
            } label: {
                Label("Screenshot", systemImage: "camera")
            }
            .disabled(!vm.isConnected)
            .help("Save 1650×2200 lossless PNG screenshot to Mac (⇧⌘S)")
        }
    }

    private var readingTools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                onToggleMiniRemote()
            } label: {
                Label("Mini Remote", systemImage: "pip.enter")
            }
            .help("Open floating mini remote to turn pages without stealing keyboard focus (⇧⌘M)")

            Toggle(isOn: $vm.showTOCInspector) {
                Label("Contents", systemImage: "list.bullet.indent")
            }
            .help("Show or hide Table of Contents inspector (⌘T)")
        }
    }

    private var settingsTool: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            PaperSettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Open Settings: reading preferences, auto-sleep, Wi-Fi, pairing backup & power (⌘,)")
        }
    }

    // MARK: - Left Sidebar (Dedicated Book Library Management)

    private var sidebarContainer: some View {
        VStack(spacing: 0) {
            // 1. Segmented Scope Tab (`All Books` | `By Folder`) — aligned with iPhone design
            Picker("Scope", selection: $vm.libraryScope) {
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
                TextField("Search books or folders...", text: $vm.searchQuery)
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
                        Section(vm.searchQuery.isEmpty ? String(localized: "Folders") : String(localized: "Matching Folders")) {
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
                .librarySelectionMenu { selectedIds in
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
                        vm.libraryScope == .folders ? String(localized: "Drop to Import PDF into Current Folder") : String(localized: "Drop to Import PDF to Digital Paper"),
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
                .help("Back to Parent Folder")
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
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
                    .font(.caption2)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(!vm.isConnected || vm.isBusyDocumentOp)
            .help("Create new folder here (⇧⌘N)")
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
                Label("Refresh Library", systemImage: "arrow.clockwise")
            }
        } label: {
            Text("\(vm.librarySortOrder.label) ▾")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Change sort order or refresh library")
    }

    private func sectionHeaderTitle(foldersEmpty: Bool, docCount: Int) -> String {
        if !vm.searchQuery.isEmpty {
            return String(localized: "Matching Documents (\(docCount))")
        }
        if vm.libraryScope == .folders {
            return String(localized: "Folder Documents (\(docCount))")
        }
        return String(localized: "All Documents (\(docCount))")
    }

    @ViewBuilder
    private func documentContextMenu(for doc: DPTEntry) -> some View {
        Button("Open on Digital Paper (Resume Page \(doc.currentPageInt))") {
            Task { await vm.openEntryOnDevice(doc, atLastPage: true) }
        }
        if doc.currentPageInt > 1 {
            Button("Open from Page 1") {
                Task { await vm.openEntryOnDevice(doc, atLastPage: false) }
            }
        }
        Divider()
        Button("Rename Document...") {
            renameInput = (doc.entryName as NSString).deletingPathExtension
            entryPendingRename = doc
        }
        Menu("Move to Folder") {
            ForEach(vm.validMoveTargets(for: doc), id: \.id) { target in
                Button(target.title) {
                    Task { await vm.moveEntry(doc, toParentFolderId: target.id) }
                }
            }
            Divider()
            Button("New Folder...") {
                newFolderParentId = doc.parentFolderId ?? "root"
                newFolderNameInput = ""
            }
        }
        Divider()
        Button("Export PDF to Mac (with Annotations)...") {
            vm.exportDocumentToMac(doc)
        }
        Divider()
        Button("Delete from Digital Paper...", role: .destructive) {
            entryPendingDeletion = doc
        }
    }

    @ViewBuilder
    private func folderContextMenu(for folder: DPTEntry) -> some View {
        Button("Open Folder") {
            vm.enterFolder(folder.entryId)
        }
        Button("New Subfolder Here...") {
            newFolderParentId = folder.entryId
            newFolderNameInput = ""
        }
        Divider()
        Button("Rename Folder...") {
            renameInput = folder.entryName
            entryPendingRename = folder
        }
        let targets = vm.validMoveTargets(for: folder)
        if !targets.isEmpty {
            Menu("Move Folder to") {
                ForEach(targets, id: \.id) { target in
                    Button(target.title) {
                        Task { await vm.moveEntry(folder, toParentFolderId: target.id) }
                    }
                }
            }
        }
        Divider()
        Button("Delete Folder...", role: .destructive) {
            entryPendingDeletion = folder
        }
    }

    // MARK: - Right Reading Area Inspector: PDF Table of Contents (TOC)

    private var tocInspectorContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("Table of Contents", systemImage: "list.bullet.indent")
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
                .help("Reload Table of Contents")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter chapters...", text: $vm.tocSearchQuery)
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
                    Text("Select a book from the Library first")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if vm.isLoadingTOC {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                    Text("Reading and parsing PDF Table of Contents...")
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
                    Button("Retry") {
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
                    Text(vm.tocItems.isEmpty ? String(localized: "No Table of Contents in This PDF") : String(localized: "No Matching Chapters"))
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
                    ? String(localized: "Not Connected to Sony Digital Paper")
                    : (vm.libraryScope == .folders && vm.searchQuery.isEmpty ? String(localized: "Folder Is Empty") : String(localized: "No Matching Items"))
            )
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)

            if !vm.isConnected {
                HStack(spacing: 8) {
                    Button("Reconnect Device") {
                        Task { await vm.connectAutomatically() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    PaperSettingsLink {
                        Text("Settings & Pairing...")
                    }
                    .controlSize(.small)
                }
            } else if vm.libraryScope == .folders && vm.currentFolderId != "root" {
                Button("Back to Parent Folder") {
                    vm.navigateUpFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("Click “+ Import PDF” above or drag PDF files here")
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
                    Text("\(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !vm.isConnected {
                Button("Reconnect") {
                    Task { await vm.connectAutomatically() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                PaperSettingsLink {
                    Image(systemName: "gearshape")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Open Device & App Settings (⌘,)")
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
                        get: { sliderDragPage ?? Double(vm.currentPage) },
                        set: { newVal in
                            sliderDragPage = newVal
                        }
                    ),
                    in: 1...Double(max(2, vm.totalPages)),
                    step: 1
                ) { editing in
                    if !editing, let dragged = sliderDragPage {
                        let target = Int(dragged.rounded())
                        sliderDragPage = nil
                        vm.jumpToPage(target)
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
                        Text(vm.readingDirection == .leftToRight ? String(localized: "Standard") : String(localized: "Manga RTL"))
                            .font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Click to switch page-turn direction: Standard (Right = Next) / Manga RTL (Left = Next)")

                if vm.pageStep > 1 {
                    Text("\(vm.pageStep) pages/step")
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
                    .help("First Page (Home)")

                    Button("-10") {
                        vm.stepPage(by: -10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!vm.isConnected || vm.currentPage <= 1)
                    .help("Back 10 Pages (⇧⌘[)")

                    Button {
                        vm.previousPage()
                    } label: {
                        Label("Previous", systemImage: "chevron.left")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!vm.isConnected)
                    .help("Previous Page (← / Shift+Space / Right-Click)")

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
                            .help("Enter page number and press Return (⌘G)")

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
                            Text("Next")
                            Image(systemName: "chevron.right")
                        }
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!vm.isConnected)
                    .help("Next Page (→ / Space / Click Right Side)")

                    Button("+10") {
                        vm.stepPage(by: 10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)
                    .help("Forward 10 Pages (⇧⌘])")

                    Button {
                        vm.lastPage()
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!vm.isConnected || vm.currentPage >= vm.totalPages)
                    .help("Last Page (End)")
                }

                Spacer()

                HStack(spacing: 6) {
                    if vm.scrollWheelTurnsPage {
                        Image(systemName: "computermouse.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Scroll wheel page-turn enabled")
                    }
                    Text(vm.activeDocumentId != nil ? Int((Double(vm.currentPage) / Double(max(1, vm.totalPages))) * 100).formatted(.percent) : "--")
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
            var str = "\(vm.deviceModelName) · \(ep.transport.localizedName)"
            if let bat = vm.battery, let lvl = bat.levelInt {
                str += " · \(lvl)%\(bat.isCharging ? "⚡" : "")"
            }
            return str
        case .connecting:
            return String(localized: "Connecting...")
        case .needsPairing:
            return String(localized: "Unpaired (\(vm.deviceModelName))")
        case .disconnected:
            return String(localized: "Disconnected")
        case .failed:
            return String(localized: "No Device Detected")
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
                if let url, DPTIncomingPDFStager.isPDFFile(url) {
                    Task { @MainActor in
                        await vm.importSecurityScopedPDFs(urls: [url])
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Library compatibility

private extension View {
    @ViewBuilder
    func namePrompt<Item>(
        _ title: String, item: Binding<Item?>,
        field: LocalizedStringKey, text: Binding<String>, confirm: LocalizedStringKey,
        message: @escaping (Item) -> Text, submit: @escaping (Item, String) -> Void
    ) -> some View {
        let presented = Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
        if #available(macOS 13, *) {
            alert(title, isPresented: presented, presenting: item.wrappedValue) { target in
                TextField(field, text: text)
                Button(confirm) { submit(target, text.wrappedValue) }
                Button("Cancel", role: .cancel) {}
            } message: { message($0) }
        } else {
            // Monterey alerts only support buttons in the actions builder.
            sheet(isPresented: presented) {
                if let target = item.wrappedValue {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title).font(.headline)
                        message(target).foregroundStyle(.secondary)
                        TextField(field, text: text).textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            Button("Cancel", role: .cancel) { presented.wrappedValue = false }
                                .keyboardShortcut(.cancelAction)
                            Button(confirm) {
                                submit(target, text.wrappedValue)
                                presented.wrappedValue = false
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(20)
                    .frame(width: 360)
                }
            }
        }
    }

    @ViewBuilder
    func librarySelectionMenu<Menu: View>(
        @ViewBuilder _ menu: @escaping (Set<String>) -> Menu,
        primaryAction: @escaping (Set<String>) -> Void
    ) -> some View {
        if #available(macOS 13, *) {
            contextMenu(forSelectionType: String.self, menu: menu, primaryAction: primaryAction)
        } else {
            // Monterey uses the per-row context menus and double-click gestures.
            self
        }
    }

    @ViewBuilder
    func legacyDoubleClick(_ action: @escaping () -> Void) -> some View {
        if #available(macOS 13, *) {
            self
        } else {
            simultaneousGesture(TapGesture(count: 2).onEnded { action() })
        }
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
                Text("\(itemCount) items · \(folder.entryPath)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovered {
                Button("Enter") {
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
        .legacyDoubleClick(onEnter)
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
            Image(systemName: isCurrentOnDevice ? currentBookIcon : "doc.richtext")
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
                        Text("Reading")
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

                    Text("\(doc.currentPageInt)/\(doc.totalPageInt) p.")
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
                Button("Open") {
                    onOpenAtLastPage()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Open on Digital Paper (or double-click / right-click row)")
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .legacyDoubleClick(onOpenAtLastPage)
        .onHover { isHovered = $0 }
    }

    private var currentBookIcon: String {
        if #available(macOS 14, *) { return "book.pages.fill" }
        return "book.fill"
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

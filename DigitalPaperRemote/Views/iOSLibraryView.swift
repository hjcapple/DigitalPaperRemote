#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct ShareableURLItem: Identifiable {
    public let id = UUID()
    public let url: URL
}

public struct iOSActivityShareSheet: UIViewControllerRepresentable {
    public let items: [Any]

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Reliable UIKit document picker presenter that avoids SwiftUI's multiple-`.fileImporter` collision
/// and safely waits for navigation bar `UIMenu` dismissal before presenting `UIDocumentPickerViewController`.
@MainActor
public enum iOSDocumentPicker {
    private static var activeCoordinator: PickerCoordinator?

    public static func present(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool,
        onPicked: @escaping ([URL]) -> Void
    ) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 140_000_000)

            var attempts = 0
            while attempts < 8 {
                if let topVC = topMostPresentableViewController(), !topVC.isBeingDismissed {
                    let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
                    picker.allowsMultipleSelection = allowsMultipleSelection
                    let coord = PickerCoordinator { urls in
                        activeCoordinator = nil
                        if !urls.isEmpty {
                            onPicked(urls)
                        }
                    }
                    activeCoordinator = coord
                    picker.delegate = coord
                    topVC.present(picker, animated: true)
                    return
                }
                attempts += 1
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private static func topMostPresentableViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        guard let keyWindow = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.flatMap({ $0.windows }).first,
              var top = keyWindow.rootViewController else {
            return nil
        }

        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private final class PickerCoordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: ([URL]) -> Void

        init(onFinish: @escaping ([URL]) -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish([])
        }
    }
}

/// Top-level iPhone root view using idiomatic iOS bottom TabView (`Library` | `Settings`),
/// keeping the Book Library and Reader menus flat and uncluttered.
public struct iOSMainTabView: View {
    public enum Tab: Hashable {
        case library
        case settings
    }

    @ObservedObject var vm: ControllerViewModel
    @State private var selectedTab: Tab = .library

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            iOSLibraryView(
                vm: vm,
                onSwitchToSettingsTab: { selectedTab = .settings }
            )
            .tabItem {
                Label("Library", systemImage: "books.vertical.fill")
            }
            .tag(Tab.library)

            iOSSettingsView(vm: vm, isModalSheet: false)
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(Tab.settings)
        }
        .sheet(isPresented: $vm.showPairingSheet) {
            PairingSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showWifiSheet) {
            NavigationStack {
                ScrollView {
                    WifiSetupSheetView(vm: vm)
                }
            }
        }
        .alert(
            vm.pendingPowerAction?.title ?? String(localized: "Power Control"),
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
            Button("Cancel", role: .cancel) { vm.pendingPowerAction = nil }
        } message: { action in
            Text(action.confirmationMessage)
        }
    }
}

public struct iOSLibraryView: View {
    @ObservedObject var vm: ControllerViewModel
    var onSwitchToSettingsTab: () -> Void

    @State private var showReader: Bool = false
    @State private var shareItem: ShareableURLItem?
    @State private var showNotConnectedImportAlert: Bool = false

    // Folder / File organization dialogs
    @State private var entryPendingDeletion: DPTEntry?
    @State private var showNewFolderAlert: Bool = false
    @State private var newFolderParentId: String? = nil
    @State private var newFolderNameInput: String = ""
    @State private var entryPendingRename: DPTEntry?
    @State private var renameInput: String = ""
    @State private var entryPendingMove: DPTEntry?

    public init(vm: ControllerViewModel, onSwitchToSettingsTab: @escaping () -> Void = {}) {
        self.vm = vm
        self.onSwitchToSettingsTab = onSwitchToSettingsTab
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                List {
                    connectionAndNowReadingSection

                    scopeAndBreadcrumbSection

                    let folders = vm.subfoldersInCurrentFolder
                    let docs = vm.filteredDocuments

                    if !folders.isEmpty {
                        Section(vm.searchQuery.isEmpty ? String(localized: "Folders") : String(localized: "Matching Folders")) {
                            ForEach(folders) { folder in
                                folderRow(folder)
                            }
                        }
                    }

                    Section(docsSectionTitle(count: docs.count)) {
                        if docs.isEmpty {
                            emptyDocumentsRow
                        } else {
                            ForEach(docs) { doc in
                                bookRow(doc)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)

                if vm.isBusyDocumentOp {
                    ZStack {
                        Color.black.opacity(0.22)
                            .ignoresSafeArea()
                        VStack(spacing: 14) {
                            ProgressView()
                                .controlSize(.large)
                            Text(vm.statusBanner)
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 280)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 4)
                    }
                }
            }
            .navigationTitle("Library")
            .searchable(text: $vm.searchQuery, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search books or folders")
            .refreshable {
                if vm.isConnected {
                    await vm.refreshAllState(includeScreenshot: false)
                } else {
                    await vm.connectAutomatically()
                }
            }
            .navigationDestination(isPresented: $showReader) {
                iOSReaderView(vm: vm)
                    .toolbar(.hidden, for: .tabBar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    connectionBadgeButton
                }

                // Clean, flat Book Library actions only (no device/power/pairing clutter!)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        triggerPDFImportFlow()
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 17))
                    }
                    .disabled(vm.isBusyDocumentOp)
                    .accessibilityLabel("Import PDF Book")

                    Menu {
                        Button {
                            if vm.isConnected {
                                newFolderParentId = (vm.libraryScope == .folders) ? vm.currentFolderId : "root"
                                newFolderNameInput = ""
                                showNewFolderAlert = true
                            } else {
                                showNotConnectedImportAlert = true
                            }
                        } label: {
                            Label("New Category Folder...", systemImage: "folder.badge.plus")
                        }

                        Divider()

                        // Inline single-level sort items (no nested Picker submenu!)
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
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 18))
                    }
                }
            }
            .sheet(item: $entryPendingMove) { entry in
                moveTargetSheet(for: entry)
            }
            .sheet(item: $shareItem) { item in
                iOSActivityShareSheet(items: [item.url])
            }
            .alert("Not Connected to Digital Paper", isPresented: $showNotConnectedImportAlert) {
                Button("Reconnect Now") {
                    Task { await vm.connectAutomatically() }
                }
                Button("Open Settings") {
                    onSwitchToSettingsTab()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Please make sure your iPhone and Sony Digital Paper are on the same Wi-Fi (or iPhone Personal Hotspot) and paired.")
            }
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
                Button("Cancel", role: .cancel) { entryPendingDeletion = nil }
            } message: { entry in
                Text(
                    entry.isFolder
                        ? String(localized: "All documents and subfolders inside it will also be deleted.")
                        : String(localized: "This action cannot be undone.")
                )
            }
            .alert("New Folder", isPresented: $showNewFolderAlert) {
                TextField("Folder Name", text: $newFolderNameInput)
                Button("Create") {
                    let name = newFolderNameInput
                    let parent = newFolderParentId
                    newFolderNameInput = ""
                    newFolderParentId = nil
                    Task { await vm.createNewFolder(name: name, inParentId: parent) }
                }
                Button("Cancel", role: .cancel) {
                    newFolderNameInput = ""
                    newFolderParentId = nil
                }
            }
            .alert(
                entryPendingRename?.isFolder == true ? String(localized: "Rename Folder") : String(localized: "Rename Document"),
                isPresented: Binding(
                    get: { entryPendingRename != nil },
                    set: { if !$0 { entryPendingRename = nil } }
                ),
                presenting: entryPendingRename
            ) { entry in
                TextField("New Name", text: $renameInput)
                Button("Save") {
                    let targetName = renameInput
                    entryPendingRename = nil
                    Task { await vm.renameEntry(entry, to: targetName) }
                }
                Button("Cancel", role: .cancel) { entryPendingRename = nil }
            } message: { entry in
                Text("Current name: \(entry.entryName)")
            }
        }
    }

    // MARK: - Picker Triggers

    private func triggerPDFImportFlow() {
        guard vm.isConnected else {
            showNotConnectedImportAlert = true
            return
        }
        iOSDocumentPicker.present(contentTypes: [.pdf], allowsMultipleSelection: true) { urls in
            Task { @MainActor in
                await vm.importSecurityScopedPDFs(urls: urls)
                if vm.activeDocumentId != nil {
                    showReader = true
                }
            }
        }
    }

    // MARK: - Top Connection & Now Reading Section

    @ViewBuilder
    private var connectionAndNowReadingSection: some View {
        if vm.isConnected {
            if vm.activeDocumentId != nil {
                Section {
                    Button {
                        if vm.autoMirrorScreen && vm.screenImage == nil {
                            Task { await vm.refreshScreenImage() }
                        }
                        showReader = true
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.15))
                                    .frame(width: 44, height: 44)
                                Image(systemName: "book.pages.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Now Reading on Digital Paper · Tap to Control")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text(vm.windowDisplayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("Page \(vm.currentPage) of \(vm.totalPages)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if case .connecting = vm.connectionState {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(.orange)
                        }
                        Text(vm.windowDisplaySubtitle)
                            .font(.subheadline.weight(.medium))
                    }

                    Text("Join the same Wi-Fi, or turn on iPhone Personal Hotspot when outdoors without Wi-Fi. For first-time setup, open Settings below to pair or import a key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button("Reconnect") {
                            Task { await vm.connectAutomatically() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Settings & Pairing") {
                            onSwitchToSettingsTab()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Scope & Folder Breadcrumbs

    private var scopeAndBreadcrumbSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Scope", selection: $vm.libraryScope) {
                    ForEach(ControllerViewModel.LibraryScope.allCases) { sc in
                        Text(sc.label).tag(sc)
                    }
                }
                .pickerStyle(.segmented)

                if vm.libraryScope == .folders {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            if vm.currentFolderId != "root" {
                                Button {
                                    vm.navigateUpFolder()
                                } label: {
                                    Image(systemName: "arrow.turn.left.up")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            let crumbs = vm.currentFolderBreadcrumbs
                            ForEach(Array(crumbs.enumerated()), id: \.element.id) { idx, crumb in
                                if idx > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.tertiary)
                                }
                                Button(crumb.name) {
                                    vm.enterFolder(crumb.id)
                                }
                                .font(.caption.weight(idx == crumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(idx == crumbs.count - 1 ? Color.accentColor : .secondary)
                            }
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        }
    }

    // MARK: - Folder & Document Rows

    private func folderRow(_ folder: DPTEntry) -> some View {
        Button {
            vm.enterFolder(folder.entryId)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 3) {
                    Text(folder.entryName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("\(vm.childCount(inFolder: folder.entryId)) items · \(folder.entryPath)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                entryPendingDeletion = folder
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                renameInput = folder.entryName
                entryPendingRename = folder
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                vm.enterFolder(folder.entryId)
            } label: {
                Label("Enter Folder", systemImage: "folder")
            }
            Button {
                newFolderParentId = folder.entryId
                newFolderNameInput = ""
                showNewFolderAlert = true
            } label: {
                Label("New Subfolder...", systemImage: "folder.badge.plus")
            }
            Button {
                renameInput = folder.entryName
                entryPendingRename = folder
            } label: {
                Label("Rename Folder...", systemImage: "pencil")
            }
            if !vm.validMoveTargets(for: folder).isEmpty {
                Button {
                    entryPendingMove = folder
                } label: {
                    Label("Move Folder to...", systemImage: "folder.badge.gearshape")
                }
            }
            Divider()
            Button(role: .destructive) {
                entryPendingDeletion = folder
            } label: {
                Label("Delete Folder...", systemImage: "trash")
            }
        }
    }

    private func bookRow(_ doc: DPTEntry) -> some View {
        let isCurrent = (doc.entryId == vm.activeDocumentId)
        let cleanTitle = cleanBookName(doc.entryName)
        let progress = doc.totalPageInt > 0 ? Double(doc.currentPageInt) / Double(doc.totalPageInt) : 0

        return Button {
            openBookAndEnterReader(doc, atLastPage: true)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isCurrent ? "book.pages.fill" : "doc.richtext")
                    .font(.system(size: 20))
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(cleanTitle)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if isCurrent {
                            Text("Reading")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        ProgressView(value: min(1.0, max(0.0, progress)))
                            .frame(width: 48)
                        Text("Page \(doc.currentPageInt)/\(doc.totalPageInt)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("· \(ByteCountFormatter.string(fromByteCount: doc.fileSizeBytes, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                entryPendingDeletion = doc
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                entryPendingMove = doc
            } label: {
                Label("Move", systemImage: "folder")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if doc.currentPageInt > 1 {
                Button {
                    openBookAndEnterReader(doc, atLastPage: false)
                } label: {
                    Label("Page 1", systemImage: "arrow.counterclockwise")
                }
                .tint(.orange)
            }
        }
        .contextMenu {
            Button {
                openBookAndEnterReader(doc, atLastPage: true)
            } label: {
                Label("Open & Control (Page \(doc.currentPageInt))", systemImage: "book")
            }
            if doc.currentPageInt > 1 {
                Button {
                    openBookAndEnterReader(doc, atLastPage: false)
                } label: {
                    Label("Open from Page 1", systemImage: "arrow.counterclockwise")
                }
            }
            Divider()
            Button {
                renameInput = (doc.entryName as NSString).deletingPathExtension
                entryPendingRename = doc
            } label: {
                Label("Rename Document...", systemImage: "pencil")
            }
            Button {
                entryPendingMove = doc
            } label: {
                Label("Move to Folder...", systemImage: "folder")
            }
            Button {
                Task {
                    if let url = await vm.exportDocumentTemporaryURL(doc) {
                        shareItem = ShareableURLItem(url: url)
                    }
                }
            } label: {
                Label("Export / Share PDF (with Notes)...", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) {
                entryPendingDeletion = doc
            } label: {
                Label("Delete from Digital Paper...", systemImage: "trash")
            }
        }
    }

    private var emptyDocumentsRow: some View {
        VStack(spacing: 10) {
            Text(vm.isConnected ? String(localized: "No PDF Documents Here") : String(localized: "Connect to Digital Paper to view your library"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if vm.isConnected {
                Button {
                    triggerPDFImportFlow()
                } label: {
                    Label("Import PDF from Files & Open", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private var connectionBadgeButton: some View {
        Button {
            if vm.isConnected {
                onSwitchToSettingsTab()
            } else {
                Task { await vm.connectAutomatically() }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(vm.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                if vm.isConnected {
                    Text(shortBatteryLabel)
                        .font(.caption.weight(.medium))
                } else {
                    Text("Disconnected")
                        .font(.caption.weight(.medium))
                }
            }
        }
    }

    private var shortBatteryLabel: String {
        if let bat = vm.battery, let lvl = bat.levelInt {
            return "\(vm.deviceModelName) \(lvl)%\(bat.isCharging ? "⚡" : "")"
        }
        return vm.deviceModelName
    }

    private func docsSectionTitle(count: Int) -> String {
        if !vm.searchQuery.isEmpty {
            return String(localized: "Matching Books (\(count))")
        }
        return vm.libraryScope == .folders
            ? String(localized: "Folder Books (\(count))")
            : String(localized: "All Books (\(count))")
    }

    private func cleanBookName(_ raw: String) -> String {
        var name = raw
        while name.lowercased().hasSuffix(".pdf.pdf") {
            name = String(name.dropLast(4))
        }
        return name
    }

    private func openBookAndEnterReader(_ doc: DPTEntry, atLastPage: Bool) {
        let alreadyOpenSameMode = (doc.entryId == vm.activeDocumentId) && atLastPage
        showReader = true
        if alreadyOpenSameMode {
            if vm.autoMirrorScreen && vm.screenImage == nil {
                Task { await vm.refreshScreenImage() }
            }
        } else {
            Task {
                await vm.openEntryOnDevice(doc, atLastPage: atLastPage)
            }
        }
    }

    private func moveTargetSheet(for entry: DPTEntry) -> some View {
        NavigationStack {
            List {
                ForEach(vm.validMoveTargets(for: entry), id: \.id) { target in
                    Button {
                        let selectedEntry = entry
                        entryPendingMove = nil
                        Task {
                            await vm.moveEntry(selectedEntry, toParentFolderId: target.id)
                        }
                    } label: {
                        Label(target.title, systemImage: "folder")
                    }
                }
            }
            .navigationTitle("Move “\(entry.entryName)” to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { entryPendingMove = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif

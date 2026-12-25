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
            // Allow any closing toolbar Menu / context transition to finish cleanly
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

public struct iOSLibraryView: View {
    @ObservedObject var vm: ControllerViewModel

    @State private var showReader: Bool = false
    @State private var showSettingsSheet: Bool = false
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

    public init(vm: ControllerViewModel) {
        self.vm = vm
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
                        Section(vm.searchQuery.isEmpty ? "文件夹" : "匹配的文件夹") {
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

                // Visible progress HUD while uploading/downloading PDF over Wi-Fi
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
            .navigationTitle("电子纸书库")
            .searchable(text: $vm.searchQuery, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索书名或文件夹")
            .refreshable {
                if vm.isConnected {
                    await vm.refreshAllState(includeScreenshot: false)
                } else {
                    await vm.connectAutomatically()
                }
            }
            .navigationDestination(isPresented: $showReader) {
                iOSReaderView(vm: vm)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    connectionBadgeButton
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        triggerPDFImportFlow()
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 17))
                    }
                    .disabled(vm.isBusyDocumentOp)
                    .accessibilityLabel("导入 PDF 书籍")

                    Menu {
                        Button {
                            triggerPDFImportFlow()
                        } label: {
                            Label("从手机导入 PDF 并打开...", systemImage: "doc.badge.plus")
                        }

                        Button {
                            if vm.isConnected {
                                newFolderParentId = (vm.libraryScope == .folders) ? vm.currentFolderId : "root"
                                newFolderNameInput = ""
                                showNewFolderAlert = true
                            } else {
                                showNotConnectedImportAlert = true
                            }
                        } label: {
                            Label("新建分类文件夹...", systemImage: "folder.badge.plus")
                        }

                        Divider()

                        Section("排序方式") {
                            Picker("排序方式", selection: $vm.librarySortOrder) {
                                ForEach(ControllerViewModel.LibrarySortOrder.allCases) { order in
                                    Text(order.label).tag(order)
                                }
                            }
                        }

                        Section("设备与配对") {
                            Button {
                                showSettingsSheet = true
                            } label: {
                                Label("连接、防休眠与偏好设置...", systemImage: "gearshape")
                            }

                            Button {
                                Task { await vm.openPairingWizard() }
                            } label: {
                                Label("PIN 码独立配对...", systemImage: "link.badge.plus")
                            }

                            Button {
                                triggerKeyImportFlow()
                            } label: {
                                Label("导入 .dptkey 密钥备份...", systemImage: "key.fill")
                            }
                        }

                        if vm.isConnected {
                            Section("远程电源控制") {
                                Button {
                                    vm.pendingPowerAction = .sleep
                                } label: {
                                    Label("立即休眠电子纸...", systemImage: "moon.zzz")
                                }
                                Button {
                                    vm.pendingPowerAction = .reboot
                                } label: {
                                    Label("重启电子纸...", systemImage: "arrow.triangle.2.circlepath.circle")
                                }
                                Button(role: .destructive) {
                                    vm.pendingPowerAction = .shutdown
                                } label: {
                                    Label("彻底关闭电源...", systemImage: "power")
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 18))
                    }
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                iOSSettingsView(vm: vm)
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
            .sheet(item: $entryPendingMove) { entry in
                moveTargetSheet(for: entry)
            }
            .sheet(item: $shareItem) { item in
                iOSActivityShareSheet(items: [item.url])
            }
            .alert("尚未连接到电子纸", isPresented: $showNotConnectedImportAlert) {
                Button("立即连接") {
                    Task { await vm.connectAutomatically() }
                }
                Button("设置 IP / 配对") {
                    showSettingsSheet = true
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请先确保 iPhone 与索尼电子纸连接在同一 Wi-Fi 且已配对，然后再导入书籍或创建文件夹。")
            }
            .confirmationDialog(
                entryPendingDeletion?.isFolder == true
                    ? "确定删除此文件夹及其内所有文档吗？"
                    : "确定从电子纸删除此文档吗？",
                isPresented: Binding(
                    get: { entryPendingDeletion != nil },
                    set: { if !$0 { entryPendingDeletion = nil } }
                ),
                presenting: entryPendingDeletion
            ) { entry in
                Button(entry.isFolder ? "删除文件夹「\(entry.entryName)」" : "删除《\(entry.entryName)》", role: .destructive) {
                    Task { await vm.deleteEntryFromDevice(entry) }
                    entryPendingDeletion = nil
                }
                Button("取消", role: .cancel) { entryPendingDeletion = nil }
            }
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
                Button("取消", role: .cancel) { vm.pendingPowerAction = nil }
            } message: { action in
                Text(action.confirmationMessage)
            }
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
            }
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
                Button("取消", role: .cancel) { entryPendingRename = nil }
            } message: { entry in
                Text("原名称：\(entry.entryName)")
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

    private func triggerKeyImportFlow() {
        iOSDocumentPicker.present(contentTypes: [.data, .json, .item], allowsMultipleSelection: false) { urls in
            if let first = urls.first {
                vm.importBackupFromSecurityScopedURL(first)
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
                                Text("正在电子纸上阅读 · 点击进入翻页遥控")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text(vm.windowDisplayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("第 \(vm.currentPage) / \(vm.totalPages) 页")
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

                    Text("请确保 iPhone 与索尼电子纸连接在同一 Wi-Fi 网络且电子纸处于唤醒状态。首次在手机上使用可点「PIN 配对」或直接导入 Mac 备份的 .dptkey 文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button("重连") {
                            Task { await vm.connectAutomatically() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("PIN 配对") {
                            Task { await vm.openPairingWizard() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("导入密钥") {
                            triggerKeyImportFlow()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("设 IP") {
                            showSettingsSheet = true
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
                Picker("浏览范围", selection: $vm.libraryScope) {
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
                    Text("\(vm.childCount(inFolder: folder.entryId)) 项 · \(folder.entryPath)")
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
                Label("删除", systemImage: "trash")
            }
            Button {
                renameInput = folder.entryName
                entryPendingRename = folder
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                vm.enterFolder(folder.entryId)
            } label: {
                Label("进入文件夹", systemImage: "folder")
            }
            Button {
                newFolderParentId = folder.entryId
                newFolderNameInput = ""
                showNewFolderAlert = true
            } label: {
                Label("新建子文件夹...", systemImage: "folder.badge.plus")
            }
            Button {
                renameInput = folder.entryName
                entryPendingRename = folder
            } label: {
                Label("重命名文件夹...", systemImage: "pencil")
            }
            if !vm.validMoveTargets(for: folder).isEmpty {
                Button {
                    entryPendingMove = folder
                } label: {
                    Label("移动文件夹到...", systemImage: "folder.badge.gearshape")
                }
            }
            Divider()
            Button(role: .destructive) {
                entryPendingDeletion = folder
            } label: {
                Label("删除文件夹...", systemImage: "trash")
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
                            Text("阅读中")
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
                        Text("第 \(doc.currentPageInt)/\(doc.totalPageInt) 页")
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
                Label("删除", systemImage: "trash")
            }
            Button {
                entryPendingMove = doc
            } label: {
                Label("移动", systemImage: "folder")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if doc.currentPageInt > 1 {
                Button {
                    openBookAndEnterReader(doc, atLastPage: false)
                } label: {
                    Label("从第1页", systemImage: "arrow.counterclockwise")
                }
                .tint(.orange)
            }
        }
        .contextMenu {
            Button {
                openBookAndEnterReader(doc, atLastPage: true)
            } label: {
                Label("打开并进入翻页（第 \(doc.currentPageInt) 页）", systemImage: "book")
            }
            if doc.currentPageInt > 1 {
                Button {
                    openBookAndEnterReader(doc, atLastPage: false)
                } label: {
                    Label("从第 1 页重新打开", systemImage: "arrow.counterclockwise")
                }
            }
            Divider()
            Button {
                renameInput = (doc.entryName as NSString).deletingPathExtension
                entryPendingRename = doc
            } label: {
                Label("重命名文档...", systemImage: "pencil")
            }
            Button {
                entryPendingMove = doc
            } label: {
                Label("移动到文件夹...", systemImage: "folder")
            }
            Button {
                Task {
                    if let url = await vm.exportDocumentTemporaryURL(doc) {
                        shareItem = ShareableURLItem(url: url)
                    }
                }
            } label: {
                Label("导出 / 分享 PDF（含手写笔记）...", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) {
                entryPendingDeletion = doc
            } label: {
                Label("从电子纸删除...", systemImage: "trash")
            }
        }
    }

    private var emptyDocumentsRow: some View {
        VStack(spacing: 10) {
            Text(vm.isConnected ? "当前位置暂无 PDF 文档" : "连接电子纸后将显示书库列表")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if vm.isConnected {
                Button {
                    triggerPDFImportFlow()
                } label: {
                    Label("从手机文件导入 PDF 并打开", systemImage: "doc.badge.plus")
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
                showSettingsSheet = true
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
                    Text("未连接")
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
            return "匹配的书籍 (\(count))"
        }
        return vm.libraryScope == .folders ? "当前文件夹书籍 (\(count))" : "全部书籍 (\(count))"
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
            .navigationTitle("移动「\(entry.entryName)」到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { entryPendingMove = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif

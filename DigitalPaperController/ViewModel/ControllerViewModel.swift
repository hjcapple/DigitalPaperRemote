import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
public final class ControllerViewModel: ObservableObject {
    public enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case connected(DPTConnectionEndpoint)
        case failed(String)
    }

    public enum ClickFlashSide: Equatable {
        case left
        case right
    }

    // MARK: - Published UI State

    @Published public var connectionState: ConnectionState = .disconnected
    @Published public var deviceModelName: String = "DPT-RP1"
    @Published public var firmwareVersion: String = ""
    @Published public var serialNumber: String = ""
    @Published public var battery: DPTBatteryStatus?
    @Published public var storage: DPTStorageStatus?
    @Published public var standbyTimeout: DPTStandbyTimeout = .sixtyMinutes

    @Published public var viewingPanes: [DPTViewingPane] = []
    @Published public var selectedPaneIndex: Int = 0
    @Published public var orientation: String = "portlait"

    @Published public var activeDocumentId: String?
    @Published public var activeDocumentTitle: String = "未打开文档"
    @Published public var activeDocumentPath: String = ""
    @Published public var currentPage: Int = 1
    @Published public var totalPages: Int = 1

    @Published public var entries: [DPTEntry] = []
    @Published public var searchQuery: String = ""

    @Published public var screenImage: NSImage?
    @Published public var isRefreshingScreen: Bool = false
    @Published public var isBusyDocumentOp: Bool = false
    @Published public var statusBanner: String = "准备连接索尼电子纸..."
    @Published public var lastActionLatencyMs: Int?
    @Published public var clickFlash: ClickFlashSide?

    // MARK: - User Preferences

    @Published public var autoMirrorScreen: Bool {
        didSet {
            UserDefaults.standard.set(autoMirrorScreen, forKey: "dpt.autoMirrorScreen")
            if autoMirrorScreen {
                Task { await refreshScreenImage() }
            }
        }
    }

    @Published public var readingDirection: ReadingDirection {
        didSet { UserDefaults.standard.set(readingDirection.rawValue, forKey: "dpt.readingDirection") }
    }

    @Published public var pageStep: Int {
        didSet { UserDefaults.standard.set(pageStep, forKey: "dpt.pageStep") }
    }

    @Published public var scrollWheelTurnsPage: Bool {
        didSet { UserDefaults.standard.set(scrollWheelTurnsPage, forKey: "dpt.scrollWheelTurnsPage") }
    }

    @Published public var wifiHostFallback: String {
        didSet { UserDefaults.standard.set(wifiHostFallback, forKey: "dpt.wifiHostFallback") }
    }

    @Published public var customCredentialDir: String {
        didSet { UserDefaults.standard.set(customCredentialDir, forKey: "dpt.customCredentialDir") }
    }

    // MARK: - Private Runtime State

    private let client = DPTClient()
    private var pendingPageTarget: (docId: String, page: Int)?
    private var isDrainingPageTurns = false
    private var postTurnSyncTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var flashClearTask: Task<Void, Never>?
    private var lastScrollTurnTime: Date = .distantPast

    public init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "dpt.autoMirrorScreen") == nil {
            self.autoMirrorScreen = true
        } else {
            self.autoMirrorScreen = defaults.bool(forKey: "dpt.autoMirrorScreen")
        }
        let dirRaw = defaults.string(forKey: "dpt.readingDirection") ?? ReadingDirection.leftToRight.rawValue
        self.readingDirection = ReadingDirection(rawValue: dirRaw) ?? .leftToRight
        let savedStep = defaults.integer(forKey: "dpt.pageStep")
        self.pageStep = savedStep > 0 ? savedStep : 1
        self.scrollWheelTurnsPage = defaults.bool(forKey: "dpt.scrollWheelTurnsPage")
        self.wifiHostFallback = defaults.string(forKey: "dpt.wifiHostFallback") ?? "digitalpaper.local"
        self.customCredentialDir = defaults.string(forKey: "dpt.customCredentialDir") ?? ""
    }

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    public var filteredDocuments: [DPTEntry] {
        let docs = entries.filter { $0.isDocument }
        let sorted = docs.sorted { a, b in
            let ra = a.readingDate ?? a.modifiedDate ?? a.createdDate ?? ""
            let rb = b.readingDate ?? b.modifiedDate ?? b.createdDate ?? ""
            if ra != rb { return ra > rb }
            return a.entryPath.localizedStandardCompare(b.entryPath) == .orderedAscending
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.entryName.localizedCaseInsensitiveContains(q) ||
            $0.entryPath.localizedCaseInsensitiveContains(q) ||
            ($0.title?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    // MARK: - Lifecycle & Auto Discovery

    public func start() {
        guard monitorTask == nil else { return }
        Task {
            await connectAutomatically()
        }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self else { break }
                await self.periodicHealthCheck()
            }
        }
    }

    public func connectAutomatically() async {
        if case .connecting = connectionState { return }
        connectionState = .connecting("正在检测 USB / 网络上的索尼电子纸...")
        statusBanner = "正在检测索尼电子纸连接..."

        let credDir = customCredentialDir.isEmpty ? nil : customCredentialDir

        // Step 1: Switch CDC-ACM serial mode -> CDC-ECM Ethernet mode if needed
        let switched = await Task.detached(priority: .userInitiated) {
            DPTUsbDiscovery.switchSerialDevicesToEthernetIfNeeded()
        }.value

        if switched {
            connectionState = .connecting("已发送 USB 网卡切换指令，等待接口就绪...")
            try? await Task.sleep(nanoseconds: 2_200_000_000)
        }

        // Step 2: Try USB Ethernet endpoints first (lowest latency ~2ms)
        let usbEndpoints = await Task.detached(priority: .userInitiated) {
            DPTUsbDiscovery.discoverUSBEndpoints()
        }.value

        for ep in usbEndpoints {
            connectionState = .connecting("正在通过 \(ep.displaySummary) 连接...")
            if await tryConnectEndpoint(ep, credDir: credDir) {
                return
            }

            // Warm up macOS NDP neighbor cache if cold, and also check any peer link-local IPv6
            if let iface = ep.bsdInterface {
                let peers = await Task.detached(priority: .userInitiated) {
                    DPTUsbDiscovery.warmUpNDPAndListPeerIPv6(bsdInterface: iface)
                }.value

                if await tryConnectEndpoint(ep, credDir: credDir) {
                    return
                }
                for peer in peers where peer != ep.host {
                    let altEp = DPTConnectionEndpoint(
                        transport: .usb,
                        host: peer,
                        bsdInterface: iface,
                        usbSerialNumber: ep.usbSerialNumber,
                        productName: ep.productName
                    )
                    if await tryConnectEndpoint(altEp, credDir: credDir) {
                        return
                    }
                }
            }
        }

        // Step 3: Fallback to Wi-Fi / Bonjour (`digitalpaper.local` or custom host)
        let hostTrimmed = wifiHostFallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hostTrimmed.isEmpty {
            let wifiEp = DPTConnectionEndpoint(
                transport: .wifi,
                host: hostTrimmed,
                bsdInterface: nil,
                usbSerialNumber: nil,
                productName: "Digital Paper"
            )
            connectionState = .connecting("未检测到 USB 网卡，尝试通过 \(hostTrimmed) 连接...")
            if await tryConnectEndpoint(wifiEp, credDir: credDir) {
                return
            }
        }

        connectionState = .failed("未检测到设备。请确认数据线已连接且电子纸处于开机（非关机）状态。")
        statusBanner = "连接失败：请检查 USB 数据线，或按一下电子纸顶部的实体电源键唤醒设备。"
    }

    private func tryConnectEndpoint(_ ep: DPTConnectionEndpoint, credDir: String?) async -> Bool {
        do {
            let regInfo = try await client.connect(to: ep, customCredentialDir: credDir)
            self.deviceModelName = regInfo.modelName ?? ep.productName
            self.serialNumber = regInfo.serialNumber ?? ep.usbSerialNumber ?? ""
            self.connectionState = .connected(ep)
            self.statusBanner = "已连接 \(self.deviceModelName) · \(ep.displaySummary)"

            await refreshAllState(includeScreenshot: autoMirrorScreen)
            return true
        } catch {
            return false
        }
    }

    private func periodicHealthCheck() async {
        switch connectionState {
        case .connected:
            let alive = await client.ping()
            if !alive {
                await client.disconnect()
                connectionState = .disconnected
                statusBanner = "连接已断开，正在尝试自动重连..."
                await connectAutomatically()
            } else {
                // Lightweight sync of battery & current viewing when idle
                if !isDrainingPageTurns && pendingPageTarget == nil {
                    await refreshDeviceMetadata()
                    await syncCurrentViewingIfIdle()
                }
            }
        case .disconnected, .failed:
            let usbFound = await Task.detached(priority: .utility) {
                if DPTUsbDiscovery.switchSerialDevicesToEthernetIfNeeded() {
                    return true
                }
                return !DPTUsbDiscovery.discoverUSBEndpoints().isEmpty
            }.value
            if usbFound {
                await connectAutomatically()
            }
        case .connecting:
            break
        }
    }

    // MARK: - Refresh State

    public func refreshAllState(includeScreenshot: Bool = true) async {
        guard isConnected else { return }
        async let metaTask: Void = refreshDeviceMetadata()
        async let viewingTask: Void = syncCurrentViewingIfIdle()
        async let docsTask: Void = refreshDocumentList()
        _ = await (metaTask, viewingTask, docsTask)

        if includeScreenshot {
            await refreshScreenImage()
        }
    }

    public func refreshDeviceMetadata() async {
        guard isConnected else { return }
        if let fw = try? await client.getFirmwareVersion() {
            self.firmwareVersion = fw.value
            if let model = fw.modelName, !model.isEmpty {
                self.deviceModelName = model
            }
        }
        if let bat = try? await client.getBatteryStatus() {
            self.battery = bat
        }
        if let st = try? await client.getStorageStatus() {
            self.storage = st
        }
        if let timeoutRaw = try? await client.getStandbyTimeout(),
           let parsed = DPTStandbyTimeout(rawValue: timeoutRaw) {
            self.standbyTimeout = parsed
        }
    }

    public func syncCurrentViewingIfIdle() async {
        guard isConnected else { return }
        guard !isDrainingPageTurns, pendingPageTarget == nil else { return }
        guard let viewing = try? await client.getCurrentViewing() else { return }

        if let orient = viewing.orientation, !orient.isEmpty {
            self.orientation = orient
        }
        let panes = viewing.views ?? []
        self.viewingPanes = panes

        if panes.isEmpty {
            // Keep previously active document if user wants to re-open it, or mark idle if none
            if activeDocumentId == nil {
                activeDocumentTitle = "当前电子纸停留在主界面 / 列表（请从左侧点击一本书打开）"
            }
            return
        }

        if selectedPaneIndex >= panes.count {
            selectedPaneIndex = 0
        }
        applyPaneState(panes[selectedPaneIndex])
    }

    public func selectViewingPane(at index: Int) {
        guard viewingPanes.indices.contains(index) else { return }
        selectedPaneIndex = index
        applyPaneState(viewingPanes[index])
    }

    private func applyPaneState(_ pane: DPTViewingPane) {
        activeDocumentId = pane.entryId
        activeDocumentTitle = pane.displayName
        activeDocumentPath = pane.entryPath ?? ""
        totalPages = pane.totalPageInt
        currentPage = min(max(1, pane.currentPageInt), totalPages)
    }

    public func refreshDocumentList() async {
        guard isConnected else { return }
        if let list = try? await client.listAllEntries() {
            self.entries = list
        }
    }

    public func refreshScreenImage() async {
        guard isConnected else { return }
        isRefreshingScreen = true
        defer { isRefreshingScreen = false }

        do {
            let jpegData = try await client.takeScreenshotJPEG()
            if let img = NSImage(data: jpegData) {
                self.screenImage = img
            }
        } catch {
            statusBanner = "获取屏幕画面失败（若设备已休眠，请按一下电子纸电源键唤醒）"
        }
    }

    // MARK: - Mouse & Keyboard Page Turning

    /// Left-click on the interactive canvas: left 36% vs right 64% (or flipped in right-to-left manga mode).
    public func handleCanvasLeftClick(normalizedX: Double) {
        let clampedX = min(max(0.0, normalizedX), 1.0)
        switch readingDirection {
        case .leftToRight:
            if clampedX < 0.36 {
                triggerFlash(.left)
                previousPage()
            } else {
                triggerFlash(.right)
                nextPage()
            }
        case .rightToLeft:
            if clampedX < 0.64 {
                triggerFlash(.left)
                nextPage()
            } else {
                triggerFlash(.right)
                previousPage()
            }
        }
    }

    /// Right-click anywhere on the interactive canvas turns to the previous page (convenient one-spot mouse operation).
    public func handleCanvasRightClick() {
        let prevVisualSide: ClickFlashSide = (readingDirection == .leftToRight) ? .left : .right
        triggerFlash(prevVisualSide)
        previousPage()
    }

    public func handleScrollWheel(deltaY: CGFloat) {
        guard scrollWheelTurnsPage else { return }
        guard abs(deltaY) >= 1.5 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastScrollTurnTime) >= 0.38 else { return }
        lastScrollTurnTime = now

        if deltaY < 0 {
            nextPage()
        } else {
            previousPage()
        }
    }

    private func triggerFlash(_ side: ClickFlashSide) {
        clickFlash = side
        flashClearTask?.cancel()
        flashClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            if !Task.isCancelled {
                self?.clickFlash = nil
            }
        }
    }

    public func nextPage() {
        stepPage(by: pageStep)
    }

    public func previousPage() {
        stepPage(by: -pageStep)
    }

    public func stepPage(by delta: Int) {
        jumpToPage(currentPage + delta)
    }

    public func firstPage() {
        jumpToPage(1)
    }

    public func lastPage() {
        jumpToPage(totalPages)
    }

    public func jumpToPage(_ target: Int) {
        guard isConnected else {
            statusBanner = "尚未连接设备，无法翻页"
            return
        }

        // If no active document is cached yet, try picking most recently read document or ask user
        guard let docId = activeDocumentId else {
            if let mostRecent = filteredDocuments.first {
                Task {
                    await openEntryOnDevice(mostRecent, atLastPage: true)
                }
            } else {
                statusBanner = "当前没有打开的文档，请在左侧文档列表中点击一本书打开"
            }
            return
        }

        let bounded = min(max(1, target), max(1, totalPages))
        currentPage = bounded
        statusBanner = "正在跳转第 \(bounded) / \(totalPages) 页..."

        pendingPageTarget = (docId: docId, page: bounded)
        postTurnSyncTask?.cancel()

        if !isDrainingPageTurns {
            Task { await drainPendingPageTurns() }
        }
    }

    private func drainPendingPageTurns() async {
        guard !isDrainingPageTurns else { return }
        isDrainingPageTurns = true
        defer { isDrainingPageTurns = false }

        while let target = pendingPageTarget {
            pendingPageTarget = nil
            let t0 = Date()
            do {
                try await client.openDocument(documentId: target.docId, page: target.page)
                let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                self.lastActionLatencyMs = elapsed
                self.statusBanner = "第 \(target.page) / \(totalPages) 页 · 指令已送达 (\(elapsed) ms)"
            } catch {
                self.statusBanner = "翻页失败: \(error.localizedDescription)"
            }
        }

        schedulePostTurnSync(delayMs: 430)
    }

    private func schedulePostTurnSync(delayMs: UInt64) {
        postTurnSyncTask?.cancel()
        postTurnSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            guard !self.isDrainingPageTurns, self.pendingPageTarget == nil else { return }

            if self.autoMirrorScreen {
                await self.refreshScreenImage()
            }
            await self.syncCurrentViewingIfIdle()
        }
    }

    // MARK: - Document Library Operations

    public func openEntryOnDevice(_ entry: DPTEntry, atLastPage: Bool = true) async {
        guard isConnected, entry.isDocument else { return }
        let page = atLastPage ? entry.currentPageInt : 1

        activeDocumentId = entry.entryId
        activeDocumentTitle = entry.entryName
        activeDocumentPath = entry.entryPath
        totalPages = entry.totalPageInt
        currentPage = min(max(1, page), totalPages)
        statusBanner = "正在电子纸上打开《\(entry.entryName)》第 \(currentPage) 页..."

        let t0 = Date()
        do {
            try await client.openDocument(documentId: entry.entryId, page: currentPage)
            let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
            lastActionLatencyMs = elapsed
            statusBanner = "已在电子纸打开《\(entry.entryName)》第 \(currentPage) / \(totalPages) 页"
            schedulePostTurnSync(delayMs: 650)
        } catch {
            statusBanner = "打开文档失败: \(error.localizedDescription)"
        }
    }

    public func promptAndUploadPDF() {
        let panel = NSOpenPanel()
        panel.title = "选择要发送到索尼电子纸的 PDF 文档"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            Task {
                await uploadAndOpenPDFs(urls: panel.urls)
            }
        }
    }

    public func uploadAndOpenPDFs(urls: [URL]) async {
        let pdfURLs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfURLs.isEmpty, isConnected else { return }

        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        var lastUploadedId: String?
        for url in pdfURLs {
            statusBanner = "正在上传《\(url.lastPathComponent)》到电子纸..."
            do {
                let docId = try await client.uploadPDF(fileURL: url)
                lastUploadedId = docId
            } catch {
                statusBanner = "上传《\(url.lastPathComponent)》失败: \(error.localizedDescription)"
                return
            }
        }

        await refreshDocumentList()
        await refreshDeviceMetadata()

        if let docId = lastUploadedId {
            if let uploadedEntry = entries.first(where: { $0.entryId == docId }) {
                await openEntryOnDevice(uploadedEntry, atLastPage: false)
            } else {
                try? await client.openDocument(documentId: docId, page: 1)
                schedulePostTurnSync(delayMs: 700)
            }
        }
    }

    public func exportDocumentToMac(_ entry: DPTEntry) {
        let panel = NSSavePanel()
        panel.title = "导出电子纸文档（含手写批注）"
        panel.nameFieldStringValue = entry.entryName.hasSuffix(".pdf") ? entry.entryName : "\(entry.entryName).pdf"
        panel.allowedContentTypes = [.pdf]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            isBusyDocumentOp = true
            defer { isBusyDocumentOp = false }
            statusBanner = "正在从电子纸下载《\(entry.entryName)》..."
            do {
                let data = try await client.downloadDocumentPDF(documentId: entry.entryId)
                try data.write(to: dstURL, options: .atomic)
                statusBanner = "已导出《\(entry.entryName)》到 \(dstURL.path)"
            } catch {
                statusBanner = "导出失败: \(error.localizedDescription)"
            }
        }
    }

    public func deleteDocumentFromDevice(_ entry: DPTEntry) async {
        guard isConnected, entry.isDocument else { return }
        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        do {
            try await client.deleteDocument(documentId: entry.entryId)
            statusBanner = "已从电子纸删除《\(entry.entryName)》"
            await refreshDocumentList()
            await refreshDeviceMetadata()
            await syncCurrentViewingIfIdle()
        } catch {
            statusBanner = "删除失败: \(error.localizedDescription)"
        }
    }

    // MARK: - Device Settings & Utilities

    public func updateStandbyTimeout(_ newTimeout: DPTStandbyTimeout) async {
        guard isConnected else { return }
        standbyTimeout = newTimeout
        do {
            try await client.setStandbyTimeout(newTimeout.rawValue)
            statusBanner = "已将电子纸自动休眠时间设为：\(newTimeout.label)"
        } catch {
            statusBanner = "修改休眠设置失败: \(error.localizedDescription)"
        }
    }

    public func syncDeviceClock() async {
        guard isConnected else { return }
        do {
            try await client.syncDateTime()
            statusBanner = "已将电子纸系统时间与 Mac 同步"
        } catch {
            statusBanner = "时间同步失败: \(error.localizedDescription)"
        }
    }

    public func saveHighResScreenshotPNG() {
        guard isConnected else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DPT_\(formatter.string(from: Date())).png"

        let panel = NSSavePanel()
        panel.title = "保存电子纸高清 PNG 截图 (1650×2200)"
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.png]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            statusBanner = "正在获取 1650×2200 高清 PNG 截图..."
            do {
                let pngData = try await client.takeScreenshotPNG()
                try pngData.write(to: dstURL, options: .atomic)
                if let img = NSImage(data: pngData) {
                    self.screenImage = img
                }
                statusBanner = "已保存高清截图至 \(dstURL.lastPathComponent)"
            } catch {
                statusBanner = "截图保存失败: \(error.localizedDescription)"
            }
        }
    }

    public func chooseCredentialFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择包含 deviceid.dat 和 privatekey.dat 的目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = DPTAuthStore.officialAppSupportDirectory

        if panel.runModal() == .OK, let url = panel.url {
            customCredentialDir = url.path
            Task { await connectAutomatically() }
        }
    }
}

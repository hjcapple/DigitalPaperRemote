#if os(macOS)
import AppKit
public typealias PlatformImage = NSImage
#else
import UIKit
public typealias PlatformImage = UIImage
#endif
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
public final class ControllerViewModel: ObservableObject {
    public enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case needsPairing(DPTConnectionEndpoint, DPTRegisterInfo)
        case connected(DPTConnectionEndpoint)
        case failed(String)
    }

    public enum PairingStage: Equatable {
        case idle
        case searchingDevice
        case awaitingPIN(deviceTitle: String)
        case submittingPIN
        case failed(String)
    }

    public enum ClickFlashSide: Equatable {
        case left
        case right
    }

    public enum LibrarySortOrder: String, CaseIterable, Identifiable {
        case recentlyRead = "recent"
        case nameAsc = "name"
        case recentlyModified = "modified"
        case pageCountDesc = "pages"

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .recentlyRead: return String(localized: "按最近阅读")
            case .nameAsc: return String(localized: "按书名排序")
            case .recentlyModified: return String(localized: "按修改时间")
            case .pageCountDesc: return String(localized: "按总页数")
            }
        }
    }

    public enum LibraryScope: String, CaseIterable, Identifiable {
        case allBooks = "all"
        case folders = "folders"

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .allBooks: return String(localized: "全部书籍")
            case .folders: return String(localized: "按文件夹")
            }
        }
    }

    // MARK: - Published UI State

    @Published public var connectionState: ConnectionState = .disconnected
    @Published public var deviceModelName: String = "DPT-RP1"
    @Published public var firmwareVersion: String = ""
    @Published public var serialNumber: String = ""
    @Published public var ownerName: String = ""
    @Published public var battery: DPTBatteryStatus?
    @Published public var storage: DPTStorageStatus?
    @Published public var standbyTimeout: DPTStandbyTimeout = .sixtyMinutes
    @Published public var activeCredentialInfo: DPTCredentials?

    @Published public var viewingPanes: [DPTViewingPane] = []
    @Published public var selectedPaneIndex: Int = 0
    @Published public var orientation: String = "portlait"

    @Published public var activeDocumentId: String?
    @Published public var activeDocumentTitle: String = String(localized: "未打开文档")
    @Published public var activeDocumentPath: String = ""
    @Published public var currentPage: Int = 1
    @Published public var totalPages: Int = 1

    @Published public var entries: [DPTEntry] = []
    @Published public var searchQuery: String = ""
    @Published public var selectedSidebarEntryId: String?
    @Published public var focusPageJumpTrigger: Int = 0
    @Published public var newFolderPromptTrigger: Int = 0
    @Published public var showTOCInspector: Bool = false {
        didSet {
            UserDefaults.standard.set(showTOCInspector, forKey: "dpt.showTOCInspector")
            if showTOCInspector {
                Task { await loadTOCForActiveDocumentIfNeeded() }
            }
        }
    }
    @Published public var libraryScope: LibraryScope = .allBooks {
        didSet { UserDefaults.standard.set(libraryScope.rawValue, forKey: "dpt.libraryScope") }
    }
    @Published public var currentFolderId: String = "root"
    @Published public var librarySortOrder: LibrarySortOrder = .recentlyRead {
        didSet { UserDefaults.standard.set(librarySortOrder.rawValue, forKey: "dpt.librarySortOrder") }
    }

    // MARK: - PDF Table of Contents (TOC) State

    @Published public var tocItems: [DPTTocItem] = []
    @Published public var tocLoadedDocumentId: String?
    @Published public var isLoadingTOC: Bool = false
    @Published public var tocSearchQuery: String = ""
    @Published public var tocErrorMessage: String?

    // MARK: - Power Action Confirmation State

    @Published public var pendingPowerAction: DPTPowerAction?

    @Published public var screenImage: PlatformImage?
    @Published public var isRefreshingScreen: Bool = false
    @Published public var isBusyDocumentOp: Bool = false
    @Published public var statusBanner: String = String(localized: "准备连接索尼电子纸...")
    @Published public var lastActionLatencyMs: Int?
    @Published public var clickFlash: ClickFlashSide?

    // MARK: - Standalone Pairing State

    @Published public var showPairingSheet: Bool = false
    @Published public var pairingStage: PairingStage = .idle
    @Published public var pairingStatusMessage: String = String(localized: "正在检测电子纸设备...")
    @Published public var pairingPINInput: String = ""
    @Published public var pairingErrorMessage: String?

    // MARK: - Standalone Wi-Fi State

    @Published public var showWifiSheet: Bool = false
    @Published public var wifiEnabled: Bool = false
    @Published public var wifiCurrentState: DPTWifiState?
    @Published public var wifiAccessPoints: [DPTWifiAccessPoint] = []
    @Published public var savedWifiSSIDs: Set<String> = []
    @Published public var isScanningWifi: Bool = false
    @Published public var wifiStatusMessage: String?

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

    @Published public var keepPhoneAwakeInReader: Bool = true {
        didSet { UserDefaults.standard.set(keepPhoneAwakeInReader, forKey: "dpt.keepPhoneAwakeInReader") }
    }

    // MARK: - Private Runtime State

    private let client = DPTClient()
    private var activePairingSession: DPTPendingPairingSession?
    private var pendingPageTarget: (docId: String, page: Int)?
    private var isDrainingPageTurns = false
    private var isSyncingPostTurn = false
    private var pageTurnGeneration: UInt64 = 0
    private var lastScreenJPEGData: Data?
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
        let sortRaw = defaults.string(forKey: "dpt.librarySortOrder") ?? LibrarySortOrder.recentlyRead.rawValue
        self.librarySortOrder = LibrarySortOrder(rawValue: sortRaw) ?? .recentlyRead
        let scopeRaw = defaults.string(forKey: "dpt.libraryScope") ?? LibraryScope.allBooks.rawValue
        self.libraryScope = LibraryScope(rawValue: scopeRaw) ?? .allBooks
        self.showTOCInspector = defaults.bool(forKey: "dpt.showTOCInspector")
        if defaults.object(forKey: "dpt.keepPhoneAwakeInReader") == nil {
            self.keepPhoneAwakeInReader = true
        } else {
            self.keepPhoneAwakeInReader = defaults.bool(forKey: "dpt.keepPhoneAwakeInReader")
        }
    }

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    /// Clean title for the unified macOS window titlebar (like Apple Preview).
    public var windowDisplayTitle: String {
        guard activeDocumentId != nil else {
            return isConnected ? deviceModelName : "Digital Paper"
        }
        var title = activeDocumentTitle
        while title.lowercased().hasSuffix(".pdf.pdf") {
            title = String(title.dropLast(4))
        }
        return title
    }

    /// Concise subtitle for the unified macOS window titlebar.
    public var windowDisplaySubtitle: String {
        if isBusyDocumentOp {
            return statusBanner
        }
        switch connectionState {
        case .connected(let ep):
            var parts: [String] = []
            if activeDocumentId != nil {
                parts.append(String(localized: "第 \(currentPage) / \(totalPages) 页"))
            }
            var devPart = "\(deviceModelName) (\(ep.transport.rawValue)"
            if let lvl = battery?.levelInt {
                devPart += " \(lvl)%\(battery?.isCharging == true ? "⚡" : "")"
            }
            devPart += ")"
            parts.append(devPart)
            if let ms = lastActionLatencyMs {
                parts.append("\(ms) ms")
            }
            return parts.joined(separator: " · ")
        case .connecting(let msg):
            return msg
        case .needsPairing:
            return String(localized: "设备尚未配对，请完成 PIN 码配对")
        case .disconnected:
            return String(localized: "未连接设备")
        case .failed:
            return statusBanner
        }
    }

    public var filteredDocuments: [DPTEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseDocs: [DPTEntry]
        if libraryScope == .folders && q.isEmpty {
            baseDocs = entries.filter { $0.isDocument && ($0.parentFolderId ?? "root") == currentFolderId }
        } else {
            baseDocs = entries.filter { $0.isDocument }
        }

        let sorted = baseDocs.sorted { a, b in
            switch librarySortOrder {
            case .recentlyRead:
                let ra = a.readingDate ?? a.modifiedDate ?? a.createdDate ?? ""
                let rb = b.readingDate ?? b.modifiedDate ?? b.createdDate ?? ""
                if ra != rb { return ra > rb }
                return a.entryName.localizedStandardCompare(b.entryName) == .orderedAscending
            case .nameAsc:
                return a.entryName.localizedStandardCompare(b.entryName) == .orderedAscending
            case .recentlyModified:
                let ma = a.modifiedDate ?? a.createdDate ?? ""
                let mb = b.modifiedDate ?? b.createdDate ?? ""
                if ma != mb { return ma > mb }
                return a.entryName.localizedStandardCompare(b.entryName) == .orderedAscending
            case .pageCountDesc:
                if a.totalPageInt != b.totalPageInt { return a.totalPageInt > b.totalPageInt }
                return a.entryName.localizedStandardCompare(b.entryName) == .orderedAscending
            }
        }
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.entryName.localizedCaseInsensitiveContains(q) ||
            $0.entryPath.localizedCaseInsensitiveContains(q) ||
            ($0.title?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    public var allFolders: [DPTEntry] {
        entries
            .filter { $0.isFolder }
            .sorted { $0.entryPath.localizedStandardCompare($1.entryPath) == .orderedAscending }
    }

    public var subfoldersInCurrentFolder: [DPTEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            return allFolders.filter {
                $0.entryName.localizedCaseInsensitiveContains(q) ||
                $0.entryPath.localizedCaseInsensitiveContains(q)
            }
        }
        guard libraryScope == .folders else { return [] }
        return allFolders.filter { ($0.parentFolderId ?? "root") == currentFolderId }
    }

    public var currentFolderBreadcrumbs: [(id: String, name: String)] {
        var trail: [(id: String, name: String)] = []
        var cursorId: String? = currentFolderId
        var visited = Set<String>()

        while let cid = cursorId, cid != "root", !visited.contains(cid) {
            visited.insert(cid)
            if let folder = entries.first(where: { $0.isFolder && $0.entryId == cid }) {
                trail.append((id: folder.entryId, name: folder.entryName))
                cursorId = folder.parentFolderId
            } else {
                break
            }
        }
        trail.reverse()
        return [("root", String(localized: "根目录"))] + trail
    }

    public func childCount(inFolder folderId: String) -> Int {
        entries.filter { ($0.parentFolderId ?? "root") == folderId }.count
    }

    public func validMoveTargets(for entry: DPTEntry) -> [(id: String, title: String)] {
        var targets: [(id: String, title: String)] = [("root", String(localized: "Document/ (根目录)"))]
        for folder in allFolders {
            if entry.isFolder {
                if folder.entryId == entry.entryId { continue }
                let selfPrefix = entry.entryPath.hasSuffix("/") ? entry.entryPath : (entry.entryPath + "/")
                if folder.entryPath.hasPrefix(selfPrefix) { continue }
            }
            if folder.entryId == (entry.parentFolderId ?? "root") { continue }
            targets.append((id: folder.entryId, title: folder.entryPath))
        }
        if (entry.parentFolderId ?? "root") == "root" {
            targets.removeAll { $0.id == "root" }
        }
        return targets
    }

    public var filteredTocItems: [DPTTocItem] {
        let q = tocSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return tocItems }

        func filterTree(_ list: [DPTTocItem]) -> [DPTTocItem] {
            var out: [DPTTocItem] = []
            for item in list {
                let matchedChildren = item.children.map { filterTree($0) } ?? []
                if item.title.localizedCaseInsensitiveContains(q) || !matchedChildren.isEmpty {
                    out.append(
                        DPTTocItem(
                            id: item.id,
                            title: item.title,
                            pageNumber: item.pageNumber,
                            level: item.level,
                            children: matchedChildren.isEmpty ? nil : matchedChildren
                        )
                    )
                }
            }
            return out
        }

        return filterTree(tocItems)
    }

    public var activeTocItemId: UUID? {
        DPTPDFTocExtractor.activeTocItemId(in: tocItems, forPage: currentPage)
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

    /// Discovers candidate endpoints:
    /// - macOS: USB CDC-ECM first (with CDC-ACM switching & NDP warmup), then Bonjour / configured Wi-Fi host.
    /// - iOS: Configured custom Wi-Fi IP/host + Bonjour (`_digitalpaper._tcp`) local network discovery + `digitalpaper.local`.
    private func discoverCandidateEndpoints() async -> [DPTConnectionEndpoint] {
        var candidates: [DPTConnectionEndpoint] = []

        #if os(macOS)
        let switched = await Task.detached(priority: .userInitiated) {
            DPTUsbDiscovery.switchSerialDevicesToEthernetIfNeeded()
        }.value

        if switched {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
        }

        let usbEndpoints = await Task.detached(priority: .userInitiated) {
            DPTUsbDiscovery.discoverUSBEndpoints()
        }.value

        for ep in usbEndpoints {
            candidates.append(ep)
            if let iface = ep.bsdInterface {
                let peers = await Task.detached(priority: .userInitiated) {
                    DPTUsbDiscovery.warmUpNDPAndListPeerIPv6(bsdInterface: iface)
                }.value
                for peer in peers where peer != ep.host {
                    candidates.append(
                        DPTConnectionEndpoint(
                            transport: .usb,
                            host: peer,
                            bsdInterface: iface,
                            usbSerialNumber: ep.usbSerialNumber,
                            productName: ep.productName
                        )
                    )
                }
            }
        }
        #endif

        var wifiHosts: [String] = []
        let hostTrimmed = wifiHostFallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hostTrimmed.isEmpty && hostTrimmed != "digitalpaper.local" {
            wifiHosts.append(hostTrimmed)
        }

        // If no USB device is already found (always true on iPhone), also discover via Bonjour `_digitalpaper._tcp`
        if candidates.isEmpty {
            let bonjourHosts = await DPTBonjourDiscovery.discoverWiFiHosts(timeout: 1.8)
            for h in bonjourHosts where !wifiHosts.contains(h) {
                wifiHosts.append(h)
            }
        }

        if !hostTrimmed.isEmpty && !wifiHosts.contains(hostTrimmed) {
            wifiHosts.append(hostTrimmed)
        }
        if !wifiHosts.contains("digitalpaper.local") {
            wifiHosts.append("digitalpaper.local")
        }

        for host in wifiHosts {
            candidates.append(
                DPTConnectionEndpoint(
                    transport: .wifi,
                    host: host,
                    bsdInterface: nil,
                    usbSerialNumber: nil,
                    productName: "Digital Paper"
                )
            )
        }

        return candidates
    }

    public func connectAutomatically(explicitCredentials: DPTCredentials? = nil) async {
        if showPairingSheet { return }
        if case .connecting = connectionState { return }
        #if os(macOS)
        connectionState = .connecting(String(localized: "正在检测 USB / Wi-Fi 上的索尼电子纸..."))
        #else
        connectionState = .connecting(String(localized: "正在局域网 Wi-Fi 中搜索索尼电子纸..."))
        #endif
        statusBanner = String(localized: "正在连接索尼电子纸...")

        let credDir = customCredentialDir.isEmpty ? nil : customCredentialDir
        let candidates = await discoverCandidateEndpoints()

        for ep in candidates {
            connectionState = .connecting(String(localized: "正在通过 \(ep.displaySummary) 连接..."))
            do {
                let regInfo = try await client.connect(
                    to: ep,
                    explicitCredentials: explicitCredentials,
                    customCredentialDir: credDir
                )
                self.deviceModelName = regInfo.modelName ?? ep.productName
                self.serialNumber = regInfo.serialNumber ?? ep.usbSerialNumber ?? ""
                self.activeCredentialInfo = await client.activeCredentials()
                self.connectionState = .connected(ep)
                self.statusBanner = String(localized: "已连接 \(self.deviceModelName) · \(ep.displaySummary)")

                await refreshAllState(includeScreenshot: autoMirrorScreen)
                return
            } catch let DPTClientError.pairingRequired(targetEp, info) {
                self.deviceModelName = info.modelName ?? targetEp.productName
                self.serialNumber = info.serialNumber ?? targetEp.usbSerialNumber ?? ""
                self.connectionState = .needsPairing(targetEp, info)
                self.statusBanner = String(localized: "检测到未配对的电子纸 \(self.deviceModelName)，请完成首次 PIN 码配对")
                await openPairingWizard(preferredEndpoint: targetEp)
                return
            } catch {
                continue
            }
        }

        #if os(macOS)
        connectionState = .failed(String(localized: "未检测到设备。请确认数据线已连接或与电子纸处于同一 Wi-Fi 且设备已开机。"))
        statusBanner = String(localized: "连接失败：请检查数据线 / Wi-Fi，或按一下电子纸顶部电源键唤醒。")
        #else
        connectionState = .failed(String(localized: "未在当前 Wi-Fi 找到电子纸。请确认手机与电子纸处于同一局域网且电子纸 Wi-Fi 已开启。"))
        statusBanner = String(localized: "未连接：请确认电子纸已连入同一 Wi-Fi 并处于唤醒状态，或在设置中输入设备 IP。")
        #endif
    }

    private func periodicHealthCheck() async {
        if showPairingSheet { return }

        switch connectionState {
        case .connected:
            let alive = await client.ping()
            if !alive {
                await client.disconnect()
                connectionState = .disconnected
                statusBanner = String(localized: "连接已断开，正在尝试自动重连...")
                await connectAutomatically()
            } else if !isDrainingPageTurns && !isSyncingPostTurn && pendingPageTarget == nil {
                await refreshDeviceMetadata()
                await syncCurrentViewingIfIdle()
            }
        case .disconnected, .failed:
            #if os(macOS)
            let usbFound = await Task.detached(priority: .utility) {
                if DPTUsbDiscovery.switchSerialDevicesToEthernetIfNeeded() {
                    return true
                }
                return !DPTUsbDiscovery.discoverUSBEndpoints().isEmpty
            }.value
            if usbFound {
                await connectAutomatically()
            }
            #endif
        case .connecting, .needsPairing:
            break
        }
    }

    // MARK: - Standalone PIN Pairing Flow (100% Independent of Official App)

    public func openPairingWizard(preferredEndpoint: DPTConnectionEndpoint? = nil) async {
        pairingPINInput = ""
        pairingErrorMessage = nil
        showPairingSheet = true
        await beginStandalonePairing(preferredEndpoint: preferredEndpoint)
    }

    public func beginStandalonePairing(preferredEndpoint: DPTConnectionEndpoint? = nil) async {
        if let existing = activePairingSession {
            await DPTPairingService.cancelPairing(session: existing)
            activePairingSession = nil
        }

        pairingStage = .searchingDevice
        pairingStatusMessage = String(localized: "正在检测电子纸并发起 PIN 码配对请求...")
        pairingErrorMessage = nil

        var targets: [DPTConnectionEndpoint] = []
        if let preferredEndpoint {
            targets.append(preferredEndpoint)
        }
        let discovered = await discoverCandidateEndpoints()
        for ep in discovered where !targets.contains(ep) {
            targets.append(ep)
        }

        for ep in targets {
            if await client.probeEndpoint(ep) != nil {
                do {
                    let session = try await DPTPairingService.beginPairing(endpoint: ep)
                    self.activePairingSession = session
                    let model = session.deviceInfo.modelName ?? ep.productName
                    let sn = session.deviceInfo.serialNumber ?? ep.usbSerialNumber ?? ""
                    let title = sn.isEmpty ? model : String(localized: "\(model) (序列号 \(sn))")
                    self.pairingStage = .awaitingPIN(deviceTitle: title)
                    return
                } catch {
                    self.pairingStage = .failed(error.localizedDescription)
                    return
                }
            }
        }

        self.pairingStage = .failed(String(localized: "未检测到可配对的电子纸设备。请检查连接正常且电子纸处于开机状态。"))
    }

    public func submitPairingPIN() async {
        guard let session = activePairingSession else { return }
        let pin = pairingPINInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty else { return }

        let savedTitle: String
        if case .awaitingPIN(let title) = pairingStage {
            savedTitle = title
        } else {
            savedTitle = session.deviceInfo.modelName ?? "DPT-RP1"
        }

        pairingStage = .submittingPIN
        pairingErrorMessage = nil

        do {
            let newCred = try await DPTPairingService.completePairing(session: session, pin: pin)
            self.activePairingSession = nil
            self.customCredentialDir = ""
            self.showPairingSheet = false
            self.pairingStage = .idle
            self.statusBanner = String(localized: "独立配对成功！正在连接并初始化电子纸...")

            // Connect with the newly registered RSA-2048 credentials & ensure initial setup flag is set
            await connectAutomatically(explicitCredentials: newCred)
            if isConnected {
                try? await client.ensureInitializedAndSyncClock()
                await refreshAllState(includeScreenshot: autoMirrorScreen)
                self.statusBanner = String(localized: "已完成独立配对与初始化，密钥已安全保存在本应用独立库中")
            }
        } catch let err as DPTPairingError {
            if case .wrongPIN = err {
                // Re-trigger PIN handshake cleanly so the user can enter a fresh PIN
                await beginStandalonePairing(preferredEndpoint: session.endpoint)
                if case .awaitingPIN = pairingStage {
                    pairingErrorMessage = err.localizedDescription
                } else {
                    pairingStage = .awaitingPIN(deviceTitle: savedTitle)
                    pairingErrorMessage = err.localizedDescription
                }
                pairingPINInput = ""
            } else {
                pairingStage = .failed(err.localizedDescription)
            }
        } catch {
            pairingStage = .failed(error.localizedDescription)
        }
    }

    public func cancelStandalonePairing() async {
        if let session = activePairingSession {
            await DPTPairingService.cancelPairing(session: session)
            activePairingSession = nil
        }
        showPairingSheet = false
        pairingStage = .idle
    }

    // MARK: - Standalone Key Backup Export & Import

    public func createBackupTemporaryFileURL() -> URL? {
        let cred = activeCredentialInfo ?? DPTAuthStore.bestCredentials(matchingSerial: serialNumber.isEmpty ? nil : serialNumber)
        guard let cred else { return nil }
        let snSuffix = cred.workspaceSerial ?? (serialNumber.isEmpty ? "backup" : serialNumber)
        let dstURL = FileManager.default.temporaryDirectory.appendingPathComponent("DigitalPaper_\(snSuffix).dptkey")
        try? DPTAuthStore.exportBackupBundle(cred, to: dstURL)
        return FileManager.default.fileExists(atPath: dstURL.path) ? dstURL : nil
    }

    public func importBackupFromSecurityScopedURL(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let imported = try DPTAuthStore.importBackup(from: url)
            self.activeCredentialInfo = imported
            self.customCredentialDir = ""
            if showPairingSheet {
                Task { await cancelStandalonePairing() }
            }
            statusBanner = String(localized: "已导入密钥到独立密钥库，正在连接电子纸...")
            Task {
                await connectAutomatically(explicitCredentials: imported)
            }
        } catch {
            if showPairingSheet {
                pairingErrorMessage = error.localizedDescription
            }
            statusBanner = String(localized: "导入密钥失败: \(error.localizedDescription)")
        }
    }

    #if os(macOS)
    public func exportKeyBackup() {
        let cred = activeCredentialInfo ?? DPTAuthStore.bestCredentials(matchingSerial: serialNumber.isEmpty ? nil : serialNumber)
        guard let cred else {
            statusBanner = String(localized: "当前没有可导出的配对密钥")
            return
        }

        let panel = NSSavePanel()
        panel.title = String(localized: "导出电子纸配对密钥备份（可用于换电脑/手机或屏幕全黑时免配对恢复）")
        let snSuffix = cred.workspaceSerial ?? (serialNumber.isEmpty ? "backup" : serialNumber)
        panel.nameFieldStringValue = "DigitalPaper_\(snSuffix).dptkey"
        panel.allowedContentTypes = [.json, .data]
        panel.allowsOtherFileTypes = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DPTAuthStore.exportBackupBundle(cred, to: url)
            statusBanner = String(localized: "已导出配对密钥备份至 \(url.lastPathComponent)")
        } catch {
            statusBanner = String(localized: "导出密钥备份失败: \(error.localizedDescription)")
        }
    }

    public func importKeyBackup() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "选择之前导出的 .dptkey 备份文件，或包含 deviceid.dat + privatekey.dat 的目录")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        importBackupFromSecurityScopedURL(url)
    }
    #endif

    // MARK: - Standalone Wi-Fi Management

    public func loadWifiOverview() async {
        guard isConnected else { return }
        wifiStatusMessage = nil
        do {
            let enabled = try await client.getWifiEnabled()
            self.wifiEnabled = enabled
            if enabled {
                await scanAndRefreshWifi()
            } else {
                self.wifiCurrentState = nil
                self.wifiAccessPoints = []
            }
        } catch {
            wifiStatusMessage = String(localized: "读取 Wi-Fi 状态失败: \(error.localizedDescription)")
        }
    }

    public func toggleDeviceWifi(enabled: Bool) async {
        guard isConnected else { return }
        wifiEnabled = enabled
        wifiStatusMessage = enabled ? String(localized: "正在开启电子纸 Wi-Fi...") : String(localized: "正在关闭电子纸 Wi-Fi...")
        do {
            try await client.setWifiEnabled(enabled)
            if enabled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await scanAndRefreshWifi()
            } else {
                wifiCurrentState = nil
                wifiAccessPoints = []
                wifiStatusMessage = String(localized: "已关闭电子纸 Wi-Fi")
            }
        } catch {
            wifiStatusMessage = String(localized: "切换 Wi-Fi 失败: \(error.localizedDescription)")
        }
    }

    public func scanAndRefreshWifi() async {
        guard isConnected, wifiEnabled else { return }
        isScanningWifi = true
        defer { isScanningWifi = false }

        if let cur = try? await client.getWifiState() {
            self.wifiCurrentState = cur
        }
        let saved = (try? await client.listRegisteredWifiAPs()) ?? []
        self.savedWifiSSIDs = Set(saved.map { $0.decodedSSID })

        do {
            let scanned = try await client.scanWifiAPs()
            // Merge saved + scanned deduplicated by SSID
            var seen = Set<String>()
            var merged: [DPTWifiAccessPoint] = []
            for ap in scanned + saved {
                let key = ap.decodedSSID
                guard !key.isEmpty, !seen.contains(key) else { continue }
                seen.insert(key)
                merged.append(ap)
            }
            self.wifiAccessPoints = merged
            self.wifiStatusMessage = String(localized: "扫描完成，共发现 \(merged.count) 个网络")
        } catch {
            self.wifiAccessPoints = saved
            self.wifiStatusMessage = String(localized: "扫描热点失败: \(error.localizedDescription)")
        }
    }

    public func connectDeviceToWifi(ssid: String, security: String, password: String) async {
        let cleanSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !cleanSSID.isEmpty else { return }
        isScanningWifi = true
        defer { isScanningWifi = false }

        wifiStatusMessage = String(localized: "正在让电子纸连接 Wi-Fi「\(cleanSSID)」...")
        do {
            try await client.registerWifiAP(ssid: cleanSSID, security: security, password: password)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if let cur = try? await client.getWifiState() {
                self.wifiCurrentState = cur
            }
            let saved = (try? await client.listRegisteredWifiAPs()) ?? []
            self.savedWifiSSIDs = Set(saved.map { $0.decodedSSID })
            wifiStatusMessage = String(localized: "已提交 Wi-Fi「\(cleanSSID)」连接配置")
        } catch {
            wifiStatusMessage = String(localized: "配置 Wi-Fi 失败: \(error.localizedDescription)")
        }
    }

    public func removeSavedWifi(ap: DPTWifiAccessPoint) async {
        guard isConnected else { return }
        do {
            try await client.deleteWifiAP(ssid: ap.decodedSSID, security: ap.security ?? "psk")
            wifiStatusMessage = String(localized: "已删除保存的网络「\(ap.decodedSSID)」")
            await scanAndRefreshWifi()
        } catch {
            wifiStatusMessage = String(localized: "删除失败: \(error.localizedDescription)")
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
        if let owner = try? await client.getOwner() {
            self.ownerName = owner
        }
        self.activeCredentialInfo = await client.activeCredentials()
    }

    public func syncCurrentViewingIfIdle() async {
        guard isConnected else { return }
        guard !isDrainingPageTurns, !isSyncingPostTurn, pendingPageTarget == nil else { return }
        guard let viewing = try? await client.getCurrentViewing() else { return }

        if let orient = viewing.orientation, !orient.isEmpty {
            self.orientation = orient
        }
        let panes = viewing.views ?? []
        self.viewingPanes = panes

        if panes.isEmpty {
            if activeDocumentId == nil {
                activeDocumentTitle = String(localized: "当前电子纸停留在主界面 / 列表（请从书库点击一本书打开）")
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
        let previousDocId = activeDocumentId
        activeDocumentId = pane.entryId
        activeDocumentTitle = pane.displayName
        activeDocumentPath = pane.entryPath ?? ""
        totalPages = pane.totalPageInt
        currentPage = min(max(1, pane.currentPageInt), totalPages)
        if selectedSidebarEntryId == nil {
            selectedSidebarEntryId = pane.entryId
        }
        if previousDocId != pane.entryId, showTOCInspector {
            Task { await loadTOCForActiveDocumentIfNeeded() }
        }
    }

    public func refreshDocumentList() async {
        guard isConnected else { return }
        if let list = try? await client.listAllEntries() {
            self.entries = list
        }
    }

    public func refreshScreenImage() async {
        guard isConnected else { return }
        let gen = pageTurnGeneration
        isRefreshingScreen = true
        defer { isRefreshingScreen = false }

        do {
            let jpegData = try await client.takeScreenshotJPEG()
            guard gen == pageTurnGeneration else { return }
            if let img = PlatformImage(data: jpegData) {
                self.lastScreenJPEGData = jpegData
                self.screenImage = img
            }
        } catch {
            statusBanner = String(localized: "获取屏幕画面失败（若设备已休眠，请按一下电子纸电源键唤醒）")
        }
    }

    // MARK: - Mouse & Keyboard Page Turning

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
            statusBanner = String(localized: "尚未连接设备，无法翻页")
            return
        }

        guard let docId = activeDocumentId else {
            if let mostRecent = filteredDocuments.first {
                Task {
                    await openEntryOnDevice(mostRecent, atLastPage: true)
                }
            } else {
                statusBanner = String(localized: "当前没有打开的文档，请在书库列表中点击一本书打开")
            }
            return
        }

        let bounded = min(max(1, target), max(1, totalPages))
        currentPage = bounded
        pageTurnGeneration &+= 1
        statusBanner = String(localized: "正在跳转第 \(bounded) / \(totalPages) 页...")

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

        var lastDeliveredTarget: (docId: String, page: Int)?

        while let target = pendingPageTarget {
            pendingPageTarget = nil
            let t0 = Date()
            do {
                try await client.openDocument(documentId: target.docId, page: target.page)
                lastDeliveredTarget = target
                let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                self.lastActionLatencyMs = elapsed
                self.statusBanner = String(localized: "第 \(target.page) / \(totalPages) 页 · 指令已送达 (\(elapsed) ms)")
            } catch {
                self.statusBanner = String(localized: "翻页失败: \(error.localizedDescription)")
            }
        }

        if let delivered = lastDeliveredTarget {
            schedulePostTurnSync(
                expectedDocId: delivered.docId,
                expectedPage: delivered.page,
                generation: pageTurnGeneration,
                minimumRenderWindowMs: 760
            )
        }
    }

    /// Adaptive post-turn synchronization:
    /// 1. Waits for `/viewer/status/current_viewing` to confirm the viewer entered `expectedPage`, AND ensures the E-Ink PDF renderer's
    ///    minimum framebuffer commit window (`minimumRenderWindowMs`) has elapsed (`open2` returns 204 before rendering finishes).
    /// 2. Compares the captured JPEG bytes against `lastScreenJPEGData` (the previous page's image) — if the device's SurfaceFlinger
    ///    buffer still holds the old page, automatically retries until the new page's rendered frame arrives, then performs one quiet
    ///    stability check so mid-transition frames never stick.
    private func schedulePostTurnSync(
        expectedDocId: String,
        expectedPage: Int,
        generation: UInt64,
        minimumRenderWindowMs: UInt64
    ) {
        postTurnSyncTask?.cancel()
        let baselineJPEG = self.lastScreenJPEGData

        postTurnSyncTask = Task { [weak self] in
            guard let self else { return }
            let syncStart = Date()
            self.isSyncingPostTurn = true
            defer {
                if self.pageTurnGeneration == generation {
                    self.isSyncingPostTurn = false
                }
            }

            // Stage 1: Give DPT-RP1 viewer initial render time, then confirm `current_viewing` reached `expectedPage`
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled, self.pageTurnGeneration == generation else { return }

            for _ in 0..<8 {
                guard !Task.isCancelled, self.pageTurnGeneration == generation else { return }
                if let viewing = try? await self.client.getCurrentViewing(),
                   let panes = viewing.views,
                   let match = panes.first(where: { $0.entryId == expectedDocId }) ?? panes.first {
                    if let orient = viewing.orientation, !orient.isEmpty {
                        self.orientation = orient
                    }
                    self.viewingPanes = panes
                    if match.currentPageInt == expectedPage {
                        self.applyPaneState(match)
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }

            guard !Task.isCancelled, self.pageTurnGeneration == generation else { return }

            // Ensure minimum PDF framebuffer commit window has elapsed since `open2` finished
            let elapsedMs = UInt64(max(0, Date().timeIntervalSince(syncStart) * 1000))
            if elapsedMs < minimumRenderWindowMs {
                let remainingNs = (minimumRenderWindowMs - elapsedMs) * 1_000_000
                try? await Task.sleep(nanoseconds: remainingNs)
            }

            guard !Task.isCancelled, self.pageTurnGeneration == generation else { return }
            guard self.autoMirrorScreen else { return }

            // Stage 2: Capture JPEG and reject stale pre-render frame (`jpegData == baselineJPEG`)
            self.isRefreshingScreen = true
            var acceptedJPEG: Data?
            for attempt in 0..<4 {
                guard !Task.isCancelled, self.pageTurnGeneration == generation else {
                    self.isRefreshingScreen = false
                    return
                }
                if let jpegData = try? await self.client.takeScreenshotJPEG() {
                    guard !Task.isCancelled, self.pageTurnGeneration == generation else {
                        self.isRefreshingScreen = false
                        return
                    }
                    let isUnchangedFromPreviousPage = (baselineJPEG != nil && jpegData == baselineJPEG)
                    if !isUnchangedFromPreviousPage || attempt == 3 {
                        if let img = PlatformImage(data: jpegData) {
                            self.lastScreenJPEGData = jpegData
                            self.screenImage = img
                            acceptedJPEG = jpegData
                        }
                        break
                    }
                }
                // Framebuffer still had the previous page; wait 350ms for PDF render commit and retry
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            self.isRefreshingScreen = false

            // Stage 3: One quiet settle check 450ms later in case a complex page was captured mid-draw
            guard acceptedJPEG != nil, !Task.isCancelled, self.pageTurnGeneration == generation else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, self.pageTurnGeneration == generation, self.autoMirrorScreen else { return }
            if let confirmJPEG = try? await self.client.takeScreenshotJPEG(),
               !Task.isCancelled,
               self.pageTurnGeneration == generation,
               confirmJPEG != acceptedJPEG,
               let img = PlatformImage(data: confirmJPEG) {
                self.lastScreenJPEGData = confirmJPEG
                self.screenImage = img
            }
        }
    }

    // MARK: - Document Library Operations

    public func openEntryOnDevice(_ entry: DPTEntry, atLastPage: Bool = true) async {
        guard isConnected, entry.isDocument else { return }
        let page = min(max(1, atLastPage ? entry.currentPageInt : 1), entry.totalPageInt)

        pageTurnGeneration &+= 1
        let gen = pageTurnGeneration
        postTurnSyncTask?.cancel()

        activeDocumentId = entry.entryId
        activeDocumentTitle = entry.entryName
        activeDocumentPath = entry.entryPath
        totalPages = entry.totalPageInt
        currentPage = page
        selectedSidebarEntryId = entry.entryId
        statusBanner = String(localized: "正在电子纸上打开《\(entry.entryName)》第 \(currentPage) 页...")

        let t0 = Date()
        do {
            try await client.openDocument(documentId: entry.entryId, page: currentPage)
            let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
            lastActionLatencyMs = elapsed
            statusBanner = String(localized: "已在电子纸打开《\(entry.entryName)》第 \(currentPage) / \(totalPages) 页")
            schedulePostTurnSync(
                expectedDocId: entry.entryId,
                expectedPage: currentPage,
                generation: gen,
                minimumRenderWindowMs: 950
            )
            if showTOCInspector {
                await loadTOCForActiveDocumentIfNeeded()
            }
        } catch {
            statusBanner = String(localized: "打开文档失败: \(error.localizedDescription)")
        }
    }

    public func importSecurityScopedPDFs(urls: [URL]) async {
        var tempCopied: [URL] = []
        let fm = FileManager.default
        for u in urls {
            let accessed = u.startAccessingSecurityScopedResource()
            defer {
                if accessed { u.stopAccessingSecurityScopedResource() }
            }
            let tmp = fm.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
            try? fm.removeItem(at: tmp)
            if (try? fm.copyItem(at: u, to: tmp)) != nil {
                tempCopied.append(tmp)
            } else if fm.isReadableFile(atPath: u.path) {
                tempCopied.append(u)
            }
        }
        await uploadAndOpenPDFs(urls: tempCopied)
        for tmp in tempCopied where tmp.path.hasPrefix(fm.temporaryDirectory.path) {
            try? fm.removeItem(at: tmp)
        }
    }

    public func exportDocumentTemporaryURL(_ entry: DPTEntry) async -> URL? {
        guard isConnected else { return nil }
        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }
        statusBanner = String(localized: "正在从电子纸下载《\(entry.entryName)》...")
        do {
            let data = try await client.downloadDocumentPDF(documentId: entry.entryId)
            let name = entry.entryName.hasSuffix(".pdf") ? entry.entryName : "\(entry.entryName).pdf"
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dst)
            try data.write(to: dst, options: .atomic)
            statusBanner = String(localized: "已准备好《\(name)》")
            return dst
        } catch {
            statusBanner = String(localized: "下载失败: \(error.localizedDescription)")
            return nil
        }
    }

    public func captureScreenshotPNGTemporaryURL() async -> URL? {
        guard isConnected else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DPT_\(formatter.string(from: Date())).png"
        statusBanner = String(localized: "正在获取 1650×2200 高清 PNG 截图...")
        do {
            let pngData = try await client.takeScreenshotPNG()
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(defaultName)
            try? FileManager.default.removeItem(at: dst)
            try pngData.write(to: dst, options: .atomic)
            if let img = PlatformImage(data: pngData) {
                self.screenImage = img
            }
            statusBanner = String(localized: "已生成高清截图")
            return dst
        } catch {
            statusBanner = String(localized: "截图失败: \(error.localizedDescription)")
            return nil
        }
    }

    #if os(macOS)
    public func promptAndUploadPDF() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "选择要发送到索尼电子纸的 PDF 文档")
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            Task {
                await uploadAndOpenPDFs(urls: panel.urls)
            }
        }
    }
    #endif

    public func uploadAndOpenPDFs(urls: [URL]) async {
        let pdfURLs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfURLs.isEmpty, isConnected else { return }

        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        let targetFolder: String? = (libraryScope == .folders) ? currentFolderId : nil
        var lastUploadedId: String?
        for url in pdfURLs {
            statusBanner = String(localized: "正在上传《\(url.lastPathComponent)》到电子纸...")
            do {
                let docId = try await client.uploadPDF(fileURL: url, preferredParentFolderId: targetFolder)
                lastUploadedId = docId
            } catch {
                statusBanner = String(localized: "上传《\(url.lastPathComponent)》失败: \(error.localizedDescription)")
                return
            }
        }

        await refreshDocumentList()
        await refreshDeviceMetadata()

        if let docId = lastUploadedId {
            if let uploadedEntry = entries.first(where: { $0.entryId == docId }) {
                await openEntryOnDevice(uploadedEntry, atLastPage: false)
            } else {
                pageTurnGeneration &+= 1
                let gen = pageTurnGeneration
                try? await client.openDocument(documentId: docId, page: 1)
                schedulePostTurnSync(
                    expectedDocId: docId,
                    expectedPage: 1,
                    generation: gen,
                    minimumRenderWindowMs: 1000
                )
            }
        }
    }

    public func requestFocusPageJump() {
        focusPageJumpTrigger &+= 1
    }

    public func requestNewFolderPrompt() {
        newFolderPromptTrigger &+= 1
    }

    #if os(macOS)
    public func exportActiveDocumentToMac() {
        guard let activeId = activeDocumentId,
              let entry = entries.first(where: { $0.entryId == activeId }) else {
            return
        }
        exportDocumentToMac(entry)
    }

    public func exportDocumentToMac(_ entry: DPTEntry) {
        let panel = NSSavePanel()
        panel.title = String(localized: "导出电子纸文档（含手写批注）")
        panel.nameFieldStringValue = entry.entryName.hasSuffix(".pdf") ? entry.entryName : "\(entry.entryName).pdf"
        panel.allowedContentTypes = [.pdf]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            isBusyDocumentOp = true
            defer { isBusyDocumentOp = false }
            statusBanner = String(localized: "正在从电子纸下载《\(entry.entryName)》...")
            do {
                let data = try await client.downloadDocumentPDF(documentId: entry.entryId)
                try data.write(to: dstURL, options: .atomic)
                statusBanner = String(localized: "已导出《\(entry.entryName)》到 \(dstURL.path)")
            } catch {
                statusBanner = String(localized: "导出失败: \(error.localizedDescription)")
            }
        }
    }
    #endif

    public func deleteDocumentFromDevice(_ entry: DPTEntry) async {
        await deleteEntryFromDevice(entry)
    }

    public func deleteEntryFromDevice(_ entry: DPTEntry) async {
        guard isConnected else { return }
        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        do {
            if entry.isFolder {
                if currentFolderId == entry.entryId {
                    currentFolderId = entry.parentFolderId ?? "root"
                }
                try await client.deleteFolder(folderId: entry.entryId)
                statusBanner = String(localized: "已删除文件夹「\(entry.entryName)」")
            } else {
                try await client.deleteDocument(documentId: entry.entryId)
                statusBanner = String(localized: "已从电子纸删除《\(entry.entryName)》")
            }
            await refreshDocumentList()
            await refreshDeviceMetadata()
            await syncCurrentViewingIfIdle()
        } catch {
            statusBanner = String(localized: "删除失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Folder Classification & File Organization

    public func enterFolder(_ folderId: String) {
        libraryScope = .folders
        currentFolderId = folderId
        searchQuery = ""
    }

    public func navigateUpFolder() {
        guard currentFolderId != "root" else { return }
        if let cur = entries.first(where: { $0.isFolder && $0.entryId == currentFolderId }) {
            currentFolderId = cur.parentFolderId ?? "root"
        } else {
            currentFolderId = "root"
        }
    }

    public func createNewFolder(name: String, inParentId: String? = nil) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !trimmed.isEmpty else { return }
        let parentId = inParentId ?? ((libraryScope == .folders) ? currentFolderId : "root")

        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        do {
            let newFolderId = try await client.createFolder(name: trimmed, parentFolderId: parentId)
            await refreshDocumentList()
            libraryScope = .folders
            currentFolderId = newFolderId
            statusBanner = String(localized: "已创建并进入文件夹「\(trimmed)」")
        } catch {
            statusBanner = String(localized: "新建文件夹失败: \(error.localizedDescription)")
        }
    }

    public func renameEntry(_ entry: DPTEntry, to rawNewName: String) async {
        var newName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !newName.isEmpty, newName != entry.entryName else { return }

        if entry.isDocument && !newName.lowercased().hasSuffix(".pdf") {
            newName += ".pdf"
        }

        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        do {
            if entry.isFolder {
                try await client.renameOrMoveFolder(folderId: entry.entryId, newName: newName, newParentFolderId: nil)
            } else {
                try await client.renameOrMoveDocument(documentId: entry.entryId, newFileName: newName, newParentFolderId: nil)
                if activeDocumentId == entry.entryId {
                    activeDocumentTitle = newName
                }
            }
            await refreshDocumentList()
            statusBanner = String(localized: "已重命名为「\(newName)」")
        } catch {
            statusBanner = String(localized: "重命名失败: \(error.localizedDescription)")
        }
    }

    public func moveEntry(_ entry: DPTEntry, toParentFolderId targetFolderId: String) async {
        guard isConnected else { return }
        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }

        do {
            if entry.isFolder {
                try await client.renameOrMoveFolder(folderId: entry.entryId, newName: nil, newParentFolderId: targetFolderId)
            } else {
                try await client.renameOrMoveDocument(documentId: entry.entryId, newFileName: nil, newParentFolderId: targetFolderId)
            }
            await refreshDocumentList()
            let targetName = targetFolderId == "root"
                ? String(localized: "根目录")
                : (entries.first(where: { $0.entryId == targetFolderId })?.entryName ?? String(localized: "目标文件夹"))
            statusBanner = String(localized: "已将「\(entry.entryName)」移动至「\(targetName)」")
        } catch {
            statusBanner = String(localized: "移动失败: \(error.localizedDescription)")
        }
    }

    // MARK: - PDF Table of Contents (TOC) Loading

    public func loadTOCForActiveDocumentIfNeeded(forceReload: Bool = false) async {
        guard isConnected else { return }
        guard let docId = activeDocumentId else {
            tocItems = []
            tocLoadedDocumentId = nil
            tocErrorMessage = nil
            return
        }
        if !forceReload, tocLoadedDocumentId == docId {
            return
        }

        isLoadingTOC = true
        tocErrorMessage = nil
        defer { isLoadingTOC = false }

        let entryMeta = entries.first(where: { $0.entryId == docId })
        let modDate = entryMeta?.modifiedDate
        let exactCached = DPTPDFTocExtractor.cachedFileURL(documentId: docId, modifiedDate: modDate)
        let fallbackNoMod = DPTPDFTocExtractor.cachedFileURL(documentId: docId, modifiedDate: nil)

        var pdfFileURL: URL?
        if !forceReload, FileManager.default.fileExists(atPath: exactCached.path) {
            pdfFileURL = exactCached
        } else if !forceReload, FileManager.default.fileExists(atPath: fallbackNoMod.path) {
            pdfFileURL = fallbackNoMod
        } else {
            do {
                let pdfData = try await client.downloadDocumentPDF(documentId: docId)
                pdfFileURL = DPTPDFTocExtractor.storeCachedPDF(data: pdfData, documentId: docId, modifiedDate: modDate)
            } catch {
                tocItems = []
                tocLoadedDocumentId = nil
                tocErrorMessage = String(localized: "读取 PDF 目录失败: \(error.localizedDescription)")
                return
            }
        }

        guard let localURL = pdfFileURL else {
            tocErrorMessage = String(localized: "无法缓存 PDF 文件")
            return
        }

        let extracted = await Task.detached(priority: .userInitiated) {
            DPTPDFTocExtractor.extractTOC(from: localURL)
        }.value

        guard self.activeDocumentId == docId else { return }
        self.tocItems = extracted
        self.tocLoadedDocumentId = docId
    }

    // MARK: - Remote Power Controls

    public func performPowerAction(_ action: DPTPowerAction) async {
        guard isConnected else { return }
        do {
            try await client.executePowerAction(action)
            switch action {
            case .sleep:
                statusBanner = String(localized: "电子纸已进入休眠（后续如需继续翻页，请按一下机身顶部电源键唤醒）")
            case .reboot:
                await client.disconnect()
                connectionState = .connecting(String(localized: "电子纸正在重启，约 30~45 秒完成后将自动重连..."))
                statusBanner = String(localized: "已发送重启指令，正在等待电子纸重新启动...")
            case .shutdown:
                await client.disconnect()
                connectionState = .disconnected
                statusBanner = String(localized: "电子纸已彻底关机（下次使用请长按机身顶部实体电源键开机）")
            }
        } catch {
            statusBanner = String(localized: "电源控制指令失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Device Settings & Utilities

    public func updateStandbyTimeout(_ newTimeout: DPTStandbyTimeout) async {
        guard isConnected else { return }
        standbyTimeout = newTimeout
        do {
            try await client.setStandbyTimeout(newTimeout.rawValue)
            statusBanner = String(localized: "已将电子纸自动休眠时间设为：\(newTimeout.label)")
        } catch {
            statusBanner = String(localized: "修改休眠设置失败: \(error.localizedDescription)")
        }
    }

    public func updateDeviceOwner(_ newOwner: String) async {
        guard isConnected else { return }
        do {
            try await client.setOwner(newOwner)
            self.ownerName = newOwner
            statusBanner = String(localized: "已更新电子纸机主名称")
        } catch {
            statusBanner = String(localized: "修改机主名称失败: \(error.localizedDescription)")
        }
    }

    public func syncDeviceClockAndInitFlag() async {
        guard isConnected else { return }
        do {
            try await client.ensureInitializedAndSyncClock()
            statusBanner = String(localized: "已同步电子纸系统时间并确认初始化激活状态")
        } catch {
            statusBanner = String(localized: "时间同步失败: \(error.localizedDescription)")
        }
    }

    #if os(macOS)
    public func saveHighResScreenshotPNG() {
        guard isConnected else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DPT_\(formatter.string(from: Date())).png"

        let panel = NSSavePanel()
        panel.title = String(localized: "保存电子纸高清 PNG 截图 (1650×2200)")
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.png]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            statusBanner = String(localized: "正在获取 1650×2200 高清 PNG 截图...")
            do {
                let pngData = try await client.takeScreenshotPNG()
                try pngData.write(to: dstURL, options: .atomic)
                if let img = PlatformImage(data: pngData) {
                    self.screenImage = img
                }
                statusBanner = String(localized: "已保存高清截图至 \(dstURL.lastPathComponent)")
            } catch {
                statusBanner = String(localized: "截图保存失败: \(error.localizedDescription)")
            }
        }
    }
    #endif
}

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
            case .recentlyRead: return String(localized: "Sort by Recently Read")
            case .nameAsc: return String(localized: "Sort by Name")
            case .recentlyModified: return String(localized: "Sort by Date Modified")
            case .pageCountDesc: return String(localized: "Sort by Page Count")
            }
        }
    }

    public enum LibraryScope: String, CaseIterable, Identifiable {
        case allBooks = "all"
        case folders = "folders"

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .allBooks: return String(localized: "All Books")
            case .folders: return String(localized: "By Folder")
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
    @Published public var activeDocumentTitle: String = String(localized: "No Document Open")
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
    @Published public var statusBanner: String = String(localized: "Ready to connect to Sony Digital Paper...")
    @Published public var lastActionLatencyMs: Int?
    @Published public var clickFlash: ClickFlashSide?

    // MARK: - Standalone Pairing State

    @Published public var showPairingSheet: Bool = false
    @Published public var pairingStage: PairingStage = .idle
    @Published public var pairingStatusMessage: String = String(localized: "Searching for Digital Paper...")
    @Published public var pairingPINInput: String = ""
    @Published public var pairingErrorMessage: String?

    // MARK: - Standalone Wi-Fi State

    @Published public var showWifiSheet: Bool = false
    @Published public var wifiEnabled: Bool = false
    @Published public var wifiCurrentState: DPTWifiState?
    @Published public var savedWifiNetworks: [DPTWifiAccessPoint] = []
    @Published public var scannedWifiNetworks: [DPTWifiAccessPoint] = []
    @Published public var wifiAccessPoints: [DPTWifiAccessPoint] = []
    @Published public var savedWifiSSIDs: Set<String> = []
    @Published public var isScanningWifi: Bool = false
    @Published public var isSavingWifi: Bool = false
    @Published public var wifiStatusMessage: String?

    // MARK: - User Preferences

    #if os(iOS)
    private static let autoMirrorDefaultsKey = "dpt.iosAutoMirrorScreen"
    private static let defaultAutoMirrorValue = false
    #else
    private static let autoMirrorDefaultsKey = "dpt.autoMirrorScreen"
    private static let defaultAutoMirrorValue = true
    #endif
    private static let keepAwakeDefaultsKey = "dpt.iosKeepScreenAwake"

    @Published public var autoMirrorScreen: Bool {
        didSet {
            UserDefaults.standard.set(autoMirrorScreen, forKey: Self.autoMirrorDefaultsKey)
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

    @Published public var keepPhoneAwakeInReader: Bool = false {
        didSet { UserDefaults.standard.set(keepPhoneAwakeInReader, forKey: Self.keepAwakeDefaultsKey) }
    }

    #if os(macOS)
    @Published public private(set) var macPDFPrintServiceStatus: DPTMacPDFPrintServiceStatus = DPTMacPDFPrintService.currentStatus()
    #endif

    // MARK: - Private Runtime State

    private struct LocalReadingBookmark: Codable, Equatable {
        var page: Int
        var totalPages: Int
        var updatedAtISO: String
        var baseDeviceReadingDate: String?
        var baseDevicePage: Int?
    }

    private static let readingBookmarksDefaultsKey = "dpt.readingBookmarks"

    private var client = DPTClient()
    private var activePairingSession: DPTPendingPairingSession?
    private var pendingPageTarget: (docId: String, page: Int)?
    private var lastConfirmedPageBeforeDrain: (docId: String, page: Int)?
    private var isDrainingPageTurns = false
    private var isSyncingPostTurn = false
    private var pageTurnGeneration: UInt64 = 0
    private var lastScreenJPEGData: Data?
    private var postTurnSyncTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var flashClearTask: Task<Void, Never>?
    private var lastScrollTurnTime: Date = .distantPast
    private var lastBatteryRefreshTime: Date = .distantPast
    private var lastAutoProbedHotspotSignature: String?
    private var hotspotAutoProbeAttempts: Int = 0
    private var hasStartedOnce = false
    private var pendingIncomingPDFURLs: [URL] = []
    private var isDrainingIncomingPDFs = false
    private var readingBookmarks: [String: LocalReadingBookmark] = [:]

    public init() {
        let defaults = UserDefaults.standard
        if let bmData = defaults.data(forKey: Self.readingBookmarksDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: LocalReadingBookmark].self, from: bmData) {
            self.readingBookmarks = decoded
        }
        if defaults.object(forKey: Self.autoMirrorDefaultsKey) == nil {
            self.autoMirrorScreen = Self.defaultAutoMirrorValue
        } else {
            self.autoMirrorScreen = defaults.bool(forKey: Self.autoMirrorDefaultsKey)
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
        if defaults.object(forKey: Self.keepAwakeDefaultsKey) == nil {
            self.keepPhoneAwakeInReader = false
        } else {
            self.keepPhoneAwakeInReader = defaults.bool(forKey: Self.keepAwakeDefaultsKey)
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
                parts.append(String(localized: "Page \(currentPage) of \(totalPages)"))
            }
            var devPart = "\(deviceModelName) (\(ep.transport.localizedName)"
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
            return String(localized: "Device unpaired; please complete PIN pairing")
        case .disconnected:
            return String(localized: "Not Connected")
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
        return [("root", String(localized: "Root"))] + trail
    }

    public func childCount(inFolder folderId: String) -> Int {
        entries.filter { ($0.parentFolderId ?? "root") == folderId }.count
    }

    public func validMoveTargets(for entry: DPTEntry) -> [(id: String, title: String)] {
        var targets: [(id: String, title: String)] = [("root", String(localized: "Document/ (Root)"))]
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
        if !hasStartedOnce {
            hasStartedOnce = true
            Task {
                await connectAutomatically()
            }
        }
        startMonitorLoopIfNeeded()
    }

    private func startMonitorLoopIfNeeded() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                let sleepNs = self?.nextMonitorSleepNanoseconds() ?? 15_000_000_000
                try? await Task.sleep(nanoseconds: sleepNs)
                guard !Task.isCancelled, let self else { break }
                await self.periodicHealthCheck()
            }
        }
    }

    private func stopMonitorLoop() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    private func nextMonitorSleepNanoseconds() -> UInt64 {
        switch connectionState {
        case .connected(let ep):
            // Over Wi-Fi / Personal Hotspot, sleep 30s between idle checks so both radios stay in 802.11 Power Save Mode
            return (ep.transport == .usb) ? 12_000_000_000 : 30_000_000_000
        case .disconnected, .failed, .connecting, .needsPairing:
            return 10_000_000_000
        }
    }

    /// Discovers candidate endpoints:
    /// - macOS: USB CDC-ECM first (with CDC-ACM switching & NDP warmup), Personal Hotspot subnet if active, then Bonjour / configured Wi-Fi host.
    /// - iOS: Personal Hotspot (`bridge100` / `172.20.10.2..14`) fast probe when active, configured Wi-Fi IP/host, Bonjour (`_digitalpaper._tcp`), and `digitalpaper.local`.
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

        // Fast Personal Hotspot probe (`bridge100` / `172.20.10.2..14`): runs ONLY when a hotspot bridge is active (0 packets otherwise).
        if candidates.isEmpty, DPTHotspotDiscovery.activeHotspotSignature() != nil {
            let credDir = customCredentialDir.isEmpty ? nil : customCredentialDir
            let pairedSerials = Set(
                DPTAuthStore.discoverAllCredentials(customDirectory: credDir)
                    .compactMap { $0.workspaceSerial?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
            let hotspotEndpoints = await DPTHotspotDiscovery.discoverHotspotEndpoints(pairedSerials: pairedSerials)
            candidates.append(contentsOf: hotspotEndpoints)
        }

        var wifiHosts: [String] = []
        let hostTrimmed = wifiHostFallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hostTrimmed.isEmpty && hostTrimmed != "digitalpaper.local" {
            wifiHosts.append(hostTrimmed)
        }

        // Skip blocking 1.8s on Bonjour if USB or Personal Hotspot already located a verified Sony Digital Paper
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
            if !candidates.contains(where: { $0.host == host }) {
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
        }

        return candidates
    }

    public func handleSceneBecameActive() {
        startMonitorLoopIfNeeded()
        guard !showPairingSheet else { return }
        if case .connecting = connectionState { return }
        if isConnected {
            Task { await verifyAliveAndSyncLightweight() }
        } else if DPTHotspotDiscovery.activeHotspotSignature() != nil {
            Task { await connectAutomatically() }
        }
    }

    public func handleSceneDidEnterBackground() {
        // Immediately stop background timers & post-turn polling when iPhone screen locks or enters background
        stopMonitorLoop()
        postTurnSyncTask?.cancel()
        postTurnSyncTask = nil
    }

    public func connectAutomatically(explicitCredentials: DPTCredentials? = nil) async {
        if showPairingSheet { return }
        if case .connecting = connectionState { return }
        #if os(macOS)
        connectionState = .connecting(String(localized: "Searching for Sony Digital Paper via USB / Wi-Fi..."))
        #else
        if DPTHotspotDiscovery.activeHotspotSignature() != nil {
            connectionState = .connecting(String(localized: "Searching for Sony Digital Paper on Personal Hotspot..."))
        } else {
            connectionState = .connecting(String(localized: "Searching for Sony Digital Paper on Wi-Fi..."))
        }
        #endif
        statusBanner = String(localized: "Connecting to Sony Digital Paper...")

        let credDir = customCredentialDir.isEmpty ? nil : customCredentialDir
        let candidates = await discoverCandidateEndpoints()

        for ep in candidates {
            connectionState = .connecting(String(localized: "Connecting via \(ep.displaySummary)..."))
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
                self.statusBanner = String(localized: "Connected to \(self.deviceModelName) · \(ep.displaySummary)")

                await refreshAllState(includeScreenshot: autoMirrorScreen)
                await drainPendingIncomingPDFs()
                return
            } catch let DPTClientError.pairingRequired(targetEp, info) {
                self.deviceModelName = info.modelName ?? targetEp.productName
                self.serialNumber = info.serialNumber ?? targetEp.usbSerialNumber ?? ""
                self.connectionState = .needsPairing(targetEp, info)
                self.statusBanner = String(localized: "Detected unpaired \(self.deviceModelName); please complete initial PIN pairing")
                await openPairingWizard(preferredEndpoint: targetEp)
                return
            } catch {
                continue
            }
        }

        #if os(macOS)
        connectionState = .failed(String(localized: "Device not found. Connect via USB cable or join the same Wi-Fi / Personal Hotspot with the device awake."))
        statusBanner = String(localized: "Connection failed: check USB / Wi-Fi, or press the power button on top of Digital Paper to wake it.")
        #else
        connectionState = .failed(String(localized: "Digital Paper not found. Join the same Wi-Fi or turn on iPhone Personal Hotspot with the device awake."))
        statusBanner = String(localized: "Disconnected: join the same Wi-Fi, turn on Personal Hotspot, or enter its IP in Settings.")
        #endif

        if !pendingIncomingPDFURLs.isEmpty {
            let queuedNames = pendingIncomingPDFURLs.map(\.lastPathComponent).joined(separator: ", ")
            statusBanner = String(localized: "Queued “\(queuedNames)” — wake or connect Digital Paper to upload automatically.")
        }
    }

    private func periodicHealthCheck() async {
        if showPairingSheet { return }

        switch connectionState {
        case .connected:
            guard !isDrainingPageTurns, !isSyncingPostTurn, pendingPageTarget == nil else { return }
            await verifyAliveAndSyncLightweight()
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
                return
            }
            #endif

            // State-transition Personal Hotspot check (< 0.1ms `getifaddrs`, 0 packets when hotspot is idle; max 2 probes per session)
            if let sig = DPTHotspotDiscovery.activeHotspotSignature() {
                if sig != lastAutoProbedHotspotSignature {
                    lastAutoProbedHotspotSignature = sig
                    hotspotAutoProbeAttempts = 1
                    await connectAutomatically()
                } else if hotspotAutoProbeAttempts < 2 {
                    hotspotAutoProbeAttempts += 1
                    await connectAutomatically()
                }
            } else {
                lastAutoProbedHotspotSignature = nil
                hotspotAutoProbeAttempts = 0
            }
        case .connecting, .needsPairing:
            break
        }
    }

    /// Single-request idle check (`GET /viewer/status/current_viewing` ~200B) that both verifies session liveness
    /// and syncs current page, refreshing battery at most once every 3 minutes instead of polling 7 endpoints.
    private func verifyAliveAndSyncLightweight() async {
        guard isConnected else { return }
        do {
            let viewing = try await client.getCurrentViewing()
            applyViewingResponse(viewing)
            if Date().timeIntervalSince(lastBatteryRefreshTime) >= 180 {
                if let bat = try? await client.getBatteryStatus() {
                    self.battery = bat
                    self.lastBatteryRefreshTime = Date()
                }
            }
        } catch {
            let alive = await client.ping()
            if !alive {
                await client.disconnect()
                connectionState = .disconnected
                statusBanner = String(localized: "Disconnected; attempting to reconnect...")
                await connectAutomatically()
            }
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
        pairingStatusMessage = String(localized: "Detecting Digital Paper and requesting PIN...")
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
                    let title = sn.isEmpty ? model : String(localized: "\(model) (S/N \(sn))")
                    self.pairingStage = .awaitingPIN(deviceTitle: title)
                    return
                } catch {
                    self.pairingStage = .failed(error.localizedDescription)
                    return
                }
            }
        }

        self.pairingStage = .failed(String(localized: "No Digital Paper found for pairing. Please check the connection and make sure the device is powered on."))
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
            self.statusBanner = String(localized: "Paired successfully! Connecting and initializing Digital Paper...")

            // Connect with the newly registered RSA-2048 credentials & ensure initial setup flag is set
            await connectAutomatically(explicitCredentials: newCred)
            if isConnected {
                try? await client.ensureInitializedAndSyncClock()
                await refreshAllState(includeScreenshot: autoMirrorScreen)
                self.statusBanner = String(localized: "Pairing complete")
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
            statusBanner = String(localized: "Pairing key imported; connecting to Digital Paper...")
            Task {
                await connectAutomatically(explicitCredentials: imported)
            }
        } catch {
            if showPairingSheet {
                pairingErrorMessage = error.localizedDescription
            }
            statusBanner = String(localized: "Failed to import key: \(error.localizedDescription)")
        }
    }

    #if os(macOS)
    public func exportKeyBackup() {
        let cred = activeCredentialInfo ?? DPTAuthStore.bestCredentials(matchingSerial: serialNumber.isEmpty ? nil : serialNumber)
        guard let cred else {
            statusBanner = String(localized: "No pairing key available to export")
            return
        }

        let panel = NSSavePanel()
        panel.title = String(localized: "Export Pairing Key Backup")
        let snSuffix = cred.workspaceSerial ?? (serialNumber.isEmpty ? "backup" : serialNumber)
        panel.nameFieldStringValue = "DigitalPaper_\(snSuffix).dptkey"
        panel.allowedContentTypes = [.json, .data]
        panel.allowsOtherFileTypes = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DPTAuthStore.exportBackupBundle(cred, to: url)
            statusBanner = String(localized: "Exported pairing key backup to \(url.lastPathComponent)")
        } catch {
            statusBanner = String(localized: "Failed to export key backup: \(error.localizedDescription)")
        }
    }

    public func importKeyBackup() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select a .dptkey backup file, or a folder containing deviceid.dat and privatekey.dat")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        importBackupFromSecurityScopedURL(url)
    }
    #endif

    // MARK: - Standalone Wi-Fi Management

    public func isWifiAPCurrentlyConnected(_ ap: DPTWifiAccessPoint) -> Bool {
        guard let cur = wifiCurrentState, cur.state == "connected" else { return false }
        return !cur.decodedSSID.isEmpty && cur.decodedSSID == ap.decodedSSID
    }

    public var unsavedNearbyWifiNetworks: [DPTWifiAccessPoint] {
        scannedWifiNetworks.filter { !savedWifiSSIDs.contains($0.decodedSSID) && !$0.decodedSSID.isEmpty }
    }

    /// Quickly loads Wi-Fi toggle state, active connection, and saved networks (~60ms, without blocking on a radio scan).
    public func loadWifiOverview() async {
        guard isConnected else { return }
        wifiStatusMessage = nil
        do {
            let enabled = try await client.getWifiEnabled()
            self.wifiEnabled = enabled
            if enabled {
                await refreshSavedWifiNetworks()
            } else {
                clearCachedWifiLists()
            }
        } catch {
            wifiStatusMessage = String(localized: "Failed to read Wi-Fi status: \(error.localizedDescription)")
        }
    }

    public func refreshSavedWifiNetworks() async {
        guard isConnected, wifiEnabled else { return }
        async let stateTask: DPTWifiState? = try? client.getWifiState()
        async let savedTask: [DPTWifiAccessPoint] = (try? client.listRegisteredWifiAPs()) ?? []
        let (curState, rawSaved) = await (stateTask, savedTask)

        self.wifiCurrentState = curState
        let activeSSID = (curState?.state == "connected") ? curState?.decodedSSID : nil

        let sortedSaved = rawSaved
            .filter { !$0.decodedSSID.isEmpty }
            .sorted { a, b in
                let aActive = (a.decodedSSID == activeSSID)
                let bActive = (b.decodedSSID == activeSSID)
                if aActive != bActive { return aActive && !bActive }
                return a.decodedSSID.localizedStandardCompare(b.decodedSSID) == .orderedAscending
            }

        self.savedWifiNetworks = sortedSaved
        self.savedWifiSSIDs = Set(sortedSaved.map(\.decodedSSID))
        rebuildMergedWifiList()
    }

    private func clearCachedWifiLists() {
        wifiCurrentState = nil
        savedWifiNetworks = []
        scannedWifiNetworks = []
        wifiAccessPoints = []
        savedWifiSSIDs = []
    }

    private func rebuildMergedWifiList() {
        var seen = Set<String>()
        var merged: [DPTWifiAccessPoint] = []
        for ap in savedWifiNetworks + scannedWifiNetworks {
            let key = ap.decodedSSID
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            merged.append(ap)
        }
        wifiAccessPoints = merged
    }

    public func toggleDeviceWifi(enabled: Bool) async {
        guard isConnected else { return }
        wifiEnabled = enabled
        wifiStatusMessage = enabled ? String(localized: "Turning on Digital Paper Wi-Fi...") : String(localized: "Turning off Digital Paper Wi-Fi...")
        do {
            try await client.setWifiEnabled(enabled)
            if enabled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await refreshSavedWifiNetworks()
                wifiStatusMessage = String(localized: "Digital Paper Wi-Fi turned on")
            } else {
                clearCachedWifiLists()
                wifiStatusMessage = String(localized: "Digital Paper Wi-Fi turned off")
            }
        } catch {
            wifiStatusMessage = String(localized: "Failed to toggle Wi-Fi: \(error.localizedDescription)")
        }
    }

    public func scanAndRefreshWifi() async {
        guard isConnected, wifiEnabled else { return }
        isScanningWifi = true
        defer { isScanningWifi = false }

        await refreshSavedWifiNetworks()

        do {
            let scanned = try await client.scanWifiAPs()
            self.scannedWifiNetworks = scanned.filter { !$0.decodedSSID.isEmpty }
            rebuildMergedWifiList()
            self.wifiStatusMessage = String(localized: "Scan complete: \(self.scannedWifiNetworks.count) nearby networks found")
        } catch {
            self.wifiStatusMessage = String(localized: "Wi-Fi scan failed: \(error.localizedDescription)")
        }
    }

    public func connectDeviceToWifi(ssid: String, security: String, password: String) async {
        let cfg = DPTWifiAPConfiguration(ssid: ssid, security: security, password: password)
        _ = await saveOrUpdateWifiNetwork(original: nil, config: cfg)
    }

    /// Creates a new saved Wi-Fi network or edits an existing one (updating password, IPv4 DHCP/Static settings,
    /// and automatically removing the old `(ssid, security)` entry if the SSID or security mode was changed).
    @discardableResult
    public func saveOrUpdateWifiNetwork(
        original: DPTWifiAccessPoint?,
        config: DPTWifiAPConfiguration
    ) async -> Bool {
        let cleanSSID = config.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !cleanSSID.isEmpty else { return false }

        isSavingWifi = true
        defer { isSavingWifi = false }

        var normalized = config
        normalized.ssid = cleanSSID
        wifiStatusMessage = String(localized: "Saving Wi-Fi “\(cleanSSID)” to Digital Paper...")

        do {
            try await client.registerOrUpdateWifiAP(normalized)

            if let orig = original {
                let origSec = orig.security ?? "psk"
                if orig.decodedSSID != cleanSSID || origSec != normalized.security {
                    try? await client.deleteWifiAP(
                        ssid: orig.decodedSSID,
                        rawBase64SSID: orig.ssid,
                        security: origSec
                    )
                }
            }

            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await refreshSavedWifiNetworks()
            wifiStatusMessage = String(localized: "Saved Wi-Fi configuration for “\(cleanSSID)”")
            return true
        } catch {
            wifiStatusMessage = String(localized: "Failed to configure Wi-Fi: \(error.localizedDescription)")
            return false
        }
    }

    /// Reconnects to an already-saved Wi-Fi network using its stored password (`passwd = ""`) and saved IPv4 settings.
    public func reconnectSavedWifi(_ ap: DPTWifiAccessPoint) async {
        guard isConnected else { return }
        isSavingWifi = true
        defer { isSavingWifi = false }

        let cfg = DPTWifiAPConfiguration(from: ap)
        wifiStatusMessage = String(localized: "Connecting Digital Paper to Wi-Fi “\(ap.decodedSSID)”...")
        do {
            try await client.registerOrUpdateWifiAP(cfg)
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await refreshSavedWifiNetworks()
            if isWifiAPCurrentlyConnected(ap) {
                wifiStatusMessage = String(localized: "Connected to “\(ap.decodedSSID)”")
            } else {
                wifiStatusMessage = String(localized: "Submitted connection request for “\(ap.decodedSSID)”")
            }
        } catch {
            wifiStatusMessage = String(localized: "Failed to connect Wi-Fi: \(error.localizedDescription)")
        }
    }

    public func removeSavedWifi(ap: DPTWifiAccessPoint) async {
        guard isConnected else { return }
        let targetSSID = ap.decodedSSID
        let sec = ap.security ?? "psk"
        do {
            try await client.deleteWifiAP(ssid: targetSSID, rawBase64SSID: ap.ssid, security: sec)
            savedWifiNetworks.removeAll { $0.id == ap.id }
            savedWifiSSIDs = Set(savedWifiNetworks.map(\.decodedSSID))
            rebuildMergedWifiList()
            wifiStatusMessage = String(localized: "Removed saved network “\(targetSSID)”")
            await refreshSavedWifiNetworks()
        } catch {
            wifiStatusMessage = String(localized: "Delete failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Refresh State

    public func refreshAllState(includeScreenshot: Bool = true) async {
        guard isConnected else { return }
        let shouldQueryViewing = !isDrainingPageTurns && !isSyncingPostTurn && pendingPageTarget == nil
        async let metaTask: Void = refreshDeviceMetadata()
        async let docsTask: [DPTEntry]? = try? client.listAllEntries()
        async let viewingTask: DPTCurrentViewingResponse? = shouldQueryViewing ? (try? client.getCurrentViewing()) : nil

        let (_, fetchedDocs, fetchedViewing) = await (metaTask, docsTask, viewingTask)
        if let fetchedViewing {
            applyViewingResponse(fetchedViewing)
        }
        if let fetchedDocs {
            applyFetchedEntries(fetchedDocs)
        }
        if let fetchedViewing, let panes = fetchedViewing.views {
            for pane in panes where !isDrainingPageTurns && pendingPageTarget?.docId != pane.entryId {
                recordReadingProgress(
                    documentId: pane.entryId,
                    page: pane.currentPageInt,
                    totalPages: pane.totalPageInt,
                    updateReadingDate: false
                )
            }
        }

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
            self.lastBatteryRefreshTime = Date()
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
        applyViewingResponse(viewing)
    }

    private func applyViewingResponse(_ viewing: DPTCurrentViewingResponse) {
        if let orient = viewing.orientation, !orient.isEmpty {
            self.orientation = orient
        }
        let panes = viewing.views ?? []
        self.viewingPanes = panes

        if panes.isEmpty {
            if activeDocumentId == nil {
                activeDocumentTitle = String(localized: "Digital Paper is on Home / Menu (select a book in Library to open)")
            }
            return
        }

        if selectedPaneIndex >= panes.count {
            selectedPaneIndex = 0
        }
        applyPaneState(panes[selectedPaneIndex])

        for pane in panes where !isDrainingPageTurns && pendingPageTarget?.docId != pane.entryId {
            let existingPage = entries.first(where: { $0.entryId == pane.entryId })?.currentPageInt
            let pageChanged = (existingPage != nil && existingPage != pane.currentPageInt)
            recordReadingProgress(
                documentId: pane.entryId,
                page: pane.currentPageInt,
                totalPages: pane.totalPageInt,
                updateReadingDate: pageChanged
            )
        }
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
            applyFetchedEntries(list)
        }
    }

    private static let iso8601UTCFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private func persistReadingBookmarks() {
        if let data = try? JSONEncoder().encode(readingBookmarks) {
            UserDefaults.standard.set(data, forKey: Self.readingBookmarksDefaultsKey)
        }
    }

    private func recordReadingProgress(
        documentId: String,
        page: Int,
        totalPages explicitTotal: Int? = nil,
        updateReadingDate: Bool
    ) {
        guard !documentId.isEmpty else { return }

        let entryIndex = entries.firstIndex(where: { $0.entryId == documentId && $0.isDocument })
        let existingEntry = entryIndex.map { entries[$0] }
        let resolvedTotal = max(
            1,
            explicitTotal
                ?? existingEntry?.totalPageInt
                ?? readingBookmarks[documentId]?.totalPages
                ?? page
        )
        let boundedPage = min(max(1, page), resolvedTotal)
        let nowISO = Self.iso8601UTCFormatter.string(from: Date())
        let baseDeviceDate = readingBookmarks[documentId]?.baseDeviceReadingDate ?? existingEntry?.readingDate
        let baseDevicePage = readingBookmarks[documentId]?.baseDevicePage ?? existingEntry?.currentPageInt

        if let idx = entryIndex {
            let cur = entries[idx]
            let targetDate = updateReadingDate ? nowISO : cur.readingDate
            if cur.currentPageInt != boundedPage || cur.totalPageInt != resolvedTotal || cur.readingDate != targetDate {
                entries[idx] = cur.updatingReadingProgress(
                    currentPage: boundedPage,
                    totalPages: resolvedTotal,
                    readingDate: targetDate
                )
            }
        }

        let prevBM = readingBookmarks[documentId]
        let updatedISO = updateReadingDate ? nowISO : (prevBM?.updatedAtISO ?? nowISO)
        let nextBM = LocalReadingBookmark(
            page: boundedPage,
            totalPages: resolvedTotal,
            updatedAtISO: updatedISO,
            baseDeviceReadingDate: baseDeviceDate,
            baseDevicePage: baseDevicePage
        )
        if prevBM != nextBM {
            readingBookmarks[documentId] = nextBM
            persistReadingBookmarks()
        }
    }

    private func applyFetchedEntries(_ rawList: [DPTEntry]) {
        var bookmarksDirty = false
        if !rawList.isEmpty {
            let validDocIds = Set(rawList.filter(\.isDocument).map(\.entryId))
            let staleKeys = readingBookmarks.keys.filter { !validDocIds.contains($0) }
            if !staleKeys.isEmpty {
                for k in staleKeys { readingBookmarks.removeValue(forKey: k) }
                bookmarksDirty = true
            }
        }

        let merged = rawList.map { entry -> DPTEntry in
            guard entry.isDocument else { return entry }

            // 1. Any document currently open on the Digital Paper screen takes live viewer page first
            let livePage: (page: Int, total: Int)? = {
                if (isDrainingPageTurns || pendingPageTarget?.docId == entry.entryId),
                   entry.entryId == activeDocumentId, currentPage >= 1, totalPages >= 1 {
                    return (currentPage, max(entry.totalPageInt, totalPages))
                }
                if let pane = viewingPanes.first(where: { $0.entryId == entry.entryId }) {
                    return (pane.currentPageInt, max(entry.totalPageInt, pane.totalPageInt))
                }
                return nil
            }()

            if let live = livePage {
                let mergedDate: String?
                if let bmDate = readingBookmarks[entry.entryId]?.updatedAtISO,
                   bmDate > (entry.readingDate ?? "") {
                    mergedDate = bmDate
                } else {
                    mergedDate = entry.readingDate
                }
                if var bm = readingBookmarks[entry.entryId],
                   (bm.baseDeviceReadingDate != entry.readingDate || bm.page != live.page) {
                    bm.page = live.page
                    bm.totalPages = live.total
                    bm.baseDeviceReadingDate = entry.readingDate
                    readingBookmarks[entry.entryId] = bm
                    bookmarksDirty = true
                }
                return entry.updatingReadingProgress(
                    currentPage: live.page,
                    totalPages: live.total,
                    readingDate: mergedDate
                )
            }

            // 2. Reconcile against local reading bookmark (preserves progress when switching books via `open2`)
            guard var bm = readingBookmarks[entry.entryId] else {
                return entry
            }

            if entry.currentPageInt == bm.page {
                if bm.baseDeviceReadingDate != entry.readingDate || bm.baseDevicePage != entry.currentPageInt {
                    bm.baseDeviceReadingDate = entry.readingDate
                    bm.baseDevicePage = entry.currentPageInt
                    readingBookmarks[entry.entryId] = bm
                    bookmarksDirty = true
                }
                let bestDate = max(entry.readingDate ?? "", bm.updatedAtISO)
                return entry.updatingReadingProgress(
                    currentPage: bm.page,
                    totalPages: max(entry.totalPageInt, bm.totalPages),
                    readingDate: bestDate.isEmpty ? entry.readingDate : bestDate
                )
            }

            let deviceMovedExternally = (entry.readingDate != bm.baseDeviceReadingDate)
                && (entry.currentPageInt != (bm.baseDevicePage ?? entry.currentPageInt))
            if deviceMovedExternally {
                // Document advanced to a different page on another client / directly on reader
                readingBookmarks[entry.entryId] = LocalReadingBookmark(
                    page: entry.currentPageInt,
                    totalPages: entry.totalPageInt,
                    updatedAtISO: entry.readingDate ?? bm.updatedAtISO,
                    baseDeviceReadingDate: entry.readingDate,
                    baseDevicePage: entry.currentPageInt
                )
                bookmarksDirty = true
                return entry
            }

            if bm.baseDeviceReadingDate != entry.readingDate {
                bm.baseDeviceReadingDate = entry.readingDate
                readingBookmarks[entry.entryId] = bm
                bookmarksDirty = true
            }
            let bestDate = max(entry.readingDate ?? "", bm.updatedAtISO)
            return entry.updatingReadingProgress(
                currentPage: bm.page,
                totalPages: max(entry.totalPageInt, bm.totalPages),
                readingDate: bestDate.isEmpty ? entry.readingDate : bestDate
            )
        }

        if bookmarksDirty {
            persistReadingBookmarks()
        }
        self.entries = merged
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
            statusBanner = String(localized: "Failed to capture screen (if asleep, press the power button on Digital Paper to wake it)")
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
            statusBanner = String(localized: "Device not connected; cannot turn page")
            return
        }

        guard let docId = activeDocumentId else {
            if let mostRecent = filteredDocuments.first {
                Task {
                    await openEntryOnDevice(mostRecent, atLastPage: true)
                }
            } else {
                statusBanner = String(localized: "No document open. Select a book from the library to open it.")
            }
            return
        }

        let previousConfirmedPage = currentPage
        let bounded = min(max(1, target), max(1, totalPages))
        currentPage = bounded
        syncViewingPanePageInMemory(documentId: docId, page: bounded, totalPages: totalPages)
        recordReadingProgress(documentId: docId, page: bounded, totalPages: totalPages, updateReadingDate: true)
        pageTurnGeneration &+= 1
        statusBanner = String(localized: "Turning to page \(bounded) / \(totalPages)...")

        if lastConfirmedPageBeforeDrain == nil {
            lastConfirmedPageBeforeDrain = (docId: docId, page: previousConfirmedPage)
        }
        pendingPageTarget = (docId: docId, page: bounded)
        postTurnSyncTask?.cancel()

        if !isDrainingPageTurns {
            Task { await drainPendingPageTurns() }
        }
    }

    private func syncViewingPanePageInMemory(documentId: String, page: Int, totalPages: Int) {
        guard !viewingPanes.isEmpty else { return }
        var updated = false
        for i in viewingPanes.indices where viewingPanes[i].entryId == documentId {
            viewingPanes[i] = viewingPanes[i].updatingPage(page, totalPages: totalPages)
            updated = true
        }
        if !updated, selectedPaneIndex < viewingPanes.count, activeDocumentId == documentId {
            viewingPanes[selectedPaneIndex] = viewingPanes[selectedPaneIndex].updatingPage(page, totalPages: totalPages)
        }
    }

    private func drainPendingPageTurns() async {
        guard !isDrainingPageTurns else { return }
        isDrainingPageTurns = true
        defer {
            isDrainingPageTurns = false
            lastConfirmedPageBeforeDrain = nil
        }

        var lastDeliveredTarget: (docId: String, page: Int)?

        while let target = pendingPageTarget {
            pendingPageTarget = nil
            let t0 = Date()
            do {
                try await client.openDocument(documentId: target.docId, page: target.page)
                lastDeliveredTarget = target
                lastConfirmedPageBeforeDrain = target
                let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                self.lastActionLatencyMs = elapsed
                self.statusBanner = String(localized: "Page \(target.page) / \(totalPages) · Sent (\(elapsed) ms)")
            } catch {
                self.statusBanner = String(localized: "Page turn failed: \(error.localizedDescription)")
                // Roll back optimistic page & bookmark if no newer turn is queued so failed turns never corrupt progress
                if pendingPageTarget == nil,
                   let fallback = lastDeliveredTarget ?? lastConfirmedPageBeforeDrain,
                   fallback.docId == activeDocumentId {
                    self.currentPage = fallback.page
                    syncViewingPanePageInMemory(documentId: fallback.docId, page: fallback.page, totalPages: totalPages)
                    recordReadingProgress(documentId: fallback.docId, page: fallback.page, totalPages: totalPages, updateReadingDate: false)
                }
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
        // In power-saving Touchpad mode (`autoMirrorScreen == false`), `open2` HTTP 204 already confirmed the page turn;
        // skip post-turn polling & screenshot downloads completely unless `totalPages` metadata is still unknown.
        if !autoMirrorScreen && totalPages > 1 {
            return
        }

        let baselineJPEG = self.lastScreenJPEGData
        let isWiredUSB: Bool
        if case .connected(let ep) = connectionState, ep.transport == .usb {
            isWiredUSB = true
        } else {
            isWiredUSB = false
        }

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
            var matchedDistinctFrame = false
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
                            matchedDistinctFrame = !isUnchangedFromPreviousPage
                        }
                        break
                    }
                }
                // Framebuffer still had the previous page; wait 350ms for PDF render commit and retry
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            self.isRefreshingScreen = false

            // Stage 3: Perform a quiet settle re-check on wired USB (or if Stage 2 exhausted retries without seeing a new frame);
            // skip duplicate JPEG downloads over Wi-Fi / Hotspot when a fresh frame was already received to save battery.
            guard isWiredUSB || !matchedDistinctFrame else { return }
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

        // Ensure any in-flight page turn on the previous book finishes delivering first
        while isDrainingPageTurns {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if let prevDocId = activeDocumentId, prevDocId != entry.entryId {
            recordReadingProgress(documentId: prevDocId, page: currentPage, totalPages: totalPages, updateReadingDate: false)
        }

        let latestEntry = entries.first(where: { $0.entryId == entry.entryId }) ?? entry
        let savedPage = entries.first(where: { $0.entryId == entry.entryId })?.currentPageInt
            ?? readingBookmarks[entry.entryId]?.page
            ?? latestEntry.currentPageInt
        let resolvedTotal = max(1, latestEntry.totalPageInt)
        let page = min(max(1, atLastPage ? savedPage : 1), resolvedTotal)

        let prevSnapshot = (
            docId: activeDocumentId,
            title: activeDocumentTitle,
            path: activeDocumentPath,
            total: totalPages,
            page: currentPage,
            sidebarId: selectedSidebarEntryId,
            panes: viewingPanes
        )

        pageTurnGeneration &+= 1
        let gen = pageTurnGeneration
        postTurnSyncTask?.cancel()

        activeDocumentId = latestEntry.entryId
        activeDocumentTitle = latestEntry.entryName
        activeDocumentPath = latestEntry.entryPath
        totalPages = resolvedTotal
        currentPage = page
        selectedSidebarEntryId = latestEntry.entryId
        viewingPanes = [DPTViewingPane.makeSinglePane(for: latestEntry, page: page, totalPages: resolvedTotal)]
        statusBanner = String(localized: "Opening “\(latestEntry.entryName)” at page \(currentPage) on Digital Paper...")

        let t0 = Date()
        do {
            try await client.openDocument(documentId: latestEntry.entryId, page: currentPage)
            recordReadingProgress(documentId: latestEntry.entryId, page: page, totalPages: resolvedTotal, updateReadingDate: true)
            let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
            lastActionLatencyMs = elapsed
            statusBanner = String(localized: "Opened “\(latestEntry.entryName)” at page \(currentPage) / \(totalPages)")
            schedulePostTurnSync(
                expectedDocId: latestEntry.entryId,
                expectedPage: currentPage,
                generation: gen,
                minimumRenderWindowMs: 950
            )
            if showTOCInspector {
                await loadTOCForActiveDocumentIfNeeded()
            }
        } catch {
            // Restore previous active book state if opening failed (e.g. device fell asleep), preserving saved bookmarks
            activeDocumentId = prevSnapshot.docId
            activeDocumentTitle = prevSnapshot.title
            activeDocumentPath = prevSnapshot.path
            totalPages = prevSnapshot.total
            currentPage = prevSnapshot.page
            selectedSidebarEntryId = prevSnapshot.sidebarId
            viewingPanes = prevSnapshot.panes
            statusBanner = String(localized: "Failed to open document: \(error.localizedDescription)")
        }
    }

    public func importSecurityScopedPDFs(urls: [URL]) async {
        var staged: [URL] = []
        for u in urls {
            if let copy = DPTIncomingPDFStager.stagePDF(from: u) {
                staged.append(copy)
            }
        }
        guard !staged.isEmpty else { return }
        await enqueueStagedPDFs(staged)
    }

    public func enqueueStagedPDFs(_ stagedURLs: [URL]) async {
        for url in stagedURLs where !pendingIncomingPDFURLs.contains(url) {
            pendingIncomingPDFURLs.append(url)
        }
        guard !pendingIncomingPDFURLs.isEmpty else { return }

        if isConnected {
            await drainPendingIncomingPDFs()
        } else {
            let queuedNames = pendingIncomingPDFURLs.map(\.lastPathComponent).joined(separator: ", ")
            statusBanner = String(localized: "Queued “\(queuedNames)” — connecting to Digital Paper to send automatically...")
            if !showPairingSheet {
                if case .connecting = connectionState {
                    // Already connecting; `connectAutomatically()` will drain once connected.
                } else {
                    await connectAutomatically()
                }
            }
        }
    }

    private func drainPendingIncomingPDFs() async {
        guard !isDrainingIncomingPDFs else { return }
        isDrainingIncomingPDFs = true
        defer { isDrainingIncomingPDFs = false }

        while !pendingIncomingPDFURLs.isEmpty, isConnected {
            while isBusyDocumentOp {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if !isConnected { return }
            }
            let batch = pendingIncomingPDFURLs
            pendingIncomingPDFURLs.removeAll()

            await uploadAndOpenPDFs(urls: batch)

            for stagedURL in batch {
                DPTIncomingPDFStager.cleanupStagedPDF(stagedURL)
            }
        }
    }

    #if os(macOS)
    public func refreshMacPDFPrintServiceStatus() {
        macPDFPrintServiceStatus = DPTMacPDFPrintService.currentStatus()
    }

    public func setMacPDFPrintServiceEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try DPTMacPDFPrintService.install()
                statusBanner = String(localized: "Enabled “Print PDF to Paper Remote” in macOS Print menu")
            } else {
                try DPTMacPDFPrintService.uninstall()
                statusBanner = String(localized: "Removed “Print PDF to Paper Remote” from macOS Print menu")
            }
        } catch {
            statusBanner = String(localized: "Failed to update macOS PDF Print Service: \(error.localizedDescription)")
        }
        refreshMacPDFPrintServiceStatus()
    }
    #endif

    public func exportDocumentTemporaryURL(_ entry: DPTEntry) async -> URL? {
        guard isConnected else { return nil }
        isBusyDocumentOp = true
        defer { isBusyDocumentOp = false }
        statusBanner = String(localized: "Downloading “\(entry.entryName)” from Digital Paper...")
        do {
            let data = try await client.downloadDocumentPDF(documentId: entry.entryId)
            let name = entry.entryName.hasSuffix(".pdf") ? entry.entryName : "\(entry.entryName).pdf"
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dst)
            try data.write(to: dst, options: .atomic)
            statusBanner = String(localized: "“\(name)” is ready")
            return dst
        } catch {
            statusBanner = String(localized: "Download failed: \(error.localizedDescription)")
            return nil
        }
    }

    public func captureScreenshotPNGTemporaryURL() async -> URL? {
        guard isConnected else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DPT_\(formatter.string(from: Date())).png"
        statusBanner = String(localized: "Capturing 1650×2200 HD PNG screenshot...")
        do {
            let pngData = try await client.takeScreenshotPNG()
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(defaultName)
            try? FileManager.default.removeItem(at: dst)
            try pngData.write(to: dst, options: .atomic)
            if let img = PlatformImage(data: pngData) {
                self.screenImage = img
            }
            statusBanner = String(localized: "HD screenshot captured")
            return dst
        } catch {
            statusBanner = String(localized: "Screenshot failed: \(error.localizedDescription)")
            return nil
        }
    }

    #if os(macOS)
    public func promptAndUploadPDF() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select PDF Document(s) to Send to Sony Digital Paper")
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
            statusBanner = String(localized: "Uploading “\(url.lastPathComponent)” to Digital Paper...")
            do {
                let docId = try await client.uploadPDF(fileURL: url, preferredParentFolderId: targetFolder)
                lastUploadedId = docId
            } catch {
                statusBanner = String(localized: "Failed to upload “\(url.lastPathComponent)”: \(error.localizedDescription)")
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
        panel.title = String(localized: "Export Digital Paper PDF (with Annotations)")
        panel.nameFieldStringValue = entry.entryName.hasSuffix(".pdf") ? entry.entryName : "\(entry.entryName).pdf"
        panel.allowedContentTypes = [.pdf]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            isBusyDocumentOp = true
            defer { isBusyDocumentOp = false }
            statusBanner = String(localized: "Downloading “\(entry.entryName)” from Digital Paper...")
            do {
                let data = try await client.downloadDocumentPDF(documentId: entry.entryId)
                try data.write(to: dstURL, options: .atomic)
                statusBanner = String(localized: "Exported “\(entry.entryName)” to \(dstURL.path)")
            } catch {
                statusBanner = String(localized: "Export failed: \(error.localizedDescription)")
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
                statusBanner = String(localized: "Deleted folder “\(entry.entryName)”")
            } else {
                try await client.deleteDocument(documentId: entry.entryId)
                if readingBookmarks.removeValue(forKey: entry.entryId) != nil {
                    persistReadingBookmarks()
                }
                statusBanner = String(localized: "Deleted “\(entry.entryName)” from Digital Paper")
            }
            await refreshDocumentList()
            await refreshDeviceMetadata()
            await syncCurrentViewingIfIdle()
        } catch {
            statusBanner = String(localized: "Delete failed: \(error.localizedDescription)")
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
            statusBanner = String(localized: "Created and opened folder “\(trimmed)”")
        } catch {
            statusBanner = String(localized: "Failed to create folder: \(error.localizedDescription)")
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
            statusBanner = String(localized: "Renamed to “\(newName)”")
        } catch {
            statusBanner = String(localized: "Rename failed: \(error.localizedDescription)")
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
                ? String(localized: "Root")
                : (entries.first(where: { $0.entryId == targetFolderId })?.entryName ?? String(localized: "Target Folder"))
            statusBanner = String(localized: "Moved “\(entry.entryName)” to “\(targetName)”")
        } catch {
            statusBanner = String(localized: "Move failed: \(error.localizedDescription)")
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
                tocErrorMessage = String(localized: "Failed to load PDF Table of Contents: \(error.localizedDescription)")
                return
            }
        }

        guard let localURL = pdfFileURL else {
            tocErrorMessage = String(localized: "Unable to cache PDF file locally")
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
                statusBanner = String(localized: "Digital Paper is asleep (press top power button on device to wake)")
            case .reboot:
                await client.disconnect()
                connectionState = .connecting(String(localized: "Digital Paper is restarting; auto-reconnecting in 30–45s..."))
                statusBanner = String(localized: "Reboot command sent; waiting for Digital Paper to restart...")
            case .shutdown:
                await client.disconnect()
                connectionState = .disconnected
                statusBanner = String(localized: "Digital Paper powered off (hold top power button to turn back on)")
            }
        } catch {
            statusBanner = String(localized: "Power command failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Device Settings & Utilities

    public func updateStandbyTimeout(_ newTimeout: DPTStandbyTimeout) async {
        guard isConnected else { return }
        standbyTimeout = newTimeout
        do {
            try await client.setStandbyTimeout(newTimeout.rawValue)
            statusBanner = String(localized: "Set auto-sleep timeout to: \(newTimeout.label)")
        } catch {
            statusBanner = String(localized: "Failed to update sleep timeout: \(error.localizedDescription)")
        }
    }

    public func updateDeviceOwner(_ newOwner: String) async {
        guard isConnected else { return }
        do {
            try await client.setOwner(newOwner)
            self.ownerName = newOwner
            statusBanner = String(localized: "Updated device owner name")
        } catch {
            statusBanner = String(localized: "Failed to update owner name: \(error.localizedDescription)")
        }
    }

    public func syncDeviceClockAndInitFlag() async {
        guard isConnected else { return }
        do {
            try await client.ensureInitializedAndSyncClock()
            statusBanner = String(localized: "Synced Digital Paper system clock")
        } catch {
            statusBanner = String(localized: "Failed to sync clock: \(error.localizedDescription)")
        }
    }

    #if os(macOS)
    public func saveHighResScreenshotPNG() {
        guard isConnected else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DPT_\(formatter.string(from: Date())).png"

        let panel = NSSavePanel()
        panel.title = String(localized: "Save Digital Paper HD PNG Screenshot (1650×2200)")
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.png]

        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        Task {
            statusBanner = String(localized: "Capturing 1650×2200 HD PNG screenshot...")
            do {
                let pngData = try await client.takeScreenshotPNG()
                try pngData.write(to: dstURL, options: .atomic)
                if let img = PlatformImage(data: pngData) {
                    self.screenImage = img
                }
                statusBanner = String(localized: "Saved HD screenshot to \(dstURL.lastPathComponent)")
            } catch {
                statusBanner = String(localized: "Failed to save screenshot: \(error.localizedDescription)")
            }
        }
    }
    #endif
}

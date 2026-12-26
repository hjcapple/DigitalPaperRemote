import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(macOS)
private enum PendingExternalItem {
    case stagedPDF(URL)
    case keyBackup(URL)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keyMonitor: Any?
    weak var viewModel: ControllerViewModel? {
        didSet {
            flushPendingExternalItemsIfNeeded()
        }
    }

    private var pendingExternalItems: [PendingExternalItem] = []
    private var recentlyHandledPaths: [String: Date] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        DPTMacPDFPrintService.syncOnAppLaunch()
        viewModel?.refreshMacPDFPrintServiceStatus()
        consumeCommandLinePrintArguments()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let vm = self.viewModel else { return event }
            if let responder = event.window?.firstResponder, responder is NSTextView {
                return event
            }
            if vm.showPairingSheet || vm.showWifiSheet {
                return event
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
                return event
            }

            switch event.keyCode {
            case 49: // Space
                if mods.contains(.shift) {
                    vm.previousPage()
                } else {
                    vm.nextPage()
                }
                return nil
            case 124, 121, 38, 37: // Right, PageDown, J, L
                vm.nextPage()
                return nil
            case 123, 116, 40, 4: // Left, PageUp, K, H
                vm.previousPage()
                return nil
            case 115: // Home
                vm.firstPage()
                return nil
            case 119: // End
                vm.lastPage()
                return nil
            default:
                return event
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        viewModel?.refreshMacPDFPrintServiceStatus()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        receiveExternalURLs(urls)
    }

    func receiveExternalURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)

        let now = Date()
        recentlyHandledPaths = recentlyHandledPaths.filter { now.timeIntervalSince($0.value) < 3.0 }

        var newItems: [PendingExternalItem] = []
        for url in urls where url.isFileURL {
            let key = url.standardizedFileURL.path
            if let prev = recentlyHandledPaths[key], now.timeIntervalSince(prev) < 3.0 {
                continue
            }
            recentlyHandledPaths[key] = now

            if let stagedPDF = DPTIncomingPDFStager.stagePDF(from: url) {
                newItems.append(.stagedPDF(stagedPDF))
            } else {
                newItems.append(.keyBackup(url))
            }
        }

        guard !newItems.isEmpty else { return }
        pendingExternalItems.append(contentsOf: newItems)
        flushPendingExternalItemsIfNeeded()
    }

    private func flushPendingExternalItemsIfNeeded() {
        guard let vm = viewModel, !pendingExternalItems.isEmpty else { return }
        let items = pendingExternalItems
        pendingExternalItems.removeAll()

        var stagedPDFs: [URL] = []
        for item in items {
            switch item {
            case .stagedPDF(let pdfURL):
                stagedPDFs.append(pdfURL)
            case .keyBackup(let backupURL):
                vm.importBackupFromSecurityScopedURL(backupURL)
            }
        }

        if !stagedPDFs.isEmpty {
            Task {
                await vm.enqueueStagedPDFs(stagedPDFs)
            }
        }
    }

    private func consumeCommandLinePrintArguments() {
        let args = CommandLine.arguments
        guard args.count > 1 else { return }
        var urls: [URL] = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--print", i + 1 < args.count {
                urls.append(URL(fileURLWithPath: args[i + 1]))
                i += 2
                continue
            }
            if !arg.hasPrefix("-"), arg.lowercased().hasSuffix(".pdf"),
               FileManager.default.fileExists(atPath: arg) {
                urls.append(URL(fileURLWithPath: arg))
            }
            i += 1
        }
        if !urls.isEmpty {
            receiveExternalURLs(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#endif

@main
struct DigitalPaperRemoteApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var miniController: MiniRemoteWindowController?
    #else
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @StateObject private var viewModel = ControllerViewModel()

    init() {
        #if os(macOS)
        if CommandLine.arguments.contains("--self-test") {
            Self.runCLISelfTestAndExit()
        }
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            MainWindowView(
                vm: viewModel,
                onToggleMiniRemote: {
                    toggleMiniRemote()
                }
            )
            .frame(minWidth: 820, idealWidth: 1120, minHeight: 620, idealHeight: 800)
            .handlesExternalEvents(preferring: Set(["*"]), allowing: Set(["*"]))
            .onAppear {
                appDelegate.viewModel = viewModel
                viewModel.refreshMacPDFPrintServiceStatus()
                viewModel.start()
            }
            .onOpenURL { url in
                appDelegate.receiveExternalURLs([url])
            }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            SidebarCommands()

            CommandGroup(after: .newItem) {
                Button("Import PDF to Digital Paper & Open...") {
                    viewModel.promptAndUploadPDF()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(!viewModel.isConnected)

                Button("New Category Folder...") {
                    viewModel.requestNewFolderPrompt()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected)

                Divider()

                Button("Export Current Document to Mac...") {
                    viewModel.exportActiveDocumentToMac()
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!viewModel.isConnected || viewModel.activeDocumentId == nil)

                Button("Save HD PNG Screenshot...") {
                    viewModel.saveHighResScreenshotPNG()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected)
            }

            CommandGroup(after: .sidebar) {
                Button(viewModel.showTOCInspector ? String(localized: "Hide Table of Contents") : String(localized: "Show Table of Contents")) {
                    viewModel.showTOCInspector.toggle()
                }
                .keyboardShortcut("t", modifiers: [.command])

                Button("Refresh Screen") {
                    Task { await viewModel.refreshScreenImage() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!viewModel.isConnected)

                Button("Toggle Floating Mini Remote") {
                    toggleMiniRemote()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }

            CommandMenu("Navigate") {
                Button("Next") { viewModel.nextPage() }
                    .keyboardShortcut("]", modifiers: [.command])
                Button("Previous") { viewModel.previousPage() }
                    .keyboardShortcut("[", modifiers: [.command])
                Divider()
                Button("Forward 10 Pages") { viewModel.stepPage(by: 10) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Back 10 Pages") { viewModel.stepPage(by: -10) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("First Page") { viewModel.firstPage() }
                Button("Last Page") { viewModel.lastPage() }
                Divider()
                Button("Go to Page...") {
                    viewModel.requestFocusPageJump()
                }
                .keyboardShortcut("g", modifiers: [.command])
                Divider()
                Button("Toggle Standard / Manga Page Direction") {
                    viewModel.readingDirection = (viewModel.readingDirection == .leftToRight) ? .rightToLeft : .leftToRight
                }
            }
        }

        Settings {
            AppSettingsView(vm: viewModel)
        }
        #else
        WindowGroup {
            iOSMainTabView(vm: viewModel)
                .onAppear {
                    viewModel.start()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        viewModel.handleSceneBecameActive()
                    case .background:
                        viewModel.handleSceneDidEnterBackground()
                    default:
                        break
                    }
                }
                .onOpenURL { url in
                    if let staged = DPTIncomingPDFStager.stagePDF(from: url) {
                        Task {
                            await viewModel.enqueueStagedPDFs([staged])
                        }
                    } else {
                        viewModel.importBackupFromSecurityScopedURL(url)
                    }
                }
        }
        #endif
    }

    #if os(macOS)
    private func toggleMiniRemote() {
        if miniController == nil {
            miniController = MiniRemoteWindowController(viewModel: viewModel)
        }
        miniController?.toggle()
    }

    // MARK: - Automated End-to-End Hardware Self-Test (`--self-test`)

    private static func runCLISelfTestAndExit() -> Never {
        let sema = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var exitCode: Int32 = 0

        Task.detached {
            do {
                print("[SelfTest] 1. Verifying standalone RSA-2048 keygen & signing...")
                let (testPriv, testPub) = try DPTAuthStore.generateRSA2048KeyPair()
                let testSig = try DPTAuthStore.signNonce("standalone-test-nonce", privateKeyPEM: testPriv)
                assert(!testPub.isEmpty && !testSig.isEmpty)
                print("[SelfTest] RSA-2048 keygen OK (pub=\(testPub.count)B, sig=\(testSig.count)B)")

                print("[SelfTest] 2. Checking USB endpoints...")
                _ = DPTUsbDiscovery.switchSerialDevicesToEthernetIfNeeded()
                let usbList = DPTUsbDiscovery.discoverUSBEndpoints()
                print("[SelfTest] Found \(usbList.count) USB endpoint(s): \(usbList.map { "\($0.host)%\($0.bsdInterface ?? "")" })")

                let client = DPTClient()
                var connectedInfo: DPTRegisterInfo?
                for ep in usbList {
                    if let iface = ep.bsdInterface {
                        _ = DPTUsbDiscovery.warmUpNDPAndListPeerIPv6(bsdInterface: iface)
                    }
                    if let info = try? await client.connect(to: ep) {
                        connectedInfo = info
                        print("[SelfTest] Connected via USB: model=\(info.modelName ?? "?"), serial=\(info.serialNumber ?? "?")")
                        break
                    }
                }

                if connectedInfo == nil {
                    let wifiEp = DPTConnectionEndpoint(transport: .wifi, host: "digitalpaper.local", bsdInterface: nil, usbSerialNumber: nil, productName: "Digital Paper")
                    let info = try await client.connect(to: wifiEp)
                    connectedInfo = info
                    print("[SelfTest] Connected via Wi-Fi: model=\(info.modelName ?? "?"), serial=\(info.serialNumber ?? "?")")
                }

                let activeCred = await client.activeCredentials()
                print("[SelfTest] 3. Active credential store: standalone=\(activeCred?.isStandaloneStore ?? false), path=\(activeCred?.sourcePath ?? "none")")

                let bat = try await client.getBatteryStatus()
                print("[SelfTest] 4. Battery: \(bat.level ?? "?")% (\(bat.status ?? "?"))")

                let viewing = try await client.getCurrentViewing()
                if let first = viewing.views?.first {
                    print("[SelfTest] 5. Current viewing: \(first.displayName) — page \(first.currentPageInt)/\(first.totalPageInt)")
                } else {
                    print("[SelfTest] 5. Current viewing: idle/home")
                }

                let docs = try await client.listAllEntries()
                print("[SelfTest] 6. Entries count: \(docs.count) (folders=\(docs.filter { $0.isFolder }.count), docs=\(docs.filter { $0.isDocument }.count))")

                if let firstView = viewing.views?.first {
                    let entryMeta = docs.first(where: { $0.entryId == firstView.entryId })
                    let pdfData = try await client.downloadDocumentPDF(documentId: firstView.entryId)
                    if let cachedURL = DPTPDFTocExtractor.storeCachedPDF(
                        data: pdfData,
                        documentId: firstView.entryId,
                        modifiedDate: entryMeta?.modifiedDate
                    ) {
                        let toc = DPTPDFTocExtractor.extractTOC(from: cachedURL)
                        print("[SelfTest] 7. Extracted PDF TOC top-level chapters: \(toc.count)")
                    }
                }

                await client.disconnect()
                print("[SelfTest] ALL STANDALONE CHECKS PASSED!")
            } catch {
                print("[SelfTest] FAILED: \(error.localizedDescription)")
                exitCode = 1
            }
            sema.signal()
        }

        sema.wait()
        Foundation.exit(exitCode)
    }
    #endif
}

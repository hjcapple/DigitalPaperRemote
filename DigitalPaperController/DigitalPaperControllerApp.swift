import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(macOS)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keyMonitor: Any?
    weak var viewModel: ControllerViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#endif

@main
struct DigitalPaperControllerApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var miniController: MiniRemoteWindowController?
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
            .onAppear {
                appDelegate.viewModel = viewModel
                viewModel.start()
            }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            SidebarCommands()

            CommandGroup(after: .newItem) {
                Button("导入 PDF 到电子纸并打开...") {
                    viewModel.promptAndUploadPDF()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(!viewModel.isConnected)

                Button("导出当前阅读文档到 Mac...") {
                    viewModel.exportActiveDocumentToMac()
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!viewModel.isConnected || viewModel.activeDocumentId == nil)

                Button("保存高清 PNG 截图...") {
                    viewModel.saveHighResScreenshotPNG()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!viewModel.isConnected)
            }

            CommandMenu("翻页") {
                Button("下一页") { viewModel.nextPage() }
                    .keyboardShortcut("]", modifiers: [.command])
                Button("上一页") { viewModel.previousPage() }
                    .keyboardShortcut("[", modifiers: [.command])
                Divider()
                Button("向后翻 10 页") { viewModel.stepPage(by: 10) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("向前翻 10 页") { viewModel.stepPage(by: -10) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("第一页") { viewModel.firstPage() }
                Button("最后一页") { viewModel.lastPage() }
                Divider()
                Button("跳转到页码...") {
                    viewModel.requestFocusPageJump()
                }
                .keyboardShortcut("g", modifiers: [.command])
                Button(viewModel.showTOCInspector ? "隐藏本书章节目录" : "显示本书章节目录") {
                    viewModel.showTOCInspector.toggle()
                }
                .keyboardShortcut("t", modifiers: [.command])
                Divider()
                Button("切换常规 / 日漫翻页方向") {
                    viewModel.readingDirection = (viewModel.readingDirection == .leftToRight) ? .rightToLeft : .leftToRight
                }
            }

            CommandMenu("设备") {
                Button("刷新电子纸画面") {
                    Task { await viewModel.refreshScreenImage() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!viewModel.isConnected)

                Button("打开/关闭迷你置顶悬浮窗") {
                    toggleMiniRemote()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Divider()

                Button("配对新设备 / 重新配对...") {
                    Task { await viewModel.openPairingWizard() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("电子纸 Wi-Fi 无线网络配置...") {
                    viewModel.showWifiSheet = true
                }
                .disabled(!viewModel.isConnected)

                Menu("远程电源控制") {
                    Button("立即休眠电子纸...") {
                        viewModel.pendingPowerAction = .sleep
                    }
                    Button("重启电子纸...") {
                        viewModel.pendingPowerAction = .reboot
                    }
                    Divider()
                    Button("彻底关闭电子纸电源...", role: .destructive) {
                        viewModel.pendingPowerAction = .shutdown
                    }
                }
                .disabled(!viewModel.isConnected)

                Divider()

                Button("导出配对密钥备份 (.dptkey)...") {
                    viewModel.exportKeyBackup()
                }

                Button("导入配对密钥备份...") {
                    viewModel.importKeyBackup()
                }
            }
        }

        Settings {
            AppSettingsView(vm: viewModel)
        }
        #else
        WindowGroup {
            iOSLibraryView(vm: viewModel)
                .onAppear {
                    viewModel.start()
                }
                .onOpenURL { url in
                    let ext = url.pathExtension.lowercased()
                    if ext == "pdf" {
                        Task {
                            await viewModel.importSecurityScopedPDFs(urls: [url])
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

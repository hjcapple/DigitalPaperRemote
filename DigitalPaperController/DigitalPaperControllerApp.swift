import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var keyMonitor: Any?
    weak var viewModel: ControllerViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let vm = self.viewModel else { return event }
            // Do not hijack keystrokes when typing in a TextField / NSTextView
            if let responder = event.window?.firstResponder, responder is NSTextView {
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
            case 124, 125, 121, 38, 37: // Right, Down, PageDown, J, L
                vm.nextPage()
                return nil
            case 123, 126, 116, 40, 4: // Left, Up, PageUp, K, H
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

@main
struct DigitalPaperControllerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = ControllerViewModel()
    @State private var miniController: MiniRemoteWindowController?

    init() {
        if CommandLine.arguments.contains("--self-test") {
            Self.runCLISelfTestAndExit()
        }
    }

    var body: some Scene {
        WindowGroup("Sony Digital Paper 鼠标翻页与远程控制器") {
            MainWindowView(
                vm: viewModel,
                onToggleMiniRemote: {
                    if miniController == nil {
                        miniController = MiniRemoteWindowController(viewModel: viewModel)
                    }
                    miniController?.toggle()
                }
            )
            .frame(minWidth: 900, idealWidth: 1080, minHeight: 640, idealHeight: 780)
            .onAppear {
                appDelegate.viewModel = viewModel
                viewModel.start()
            }
        }
        .commands {
            CommandMenu("翻页控制") {
                Button("下一页") { viewModel.nextPage() }
                    .keyboardShortcut("]", modifiers: [.command])
                Button("上一页") { viewModel.previousPage() }
                    .keyboardShortcut("[", modifiers: [.command])
                Divider()
                Button("向后翻 10 页") { viewModel.stepPage(by: 10) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("向前翻 10 页") { viewModel.stepPage(by: -10) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                Button("刷新电子纸画面") {
                    Task { await viewModel.refreshScreenImage() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("打开/关闭迷你置顶遥控器") {
                    if miniController == nil {
                        miniController = MiniRemoteWindowController(viewModel: viewModel)
                    }
                    miniController?.toggle()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("配对新设备 / 重新配对...") {
                    Task { await viewModel.openPairingWizard() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("电子纸 Wi-Fi 管理...") {
                    viewModel.showWifiSheet = true
                }
                .disabled(!viewModel.isConnected)
                Button("导出配对密钥备份 (.dptkey)...") {
                    viewModel.exportKeyBackup()
                }
            }
        }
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
                print("[SelfTest] 6. Entries count: \(docs.count)")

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
}

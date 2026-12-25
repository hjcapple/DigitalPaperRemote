import SwiftUI
import UniformTypeIdentifiers

public struct PairingSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @FocusState private var isPINFocused: Bool
    @State private var showKeyImporter: Bool = false

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text("索尼电子纸独立配对向导")
                        .font(.title3.weight(.bold))
                    Text("无需官方 App，也无需触摸电子纸屏幕")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            switch vm.pairingStage {
            case .idle, .searchingDevice:
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text(vm.pairingStatusMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    #if os(macOS)
                    Text("请确保电子纸已通过 USB 数据线或同一 Wi-Fi 连接且处于开机状态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    #else
                    Text("请确保 iPhone 与电子纸连接在同一个 Wi-Fi 网络且电子纸处于唤醒状态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    #endif
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .awaitingPIN(let deviceTitle):
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("已触发配对：\(deviceTitle)")
                            .font(.subheadline.weight(.semibold))
                    }

                    Text("请看一眼索尼电子纸墨水屏，屏幕上已自动弹出一串数字 PIN 码（无需点击墨水屏），请在下方输入该数字：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Spacer()
                        TextField("输入屏幕上的 PIN 码", text: $vm.pairingPINInput)
                            .focused($isPINFocused)
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .frame(maxWidth: 240)
                            .onAppear {
                                isPINFocused = true
                            }
                            .onSubmit {
                                Task { await vm.submitPairingPIN() }
                            }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    if let err = vm.pairingErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .submittingPIN:
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text("正在校验 PIN 码、生成 RSA-2048 密钥对并完成设备初始化...")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .failed(let reason):
                VStack(alignment: .leading, spacing: 12) {
                    Label("配对未能发起", systemImage: "xmark.octagon.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        TextField("电子纸 IP 或 digitalpaper.local", text: $vm.wifiHostFallback)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #endif
                        Button("重试") {
                            Task { await vm.beginStandalonePairing() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            }

            Divider()

            HStack {
                Button("导入 .dptkey 备份...") {
                    #if os(macOS)
                    vm.importKeyBackup()
                    #else
                    showKeyImporter = true
                    #endif
                }
                #if os(macOS)
                .buttonStyle(.link)
                #else
                .font(.footnote)
                #endif

                Spacer()

                Button("取消") {
                    Task { await vm.cancelStandalonePairing() }
                }
                .keyboardShortcut(.cancelAction)

                if case .awaitingPIN = vm.pairingStage {
                    Button("完成配对") {
                        Task { await vm.submitPairingPIN() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.pairingPINInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 470)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .fileImporter(
            isPresented: $showKeyImporter,
            allowedContentTypes: [.data, .json, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                vm.importBackupFromSecurityScopedURL(first)
            }
        }
    }
}

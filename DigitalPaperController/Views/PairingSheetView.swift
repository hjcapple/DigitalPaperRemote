import SwiftUI

public struct PairingSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @FocusState private var isPINFocused: Bool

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
                    Text("无需安装官方 Digital Paper App，也无需触摸电子纸屏幕")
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
                    Text("请确保电子纸已用 USB 数据线连接到此 Mac 且处于开机状态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

                    Text("现在请看一眼你的索尼电子纸墨水屏，屏幕上会自动弹出一串数字 PIN 码（无需点击电子纸屏幕），请在下方输入该数字：")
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
                            .frame(width: 240)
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

                    Button("重新检测并发起配对") {
                        Task { await vm.beginStandalonePairing() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            }

            Divider()

            HStack {
                Button("已有密钥备份？直接导入...") {
                    vm.importKeyBackup()
                }
                .buttonStyle(.link)
                .help("如果屏幕连显示都彻底损坏看不见 PIN 码，可直接导入之前备份的 .dptkey 文件或密钥文件夹")

                Spacer()

                Button("取消") {
                    Task { await vm.cancelStandalonePairing() }
                }
                .keyboardShortcut(.cancelAction)

                if case .awaitingPIN = vm.pairingStage {
                    Button("完成配对并连接") {
                        Task { await vm.submitPairingPIN() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.pairingPINInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 470)
    }
}

#if os(macOS)
import SwiftUI

public struct AppSettingsView: View {
    @ObservedObject var vm: ControllerViewModel
    @State private var editingOwner: String = ""

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        TabView {
            interactionTab
                .tabItem {
                    Label("翻页与交互", systemImage: "cursorarrow.click.2")
                }

            deviceTab
                .tabItem {
                    Label("设备与防休眠", systemImage: "ipad.and.iphone")
                }

            pairingAndBackupTab
                .tabItem {
                    Label("配对与密钥备份", systemImage: "key.viewfinder")
                }
        }
        .frame(width: 480, height: 370)
        .onAppear {
            editingOwner = vm.ownerName
        }
    }

    private var interactionTab: some View {
        Form {
            Section("鼠标点击与阅读习惯") {
                Picker("点击翻页方向", selection: $vm.readingDirection) {
                    ForEach(ReadingDirection.allCases) { dir in
                        Text(dir.label).tag(dir)
                    }
                }

                Picker("单次翻页步长", selection: $vm.pageStep) {
                    Text("单页（每次 1 页）").tag(1)
                    Text("双页跨页（每次 2 页）").tag(2)
                    Text("快速浏览（每次 5 页）").tag(5)
                }

                Toggle("允许鼠标滚轮 / 触控板双指上下滑动翻页", isOn: $vm.scrollWheelTurnsPage)
                Toggle("翻页后自动同步电子纸屏幕画面到 Mac", isOn: $vm.autoMirrorScreen)
            }

            Section {
                Text("提示：在右侧画面区，鼠标左键点击左/右侧即可翻页；在任意位置点「鼠标右键」固定返回上一页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var deviceTab: some View {
        Form {
            Section("电源与显示管理（坏屏免触控设置）") {
                Picker("电子纸自动休眠时间", selection: Binding(
                    get: { vm.standbyTimeout },
                    set: { newVal in
                        Task { await vm.updateStandbyTimeout(newVal) }
                    }
                )) {
                    ForEach(DPTStandbyTimeout.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .disabled(!vm.isConnected)

                HStack {
                    TextField("机主名称 (Owner)", text: $editingOwner)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!vm.isConnected)
                    Button("保存") {
                        Task { await vm.updateDeviceOwner(editingOwner) }
                    }
                    .disabled(!vm.isConnected || editingOwner == vm.ownerName)
                }
            }

            Section("无线网络与系统维护") {
                HStack {
                    Button("管理电子纸 Wi-Fi 热点...") {
                        vm.showWifiSheet = true
                    }
                    .disabled(!vm.isConnected)

                    Button("同步系统时间与激活状态") {
                        Task { await vm.syncDeviceClockAndInitFlag() }
                    }
                    .disabled(!vm.isConnected)

                    Spacer()
                }

                if vm.isConnected {
                    HStack {
                        Text("设备信息")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(vm.deviceModelName) · 序列号 \(vm.serialNumber) · 固件 \(vm.firmwareVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("远程电源控制（免触屏操作）") {
                HStack(spacing: 10) {
                    Button("立即休眠") {
                        vm.pendingPowerAction = .sleep
                    }
                    .disabled(!vm.isConnected)

                    Button("重启电子纸...") {
                        vm.pendingPowerAction = .reboot
                    }
                    .disabled(!vm.isConnected)

                    Button("彻底关机...", role: .destructive) {
                        vm.pendingPowerAction = .shutdown
                    }
                    .disabled(!vm.isConnected)

                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    private var pairingAndBackupTab: some View {
        Form {
            Section("独立密钥库状态") {
                if let cred = vm.activeCredentialInfo {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cred.isStandaloneStore ? "已启用本软件独立密钥库（完全不依赖官方 App）" : "当前读取外部密钥目录")
                                .font(.callout.weight(.medium))
                            Text(cred.sourcePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } else {
                    Text("当前尚未加载已配对设备的密钥")
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("配对新设备 / 重新配对...") {
                        Task { await vm.openPairingWizard() }
                    }

                    Button("导出密钥备份 (.dptkey)...") {
                        vm.exportKeyBackup()
                    }

                    Button("导入密钥备份...") {
                        vm.importKeyBackup()
                    }
                }
            }

            Section("无线连接回退地址") {
                TextField("Wi-Fi 主机名或 IP（默认 digitalpaper.local）", text: $vm.wifiHostFallback)
            }
        }
        .formStyle(.grouped)
    }
}
#endif

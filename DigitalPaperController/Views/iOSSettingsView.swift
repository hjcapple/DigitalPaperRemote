#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

public struct iOSSettingsView: View {
    @ObservedObject var vm: ControllerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showKeyImporter: Bool = false
    @State private var shareItem: ShareableURLItem?
    @State private var editingOwner: String = ""

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("电子纸地址")
                        Spacer()
                        TextField("digitalpaper.local 或 IP", text: $vm.wifiHostFallback)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }

                    Button {
                        Task { await vm.connectAutomatically() }
                    } label: {
                        Label("立即扫描并重连 Wi-Fi", systemImage: "arrow.triangle.2.circlepath")
                    }
                } header: {
                    Text("局域网无线连接")
                } footer: {
                    Text("默认自动通过 Bonjour 搜索同一 Wi-Fi 下的索尼电子纸；若路由器隔离了广播，可直接填入电子纸的局域网 IP。")
                }

                Section("独立配对与密钥备份") {
                    if let cred = vm.activeCredentialInfo {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundStyle(.green)
                            Text("已保存配对密钥 (\(cred.workspaceSerial ?? "已就绪"))")
                                .font(.subheadline)
                        }
                    } else {
                        Text("当前手机尚未保存配对密钥")
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            await vm.openPairingWizard()
                        }
                    } label: {
                        Label("发起 PIN 码独立配对...", systemImage: "link.badge.plus")
                    }

                    Button {
                        showKeyImporter = true
                    } label: {
                        Label("从「文件 / AirDrop」导入 .dptkey 备份...", systemImage: "square.and.arrow.down")
                    }

                    if vm.activeCredentialInfo != nil {
                        Button {
                            if let url = vm.createBackupTemporaryFileURL() {
                                shareItem = ShareableURLItem(url: url)
                            }
                        } label: {
                            Label("导出 / 分享当前 .dptkey 密钥备份...", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section("阅读与触控习惯") {
                    Picker("点击与滑动方向", selection: $vm.readingDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }

                    Picker("单次翻页步长", selection: $vm.pageStep) {
                        Text("单页 (1 页)").tag(1)
                        Text("跨双页 (2 页)").tag(2)
                        Text("快翻 (5 页)").tag(5)
                    }

                    Toggle("翻页后自动同步电子纸画面", isOn: $vm.autoMirrorScreen)
                    Toggle("在翻页界面保持手机屏幕常亮", isOn: $vm.keepPhoneAwakeInReader)
                }

                Section("电子纸设备与防休眠设置") {
                    Picker("设备自动休眠", selection: Binding(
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
                        Text("机主名称")
                        Spacer()
                        TextField("未设置", text: $editingOwner)
                            .multilineTextAlignment(.trailing)
                            .disabled(!vm.isConnected)
                        if editingOwner != vm.ownerName {
                            Button("保存") {
                                Task { await vm.updateDeviceOwner(editingOwner) }
                            }
                            .font(.callout.weight(.semibold))
                        }
                    }

                    Button {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            vm.showWifiSheet = true
                        }
                    } label: {
                        Label("管理电子纸连接的热点 Wi-Fi...", systemImage: "wifi")
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        Task { await vm.syncDeviceClockAndInitFlag() }
                    } label: {
                        Label("同步电子纸系统时间", systemImage: "clock.arrow.2.circlepath")
                    }
                    .disabled(!vm.isConnected)
                }

                if vm.isConnected {
                    Section("远程电源控制") {
                        Button("使电子纸进入休眠...") {
                            dismiss()
                            vm.pendingPowerAction = .sleep
                        }
                        Button("重启电子纸...") {
                            dismiss()
                            vm.pendingPowerAction = .reboot
                        }
                        Button("彻底关闭电子纸电源...", role: .destructive) {
                            dismiss()
                            vm.pendingPowerAction = .shutdown
                        }
                    }
                }
            }
            .navigationTitle("设置与配对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                editingOwner = vm.ownerName
            }
            .fileImporter(
                isPresented: $showKeyImporter,
                allowedContentTypes: [.data, .json, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    vm.importBackupFromSecurityScopedURL(first)
                }
            }
            .sheet(item: $shareItem) { item in
                iOSActivityShareSheet(items: [item.url])
            }
        }
    }
}
#endif

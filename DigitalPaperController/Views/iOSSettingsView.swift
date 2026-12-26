#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

public struct iOSSettingsView: View {
    @ObservedObject var vm: ControllerViewModel
    let isModalSheet: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var shareItem: ShareableURLItem?
    @State private var editingOwner: String = ""

    public init(vm: ControllerViewModel, isModalSheet: Bool = false) {
        self.vm = vm
        self.isModalSheet = isModalSheet
    }

    public var body: some View {
        NavigationStack {
            Form {
                deviceOverviewSection

                readingPreferencesSection

                deviceSystemSection

                pairingAndBackupSection

                if vm.isConnected {
                    powerControlSection
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(isModalSheet ? .inline : .large)
            .toolbar {
                if isModalSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .onAppear {
                editingOwner = vm.ownerName
            }
            .sheet(item: $shareItem) { item in
                iOSActivityShareSheet(items: [item.url])
            }
        }
    }

    // MARK: - Sections

    private var deviceOverviewSection: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill((vm.isConnected ? Color.green : Color.orange).opacity(0.15))
                        .frame(width: 42, height: 42)
                    Image(systemName: vm.isConnected ? "ipad.landscape.badge.play" : "wifi.exclamationmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(vm.isConnected ? .green : .orange)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(vm.isConnected ? String(localized: "\(vm.deviceModelName) 已连接") : String(localized: "尚未连接到电子纸"))
                        .font(.subheadline.weight(.semibold))
                    Text(deviceDetailStatusLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(.vertical, 2)

            HStack {
                Text("局域网地址")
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
                Label("扫描并重新连接 Wi-Fi", systemImage: "arrow.triangle.2.circlepath")
            }
        } header: {
            Text("电子纸连接状态")
        } footer: {
            Text("默认通过局域网 Bonjour 自动寻找同一 Wi-Fi 下的索尼电子纸；也可直接填入电子纸的局域网 IP。")
        }
    }

    private var readingPreferencesSection: some View {
        Section("阅读与翻页习惯") {
            Picker("点击与滑动方向", selection: $vm.readingDirection) {
                ForEach(ReadingDirection.allCases) { dir in
                    Text(dir.label).tag(dir)
                }
            }

            Picker("单次翻页步长", selection: $vm.pageStep) {
                Text("单页 (每次 1 页)").tag(1)
                Text("跨双页 (每次 2 页)").tag(2)
                Text("快翻 (每次 5 页)").tag(5)
            }

            Toggle("翻页后自动同步电子纸画面", isOn: $vm.autoMirrorScreen)
            Toggle("在翻页界面保持手机屏幕常亮", isOn: $vm.keepPhoneAwakeInReader)
        }
    }

    private var deviceSystemSection: some View {
        Section("电子纸系统设置") {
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
                if isModalSheet {
                    dismiss()
                    Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        vm.showWifiSheet = true
                    }
                } else {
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
    }

    private var pairingAndBackupSection: some View {
        Section("独立配对与密钥管理") {
            if let cred = vm.activeCredentialInfo {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                    let snText = cred.workspaceSerial ?? String(localized: "已就绪")
                    Text("已保存配对密钥 (\(snText))")
                        .font(.subheadline)
                }
            } else {
                Text("当前手机尚未保存配对密钥")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                if isModalSheet {
                    dismiss()
                    Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        await vm.openPairingWizard()
                    }
                } else {
                    Task { await vm.openPairingWizard() }
                }
            } label: {
                Label("发起 PIN 码独立配对...", systemImage: "link.badge.plus")
            }

            Button {
                iOSDocumentPicker.present(contentTypes: [.data, .json, .item], allowsMultipleSelection: false) { urls in
                    if let first = urls.first {
                        vm.importBackupFromSecurityScopedURL(first)
                    }
                }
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
    }

    private var powerControlSection: some View {
        Section("远程电源控制") {
            Button {
                triggerPower(.sleep)
            } label: {
                Label("使电子纸进入休眠...", systemImage: "moon.zzz")
            }

            Button {
                triggerPower(.reboot)
            } label: {
                Label("重启电子纸...", systemImage: "arrow.triangle.2.circlepath.circle")
            }

            Button(role: .destructive) {
                triggerPower(.shutdown)
            } label: {
                Label("彻底关闭电子纸电源...", systemImage: "power")
            }
        }
    }

    private func triggerPower(_ action: DPTPowerAction) {
        if isModalSheet {
            dismiss()
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                vm.pendingPowerAction = action
            }
        } else {
            vm.pendingPowerAction = action
        }
    }

    private var deviceDetailStatusLine: String {
        guard vm.isConnected else { return vm.statusBanner }
        var items: [String] = []
        if let bat = vm.battery, let lvl = bat.levelInt {
            let bolt = bat.isCharging ? "⚡" : ""
            items.append(String(localized: "电量 \(lvl)%\(bolt)"))
        }
        if let st = vm.storage, let avail = st.availableBytes {
            items.append(String(localized: "可用 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file))"))
        }
        if !vm.firmwareVersion.isEmpty {
            items.append(String(localized: "固件 \(vm.firmwareVersion)"))
        }
        return items.isEmpty ? String(localized: "已就绪") : items.joined(separator: " · ")
    }
}
#endif

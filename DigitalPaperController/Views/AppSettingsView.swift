#if os(macOS)
import SwiftUI

public struct AppSettingsView: View {
    @ObservedObject var vm: ControllerViewModel

    @State private var editingOwner: String = ""
    @State private var confirmPowerAction: DPTPowerAction?
    @State private var showLocalPairingSheet: Bool = false

    // Inline Wi-Fi configuration state
    @State private var selectedAP: DPTWifiAccessPoint?
    @State private var manualSSID: String = ""
    @State private var manualSecurity: String = "psk"
    @State private var wifiPassword: String = ""
    @State private var useManualSSID: Bool = false

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        TabView {
            interactionTab
                .tabItem {
                    Label("阅读与交互", systemImage: "cursorarrow.click.2")
                }

            deviceAndPowerTab
                .tabItem {
                    Label("设备与电源", systemImage: "ipad.landscape")
                }

            wifiTab
                .tabItem {
                    Label("无线网络", systemImage: "wifi")
                }

            pairingAndBackupTab
                .tabItem {
                    Label("配对与备份", systemImage: "key.viewfinder")
                }
        }
        .frame(width: 540, height: 430)
        .onAppear {
            editingOwner = vm.ownerName
        }
        .onChange(of: vm.ownerName) { _, newValue in
            editingOwner = newValue
        }
        .sheet(isPresented: $showLocalPairingSheet) {
            PairingSheetView(vm: vm)
                .onChange(of: vm.showPairingSheet) { _, val in
                    if !val {
                        showLocalPairingSheet = false
                    }
                }
        }
        .alert(
            confirmPowerAction?.title ?? String(localized: "电源控制"),
            isPresented: Binding(
                get: { confirmPowerAction != nil },
                set: { if !$0 { confirmPowerAction = nil } }
            ),
            presenting: confirmPowerAction
        ) { action in
            Button(action.title, role: action == .shutdown ? .destructive : nil) {
                Task { await vm.performPowerAction(action) }
                confirmPowerAction = nil
            }
            Button("取消", role: .cancel) {
                confirmPowerAction = nil
            }
        } message: { action in
            Text(action.confirmationMessage)
        }
    }

    // MARK: - Tab 1: Reading & Mouse Interaction

    private var interactionTab: some View {
        Form {
            Section("鼠标点击与翻页习惯") {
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
                Text("操作说明：在右侧阅读画面左键点击左/右侧即可翻页；在任意位置点「鼠标右键」固定返回上一页；同样支持键盘空格与左右方向键翻页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Device Status, Auto-Sleep & Remote Power

    private var deviceAndPowerTab: some View {
        Form {
            Section("当前设备状态") {
                HStack(spacing: 12) {
                    Image(systemName: vm.isConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(vm.isConnected ? .green : .orange)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(deviceHeadline)
                            .font(.body.weight(.semibold))
                        Text(deviceTelemetrySummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("重新连接") {
                        Task { await vm.connectAutomatically() }
                    }
                    .controlSize(.small)
                }
            }

            Section("系统与防休眠设置（免触屏）") {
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

                HStack {
                    Text("系统时间校正")
                    Spacer()
                    Button("同步 Mac 时间与激活状态") {
                        Task { await vm.syncDeviceClockAndInitFlag() }
                    }
                    .disabled(!vm.isConnected)
                }
            }

            Section("远程电源控制") {
                HStack(spacing: 12) {
                    Button {
                        confirmPowerAction = .sleep
                    } label: {
                        Label("立即休眠", systemImage: "moon.zzz")
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        confirmPowerAction = .reboot
                    } label: {
                        Label("重启电子纸...", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                    .disabled(!vm.isConnected)

                    Button(role: .destructive) {
                        confirmPowerAction = .shutdown
                    } label: {
                        Label("彻底关机...", systemImage: "power")
                    }
                    .disabled(!vm.isConnected)

                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: Wi-Fi Configuration (Device APs + Fallback Host)

    private var wifiTab: some View {
        Form {
            Section {
                TextField("无线回退地址（默认 digitalpaper.local 或填入 IP）", text: $vm.wifiHostFallback)
            } header: {
                Text("Mac 无线连接地址")
            } footer: {
                Text("拔掉 USB 数据线时，Mac 会自动通过 Bonjour 或此地址无线连接电子纸。")
            }

            Section("电子纸内置 Wi-Fi 热点管理") {
                Toggle("电子纸 Wi-Fi 开关", isOn: Binding(
                    get: { vm.wifiEnabled },
                    set: { newVal in
                        Task { await vm.toggleDeviceWifi(enabled: newVal) }
                    }
                ))
                .disabled(!vm.isConnected)

                if vm.isConnected && vm.wifiEnabled {
                    HStack {
                        if let cur = vm.wifiCurrentState, !cur.decodedSSID.isEmpty {
                            let stText = (cur.state == "connected") ? String(localized: "已连接") : (cur.state ?? "")
                            Text("当前热点：\(cur.decodedSSID) (\(stText))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("选择热点让电子纸连入局域网（便于拔线或使用 iPhone 控制）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if vm.isScanningWifi {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button("扫描热点") {
                            Task { await vm.scanAndRefreshWifi() }
                        }
                        .controlSize(.small)
                        .disabled(vm.isScanningWifi)
                    }

                    if !vm.wifiAccessPoints.isEmpty {
                        Picker("选择附近热点", selection: Binding(
                            get: { selectedAP?.id ?? "" },
                            set: { id in
                                if let found = vm.wifiAccessPoints.first(where: { $0.id == id }) {
                                    selectedAP = found
                                    useManualSSID = false
                                }
                            }
                        )) {
                            Text("请选择...").tag("")
                            ForEach(vm.wifiAccessPoints) { ap in
                                let suffix = (ap.state == "connected") ? String(localized: " · 已连接") : ""
                                Text("\(ap.decodedSSID) (\(ap.securityLabel))\(suffix)")
                                    .tag(ap.id)
                            }
                        }
                    }

                    Toggle("手动输入隐藏热点名称 (SSID)", isOn: $useManualSSID)

                    if useManualSSID {
                        HStack {
                            TextField("SSID 名称", text: $manualSSID)
                            Picker("加密", selection: $manualSecurity) {
                                Text("WPA/WPA2").tag("psk")
                                Text("无密码").tag("nonsec")
                            }
                            .frame(width: 150)
                        }
                    }

                    let needsPwd = useManualSSID ? (manualSecurity != "nonsec") : (selectedAP?.requiresPassword ?? false)
                    if needsPwd {
                        SecureField("Wi-Fi 密码", text: $wifiPassword)
                    }

                    HStack {
                        if let msg = vm.wifiStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let ap = selectedAP, !useManualSSID, vm.savedWifiSSIDs.contains(ap.decodedSSID) {
                            Button("删除此已存热点", role: .destructive) {
                                Task { await vm.removeSavedWifi(ap: ap) }
                            }
                            .controlSize(.small)
                        }
                        Button("保存并连接") {
                            let ssid = useManualSSID ? manualSSID : (selectedAP?.decodedSSID ?? "")
                            let sec = useManualSSID ? manualSecurity : (selectedAP?.security ?? "psk")
                            Task {
                                await vm.connectDeviceToWifi(ssid: ssid, security: sec, password: wifiPassword)
                                wifiPassword = ""
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(
                            vm.isScanningWifi ||
                            (useManualSSID ? manualSSID.trimmingCharacters(in: .whitespaces).isEmpty : selectedAP == nil)
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if vm.isConnected {
                await vm.loadWifiOverview()
            }
        }
    }

    // MARK: - Tab 4: Standalone Pairing & Key Backup

    private var pairingAndBackupTab: some View {
        Form {
            Section("独立密钥库状态") {
                if let cred = vm.activeCredentialInfo {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cred.isStandaloneStore
                                 ? String(localized: "已启用本软件独立密钥库（完全不依赖官方 App）")
                                 : String(localized: "当前读取外部密钥目录"))
                                .font(.callout.weight(.medium))
                            Text(cred.sourcePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } else {
                    Text("当前尚未保存配对密钥，请点击下方按钮发起 PIN 码独立配对或导入备份。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("发起 PIN 码独立配对...") {
                        vm.pairingPINInput = ""
                        vm.pairingErrorMessage = nil
                        vm.showPairingSheet = true
                        showLocalPairingSheet = true
                        Task { await vm.beginStandalonePairing() }
                    }

                    Button("导出密钥备份 (.dptkey)...") {
                        vm.exportKeyBackup()
                    }

                    Button("导入密钥备份...") {
                        vm.importKeyBackup()
                    }
                }
            }

            Section {
                Text("小贴士：导出的 .dptkey 备份文件可通过 AirDrop 直接发给你的 iPhone 导入，手机端无需再次输入 PIN 码即可秒连。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private var deviceHeadline: String {
        switch vm.connectionState {
        case .connected(let ep):
            return String(localized: "\(vm.deviceModelName) · 已通过 \(ep.transport.rawValue) 连接")
        case .connecting:
            return String(localized: "正在搜索并连接电子纸...")
        case .needsPairing:
            return String(localized: "检测到未配对设备 (\(vm.deviceModelName))")
        case .disconnected, .failed:
            return String(localized: "当前未连接到电子纸")
        }
    }

    private var deviceTelemetrySummary: String {
        guard vm.isConnected else { return vm.statusBanner }
        var parts: [String] = []
        if !vm.serialNumber.isEmpty {
            parts.append(String(localized: "序列号 \(vm.serialNumber)"))
        }
        if !vm.firmwareVersion.isEmpty {
            parts.append(String(localized: "固件 \(vm.firmwareVersion)"))
        }
        if let bat = vm.battery, let lvl = bat.levelInt {
            let chg = bat.isCharging ? String(localized: " 充电中") : ""
            parts.append(String(localized: "电量 \(lvl)%\(chg)"))
        }
        if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
            parts.append(String(localized: "可用 \(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))"))
        }
        return parts.joined(separator: " · ")
    }
}
#endif

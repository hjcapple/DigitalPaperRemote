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
                    Label("Reading & Input", systemImage: "cursorarrow.click.2")
                }

            deviceAndPowerTab
                .tabItem {
                    Label("Device & Power", systemImage: "ipad.landscape")
                }

            wifiTab
                .tabItem {
                    Label("Wi-Fi", systemImage: "wifi")
                }

            pairingAndBackupTab
                .tabItem {
                    Label("Pairing & Backup", systemImage: "key.viewfinder")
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
            confirmPowerAction?.title ?? String(localized: "Power Control"),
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
            Button("Cancel", role: .cancel) {
                confirmPowerAction = nil
            }
        } message: { action in
            Text(action.confirmationMessage)
        }
    }

    // MARK: - Tab 1: Reading & Mouse Interaction

    private var interactionTab: some View {
        Form {
            Section("Mouse & Page-Turn Preferences") {
                Picker("Click Page-Turn Direction", selection: $vm.readingDirection) {
                    ForEach(ReadingDirection.allCases) { dir in
                        Text(dir.label).tag(dir)
                    }
                }

                Picker("Pages per Turn", selection: $vm.pageStep) {
                    Text("Single Page (1 per turn)").tag(1)
                    Text("Two-Page Spread (2 per turn)").tag(2)
                    Text("Fast Browse (5 per turn)").tag(5)
                }

                Toggle("Turn pages with mouse scroll wheel / two-finger trackpad scroll", isOn: $vm.scrollWheelTurnsPage)
                Toggle("Auto-mirror E-Ink screen to Mac after turning page", isOn: $vm.autoMirrorScreen)
            }

            Section {
                Text("Tip: Left-click the left/right side of the page to turn pages; right-click anywhere to go back one page; Space and Left/Right arrow keys also turn pages.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Device Status, Auto-Sleep & Remote Power

    private var deviceAndPowerTab: some View {
        Form {
            Section("Device Status") {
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

                    Button("Reconnect Device") {
                        Task { await vm.connectAutomatically() }
                    }
                    .controlSize(.small)
                }
            }

            Section("System & Auto-Sleep (Touch-Free)") {
                Picker("Digital Paper Auto-Sleep", selection: Binding(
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
                    TextField("Device Owner Name", text: $editingOwner)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!vm.isConnected)
                    Button("Save") {
                        Task { await vm.updateDeviceOwner(editingOwner) }
                    }
                    .disabled(!vm.isConnected || editingOwner == vm.ownerName)
                }

                HStack {
                    Text("System Clock")
                    Spacer()
                    Button("Sync Clock & Activation Flag") {
                        Task { await vm.syncDeviceClockAndInitFlag() }
                    }
                    .disabled(!vm.isConnected)
                }
            }

            Section("Remote Power Control") {
                HStack(spacing: 12) {
                    Button {
                        confirmPowerAction = .sleep
                    } label: {
                        Label("Sleep Now", systemImage: "moon.zzz")
                    }
                    .disabled(!vm.isConnected)

                    Button {
                        confirmPowerAction = .reboot
                    } label: {
                        Label("Restart Digital Paper...", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                    .disabled(!vm.isConnected)

                    Button(role: .destructive) {
                        confirmPowerAction = .shutdown
                    } label: {
                        Label("Shut Down...", systemImage: "power")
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
                TextField("Wireless host or IP (default: digitalpaper.local)", text: $vm.wifiHostFallback)
            } header: {
                Text("Mac Wireless Fallback Address")
            } footer: {
                Text("When unplugged from USB, your Mac automatically connects wirelessly via Bonjour, Personal Hotspot, or this address. Tip: Pre-save your iPhone Personal Hotspot below (with Maximize Compatibility enabled) for outdoor use without Wi-Fi.")
            }

            Section("Digital Paper Wi-Fi Networks") {
                Toggle("Digital Paper Wi-Fi", isOn: Binding(
                    get: { vm.wifiEnabled },
                    set: { newVal in
                        Task { await vm.toggleDeviceWifi(enabled: newVal) }
                    }
                ))
                .disabled(!vm.isConnected)

                if vm.isConnected && vm.wifiEnabled {
                    HStack {
                        if let cur = vm.wifiCurrentState, !cur.decodedSSID.isEmpty {
                            let stText = (cur.state == "connected") ? String(localized: "Connected") : (cur.state ?? "")
                            Text("Current AP: \(cur.decodedSSID) (\(stText))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Connect Digital Paper to Wi-Fi for wireless or iPhone control")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if vm.isScanningWifi {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button("Scan Networks") {
                            Task { await vm.scanAndRefreshWifi() }
                        }
                        .controlSize(.small)
                        .disabled(vm.isScanningWifi)
                    }

                    if !vm.wifiAccessPoints.isEmpty {
                        Picker("Nearby Network", selection: Binding(
                            get: { selectedAP?.id ?? "" },
                            set: { id in
                                if let found = vm.wifiAccessPoints.first(where: { $0.id == id }) {
                                    selectedAP = found
                                    useManualSSID = false
                                }
                            }
                        )) {
                            Text("Select...").tag("")
                            ForEach(vm.wifiAccessPoints) { ap in
                                let suffix = (ap.state == "connected") ? String(localized: " · Connected") : ""
                                Text("\(ap.decodedSSID) (\(ap.securityLabel))\(suffix)")
                                    .tag(ap.id)
                            }
                        }
                    }

                    Toggle("Enter hidden network SSID manually", isOn: $useManualSSID)

                    if useManualSSID {
                        HStack {
                            TextField("SSID Name", text: $manualSSID)
                            Picker("Security", selection: $manualSecurity) {
                                Text("WPA/WPA2").tag("psk")
                                Text("None (Open)").tag("nonsec")
                            }
                            .frame(width: 150)
                        }
                    }

                    let needsPwd = useManualSSID ? (manualSecurity != "nonsec") : (selectedAP?.requiresPassword ?? false)
                    if needsPwd {
                        SecureField("Wi-Fi Password", text: $wifiPassword)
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
                            Button("Forget Network", role: .destructive) {
                                Task { await vm.removeSavedWifi(ap: ap) }
                            }
                            .controlSize(.small)
                        }
                        Button("Save & Connect") {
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
            Section("Standalone Key Vault") {
                if let cred = vm.activeCredentialInfo {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cred.isStandaloneStore
                                 ? String(localized: "Using built-in standalone key vault (100% independent of official app)")
                                 : String(localized: "Using external credential directory"))
                                .font(.callout.weight(.medium))
                            Text(cred.sourcePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } else {
                    Text("No pairing key saved yet. Click below to start PIN pairing or import a backup.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("Pair via PIN...") {
                        vm.pairingPINInput = ""
                        vm.pairingErrorMessage = nil
                        vm.showPairingSheet = true
                        showLocalPairingSheet = true
                        Task { await vm.beginStandalonePairing() }
                    }

                    Button("Export Key Backup (.dptkey)...") {
                        vm.exportKeyBackup()
                    }

                    Button("Import Key Backup...") {
                        vm.importKeyBackup()
                    }
                }
            }

            Section {
                Text("Tip: AirDrop the exported .dptkey file to your iPhone and import it there to connect instantly without re-pairing.")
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
            return String(localized: "\(vm.deviceModelName) · Connected via \(ep.transport.localizedName)")
        case .connecting:
            return String(localized: "Searching and connecting to Digital Paper...")
        case .needsPairing:
            return String(localized: "Unpaired Device Detected (\(vm.deviceModelName))")
        case .disconnected, .failed:
            return String(localized: "Currently Disconnected from Digital Paper")
        }
    }

    private var deviceTelemetrySummary: String {
        guard vm.isConnected else { return vm.statusBanner }
        var parts: [String] = []
        if !vm.serialNumber.isEmpty {
            parts.append(String(localized: "S/N \(vm.serialNumber)"))
        }
        if !vm.firmwareVersion.isEmpty {
            parts.append(String(localized: "FW \(vm.firmwareVersion)"))
        }
        if let bat = vm.battery, let lvl = bat.levelInt {
            let chg = bat.isCharging ? String(localized: " Charging") : ""
            parts.append(String(localized: "Battery \(lvl)%\(chg)"))
        }
        if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
            parts.append(String(localized: "\(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))"))
        }
        return parts.joined(separator: " · ")
    }
}
#endif

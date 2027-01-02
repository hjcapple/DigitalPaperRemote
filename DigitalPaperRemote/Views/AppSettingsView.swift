#if os(macOS)
import AppKit
import SwiftUI

struct PaperSettingsLink<Label: View>: View {
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink(label: label)
        } else {
            Button {
                let action: Selector
                if #available(macOS 13, *) {
                    action = Selector(("showSettingsWindow:"))
                } else {
                    action = Selector(("showPreferencesWindow:"))
                }
                NSApp.sendAction(action, to: nil, from: nil)
            } label: {
                label()
            }
        }
    }
}

extension View {
    @ViewBuilder
    func paperSettingsForm() -> some View {
        if #available(macOS 13, *) {
            formStyle(.grouped)
        } else {
            // Monterey forms don't scroll by default; saved networks can exceed the window height.
            ScrollView { self.padding() }
        }
    }
}

public struct AppSettingsView: View {
    @ObservedObject var vm: ControllerViewModel

    @State private var editingOwner: String = ""
    @State private var confirmPowerAction: DPTPowerAction?
    @State private var showLocalPairingSheet: Bool = false

    // Wi-Fi Network Manager state
    @State private var wifiEditorMode: WifiNetworkEditorMode?
    @State private var wifiPendingDeletion: DPTWifiAccessPoint?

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
        .frame(width: 600, height: 530)
        .onAppear {
            editingOwner = vm.ownerName
        }
        .onChange(of: vm.ownerName) { newValue in
            editingOwner = newValue
        }
        .sheet(isPresented: $showLocalPairingSheet) {
            PairingSheetView(vm: vm)
                .onChange(of: vm.showPairingSheet) { val in
                    if !val {
                        showLocalPairingSheet = false
                    }
                }
        }
        .sheet(item: $wifiEditorMode) { mode in
            WifiNetworkEditorSheet(vm: vm, mode: mode)
        }
        .alert(
            String(localized: "Delete Saved Wi-Fi?"),
            isPresented: Binding(
                get: { wifiPendingDeletion != nil },
                set: { if !$0 { wifiPendingDeletion = nil } }
            ),
            presenting: wifiPendingDeletion
        ) { ap in
            Button("Delete", role: .destructive) {
                let target = ap
                wifiPendingDeletion = nil
                Task { await vm.removeSavedWifi(ap: target) }
            }
            Button("Cancel", role: .cancel) {
                wifiPendingDeletion = nil
            }
        } message: { ap in
            Text("Remove “\(ap.decodedSSID)” from Sony Digital Paper?")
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
                Toggle(
                    "Show “Print PDF to Paper Remote” in macOS Print Dialog",
                    isOn: Binding(
                        get: { vm.macPDFPrintServiceStatus.isInstalled },
                        set: { enabled in
                            vm.setMacPDFPrintServiceEnabled(enabled)
                        }
                    )
                )

                HStack(spacing: 8) {
                    Image(systemName: printServiceIconName)
                        .foregroundStyle(printServiceIconColor)

                    Text(printServiceStatusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button("Show in Finder") {
                        DPTMacPDFPrintService.revealInFinder()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Safari & macOS Print Menu")
            } footer: {
                Text("In Safari or any Mac app, press ⌘P → click the bottom-left “PDF” menu → choose “Print PDF to Paper Remote” to upload and open the page directly on your Digital Paper.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text("Left-click the left or right half of the page, right-click to go back, or use Space and arrow keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .paperSettingsForm()
        .onAppear {
            vm.refreshMacPDFPrintServiceStatus()
        }
    }

    private var printServiceIconName: String {
        switch vm.macPDFPrintServiceStatus {
        case .installed:
            return "checkmark.circle.fill"
        case .broken:
            return "exclamationmark.triangle.fill"
        case .notInstalled:
            return "minus.circle"
        }
    }

    private var printServiceIconColor: Color {
        switch vm.macPDFPrintServiceStatus {
        case .installed:
            return .green
        case .broken:
            return .orange
        case .notInstalled:
            return .secondary
        }
    }

    private var printServiceStatusDescription: String {
        switch vm.macPDFPrintServiceStatus {
        case .installed:
            return String(localized: "Installed in ~/Library/PDF Services")
        case .broken:
            return String(localized: "Link needs repair — toggle or relaunch to update")
        case .notInstalled:
            return String(localized: "Not installed in macOS Print Dialog")
        }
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

            Section("System & Auto-Sleep") {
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
                    Button("Sync Device Clock") {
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
        .paperSettingsForm()
    }

    // MARK: - Tab 3: Wi-Fi Configuration (Saved Networks Manager + Nearby Scan + Fallback Host)

    private var wifiTab: some View {
        Form {
            Section("Digital Paper Wi-Fi") {
                Toggle("Enable Wi-Fi on Digital Paper", isOn: Binding(
                    get: { vm.wifiEnabled },
                    set: { newVal in
                        Task { await vm.toggleDeviceWifi(enabled: newVal) }
                    }
                ))
                .disabled(!vm.isConnected)

                if !vm.isConnected {
                    Text("Connect Digital Paper via USB or Wi-Fi first to view, add, edit, or delete saved Wi-Fi networks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if vm.wifiEnabled {
                    HStack(spacing: 8) {
                        if let cur = vm.wifiCurrentState, let st = cur.state, !cur.decodedSSID.isEmpty {
                            Image(systemName: st == "connected" ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                                .foregroundStyle(st == "connected" ? .green : .orange)
                            let stText = (st == "connected") ? String(localized: "Connected") : st
                            Text("Current AP: \(cur.decodedSSID) (\(stText))")
                                .font(.callout.weight(.medium))
                            if let band = cur.frequencyBand, !band.isEmpty {
                                Text(band.uppercased())
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        } else {
                            Image(systemName: "wifi.slash")
                                .foregroundStyle(.secondary)
                            Text("Not connected to a Wi-Fi network")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if vm.isScanningWifi || vm.isSavingWifi {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button {
                            Task { await vm.refreshSavedWifiNetworks() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help(String(localized: "Refresh Wi-Fi status and saved list"))
                        .disabled(vm.isScanningWifi || vm.isSavingWifi)
                    }

                    if let msg = vm.wifiStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }

            if vm.isConnected && vm.wifiEnabled {
                Section {
                    HStack {
                        Text("\(vm.savedWifiNetworks.count) network(s) saved on Digital Paper")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button {
                            Task { await vm.scanAndRefreshWifi() }
                        } label: {
                            Label("Scan Nearby", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .controlSize(.small)
                        .disabled(vm.isScanningWifi || vm.isSavingWifi)

                        Button {
                            wifiEditorMode = .add()
                        } label: {
                            Label("Add Network...", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(vm.isSavingWifi)
                    }

                    if vm.savedWifiNetworks.isEmpty {
                        Text("No saved Wi-Fi networks on Digital Paper yet. Click “Add Network...” to pre-save a router or iPhone Personal Hotspot.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(vm.savedWifiNetworks) { ap in
                            savedWifiRow(ap)
                        }
                    }
                } header: {
                    Text("Saved Wi-Fi Networks")
                }

                if !vm.unsavedNearbyWifiNetworks.isEmpty {
                    Section("Nearby Available Networks") {
                        ForEach(vm.unsavedNearbyWifiNetworks) { ap in
                            HStack(spacing: 10) {
                                Image(systemName: ap.requiresPassword ? "lock.fill" : "wifi")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ap.decodedSSID)
                                        .font(.body)
                                    Text("\(ap.securityLabel)\(ap.frequencyBand != nil ? " · \(ap.frequencyBand!.uppercased())" : "")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button("Add & Connect...") {
                                    wifiEditorMode = .add(
                                        prefilledSSID: ap.decodedSSID,
                                        prefilledSecurity: ap.security ?? "psk"
                                    )
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            Section {
                TextField("Wireless host or IP (default: digitalpaper.local)", text: $vm.wifiHostFallback)
            } header: {
                Text("Mac Wireless Fallback Address")
            } footer: {
                Text("Used when Bonjour or Personal Hotspot discovery is unavailable.")
            }
        }
        .paperSettingsForm()
        .task {
            if vm.isConnected {
                await vm.loadWifiOverview()
            }
        }
    }

    private func savedWifiRow(_ ap: DPTWifiAccessPoint) -> some View {
        let connected = vm.isWifiAPCurrentlyConnected(ap)
        let isNearby = vm.scannedWifiNetworks.contains(where: { $0.decodedSSID == ap.decodedSSID })

        return HStack(spacing: 10) {
            Image(systemName: connected ? "wifi" : (ap.requiresPassword ? "lock.fill" : "wifi"))
                .foregroundStyle(connected ? .green : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ap.decodedSSID)
                        .font(.body.weight(connected ? .semibold : .medium))

                    if connected {
                        Text("Connected")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    } else if isNearby {
                        Text("In Range")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }

                Text("\(ap.securityLabel) · \(ap.ipModeSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !connected {
                Button("Connect") {
                    Task { await vm.reconnectSavedWifi(ap) }
                }
                .controlSize(.small)
                .disabled(vm.isSavingWifi)
            }

            Button {
                wifiEditorMode = .edit(ap)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .controlSize(.small)
            .disabled(vm.isSavingWifi)

            Button(role: .destructive) {
                wifiPendingDeletion = ap
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .help(String(localized: "Delete saved Wi-Fi network"))
            .disabled(vm.isSavingWifi)
        }
        .contextMenu {
            if !connected {
                Button("Connect") {
                    Task { await vm.reconnectSavedWifi(ap) }
                }
            }
            Button("Edit Network...") {
                wifiEditorMode = .edit(ap)
            }
            Divider()
            Button("Delete Saved Network...", role: .destructive) {
                wifiPendingDeletion = ap
            }
        }
    }

    // MARK: - Tab 4: Standalone Pairing & Key Backup

    private var pairingAndBackupTab: some View {
        Form {
            Section("Pairing Key") {
                if let cred = vm.activeCredentialInfo {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cred.isStandaloneStore
                                 ? String(localized: "Pairing Key Ready")
                                 : String(localized: "Using External Credential Directory"))
                                .font(.callout.weight(.medium))
                            Text(cred.displayPath)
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
                Text("Export a .dptkey backup to transfer your pairing key to another Mac or iPhone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .paperSettingsForm()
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
            let pct = lvl.formatted(.percent)
            let chg = bat.isCharging ? String(localized: " Charging") : ""
            parts.append(String(localized: "Battery \(pct)\(chg)"))
        }
        if let st = vm.storage, let avail = st.availableBytes, let cap = st.capacityBytes {
            parts.append(String(localized: "\(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: cap, countStyle: .file))"))
        }
        return parts.joined(separator: " · ")
    }
}
#endif

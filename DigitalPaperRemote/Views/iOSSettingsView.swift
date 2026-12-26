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
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(isModalSheet ? .inline : .large)
            .toolbar {
                if isModalSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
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
                    Text(vm.isConnected ? String(localized: "\(vm.deviceModelName) Connected") : String(localized: "Not Connected to Digital Paper"))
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
                Text("LAN Address")
                Spacer()
                TextField("digitalpaper.local or IP", text: $vm.wifiHostFallback)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }

            Button {
                Task { await vm.connectAutomatically() }
            } label: {
                Label("Scan & Reconnect (Wi-Fi / Hotspot)", systemImage: "arrow.triangle.2.circlepath")
            }
        } header: {
            Text("Digital Paper Connection")
        } footer: {
            Text("Automatically discovers Sony Digital Paper on the same Wi-Fi via Bonjour or directly over iPhone Personal Hotspot when no Wi-Fi router is available.")
        }
    }

    private var readingPreferencesSection: some View {
        Section("Reading & Page Turning") {
            Picker("Tap & Swipe Direction", selection: $vm.readingDirection) {
                ForEach(ReadingDirection.allCases) { dir in
                    Text(dir.label).tag(dir)
                }
            }

            Picker("Pages per Turn", selection: $vm.pageStep) {
                Text("Single Page (1 page)").tag(1)
                Text("Two-Page Spread (2 pages)").tag(2)
                Text("Fast Skip (5 pages)").tag(5)
            }

            Toggle("Auto-mirror E-Ink screen after turning page", isOn: $vm.autoMirrorScreen)
            Toggle("Keep iPhone Screen Awake While Reading", isOn: $vm.keepPhoneAwakeInReader)
        }
    }

    private var deviceSystemSection: some View {
        Section("Digital Paper System") {
            Picker("Auto-Sleep Timeout", selection: Binding(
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
                Text("Owner Name")
                Spacer()
                TextField("Not Set", text: $editingOwner)
                    .multilineTextAlignment(.trailing)
                    .disabled(!vm.isConnected)
                if editingOwner != vm.ownerName {
                    Button("Save") {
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
                Label("Manage Digital Paper Wi-Fi Networks...", systemImage: "wifi")
            }
            .disabled(!vm.isConnected)

            Button {
                Task { await vm.syncDeviceClockAndInitFlag() }
            } label: {
                Label("Sync Device Clock", systemImage: "clock.arrow.2.circlepath")
            }
            .disabled(!vm.isConnected)
        }
    }

    private var pairingAndBackupSection: some View {
        Section("Pairing & Backup") {
            if let cred = vm.activeCredentialInfo {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                    let snText = cred.workspaceSerial ?? String(localized: "Ready")
                    Text("Pairing Key Saved (\(snText))")
                        .font(.subheadline)
                }
            } else {
                Text("No pairing key saved on this iPhone")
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
                Label("Pair via PIN...", systemImage: "link.badge.plus")
            }

            Button {
                iOSDocumentPicker.present(contentTypes: [.data, .json, .item], allowsMultipleSelection: false) { urls in
                    if let first = urls.first {
                        vm.importBackupFromSecurityScopedURL(first)
                    }
                }
            } label: {
                Label("Import .dptkey Backup from Files / AirDrop...", systemImage: "square.and.arrow.down")
            }

            if vm.activeCredentialInfo != nil {
                Button {
                    if let url = vm.createBackupTemporaryFileURL() {
                        shareItem = ShareableURLItem(url: url)
                    }
                } label: {
                    Label("Export / Share .dptkey Backup...", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private var powerControlSection: some View {
        Section("Remote Power Control") {
            Button {
                triggerPower(.sleep)
            } label: {
                Label("Sleep Digital Paper...", systemImage: "moon.zzz")
            }

            Button {
                triggerPower(.reboot)
            } label: {
                Label("Restart Digital Paper...", systemImage: "arrow.triangle.2.circlepath.circle")
            }

            Button(role: .destructive) {
                triggerPower(.shutdown)
            } label: {
                Label("Shut Down Digital Paper...", systemImage: "power")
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
            let pct = lvl.formatted(.percent)
            let bolt = bat.isCharging ? "⚡" : ""
            items.append(String(localized: "Battery \(pct)\(bolt)"))
        }
        if let st = vm.storage, let avail = st.availableBytes {
            items.append(String(localized: "\(ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)) free"))
        }
        if !vm.firmwareVersion.isEmpty {
            items.append(String(localized: "FW \(vm.firmwareVersion)"))
        }
        return items.isEmpty ? String(localized: "Ready") : items.joined(separator: " · ")
    }
}
#endif

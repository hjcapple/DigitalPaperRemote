import SwiftUI

public enum WifiNetworkEditorMode: Identifiable, Equatable {
    case add(prefilledSSID: String = "", prefilledSecurity: String = "psk")
    case edit(DPTWifiAccessPoint)

    public var id: String {
        switch self {
        case .add(let ssid, let sec):
            return "add-\(ssid)-\(sec)"
        case .edit(let ap):
            return "edit-\(ap.id)"
        }
    }

    public var existingAP: DPTWifiAccessPoint? {
        if case .edit(let ap) = self { return ap }
        return nil
    }
}

public struct WifiNetworkEditorSheet: View {
    @ObservedObject var vm: ControllerViewModel
    public let mode: WifiNetworkEditorMode
    @Environment(\.dismiss) private var dismiss

    @State private var draft: DPTWifiAPConfiguration
    @State private var showPassword: Bool = false
    @State private var localErrorMessage: String?
    @State private var showDeleteConfirm: Bool = false

    public init(vm: ControllerViewModel, mode: WifiNetworkEditorMode) {
        self.vm = vm
        self.mode = mode
        switch mode {
        case .add(let ssid, let sec):
            _draft = State(initialValue: DPTWifiAPConfiguration(ssid: ssid, security: sec))
        case .edit(let ap):
            _draft = State(initialValue: DPTWifiAPConfiguration(from: ap))
        }
    }

    private var isEditing: Bool {
        mode.existingAP != nil
    }

    private var trimmedSSID: String {
        draft.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Per Sony's `/system/controls/wifi_accesspoints/register` spec, an empty password preserves
    /// the stored password on the device as long as `(ssid, security)` matches the saved entry.
    private var canKeepExistingPassword: Bool {
        guard let orig = mode.existingAP else { return false }
        let origSec = orig.security ?? "psk"
        return trimmedSSID == orig.decodedSSID && draft.security == origSec
    }

    private var isFormValid: Bool {
        guard !trimmedSSID.isEmpty else { return false }
        if draft.security != "nonsec" && !canKeepExistingPassword && draft.password.isEmpty {
            return false
        }
        if !draft.dhcp {
            let ipOK = !draft.staticAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let maskOK = !draft.networkMask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let dnsOK = !draft.dns1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !ipOK || !maskOK || !dnsOK {
                return false
            }
        }
        return true
    }

    public var body: some View {
        #if os(macOS)
        macEditorBody
        #else
        iosEditorBody
        #endif
    }

    #if os(macOS)
    private var macEditorBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: isEditing ? "wifi.square.fill" : "plus.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? String(localized: "Edit Saved Wi-Fi Network") : String(localized: "Add Wi-Fi or Personal Hotspot"))
                        .font(.headline)
                    Text(isEditing
                         ? String(localized: "Update password, network name, security, or IPv4 settings")
                         : String(localized: "Save a Wi-Fi router or iPhone Personal Hotspot (enable Maximize Compatibility on iPhone)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            Form {
                networkIdentitySection
                ipv4ConfigurationSection
            }
            .formStyle(.grouped)

            if let err = localErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Divider()

            HStack(spacing: 10) {
                if mode.existingAP != nil {
                    Button("Delete Network...", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .disabled(vm.isSavingWifi)
                }

                Spacer()

                if vm.isSavingWifi {
                    ProgressView()
                        .controlSize(.small)
                }

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(vm.isSavingWifi)

                Button(isEditing ? String(localized: "Save & Apply") : String(localized: "Save & Connect")) {
                    Task { await submitSave() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!isFormValid || vm.isSavingWifi)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480, height: draft.dhcp ? 390 : 520)
        .alert(
            String(localized: "Delete Saved Wi-Fi?"),
            isPresented: $showDeleteConfirm
        ) {
            Button("Delete", role: .destructive) {
                if let orig = mode.existingAP {
                    Task {
                        await vm.removeSavedWifi(ap: orig)
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove “\(mode.existingAP?.decodedSSID ?? "")” from Sony Digital Paper?")
        }
    }
    #endif

    #if os(iOS)
    private var iosEditorBody: some View {
        NavigationStack {
            Form {
                networkIdentitySection
                ipv4ConfigurationSection

                if let err = localErrorMessage {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if mode.existingAP != nil {
                    Section {
                        Button("Delete Saved Network", role: .destructive) {
                            showDeleteConfirm = true
                        }
                        .disabled(vm.isSavingWifi)
                    }
                }
            }
            .navigationTitle(isEditing ? String(localized: "Edit Wi-Fi") : String(localized: "Add Wi-Fi"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(vm.isSavingWifi)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if vm.isSavingWifi {
                        ProgressView()
                    } else {
                        Button(isEditing ? String(localized: "Save") : String(localized: "Connect")) {
                            Task { await submitSave() }
                        }
                        .disabled(!isFormValid)
                    }
                }
            }
            .alert(
                String(localized: "Delete Saved Wi-Fi?"),
                isPresented: $showDeleteConfirm
            ) {
                Button("Delete", role: .destructive) {
                    if let orig = mode.existingAP {
                        Task {
                            await vm.removeSavedWifi(ap: orig)
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Remove “\(mode.existingAP?.decodedSSID ?? "")” from Sony Digital Paper?")
            }
        }
    }
    #endif

    @ViewBuilder
    private var networkIdentitySection: some View {
        Section {
            HStack {
                TextField("Network Name (SSID)", text: $draft.ssid)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif

                if !isEditing && !vm.scannedWifiNetworks.isEmpty {
                    Menu {
                        ForEach(vm.scannedWifiNetworks) { ap in
                            Button("\(ap.decodedSSID) (\(ap.securityLabel))") {
                                draft.ssid = ap.decodedSSID
                                draft.security = ap.security ?? "psk"
                            }
                        }
                    } label: {
                        Image(systemName: "wifi")
                    }
                    .frame(width: 30)
                }
            }

            Picker("Security", selection: $draft.security) {
                Text("WPA / WPA2 Personal").tag("psk")
                Text("None (Open Network)").tag("nonsec")
                if draft.security == "eap" {
                    Text("WPA2 Enterprise (802.1X)").tag("eap")
                }
            }

            if draft.security != "nonsec" {
                HStack(spacing: 8) {
                    let placeholder = canKeepExistingPassword
                        ? String(localized: "Leave blank to keep saved password")
                        : String(localized: "Enter Wi-Fi Password")
                    if showPassword {
                        TextField(placeholder, text: $draft.password)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #endif
                    } else {
                        SecureField(placeholder, text: $draft.password)
                    }

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .help(showPassword ? String(localized: "Hide password") : String(localized: "Show password"))
                    #endif
                }
            }
        } header: {
            Text("Network Credentials")
        } footer: {
            if canKeepExistingPassword && draft.security != "nonsec" {
                Text("Leave the password field blank to keep the existing password saved on Digital Paper, or enter a new password to update it.")
            }
        }
    }

    @ViewBuilder
    private var ipv4ConfigurationSection: some View {
        Section("IPv4 Configuration") {
            Picker("Configure IPv4", selection: $draft.dhcp) {
                Text("Using DHCP (Automatic)").tag(true)
                Text("Manually (Static IP)").tag(false)
            }

            if !draft.dhcp {
                TextField("IP Address (e.g. 192.168.1.50)", text: $draft.staticAddress)
                TextField("Subnet Prefix or Mask (e.g. 24 or 255.255.255.0)", text: $draft.networkMask)
                TextField("Router / Gateway (e.g. 192.168.1.1)", text: $draft.gateway)
                TextField("Primary DNS (e.g. 8.8.8.8)", text: $draft.dns1)
                TextField("Secondary DNS (Optional)", text: $draft.dns2)
            }
        }
    }

    private func submitSave() async {
        localErrorMessage = nil
        let ok = await vm.saveOrUpdateWifiNetwork(original: mode.existingAP, config: draft)
        if ok {
            dismiss()
        } else {
            localErrorMessage = vm.wifiStatusMessage
        }
    }
}

public struct WifiSetupSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var editorMode: WifiNetworkEditorMode?
    @State private var apPendingDeletion: DPTWifiAccessPoint?

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "wifi.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Digital Paper Wi-Fi Settings")
                        .font(.title3.weight(.bold))
                    Text("Manage Wi-Fi networks on Digital Paper without touching its screen (pre-save iPhone Personal Hotspot with Maximize Compatibility enabled for outdoor use)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { vm.wifiEnabled },
                    set: { newVal in
                        Task { await vm.toggleDeviceWifi(enabled: newVal) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            Divider()

            if vm.wifiEnabled {
                currentStatusBanner

                savedNetworksSection

                if !vm.unsavedNearbyWifiNetworks.isEmpty {
                    nearbyNetworksSection
                }

                if let msg = vm.wifiStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Text("Wi-Fi on Digital Paper is currently turned off.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 520)
        #endif
        .sheet(item: $editorMode) { mode in
            WifiNetworkEditorSheet(vm: vm, mode: mode)
        }
        .alert(
            String(localized: "Delete Saved Wi-Fi?"),
            isPresented: Binding(
                get: { apPendingDeletion != nil },
                set: { if !$0 { apPendingDeletion = nil } }
            ),
            presenting: apPendingDeletion
        ) { ap in
            Button("Delete", role: .destructive) {
                let target = ap
                apPendingDeletion = nil
                Task { await vm.removeSavedWifi(ap: target) }
            }
            Button("Cancel", role: .cancel) {
                apPendingDeletion = nil
            }
        } message: { ap in
            Text("Remove “\(ap.decodedSSID)” from Sony Digital Paper?")
        }
        .task {
            await vm.loadWifiOverview()
        }
    }

    @ViewBuilder
    private var currentStatusBanner: some View {
        HStack(spacing: 8) {
            if let cur = vm.wifiCurrentState, let st = cur.state, !cur.decodedSSID.isEmpty {
                Image(systemName: st == "connected" ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(st == "connected" ? .green : .orange)
                let stText = (st == "connected") ? String(localized: "Connected") : st
                Text("Current Status: \(cur.decodedSSID) (\(stText))")
                    .font(.subheadline.weight(.medium))
                if let band = cur.frequencyBand, !band.isEmpty {
                    Text(band.uppercased())
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
            } else {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.secondary)
                Text("Not connected to a Wi-Fi network")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await vm.refreshSavedWifiNetworks() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
        }
    }

    private var savedNetworksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Saved Networks (\(vm.savedWifiNetworks.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if vm.isScanningWifi || vm.isSavingWifi {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    Task { await vm.scanAndRefreshWifi() }
                } label: {
                    Label("Scan Nearby", systemImage: "dot.radiowaves.left.and.right")
                }
                .controlSize(.small)
                .disabled(vm.isScanningWifi || vm.isSavingWifi)

                Button {
                    editorMode = .add()
                } label: {
                    Label("Add Network...", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(vm.isSavingWifi)
            }

            if vm.savedWifiNetworks.isEmpty {
                Text("No saved Wi-Fi networks yet. Tap “Add Network...” to save a Wi-Fi router or Personal Hotspot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 6) {
                    ForEach(vm.savedWifiNetworks) { ap in
                        let connected = vm.isWifiAPCurrentlyConnected(ap)
                        HStack(spacing: 10) {
                            Image(systemName: connected ? "wifi" : (ap.requiresPassword ? "lock.fill" : "wifi"))
                                .foregroundStyle(connected ? .green : .secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ap.decodedSSID)
                                        .font(.subheadline.weight(connected ? .semibold : .medium))
                                    if connected {
                                        Text("Connected")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text("\(ap.securityLabel) · \(ap.ipModeSummary)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if !connected {
                                Button("Connect") {
                                    Task { await vm.reconnectSavedWifi(ap) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(vm.isSavingWifi)
                            }

                            Button {
                                editorMode = .edit(ap)
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                apPendingDeletion = ap
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var nearbyNetworksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nearby Available Networks")
                .font(.subheadline.weight(.semibold))

            VStack(spacing: 6) {
                ForEach(vm.unsavedNearbyWifiNetworks) { ap in
                    HStack(spacing: 10) {
                        Image(systemName: ap.requiresPassword ? "lock.fill" : "wifi")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ap.decodedSSID)
                                .font(.subheadline)
                            Text("\(ap.securityLabel)\(ap.frequencyBand != nil ? " · \(ap.frequencyBand!.uppercased())" : "")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Add...") {
                            editorMode = .add(prefilledSSID: ap.decodedSSID, prefilledSecurity: ap.security ?? "psk")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

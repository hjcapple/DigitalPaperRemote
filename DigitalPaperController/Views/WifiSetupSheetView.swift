import SwiftUI

public struct WifiSetupSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAP: DPTWifiAccessPoint?
    @State private var manualSSID: String = ""
    @State private var manualSecurity: String = "psk"
    @State private var wifiPassword: String = ""
    @State private var useManualSSID: Bool = false

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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

            if let cur = vm.wifiCurrentState, let st = cur.state, !cur.decodedSSID.isEmpty {
                HStack(spacing: 8) {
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
                }
            }

            if vm.wifiEnabled {
                HStack {
                    Text("Nearby & Saved Networks")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if vm.isScanningWifi {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button {
                        Task { await vm.scanAndRefreshWifi() }
                    } label: {
                        Label("Scan", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(vm.isScanningWifi)
                }

                List(vm.wifiAccessPoints) { ap in
                    HStack {
                        Image(systemName: ap.requiresPassword ? "lock.fill" : "wifi")
                            .foregroundStyle(selectedAP?.id == ap.id ? Color.accentColor : .secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ap.decodedSSID.isEmpty ? String(localized: "(Hidden Network)") : ap.decodedSSID)
                                .font(.body.weight(selectedAP?.id == ap.id || ap.state == "connected" ? .semibold : .regular))
                                .foregroundStyle(selectedAP?.id == ap.id ? Color.accentColor : .primary)
                            Text("\(ap.securityLabel)\(ap.frequencyBand != nil ? " · \(ap.frequencyBand!)" : "")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if ap.state == "connected" {
                            Text("Connected")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else if ap.state == "saved" {
                            Text("Saved")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if vm.savedWifiSSIDs.contains(ap.decodedSSID) {
                            Button(role: .destructive) {
                                Task { await vm.removeSavedWifi(ap: ap) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedAP = ap
                        useManualSSID = false
                    }
                }
                .frame(minHeight: 160, maxHeight: 210)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Enter hidden or custom SSID manually", isOn: $useManualSSID)
                            .font(.caption)

                        if useManualSSID {
                            HStack {
                                TextField("Wi-Fi Name (SSID)", text: $manualSSID)
                                    .textFieldStyle(.roundedBorder)
                                Picker("Security", selection: $manualSecurity) {
                                    Text("WPA/WPA2").tag("psk")
                                    Text("Open Network").tag("nonsec")
                                }
                                .frame(maxWidth: 150)
                            }
                        } else if let ap = selectedAP {
                            Text("Selected: \(ap.decodedSSID) (\(ap.securityLabel))")
                                .font(.callout.weight(.medium))
                        } else {
                            Text("Select a Wi-Fi network from the list above")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        let needsPwd = useManualSSID ? (manualSecurity != "nonsec") : (selectedAP?.requiresPassword ?? false)
                        if needsPwd {
                            SecureField("Enter Wi-Fi Password", text: $wifiPassword)
                                .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            if let msg = vm.wifiStatusMessage {
                                Text(msg)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("Connect") {
                                let ssid = useManualSSID ? manualSSID : (selectedAP?.decodedSSID ?? "")
                                let sec = useManualSSID ? manualSecurity : (selectedAP?.security ?? "psk")
                                Task {
                                    await vm.connectDeviceToWifi(ssid: ssid, security: sec, password: wifiPassword)
                                    wifiPassword = ""
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                vm.isScanningWifi ||
                                (useManualSSID ? manualSSID.trimmingCharacters(in: .whitespaces).isEmpty : selectedAP == nil)
                            )
                        }
                    }
                    .padding(6)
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
        .frame(width: 500)
        #endif
        .task {
            await vm.loadWifiOverview()
        }
    }
}

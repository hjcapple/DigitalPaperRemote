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
                    Text("电子纸 Wi-Fi 无线网络管理")
                        .font(.title3.weight(.bold))
                    Text("免触屏在 Mac 上开关电子纸 Wi-Fi、扫描并配置无线热点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("电子纸 Wi-Fi 开关", isOn: Binding(
                    get: { vm.wifiEnabled },
                    set: { newVal in
                        Task { await vm.toggleDeviceWifi(enabled: newVal) }
                    }
                ))
                .toggleStyle(.switch)
            }

            Divider()

            if let cur = vm.wifiCurrentState, let st = cur.state, !cur.decodedSSID.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: st == "connected" ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                        .foregroundStyle(st == "connected" ? .green : .orange)
                    Text("当前状态：\(cur.decodedSSID) (\(st == "connected" ? "已连接" : st))")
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
                    Text("附近与已保存的 Wi-Fi 热点")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if vm.isScanningWifi {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button {
                        Task { await vm.scanAndRefreshWifi() }
                    } label: {
                        Label("扫描附近热点", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(vm.isScanningWifi)
                }

                List(vm.wifiAccessPoints, selection: Binding(
                    get: { selectedAP?.id },
                    set: { newId in
                        if let ap = vm.wifiAccessPoints.first(where: { $0.id == newId }) {
                            selectedAP = ap
                            useManualSSID = false
                        }
                    }
                )) { ap in
                    HStack {
                        Image(systemName: ap.requiresPassword ? "lock.fill" : "wifi")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ap.decodedSSID.isEmpty ? "(隐藏网络)" : ap.decodedSSID)
                                .font(.body.weight(ap.state == "connected" ? .semibold : .regular))
                            Text("\(ap.securityLabel)\(ap.frequencyBand != nil ? " · \(ap.frequencyBand!)" : "")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if ap.state == "connected" {
                            Text("已连接")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else if ap.state == "saved" {
                            Text("已保存")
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
                            .help("删除已保存的此 Wi-Fi 配置")
                        }
                    }
                    .tag(ap.id)
                }
                .frame(height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("手动输入隐藏或指定 Wi-Fi 名称 (SSID)", isOn: $useManualSSID)
                            .font(.caption)

                        if useManualSSID {
                            HStack {
                                TextField("Wi-Fi 名称 (SSID)", text: $manualSSID)
                                    .textFieldStyle(.roundedBorder)
                                Picker("加密", selection: $manualSecurity) {
                                    Text("WPA/WPA2 密码").tag("psk")
                                    Text("无密码开放网络").tag("nonsec")
                                }
                                .frame(width: 160)
                            }
                        } else if let ap = selectedAP {
                            Text("准备连接：\(ap.decodedSSID) (\(ap.securityLabel))")
                                .font(.callout.weight(.medium))
                        } else {
                            Text("请在上方列表中点选一个要连接的 Wi-Fi 网络")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        let needsPwd = useManualSSID ? (manualSecurity != "nonsec") : (selectedAP?.requiresPassword ?? false)
                        if needsPwd {
                            SecureField("输入 Wi-Fi 密码", text: $wifiPassword)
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
                            Button("保存并让电子纸连接此 Wi-Fi") {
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
                    Text("当前电子纸的 Wi-Fi 处于关闭状态。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("如需无线翻页控制，可先打开右上角开关配置 Wi-Fi；日常插 USB 数据线使用时保持关闭更省电。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            }

            Divider()

            HStack {
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            await vm.loadWifiOverview()
        }
    }
}

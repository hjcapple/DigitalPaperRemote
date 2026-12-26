import SwiftUI
import UniformTypeIdentifiers

public struct PairingSheetView: View {
    @ObservedObject var vm: ControllerViewModel
    @FocusState private var isPINFocused: Bool

    public init(vm: ControllerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Sony Digital Paper Pairing")
                        .font(.title3.weight(.bold))
                    Text("No official app or touch input on the Digital Paper screen required")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            switch vm.pairingStage {
            case .idle, .searchingDevice:
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text(vm.pairingStatusMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    #if os(macOS)
                    Text("Ensure Digital Paper is powered on and connected via USB cable or the same Wi-Fi network.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    #else
                    Text("Make sure your iPhone and Digital Paper are on the same Wi-Fi network and the reader is awake.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    #endif
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .awaitingPIN(let deviceTitle):
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Pairing initiated: \(deviceTitle)")
                            .font(.subheadline.weight(.semibold))
                    }

                    Text("A numeric PIN is now displayed on your Sony Digital Paper screen (no need to touch the E-Ink screen). Enter the PIN below:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Spacer()
                        TextField("Enter PIN", text: $vm.pairingPINInput)
                            .focused($isPINFocused)
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .frame(maxWidth: 240)
                            .onAppear {
                                isPINFocused = true
                            }
                            .onSubmit {
                                Task { await vm.submitPairingPIN() }
                            }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    if let err = vm.pairingErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .submittingPIN:
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Verifying PIN, generating RSA-2048 keypair, and initializing device...")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 150)

            case .failed(let reason):
                VStack(alignment: .leading, spacing: 12) {
                    Label("Pairing Failed", systemImage: "xmark.octagon.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        TextField("Device IP or digitalpaper.local", text: $vm.wifiHostFallback)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #endif
                        Button("Retry") {
                            Task { await vm.beginStandalonePairing() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            }

            Divider()

            HStack {
                Button("Import .dptkey Backup...") {
                    #if os(macOS)
                    vm.importKeyBackup()
                    #else
                    iOSDocumentPicker.present(contentTypes: [.data, .json, .item], allowsMultipleSelection: false) { urls in
                        if let first = urls.first {
                            vm.importBackupFromSecurityScopedURL(first)
                        }
                    }
                    #endif
                }
                #if os(macOS)
                .buttonStyle(.link)
                #else
                .font(.footnote)
                #endif

                Spacer()

                Button("Cancel") {
                    Task { await vm.cancelStandalonePairing() }
                }
                .keyboardShortcut(.cancelAction)

                if case .awaitingPIN = vm.pairingStage {
                    Button("Pair & Connect") {
                        Task { await vm.submitPairingPIN() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.pairingPINInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 470)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

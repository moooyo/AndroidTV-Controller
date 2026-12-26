import ATVRemoteKit
import CompanionClient
import SwiftUI

/// Minimal Apple-style dark sheet presented when tapping the top `[TV TX5 ›]` pill.
/// Supports instant QR code pairing (`Tx5Companion`), Bonjour discovery, 6-char hex Android TV Remote v2 PIN pairing,
/// Touchpad/D-Pad mode switching, and reliable keyboard activation (via sheet onDismiss).
struct DevicePairingSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: RemoteViewModel

    @State private var manualHost: String = ""
    @State private var remotePinInput: String = ""
    @State private var companionCodeInput: String = ""
    @State private var showManualInput: Bool = false
    @State private var isQRScannerPresented: Bool = false

    var body: some View {
        NavigationStack {
            List {
                // Quick QR pairing hero action
                Section {
                    Button {
                        HapticsEngine.shared.buttonClick()
                        isQRScannerPresented = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.blue))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scan TV QR Code")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("Open Tx5Companion on TV to pair instantly")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                }

                // Quick remote controls (mode toggle + manual keyboard)
                Section {
                    Picker("Navigation", selection: $viewModel.controlMode) {
                        Text("Touchpad").tag(ControlSurfaceMode.touchpad)
                        Text("Directional Buttons").tag(ControlSurfaceMode.dpad)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Power Standby", systemImage: "power")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)

                        Picker("Power Standby", selection: $viewModel.powerStandbyMode) {
                            Text("TV (CEC)").tag(PowerStandbyMode.tvCec)
                            Text("Box Only").tag(PowerStandbyMode.boxOnly)
                        }
                        .pickerStyle(.segmented)

                        Text(
                            viewModel.powerStandbyMode == .tvCec
                                ? "Sleeps both TV and box via HDMI-CEC"
                                : "Sleeps box only; keeps TV powered on"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if viewModel.powerModeCanModify == false {
                            Text("Grant WRITE_SECURE_SETTINGS on TV to switch CEC standby")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                    Button {
                        viewModel.requestOpenKeyboardAfterSheetDismiss()
                        dismiss()
                    } label: {
                        Label("Keyboard", systemImage: "keyboard")
                            .foregroundStyle(.white)
                    }
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                    Toggle(isOn: $viewModel.hardwareVolumeEnabled) {
                        Label("Side Volume Buttons", systemImage: "speaker.wave.2")
                    }
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                    Toggle(isOn: $viewModel.liveActivityEnabled) {
                        Label("Lock Screen Controls", systemImage: "platter.filled.bottom.and.arrow.down.iphone")
                    }
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Clipboard Link Casting", systemImage: "airplayvideo")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)

                        Picker("Clipboard Link Casting", selection: $viewModel.clipboardCastMode) {
                            Text("Auto Cast").tag(ClipboardCastMode.autoCast)
                            Text("Smart Banner").tag(ClipboardCastMode.smartBanner)
                            Text("Off").tag(ClipboardCastMode.off)
                        }
                        .pickerStyle(.segmented)

                        Text(clipboardCastDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if viewModel.clipboardCastMode != .off {
                            Button {
                                HapticsEngine.shared.navigationTick(intensity: 0.4)
                                viewModel.openAppSettings()
                            } label: {
                                HStack(spacing: 4) {
                                    Text("Allow Paste in iOS Settings")
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption2.weight(.semibold))
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                }

                // Active paired device status
                if let profile = viewModel.pairedProfile {
                    Section("Connected TV") {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.displayName)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text(profile.host)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            statusBadge(text: viewModel.remoteStatusLabel, ok: viewModel.isRemoteConnected)
                        }
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                        // Companion channel status / pairing trigger
                        HStack {
                            Label("Media Companion", systemImage: "waveform.circle")
                                .foregroundStyle(.white)
                            Spacer()
                            if viewModel.isCompanionConnected {
                                statusBadge(text: String(localized: "Connected"), ok: true)
                            } else {
                                Button("Pair") {
                                    Task { await viewModel.startCompanionPairing(host: profile.host, port: profile.companionPort) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                        if viewModel.companionChallengeId != nil {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Enter the 6-digit code shown on TV")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)

                                HStack {
                                    TextField("6-digit code", text: $companionCodeInput)
                                        .keyboardType(.numberPad)
                                        .textFieldStyle(.roundedBorder)

                                    Button("Confirm") {
                                        let code = companionCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                        Task {
                                            if await viewModel.confirmCompanionPairing(code: code) {
                                                companionCodeInput = ""
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(companionCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                                }
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                        }

                        if let err = viewModel.pairingErrorMessage {
                            Text(err)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                        }

                        Button("Reconnect Now") {
                            viewModel.reconnectAll()
                        }
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))

                        Button("Forget TV", role: .destructive) {
                            viewModel.forgetPairedTV()
                        }
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                    }
                }

                // Active Android TV Remote v2 PIN pairing card
                if case .awaitingPin(let serverName) = viewModel.pairingState {
                    Section("Pair \(serverName)") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Enter the 6-character code displayed on your TV")
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            HStack {
                                TextField("e.g. A1B2C3", text: $remotePinInput)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .font(.system(.body, design: .monospaced))
                                    .textFieldStyle(.roundedBorder)

                                Button("Verify") {
                                    let pin = remotePinInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Task {
                                        if await viewModel.submitRemotePairingPin(pin) {
                                            remotePinInput = ""
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(remotePinInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6)
                            }
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                    }
                }

                // Discovered TVs via Bonjour (_androidtvremote2._tcp)
                Section {
                    if viewModel.discoveredDevices.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Scanning local network…")
                                .foregroundStyle(.secondary)
                        }
                        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                    } else {
                        ForEach(viewModel.discoveredDevices) { device in
                            Button {
                                Task { await viewModel.beginRemotePairing(host: device.host, name: device.name) }
                            } label: {
                                HStack {
                                    Image(systemName: "appletv.fill")
                                        .foregroundStyle(.white.opacity(0.85))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                            .foregroundStyle(.white)
                                        Text(device.host)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("Pair")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                            .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                        }
                    }

                    DisclosureGroup("Connect by IP Address", isExpanded: $showManualInput) {
                        HStack {
                            TextField("IP Address", text: $manualHost, prompt: Text(verbatim: "192.168.1.100"))
                                .keyboardType(.numbersAndPunctuation)
                                .autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)

                            Button("Pair") {
                                let host = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !host.isEmpty else { return }
                                Task { await viewModel.beginRemotePairing(host: host, name: "Android TV") }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.118))
                } header: {
                    Text("Nearby Android TVs")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Devices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $isQRScannerPresented) {
                QRCodeScannerView { scanned in
                    Task { await viewModel.handleScannedPairingQR(scanned) }
                }
            }
            .onAppear {
                if manualHost.isEmpty, let existingHost = viewModel.pairedProfile?.host {
                    manualHost = existingHost
                }
                viewModel.startDiscovery()
            }
            .onDisappear {
                viewModel.stopDiscovery()
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var clipboardCastDescription: LocalizedStringKey {
        switch viewModel.clipboardCastMode {
        case .autoCast:
            "Automatically opens copied YouTube, Bilibili, and live stream links on TV when returning to the app"
        case .smartBanner:
            "Shows a floating pill only for recognized YouTube, Bilibili, and live stream links"
        case .off:
            "Manual casting remains available in the App Launcher menu"
        }
    }

    @ViewBuilder
    private func statusBadge(text: String, ok: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(ok ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

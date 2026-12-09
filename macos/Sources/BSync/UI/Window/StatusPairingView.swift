import BSyncCore
import SwiftUI

struct StatusPairingView: View {
    @ObservedObject var bleManager: BSyncBleManager
    @ObservedObject var loginItemManager: LoginItemManager
    let onShowNotificationsChanged: (Bool) -> Void
    let onShowCallsChanged: (Bool) -> Void
    let onQuit: () -> Void

    @AppStorage("showNotifications") private var showNotifications: Bool = true
    @AppStorage("showCalls") private var showCalls: Bool = true
    @AppStorage(BSyncBleManager.pairingCodeDefaultsKey) private var blePairingCode: String = ""

    private let mutedGray = Color(red: 0.557, green: 0.557, blue: 0.576) // #8E8E93
    private let cardBorder = Color(red: 0.173, green: 0.173, blue: 0.180) // #2C2C2E
    private let subtleSurface = Color(red: 0.06, green: 0.06, blue: 0.065)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    pairedDeviceSection
                    pairingCodeSection
                    displayControlsSection
                    nearbyDevicesSection
                    launchAtLoginSection
                }
            }

            footerSection
        }
        .padding(22)
        .frame(width: 420, height: 670)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onAppear {
            loginItemManager.refreshStatus()
            if blePairingCode.count != 6 {
                blePairingCode = BSyncBleManager.ensurePairingCodeExists()
            }
        }
        .onChange(of: showNotifications) { _, enabled in
            onShowNotificationsChanged(enabled)
        }
        .onChange(of: showCalls) { _, enabled in
            onShowCallsChanged(enabled)
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("BSync")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white)

                Text("BLE Notification & Call Mirror")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(mutedGray)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(bleManager.status.isConnected ? Color.white : mutedGray)
                    .frame(width: 7, height: 7)

                Text(bleManager.status.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(bleManager.status.isConnected ? .white : mutedGray)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(subtleSurface)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
    }

    private var pairedDeviceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PAIRED DEVICE")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundColor(mutedGray)

            if let pairedId = bleManager.pairedDeviceId {
                HStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Color(red: 0.11, green: 0.11, blue: 0.118))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(bleManager.pairedDeviceName ?? BSyncProtocol.advertisedLocalName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)

                        Text(bleManager.status.isConnected ? "Active BLE GATT link" : "Auto-reconnect enabled")
                            .font(.system(size: 11.5))
                            .foregroundColor(mutedGray)
                    }

                    Spacer()

                    Button("Forget") {
                        bleManager.forgetPairedDevice()
                    }
                    .buttonStyle(MonochromeButtonStyle(prominent: false))
                }
                .padding(12)
                .background(subtleSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(cardBorder, lineWidth: 1)
                )
                .id(pairedId)
            } else {
                HStack {
                    Text("No Android device paired yet. Enable BSync on your phone and select it below.")
                        .font(.system(size: 12))
                        .foregroundColor(mutedGray)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(subtleSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(cardBorder, lineWidth: 1)
                )
            }

            if let error = bleManager.lastConnectionError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(mutedGray)
                    .lineLimit(2)
            }
        }
    }

    private var pairingCodeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PAIRING CODE")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundColor(mutedGray)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(blePairingCode.isEmpty ? "------" : blePairingCode)
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .foregroundColor(.white)
                        .textSelection(.enabled)

                    Text("Enter this 6-digit code in BSync on Android")
                        .font(.system(size: 11.5))
                        .foregroundColor(mutedGray)
                }

                Spacer()

                Button("Regenerate") {
                    blePairingCode = BSyncBleManager.generateAndStorePairingCode()
                }
                .buttonStyle(MonochromeButtonStyle(prominent: false))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
    }

    private var displayControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("DISPLAY CONTROLS")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundColor(mutedGray)

            VStack(spacing: 0) {
                displayToggleRow(
                    title: "Notification Display",
                    subtitle: "Show floating banners for incoming notifications",
                    isOn: $showNotifications
                )

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                displayToggleRow(
                    title: "Call Display",
                    subtitle: "Show Dynamic Island pill for incoming calls",
                    isOn: $showCalls
                )
            }
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
    }

    private func displayToggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)

                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(mutedGray)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var nearbyDevicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("NEARBY BSYNC DEVICES")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(mutedGray)

                Spacer()

                Button("Rescan") {
                    bleManager.refreshScan()
                }
                .buttonStyle(MonochromeButtonStyle(prominent: false))
            }

            ScrollView {
                VStack(spacing: 8) {
                    if bleManager.discoveredDevices.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)

                            Text("Listening for BLE service \(BSyncProtocol.advertisedLocalName)...")
                                .font(.system(size: 12))
                                .foregroundColor(mutedGray)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    } else {
                        ForEach(bleManager.discoveredDevices) { device in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.white)

                                    Text("Signal \(device.rssi) dBm")
                                        .font(.system(size: 11))
                                        .foregroundColor(mutedGray)
                                }

                                Spacer()

                                if device.isPairedTarget && bleManager.status.isConnected {
                                    Text("Connected")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(mutedGray)
                                } else {
                                    Button("Connect") {
                                        bleManager.connect(to: device.id)
                                    }
                                    .buttonStyle(MonochromeButtonStyle(prominent: true))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(cardBorder, lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .frame(maxHeight: 165)
            .padding(6)
            .background(subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
    }

    private var launchAtLoginSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch at Login")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)

                    Text("Start BSync silently in the background on macOS boot")
                        .font(.system(size: 11.5))
                        .foregroundColor(mutedGray)
                }

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { loginItemManager.isEnabled },
                        set: { loginItemManager.setEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )

            if let message = loginItemManager.statusMessage {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundColor(mutedGray)

                    if loginItemManager.requiresApproval {
                        Button("Open Settings") {
                            loginItemManager.openLoginItemsSettings()
                        }
                        .buttonStyle(MonochromeButtonStyle(prominent: false))
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Closing this window keeps BSync active silently in the background. Notifications are never stored.")
                .font(.system(size: 11))
                .foregroundColor(mutedGray)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            Button("Quit") {
                onQuit()
            }
            .buttonStyle(MonochromeButtonStyle(prominent: false))
        }
    }
}

private struct MonochromeButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(prominent ? .black : .white)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(prominent ? Color.white : Color(red: 0.11, green: 0.11, blue: 0.118))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color(red: 0.22, green: 0.22, blue: 0.23), lineWidth: prominent ? 0 : 1)
            )
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}

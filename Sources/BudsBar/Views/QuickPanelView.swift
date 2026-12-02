import SwiftUI

/// Polished native macOS menu bar quick panel (`REQ-009`).
/// Every control maps directly to a real Phase 2–8 backend implementation.
struct QuickPanelView: View {
    let store: AppStateStore
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            BudsIllustrationView(
                isConnected: store.deviceState.connectionState.isConnected,
                isRinging: store.deviceState.findMy.isRinging
            )

            if store.permissionStatus == .denied || store.permissionStatus == .restricted {
                Label(store.permissionStatus.displayLabel, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if store.deviceState.connectionState.isConnected {
                connectedControlsSection
            } else {
                disconnectedSection
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 316)
        .preferredColorScheme(store.appearance.colorScheme.swiftUIColorScheme)
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.deviceState.deviceName.value ?? "BudsBar")
                    .font(.headline)
                    .lineLimit(1)
                Text(store.deviceState.model == .unknown ? "Samsung Galaxy Buds3 Pro (SM-R630)" : store.deviceState.model.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            connectionStatusPill
        }
    }

    private var connectionStatusPill: some View {
        let connected = store.deviceState.connectionState.isConnected
        return HStack(spacing: 5) {
            Circle()
                .fill(connected ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
            Text(connected ? "Connected" : store.deviceState.connectionState.displayLabel)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var connectedControlsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                batteryCard(
                    title: "Left",
                    percent: store.deviceState.battery.leftPercent,
                    charging: store.deviceState.battery.isLeftCharging,
                    placement: store.deviceState.leftPlacement
                )
                batteryCard(
                    title: "Right",
                    percent: store.deviceState.battery.rightPercent,
                    charging: store.deviceState.battery.isRightCharging,
                    placement: store.deviceState.rightPlacement
                )
                batteryCard(
                    title: "Case",
                    percent: store.deviceState.battery.casePercent,
                    charging: store.deviceState.battery.isCaseCharging,
                    placement: nil
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Noise Control")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    ForEach(NoiseControlMode.pickerOrder) { mode in
                        let isSelected = store.deviceState.noiseControl.mode == .known(mode)
                        Button {
                            store.setNoiseControlMode(mode)
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: mode.symbolName)
                                    .font(.caption)
                                Text(mode.displayName)
                                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(isSelected ? .accentColor : nil)
                        .accessibilityLabel("Noise Control \(mode.displayName)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Equalizer (\(store.deviceState.equalizer.engineKind.rawValue))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if store.deviceState.equalizer.activePreset != .unknown {
                        Text(store.deviceState.equalizer.lastDSPCommandAcknowledged ? "Confirmed" : "Pending")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Menu {
                    ForEach(EqualizerPreset.builtInPresets) { preset in
                        Button {
                            store.setEqualizerPreset(preset)
                        } label: {
                            Label(preset.displayName, systemImage: preset.symbolName)
                        }
                    }
                } label: {
                    HStack {
                        Text(store.deviceState.equalizer.activePreset.value?.displayName ?? "Unknown")
                            .font(.caption)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .accessibilityLabel("Equalizer Preset")
            }

            if store.deviceState.findMy.isRinging {
                HStack(spacing: 8) {
                    Label(
                        "Ringing \(store.deviceState.findMy.activeTarget?.rawValue ?? "Earbuds")",
                        systemImage: "bell.and.waves.left.and.right.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    Spacer()
                    Button("Stop") {
                        store.stopFindMyEarbuds()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                Button("Reconnect") {
                    store.reconnectLastDevice()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Disconnect") {
                    store.disconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text(store.deviceState.firmwareVersion.value ?? "FW Unknown")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.pairedDevices.isEmpty {
                Text("No paired Galaxy Buds3 Pro (SM-R630) found. Pair your earbuds in macOS Bluetooth Settings, then refresh.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.pairedDevices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.subheadline.weight(.medium))
                            Text(device.model.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Connect") {
                            store.connect(to: device)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if store.lastSelectedDevice != nil {
                Button("Reconnect Last Device") {
                    store.reconnectLastDevice()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 8) {
            Button {
                onOpenSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
            }
            .controlSize(.small)
            .keyboardShortcut(",", modifiers: [.command])

            Button("Refresh") {
                store.refreshPairedDevices()
            }
            .controlSize(.small)

            Spacer()

            Button("Quit", action: onQuit)
                .keyboardShortcut("q", modifiers: [.command])
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func batteryCard(
        title: String,
        percent: TelemetryValue<Int>,
        charging: TelemetryValue<Bool>,
        placement: PlacementState?
    ) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                Text(percent.value.map { "\($0)%" } ?? "—")
                    .font(.subheadline.weight(.semibold))
                if charging == .known(true) {
                    Image(systemName: "bolt.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .accessibilityLabel("Charging")
                }
            }
            if let placement, let label = placementLabel(placement) {
                Text(label)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func placementLabel(_ state: PlacementState) -> String? {
        switch state {
        case .wearing: return "In Ear"
        case .notWearing: return "Out"
        case .inCase, .inClosedCase: return "In Case"
        case .charging: return "Charging"
        case .unknown: return nil
        }
    }
}

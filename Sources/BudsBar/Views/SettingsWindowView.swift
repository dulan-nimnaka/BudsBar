import AppKit
import SwiftUI

/// Main-actor observable UI state for the Settings window (avoids SwiftUIMacros `@State` dependency on CLT-only macOS hosts).
@MainActor
@Observable
final class SettingsViewState {
    var selectedSection: SettingsSection? = .overview
    var customBandsDraft: [Int] = CustomEqualizerProfile.flatBands
    var liveCustomEQEnabled: Bool = true
    var isEditingCustomEQ: Bool = false
    var newProfileName: String = ""
    var copiedDiagnostics: Bool = false
}

/// Full 10-section native macOS Settings window (`REQ-009`).
/// Every control is backed by real implementations with honest unknown/unbundled states.
struct SettingsWindowView: View {
    let store: AppStateStore
    let viewState: SettingsViewState

    init(store: AppStateStore, viewState: SettingsViewState = SettingsViewState()) {
        self.store = store
        self.viewState = viewState
    }

    var body: some View {
        NavigationSplitView {
            List(
                SettingsSection.allCases,
                selection: Binding(
                    get: { viewState.selectedSection },
                    set: { viewState.selectedSection = $0 }
                )
            ) { section in
                Label(section.rawValue, systemImage: section.symbolName)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 250)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionContent(for: viewState.selectedSection ?? .overview)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.background)
        }
        .frame(minWidth: 760, minHeight: 540)
        .preferredColorScheme(store.appearance.colorScheme.swiftUIColorScheme)
        .onAppear {
            store.reloadLocalStores()
            store.refreshDiagnosticsReport()
            if let existingBands = store.deviceState.equalizer.customBands.value {
                viewState.customBandsDraft = existingBands
            }
        }
        .onChange(of: viewState.selectedSection) { _, newSection in
            if newSection == .diagnostics {
                viewState.copiedDiagnostics = false
                store.refreshDiagnosticsReport()
            }
        }
        .onChange(of: store.deviceState.equalizer.customBands) { _, updatedBands in
            guard !viewState.isEditingCustomEQ,
                  case .known(let bands) = updatedBands,
                  bands != store.lastDispatchedCustomBands,
                  bands != viewState.customBandsDraft else {
                return
            }
            viewState.customBandsDraft = bands
        }
    }

    @ViewBuilder
    private func sectionContent(for section: SettingsSection) -> some View {
        switch section {
        case .overview:
            overviewSection
        case .soundAndNoiseControl:
            soundAndNoiseControlSection
        case .equalizer:
            equalizerSection
        case .earbudControls:
            earbudControlsSection
        case .findMyEarbuds:
            findMyEarbudsSection
        case .connectionAndAutomation:
            connectionAndAutomationSection
        case .notifications:
            notificationsSection
        case .appearance:
            appearanceSection
        case .diagnostics:
            diagnosticsSection
        case .about:
            aboutSection
        }
    }

    // MARK: - 1. Overview

    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Overview", subtitle: "Live hardware telemetry and connection status for Samsung Galaxy Buds3 Pro (SM-R630).")

            BudsIllustrationView(
                isConnected: store.deviceState.connectionState.isConnected,
                isRinging: store.deviceState.findMy.isRinging
            )

            GroupBox("Device Information") {
                VStack(spacing: 8) {
                    infoRow("Device Name", store.deviceState.deviceName.value ?? "Unknown")
                    Divider()
                    infoRow("Model", store.deviceState.model.rawValue)
                    Divider()
                    infoRow("Connection", store.deviceState.connectionState.displayLabel)
                    Divider()
                    infoRow("Firmware (Read-Only)", store.deviceState.firmwareVersion.value ?? "Unknown", monospaced: true)
                }
                .padding(6)
            }

            GroupBox("Battery & Placement") {
                HStack(spacing: 12) {
                    overviewBatteryTile("Left Earbud", percent: store.deviceState.battery.leftPercent, charging: store.deviceState.battery.isLeftCharging, placement: store.deviceState.leftPlacement)
                    overviewBatteryTile("Right Earbud", percent: store.deviceState.battery.rightPercent, charging: store.deviceState.battery.isRightCharging, placement: store.deviceState.rightPlacement)
                    overviewBatteryTile("Charging Case", percent: store.deviceState.battery.casePercent, charging: store.deviceState.battery.isCaseCharging, placement: nil)
                }
                .padding(6)
            }

            HStack(spacing: 10) {
                Button("Refresh Paired Devices") {
                    store.refreshPairedDevices()
                }
                if store.deviceState.connectionState.isConnected {
                    Button("Reconnect") { store.reconnectLastDevice() }
                    Button("Disconnect") { store.disconnect() }
                }
            }
        }
    }

    // MARK: - 2. Sound & Noise Control

    private var soundAndNoiseControlSection: some View {
        let connected = store.deviceState.connectionState.isConnected
        let nc = store.deviceState.noiseControl

        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Sound & Noise Control", subtitle: "Hardware listening modes, ANC strength, Ambient customization, and Conversation Awareness.")

            if !connected {
                disconnectedBanner("Connect your Galaxy Buds3 Pro to adjust noise control settings.")
            }

            GroupBox("Listening Mode") {
                HStack(spacing: 8) {
                    ForEach(NoiseControlMode.pickerOrder) { mode in
                        let selected = nc.mode == .known(mode)
                        Button {
                            store.setNoiseControlMode(mode)
                        } label: {
                            Label(mode.displayName, systemImage: mode.symbolName)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? .accentColor : nil)
                        .disabled(!connected)
                    }
                }
                .padding(6)
            }

            GroupBox("ANC & Ambient Levels") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("ANC Strength (\(nc.ancLevel.value.map { "\($0 + 1)/5" } ?? "Unknown"))")
                        Spacer()
                        Picker("ANC Strength", selection: Binding(
                            get: { nc.ancLevel.value ?? 0 },
                            set: { store.setAncLevel($0) }
                        )) {
                            ForEach(0...4, id: \.self) { step in
                                Text("\(step + 1)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                        .disabled(!connected)
                    }

                    Divider()

                    HStack {
                        Text("Ambient Volume (\(nc.ambientVolume.value.map { "\($0 + 1)/3" } ?? "Unknown"))")
                        Spacer()
                        Picker("Ambient Volume", selection: Binding(
                            get: { nc.ambientVolume.value ?? 0 },
                            set: { store.setAmbientVolume($0) }
                        )) {
                            ForEach(0...2, id: \.self) { step in
                                Text("\(step + 1)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                        .disabled(!connected)
                    }

                    Toggle("Extra-High Ambient Sound", isOn: Binding(
                        get: { nc.extraHighAmbient == .known(true) },
                        set: { store.setExtraHighAmbient($0) }
                    ))
                    .disabled(!connected)
                }
                .padding(6)
            }

            GroupBox("Conversation Awareness & Calls") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Voice Detect (Conversation Awareness)", isOn: Binding(
                        get: { nc.detectConversations == .known(true) },
                        set: { store.setDetectConversations($0) }
                    ))
                    .disabled(!connected)

                    HStack {
                        Text("Conversation Timeout")
                        Spacer()
                        Picker("Conversation Timeout", selection: Binding(
                            get: { nc.detectConversationsDuration.value ?? .seconds10 },
                            set: { store.setDetectConversationsDuration($0) }
                        )) {
                            ForEach(ConversationDetectDuration.allCases) { duration in
                                Text(duration.displayName).tag(duration)
                            }
                        }
                        .frame(width: 160)
                        .disabled(!connected)
                    }

                    Divider()

                    Toggle("Noise Controls with One Earbud", isOn: Binding(
                        get: { nc.noiseControlsWithOneEarbud == .known(true) },
                        set: { store.setNoiseControlsWithOneEarbud($0) }
                    ))
                    .disabled(!connected)

                    Toggle("Sidetone (Own Voice During Calls)", isOn: Binding(
                        get: { nc.sidetone == .known(true) },
                        set: { store.setSidetone($0) }
                    ))
                    .disabled(!connected)

                    Toggle("Ambient Sound During Calls", isOn: Binding(
                        get: { nc.ambientDuringCalls == .known(true) },
                        set: { store.setAmbientDuringCalls($0) }
                    ))
                    .disabled(!connected)
                }
                .padding(6)
            }
        }
    }

    // MARK: - 3. Equalizer

    private var equalizerSection: some View {
        let connected = store.deviceState.connectionState.isConnected
        let eq = store.deviceState.equalizer

        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader(
                "Equalizer",
                subtitle: "Hardware \(eq.engineKind.rawValue) presets and 9-band custom DSP curve. Distinct from macOS system-wide software EQ."
            )

            if !connected {
                disconnectedBanner("Connect your Galaxy Buds3 Pro to apply Earbud DSP equalizer settings. Saved custom profiles remain editable below.")
            }

            GroupBox("Samsung Earbud DSP Presets") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Active Preset: \(eq.activePreset.value?.displayName ?? "Unknown")")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(eq.lastDSPCommandAcknowledged ? "Earbud DSP Confirmed" : "Awaiting Earbud Acknowledgement")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
                        ForEach(EqualizerPreset.builtInPresets) { preset in
                            let selected = eq.activePreset == .known(preset)
                            Button {
                                store.setEqualizerPreset(preset)
                            } label: {
                                Label(preset.displayName, systemImage: preset.symbolName)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(selected ? .accentColor : nil)
                            .disabled(!connected)
                        }
                    }

                    HStack {
                        Button("Read Earbud EQ") {
                            store.requestCustomEqualizerData()
                        }
                        .disabled(!connected)

                        Button("Reset to Normal") {
                            viewState.customBandsDraft = CustomEqualizerProfile.flatBands
                            store.resetEqualizerToDefaults()
                        }
                        .disabled(!connected)
                    }
                }
                .padding(6)
            }

            GroupBox("9-Band Graphical Custom EQ (Earbud DSP)") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Toggle(
                            "Live Apply While Adjusting",
                            isOn: Binding(
                                get: { viewState.liveCustomEQEnabled },
                                set: { viewState.liveCustomEQEnabled = $0 }
                            )
                        )
                        Spacer()
                        Text(
                            viewState.liveCustomEQEnabled
                                ? "Adjustments sync automatically"
                                : "Click Apply to send changes"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 8) {
                        ForEach(0..<CustomEqualizerProfile.bandCount, id: \.self) { index in
                            HStack(spacing: 12) {
                                Text(CustomEqualizerProfile.bandFrequencyLabels[index])
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)

                                Slider(
                                    value: Binding(
                                        get: { Double(viewState.customBandsDraft[index]) },
                                        set: { newValue in
                                            let rounded = Int(newValue.rounded())
                                            guard viewState.customBandsDraft[index] != rounded else { return }
                                            viewState.customBandsDraft[index] = rounded
                                            if connected && viewState.liveCustomEQEnabled {
                                                store.scheduleLiveCustomEqualizer(bands: viewState.customBandsDraft)
                                            }
                                        }
                                    ),
                                    in: -10...10,
                                    step: 1,
                                    onEditingChanged: { editing in
                                        viewState.isEditingCustomEQ = editing
                                        if !editing && connected && viewState.liveCustomEQEnabled {
                                            store.scheduleLiveCustomEqualizer(
                                                bands: viewState.customBandsDraft,
                                                flushImmediately: true
                                            )
                                        }
                                    }
                                )
                                .accessibilityLabel("\(CustomEqualizerProfile.bandFrequencyLabels[index]) band gain")

                                Text(formatDecibels(viewState.customBandsDraft[index]))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .trailing)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Apply 9-Band Custom EQ") {
                            store.applyCustomEqualizer(bands: viewState.customBandsDraft)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!connected)

                        Button("Flatten Sliders") {
                            viewState.customBandsDraft = CustomEqualizerProfile.flatBands
                            if connected && viewState.liveCustomEQEnabled {
                                store.scheduleLiveCustomEqualizer(
                                    bands: viewState.customBandsDraft,
                                    flushImmediately: true
                                )
                            }
                        }
                    }

                    Divider()

                    HStack(spacing: 8) {
                        TextField(
                            "Profile name (e.g., Studio Vocal)",
                            text: Binding(
                                get: { viewState.newProfileName },
                                set: { viewState.newProfileName = $0 }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        Button("Save Profile") {
                            let trimmed = viewState.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            store.saveCustomEQProfile(name: trimmed, bands: viewState.customBandsDraft)
                            viewState.newProfileName = ""
                        }
                        .disabled(viewState.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !store.savedEQProfiles.isEmpty {
                        ForEach(store.savedEQProfiles) { profile in
                            HStack {
                                Text(profile.name)
                                    .font(.subheadline)
                                Spacer()
                                Button("Load") {
                                    viewState.customBandsDraft = profile.bands
                                    if connected {
                                        store.applyCustomEqualizer(bands: profile.bands)
                                    }
                                }
                                .controlSize(.small)
                                Button("Delete", role: .destructive) {
                                    store.deleteCustomEQProfile(id: profile.id)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    // MARK: - 4. Earbud Controls

    private var earbudControlsSection: some View {
        let connected = store.deviceState.connectionState.isConnected
        let touch = store.deviceState.touchControls
        let readyToEdit = connected && touch.hasReadExistingSettings

        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Earbud Controls", subtitle: "Read-before-write touch-and-hold actions, touchpad lock, and backup/restore.")

            if !connected {
                disconnectedBanner("Connect your Galaxy Buds3 Pro to read and customize earbud controls.")
            } else if !touch.hasReadExistingSettings {
                disconnectedBanner("Waiting for existing earbud settings (EXTENDED_STATUS_UPDATED) before enabling edits so current settings are never overwritten.")
            }

            GroupBox("Touch & Pinch Customisation") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Lock Touch Controls", isOn: Binding(
                        get: { touch.touchpadLocked == .known(true) },
                        set: { store.setTouchpadLock($0) }
                    ))
                    .disabled(!readyToEdit)

                    Divider()

                    HStack {
                        Text("Left Earbud Touch & Hold")
                        Spacer()
                        Picker("Left Touch & Hold", selection: Binding<TouchHoldAction?>(
                            get: { touch.leftTouchHold.value },
                            set: { if let selected = $0 { store.setLeftTouchHoldAction(selected) } }
                        )) {
                            if touch.leftTouchHold.value == nil {
                                Text(touch.rawLeftTouchHoldNibble.map { "Unmapped (Code \($0))" } ?? "Unknown")
                                    .tag(TouchHoldAction?.none)
                            }
                            ForEach(TouchHoldAction.allCases) { action in
                                Text(action.displayName).tag(Optional(action))
                            }
                        }
                        .frame(width: 210)
                        .disabled(!readyToEdit)
                    }

                    HStack {
                        Text("Right Earbud Touch & Hold")
                        Spacer()
                        Picker("Right Touch & Hold", selection: Binding<TouchHoldAction?>(
                            get: { touch.rightTouchHold.value },
                            set: { if let selected = $0 { store.setRightTouchHoldAction(selected) } }
                        )) {
                            if touch.rightTouchHold.value == nil {
                                Text(touch.rawRightTouchHoldNibble.map { "Unmapped (Code \($0))" } ?? "Unknown")
                                    .tag(TouchHoldAction?.none)
                            }
                            ForEach(TouchHoldAction.allCases) { action in
                                Text(action.displayName).tag(Optional(action))
                            }
                        }
                        .frame(width: 210)
                        .disabled(!readyToEdit)
                    }
                }
                .padding(6)
            }

            GroupBox("Backup & Restore") {
                HStack(spacing: 10) {
                    Button("Save Current Settings Backup") {
                        store.saveTouchControlBackup()
                    }
                    .disabled(!readyToEdit)

                    Button("Restore Saved Backup") {
                        store.restoreTouchControlBackup()
                    }
                    .disabled(!readyToEdit || store.savedTouchBackup == nil)

                    Spacer()

                    if let backup = store.savedTouchBackup {
                        Text("Saved \(backup.savedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }
        }
    }

    // MARK: - 5. Find My Earbuds

    private var findMyEarbudsSection: some View {
        let connected = store.deviceState.connectionState.isConnected
        let findMy = store.deviceState.findMy
        let leftPlacement = store.deviceState.leftPlacement
        let rightPlacement = store.deviceState.rightPlacement
        let isWearingAny = leftPlacement == .wearing || rightPlacement == .wearing
        let isAnyInCase = leftPlacement == .inCase
            || leftPlacement == .inClosedCase
            || rightPlacement == .inCase
            || rightPlacement == .inClosedCase

        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Find My Earbuds", subtitle: "Emit an audible tone on your left, right, or both earbuds.")

            if isWearingAny {
                Label(
                    "One or both earbuds are currently worn — BudsBar will send wear-safe ring mode (id=166). Wait 2–3 seconds for volume ramp-up, or remove earbuds for full chime volume.",
                    systemImage: "ear.trianglebadge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if isAnyInCase {
                Label(
                    "One or both earbuds are inside the charging case — open the lid or remove them to hear the locator chime.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            Label(findMy.availabilityWarning, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))

            GroupBox("Ringing Controls") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button("Ring Left") {
                            store.startFindMyEarbuds(target: .left)
                        }
                        .disabled(!connected)

                        Button("Ring Right") {
                            store.startFindMyEarbuds(target: .right)
                        }
                        .disabled(!connected)

                        Button("Ring Both") {
                            store.startFindMyEarbuds(target: .both)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!connected)

                        Button("Stop Ringing") {
                            store.stopFindMyEarbuds()
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .disabled(!connected || !findMy.isRinging)
                    }

                    if findMy.isRinging {
                        Label(
                            "Active: Ringing \(findMy.activeTarget?.rawValue ?? "Earbuds")",
                            systemImage: "speaker.wave.3.fill"
                        )
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.orange)
                    }

                    Text("Ensure both earbuds are out of your ears and out of the charging case, then wait 2–3 seconds for the chime volume to ramp up.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }
        }
    }

    // MARK: - 6. Connection & Automation

    private var connectionAndAutomationSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Connection & Automation", subtitle: "Bluetooth permissions, paired Galaxy Buds3 Pro discovery, and connection controls.")

            GroupBox("Bluetooth Status") {
                VStack(spacing: 8) {
                    infoRow("Permission Status", store.permissionStatus.displayLabel)
                    Divider()
                    infoRow("Paired SM-R630 Devices", "\(store.pairedDevices.count)")
                }
                .padding(6)
            }

            GroupBox("Paired Galaxy Buds3 Pro") {
                VStack(alignment: .leading, spacing: 8) {
                    if store.pairedDevices.isEmpty {
                        Text("No paired Galaxy Buds3 Pro (SM-R630) found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.pairedDevices) { device in
                            HStack {
                                Text(device.name)
                                Spacer()
                                Button("Connect") {
                                    store.connect(to: device)
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    Button("Refresh Paired Devices") {
                        store.refreshPairedDevices()
                    }
                    .controlSize(.small)
                }
                .padding(6)
            }

            GroupBox("Automation & Startup") {
                let auto = store.automation
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Launch BudsBar at Login", isOn: Binding(
                        get: { store.launchAtLoginStatus.isEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    .disabled(store.launchAtLoginStatus == .requiresAppBundle)

                    Text("Login Item Status: \(store.launchAtLoginStatus.displayLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    Toggle("Auto-Connect on Launch", isOn: Binding(
                        get: { auto.autoConnectOnLaunch },
                        set: { store.updateAutomation(updatingAutomation(auto, autoConnectOnLaunch: $0)) }
                    ))

                    Toggle("Auto-Reconnect After Temporary Disconnect", isOn: Binding(
                        get: { auto.autoReconnectOnDrop },
                        set: { store.updateAutomation(updatingAutomation(auto, autoReconnectOnDrop: $0)) }
                    ))

                    HStack {
                        Text("Max Reconnect Retries (\(auto.maxReconnectRetries))")
                        Spacer()
                        Stepper(
                            value: Binding(
                                get: { auto.maxReconnectRetries },
                                set: { store.updateAutomation(updatingAutomation(auto, maxReconnectRetries: $0)) }
                            ),
                            in: 0...10
                        ) {
                            EmptyView()
                        }
                        .disabled(!auto.autoReconnectOnDrop)
                    }
                }
                .padding(6)
            }

            GroupBox("Local Battery & Connection History") {
                let auto = store.automation
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Record Minimal Local Battery & Connection History", isOn: Binding(
                        get: { auto.historyEnabled },
                        set: { store.updateAutomation(updatingAutomation(auto, historyEnabled: $0)) }
                    ))

                    infoRow("Stored Records", "\(store.historySummary.totalRecords) (max \(auto.maxHistoryEntries))")
                    infoRow("Low-Battery Events", "\(store.historySummary.lowBatteryEventCount)")
                    if let lastDuration = store.historySummary.lastSessionDurationSeconds {
                        infoRow("Last Session Duration", "\(Int(lastDuration.rounded()))s")
                    }

                    HStack {
                        Button("Refresh Summary") {
                            store.refreshHistorySummary()
                        }
                        .controlSize(.small)

                        Button("Delete All History", role: .destructive) {
                            store.deleteAllHistory()
                        }
                        .controlSize(.small)
                        .disabled(store.historySummary.totalRecords == 0)
                    }
                }
                .padding(6)
            }
        }
    }

    private func updatingAutomation(
        _ base: AutomationPreferences,
        autoConnectOnLaunch: Bool? = nil,
        autoReconnectOnDrop: Bool? = nil,
        maxReconnectRetries: Int? = nil,
        historyEnabled: Bool? = nil
    ) -> AutomationPreferences {
        AutomationPreferences(
            autoConnectOnLaunch: autoConnectOnLaunch ?? base.autoConnectOnLaunch,
            autoReconnectOnDrop: autoReconnectOnDrop ?? base.autoReconnectOnDrop,
            maxReconnectRetries: maxReconnectRetries ?? base.maxReconnectRetries,
            reconnectBaseDelaySeconds: base.reconnectBaseDelaySeconds,
            statusRefreshIntervalSeconds: base.statusRefreshIntervalSeconds,
            launchAtLoginEnabled: base.launchAtLoginEnabled,
            preferredDeviceAddress: base.preferredDeviceAddress,
            historyEnabled: historyEnabled ?? base.historyEnabled,
            maxHistoryEntries: base.maxHistoryEntries
        )
    }

    // MARK: - 7. Notifications

    private var notificationsSection: some View {
        let prefs = store.announcements

        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Notifications & Announcements", subtitle: "Native macOS notifications and spoken connection announcements.")

            GroupBox("Delivery") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Show macOS Notifications", isOn: Binding(
                        get: { prefs.notificationsEnabled },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, notificationsEnabled: value))
                        }
                    ))
                    Toggle("Play Sound on Connection Notification", isOn: Binding(
                        get: { prefs.playSoundOnConnect },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, playSoundOnConnect: value))
                        }
                    ))
                    Toggle("Enable Spoken Announcements", isOn: Binding(
                        get: { prefs.spokenAnnouncementsEnabled },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, spokenAnnouncementsEnabled: value))
                        }
                    ))
                    Toggle("Announce Battery Levels on Connect", isOn: Binding(
                        get: { prefs.announceBatteryOnConnect },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, announceBatteryOnConnect: value))
                        }
                    ))
                    Toggle("Announce Disconnection Aloud", isOn: Binding(
                        get: { prefs.announceDisconnection },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, announceDisconnection: value))
                        }
                    ))
                    Toggle("Suppress Speech During Active Calls / Mic Use", isOn: Binding(
                        get: { prefs.suppressSpeechDuringActiveCalls },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, suppressSpeechDuringActiveCalls: value))
                        }
                    ))
                }
                .padding(6)
            }

            GroupBox("Voice & Volume") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("System Voice")
                        Spacer()
                        Picker("System Voice", selection: Binding(
                            get: { prefs.voiceIdentifier ?? "" },
                            set: { value in
                                store.updateAnnouncements(
                                    updatingAnnouncements(prefs, voiceIdentifier: value.isEmpty ? nil : value)
                                )
                            }
                        )) {
                            Text("System Default").tag("")
                            ForEach(store.availableVoices) { voice in
                                Text("\(voice.name) (\(voice.language))").tag(voice.id)
                            }
                        }
                        .frame(width: 240)
                    }

                    HStack {
                        Text("Announcement Volume (\(Int((prefs.speechVolume * 100).rounded()))%)")
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { prefs.speechVolume },
                                set: { value in
                                    store.updateAnnouncements(updatingAnnouncements(prefs, speechVolume: value))
                                }
                            ),
                            in: 0.0...1.0,
                            step: 0.05
                        )
                        .frame(width: 200)
                    }

                    HStack {
                        Button("Test Announcement") {
                            store.triggerTestAnnouncement()
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                }
                .padding(6)
            }

            GroupBox("Templates, Quiet Hours & Low Battery") {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect Template ({device}, {battery}, {leftBattery}, {rightBattery}, {caseBattery})")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Connect template", text: Binding(
                            get: { prefs.connectTemplate },
                            set: { value in
                                store.updateAnnouncements(updatingAnnouncements(prefs, connectTemplate: value))
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Disconnect Template")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Disconnect template", text: Binding(
                            get: { prefs.disconnectTemplate },
                            set: { value in
                                store.updateAnnouncements(updatingAnnouncements(prefs, disconnectTemplate: value))
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    Divider()

                    Toggle("Low Battery Warnings", isOn: Binding(
                        get: { prefs.lowBatteryWarningsEnabled },
                        set: { value in
                            store.updateAnnouncements(updatingAnnouncements(prefs, lowBatteryWarningsEnabled: value))
                        }
                    ))

                    HStack {
                        Text("Low Battery Threshold (\(prefs.lowBatteryThresholdPercent)%)")
                        Spacer()
                        Stepper(
                            value: Binding(
                                get: { prefs.lowBatteryThresholdPercent },
                                set: { value in
                                    store.updateAnnouncements(updatingAnnouncements(prefs, lowBatteryThresholdPercent: value))
                                }
                            ),
                            in: 5...50,
                            step: 5
                        ) {
                            EmptyView()
                        }
                    }

                    Divider()

                    Toggle("Quiet Hours (\(String(format: "%02d:%02d", prefs.quietHours.startHour, prefs.quietHours.startMinute)) – \(String(format: "%02d:%02d", prefs.quietHours.endHour, prefs.quietHours.endMinute)))", isOn: Binding(
                        get: { prefs.quietHours.isEnabled },
                        set: { value in
                            let updatedQuiet = QuietHoursSchedule(
                                isEnabled: value,
                                startHour: prefs.quietHours.startHour,
                                startMinute: prefs.quietHours.startMinute,
                                endHour: prefs.quietHours.endHour,
                                endMinute: prefs.quietHours.endMinute
                            )
                            store.updateAnnouncements(updatingAnnouncements(prefs, quietHours: updatedQuiet))
                        }
                    ))
                }
                .padding(6)
            }
        }
    }

    private func updatingAnnouncements(
        _ base: AnnouncementPreferences,
        notificationsEnabled: Bool? = nil,
        spokenAnnouncementsEnabled: Bool? = nil,
        announceDisconnection: Bool? = nil,
        announceBatteryOnConnect: Bool? = nil,
        playSoundOnConnect: Bool? = nil,
        voiceIdentifier: String?? = nil,
        speechVolume: Double? = nil,
        connectTemplate: String? = nil,
        disconnectTemplate: String? = nil,
        lowBatteryWarningsEnabled: Bool? = nil,
        lowBatteryThresholdPercent: Int? = nil,
        quietHours: QuietHoursSchedule? = nil,
        suppressSpeechDuringActiveCalls: Bool? = nil
    ) -> AnnouncementPreferences {
        AnnouncementPreferences(
            notificationsEnabled: notificationsEnabled ?? base.notificationsEnabled,
            spokenAnnouncementsEnabled: spokenAnnouncementsEnabled ?? base.spokenAnnouncementsEnabled,
            announceDisconnection: announceDisconnection ?? base.announceDisconnection,
            announceBatteryOnConnect: announceBatteryOnConnect ?? base.announceBatteryOnConnect,
            playSoundOnConnect: playSoundOnConnect ?? base.playSoundOnConnect,
            voiceIdentifier: voiceIdentifier ?? base.voiceIdentifier,
            speechVolume: speechVolume ?? base.speechVolume,
            connectTemplate: connectTemplate ?? base.connectTemplate,
            disconnectTemplate: disconnectTemplate ?? base.disconnectTemplate,
            lowBatteryWarningsEnabled: lowBatteryWarningsEnabled ?? base.lowBatteryWarningsEnabled,
            lowBatteryThresholdPercent: lowBatteryThresholdPercent ?? base.lowBatteryThresholdPercent,
            quietHours: quietHours ?? base.quietHours,
            suppressSpeechDuringActiveCalls: suppressSpeechDuringActiveCalls ?? base.suppressSpeechDuringActiveCalls,
            deduplicationWindowSeconds: base.deduplicationWindowSeconds
        )
    }

    // MARK: - 8. Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Appearance", subtitle: "Customize the macOS menu bar indicator and window color scheme.")

            GroupBox("Menu Bar") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Battery Display")
                        Spacer()
                        Picker("Battery Display", selection: Binding(
                            get: { store.appearance.menuBarBatteryStyle },
                            set: { store.updateAppearance(menuBarBatteryStyle: $0) }
                        )) {
                            ForEach(MenuBarBatteryStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        .frame(width: 190)
                    }

                    Toggle("Show Disconnected Case Indicator Icon", isOn: Binding(
                        get: { store.appearance.showConnectionIndicator },
                        set: { store.updateAppearance(showConnectionIndicator: $0) }
                    ))
                }
                .padding(6)
            }

            GroupBox("Theme") {
                HStack {
                    Text("Color Scheme")
                    Spacer()
                    Picker("Color Scheme", selection: Binding(
                        get: { store.appearance.colorScheme },
                        set: { store.updateAppearance(colorScheme: $0) }
                    )) {
                        ForEach(AppColorSchemePreference.allCases) { scheme in
                            Text(scheme.rawValue).tag(scheme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                .padding(6)
            }
        }
    }

    // MARK: - 9. Diagnostics

    private var diagnosticsSection: some View {
        let metrics = store.securityMetrics
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Diagnostics", subtitle: "Security posture, protocol health counters, and bounded redacted troubleshooting logs.")

            GroupBox("Security & Protocol Health") {
                VStack(spacing: 8) {
                    infoRow("Firmware Flashing (FOTA)", SecurityGuard.isFirmwareFlashingBlocked(capabilities: store.capabilities) ? "Blocked (Read-Only)" : "Enabled")
                    Divider()
                    infoRow("Network Telemetry", "Disabled (Zero Network Calls)")
                    Divider()
                    infoRow("Valid SPP Frames Received", "\(metrics.framesReceived)", monospaced: true)
                    Divider()
                    infoRow("Rejected Frames (CRC / Framing / Overflow)", "\(metrics.crcErrors) / \(metrics.framingErrors) / \(metrics.bufferOverflows)", monospaced: true)
                    Divider()
                    infoRow("Malformed Payloads Ignored", "\(metrics.malformedPayloads)", monospaced: true)
                }
                .padding(6)
            }

            HStack(spacing: 10) {
                Button("Refresh Report") {
                    store.refreshDiagnosticsReport()
                    viewState.copiedDiagnostics = false
                }
                Button(viewState.copiedDiagnostics ? "Copied!" : "Copy Redacted Support Report") {
                    store.copyDiagnosticsReport()
                    viewState.copiedDiagnostics = true
                }
                Button("Clear Logs", role: .destructive) {
                    store.clearDiagnosticsLogs()
                    viewState.copiedDiagnostics = false
                }
            }
            .onAppear {
                store.refreshDiagnosticsReport()
            }

            GroupBox("Redacted Support Report & Logs") {
                ScrollView {
                    Text(store.diagnosticsReport.isEmpty ? "No diagnostic entries recorded yet." : store.diagnosticsReport)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                .frame(height: 240)
            }
        }
    }

    // MARK: - 10. About

    private var aboutSection: some View {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.11.0-dev"
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("About BudsBar", subtitle: "Native macOS menu bar companion for Samsung Galaxy Buds3 Pro (SM-R630).")

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    infoRow("Version", appVersion)
                    Divider()
                    infoRow("Target Hardware", "Samsung Galaxy Buds3 Pro (SM-R630)")
                    Divider()
                    infoRow("Licence", "MIT License — Copyright © 2026 Dulan Nimnaka")
                    Divider()
                    infoRow("Dependencies", "Zero third-party runtime dependencies")
                }
                .padding(6)
            }

            Text("Disclaimer: BudsBar is an independent open-source project and is not affiliated with, endorsed by, or sponsored by Samsung Electronics. \"Galaxy Buds\" is a trademark of Samsung Electronics.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shared Helpers

    private func sectionHeader(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func disconnectedBanner(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func infoRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(monospaced ? .body.monospaced() : .body)
        }
    }

    private func overviewBatteryTile(
        _ title: String,
        percent: TelemetryValue<Int>,
        charging: TelemetryValue<Bool>,
        placement: PlacementState?
    ) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(percent.value.map { "\($0)%" } ?? "—")
                    .font(.title3.weight(.semibold))
                if charging == .known(true) {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Charging")
                }
            }
            if let placement {
                Text(placementDisplayName(placement))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func placementDisplayName(_ state: PlacementState) -> String {
        switch state {
        case .wearing: return "In Ear"
        case .notWearing: return "Out of Ear"
        case .inCase: return "In Case"
        case .inClosedCase: return "In Closed Case"
        case .charging: return "Charging"
        case .unknown: return "Unknown"
        }
    }

    private func formatDecibels(_ value: Int) -> String {
        value > 0 ? "+\(value) dB" : "\(value) dB"
    }
}

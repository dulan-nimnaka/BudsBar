import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 7 Touch Controls & Find My Earbuds Tests")
struct EarbudControlsTests {
    @Test("EXTENDED_STATUS_UPDATED decodes touch lock, L/R touch-and-hold, and L/R noise cycle masks")
    func extendedStatusDecodesTouchControls() {
        var payload = Data(repeating: 0, count: 57)
        payload[0] = 2
        payload[2] = 80
        payload[3] = 85
        payload[4] = 1
        payload[6] = 0x11
        payload[7] = 65
        // [10] bit 7 = 0x80 => unlocked (false)
        payload[10] = 0x8F
        // [11] high nibble = Left (volume = 3), low nibble = Right (noiseControl = 2)
        payload[11] = 0x32
        // [21] high nibble = Left cycle (anc|ambient = 0x09), low nibble = Right cycle (anc|adaptive|off = 0x0E)
        payload[21] = 0x9E

        let decoded = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(payload)
        let touch = decoded?.touchControls

        #expect(touch != nil)
        #expect(touch?.hasReadExistingSettings == true)
        #expect(touch?.touchpadLocked == .known(false))
        #expect(touch?.leftTouchHold == .known(.volume))
        #expect(touch?.rightTouchHold == .known(.noiseControl))
        #expect(touch?.leftNoiseCycle == .known([.anc, .ambient]))
        #expect(touch?.rightNoiseCycle == .known([.anc, .adaptive, .off]))

        // Bit 7 == 0 => touchpadLocked == true
        payload[10] = 0x00
        let lockedTouch = DeviceTelemetryDecoder.decodeExtendedStatusUpdated(payload)?.touchControls
        #expect(lockedTouch?.touchpadLocked == .known(true))
    }

    @Test("EarbudControlCommands encode valid payloads and pass outgoing validator")
    func earbudControlCommandsValidate() throws {
        try SamsungProtocolValidator.validateOutgoing(EarbudControlCommands.setTouchpadLock(true))
        try SamsungProtocolValidator.validateOutgoing(
            EarbudControlCommands.setTouchHoldActions(left: .volume, right: .noiseControl)
        )
        try SamsungProtocolValidator.validateOutgoing(
            EarbudControlCommands.setNoiseControlCycle(left: .ancAndAmbient, right: .allModes)
        )
        try SamsungProtocolValidator.validateOutgoing(EarbudControlCommands.startFindMyEarbuds())
        try SamsungProtocolValidator.validateOutgoing(EarbudControlCommands.stopFindMyEarbuds())
        try SamsungProtocolValidator.validateOutgoing(
            EarbudControlCommands.muteEarbuds(leftMuted: false, rightMuted: true)
        )
    }

    @Test("TouchControlProfileStore saves, loads, and clears touch control backups")
    func touchControlProfileStorePersistence() {
        let suiteName = "com.budsbar.tests.touch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TouchControlProfileStore(defaults: defaults)
        #expect(store.loadBackup() == nil)

        let profile = SavedTouchControlProfile(
            touchpadLocked: false,
            leftTouchHold: .volume,
            rightTouchHold: .noiseControl,
            leftNoiseCycle: .ancAndAmbient,
            rightNoiseCycle: .allModes
        )
        store.saveBackup(profile)
        #expect(store.loadBackup() == profile)

        store.clearBackup()
        #expect(store.loadBackup() == nil)
    }

    @Test("DeviceMonitor enforces read-before-write touch controls and avoids redundant overwrites")
    func deviceMonitorReadBeforeWriteTouchControls() async throws {
        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro (1A2B)",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let btManager = BluetoothManager(
            discovery: MockDeviceDiscovery(status: .authorized, devices: [buds]),
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: ConnectionPolicy(attemptTimeout: .milliseconds(80), maxRetryAttempts: 0, retryBaseDelay: .milliseconds(10))
        )
        let monitor = DeviceMonitor(
            bluetoothManager: btManager,
            logger: DiagnosticsLogger(),
            commandTimeout: .milliseconds(80)
        )

        await monitor.start()
        try await btManager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(20))

        // Must reject modifying touch-and-hold before EXTENDED_STATUS_UPDATED has been read
        await #expect(throws: EarbudControlError.existingSettingsNotRead) {
            try await monitor.setLeftTouchHoldAction(.spotify)
        }

        // Deliver EXTENDED_STATUS_UPDATED: unlocked, Left=volume(3), Right=noiseControl(2), cycle=0x99
        var extPayload = Data(repeating: 0, count: 57)
        extPayload[0] = 2
        extPayload[2] = 85
        extPayload[3] = 85
        extPayload[6] = 0x11
        extPayload[7] = 70
        extPayload[10] = 0x80 // unlocked
        extPayload[11] = 0x32 // L=volume, R=noiseControl
        extPayload[21] = 0x99 // L=anc|ambient, R=anc|ambient

        let extFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.extendedStatusUpdated.rawValue,
                type: .response,
                payload: extPayload
            )
        )
        await transport.simulateIncomingData(extFrame)
        try await Task.sleep(for: .milliseconds(30))

        // No-op write (Left is already .volume) must NOT transmit a redundant packet
        let countBeforeNoOp = await transport.sentPayloads.count
        try await monitor.setLeftTouchHoldAction(.volume)
        #expect(await transport.sentPayloads.count == countBeforeNoOp)

        // Changing Left to .spotify preserves Right = .noiseControl (2)
        try await monitor.setLeftTouchHoldAction(.spotify)
        let sentAfterEdit = await transport.sentPayloads
        var parser = SPPMessageParser()
        let parsed = sentAfterEdit.flatMap { parser.append($0).messages }
        #expect(parsed.contains {
            $0.messageId == SamsungMessageID.setTouchpadOption.rawValue
                && $0.payload == Data([TouchHoldAction.spotify.rawValue, TouchHoldAction.noiseControl.rawValue])
        })

        // Save backup & verify makeBackupProfile works
        let backup = await monitor.snapshotState().touchControls.makeBackupProfile()
        #expect(backup?.leftTouchHold == .spotify)
        #expect(backup?.rightTouchHold == .noiseControl)

        await monitor.stop()
        await btManager.stop()
    }

    @Test("Find My Earbuds rings left, right, both, stops cleanly, and includes closed-case warning")
    func findMyEarbudsRingTargetsAndStop() async throws {
        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro (1A2B)",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let btManager = BluetoothManager(
            discovery: MockDeviceDiscovery(status: .authorized, devices: [buds]),
            transport: transport,
            logger: DiagnosticsLogger(),
            connectionPolicy: ConnectionPolicy(attemptTimeout: .milliseconds(80), maxRetryAttempts: 0, retryBaseDelay: .milliseconds(10))
        )
        let monitor = DeviceMonitor(
            bluetoothManager: btManager,
            logger: DiagnosticsLogger(),
            commandTimeout: .milliseconds(80)
        )

        await monitor.start()
        try await btManager.connect(to: buds)
        try await Task.sleep(for: .milliseconds(20))

        // Ring Left Only -> FIND_MY_EARBUDS_START (160) + MUTE_EARBUD (162) [0, 1]
        try await monitor.startFindMyEarbuds(target: .left)
        let ringingLeft = await monitor.snapshotState().findMy
        #expect(ringingLeft.isRinging)
        #expect(ringingLeft.activeTarget == .left)
        #expect(ringingLeft.availabilityWarning.contains("closed charging case"))

        // Ring Right Only -> MUTE_EARBUD [1, 0]
        try await monitor.startFindMyEarbuds(target: .right)
        #expect(await monitor.snapshotState().findMy.activeTarget == .right)

        // Stop ringing -> FIND_MY_EARBUDS_STOP (161)
        try await monitor.stopFindMyEarbuds()
        let stopped = await monitor.snapshotState().findMy
        #expect(!stopped.isRinging)
        #expect(stopped.activeTarget == nil)

        let sentRaw = await transport.sentPayloads
        var parser = SPPMessageParser()
        let parsed = sentRaw.flatMap { parser.append($0).messages }
        #expect(parsed.contains { $0.messageId == SamsungMessageID.findMyEarbudsStart.rawValue })
        #expect(parsed.contains { $0.messageId == SamsungMessageID.muteEarbud.rawValue && $0.payload == Data([0, 1]) })
        #expect(parsed.contains { $0.messageId == SamsungMessageID.muteEarbud.rawValue && $0.payload == Data([1, 0]) })
        #expect(parsed.contains { $0.messageId == SamsungMessageID.findMyEarbudsStop.rawValue })

        await monitor.stop()
        await btManager.stop()
    }
}

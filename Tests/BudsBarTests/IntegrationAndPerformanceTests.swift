import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 12 Full-Stack Integration & Performance Tests")
struct IntegrationAndPerformanceTests {
    @Test("Full-stack end-to-end lifecycle coordinates Bluetooth, DeviceMonitor, AppStateStore, Announcer, Automation, and Diagnostics")
    @MainActor
    func fullStackEndToEndLifecycle() async throws {
        let suiteName = "com.budsbar.tests.e2e.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempHistoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("budsbar-e2e-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempHistoryURL) }

        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let discovery = MockDeviceDiscovery(status: .authorized, devices: [buds])
        let logger = DiagnosticsLogger(maxEntries: 200)
        let fastPolicy = ConnectionPolicy(
            attemptTimeout: .milliseconds(100),
            maxRetryAttempts: 0,
            retryBaseDelay: .milliseconds(10)
        )
        let btManager = BluetoothManager(
            discovery: discovery,
            transport: transport,
            logger: logger,
            connectionPolicy: fastPolicy
        )
        let monitor = DeviceMonitor(
            bluetoothManager: btManager,
            logger: logger,
            commandTimeout: .milliseconds(100)
        )
        let notifications = MockNotificationDelivery()
        let speech = MockSpeechOutput()
        let audio = MockAudioActivityMonitor()
        let announcer = ConnectionAnnouncer(
            preferences: AnnouncementPreferences(
                notificationsEnabled: true,
                spokenAnnouncementsEnabled: true,
                announceDisconnection: true,
                announceBatteryOnConnect: true,
                lowBatteryWarningsEnabled: true,
                lowBatteryThresholdPercent: 20,
                quietHours: QuietHoursSchedule(isEnabled: false),
                suppressSpeechDuringActiveCalls: true,
                deduplicationWindowSeconds: 0
            ),
            notificationService: notifications,
            speechOutput: speech,
            audioMonitor: audio
        )
        let historyStore = BatteryHistoryStore(fileURL: tempHistoryURL, maxEntries: 100)
        let automationController = AutomationController(historyStore: historyStore)

        let store = AppStateStore(
            bluetoothManager: btManager,
            deviceMonitor: monitor,
            connectionAnnouncer: announcer,
            automationController: automationController,
            speechOutput: speech,
            logger: logger,
            appearanceStore: AppearancePreferencesStore(defaults: defaults),
            announcementStore: AnnouncementPreferencesStore(defaults: defaults),
            automationStore: AutomationPreferencesStore(defaults: defaults),
            eqProfileStore: EqualizerProfileStore(defaults: defaults),
            touchBackupStore: TouchControlProfileStore(defaults: defaults)
        )

        store.startObserving()
        try await btManager.connect(to: buds)

        // Feed live EXTENDED_STATUS_UPDATED (57 bytes) + DEBUG_BUILD_INFO
        var extPayload = Data(repeating: 0, count: 57)
        extPayload[0] = 2      // revision
        extPayload[2] = 84     // Left 84%
        extPayload[3] = 88     // Right 88%
        extPayload[4] = 1      // coupled
        extPayload[6] = 0x11   // L wearing, R wearing
        extPayload[7] = 65     // Case 65%
        extPayload[9] = 0x01   // EQ Bass Boost
        extPayload[10] = 0x80  // touchpad unlocked (bit 7 = 1)
        extPayload[11] = 0x23  // touch-and-hold L=2 (noiseControl), R=3 (volume)
        extPayload[12] = 0x01  // ANC active
        extPayload[21] = 0x99  // L/R noise cycle masks (ANC + Ambient)
        extPayload[42] = 0x00  // not charging

        let extFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.extendedStatusUpdated.rawValue,
                type: .response,
                payload: extPayload
            )
        )
        let fwFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.debugBuildInfo.rawValue,
                type: .response,
                payload: Data("R630XXU0AZG2".utf8)
            )
        )
        await transport.simulateIncomingData(extFrame + fwFrame)
        try await Task.sleep(for: .milliseconds(80))

        #expect(store.deviceState.connectionState.isConnected)
        #expect(store.deviceState.battery.leftPercent == .known(84))
        #expect(store.deviceState.battery.rightPercent == .known(88))
        #expect(store.deviceState.firmwareVersion == .known("R630XXU0AZG2"))
        #expect(store.deviceState.touchControls.hasReadExistingSettings)

        // Issue real control commands across Noise Control, EQ, Touch Backup, and Find My
        store.setNoiseControlMode(.ambient)
        store.saveCustomEQProfile(name: "  Studio\u{001B}[31m Mix  ", bands: [2, 1, 0, 0, 1, 2, 1, 0, -1])
        store.saveTouchControlBackup()
        store.startFindMyEarbuds(target: .left)
        try await Task.sleep(for: .milliseconds(80))

        #expect(store.savedEQProfiles.first?.name == "Studio Mix")
        #expect(store.savedTouchBackup != nil)
        #expect(store.deviceState.findMy.isRinging)
        #expect(store.deviceState.findMy.activeTarget == .left)

        store.stopFindMyEarbuds()
        store.refreshDiagnosticsReport()
        try await Task.sleep(for: .milliseconds(60))

        #expect(!store.deviceState.findMy.isRinging)
        #expect(store.diagnosticsReport.contains("=== BudsBar Redacted Diagnostics Report ==="))
        #expect(!store.diagnosticsReport.contains("AA:BB:CC:DD:EE:FF"))

        // Disconnect resets all hardware telemetry to .unknown and records session history
        await btManager.disconnect()
        try await Task.sleep(for: .milliseconds(80))

        #expect(!store.deviceState.connectionState.isConnected)
        #expect(store.deviceState.battery == .unknown)
        #expect(store.deviceState.firmwareVersion == .unknown)
        #expect(store.historySummary.totalRecords >= 2)

        store.deleteAllHistory()
        try await Task.sleep(for: .milliseconds(40))
        #expect(store.historySummary.totalRecords == 0)

        await store.shutdown()
    }

    @Test("SPPMessageParser sustains 10,000 framed packets with interleaved CRC errors under strict latency budget")
    func protocolParserHighThroughputStress() throws {
        let validPayload = Data([2, 85, 90, 1, 0, 0x11, 70, 0x00])
        let validFrame = try SPPMessageEncoder.encode(
            SPPMessage(
                messageId: SamsungMessageID.statusUpdated.rawValue,
                type: .response,
                payload: validPayload
            )
        )
        var corruptFrame = validFrame
        corruptFrame[corruptFrame.count - 2] ^= 0xFF

        let targetCount = 10_000
        var parser = SPPMessageParser()
        var decodedCount = 0
        var crcErrorCount = 0

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            // Feed in realistic 20-frame batches plus periodic corrupted frames and fragmented boundaries
            let batchFrames = 20
            var batch = Data()
            batch.reserveCapacity(validFrame.count * batchFrames + corruptFrame.count)
            for _ in 0..<batchFrames {
                batch.append(validFrame)
            }

            let iterations = targetCount / batchFrames
            for idx in 0..<iterations {
                // Split every 10th batch mid-frame to exercise partial reassembly at high speed
                if idx % 10 == 0 {
                    let splitPoint = batch.count / 2
                    let r1 = parser.append(Data(batch.prefix(splitPoint)))
                    let r2 = parser.append(Data(batch.suffix(batch.count - splitPoint)))
                    decodedCount += r1.messages.count + r2.messages.count
                    crcErrorCount += r1.errors.count + r2.errors.count
                } else {
                    let r = parser.append(batch)
                    decodedCount += r.messages.count
                    crcErrorCount += r.errors.count
                }

                if idx % 50 == 0 {
                    let bad = parser.append(corruptFrame)
                    decodedCount += bad.messages.count
                    crcErrorCount += bad.errors.count
                }
            }
        }

        #expect(decodedCount == targetCount)
        #expect(crcErrorCount >= 10)
        #expect(parser.bufferedByteCount == 0)
        #expect(elapsed < .seconds(2))
    }

    @Test("DiagnosticsLogger handles 200 concurrent tasks with strict ring-buffer cap and 100% redaction")
    func diagnosticsLoggerConcurrencyStress() async {
        let cap = 50
        let logger = DiagnosticsLogger(maxEntries: cap)

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<200 {
                group.addTask {
                    await logger.log(
                        .info,
                        category: "Stress",
                        "Task \(i) device AA:BB:CC:DD:EE:\(String(format: "%02X", i % 256)) path /Users/tester\(i)/BudsBar \u{001B}[31mRAW\u{001B}[0m"
                    )
                }
            }
        }

        let entries = await logger.snapshot()
        #expect(entries.count == cap)
        for entry in entries {
            #expect(!entry.message.contains("AA:BB:CC:DD:EE:"))
            #expect(!entry.message.contains("/Users/tester"))
            #expect(!entry.message.contains("\u{001B}"))
            #expect(entry.message.contains("[REDACTED-MAC]"))
            #expect(entry.message.contains("/Users/[REDACTED-USER]"))
        }
    }

    @Test("BatteryHistoryStore enforces strict record cap, bounded disk footprint, and clean deletion under high volume")
    func batteryHistoryStoreVolumeAndFootprintBenchmark() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("budsbar-perf-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let cap = 50
        let store = BatteryHistoryStore(fileURL: tempURL, maxEntries: cap)
        let baseDate = Date(timeIntervalSince1970: 1_796_200_000)

        for i in 0..<250 {
            let timestamp = baseDate.addingTimeInterval(Double(i * 60))
            let event: BatteryHistoryEventKind = (i % 25 == 0) ? .lowBattery : .batterySnapshot
            let leftPct = 100 - (i % 90)
            let rightPct = 100 - ((i + 5) % 90)
            let entry = BatteryHistoryRecord(
                timestamp: timestamp,
                event: event,
                leftBatteryPercent: leftPct,
                rightBatteryPercent: rightPct,
                caseBatteryPercent: 80,
                firmwareVersion: "R630XXU0AZG2"
            )
            await store.record(entry)
        }

        let retained = await store.loadAll()
        #expect(retained.count == cap)

        let diskData = try Data(contentsOf: tempURL)
        #expect(diskData.count < 32_768)
        let rawText = String(data: diskData, encoding: .utf8) ?? ""
        #expect(!rawText.contains("address"))

        await store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
    }
}

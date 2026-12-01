import Foundation
import Testing
@testable import BudsBar

@Suite("BudsBar Phase 11 Security Hardening & Diagnostics Tests")
struct SecurityAndDiagnosticsTests {
    @Test("LogRedactor scrubs MACs, user paths, serials, control chars, and truncates long lines")
    func logRedactorSanitizesSensitiveAndUnsafeText() {
        let raw = "Connect AA:BB:CC:DD:EE:FF & 11-22-33-44-55-66 at /Users/alice/Library/BudsBar serial=RFA12345678 \u{001B}[31mALERT\u{001B}[0m\u{0007}"
        let sanitized = LogRedactor.sanitize(raw)

        #expect(!sanitized.contains("AA:BB:CC:DD:EE:FF"))
        #expect(!sanitized.contains("11-22-33-44-55-66"))
        #expect(!sanitized.contains("/Users/alice"))
        #expect(!sanitized.contains("RFA12345678"))
        #expect(!sanitized.contains("\u{001B}"))
        #expect(!sanitized.contains("\u{0007}"))
        #expect(sanitized.contains("[REDACTED-MAC]"))
        #expect(sanitized.contains("/Users/[REDACTED-USER]"))
        #expect(sanitized.contains("serial=[REDACTED-SERIAL]"))
        #expect(sanitized.contains("ALERT"))

        let oversized = String(repeating: "A", count: 1500)
        let truncated = LogRedactor.sanitize(oversized)
        #expect(truncated.count <= LogRedactor.maximumLineLength)
        #expect(truncated.hasSuffix("…[TRUNCATED]"))
    }

    @Test("SecurityGuard enforces incoming RFCOMM chunk cap, label sanitization, and FOTA read-only invariant")
    func securityGuardEnforcesBoundsAndReadOnlySafety() {
        #expect(!SecurityGuard.isValidIncomingChunkLength(0))
        #expect(!SecurityGuard.isValidIncomingChunkLength(-1))
        #expect(SecurityGuard.isValidIncomingChunkLength(1))
        #expect(SecurityGuard.isValidIncomingChunkLength(SPPFramingConstants.maximumReceiveBufferBytes))
        #expect(!SecurityGuard.isValidIncomingChunkLength(SPPFramingConstants.maximumReceiveBufferBytes + 1))

        let dirtyLabel = "  \u{001B}[32mStudio\nVocal\tEQ\u{0000}  "
        let cleaned = SecurityGuard.sanitizeUserLabel(dirtyLabel)
        #expect(cleaned == "Studio Vocal EQ")

        let longLabel = SecurityGuard.sanitizeUserLabel(String(repeating: "X", count: 120))
        #expect(longLabel.count == SecurityGuard.maximumUserLabelLength)

        #expect(SecurityGuard.isFirmwareFlashingBlocked())
    }

    @Test("DeviceMonitor records ProtocolSecurityMetrics for valid, CRC-corrupt, malformed, and overflow inputs")
    func deviceMonitorTracksSecurityMetricsUnderHostileTraffic() async throws {
        let transport = MockBluetoothTransport()
        let buds = DiscoveredBluetoothDevice(
            name: "Galaxy Buds3 Pro",
            address: "AA:BB:CC:DD:EE:FF",
            model: .galaxyBuds3Pro,
            isConnected: false
        )
        let discovery = MockDeviceDiscovery(status: .authorized, devices: [buds])
        let logger = DiagnosticsLogger(maxEntries: 100)
        let fastPolicy = ConnectionPolicy(
            attemptTimeout: .milliseconds(80),
            maxRetryAttempts: 0,
            retryBaseDelay: .milliseconds(10)
        )
        let manager = BluetoothManager(
            discovery: discovery,
            transport: transport,
            logger: logger,
            connectionPolicy: fastPolicy
        )
        let monitor = DeviceMonitor(
            bluetoothManager: manager,
            logger: logger,
            commandTimeout: .milliseconds(80)
        )

        await monitor.start()
        try await manager.connect(to: buds)

        // 1. Valid STATUS_UPDATED frame (9 bytes payload).
        let validPayload = Data([0x00, 88, 92, 0x11, 75, 0x00, 0x00, 0x00, 0x00])
        let validFrame = try SPPMessageEncoder.encode(
            SPPMessage(messageId: SamsungMessageID.statusUpdated.rawValue, type: .response, payload: validPayload)
        )
        await transport.simulateIncomingData(validFrame)

        // 2. Corrupted CRC frame.
        var badCRCFrame = validFrame
        badCRCFrame[badCRCFrame.count - 2] ^= 0xFF
        await transport.simulateIncomingData(badCRCFrame)

        // 3. Malformed STATUS_UPDATED payload (too short: 2 bytes).
        let shortStatusFrame = try SPPMessageEncoder.encode(
            SPPMessage(messageId: SamsungMessageID.statusUpdated.rawValue, type: .response, payload: Data([0x00, 0x01]))
        )
        await transport.simulateIncomingData(shortStatusFrame)

        // 4. Oversized >16 KiB flood chunk.
        let flood = Data(repeating: 0xFD, count: SPPFramingConstants.maximumReceiveBufferBytes + 64)
        await transport.simulateIncomingData(flood)

        try await Task.sleep(for: .milliseconds(80))

        let metrics = await monitor.snapshotSecurityMetrics()
        #expect(metrics.framesReceived >= 2)
        #expect(metrics.crcErrors >= 1)
        #expect(metrics.malformedPayloads >= 1)
        #expect(metrics.bufferOverflows >= 1)
        #expect(metrics.totalRejectedInputs >= 3)

        await monitor.stop()
        await manager.stop()
    }

    @Test("DiagnosticsReportBuilder generates a complete, strictly redacted support report")
    func diagnosticsReportBuilderRedactsEverything() {
        let env = DiagnosticsReportBuilder.EnvironmentSnapshot(
            appVersion: "0.11.0-dev",
            osVersion: "Version 27.2.1",
            architecture: "arm64",
            isAppBundle: false
        )
        let metrics = ProtocolSecurityMetrics(
            framesReceived: 42,
            crcErrors: 1,
            framingErrors: 2,
            bufferOverflows: 0,
            malformedPayloads: 1,
            blockedOutgoingCommands: 3
        )
        let report = DiagnosticsReportBuilder.buildReport(
            environment: env,
            deviceState: .initial,
            securityMetrics: metrics,
            historyEnabled: true,
            historyRecordCount: 12,
            redactedLogText: "2026-12-01T10:00:00Z [INFO] [BT] Connected AA:BB:CC:DD:EE:FF from /Users/secretuser/BudsBar"
        )

        #expect(report.contains("=== BudsBar Redacted Diagnostics Report ==="))
        #expect(report.contains("Firmware Flashing (FOTA): Blocked (Read-Only)"))
        #expect(report.contains("Network Telemetry: Disabled (Zero Network Calls)"))
        #expect(report.contains("Valid SPP Frames Received: 42"))
        #expect(report.contains("Blocked Outgoing Commands: 3"))
        #expect(!report.contains("AA:BB:CC:DD:EE:FF"))
        #expect(!report.contains("/Users/secretuser"))
        #expect(report.contains("[REDACTED-MAC]"))
        #expect(report.contains("/Users/[REDACTED-USER]"))
    }
}

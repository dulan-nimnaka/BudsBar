import Foundation

/// Live protocol and security counters recorded by `DeviceMonitor` (`REQ-012`, `REQ-014`).
public struct ProtocolSecurityMetrics: Sendable, Equatable {
    public var framesReceived: Int
    public var crcErrors: Int
    public var framingErrors: Int
    public var bufferOverflows: Int
    public var malformedPayloads: Int
    public var blockedOutgoingCommands: Int

    public init(
        framesReceived: Int = 0,
        crcErrors: Int = 0,
        framingErrors: Int = 0,
        bufferOverflows: Int = 0,
        malformedPayloads: Int = 0,
        blockedOutgoingCommands: Int = 0
    ) {
        self.framesReceived = max(0, framesReceived)
        self.crcErrors = max(0, crcErrors)
        self.framingErrors = max(0, framingErrors)
        self.bufferOverflows = max(0, bufferOverflows)
        self.malformedPayloads = max(0, malformedPayloads)
        self.blockedOutgoingCommands = max(0, blockedOutgoingCommands)
    }

    public static let zero = ProtocolSecurityMetrics()

    public var totalRejectedInputs: Int {
        crcErrors + framingErrors + bufferOverflows + malformedPayloads
    }
}

/// Builds a structured, redacted, copy-ready troubleshooting report for Section 9 (`Diagnostics`).
public enum DiagnosticsReportBuilder: Sendable {
    public struct EnvironmentSnapshot: Sendable, Equatable {
        public let appVersion: String
        public let osVersion: String
        public let architecture: String
        public let isAppBundle: Bool

        public init(
            appVersion: String,
            osVersion: String,
            architecture: String,
            isAppBundle: Bool
        ) {
            self.appVersion = appVersion
            self.osVersion = osVersion
            self.architecture = architecture
            self.isAppBundle = isAppBundle
        }

        public static func current(bundle: Bundle = .main) -> EnvironmentSnapshot {
            let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.11.0-dev"
            let os = ProcessInfo.processInfo.operatingSystemVersionString
            #if arch(arm64)
            let arch = "arm64"
            #elseif arch(x86_64)
            let arch = "x86_64"
            #else
            let arch = "unknown"
            #endif
            let isBundle = bundle.bundleURL.pathExtension.lowercased() == "app"
            return EnvironmentSnapshot(
                appVersion: version,
                osVersion: os,
                architecture: arch,
                isAppBundle: isBundle
            )
        }
    }

    public static func buildReport(
        environment: EnvironmentSnapshot = .current(),
        deviceState: DeviceState,
        capabilities: Buds3ProCapabilities = .buds3ProDefault,
        securityMetrics: ProtocolSecurityMetrics,
        historyEnabled: Bool,
        historyRecordCount: Int,
        redactedLogText: String,
        generatedAt: Date = Date()
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let lines: [String] = [
            "=== BudsBar Redacted Diagnostics Report ===",
            "Generated: \(formatter.string(from: generatedAt))",
            "App Version: \(environment.appVersion) (\(environment.architecture), \(environment.isAppBundle ? ".app bundle" : "unbundled CLI"))",
            "macOS: \(environment.osVersion)",
            "",
            "--- Device & Safety Posture ---",
            "Target Model: \(deviceState.model.rawValue)",
            "Connection State: \(deviceState.connectionState.displayLabel)",
            "Firmware (Read-Only): \(deviceState.firmwareVersion.value ?? "Unknown")",
            "Firmware Flashing (FOTA): \(capabilities.firmwareFlashingEnabled ? "ENABLED" : "Blocked (Read-Only)")",
            "Network Telemetry: Disabled (Zero Network Calls)",
            "Local History: \(historyEnabled ? "Enabled" : "Disabled") (\(historyRecordCount) records, MACs omitted)",
            "Log Redaction: Active (MAC addresses, /Users paths, serials, control chars)",
            "",
            "--- Protocol & Security Counters ---",
            "Valid SPP Frames Received: \(securityMetrics.framesReceived)",
            "CRC-16 Mismatches Rejected: \(securityMetrics.crcErrors)",
            "Framing Errors Rejected: \(securityMetrics.framingErrors)",
            "Receive Buffer Overflows (>16 KiB): \(securityMetrics.bufferOverflows)",
            "Malformed Payloads Ignored: \(securityMetrics.malformedPayloads)",
            "Blocked Outgoing Commands: \(securityMetrics.blockedOutgoingCommands)",
            "",
            "--- Bounded Redacted Logs ---"
        ]

        let logLines: [String] = redactedLogText.isEmpty
            ? ["(No diagnostic log entries recorded yet.)"]
            : redactedLogText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        return (lines + logLines).map { LogRedactor.sanitize($0) }.joined(separator: "\n")
    }
}

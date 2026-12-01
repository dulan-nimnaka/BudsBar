import Foundation

/// Configurable quiet-hours window supporting both same-day and overnight spans (e.g., 22:00 to 07:00).
public struct QuietHoursSchedule: Sendable, Equatable, Codable {
    public let isEnabled: Bool
    public let startHour: Int
    public let startMinute: Int
    public let endHour: Int
    public let endMinute: Int

    public init(
        isEnabled: Bool = false,
        startHour: Int = 22,
        startMinute: Int = 0,
        endHour: Int = 7,
        endMinute: Int = 0
    ) {
        self.isEnabled = isEnabled
        self.startHour = min(max(startHour, 0), 23)
        self.startMinute = min(max(startMinute, 0), 59)
        self.endHour = min(max(endHour, 0), 23)
        self.endMinute = min(max(endMinute, 0), 59)
    }

    public func isQuiet(at date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return false }

        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else {
            return false
        }

        let currentMinutes = hour * 60 + minute
        let startMinutes = startHour * 60 + startMinute
        let endMinutes = endHour * 60 + endMinute

        if startMinutes == endMinutes {
            return true
        }
        if startMinutes < endMinutes {
            return currentMinutes >= startMinutes && currentMinutes < endMinutes
        } else {
            // Overnight window (e.g., 22:00 -> 07:00)
            return currentMinutes >= startMinutes || currentMinutes < endMinutes
        }
    }
}

/// System speech voice descriptor safe to pass across actor boundaries.
public struct VoiceOption: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let language: String

    public init(id: String, name: String, language: String) {
        self.id = id
        self.name = name
        self.language = language
    }
}

/// Persisted notification and spoken announcement preferences (`REQ-010`).
public struct AnnouncementPreferences: Sendable, Equatable, Codable {
    public static let defaultConnectTemplate = "{device} connected. {battery}"
    public static let defaultDisconnectTemplate = "{device} disconnected."
    public static let defaultLowBatteryTemplate = "{device} battery is low ({battery})."

    public let notificationsEnabled: Bool
    public let spokenAnnouncementsEnabled: Bool
    public let announceDisconnection: Bool
    public let announceBatteryOnConnect: Bool
    public let playSoundOnConnect: Bool
    public let voiceIdentifier: String?
    public let speechVolume: Double
    public let connectTemplate: String
    public let disconnectTemplate: String
    public let lowBatteryWarningsEnabled: Bool
    public let lowBatteryThresholdPercent: Int
    public let quietHours: QuietHoursSchedule
    public let suppressSpeechDuringActiveCalls: Bool
    public let deduplicationWindowSeconds: TimeInterval

    public init(
        notificationsEnabled: Bool = true,
        spokenAnnouncementsEnabled: Bool = true,
        announceDisconnection: Bool = false,
        announceBatteryOnConnect: Bool = true,
        playSoundOnConnect: Bool = true,
        voiceIdentifier: String? = nil,
        speechVolume: Double = 0.85,
        connectTemplate: String = AnnouncementPreferences.defaultConnectTemplate,
        disconnectTemplate: String = AnnouncementPreferences.defaultDisconnectTemplate,
        lowBatteryWarningsEnabled: Bool = true,
        lowBatteryThresholdPercent: Int = 20,
        quietHours: QuietHoursSchedule = QuietHoursSchedule(),
        suppressSpeechDuringActiveCalls: Bool = true,
        deduplicationWindowSeconds: TimeInterval = 5.0
    ) {
        self.notificationsEnabled = notificationsEnabled
        self.spokenAnnouncementsEnabled = spokenAnnouncementsEnabled
        self.announceDisconnection = announceDisconnection
        self.announceBatteryOnConnect = announceBatteryOnConnect
        self.playSoundOnConnect = playSoundOnConnect
        self.voiceIdentifier = voiceIdentifier
        self.speechVolume = min(max(speechVolume, 0.0), 1.0)
        self.connectTemplate = connectTemplate
        self.disconnectTemplate = disconnectTemplate
        self.lowBatteryWarningsEnabled = lowBatteryWarningsEnabled
        self.lowBatteryThresholdPercent = min(max(lowBatteryThresholdPercent, 5), 50)
        self.quietHours = quietHours
        self.suppressSpeechDuringActiveCalls = suppressSpeechDuringActiveCalls
        self.deduplicationWindowSeconds = max(0.0, deduplicationWindowSeconds)
    }

    public static let `default` = AnnouncementPreferences()
}

/// Pure template renderer for connection, disconnection, and low-battery announcements.
/// Never fabricates `0%` when battery telemetry is `.unknown`.
public enum AnnouncementTemplateRenderer: Sendable {
    public static func render(
        template: String,
        deviceName: String,
        battery: BatteryTelemetry,
        includeBatterySummary: Bool = true
    ) -> String {
        let batterySummary = includeBatterySummary ? formatBatterySummary(battery) : ""
        let leftText = battery.leftPercent.value.map { "\($0)%" } ?? "unknown"
        let rightText = battery.rightPercent.value.map { "\($0)%" } ?? "unknown"
        let caseText = battery.casePercent.value.map { "\($0)%" } ?? "unknown"

        let replaced = template
            .replacingOccurrences(of: "{device}", with: deviceName)
            .replacingOccurrences(of: "{battery}", with: batterySummary)
            .replacingOccurrences(of: "{leftBattery}", with: leftText)
            .replacingOccurrences(of: "{rightBattery}", with: rightText)
            .replacingOccurrences(of: "{caseBattery}", with: caseText)

        return normalizeWhitespace(replaced)
    }

    public static func formatBatterySummary(_ battery: BatteryTelemetry) -> String {
        var parts: [String] = []
        if let left = battery.leftPercent.value {
            parts.append("Left \(left)%")
        }
        if let right = battery.rightPercent.value {
            parts.append("Right \(right)%")
        }
        if let casePct = battery.casePercent.value {
            parts.append("Case \(casePct)%")
        }
        guard !parts.isEmpty else { return "" }
        return "Battery: \(parts.joined(separator: ", "))."
    }

    private static func normalizeWhitespace(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: "..", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

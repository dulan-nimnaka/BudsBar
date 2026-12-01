import Foundation

/// Actor coordinating connection, disconnection, and low-battery announcements (`REQ-010`).
/// Enforces quiet hours, active-call speech suppression, and time-window deduplication.
public actor ConnectionAnnouncer {
    private enum EventKind: Hashable {
        case connected
        case disconnected
        case lowBatteryLeft
        case lowBatteryRight
    }

    private let notificationService: any NotificationDeliveryProtocol
    private let speechOutput: any SpeechOutputProtocol
    private let audioMonitor: any AudioActivityMonitorProtocol
    private let logger: DiagnosticsLogger?
    private let nowProvider: @Sendable () -> Date

    private var preferences: AnnouncementPreferences
    private var previousConnected: Bool = false
    private var lastEventTimestamps: [EventKind: Date] = [:]
    private var warnedLowLeft: Bool = false
    private var warnedLowRight: Bool = false

    public init(
        preferences: AnnouncementPreferences = .default,
        notificationService: any NotificationDeliveryProtocol = MacOSNotificationService(),
        speechOutput: any SpeechOutputProtocol = AVFoundationSpeechAnnouncer(),
        audioMonitor: any AudioActivityMonitorProtocol = CoreAudioDeviceMonitor(),
        logger: DiagnosticsLogger? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.preferences = preferences
        self.notificationService = notificationService
        self.speechOutput = speechOutput
        self.audioMonitor = audioMonitor
        self.logger = logger
        self.nowProvider = nowProvider
    }

    public func updatePreferences(_ newPreferences: AnnouncementPreferences) {
        preferences = newPreferences
    }

    public func currentPreferences() -> AnnouncementPreferences {
        preferences
    }

    public func requestNotificationAuthorization() async -> Bool {
        await notificationService.requestAuthorization()
    }

    /// Processes a new `DeviceState` snapshot and triggers deduplicated connect, disconnect,
    /// or low-battery announcements when appropriate.
    public func handleStateChange(_ state: DeviceState) async {
        let now = nowProvider()
        let isConnected = state.connectionState.isConnected
        let deviceName = state.deviceName.value ?? state.model.displayName

        if isConnected && !previousConnected {
            previousConnected = true
            warnedLowLeft = false
            warnedLowRight = false
            await announceConnected(deviceName: deviceName, battery: state.battery, at: now)
        } else if !isConnected && previousConnected {
            previousConnected = false
            warnedLowLeft = false
            warnedLowRight = false
            await announceDisconnected(deviceName: deviceName, at: now)
        }

        if isConnected {
            await evaluateLowBattery(deviceName: deviceName, battery: state.battery, at: now)
        }
    }

    /// Triggers an immediate test announcement honoring the user's current preferences.
    public func triggerTestAnnouncement(for state: DeviceState) async {
        let deviceName = state.deviceName.value ?? "Galaxy Buds3 Pro"
        let message = AnnouncementTemplateRenderer.render(
            template: preferences.connectTemplate,
            deviceName: deviceName,
            battery: state.battery,
            includeBatterySummary: preferences.announceBatteryOnConnect
        )
        if preferences.notificationsEnabled {
            await notificationService.deliver(
                title: "BudsBar Test",
                body: message,
                playSound: preferences.playSoundOnConnect
            )
        }
        if preferences.spokenAnnouncementsEnabled {
            await speechOutput.speak(
                message,
                voiceIdentifier: preferences.voiceIdentifier,
                volume: preferences.speechVolume
            )
        }
    }

    private func announceConnected(deviceName: String, battery: BatteryTelemetry, at now: Date) async {
        guard !isDuplicate(.connected, at: now) else { return }
        lastEventTimestamps[.connected] = now

        guard !preferences.quietHours.isQuiet(at: now) else {
            await logger?.log(.debug, category: "Announcer", "Suppressed connect announcement during quiet hours")
            return
        }

        let body = AnnouncementTemplateRenderer.render(
            template: preferences.connectTemplate,
            deviceName: deviceName,
            battery: battery,
            includeBatterySummary: preferences.announceBatteryOnConnect
        )

        if preferences.notificationsEnabled {
            await notificationService.deliver(
                title: "\(deviceName) Connected",
                body: body,
                playSound: preferences.playSoundOnConnect
            )
        }

        await speakIfAllowed(body)
    }

    private func announceDisconnected(deviceName: String, at now: Date) async {
        guard !isDuplicate(.disconnected, at: now) else { return }
        lastEventTimestamps[.disconnected] = now

        guard !preferences.quietHours.isQuiet(at: now) else {
            await logger?.log(.debug, category: "Announcer", "Suppressed disconnect announcement during quiet hours")
            return
        }

        let body = AnnouncementTemplateRenderer.render(
            template: preferences.disconnectTemplate,
            deviceName: deviceName,
            battery: .unknown,
            includeBatterySummary: false
        )

        if preferences.notificationsEnabled {
            await notificationService.deliver(
                title: "\(deviceName) Disconnected",
                body: body,
                playSound: false
            )
        }

        if preferences.announceDisconnection {
            await speakIfAllowed(body)
        }
    }

    private func evaluateLowBattery(deviceName: String, battery: BatteryTelemetry, at now: Date) async {
        guard preferences.lowBatteryWarningsEnabled else { return }
        let threshold = preferences.lowBatteryThresholdPercent

        if let left = battery.leftPercent.value {
            if left <= threshold, !warnedLowLeft, battery.isLeftCharging != .known(true) {
                warnedLowLeft = true
                await announceLowBattery(
                    kind: .lowBatteryLeft,
                    title: "\(deviceName) — Left Earbud Low",
                    body: "Left earbud battery is at \(left)%.",
                    at: now
                )
            } else if left > threshold + 5 {
                warnedLowLeft = false
            }
        }

        if let right = battery.rightPercent.value {
            if right <= threshold, !warnedLowRight, battery.isRightCharging != .known(true) {
                warnedLowRight = true
                await announceLowBattery(
                    kind: .lowBatteryRight,
                    title: "\(deviceName) — Right Earbud Low",
                    body: "Right earbud battery is at \(right)%.",
                    at: now
                )
            } else if right > threshold + 5 {
                warnedLowRight = false
            }
        }
    }

    private func announceLowBattery(kind: EventKind, title: String, body: String, at now: Date) async {
        guard !isDuplicate(kind, at: now) else { return }
        lastEventTimestamps[kind] = now

        guard !preferences.quietHours.isQuiet(at: now) else { return }

        if preferences.notificationsEnabled {
            await notificationService.deliver(title: title, body: body, playSound: true)
        }
        await speakIfAllowed(body)
    }

    private func speakIfAllowed(_ text: String) async {
        guard preferences.spokenAnnouncementsEnabled else { return }
        if preferences.suppressSpeechDuringActiveCalls,
           await audioMonitor.isVoiceCallOrMicrophoneActive() {
            await logger?.log(.debug, category: "Announcer", "Suppressed spoken announcement during active call/microphone session")
            return
        }
        await speechOutput.speak(
            text,
            voiceIdentifier: preferences.voiceIdentifier,
            volume: preferences.speechVolume
        )
    }

    private func isDuplicate(_ kind: EventKind, at now: Date) -> Bool {
        guard let last = lastEventTimestamps[kind] else { return false }
        return now.timeIntervalSince(last) < preferences.deduplicationWindowSeconds
    }
}

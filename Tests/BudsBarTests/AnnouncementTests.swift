import Foundation
import Testing
@testable import BudsBar

actor MockNotificationDelivery: NotificationDeliveryProtocol {
    struct Delivered: Sendable, Equatable {
        let title: String
        let body: String
        let playSound: Bool
    }

    private(set) var items: [Delivered] = []

    func requestAuthorization() async -> Bool { true }

    func deliver(title: String, body: String, playSound: Bool) async {
        items.append(Delivered(title: title, body: body, playSound: playSound))
    }
}

actor MockSpeechOutput: SpeechOutputProtocol {
    struct Utterance: Sendable, Equatable {
        let text: String
        let voiceIdentifier: String?
        let volume: Double
    }

    private(set) var spoken: [Utterance] = []

    nonisolated func availableVoices() -> [VoiceOption] {
        [VoiceOption(id: "com.apple.voice.test", name: "Test Voice", language: "en-US")]
    }

    func speak(_ text: String, voiceIdentifier: String?, volume: Double) async {
        spoken.append(Utterance(text: text, voiceIdentifier: voiceIdentifier, volume: volume))
    }

    func stopSpeaking() async {}
}

actor MockAudioActivityMonitor: AudioActivityMonitorProtocol {
    var active: Bool = false

    func setActive(_ value: Bool) {
        active = value
    }

    func isVoiceCallOrMicrophoneActive() async -> Bool {
        active
    }
}

@Suite("BudsBar Phase 9 Connection Announcer & Notifications Tests")
struct AnnouncementTests {
    @Test("Template renderer includes known battery levels and never fabricates 0% when unknown")
    func templateRendererHonesty() {
        let unknownRendered = AnnouncementTemplateRenderer.render(
            template: AnnouncementPreferences.defaultConnectTemplate,
            deviceName: "Galaxy Buds3 Pro",
            battery: .unknown
        )
        #expect(unknownRendered == "Galaxy Buds3 Pro connected.")
        #expect(!unknownRendered.contains("0%"))

        let knownBattery = BatteryTelemetry(
            leftPercent: .known(80),
            rightPercent: .known(85),
            casePercent: .known(60)
        )
        let knownRendered = AnnouncementTemplateRenderer.render(
            template: AnnouncementPreferences.defaultConnectTemplate,
            deviceName: "Galaxy Buds3 Pro",
            battery: knownBattery
        )
        #expect(knownRendered == "Galaxy Buds3 Pro connected. Battery: Left 80%, Right 85%, Case 60%.")
    }

    @Test("QuietHoursSchedule handles both overnight and same-day windows accurately")
    func quietHoursOvernightAndSameDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func makeDate(hour: Int, minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: hour, minute: minute))!
        }

        let overnight = QuietHoursSchedule(isEnabled: true, startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        #expect(overnight.isQuiet(at: makeDate(hour: 23, minute: 30), calendar: calendar))
        #expect(overnight.isQuiet(at: makeDate(hour: 6, minute: 59), calendar: calendar))
        #expect(!overnight.isQuiet(at: makeDate(hour: 7, minute: 0), calendar: calendar))
        #expect(!overnight.isQuiet(at: makeDate(hour: 14, minute: 0), calendar: calendar))

        let disabled = QuietHoursSchedule(isEnabled: false, startHour: 0, startMinute: 0, endHour: 23, endMinute: 59)
        #expect(!disabled.isQuiet(at: makeDate(hour: 12, minute: 0), calendar: calendar))
    }

    @Test("AnnouncementPreferencesStore persists and resets preferences cleanly")
    func announcementPreferencesPersistence() {
        let suiteName = "com.budsbar.tests.announcements.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AnnouncementPreferencesStore(defaults: defaults)
        #expect(store.load() == .default)

        let custom = AnnouncementPreferences(
            notificationsEnabled: true,
            spokenAnnouncementsEnabled: false,
            announceDisconnection: true,
            speechVolume: 0.5,
            lowBatteryThresholdPercent: 15,
            quietHours: QuietHoursSchedule(isEnabled: true, startHour: 23, startMinute: 0, endHour: 6, endMinute: 30)
        )
        store.save(custom)
        #expect(store.load() == custom)

        store.reset()
        #expect(store.load() == .default)
    }

    @Test("ConnectionAnnouncer delivers connect/disconnect, deduplicates bursts, suppresses speech during calls, and warns on low battery")
    func connectionAnnouncerFullBehavior() async {
        final class MutableClock: @unchecked Sendable {
            private let lock = NSLock()
            private var current: Date

            init(_ initial: Date) { self.current = initial }

            func now() -> Date {
                lock.lock()
                defer { lock.unlock() }
                return current
            }

            func advance(by seconds: TimeInterval) {
                lock.lock()
                current = current.addingTimeInterval(seconds)
                lock.unlock()
            }
        }

        let clock = MutableClock(Date(timeIntervalSince1970: 1_796_120_000))
        let notifications = MockNotificationDelivery()
        let speech = MockSpeechOutput()
        let audio = MockAudioActivityMonitor()

        let prefs = AnnouncementPreferences(
            notificationsEnabled: true,
            spokenAnnouncementsEnabled: true,
            announceDisconnection: true,
            announceBatteryOnConnect: true,
            lowBatteryWarningsEnabled: true,
            lowBatteryThresholdPercent: 20,
            quietHours: QuietHoursSchedule(isEnabled: false),
            suppressSpeechDuringActiveCalls: true,
            deduplicationWindowSeconds: 10
        )

        let announcer = ConnectionAnnouncer(
            preferences: prefs,
            notificationService: notifications,
            speechOutput: speech,
            audioMonitor: audio,
            nowProvider: { clock.now() }
        )

        let connectedState = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Galaxy Buds3 Pro"),
            connectionState: .connected(deviceName: "Galaxy Buds3 Pro"),
            battery: BatteryTelemetry(leftPercent: .known(85), rightPercent: .known(90))
        )

        // 1. First connect delivers notification + speech
        await announcer.handleStateChange(connectedState)
        #expect(await notifications.items.count == 1)
        #expect(await speech.spoken.count == 1)
        #expect(await speech.spoken.first?.text == "Galaxy Buds3 Pro connected. Battery: Left 85%, Right 90%.")

        // 2. Disconnect + immediate reconnect within 10s dedup window suppresses duplicate connect
        await announcer.handleStateChange(.initial)
        #expect(await notifications.items.count == 2)
        #expect(await speech.spoken.count == 2)

        clock.advance(by: 2)
        await announcer.handleStateChange(connectedState)
        #expect(await notifications.items.count == 2)
        #expect(await speech.spoken.count == 2)

        // 3. Low battery warning triggers once; active call suppresses spoken warning while keeping banner
        await audio.setActive(true)
        let lowBatteryState = DeviceState(
            model: .galaxyBuds3Pro,
            deviceName: .known("Galaxy Buds3 Pro"),
            connectionState: .connected(deviceName: "Galaxy Buds3 Pro"),
            battery: BatteryTelemetry(leftPercent: .known(15), rightPercent: .known(80))
        )
        await announcer.handleStateChange(lowBatteryState)
        #expect(await notifications.items.count == 3)
        #expect(await notifications.items.last?.title.contains("Left Earbud Low") == true)
        #expect(await speech.spoken.count == 2) // speech suppressed during active call

        // Repeated low-battery telemetry does not spam alerts
        clock.advance(by: 30)
        await announcer.handleStateChange(lowBatteryState)
        #expect(await notifications.items.count == 3)
    }

    @Test("MacOSNotificationService safely no-ops outside .app bundle without crashing")
    func notificationServiceBundleGuard() async {
        let service = MacOSNotificationService()
        let authorized = await service.requestAuthorization()
        #expect(!authorized)
        await service.deliver(title: "Test", body: "Safe outside bundle", playSound: false)
    }
}

import Foundation

/// Local persistence store for notification and spoken announcement preferences.
public final class AnnouncementPreferencesStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.budsbar.announcements.preferences"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> AnnouncementPreferences {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AnnouncementPreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(_ preferences: AnnouncementPreferences) {
        lock.lock()
        defer { lock.unlock() }
        if let encoded = try? JSONEncoder().encode(preferences) {
            defaults.set(encoded, forKey: storageKey)
        }
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: storageKey)
    }
}

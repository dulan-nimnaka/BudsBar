import Foundation

/// Local persistence store for BudsBar appearance and menu bar display preferences.
public final class AppearancePreferencesStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.budsbar.appearance.preferences"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> AppearancePreferences {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppearancePreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(_ preferences: AppearancePreferences) {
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

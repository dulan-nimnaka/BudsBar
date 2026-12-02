import Foundation

/// Local backup/restore store for Galaxy Buds3 Pro touch control settings (`REQ-007`).
public final class TouchControlProfileStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.budsbar.touchControls.backup"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func saveBackup(_ profile: SavedTouchControlProfile) {
        lock.lock()
        defer { lock.unlock() }
        if let encoded = try? JSONEncoder().encode(profile) {
            defaults.set(encoded, forKey: storageKey)
        }
    }

    public func loadBackup() -> SavedTouchControlProfile? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SavedTouchControlProfile.self, from: data) else {
            return nil
        }
        return decoded
    }

    public func clearBackup() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: storageKey)
    }
}

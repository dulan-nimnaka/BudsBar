import Foundation

/// Local persistence store for user-defined 9-band custom equalizer profiles.
/// Uses standard macOS `UserDefaults` (injectable for isolated automated tests).
public final class EqualizerProfileStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.budsbar.equalizer.customProfiles"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func loadProfiles() -> [CustomEqualizerProfile] {
        lock.lock()
        defer { lock.unlock() }

        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([CustomEqualizerProfile].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveProfile(_ profile: CustomEqualizerProfile) {
        lock.lock()
        defer { lock.unlock() }

        var profiles = loadUnlocked()
        if let existingIndex = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[existingIndex] = profile
        } else {
            profiles.append(profile)
        }
        persistUnlocked(profiles)
    }

    public func deleteProfile(id: UUID) {
        lock.lock()
        defer { lock.unlock() }

        var profiles = loadUnlocked()
        profiles.removeAll { $0.id == id }
        persistUnlocked(profiles)
    }

    public func resetAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: storageKey)
    }

    private func loadUnlocked() -> [CustomEqualizerProfile] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([CustomEqualizerProfile].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistUnlocked(_ profiles: [CustomEqualizerProfile]) {
        if let encoded = try? JSONEncoder().encode(profiles) {
            defaults.set(encoded, forKey: storageKey)
        }
    }
}

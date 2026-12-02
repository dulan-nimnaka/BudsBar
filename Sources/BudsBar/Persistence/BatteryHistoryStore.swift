import Foundation

/// Actor-isolated, bounded local JSON history store for optional battery and connection logs (`REQ-011`).
/// Default location: `~/Library/Application Support/BudsBar/history.json`.
/// Never records raw Bluetooth MAC addresses or serial numbers (`REQ-012`).
public actor BatteryHistoryStore {
    public static let hardMaximumEntries: Int = 1000

    private let fileURL: URL
    private let fileManager: FileManager
    private var maxEntries: Int
    private var cachedRecords: [BatteryHistoryRecord]?

    public init(
        fileURL: URL? = nil,
        maxEntries: Int = 500,
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        self.maxEntries = min(max(maxEntries, 1), Self.hardMaximumEntries)
        self.fileManager = fileManager
    }

    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent("BudsBar", isDirectory: true)
            .appendingPathComponent("history.json", isDirectory: false)
    }

    public func updateMaxEntries(_ limit: Int) {
        maxEntries = min(max(limit, 1), Self.hardMaximumEntries)
        var records = loadRecordsInternal()
        if records.count > maxEntries {
            records.removeFirst(records.count - maxEntries)
            cachedRecords = records
            persist(records)
        }
    }

    public func record(_ entry: BatteryHistoryRecord) {
        var records = loadRecordsInternal()
        records.append(entry)
        if records.count > maxEntries {
            records.removeFirst(records.count - maxEntries)
        }
        cachedRecords = records
        persist(records)
    }

    public func loadAll() -> [BatteryHistoryRecord] {
        loadRecordsInternal()
    }

    public func summary() -> BatteryHistorySummary {
        let records = loadRecordsInternal()
        guard !records.isEmpty else { return .empty }

        let lastConnect = records.last(where: { $0.event == .connected })?.timestamp
        let lastDuration = records.last(where: { $0.event == .disconnected })?.connectionDurationSeconds
        let lowBatteryCount = records.filter { $0.event == .lowBattery }.count
        let lastFirmware = records.last(where: { $0.firmwareVersion != nil })?.firmwareVersion

        return BatteryHistorySummary(
            totalRecords: records.count,
            lastConnectionDate: lastConnect,
            lastSessionDurationSeconds: lastDuration,
            lowBatteryEventCount: lowBatteryCount,
            lastFirmwareVersion: lastFirmware
        )
    }

    /// Permanently deletes all stored local history records from memory and disk (`REQ-011`).
    public func deleteAll() {
        cachedRecords = []
        if fileManager.fileExists(atPath: fileURL.path) {
            try? fileManager.removeItem(at: fileURL)
        }
    }

    private func loadRecordsInternal() -> [BatteryHistoryRecord] {
        if let cachedRecords {
            return cachedRecords
        }
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? makeDecoder().decode([BatteryHistoryRecord].self, from: data) else {
            cachedRecords = []
            return []
        }
        let bounded = decoded.count > maxEntries ? Array(decoded.suffix(maxEntries)) : decoded
        cachedRecords = bounded
        return bounded
    }

    private func persist(_ records: [BatteryHistoryRecord]) {
        let directory = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if let encoded = try? makeEncoder().encode(records) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

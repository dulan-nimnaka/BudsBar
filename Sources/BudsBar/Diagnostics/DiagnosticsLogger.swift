import Foundation
import OSLog

/// Actor-isolated, bounded diagnostics logger that automatically redacts
/// sensitive hardware identifiers (such as Bluetooth MAC addresses) before storage or export.
public actor DiagnosticsLogger {
    public enum Level: String, Sendable, Equatable {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    public struct Entry: Sendable, Equatable {
        public let timestamp: Date
        public let level: Level
        public let category: String
        public let message: String

        public init(timestamp: Date = Date(), level: Level, category: String, message: String) {
            self.timestamp = timestamp
            self.level = level
            self.category = category
            self.message = message
        }
    }

    public let maxEntries: Int
    private var entries: [Entry] = []
    private let osLogger: Logger

    public init(subsystem: String = "com.budsbar.macos.app", maxEntries: Int = 500) {
        self.maxEntries = max(1, maxEntries)
        self.osLogger = Logger(subsystem: subsystem, category: "Diagnostics")
    }

    public func log(_ level: Level, category: String, _ message: String) {
        let sanitized = Self.redactSensitiveIdentifiers(in: message)
        let entry = Entry(level: level, category: category, message: sanitized)

        if entries.count >= maxEntries {
            entries.removeFirst(entries.count - maxEntries + 1)
        }
        entries.append(entry)

        switch level {
        case .debug:
            osLogger.debug("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .info:
            osLogger.info("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .warning:
            osLogger.warning("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        case .error:
            osLogger.error("[\(category, privacy: .public)] \(sanitized, privacy: .public)")
        }
    }

    public func snapshot() -> [Entry] {
        entries
    }

    public func clear() {
        entries.removeAll(keepingCapacity: false)
    }

    public func exportRedactedReport() -> String {
        let formatter = ISO8601DateFormatter()
        return entries.map { entry in
            "\(formatter.string(from: entry.timestamp)) [\(entry.level.rawValue)] [\(entry.category)] \(entry.message)"
        }.joined(separator: "\n")
    }

    /// Redacts Bluetooth MAC addresses, macOS user home paths, labeled serial numbers,
    /// and ASCII control characters via `LogRedactor`.
    public nonisolated static func redactSensitiveIdentifiers(in text: String) -> String {
        LogRedactor.sanitize(text)
    }
}

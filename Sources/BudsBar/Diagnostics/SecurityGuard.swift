import Foundation

/// Security boundary helpers enforcing strict packet size limits, user input sanitization,
/// and read-only firmware safety invariants (`REQ-012`, `REQ-013`).
public enum SecurityGuard: Sendable {
    public static let maximumIncomingRFCOMMChunkBytes: Int = SPPFramingConstants.maximumReceiveBufferBytes
    public static let maximumUserLabelLength: Int = 80
    public static let maximumTemplateLength: Int = 240

    /// Validates an incoming RFCOMM delegate byte count before allocating `Data`.
    public static func isValidIncomingChunkLength(_ length: Int) -> Bool {
        length > 0 && length <= maximumIncomingRFCOMMChunkBytes
    }

    /// Sanitizes user-entered labels (such as custom EQ profile names), removing control characters and clamping length.
    public static func sanitizeUserLabel(_ raw: String, maxLength: Int = maximumUserLabelLength) -> String {
        let stripped = LogRedactor.stripControlCharacters(from: raw)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cap = max(1, maxLength)
        if stripped.count > cap {
            return String(stripped.prefix(cap))
        }
        return stripped
    }

    /// Confirms whether a `Buds3ProCapabilities` configuration satisfies the v1.0 read-only firmware invariant.
    public static func isFirmwareFlashingBlocked(capabilities: Buds3ProCapabilities = .buds3ProDefault) -> Bool {
        !capabilities.firmwareFlashingEnabled
    }
}

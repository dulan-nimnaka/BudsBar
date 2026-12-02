import Foundation

/// Pure Swift sanitizer & redactor for diagnostics logs and exported troubleshooting reports (`REQ-012`).
/// Scrubs Bluetooth MAC addresses, macOS user home directory names, labeled serial numbers,
/// and ASCII control / escape characters, while enforcing a strict maximum line length.
public enum LogRedactor: Sendable {
    public static let maximumLineLength: Int = 1024

    /// Applies full redaction, control-character stripping, and length bounding to a log message.
    public static func sanitize(_ text: String, maxLength: Int = maximumLineLength) -> String {
        let stripped = stripControlCharacters(from: text)
        let macRedacted = redactMACAddresses(in: stripped)
        let pathRedacted = redactUserHomePaths(in: macRedacted)
        let serialRedacted = redactLabeledSerials(in: pathRedacted)

        let cap = max(16, maxLength)
        if serialRedacted.count > cap {
            let prefix = serialRedacted.prefix(cap - 14)
            return "\(prefix)…[TRUNCATED]"
        }
        return serialRedacted
    }

    /// Redacts colon- or hyphen-delimited 6-byte Bluetooth MAC addresses.
    public static func redactMACAddresses(in text: String) -> String {
        replaceMatches(
            pattern: #"\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b"#,
            in: text,
            template: "[REDACTED-MAC]"
        )
    }

    /// Redacts macOS home directory usernames (`/Users/<username>`) so support logs do not leak account names.
    public static func redactUserHomePaths(in text: String) -> String {
        replaceMatches(
            pattern: #"/Users/[^/\s\)\],;"']+"#,
            in: text,
            template: "/Users/[REDACTED-USER]"
        )
    }

    /// Redacts explicitly labeled hardware serial numbers (`serial=...`, `S/N: ...`, `SN=...`).
    public static func redactLabeledSerials(in text: String) -> String {
        replaceMatches(
            pattern: #"(?i)\b(serial(?:\s*number)?|s/n|sn)\s*[:=]\s*[A-Za-z0-9\-]{6,24}\b"#,
            in: text,
            template: "$1=[REDACTED-SERIAL]"
        )
    }

    /// Strips ASCII control characters (except newline and horizontal tab) and ANSI CSI escape sequences.
    public static func stripControlCharacters(from text: String) -> String {
        let withoutANSI = replaceMatches(
            pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]",
            in: text,
            template: ""
        )

        var result = String()
        result.reserveCapacity(withoutANSI.count)
        for scalar in withoutANSI.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || (v >= 0x20 && v != 0x7F) {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func replaceMatches(pattern: String, in text: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

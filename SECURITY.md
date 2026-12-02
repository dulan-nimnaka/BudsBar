# Security Policy

## Safety & Hardening Guarantees

BudsBar is designed with a minimal attack surface for local Classic Bluetooth (`IOBluetooth`) communication with Samsung Galaxy Buds3 Pro (`SM-R630`):

- **Strict Packet & Buffer Bounds:** Incoming RFCOMM chunks are capped at `16 KiB` at the `IOBluetoothRFCOMMChannelDelegate` boundary before copying into Swift `Data`, and the SPP stream parser enforces a `16 KiB` rolling buffer limit, 10-bit header bounds (`3...1023`), end-of-message verification, and CRC-16-CCITT (`0x1021`) validation before emitting any message.
- **Read-Only Firmware Posture (FOTA Blocked):** BudsBar reads installed firmware version strings only. All Samsung FOTA firmware-flashing opcodes (`176...190`) and unallowlisted outgoing message IDs are hard-blocked by `SamsungProtocolValidator`.
- **Zero Network & Zero Subprocess Execution:** BudsBar has zero third-party runtime dependencies and makes zero outbound network connections (`URLSession`, `NWConnection`, sockets) and zero shell/subprocess calls (`Process`, `NSTask`).
- **Sanitized, Bounded Diagnostics:** In-memory logs are capped at `500` entries and `1024` characters per line. `LogRedactor` strips ANSI CSI escape sequences and ASCII control characters and redacts Bluetooth MAC addresses (`[REDACTED-MAC]`), macOS home directory usernames (`/Users/[REDACTED-USER]`), and labeled serial numbers (`[REDACTED-SERIAL]`).

## Reporting a Vulnerability

If you discover a security or protocol safety issue in BudsBar:

1. Do **not** open a public issue with exploit details or unredacted personal logs.
2. Open a private GitHub Security Advisory on the repository (or contact the maintainer directly via GitHub).
3. Include macOS version, architecture (`arm64`), steps to reproduce, and if relevant a copy of the redacted report from **Settings → Diagnostics → Copy Redacted Support Report**.

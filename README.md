# BudsBar

Native macOS 14+ (Apple Silicon) menu bar companion for **Samsung Galaxy Buds3 Pro (`SM-R630`)**, written in **Swift 6** with strict concurrency and **zero third-party runtime dependencies**.

## Demo

https://github.com/user-attachments/assets/e4296285-b325-4e14-b0fb-a113d403aeef

## Features

- **Menu Bar Quick Panel & 10-Section Settings:** Native AppKit `NSStatusItem` / `NSPopover` and SwiftUI Settings supporting Light/Dark mode, VoiceOver, and keyboard navigation.
- **Live Battery, Placement & Firmware Monitoring:** Displays left, right, and charging case battery percentages, charging state, in-ear/case placement, and read-only firmware version (`Unknown` when disconnected or unavailable—never fabricated).
- **Noise Cancellation & Listening Controls:** Switch between Active Noise Cancellation (ANC), Ambient Sound, Adaptive, and Off; adjust ANC strength, Ambient volume, Extra-High Ambient, Voice Detect (Conversation Awareness), One-Earbud ANC, Sidetone, and Ambient During Calls.
- **Samsung Earbud DSP Equalizer:** Apply built-in Samsung DSP presets and 9-band custom DSP curves with persistent local custom profiles.
- **Earbud Touch Customisation & Find My Earbuds:** Read-before-write touch-and-hold customisation, touchpad lock, backup/restore, and Find My Earbuds (ring left, right, or both with closed-case warning).
- **Connection Announcer & Notifications:** Native macOS notifications (`UNUserNotificationCenter`) and spoken announcements (`AVSpeechSynthesizer`) with custom templates, quiet hours, low-battery warnings, deduplication, and active-call microphone awareness via CoreAudio.
- **Smart Automation & Optional Local History:** Launch at Login (`SMAppService.mainApp`), auto-connect on launch, configurable reconnect retries, and optional minimal local history (`~/Library/Application Support/BudsBar/history.json`) with one-click disable and delete.
- **Security & Diagnostics:** Bounded `16 KiB` RFCOMM/SPP parsing with CRC-16-CCITT verification, strict read-only firmware posture (FOTA flashing opcodes blocked), zero network calls, and copyable redacted troubleshooting reports.

## Requirements

- **Hardware:** Mac with Apple Silicon (`arm64`) and paired Samsung Galaxy Buds3 Pro (`SM-R630`)
- **OS:** macOS 14.0 (Sonoma) or later
- **Build Tools:** Swift 6.0+ (Xcode or Apple Command Line Tools)

## Building, Testing & Packaging

```bash
# Run the full Swift 6 automated test suite (62 tests across 12 suites)
./Scripts/test.sh

# Build Release binary (arm64)
./Scripts/build.sh release arm64

# Package ad-hoc signed BudsBar.app in dist/BudsBar.app
./Scripts/package-app.sh arm64

# Package compressed disk image in dist/BudsBar.dmg (+ SHA-256 checksum)
./Scripts/package-dmg.sh arm64
```

### Code Signing & Hardware Notes

- **Ad-Hoc Local Builds:** By default, `./Scripts/package-app.sh` applies an **ad-hoc signature** (`codesign --sign -`). Local ad-hoc builds are **not** Apple Developer ID signed or notarised; macOS Gatekeeper may require right-clicking `BudsBar.app` → **Open** on first launch. To sign with your own Developer ID certificate, set `BUDSBAR_SIGN_IDENTITY="Developer ID Application: ..."` before running `Scripts/package-app.sh`.
- **Hardware Compatibility:** Verified on physical Samsung Galaxy Buds3 Pro (`SM-R630`) over live macOS RFCOMM (connection, battery/placement telemetry, noise control, DSP equalizer, touch lock/hold mapping, and Find My payloads) alongside `62/62` deterministic automated Swift 6 tests. Firmware flashing is strictly disabled.

## Security & Privacy

- See [SECURITY.md](SECURITY.md) for protocol bounds, FOTA safety gates, and vulnerability reporting.
- See [PRIVACY.md](PRIVACY.md) for local-only storage and log redaction guarantees.
- See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for dependency and attribution notices.

## Disclaimer & Licence

BudsBar is an independent open-source project and is **not** affiliated with, endorsed by, or sponsored by Samsung Electronics. "Galaxy Buds" is a trademark of Samsung Electronics.

Released under the [MIT License](LICENSE) — Copyright © 2026 Dulan Nimnaka.

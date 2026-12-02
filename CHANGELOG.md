# Changelog

All notable changes to BudsBar are documented in this file.

## [1.0.0] - 2026-12-02

### Added
- Native Swift 6 (strict concurrency) macOS 14+ Apple Silicon (`arm64`) menu bar app (`NSStatusItem` / `NSPopover`) and 10-section Settings window with zero third-party runtime dependencies.
- Classic Bluetooth discovery (`SM-R630` filtering) and RunLoop-confined `IOBluetooth` RFCOMM/SPP transport with configurable retry backoff and timeout watchdog.
- Clean-room Samsung SPP framing (`0xFD`/`0xDD` & SMEP `0xFC`/`0xCC`), CRC-16-CCITT (`0x1021`), `16 KiB` rolling buffer cap, explicit outgoing allow-list, FOTA (`176...190`) opcode block, and FIFO `SerialCommandQueue`.
- Live battery, charging, placement, and read-only firmware monitoring with explicit `.unknown` telemetry handling.
- Noise cancellation and listening controls (ANC, Ambient, Adaptive, Off, ANC strength, Ambient volume & customization, Voice Detect, One-Earbud ANC, Sidetone, Ambient During Calls).
- Samsung Earbud DSP Equalizer presets, 9-band custom DSP curve editor, and persistent custom profiles.
- Read-before-write earbud touch customisation, touchpad lock, backup/restore, and Find My Earbuds (left/right/both + closed-case warning).
- Connection Announcer with bundle-guarded `UNUserNotificationCenter`, `AVSpeechSynthesizer`, templates, quiet hours, low-battery warnings, deduplication, and CoreAudio active-call awareness.
- Smart automation (`SMAppService.mainApp` Launch at Login, auto-connect, dynamic reconnect retries) and optional local battery/connection history (`history.json`) with one-click disable and delete.
- Security hardening (`LogRedactor`, `SecurityGuard`, `16 KiB` RFCOMM chunk cap, `ProtocolSecurityMetrics`, copyable redacted support report).
- Custom macOS Retina app icon (`AppIcon.icns`) bundled into `BudsBar.app`.
- Live physical Galaxy Buds3 Pro (`SM-R630`) RFCOMM hardware fixes: page timeout & SDP refresh, post-connect command handshake (`MANAGER_INFO`), live EQ ACK & touch lock/hold/Find My payload alignment, and native Spotify `OTHER_OPTION` launch handling.
- Automated Swift 6 test suite (`62` tests across `12` suites) covering unit, integration, concurrency stress, and performance workloads.
- Reproducible build, test, `.app` bundle, and `.dmg` packaging scripts (`Scripts/`) and GitHub Actions CI workflow.

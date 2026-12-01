# Privacy Policy

BudsBar is built to operate **100% locally on your Mac**.

## What BudsBar Does Not Do

- **Zero Network Traffic:** BudsBar never connects to the internet, never sends analytics or telemetry, and includes no crash reporters or third-party tracking SDKs.
- **Zero Audio Recording:** When active-call speech suppression is enabled, BudsBar reads only macOS CoreAudio's boolean `kAudioDevicePropertyDeviceIsRunningSomewhere` status on the default input device. It never opens an audio tap or records microphone audio.

## What Is Stored Locally on Your Mac

- **App Preferences (`UserDefaults`):** Appearance, notification/speech preferences, automation settings, saved custom EQ profiles, and touch-control backups are stored locally in macOS `UserDefaults`.
- **Optional Battery & Connection History:** If enabled in **Settings → Connection & Automation**, minimal timestamps, battery percentages, and session durations are stored locally in `~/Library/Application Support/BudsBar/history.json` (capped at `<= 1000` entries). Raw Bluetooth MAC addresses and serial numbers are never written to history. You can disable history recording or permanently delete the file at any time with **Delete All History**.
- **In-Memory Diagnostics:** Diagnostic logs stay in memory only (capped at `500` entries) and automatically redact Bluetooth MAC addresses, `/Users/<username>` paths, and labeled serial numbers before display or clipboard copy.

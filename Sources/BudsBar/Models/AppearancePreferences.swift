import Foundation
import SwiftUI

/// Controls how battery telemetry appears next to the BudsBar menu bar icon.
public enum MenuBarBatteryStyle: String, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case iconOnly = "Icon Only"
    case lowestEarbud = "Lowest Earbud %"
    case leftAndRight = "Left & Right %"

    public var id: String { rawValue }
}

/// Appearance theme preference for BudsBar windows and popovers.
public enum AppColorSchemePreference: String, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    public var id: String { rawValue }

    public var swiftUIColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Persisted user appearance preferences (`REQ-009`).
public struct AppearancePreferences: Sendable, Equatable, Codable {
    public let menuBarBatteryStyle: MenuBarBatteryStyle
    public let colorScheme: AppColorSchemePreference
    public let showConnectionIndicator: Bool

    public init(
        menuBarBatteryStyle: MenuBarBatteryStyle = .lowestEarbud,
        colorScheme: AppColorSchemePreference = .system,
        showConnectionIndicator: Bool = true
    ) {
        self.menuBarBatteryStyle = menuBarBatteryStyle
        self.colorScheme = colorScheme
        self.showConnectionIndicator = showConnectionIndicator
    }

    public static let `default` = AppearancePreferences()
}

/// The 10 required sections in BudsBar's full Settings window (`REQ-009`).
public enum SettingsSection: String, Sendable, Equatable, CaseIterable, Identifiable {
    case overview = "Overview"
    case soundAndNoiseControl = "Sound & Noise Control"
    case equalizer = "Equalizer"
    case earbudControls = "Earbud Controls"
    case findMyEarbuds = "Find My Earbuds"
    case connectionAndAutomation = "Connection & Automation"
    case notifications = "Notifications"
    case appearance = "Appearance"
    case diagnostics = "Diagnostics"
    case about = "About"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .overview: return "earbuds"
        case .soundAndNoiseControl: return "ear.badge.waveform"
        case .equalizer: return "slider.vertical.3"
        case .earbudControls: return "hand.tap"
        case .findMyEarbuds: return "dot.radiowaves.left.and.right"
        case .connectionAndAutomation: return "antenna.radiowaves.left.and.right"
        case .notifications: return "bell.badge"
        case .appearance: return "paintbrush"
        case .diagnostics: return "stethoscope"
        case .about: return "info.circle"
        }
    }
}

/// Pure formatter for menu bar title text and VoiceOver labels.
/// Never fabricates battery percentages when hardware telemetry is `.unknown`.
public enum MenuBarStatusFormatter: Sendable {
    public static func title(
        for state: DeviceState,
        preferences: AppearancePreferences
    ) -> String {
        guard state.connectionState.isConnected else {
            return ""
        }

        switch preferences.menuBarBatteryStyle {
        case .iconOnly:
            return ""

        case .lowestEarbud:
            let values = [state.battery.leftPercent.value, state.battery.rightPercent.value].compactMap { $0 }
            guard let lowest = values.min() else { return "" }
            return " \(lowest)%"

        case .leftAndRight:
            let left = state.battery.leftPercent.value
            let right = state.battery.rightPercent.value
            switch (left, right) {
            case let (l?, r?):
                return " L \(l)% R \(r)%"
            case let (l?, nil):
                return " L \(l)%"
            case let (nil, r?):
                return " R \(r)%"
            case (nil, nil):
                return ""
            }
        }
    }

    public static func symbolName(for state: DeviceState, showConnectionIndicator: Bool) -> String {
        if state.connectionState.isConnected {
            return "earbuds"
        }
        return showConnectionIndicator ? "earbuds.case" : "earbuds"
    }

    public static func accessibilityLabel(for state: DeviceState) -> String {
        guard state.connectionState.isConnected else {
            return "BudsBar — \(state.connectionState.displayLabel)"
        }
        let name = state.deviceName.value ?? "Galaxy Buds3 Pro"
        let leftText = state.battery.leftPercent.value.map { "Left \($0)%" } ?? "Left unknown"
        let rightText = state.battery.rightPercent.value.map { "Right \($0)%" } ?? "Right unknown"
        return "BudsBar — \(name) connected, \(leftText), \(rightText)"
    }
}

import Foundation

/// Format displayed next to the menu bar icon.
public enum MenuBarDisplayMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case iconOnly
    case rpm
    case temperature
    case rpmAndTemperature

    public var localizedTitle: String {
        switch self {
        case .iconOnly: return MacFanCurveL10n.string("menubar.mode.icon_only")
        case .rpm: return MacFanCurveL10n.string("menubar.mode.rpm")
        case .temperature: return MacFanCurveL10n.string("menubar.mode.temperature")
        case .rpmAndTemperature: return MacFanCurveL10n.string("menubar.mode.rpm_and_temperature")
        }
    }
}

/// User-selectable in-app display language preference (`system` + 8 supported mainstream languages).
public enum AppLanguagePreference: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case system = "system"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case german = "de"
    case french = "fr"
    case spanish = "es"

    public var id: String { rawValue }

    /// Process-wide language override code (`nil` follows macOS System Language).
    public var overrideLanguageCode: String? {
        switch self {
        case .system: return nil
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .german: return "de"
        case .french: return "fr"
        case .spanish: return "es"
        }
    }

    /// SwiftUI `Locale` matching this preference.
    public var resolvedLocale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .simplifiedChinese: return Locale(identifier: "zh-Hans")
        case .traditionalChinese: return Locale(identifier: "zh-Hant")
        case .english: return Locale(identifier: "en")
        case .japanese: return Locale(identifier: "ja")
        case .korean: return Locale(identifier: "ko")
        case .german: return Locale(identifier: "de")
        case .french: return Locale(identifier: "fr")
        case .spanish: return Locale(identifier: "es")
        }
    }

    /// Localized title for the preference picker (native autonyms for all 8 languages).
    public var localizedTitle: String {
        switch self {
        case .system: return MacFanCurveL10n.string("settings.language.follow_system")
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .german: return "Deutsch"
        case .french: return "Français"
        case .spanish: return "Español"
        }
    }
}

/// Persistent user preferences saved to `preferences.json`.
public struct AppPreferences: Codable, Sendable, Equatable {
    public var menuBarDisplayMode: MenuBarDisplayMode
    public var pollingIntervalSeconds: Double
    public var restoreAutoOnQuit: Bool
    public var restoreLastPresetOnLaunch: Bool
    public var lastActivePresetID: UUID?
    public var lastAdHocTarget: FanTargetSpec?
    public var thermalProtectionEnabled: Bool
    public var thermalProtectionThresholdC: Double
    public var thermalRecoveryHysteresisC: Double
    public var conflictDetectionEnabled: Bool
    public var languagePreference: AppLanguagePreference
    public var hideWindowOnLoginLaunch: Bool

    private enum CodingKeys: String, CodingKey {
        case menuBarDisplayMode
        case pollingIntervalSeconds
        case restoreAutoOnQuit
        case restoreLastPresetOnLaunch
        case lastActivePresetID
        case lastAdHocTarget
        case thermalProtectionEnabled
        case thermalProtectionThresholdC
        case thermalRecoveryHysteresisC
        case conflictDetectionEnabled
        case languagePreference
        case hideWindowOnLoginLaunch
    }

    public init(
        menuBarDisplayMode: MenuBarDisplayMode = .iconOnly,
        pollingIntervalSeconds: Double = 2.0,
        restoreAutoOnQuit: Bool = true,
        restoreLastPresetOnLaunch: Bool = true,
        lastActivePresetID: UUID? = nil,
        lastAdHocTarget: FanTargetSpec? = nil,
        thermalProtectionEnabled: Bool = true,
        thermalProtectionThresholdC: Double = 95.0,
        thermalRecoveryHysteresisC: Double = 8.0,
        conflictDetectionEnabled: Bool = true,
        languagePreference: AppLanguagePreference = .system,
        hideWindowOnLoginLaunch: Bool = true
    ) {
        self.menuBarDisplayMode = menuBarDisplayMode
        self.pollingIntervalSeconds = min(max(pollingIntervalSeconds, 1.0), 10.0)
        self.restoreAutoOnQuit = restoreAutoOnQuit
        self.restoreLastPresetOnLaunch = restoreLastPresetOnLaunch
        self.lastActivePresetID = lastActivePresetID
        self.lastAdHocTarget = lastAdHocTarget
        self.thermalProtectionEnabled = thermalProtectionEnabled
        self.thermalProtectionThresholdC = min(max(thermalProtectionThresholdC, 70.0), 105.0)
        self.thermalRecoveryHysteresisC = min(max(thermalRecoveryHysteresisC, 3.0), 20.0)
        self.conflictDetectionEnabled = conflictDetectionEnabled
        self.languagePreference = languagePreference
        self.hideWindowOnLoginLaunch = hideWindowOnLoginLaunch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            menuBarDisplayMode: try container.decode(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode),
            pollingIntervalSeconds: try container.decode(Double.self, forKey: .pollingIntervalSeconds),
            restoreAutoOnQuit: try container.decode(Bool.self, forKey: .restoreAutoOnQuit),
            restoreLastPresetOnLaunch: try container.decodeIfPresent(Bool.self, forKey: .restoreLastPresetOnLaunch) ?? true,
            lastActivePresetID: try container.decodeIfPresent(UUID.self, forKey: .lastActivePresetID),
            lastAdHocTarget: try container.decodeIfPresent(FanTargetSpec.self, forKey: .lastAdHocTarget),
            thermalProtectionEnabled: try container.decode(Bool.self, forKey: .thermalProtectionEnabled),
            thermalProtectionThresholdC: try container.decode(Double.self, forKey: .thermalProtectionThresholdC),
            thermalRecoveryHysteresisC: try container.decode(Double.self, forKey: .thermalRecoveryHysteresisC),
            conflictDetectionEnabled: try container.decode(Bool.self, forKey: .conflictDetectionEnabled),
            languagePreference: try container.decodeIfPresent(AppLanguagePreference.self, forKey: .languagePreference) ?? .system,
            hideWindowOnLoginLaunch: try container.decodeIfPresent(Bool.self, forKey: .hideWindowOnLoginLaunch) ?? true
        )
    }

    public static let `default` = AppPreferences()

    /// Temperature threshold (°C) at which thermal safety override recovers back to the user's previous selection.
    public var thermalRecoveryThresholdC: Double {
        max(50.0, thermalProtectionThresholdC - thermalRecoveryHysteresisC)
    }

    /// Returns a sanitized copy with numeric settings clamped to safe operating ranges.
    public func validated() -> AppPreferences {
        AppPreferences(
            menuBarDisplayMode: menuBarDisplayMode,
            pollingIntervalSeconds: pollingIntervalSeconds,
            restoreAutoOnQuit: restoreAutoOnQuit,
            restoreLastPresetOnLaunch: restoreLastPresetOnLaunch,
            lastActivePresetID: lastActivePresetID,
            lastAdHocTarget: lastAdHocTarget,
            thermalProtectionEnabled: thermalProtectionEnabled,
            thermalProtectionThresholdC: thermalProtectionThresholdC,
            thermalRecoveryHysteresisC: thermalRecoveryHysteresisC,
            conflictDetectionEnabled: conflictDetectionEnabled,
            languagePreference: languagePreference,
            hideWindowOnLoginLaunch: hideWindowOnLoginLaunch
        )
    }
}

/// Pure launch-window visibility policy determining whether MacFanCurve opens its main window on startup.
public enum AppLaunchWindowPolicy {
    /// Returns `true` when MacFanCurve should show its main Preferences window immediately on launch.
    public static func shouldOpenMainWindowOnLaunch(
        openStandaloneWindow: Bool,
        demoMode: Bool,
        debugStatusBar: Bool,
        launchedAsLoginItem: Bool,
        hideWindowOnLoginLaunch: Bool
    ) -> Bool {
        if openStandaloneWindow {
            return true
        }
        if debugStatusBar || demoMode {
            return false
        }
        if launchedAsLoginItem && hideWindowOnLoginLaunch {
            return false
        }
        return true
    }
}

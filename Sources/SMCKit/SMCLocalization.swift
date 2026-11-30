import Foundation
import os

/// Lightweight 8-language localization resolver for `SMCKit` (which has no dependency on `MacFanCurveCore`).
/// Synchronized automatically with `MacFanCurveL10n.overrideLanguage` and `MacFanCurveL10n.withLanguage(_:operation:)`.
public enum SMCLocalization: Sendable {
    public static let supportedLanguages: [String] = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es",
    ]

    private static let overrideLock = OSAllocatedUnfairLock<String?>(initialState: nil)

    @TaskLocal
    private static var scopedLanguage: String?

    /// Process-wide deterministic language override (canonical code in `supportedLanguages`, or `nil` for macOS System Language).
    public static var overrideLanguage: String? {
        get { overrideLock.withLock { $0 } }
        set { overrideLock.withLock { $0 = newValue.map(normalizeLanguage) } }
    }

    /// Task-local scoped language override for isolated concurrent tests.
    public static func withLanguage<T>(_ language: String?, operation: () throws -> T) rethrows -> T {
        try $scopedLanguage.withValue(language.map(normalizeLanguage), operation: operation)
    }

    /// Async task-local scoped language override for isolated concurrent tests.
    public static func withLanguage<T>(
        _ language: String?,
        operation: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        try await $scopedLanguage.withValue(language.map(normalizeLanguage), operation: operation)
    }

    /// Resolves the active canonical language code (one of `supportedLanguages`).
    public static func resolveLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if let scoped = scopedLanguage {
            return scoped
        }
        if let forced = overrideLock.withLock({ $0 }) {
            return forced
        }
        return resolveSystemLanguage(preferredLanguages: preferredLanguages)
    }

    /// Resolves a canonical supported language from explicit macOS preferred language identifiers.
    public static func resolveSystemLanguage(preferredLanguages: [String]) -> String {
        for raw in preferredLanguages {
            if let direct = matchSupportedLanguage(raw) {
                return direct
            }
        }
        let matched = Bundle.preferredLocalizations(
            from: supportedLanguages,
            forPreferences: preferredLanguages
        ).first
        return matched.map(normalizeLanguage) ?? "en"
    }

    /// True when the resolved active locale is Chinese (`zh-Hans` or `zh-Hant`).
    public static var isChinese: Bool {
        let lang = resolveLanguage()
        return lang == "zh-Hans" || lang == "zh-Hant"
    }

    /// Legacy 2-language helper retained for compatibility; internal `SMCKit` call sites use 8-language lookup tables.
    public static func text(zh: String, en: String) -> String {
        isChinese ? zh : en
    }

    /// Generic unsupported Apple Silicon fallback message in the active language (for standalone daemons without `.lproj`).
    public static func unsupportedAppleSiliconFallback() -> String {
        localizedTable(for: resolveLanguage()).unsupportedAppleSiliconGeneric
    }

    /// Returns the localized display name for a curated hardware-verified Apple Silicon SMC sensor key.
    static func localizedKnownSensorName(forKey key: String) -> String? {
        knownSensorNamesByLanguage[resolveLanguage()]?[key] ?? knownSensorNamesByLanguage["en"]?[key]
    }

    /// Returns the localized display name for a dynamically numbered Apple Silicon SMC thermal sensor.
    static func localizedDynamicSensorName(
        kind: SMCTemperatureReading.Kind,
        key: String,
        index: Int,
        isECore: Bool = false,
        hasECoreKeys: Bool = false
    ) -> String {
        let table = localizedTable(for: resolveLanguage())
        switch kind {
        case .soc:
            return String(format: table.socSensorFormat, key)
        case .cpu:
            if isECore {
                return String(format: table.eCoreZoneFormat, index)
            }
            return String(format: hasECoreKeys ? table.pCoreZoneFormat : table.cpuSensorFormat, index)
        case .gpu:
            return String(format: table.gpuSensorFormat, index)
        case .battery:
            return String(format: table.batterySensorFormat, index)
        case .storage:
            return String(format: table.storageSensorFormat, index)
        case .ambient:
            return String(format: table.ambientSensorFormat, index)
        case .other:
            return key
        }
    }

    static func localizedTable(for language: String = resolveLanguage()) -> LocalizedTable {
        tablesByLanguage[language] ?? englishTable
    }

    public static func normalizeLanguage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }
        if let direct = matchSupportedLanguage(trimmed) {
            return direct
        }
        let resolved = Bundle.preferredLocalizations(
            from: supportedLanguages,
            forPreferences: [trimmed]
        ).first
        if let resolved, let matched = matchSupportedLanguage(resolved) {
            return matched
        }
        return "en"
    }

    private static func matchSupportedLanguage(_ raw: String) -> String? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        if normalized == "zh-hant" || normalized.hasPrefix("zh-hant-")
            || normalized == "zh-tw" || normalized.hasPrefix("zh-tw-")
            || normalized == "zh-hk" || normalized.hasPrefix("zh-hk-")
            || normalized == "zh-mo" || normalized.hasPrefix("zh-mo-")
        {
            return "zh-Hant"
        }
        if normalized == "zh-hans" || normalized.hasPrefix("zh-hans-")
            || normalized == "zh-cn" || normalized.hasPrefix("zh-cn-")
            || normalized == "zh-sg" || normalized.hasPrefix("zh-sg-")
            || normalized == "zh"
        {
            return "zh-Hans"
        }
        if normalized == "ja" || normalized.hasPrefix("ja-") { return "ja" }
        if normalized == "ko" || normalized.hasPrefix("ko-") { return "ko" }
        if normalized == "de" || normalized.hasPrefix("de-") { return "de" }
        if normalized == "fr" || normalized.hasPrefix("fr-") { return "fr" }
        if normalized == "es" || normalized.hasPrefix("es-") { return "es" }
        if normalized == "en" || normalized.hasPrefix("en-") { return "en" }
        return nil
    }
}

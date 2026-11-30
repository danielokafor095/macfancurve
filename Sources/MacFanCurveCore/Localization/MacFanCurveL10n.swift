import Foundation
import SMCKit
import os

/// Centralized macOS `.lproj` localization service for MacFanCurve across 8 mainstream languages
/// (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `de`, `fr`, `es`, following macOS System Language by default).
/// Resolves `.lproj` bundles from `Bundle.main` first (for packaged `MacFanCurve.app`), falling back safely to the
/// SwiftPM `MacFanCurve_MacFanCurveCore.bundle` (for `swift test` / `swift run`) without crashing standalone daemons.
public enum MacFanCurveL10n: Sendable {
    public static let supportedLanguages: [String] = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es",
    ]

    private static let missingSentinel = "\u{0000}__MACFANCURVE_L10N_MISSING__\u{0000}"
    private static let resourceBundleName = "MacFanCurve_MacFanCurveCore.bundle"

    private final class BundleAnchor {}

    private struct CacheState {
        var overrideLanguage: String?
        var languageBundles: [String: Bundle] = [:]
        var attemptedLanguages: Set<String> = []
    }

    private static let lock = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())

    @TaskLocal
    private static var scopedLanguage: String?

    /// Process-wide deterministic language override (canonical code in `supportedLanguages`, or `nil` for macOS System Language).
    /// Setting this automatically synchronizes `SMCLocalization.overrideLanguage`.
    public static var overrideLanguage: String? {
        get { lock.withLock { $0.overrideLanguage } }
        set {
            let normalized = newValue.map(normalizeLanguage)
            lock.withLock { $0.overrideLanguage = normalized }
            SMCLocalization.overrideLanguage = normalized
        }
    }

    /// Current synchronized `SMCLocalization.overrideLanguage` value (exposed for diagnostics and verification).
    public static var smcOverrideLanguage: String? {
        SMCLocalization.overrideLanguage
    }

    /// Task-local scoped language override for isolated concurrent unit tests (synced with `SMCLocalization`).
    public static func withLanguage<T>(_ language: String?, operation: () throws -> T) rethrows -> T {
        let normalized = language.map(normalizeLanguage)
        return try $scopedLanguage.withValue(normalized) {
            try SMCLocalization.withLanguage(normalized, operation: operation)
        }
    }

    /// Async task-local scoped language override for isolated concurrent unit tests (synced with `SMCLocalization`).
    public static func withLanguage<T>(
        _ language: String?,
        operation: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        let normalized = language.map(normalizeLanguage)
        return try await $scopedLanguage.withValue(normalized) {
            try await SMCLocalization.withLanguage(normalized, operation: operation)
        }
    }

    /// Currently active canonical language code (one of `supportedLanguages`).
    public static var currentLanguage: String {
        resolveLanguage()
    }

    /// True when the resolved active locale is Chinese (`zh-Hans` or `zh-Hant`).
    public static var isChinese: Bool {
        let lang = resolveLanguage()
        return lang == "zh-Hans" || lang == "zh-Hant"
    }

    /// Localized apply button copy shown when SMC handoff takes longer than usual.
    public static var presetApplyingWaitingHandoff: String {
        string(
            "preset.action.applying_waiting_handoff",
            fallback: "Waiting for system handoff…"
        )
    }

    /// Localized GPU core count label (e.g. `"14 核"` in `zh-Hans`, `"14-Core"` in `en`).
    public static func gpuCoreCountLabel(_ coreCount: Int) -> String {
        format(
            "thermal.gpu.cores",
            fallback: "%d-Core",
            coreCount
        )
    }

    /// Localized CPU core topology label (e.g. `"11 核（5 性能 + 6 能效）"` in `zh-Hans`, `"11-Core (5P + 6E)"` in `en`).
    public static func cpuCoreTopologyLabel(
        total: Int?,
        performance: Int?,
        efficiency: Int?,
        fallbackLabel: String? = nil
    ) -> String? {
        let resolved = AppleSiliconChipInfo.resolvedCoreCounts(
            topologyLabel: fallbackLabel,
            performance: performance,
            efficiency: efficiency,
            total: total
        )
        if let p = resolved.performance, let e = resolved.efficiency {
            let resolvedTotal = resolved.total ?? (p + e)
            return format(
                "thermal.cpu.cores_pe",
                fallback: "%d-Core (%dP + %dE)",
                resolvedTotal,
                p,
                e
            )
        }
        if let resolvedTotal = resolved.total {
            return format(
                "thermal.cpu.cores_total",
                fallback: "%d-Core",
                resolvedTotal
            )
        }
        let trimmedFallback = fallbackLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedFallback.isEmpty ? nil : trimmedFallback
    }

    /// Convenience overload formatting a `HardwareProfile`'s CPU core topology in the active language.
    public static func cpuCoreTopologyLabel(profile: HardwareProfile) -> String? {
        cpuCoreTopologyLabel(
            total: profile.cpuTotalCoreCount,
            performance: profile.cpuPerformanceCoreCount,
            efficiency: profile.cpuEfficiencyCoreCount,
            fallbackLabel: profile.cpuCoreTopologyLabel
        )
    }

    /// Localized curve subtitle with clean CJK-Latin spacing (e.g. `"根据电池温度实时调节转速"`, `"根据 CPU 平均温度实时调节转速"`).
    public static func curveSubtitle(sensorName: String) -> String {
        formatCJKAware("preset.curve.subtitle.with_sensor", value: sensorName)
    }

    /// Convenience overload formatting the thermal curve subtitle for a `ThermalCurveSource`.
    public static func curveSubtitle(for source: ThermalCurveSource) -> String {
        curveSubtitle(sensorName: source.localizedTitle)
    }

    /// Localized accessibility label for expanding/collapsing a Thermal Monitor sensor card with clean CJK-Latin spacing.
    public static func thermalCardToggleA11y(isExpanded: Bool, groupTitle: String) -> String {
        let key = isExpanded ? "thermal.card.collapse_a11y" : "thermal.card.expand_a11y"
        return formatCJKAware(key, value: groupTitle)
    }

    /// Localized single-fan segment for 3+ fan status summaries (e.g. `"风扇 1 2,400"` in `zh-Hans`, `"F1 2,400"` in `en`).
    public static func multiFanRPMItem(fanNumber: Int, formattedRPM: String) -> String {
        format("format.multi_fan_rpm_item", fallback: "F%d %@", fanNumber, formattedRPM)
    }

    /// Resolves the active language from task-local scope, process override, or macOS System Language preferences.
    public static func resolveLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if let scoped = scopedLanguage {
            return scoped
        }
        if let forced = lock.withLock({ $0.overrideLanguage }) {
            return forced
        }
        return resolveSystemLanguage(preferredLanguages: preferredLanguages)
    }

    /// Resolves a canonical supported language from explicit macOS preferred language identifiers.
    public static func resolveSystemLanguage(preferredLanguages: [String]) -> String {
        SMCLocalization.resolveSystemLanguage(preferredLanguages: preferredLanguages)
    }

    /// Returns the localized string for `key` in the currently active language, falling back to English, then `key`.
    public static func string(_ key: String) -> String {
        string(key, language: resolveLanguage())
    }

    /// Returns the localized string for `key` in an explicit canonical language.
    public static func string(_ key: String, language: String) -> String {
        let normalized = normalizeLanguage(language)
        if let resolved = lookup(key: key, in: normalized) {
            return resolved
        }
        if normalized != "en", let english = lookup(key: key, in: "en") {
            return english
        }
        return key
    }

    /// Returns a formatted localized string for `key` using the currently active language.
    public static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: string(key), locale: nil, arguments: args)
    }

    /// Returns a localized string with an inline fallback for headless helper contexts lacking `.lproj` bundles.
    public static func string(_ key: String, fallback: @autoclosure () -> String) -> String {
        let lang = resolveLanguage()
        if let resolved = lookup(key: key, in: lang) {
            return resolved
        }
        if lang != "en", let english = lookup(key: key, in: "en") {
            return english
        }
        return fallback()
    }

    /// Returns a formatted localized string with an inline fallback for headless helper contexts lacking `.lproj` bundles.
    public static func format(_ key: String, fallback: @autoclosure () -> String, _ args: CVarArg...) -> String {
        String(format: string(key, fallback: fallback()), locale: nil, arguments: args)
    }

    /// Exposes the loaded raw `.strings` key-value table for a given language (used by localization parity tests).
    public static func rawStringsTable(forLanguage language: String) -> [String: String]? {
        let normalized = normalizeLanguage(language)
        guard let bundle = languageBundle(for: normalized),
              let url = bundle.url(forResource: "Localizable", withExtension: "strings"),
              let dict = NSDictionary(contentsOf: url) as? [String: String]
        else {
            return nil
        }
        return dict
    }

    // MARK: - CJK-Latin Boundary Spacing

    private static func formatCJKAware(_ key: String, value: String) -> String {
        let lang = resolveLanguage()
        let template = string(key, language: lang)
        guard lang == "zh-Hans" || lang == "zh-Hant",
              let range = template.range(of: "%@"),
              !value.isEmpty
        else {
            return String(format: template, locale: nil, value)
        }

        let prefix = template[..<range.lowerBound]
        let suffix = template[range.upperBound...]

        var inserted = value
        if let beforeScalar = prefix.unicodeScalars.last,
           let firstScalar = value.unicodeScalars.first,
           needsCJKLatinSpace(beforeScalar, firstScalar)
        {
            inserted = " " + inserted
        }
        if let lastScalar = value.unicodeScalars.last,
           let afterScalar = suffix.unicodeScalars.first,
           needsCJKLatinSpace(lastScalar, afterScalar)
        {
            inserted += " "
        }
        return String(prefix) + inserted + String(suffix)
    }

    private static func needsCJKLatinSpace(_ left: UnicodeScalar, _ right: UnicodeScalar) -> Bool {
        (isCJKUnifiedScalar(left) && isASCIILatinOrDigit(right))
            || (isASCIILatinOrDigit(left) && isCJKUnifiedScalar(right))
    }

    private static func isASCIILatinOrDigit(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    private static func isCJKUnifiedScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) || (v >= 0xF900 && v <= 0xFAFF)
    }

    // MARK: - Bundle Resolution

    private static func lookup(key: String, in language: String) -> String? {
        guard let bundle = languageBundle(for: language) else { return nil }
        let value = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
        return value == missingSentinel ? nil : value
    }

    private static func languageBundle(for language: String) -> Bundle? {
        let cached: (found: Bool, bundle: Bundle?) = lock.withLock { state in
            if let existing = state.languageBundles[language] { return (true, existing) }
            if state.attemptedLanguages.contains(language) { return (true, nil) }
            return (false, nil)
        }
        if cached.found { return cached.bundle }

        let loaded = loadLanguageBundle(for: language)
        return lock.withLock { state in
            if let existing = state.languageBundles[language] { return existing }
            state.attemptedLanguages.insert(language)
            if let loaded { state.languageBundles[language] = loaded }
            return loaded
        }
    }

    private static func loadLanguageBundle(for language: String) -> Bundle? {
        // 1. Packaged macOS .app bundle (`MacFanCurve.app/Contents/Resources/{lang}.lproj`).
        if let bundle = findLprojBundle(named: language, in: Bundle.main) {
            return bundle
        }
        // 2. SwiftPM resource bundle (`MacFanCurve_MacFanCurveCore.bundle`) located safely without fatalError.
        if let resourceBundle = locateSwiftPMResourceBundle(),
           let bundle = findLprojBundle(named: language, in: resourceBundle)
        {
            return bundle
        }
        return nil
    }

    private static func findLprojBundle(named language: String, in parentBundle: Bundle) -> Bundle? {
        // SwiftPM's native build system (Swift 6.2/6.3) lowercases `.lproj` folder names
        // (e.g. `zh-hans.lproj`, `zh-hant.lproj`), while CFBundle lookup compares names
        // case-sensitively even on case-insensitive APFS. Try canonical case first, then lowercased.
        let lowercased = language.lowercased()
        let candidates = lowercased == language ? [language] : [language, lowercased]
        for candidate in candidates {
            if let lprojPath = parentBundle.path(forResource: candidate, ofType: "lproj"),
               let bundle = Bundle(path: lprojPath),
               bundle.url(forResource: "Localizable", withExtension: "strings") != nil
            {
                return bundle
            }
        }
        return nil
    }

    private static func locateSwiftPMResourceBundle() -> Bundle? {
        let fm = FileManager.default
        let anchorBundle = Bundle(for: BundleAnchor.self)
        var candidates: [URL] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle.main.bundleURL.deletingLastPathComponent(),
            anchorBundle.resourceURL,
            anchorBundle.bundleURL,
            anchorBundle.bundleURL.deletingLastPathComponent(),
        ].compactMap { $0?.appendingPathComponent(resourceBundleName) }

        for bundle in Bundle.allBundles {
            if bundle.bundleURL.lastPathComponent == resourceBundleName { return bundle }
            candidates.append(bundle.bundleURL.appendingPathComponent(resourceBundleName))
            candidates.append(bundle.bundleURL.deletingLastPathComponent().appendingPathComponent(resourceBundleName))
        }

        var seenPaths = Set<String>()
        for url in candidates {
            let path = url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted, fm.fileExists(atPath: path) else { continue }
            if let bundle = Bundle(path: path) { return bundle }
        }

        let mainPath = Bundle.main.bundlePath
        if mainPath.contains(".build") || mainPath.contains("macfancurve-build") || anchorBundle.bundlePath.contains(".xctest") {
            return Bundle.module
        }
        return nil
    }

    public static func normalizeLanguage(_ raw: String) -> String {
        SMCLocalization.normalizeLanguage(raw)
    }
}

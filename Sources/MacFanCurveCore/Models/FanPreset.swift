import Foundation

/// Target RPM specification for manual fan control: either linked across all fans or set independently per fan index.
public enum FanTargetSpec: Codable, Sendable, Equatable, Hashable {
    case linked(rpm: Int)
    case perFan([Int: Int])

    /// Resolves the target RPM for a specific fan index, strictly clamped to `[minRPM, maxRPM]`.
    public func targetRPM(for fanIndex: Int, minRPM: Int, maxRPM: Int) -> Int {
        let low = min(minRPM, maxRPM)
        let high = max(minRPM, maxRPM)
        let raw: Int
        switch self {
        case .linked(let rpm):
            raw = rpm
        case .perFan(let map):
            if let exact = map[fanIndex] {
                raw = exact
            } else if let fallback = map.sorted(by: { $0.key < $1.key }).first?.value {
                raw = fallback
            } else {
                raw = low
            }
        }
        return min(max(raw, low), high)
    }

    /// Expands this target spec into a per-fan clamped dictionary for the given hardware ranges.
    public func resolvedPerFanTargets(for ranges: [FanHardwareRange]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for range in ranges {
            result[range.index] = targetRPM(for: range.index, minRPM: range.minRPM, maxRPM: range.maxRPM)
        }
        return result
    }

    /// Returns a copy with all RPM values clamped to the hardware profile bounds.
    public func clamped(to profile: HardwareProfile) -> FanTargetSpec {
        switch self {
        case .linked(let rpm):
            let clamped = min(max(rpm, profile.commonMinRPM), profile.commonMaxRPM)
            return .linked(rpm: clamped)
        case .perFan(let map):
            var clampedMap: [Int: Int] = [:]
            let fallback = map.sorted(by: { $0.key < $1.key }).first?.value
            for range in profile.fanRanges {
                let raw = map[range.index] ?? fallback ?? range.minRPM
                clampedMap[range.index] = range.clamp(raw)
            }
            if clampedMap.isEmpty {
                for (index, rpm) in map {
                    clampedMap[index] = min(max(rpm, profile.commonMinRPM), profile.commonMaxRPM)
                }
            }
            return .perFan(clampedMap)
        }
    }

    /// Compact localized summary suitable for preset rows and badges.
    public var summaryText: String {
        switch self {
        case .linked(let rpm):
            return "\(rpm) RPM"
        case .perFan(let map):
            let sorted = map.sorted { $0.key < $1.key }
            if sorted.isEmpty {
                return "-- RPM"
            }
            if sorted.count == 1 {
                return "\(sorted[0].value) RPM"
            }
            if sorted.count == 2, sorted[0].key == 0, sorted[1].key == 1 {
                if sorted[0].value == sorted[1].value {
                    return "\(sorted[0].value) RPM"
                }
                return MacFanCurveL10n.format("format.dual_fan_target_summary", sorted[0].value, sorted[1].value)
            }
            if Set(sorted.map(\.value)).count == 1 {
                return "\(sorted[0].value) RPM"
            }
            return sorted
                .map { MacFanCurveL10n.format("format.multi_fan_target_item", $0.key + 1, $0.value) }
                .joined(separator: " / ") + " RPM"
        }
    }
}

/// Control mode encapsulated by a preset.
public enum FanPresetMode: Codable, Sendable, Equatable, Hashable {
    case auto
    case fullBlast
    case custom(FanTargetSpec)
    case curve(FanCurveSpec)

    public var summaryText: String {
        switch self {
        case .auto:
            return MacFanCurveL10n.string("preset.auto.summary")
        case .fullBlast:
            return MacFanCurveL10n.string("preset.fullBlast.summary")
        case .custom(let spec):
            return spec.summaryText
        case .curve(let spec):
            return spec.summaryText
        }
    }

    public var curveSpec: FanCurveSpec? {
        if case .curve(let spec) = self { return spec }
        return nil
    }

    public var customTargetSpec: FanTargetSpec? {
        if case .custom(let spec) = self { return spec }
        return nil
    }

    public var isCurve: Bool {
        if case .curve = self { return true }
        return false
    }
}

/// User-selectable fan preset (supports unlimited custom presets alongside built-in Auto and Full Blast).
public struct FanPreset: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let autoPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let fullBlastPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    public static let lightSeedPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000011")!
    public static let balancedSeedPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000012")!
    public static let performanceSeedPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000013")!

    /// Curated SF Symbols for the Preset Editor icon picker.
    public static let suggestedIcons: [String] = [
        "fanblades",
        "fanblades.fill",
        "wind",
        "snowflake",
        "gauge.with.needle",
        "gauge.high",
        "flame",
        "bolt.fill",
        "moon.stars",
        "cpu",
        "desktopcomputer",
        "gamecontroller",
    ]

    public let id: UUID
    public var name: String
    public var icon: String
    public var mode: FanPresetMode
    public let isBuiltIn: Bool
    public var sortOrder: Int
    public let createdAt: Date
    public var updatedAt: Date

    public var isDeletable: Bool { !isBuiltIn }
    public var isModeEditable: Bool { !isBuiltIn }

    /// Known unmodified default names for the three editable starter curve presets across all supported languages and versions.
    public static func defaultStarterNames(for id: UUID) -> Set<String> {
        guard let key = starterLocalizationKey(for: id) else {
            return []
        }
        var names: Set<String>
        switch id {
        case lightSeedPresetID:
            names = ["静音", "轻度散热", "Silent", "Light"]
        case balancedSeedPresetID:
            names = ["均衡", "Balanced"]
        case performanceSeedPresetID:
            names = ["性能", "Performance"]
        default:
            names = []
        }
        for language in MacFanCurveL10n.supportedLanguages {
            let localized = MacFanCurveL10n.string(key, language: language).trimmingCharacters(in: .whitespacesAndNewlines)
            if !localized.isEmpty, localized != key {
                names.insert(localized)
            }
        }
        return names
    }

    private static func starterLocalizationKey(for id: UUID) -> String? {
        switch id {
        case lightSeedPresetID:
            return "preset.starter.light"
        case balancedSeedPresetID:
            return "preset.starter.balanced"
        case performanceSeedPresetID:
            return "preset.starter.performance"
        default:
            return nil
        }
    }

    /// Whether this starter preset still carries one of its built-in default names
    /// and should therefore follow live language changes automatically.
    public var isUsingDefaultStarterName: Bool {
        let defaults = Self.defaultStarterNames(for: id)
        guard !defaults.isEmpty else { return false }
        return defaults.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Dynamic display name so built-in presets (`System Control` / `系统控制`, `Full Blast` / `全速散热`)
    /// and unmodified starter curve presets (`Silent` / `静音`, `Balanced` / `均衡`, `Performance` / `性能`)
    /// immediately reflect language changes even when loaded from an existing `presets.json`.
    public var localizedDisplayName: String {
        if id == Self.autoPresetID || (isBuiltIn && mode == .auto) {
            return MacFanCurveL10n.string("preset.auto.name")
        }
        if id == Self.fullBlastPresetID || (isBuiltIn && mode == .fullBlast) {
            return MacFanCurveL10n.string("preset.fullBlast.name")
        }
        if isUsingDefaultStarterName, let key = Self.starterLocalizationKey(for: id) {
            return MacFanCurveL10n.string(key)
        }
        return name
    }

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "fanblades",
        mode: FanPresetMode,
        isBuiltIn: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.mode = mode
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Built-in immutable Auto preset.
    public static func builtInAuto(sortOrder: Int = 0, now: Date = Date()) -> FanPreset {
        FanPreset(
            id: autoPresetID,
            name: MacFanCurveL10n.string("preset.auto.name"),
            icon: "a.circle",
            mode: .auto,
            isBuiltIn: true,
            sortOrder: sortOrder,
            createdAt: now,
            updatedAt: now
        )
    }

    /// Built-in immutable Full Blast preset.
    public static func builtInFullBlast(sortOrder: Int = 4, now: Date = Date()) -> FanPreset {
        FanPreset(
            id: fullBlastPresetID,
            name: MacFanCurveL10n.string("preset.fullBlast.name"),
            icon: "bolt.fill",
            mode: .fullBlast,
            isBuiltIn: true,
            sortOrder: sortOrder,
            createdAt: now,
            updatedAt: now
        )
    }

    /// Default initial preset list seeded for the current hardware profile.
    /// - Fan-equipped Macs: 2 protected built-ins (`系统控制`/`System Control`, `全速散热`/`Full Blast`) + 3 editable dynamic thermal curves (`静音`/`Silent`, `均衡`/`Balanced`, `性能`/`Performance`).
    /// - Fanless Macs (0 fans, e.g. MacBook Air): monitor-only Auto entry without bogus manual presets.
    public static func defaultSeededPresets(
        for profile: HardwareProfile = .mac15_6Default,
        now: Date = Date()
    ) -> [FanPreset] {
        guard profile.hasFans else {
            return [builtInAuto(sortOrder: 0, now: now)]
        }

        return [
            builtInAuto(sortOrder: 0, now: now),
            FanPreset(
                id: lightSeedPresetID,
                name: MacFanCurveL10n.string("preset.starter.light"),
                icon: "moon.stars",
                mode: .curve(.silentDefault),
                isBuiltIn: false,
                sortOrder: 1,
                createdAt: now,
                updatedAt: now
            ),
            FanPreset(
                id: balancedSeedPresetID,
                name: MacFanCurveL10n.string("preset.starter.balanced"),
                icon: "gauge.with.needle",
                mode: .curve(.balancedDefault),
                isBuiltIn: false,
                sortOrder: 2,
                createdAt: now,
                updatedAt: now
            ),
            FanPreset(
                id: performanceSeedPresetID,
                name: MacFanCurveL10n.string("preset.starter.performance"),
                icon: "flame",
                mode: .curve(.performanceDefault),
                isBuiltIn: false,
                sortOrder: 3,
                createdAt: now,
                updatedAt: now
            ),
            builtInFullBlast(sortOrder: 4, now: now),
        ]
    }
}

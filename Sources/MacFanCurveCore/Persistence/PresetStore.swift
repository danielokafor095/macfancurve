import Foundation
import os

/// Thread-safe JSON store for unlimited fan presets (`presets.json`) with atomic writes and built-in protection.
public final class PresetStore: Sendable {
    private struct State: Sendable {
        var presets: [FanPreset]
        var hardwareProfile: HardwareProfile
    }

    public let directoryURL: URL
    public let fileURL: URL

    private let state: OSAllocatedUnfairLock<State>

    public init(
        directoryURL: URL = MacFanCurveIdentifiers.defaultApplicationSupportURL,
        hardwareProfile: HardwareProfile = .mac15_6Default
    ) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent(MacFanCurveIdentifiers.presetsFileName)

        let initial = Self.loadOrSeed(fileURL: fileURL, directoryURL: directoryURL, hardwareProfile: hardwareProfile)
        self.state = OSAllocatedUnfairLock(initialState: State(presets: initial, hardwareProfile: hardwareProfile))
    }

    /// Current hardware profile used for clamping newly created/edited custom presets.
    public var hardwareProfile: HardwareProfile {
        state.withLock { $0.hardwareProfile }
    }

    /// Updates the live hardware profile used for future clamping and defaults.
    public func updateHardwareProfile(_ profile: HardwareProfile) {
        state.withLock { $0.hardwareProfile = profile }
    }

    /// All presets ordered by `sortOrder`.
    public var presets: [FanPreset] {
        state.withLock { $0.presets }
    }

    public func preset(id: UUID) -> FanPreset? {
        state.withLock { state in
            state.presets.first { $0.id == id }
        }
    }

    /// Creates a new custom preset and persists atomically.
    @discardableResult
    public func createPreset(
        name: String,
        icon: String = "fanblades",
        mode: FanPresetMode,
        now: Date = Date()
    ) throws -> FanPreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FanControlError.invalidPresetName
        }

        let created: FanPreset = try state.withLock { state in
            let normalizedMode: FanPresetMode
            switch mode {
            case .auto, .fullBlast:
                normalizedMode = mode
            case .custom(let spec):
                normalizedMode = .custom(spec.clamped(to: state.hardwareProfile))
            case .curve(let spec):
                normalizedMode = .curve(spec.normalized())
            }

            let nextOrder = (state.presets.map(\.sortOrder).max() ?? -1) + 1
            let preset = FanPreset(
                id: UUID(),
                name: trimmed,
                icon: icon.isEmpty ? "fanblades" : icon,
                mode: normalizedMode,
                isBuiltIn: false,
                sortOrder: nextOrder,
                createdAt: now,
                updatedAt: now
            )
            var nextList = state.presets
            nextList.append(preset)
            nextList = Self.normalized(nextList, now: now)
            try Self.persist(nextList, to: fileURL, directoryURL: directoryURL)
            state.presets = nextList
            return nextList.first { $0.id == preset.id } ?? preset
        }
        return created
    }

    /// Updates an existing preset. Built-in presets cannot have their control mode altered.
    @discardableResult
    public func updatePreset(_ updated: FanPreset, now: Date = Date()) throws -> FanPreset {
        let trimmed = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FanControlError.invalidPresetName
        }

        return try state.withLock { state in
            guard let index = state.presets.firstIndex(where: { $0.id == updated.id }) else {
                throw FanControlError.presetNotFound(updated.id)
            }

            let existing = state.presets[index]
            if existing.isBuiltIn && existing.mode != updated.mode {
                throw FanControlError.cannotModifyBuiltInPresetMode
            }

            let sanitizedMode: FanPresetMode
            switch updated.mode {
            case .auto, .fullBlast:
                sanitizedMode = updated.mode
            case .custom(let spec):
                sanitizedMode = .custom(spec.clamped(to: state.hardwareProfile))
            case .curve(let spec):
                sanitizedMode = .curve(spec.normalized())
            }

            var replacement = FanPreset(
                id: existing.id,
                name: trimmed,
                icon: updated.icon.isEmpty ? existing.icon : updated.icon,
                mode: existing.isBuiltIn ? existing.mode : sanitizedMode,
                isBuiltIn: existing.isBuiltIn,
                sortOrder: updated.sortOrder,
                createdAt: existing.createdAt,
                updatedAt: now
            )

            var nextList = state.presets
            nextList[index] = replacement
            nextList = Self.normalized(nextList, now: now)
            try Self.persist(nextList, to: fileURL, directoryURL: directoryURL)
            state.presets = nextList
            replacement = nextList.first { $0.id == replacement.id } ?? replacement
            return replacement
        }
    }

    /// Duplicates any preset (built-in or custom) into a new editable custom preset.
    @discardableResult
    public func duplicatePreset(id: UUID, newName: String? = nil, now: Date = Date()) throws -> FanPreset {
        let (source, activeProfile) = state.withLock { state in
            (state.presets.first { $0.id == id }, state.hardwareProfile)
        }
        guard let source else {
            throw FanControlError.presetNotFound(id)
        }

        let targetName: String
        if let customName = newName?.trimmingCharacters(in: .whitespacesAndNewlines), !customName.isEmpty {
            targetName = customName
        } else {
            targetName = MacFanCurveL10n.format("preset.duplicate.name_format", source.localizedDisplayName)
        }

        let copiedMode: FanPresetMode
        switch source.mode {
        case .auto:
            copiedMode = .custom(.linked(rpm: activeProfile.commonMinRPM))
        case .fullBlast:
            copiedMode = .custom(.linked(rpm: activeProfile.commonMaxRPM))
        case .custom(let spec):
            copiedMode = .custom(spec)
        case .curve(let spec):
            copiedMode = .curve(spec.normalized())
        }

        return try createPreset(name: targetName, icon: source.icon, mode: copiedMode, now: now)
    }

    /// Deletes a custom preset. Built-in Auto and Full Blast presets cannot be deleted.
    public func deletePreset(id: UUID, now: Date = Date()) throws {
        try state.withLock { state in
            guard let index = state.presets.firstIndex(where: { $0.id == id }) else {
                throw FanControlError.presetNotFound(id)
            }
            if state.presets[index].isBuiltIn {
                throw FanControlError.cannotDeleteBuiltInPreset
            }
            var nextList = state.presets
            nextList.remove(at: index)
            nextList = Self.normalized(nextList, now: now)
            try Self.persist(nextList, to: fileURL, directoryURL: directoryURL)
            state.presets = nextList
        }
    }

    /// Reorders presets according to the supplied ID order (any omitted IDs are appended in their previous order).
    public func reorderPresets(orderedIDs: [UUID], now: Date = Date()) throws {
        try state.withLock { state in
            let byID = Dictionary(uniqueKeysWithValues: state.presets.map { ($0.id, $0) })
            var reordered: [FanPreset] = []
            var seen = Set<UUID>()

            for id in orderedIDs {
                if let item = byID[id], seen.insert(id).inserted {
                    reordered.append(item)
                }
            }
            for item in state.presets where seen.insert(item.id).inserted {
                reordered.append(item)
            }

            for idx in reordered.indices {
                reordered[idx].sortOrder = idx
                reordered[idx].updatedAt = now
            }

            try Self.persist(reordered, to: fileURL, directoryURL: directoryURL)
            state.presets = reordered
        }
    }

    /// SwiftUI `onMove`-compatible reorder helper.
    public func movePresets(fromOffsets source: IndexSet, toOffset destination: Int, now: Date = Date()) throws {
        let currentIDs = state.withLock { $0.presets.map(\.id) }
        var reordered = currentIDs
        let moving = source.sorted().compactMap { $0 < reordered.count ? reordered[$0] : nil }
        for index in source.sorted(by: >) where index < reordered.count {
            reordered.remove(at: index)
        }
        let adjustedDestination = destination - source.filter { $0 < destination }.count
        let clampedDestination = min(max(adjustedDestination, 0), reordered.count)
        reordered.insert(contentsOf: moving, at: clampedDestination)
        try reorderPresets(orderedIDs: reordered, now: now)
    }

    /// Resets the preset list back to defaults seeded for the specified hardware profile.
    public func resetToDefaults(hardwareProfile overrideProfile: HardwareProfile? = nil, now: Date = Date()) throws {
        try state.withLock { state in
            let profile = overrideProfile ?? state.hardwareProfile
            let defaults = FanPreset.defaultSeededPresets(for: profile, now: now)
            try Self.persist(defaults, to: fileURL, directoryURL: directoryURL)
            state.hardwareProfile = profile
            state.presets = defaults
        }
    }

    /// Reloads presets from disk.
    public func reload() throws {
        let data = try Data(contentsOf: fileURL)
        let decoded = try Self.makeDecoder().decode([FanPreset].self, from: data)
        let normalized = Self.normalized(decoded)
        state.withLock { $0.presets = normalized }
    }

    // MARK: - Persistence Helpers

    private static func loadOrSeed(
        fileURL: URL,
        directoryURL: URL,
        hardwareProfile: HardwareProfile
    ) -> [FanPreset] {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                let decoded = try makeDecoder().decode([FanPreset].self, from: data)
                let ensured = ensureBuiltIns(in: decoded, hasFans: hardwareProfile.hasFans)
                if ensured != decoded {
                    try? persist(ensured, to: fileURL, directoryURL: directoryURL)
                }
                return ensured
            } catch {
                // Preserve corrupted file for diagnostics before re-seeding cleanly.
                let stamp = Int(Date().timeIntervalSince1970)
                let backupURL = fileURL.appendingPathExtension("corrupted.\(stamp)")
                try? fm.moveItem(at: fileURL, to: backupURL)
            }
        }

        let seeded = FanPreset.defaultSeededPresets(for: hardwareProfile)
        try? persist(seeded, to: fileURL, directoryURL: directoryURL)
        return seeded
    }

    private static func ensureBuiltIns(
        in presets: [FanPreset],
        hasFans: Bool = true,
        now: Date = Date()
    ) -> [FanPreset] {
        var result = presets
        if !result.contains(where: { $0.id == FanPreset.autoPresetID || ($0.isBuiltIn && $0.mode == .auto) }) {
            result.insert(FanPreset.builtInAuto(sortOrder: 0, now: now), at: 0)
        }
        if hasFans,
           !result.contains(where: { $0.id == FanPreset.fullBlastPresetID || ($0.isBuiltIn && $0.mode == .fullBlast) })
        {
            result.append(FanPreset.builtInFullBlast(sortOrder: result.count, now: now))
        }
        return normalized(result, now: now)
    }

    private static func normalized(_ presets: [FanPreset], now: Date = Date()) -> [FanPreset] {
        var sorted = presets.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }
        for idx in sorted.indices {
            sorted[idx].sortOrder = idx
        }
        return sorted
    }

    private static func persist(_ presets: [FanPreset], to fileURL: URL, directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(presets)
        try data.write(to: fileURL, options: [.atomic])
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

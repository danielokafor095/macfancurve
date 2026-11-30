import Foundation
import os

/// Thread-safe JSON store for `AppPreferences` (`preferences.json`) with atomic writes.
public final class PreferencesStore: Sendable {
    public let directoryURL: URL
    public let fileURL: URL

    private let state: OSAllocatedUnfairLock<AppPreferences>

    public init(directoryURL: URL = MacFanCurveIdentifiers.defaultApplicationSupportURL) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent(MacFanCurveIdentifiers.preferencesFileName)

        let initial = Self.loadOrCreateDefault(fileURL: fileURL, directoryURL: directoryURL)
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public var preferences: AppPreferences {
        state.withLock { $0 }
    }

    public func save(_ newPreferences: AppPreferences) throws {
        let sanitized = newPreferences.validated()
        try state.withLock { current in
            try Self.persist(sanitized, to: fileURL, directoryURL: directoryURL)
            current = sanitized
        }
    }

    @discardableResult
    public func update(_ transform: (inout AppPreferences) -> Void) throws -> AppPreferences {
        try state.withLockUnchecked { current in
            var copy = current
            transform(&copy)
            let sanitized = copy.validated()
            try Self.persist(sanitized, to: fileURL, directoryURL: directoryURL)
            current = sanitized
            return sanitized
        }
    }

    public func resetToDefaults() throws {
        try save(.default)
    }

    public func reload() throws {
        let data = try Data(contentsOf: fileURL)
        let decoded = try Self.makeDecoder().decode(AppPreferences.self, from: data).validated()
        state.withLock { $0 = decoded }
    }

    private static func loadOrCreateDefault(fileURL: URL, directoryURL: URL) -> AppPreferences {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                return try makeDecoder().decode(AppPreferences.self, from: data).validated()
            } catch {
                let stamp = Int(Date().timeIntervalSince1970)
                let backupURL = fileURL.appendingPathExtension("corrupted.\(stamp)")
                try? fm.moveItem(at: fileURL, to: backupURL)
            }
        }
        let defaults = AppPreferences.default
        try? persist(defaults, to: fileURL, directoryURL: directoryURL)
        return defaults
    }

    private static func persist(_ preferences: AppPreferences, to fileURL: URL, directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(preferences)
        try data.write(to: fileURL, options: [.atomic])
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }
}

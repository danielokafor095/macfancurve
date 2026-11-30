import Foundation
import os

struct CachedFanHardwareMetadata: Sendable {
    let index: Int
    let rawLabel: String
    let minRPM: Int
    let maxRPM: Int
    let actualKey: String
    let targetKey: String
    let modeKey: String
}

/// Rootless fan and temperature telemetry reading helpers for `LiveSMCProvider`.
extension LiveSMCProvider {
    func readFanCountInternal() throws -> Int {
        if let cachedCount = fanHardwareCache.withLock({ $0.fanCount }) {
            return cachedCount
        }
        let discovered: Int
        do {
            discovered = Int(try readUInt8("FNum"))
        } catch SMCError.keyNotFound {
            // Fanless Apple Silicon Macs (MacBook Air M1–M4) may omit FNum (0x84) instead of returning 0.
            discovered = 0
        }
        fanHardwareCache.withLock { state in
            state.fanCount = discovered
            if discovered == 0 {
                state.metadata = []
            }
        }
        return discovered
    }

    func invalidateFanHardwareCache() {
        fanHardwareCache.withLock { $0 = FanHardwareCache() }
    }

    func readFansInternal() throws -> [SMCFanReading] {
        let count = try readFanCountInternal()
        guard count > 0 else {
            return []
        }

        let staticFans = try resolvedFanHardwareMetadata(fanCount: count)
        var readings: [SMCFanReading] = []
        readings.reserveCapacity(staticFans.count)

        for meta in staticFans {
            let actual = try Self.safeRoundedInt(readDouble(meta.actualKey), key: meta.actualKey)
            let target = try Self.safeRoundedInt(readDouble(meta.targetKey), key: meta.targetKey)
            let modeByte = (try? readUInt8(meta.modeKey)) ?? 0
            // 0 = Auto, 1 = Manual, 3 = System (thermalmonitord Auto). Treat 0 and 3 as Auto.
            let isManual = (modeByte == 1)

            readings.append(
                SMCFanReading(
                    index: meta.index,
                    label: meta.rawLabel,
                    actualRPM: max(0, actual),
                    minRPM: meta.minRPM,
                    maxRPM: meta.maxRPM,
                    targetRPM: max(0, target),
                    isManual: isManual
                )
            )
        }
        return readings
    }

    private func resolvedFanHardwareMetadata(fanCount count: Int) throws -> [CachedFanHardwareMetadata] {
        if let cached = fanHardwareCache.withLock({ state -> [CachedFanHardwareMetadata]? in
            guard let metadata = state.metadata, metadata.count == count else {
                return nil
            }
            return metadata
        }) {
            return cached
        }

        var metadata: [CachedFanHardwareMetadata] = []
        metadata.reserveCapacity(count)
        for idx in 0..<count {
            let rawMin = try Self.safeRoundedInt(readDouble("F\(idx)Mn"), key: "F\(idx)Mn")
            let rawMax = try Self.safeRoundedInt(readDouble("F\(idx)Mx"), key: "F\(idx)Mx")
            let minRPM = max(0, rawMin)
            let maxRPM = max(minRPM, rawMax)
            let rawLabel = readOptionalFanIDLabel(index: idx) ?? Self.defaultFanLabel(index: idx, totalCount: count)
            metadata.append(
                CachedFanHardwareMetadata(
                    index: idx,
                    rawLabel: rawLabel,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    actualKey: "F\(idx)Ac",
                    targetKey: "F\(idx)Tg",
                    modeKey: "F\(idx)Md"
                )
            )
        }

        let frozenMetadata = metadata
        fanHardwareCache.withLock { state in
            state.fanCount = count
            state.metadata = frozenMetadata
        }
        return frozenMetadata
    }

    func readTemperaturesInternal(mode: SMCThermalReadMode = .full) -> [SMCTemperatureReading] {
        let catalog = resolvedThermalCatalog()
        let cacheSnapshot = thermalCatalogCache.withLock { state in
            (hasFull: state.hasCompletedFullRead, lastByKey: state.lastCelsiusByKey)
        }

        switch mode {
        case .full:
            return readAllTemperaturesAndRefreshCache(catalog: catalog)

        case .essential(let additionalKinds):
            guard cacheSnapshot.hasFull else {
                return readAllTemperaturesAndRefreshCache(catalog: catalog)
            }

            var activeKinds: Set<SMCTemperatureReading.Kind> = [.cpu, .gpu]
            activeKinds.formUnion(additionalKinds)
            if !catalog.contains(where: { $0.kind == .cpu || $0.kind == .gpu }) {
                activeKinds.insert(.soc)
            }

            var results: [SMCTemperatureReading] = []
            results.reserveCapacity(catalog.count)
            var freshActiveValues: [String: Double] = [:]

            for spec in catalog {
                if activeKinds.contains(spec.kind) {
                    do {
                        let value = try readDouble(spec.key)
                        if value.isFinite && value > 5.0 && value < 125.0 {
                            results.append(
                                SMCTemperatureReading(id: spec.key, name: spec.name, kind: spec.kind, celsius: value)
                            )
                            freshActiveValues[spec.key] = value
                        }
                    } catch {
                        continue
                    }
                } else if let cachedCelsius = cacheSnapshot.lastByKey[spec.key] {
                    results.append(
                        SMCTemperatureReading(id: spec.key, name: spec.name, kind: spec.kind, celsius: cachedCelsius)
                    )
                }
            }

            if !freshActiveValues.isEmpty {
                let updatedActiveValues = freshActiveValues
                thermalCatalogCache.withLock { state in
                    for (key, value) in updatedActiveValues {
                        state.lastCelsiusByKey[key] = value
                    }
                }
            }
            return results
        }
    }

    private func readAllTemperaturesAndRefreshCache(
        catalog: [AppleSiliconThermalSensors.Spec]
    ) -> [SMCTemperatureReading] {
        var results: [SMCTemperatureReading] = []
        results.reserveCapacity(catalog.count)
        var freshByKey: [String: Double] = [:]
        freshByKey.reserveCapacity(catalog.count)

        for spec in catalog {
            do {
                let value = try readDouble(spec.key)
                if value.isFinite && value > 5.0 && value < 125.0 {
                    results.append(
                        SMCTemperatureReading(id: spec.key, name: spec.name, kind: spec.kind, celsius: value)
                    )
                    freshByKey[spec.key] = value
                }
            } catch {
                continue
            }
        }

        let updatedByKey = freshByKey
        thermalCatalogCache.withLock { state in
            state.lastCelsiusByKey = updatedByKey
            state.hasCompletedFullRead = true
        }
        return results
    }

    func readDouble(_ key: String) throws -> Double {
        let (info, bytes) = try transport.readRawBytes(for: key)
        return try SMCDataCodec.decodeDouble(key: key, dataType: info.dataType, bytes: bytes)
    }

    func readUInt8(_ key: String) throws -> UInt8 {
        let (info, bytes) = try transport.readRawBytes(for: key)
        return try SMCDataCodec.decodeUInt8(key: key, dataType: info.dataType, bytes: bytes)
    }

    func readOptionalUInt8(_ key: String) throws -> UInt8? {
        do {
            return try readUInt8(key)
        } catch SMCError.keyNotFound {
            return nil
        }
    }

    private func readOptionalFanIDLabel(index: Int) -> String? {
        guard let (info, bytes) = try? transport.readRawBytes(for: "F\(index)ID") else {
            return nil
        }
        return SMCDataCodec.decodeFanIDLabel(dataType: info.dataType, bytes: bytes)
    }

    private static func defaultFanLabel(index: Int, totalCount: Int) -> String {
        switch totalCount {
        case 1:
            return "Main"
        case 2:
            return index == 0 ? "Left side" : "Right side"
        default:
            return "Fan \(index + 1)"
        }
    }

    private func resolvedThermalCatalog() -> [AppleSiliconThermalSensors.Spec] {
        let activeLanguage = SMCLocalization.resolveLanguage()
        let cached: (specs: [AppleSiliconThermalSensors.Spec]?, pairs: [(key: String, kind: SMCTemperatureReading.Kind)]?) = thermalCatalogCache.withLock { state in
            if state.language == activeLanguage, let specs = state.specs {
                return (specs, state.keyPairs)
            }
            return (nil, state.keyPairs)
        }
        if let specs = cached.specs {
            return specs
        }
        let pairs = cached.pairs ?? AppleSiliconThermalSensors.discoverKeyPairs(using: transport)
        let named = AppleSiliconThermalSensors.buildNamedSpecs(from: pairs)
        return thermalCatalogCache.withLock { state in
            if state.keyPairs == nil {
                state.keyPairs = pairs
            }
            state.language = activeLanguage
            state.specs = named
            return named
        }
    }

    private static func safeRoundedInt(_ value: Double, key: String) throws -> Int {
        guard value.isFinite, value >= Double(Int.min), value <= Double(Int.max) else {
            let l10n = SMCLocalization.localizedTable()
            throw SMCError.invalidValue(String(format: l10n.nonFiniteValueFormat, key))
        }
        return Int(value.rounded())
    }
}

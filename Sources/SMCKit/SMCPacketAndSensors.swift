import Foundation

/// Low-level 80-byte AppleSMC `SMCKeyData_t` packet layout (matches `AppleSMCKeysEndpoint` ABI on arm64 macOS).
struct SMCKeyDataPacket {
    static let byteCount = 80

    static let cmdReadBytes: UInt8 = 5
    static let cmdWriteBytes: UInt8 = 6
    static let cmdReadIndex: UInt8 = 8
    static let cmdGetKeyInfo: UInt8 = 9

    static let resultSuccess: UInt8 = 0
    static let resultKeyNotFound: UInt8 = 0x84
    static let resultNotWritable: UInt8 = 0x82

    var storage = [UInt8](repeating: 0, count: byteCount)

    var key: UInt32 {
        get { readUInt32(at: 0) }
        set { writeUInt32(newValue, at: 0) }
    }

    var keyInfoDataSize: UInt32 {
        get { readUInt32(at: 28) }
        set { writeUInt32(newValue, at: 28) }
    }

    var keyInfoDataType: UInt32 {
        get { readUInt32(at: 32) }
        set { writeUInt32(newValue, at: 32) }
    }

    var keyInfoDataAttributes: UInt8 {
        get { storage[36] }
        set { storage[36] = newValue }
    }

    var result: UInt8 {
        get { storage[40] }
        set { storage[40] = newValue }
    }

    var status: UInt8 {
        get { storage[41] }
        set { storage[41] = newValue }
    }

    var data8: UInt8 {
        get { storage[42] }
        set { storage[42] = newValue }
    }

    var data32: UInt32 {
        get { readUInt32(at: 44) }
        set { writeUInt32(newValue, at: 44) }
    }

    func payloadBytes(count: Int) -> [UInt8] {
        let clamped = min(max(count, 0), 32)
        return Array(storage[48..<(48 + clamped)])
    }

    mutating func setPayloadBytes(_ bytes: [UInt8]) {
        for idx in 0..<32 {
            storage[48 + idx] = idx < bytes.count ? bytes[idx] : 0
        }
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        UInt32(storage[offset])
            | (UInt32(storage[offset + 1]) << 8)
            | (UInt32(storage[offset + 2]) << 16)
            | (UInt32(storage[offset + 3]) << 24)
    }

    private mutating func writeUInt32(_ value: UInt32, at offset: Int) {
        storage[offset] = UInt8(value & 0xFF)
        storage[offset + 1] = UInt8((value >> 8) & 0xFF)
        storage[offset + 2] = UInt8((value >> 16) & 0xFF)
        storage[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}

/// Multi-generation Apple Silicon (M1/M2/M3/M4+) temperature sensor discovery, whitelisted classification, and fallback catalog.
enum AppleSiliconThermalSensors {
    struct Spec: Sendable, Equatable {
        let key: String
        let name: String
        let kind: SMCTemperatureReading.Kind
    }

    /// Explicitly whitelisted chassis proximity keys (`TW0P` AirPort, `TPSP` Power Supply).
    /// Never wildcard `TW*` or `TP*` so PMU die mirrors (`TPD0..f`), `TPMP`, and noisy keys stay excluded.
    private static let explicitAmbientKeys: Set<String> = [
        "TW0P", "TPSP",
    ]

    /// Undocumented M3 Pro `Ta*` duplicates (`TaLW`/`TaRW` mirror `TaLT`/`TaRT`; `TaTP` mirrors `TaLP`/`TPSP`)
    /// excluded so generic `Chassis Sensor N` / `机身传感器 N` fallback rows do not clutter `.ambient`.
    private static let excludedRedundantTaKeys: Set<String> = [
        "TaLW", "TaRW", "TaTP",
    ]

    /// Strict case-sensitive key whitelist for Apple Silicon SMC thermal keys.
    /// Deliberately excludes `TCMz` (SoC instantaneous peak + guardband), firmware control-loop setpoints (`Tf*`),
    /// virtual constants (`TV*`), zeroed/unused sensors (`Tz*`, `Ta0*`), battery gas-gauge `ioft` keys (`TG*`),
    /// and VR/PMU/board keys (`TD*`, `TPD*`, `Th*`, etc.).
    /// `TCMb` is kept strictly as a last-resort `.soc` fallback when zero real CPU core sensors exist.
    static func candidateKind(forKey key: String) -> SMCTemperatureReading.Kind? {
        let bytes = Array(key.utf8)
        guard bytes.count == 4, bytes[0] == 0x54 /* 'T' */ else {
            return nil
        }

        if key == "TCMb" {
            return .soc
        }
        if explicitAmbientKeys.contains(key) {
            return .ambient
        }

        switch bytes[1] {
        case 0x70 /* 'p' */, 0x65 /* 'e' */:
            // Tp* (P-cores M1-M4 + E-cores M1/M2) and Te* (E-cores M3-M4)
            return .cpu
        case 0x67 /* 'g' */:
            // Lowercase Tg* GPU clusters only (strictly excludes uppercase TG* battery gas-gauge keys)
            return .gpu
        case 0x42 /* 'B' */:
            // TB*T battery thermistors
            return bytes[3] == 0x54 /* 'T' */ ? .battery : nil
        case 0x48 /* 'H' */:
            // Uppercase TH* NAND/SSD sensors only (strictly excludes lowercase Th* heatsink keys)
            return .storage
        case 0x73 /* 's' */:
            // Ts*P palm rest sensors only (excludes Ts00..Ts0i skin sensors)
            return bytes[3] == 0x50 /* 'P' */ ? .ambient : nil
        case 0x61 /* 'a' */:
            // Ta + ASCII letter airflow/inlet sensors across M1-M4+ Macs (TaLP/TaRF/TaLT/TaRT/TaLF/TaRP/TaLC/TaRC);
            // strictly excludes Ta0*/Ta1* and undocumented M3 Pro duplicates (TaLW/TaRW/TaTP).
            return (isASCIILetter(bytes[2]) && !excludedRedundantTaKeys.contains(key)) ? .ambient : nil
        default:
            return nil
        }
    }

    /// Only calibrated floating-point (`flt `) or fixed-point (`sp78`) keys qualify as valid temperature readings.
    static func isSupportedTemperatureDataType(_ dataType: SMCFourCC) -> Bool {
        dataType == SMCDataCodec.typeFloat || dataType == SMCDataCodec.typeSP78
    }

    /// Classifies an SMC key using both its key pattern and verified SMC data type.
    static func classify(key: String, dataType: SMCFourCC) -> SMCTemperatureReading.Kind? {
        guard isSupportedTemperatureDataType(dataType) else { return nil }
        return candidateKind(forKey: key)
    }

    /// Runs 1-time `#KEY` enumeration through `transport`, returning filtered `(key, kind)` pairs
    /// (falling back to `fallbackPairs` if enumeration is unavailable).
    static func discoverKeyPairs(using transport: any SMCKeyTransport) -> [(key: String, kind: SMCTemperatureReading.Kind)] {
        guard let allKeys = try? transport.enumerateAllKeys(), !allKeys.isEmpty else {
            return fallbackPairs
        }

        var seen = Set<String>()
        var matches: [(key: String, kind: SMCTemperatureReading.Kind)] = []

        for key in allKeys {
            guard seen.insert(key).inserted else { continue }
            guard let candidate = candidateKind(forKey: key) else { continue }
            guard let info = try? transport.keyInfo(for: key),
                  isSupportedTemperatureDataType(info.dataType)
            else {
                continue
            }
            matches.append((key: key, kind: candidate))
        }

        let readTemperature: (String) -> Double? = { key in
            guard let (info, bytes) = try? transport.readRawBytes(for: key),
                  isSupportedTemperatureDataType(info.dataType),
                  let value = try? SMCDataCodec.decodeDouble(key: key, dataType: info.dataType, bytes: bytes),
                  value.isFinite, value > 5.0, value < 125.0
            else {
                return nil
            }
            return value
        }

        let filtered = filterDerivedSensorVariants(from: matches, readTemperature: readTemperature)
        return filtered.isEmpty ? fallbackPairs : filtered
    }

    static func discoverCatalog(using transport: any SMCKeyTransport) -> [Spec] {
        buildNamedSpecs(from: discoverKeyPairs(using: transport))
    }

    /// Deterministically orders and labels discovered sensors in the active language (`SMCLocalization.supportedLanguages`).
    static func buildNamedSpecs(from matches: [(key: String, kind: SMCTemperatureReading.Kind)]) -> [Spec] {
        let sorted = matches.sorted { lhs, rhs in
            let lRank = sortRank(for: lhs.kind, key: lhs.key)
            let rRank = sortRank(for: rhs.kind, key: rhs.key)
            if lRank != rRank { return lRank < rRank }
            return lhs.key < rhs.key
        }

        let hasECoreKeys = sorted.contains { $0.key.hasPrefix("Te") }
        var pIndex = 0, eIndex = 0, gIndex = 0, bIndex = 0, sIndex = 0, aIndex = 0

        return sorted.map { entry in
            if let known = SMCLocalization.localizedKnownSensorName(forKey: entry.key) {
                return Spec(key: entry.key, name: known, kind: entry.kind)
            }
            let name: String
            switch entry.kind {
            case .soc:
                name = SMCLocalization.localizedDynamicSensorName(kind: .soc, key: entry.key, index: 0)
            case .cpu:
                if entry.key.hasPrefix("Te") {
                    eIndex += 1
                    name = SMCLocalization.localizedDynamicSensorName(
                        kind: .cpu, key: entry.key, index: eIndex, isECore: true, hasECoreKeys: hasECoreKeys
                    )
                } else {
                    pIndex += 1
                    name = SMCLocalization.localizedDynamicSensorName(
                        kind: .cpu, key: entry.key, index: pIndex, isECore: false, hasECoreKeys: hasECoreKeys
                    )
                }
            case .gpu:
                gIndex += 1
                name = SMCLocalization.localizedDynamicSensorName(kind: .gpu, key: entry.key, index: gIndex)
            case .battery:
                bIndex += 1
                name = SMCLocalization.localizedDynamicSensorName(kind: .battery, key: entry.key, index: bIndex)
            case .storage:
                sIndex += 1
                name = SMCLocalization.localizedDynamicSensorName(kind: .storage, key: entry.key, index: sIndex)
            case .ambient:
                aIndex += 1
                name = SMCLocalization.localizedDynamicSensorName(kind: .ambient, key: entry.key, index: aIndex)
            case .other:
                name = entry.key
            }
            return Spec(key: entry.key, name: name, kind: entry.kind)
        }
    }

    /// Curated multi-generation M1/M2/M3/M4 fallback catalog used only when `#KEY` enumeration is unavailable.
    static var fallbackCatalog: [Spec] {
        buildNamedSpecs(from: fallbackPairs)
    }

    private static let fallbackPairs: [(key: String, kind: SMCTemperatureReading.Kind)] = {
        let keys: [String] = [
            "TCMb",
            "Tp2a", "Tp3a", "Tp4a", "Tp5a", "Tp7a", "Tp8a", "Tp9a", "Te0a", "Te3a",
            "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X",
            "Tp0b", "Tp1h", "Tp1l", "Tp1p", "Tp1t",
            "Tp04", "Tp0C", "Tp0K", "Tp0R", "Tp0U", "Tp0a", "Tp0g", "Tp0m", "Tp0u", "Tp0y",
            "Tp16", "Tp1E", "Tp1I", "Tp1Q", "Te04", "Te0G", "Te0R",
            "Tg00", "Tg04", "Tg05", "Tg0C", "Tg0D", "Tg0K", "Tg0L", "Tg0T", "Tg0U",
            "Tg0f", "Tg0j", "Tg0u", "Tg12", "Tg1A", "Tg1k",
            "TB0T", "TB1T", "TB2T",
            "TH0a", "TH0b", "TH0x",
            "TW0P", "TPSP", "Ts0P", "Ts1P",
            "TaLP", "TaLF", "TaLC", "TaRF", "TaRP", "TaRC", "TaLT", "TaRT",
        ]
        return keys.compactMap { key in candidateKind(forKey: key).map { (key: key, kind: $0) } }
    }()

    // MARK: - Private Helpers

    private static func sortRank(for kind: SMCTemperatureReading.Kind, key: String) -> Int {
        switch kind {
        case .soc: return 0
        case .cpu: return key.hasPrefix("Tp") ? 1 : 2
        case .gpu: return 3
        case .battery: return 4
        case .storage: return 5
        case .ambient: return 6
        case .other: return 7
        }
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }
}

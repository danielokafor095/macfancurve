import Foundation

/// Multi-generation Apple Silicon SMC derived-channel deduplication helpers (Rule A: M1 4-variant stems;
/// Rule B: M3/M4+ base-62 triplets, pairs, and interior triplet recovery inside mixed cluster-peak runs).
extension AppleSiliconThermalSensors {
    /// Deduplicates Apple Silicon derived offset/guardband/peak SMC channels across M1, M1 Pro/Max, M2, M3, M4+ chips:
    /// - **Rule A (M1 base 4-variant stems, e.g. `Tp2a/b/x/z`, `Te0a/b/x/z`)**: keeps ONLY `*a` (unbiased filtered core temp)
    ///   and strips `*b` (+7–10°C offset), `*x` (quantized peak), and `*z` (+12–20°C guardband).
    /// - **Rule B (M3/M4+ base-62 consecutive triplets/pairs, e.g. `Tp04/05/06`, `Te04/05/06`, `Tg04/05`)**:
    ///   keeps ONLY `Col 0` (unbiased base filtered channel matching IOHID `PMU tdie`), stripping `Col 1` (+5.8–9.3°C offset),
    ///   `Col 2` (`1/64°C` quantized instant peak), and cluster-peak pairs/strays (e.g. `Tp3O/3P..3X`, `Te0P/0Q`, `Te0U/0V`).
    ///   Inside non-multiple-of-3 runs of length `>= 5` (e.g. M3 Pro `Te0P..Te0V` = `[pair + triplet + pair]`),
    ///   validates and recovers genuine interior Col-0 triplets (`Te0R`) using structural + value-step checks.
    /// - **Spaced-key chips (M1 Pro/Max `Tp01/05/09/0D...`, M2 `Tp1h/1l/1p/1t`)**: preserves all valid spaced keys intact.
    static func filterDerivedSensorVariants(
        from matches: [(key: String, kind: SMCTemperatureReading.Kind)],
        readTemperature: ((String) -> Double?)? = nil
    ) -> [(key: String, kind: SMCTemperatureReading.Kind)] {
        var result: [(key: String, kind: SMCTemperatureReading.Kind)] = []
        var byPrefix: [String: [(key: String, kind: SMCTemperatureReading.Kind)]] = [:]

        for entry in matches {
            let prefix = String(entry.key.prefix(2))
            if prefix == "Tp" || prefix == "Te" || prefix == "Tg" {
                byPrefix[prefix, default: []].append(entry)
            } else {
                result.append(entry)
            }
        }

        for prefix in ["Tp", "Te", "Tg"] {
            guard let entries = byPrefix[prefix], !entries.isEmpty else { continue }
            let kindByKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.kind) })
            let keptKeys = filterPrefixKeys(entries.map(\.key), prefix: prefix, readTemperature: readTemperature)
            for key in keptKeys {
                if let kind = kindByKey[key] {
                    result.append((key: key, kind: kind))
                }
            }
        }

        return result
    }

    // MARK: - Private Deduplication Engine

    private static let fourVariantSuffixBytes: Set<UInt8> = [
        0x61, // 'a' (real filtered core temperature)
        0x62, // 'b' (+7..10°C fixed offset)
        0x78, // 'x' (quantized instant peak)
        0x7A, // 'z' (+12..20°C guardband peak)
    ]

    private static func filterPrefixKeys(
        _ keys: [String],
        prefix: String,
        readTemperature: ((String) -> Double?)?
    ) -> [String] {
        // Rule A: M1 base 4-variant stems (`Tp[0-9][abxz]`, `Te[0-9][abxz]`, `Tg[0-9][abxz]`).
        var stems: [String: [String]] = [:]
        for key in keys {
            stems[String(key.prefix(3)), default: []].append(key)
        }

        var fourVariantStems = Set<String>()
        for (stem, stemKeys) in stems {
            guard stemKeys.count >= 2 else { continue }
            let suffixBytes = Set(stemKeys.compactMap { $0.utf8.last })
            if suffixBytes.contains(0x61 /* 'a' */), suffixBytes.isSubset(of: fourVariantSuffixBytes) {
                fourVariantStems.insert(stem)
            }
        }

        let afterRuleA: [String]
        if !fourVariantStems.isEmpty {
            var kept: [String] = []
            for (stem, stemKeys) in stems {
                if fourVariantStems.contains(stem) {
                    if let aKey = stemKeys.first(where: { $0.utf8.last == 0x61 /* 'a' */ }) {
                        kept.append(aKey)
                    }
                } else {
                    for key in stemKeys {
                        guard !isStandaloneM1PeakOrGuardbandKey(key, prefix: prefix) else { continue }
                        let last = key.utf8.last ?? 0
                        // Inside a 4-variant prefix, skip orphaned `*b`/`*x`/`*z` stems lacking `*a`.
                        if last == 0x62 || last == 0x78 || last == 0x7A {
                            continue
                        }
                        kept.append(key)
                    }
                }
            }
            afterRuleA = kept
        } else {
            afterRuleA = keys
        }

        // Rule B: Apple base-62 consecutive triplet / pair channels (M3 / M4 / A18 Pro+).
        var indexed: [(key: String, index: Int)] = []
        var nonBase62: [String] = []
        for key in afterRuleA {
            if let idx = base62SuffixIndex(for: key) {
                indexed.append((key: key, index: idx))
            } else {
                nonBase62.append(key)
            }
        }
        indexed.sort { $0.index < $1.index }

        var runs: [[(key: String, index: Int)]] = []
        for item in indexed {
            if var lastRun = runs.last, let prev = lastRun.last, item.index == prev.index + 1 {
                lastRun.append(item)
                runs[runs.count - 1] = lastRun
            } else {
                runs.append([item])
            }
        }

        let tripletRuns = runs.filter { $0.count >= 3 }
        if !tripletRuns.isEmpty {
            // Triplet-structured chip (e.g. M3/M4 `Tp*`/`Te*`): take Col-0 heads from exact triplet runs
            // (len 3, 6, 9...) and recover genuine interior Col-0 triplets embedded inside mixed cluster-peak
            // runs of length >= 5 (e.g. Mac15,6 `Te0P..Te0V` = `[pair Te0P/0Q] + [triplet Te0R/0S/0T] + [pair Te0U/0V]`).
            let exactTripletRuns = runs.filter { $0.count >= 3 && $0.count % 3 == 0 }
            var selected: [String] = []
            if !exactTripletRuns.isEmpty {
                for run in runs {
                    if run.count >= 3 && run.count % 3 == 0 {
                        for offset in stride(from: 0, to: run.count, by: 3) {
                            selected.append(run[offset].key)
                        }
                    } else if run.count >= 5 {
                        selected.append(contentsOf: extractInteriorTripletHeads(from: run, readTemperature: readTemperature))
                    }
                }
            } else {
                for run in tripletRuns {
                    if run.count >= 5 && run.count % 3 != 0 {
                        let interior = extractInteriorTripletHeads(from: run, readTemperature: readTemperature)
                        if !interior.isEmpty {
                            selected.append(contentsOf: interior)
                            continue
                        }
                    }
                    selected.append(run[0].key)
                }
            }
            return selected
        }

        let pairOrLongerRuns = runs.filter { $0.count >= 2 }
        if !pairOrLongerRuns.isEmpty {
            // Pair-structured prefix (e.g. M3/M4 `Tg*` GPU [Col-0, Col-1] pairs).
            var selected: [String] = []
            let dropIsolatedStrays = pairOrLongerRuns.count >= 2 || runs.count == 1
            for run in runs {
                if run.count >= 2 {
                    if run.count % 2 == 0 {
                        for offset in stride(from: 0, to: run.count, by: 2) {
                            selected.append(run[offset].key)
                        }
                    } else {
                        selected.append(run[0].key)
                    }
                } else if !dropIsolatedStrays {
                    let key = run[0].key
                    if !isStandaloneM1PeakOrGuardbandKey(key, prefix: prefix) {
                        selected.append(key)
                    }
                }
            }
            return selected
        }

        // Spaced-key prefix (e.g. M1 Pro/Max `Tp01/05/09/0D...`, M2 `Tp1h/1l/1p/1t`, `Tg05/0D/0L/0T`).
        var selected = indexed.map(\.key) + nonBase62
        selected.removeAll { isStandaloneM1PeakOrGuardbandKey($0, prefix: prefix) }
        return selected
    }

    /// Detects genuine `[Col-0, Col-1, Col-2]` diode triplets inside non-multiple-of-3 runs of length `>= 5`
    /// (such as M3 Pro `Te0P..Te0V` = `[pair Te0P/0Q] + [triplet Te0R/0S/0T] + [pair Te0U/0V]`,
    /// or length-5 `[pair + triplet]` / `[triplet + pair]` blocks).
    ///
    /// Enforces structural block alignment (`idx != 1` and `trailingCount != 1`) plus boundary physics:
    /// - Core triplet: `col1 - col0 ∈ [3.5, 11.5]`°C, `col2 - col0 >= 2.0`°C, and `col2 >= col1 - 1.5`°C
    ///   (rejects trailing ramps in all-pair blocks where `prev1 - col0 >= 2.5` forces `col2 - col1 <= -2.5`).
    /// - Preceding block (`idx >= 2`): preceding pair rises (`prev1 - prev2 >= 1.5`°C, unless immediately
    ///   following a matched triplet) AND `col0` drops cleanly from the preceding Col-2 peak (`prev1 - col0 >= 2.5`°C).
    ///   Deliberately avoids requiring `prev2 - col0 >= 1.5` so localized E-core load (`Te0P ≈ Te0R`) never drops `Te0R`.
    /// - Trailing block (`idx + 4 < run.count`): trailing pair rises (`next1 - next0 >= 1.5`°C),
    ///   `next0 <= col2 + 2.0`°C (rejects matching a Col-0 diode as `col2` followed by its `+3.5..11.5°C` Col-1),
    ///   and when `idx == 0`, `next0 - col0 >= 2.5`°C.
    private static func extractInteriorTripletHeads(
        from run: [(key: String, index: Int)],
        readTemperature: ((String) -> Double?)?
    ) -> [String] {
        guard run.count >= 5, run.count % 3 != 0, let readTemperature else {
            return []
        }

        let values: [Double?] = run.map { readTemperature($0.key) }
        var recovered: [String] = []
        var idx = 0
        var lastMatchedEnd = -1

        while idx <= run.count - 3 {
            let trailingCount = run.count - (idx + 3)
            guard idx != 1, trailingCount != 1 else {
                idx += 1
                continue
            }

            guard let col0 = values[idx],
                  let col1 = values[idx + 1],
                  let col2 = values[idx + 2]
            else {
                idx += 1
                continue
            }

            let col1Offset = col1 - col0
            let col2Delta = col2 - col0
            guard col1Offset >= 3.5 && col1Offset <= 11.5,
                  col2Delta >= 2.0,
                  col2 >= col1 - 1.5
            else {
                idx += 1
                continue
            }

            if idx >= 2 {
                guard let prev2 = values[idx - 2],
                      let prev1 = values[idx - 1],
                      (idx == lastMatchedEnd || prev1 - prev2 >= 1.5),
                      prev1 - col0 >= 2.5
                else {
                    idx += 1
                    continue
                }
            }

            if idx + 4 < run.count {
                guard let next0 = values[idx + 3],
                      let next1 = values[idx + 4],
                      next1 - next0 >= 1.5,
                      next0 <= col2 + 2.0,
                      (idx > 0 || next0 - col0 >= 2.5)
                else {
                    idx += 1
                    continue
                }
            }

            recovered.append(run[idx].key)
            lastMatchedEnd = idx + 3
            idx += 3
        }

        return recovered
    }

    private static func isStandaloneM1PeakOrGuardbandKey(_ key: String, prefix: String) -> Bool {
        guard prefix == "Tp" || prefix == "Te" else { return false }
        let bytes = Array(key.utf8)
        guard bytes.count == 4 else { return false }
        let isDigit = bytes[2] >= 0x30 && bytes[2] <= 0x39
        let isPeakOrGuardband = bytes[3] == 0x78 /* 'x' */ || bytes[3] == 0x7A /* 'z' */
        return isDigit && isPeakOrGuardband
    }

    private static func base62SuffixIndex(for key: String) -> Int? {
        let bytes = Array(key.utf8)
        guard bytes.count == 4,
              let high = base62Digit(bytes[2]),
              let low = base62Digit(bytes[3])
        else {
            return nil
        }
        return high * 62 + low
    }

    private static func base62Digit(_ byte: UInt8) -> Int? {
        switch byte {
        case 0x30...0x39: return Int(byte - 0x30)        // '0'...'9' -> 0...9
        case 0x41...0x5A: return Int(byte - 0x41) + 10   // 'A'...'Z' -> 10...35
        case 0x61...0x7A: return Int(byte - 0x61) + 36   // 'a'...'z' -> 36...61
        default: return nil
        }
    }
}

import Foundation
import Darwin

/// Verified Apple Silicon M-series hardware identity derived from architecture and `sysctlbyname`.
public struct AppleSiliconChipInfo: Sendable, Equatable, Codable {
    public let isAppleSiliconArchitecture: Bool
    public let isSupportedAppleSilicon: Bool
    public let cpuBrandString: String
    public let chipDisplayName: String
    public let modelIdentifier: String
    public let cpuCoreTopologyLabel: String?
    public let cpuPerformanceCoreCount: Int?
    public let cpuEfficiencyCoreCount: Int?
    public let cpuTotalCoreCount: Int?
    public let gpuCoreCount: Int?
    public let gpuModelName: String?
    public let ssdModelName: String?
    public let ssdCapacityBytes: UInt64?
    public let unsupportedReason: String?

    public init(
        isAppleSiliconArchitecture: Bool,
        isSupportedAppleSilicon: Bool,
        cpuBrandString: String,
        chipDisplayName: String,
        modelIdentifier: String,
        cpuCoreTopologyLabel: String? = nil,
        cpuPerformanceCoreCount: Int? = nil,
        cpuEfficiencyCoreCount: Int? = nil,
        cpuTotalCoreCount: Int? = nil,
        gpuCoreCount: Int? = nil,
        gpuModelName: String? = nil,
        ssdModelName: String? = nil,
        ssdCapacityBytes: UInt64? = nil,
        unsupportedReason: String? = nil
    ) {
        self.isAppleSiliconArchitecture = isAppleSiliconArchitecture
        self.isSupportedAppleSilicon = isSupportedAppleSilicon
        self.cpuBrandString = cpuBrandString
        self.chipDisplayName = chipDisplayName
        self.modelIdentifier = modelIdentifier
        self.cpuCoreTopologyLabel = cpuCoreTopologyLabel
        self.cpuPerformanceCoreCount = cpuPerformanceCoreCount
        self.cpuEfficiencyCoreCount = cpuEfficiencyCoreCount
        self.cpuTotalCoreCount = cpuTotalCoreCount
        self.gpuCoreCount = gpuCoreCount
        self.gpuModelName = gpuModelName
        self.ssdModelName = ssdModelName
        self.ssdCapacityBytes = ssdCapacityBytes
        self.unsupportedReason = unsupportedReason
    }

    /// Queries the live host Mac's architecture, `machdep.cpu.brand_string`, `hw.optional.arm64`,
    /// `hw.model`, official `hw.perflevel{i}` CPU core topology, and one-shot cached IOKit GPU/SSD metadata.
    public static func current() -> AppleSiliconChipInfo {
        #if arch(arm64)
        let isArm64Arch = true
        #else
        let isArm64Arch = false
        #endif

        let brand = querySysctlString("machdep.cpu.brand_string") ?? ""
        let model = querySysctlString("hw.model") ?? "UnknownMac"
        let hasArm64 = querySysctlInt32("hw.optional.arm64").map { $0 != 0 }
        let perfLevels = queryPerfLevels()
        let topologyLabel = formatCoreTopologyLabel(perfLevels: perfLevels)
        let parsedCounts = parseCoreCounts(perfLevels: perfLevels)
        let fallbackTotal = parsedCounts.total ?? querySysctlInt32("hw.physicalcpu").flatMap { $0 > 0 ? Int($0) : nil }
        let extras = (isArm64Arch && hasArm64 != false) ? AppleSiliconHardwareExtras.cachedCurrent : .empty

        return parse(
            brandString: brand,
            modelIdentifier: model,
            isArm64Architecture: isArm64Arch,
            hasArm64Hardware: hasArm64,
            cpuCoreTopologyLabel: topologyLabel,
            cpuPerformanceCoreCount: parsedCounts.performance,
            cpuEfficiencyCoreCount: parsedCounts.efficiency,
            cpuTotalCoreCount: fallbackTotal,
            gpuCoreCount: extras.gpuCoreCount,
            gpuModelName: extras.gpuModelName,
            ssdModelName: extras.ssdModelName,
            ssdCapacityBytes: extras.ssdCapacityBytes
        )
    }

    /// Formats official macOS `hw.perflevel{i}` entries into a compact CPU topology label
    /// such as `"5P + 6E"` or `"4P + 4E"`, taking the uppercase first letter of each non-empty
    /// level name whose `physicalCPUCount > 0`.
    public static func formatCoreTopologyLabel(
        perfLevels: [(name: String, physicalCPUCount: Int)]
    ) -> String? {
        let components: [String] = perfLevels.compactMap { level in
            guard level.physicalCPUCount > 0 else { return nil }
            let trimmedName = level.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let initial = trimmedName.first else { return nil }
            return "\(level.physicalCPUCount)\(String(initial).uppercased())"
        }
        return components.isEmpty ? nil : components.joined(separator: " + ")
    }

    /// Extracts structured `(total, performance, efficiency)` core counts from `hw.perflevel{i}` entries.
    public static func parseCoreCounts(
        perfLevels: [(name: String, physicalCPUCount: Int)]
    ) -> (total: Int?, performance: Int?, efficiency: Int?) {
        var total = 0
        var performance = 0
        var efficiency = 0
        for level in perfLevels where level.physicalCPUCount > 0 {
            total += level.physicalCPUCount
            let lower = level.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "p" || lower.hasPrefix("performance") {
                performance += level.physicalCPUCount
            } else if lower == "e" || lower.hasPrefix("efficiency") {
                efficiency += level.physicalCPUCount
            }
        }
        return (
            total: total > 0 ? total : nil,
            performance: performance > 0 ? performance : nil,
            efficiency: efficiency > 0 ? efficiency : nil
        )
    }

    /// Parses structured `(total, performance, efficiency)` core counts from a compact topology label
    /// such as `"5P + 6E"`, `"16P + 8E"`, or `"8P"`.
    public static func parseCoreCounts(
        fromTopologyLabel label: String?
    ) -> (total: Int?, performance: Int?, efficiency: Int?) {
        guard let trimmed = AppleSiliconHardwareExtras.trimmedNonEmpty(label) else {
            return (nil, nil, nil)
        }
        var total = 0
        var performance = 0
        var efficiency = 0

        for rawPart in trimmed.split(separator: "+") {
            let token = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            let digitPrefix = token.prefix { $0.isNumber }
            guard let count = Int(digitPrefix), count > 0 else { continue }
            let suffix = token.dropFirst(digitPrefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            total += count
            if suffix == "P" {
                performance += count
            } else if suffix == "E" {
                efficiency += count
            }
        }

        return (
            total: total > 0 ? total : nil,
            performance: performance > 0 ? performance : nil,
            efficiency: efficiency > 0 ? efficiency : nil
        )
    }

    /// Resolves sanitized structured core counts, filling missing values from `cpuCoreTopologyLabel` when available.
    public static func resolvedCoreCounts(
        topologyLabel: String?,
        performance: Int?,
        efficiency: Int?,
        total: Int?
    ) -> (total: Int?, performance: Int?, efficiency: Int?) {
        let explicitP = performance.flatMap { $0 > 0 ? $0 : nil }
        let explicitE = efficiency.flatMap { $0 > 0 ? $0 : nil }
        let explicitT = total.flatMap { $0 > 0 ? $0 : nil }

        let parsed = parseCoreCounts(fromTopologyLabel: topologyLabel)
        let resolvedP = explicitP ?? parsed.performance
        let resolvedE = explicitE ?? parsed.efficiency
        let resolvedT: Int? = {
            if let explicitT { return explicitT }
            if let p = resolvedP, let e = resolvedE { return p + e }
            return parsed.total ?? resolvedP ?? resolvedE
        }()
        return (total: resolvedT, performance: resolvedP, efficiency: resolvedE)
    }

    /// Pure deterministic parser for Apple Silicon M-series chip detection and display naming (M1/M2/M3/M4/M5+).
    public static func parse(
        brandString: String,
        modelIdentifier: String,
        isArm64Architecture: Bool = true,
        hasArm64Hardware: Bool? = nil,
        cpuCoreTopologyLabel: String? = nil,
        cpuPerformanceCoreCount: Int? = nil,
        cpuEfficiencyCoreCount: Int? = nil,
        cpuTotalCoreCount: Int? = nil,
        gpuCoreCount: Int? = nil,
        gpuModelName: String? = nil,
        ssdModelName: String? = nil,
        ssdCapacityBytes: UInt64? = nil
    ) -> AppleSiliconChipInfo {
        let normalizedBrand = brandString
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .joined(separator: " ")
        let normalizedModel = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = normalizedModel.isEmpty ? "UnknownMac" : normalizedModel
        let resolvedTopology = AppleSiliconHardwareExtras.trimmedNonEmpty(cpuCoreTopologyLabel)
        let resolvedCores = resolvedCoreCounts(
            topologyLabel: resolvedTopology,
            performance: cpuPerformanceCoreCount,
            efficiency: cpuEfficiencyCoreCount,
            total: cpuTotalCoreCount
        )
        let resolvedGPUCoreCount = gpuCoreCount.flatMap { $0 > 0 ? $0 : nil }
        let resolvedGPUModelName = AppleSiliconHardwareExtras.trimmedNonEmpty(gpuModelName)
        let resolvedSSDModelName = AppleSiliconHardwareExtras.trimmedNonEmpty(ssdModelName)
        let resolvedSSDCapacityBytes = ssdCapacityBytes.flatMap { $0 > 0 ? $0 : nil }
        let l10n = SMCLocalization.localizedTable()

        guard isArm64Architecture, hasArm64Hardware != false else {
            let fallbackName = normalizedBrand.isEmpty ? l10n.nonAppleSiliconName : normalizedBrand
            return AppleSiliconChipInfo(
                isAppleSiliconArchitecture: false,
                isSupportedAppleSilicon: false,
                cpuBrandString: normalizedBrand,
                chipDisplayName: fallbackName,
                modelIdentifier: resolvedModel,
                unsupportedReason: l10n.unsupportedNonArm64
            )
        }

        let lower = normalizedBrand.lowercased()
        if lower.contains("intel") || lower.contains("amd") || lower.contains("xeon") || lower.contains("pentium") {
            return AppleSiliconChipInfo(
                isAppleSiliconArchitecture: true,
                isSupportedAppleSilicon: false,
                cpuBrandString: normalizedBrand,
                chipDisplayName: normalizedBrand,
                modelIdentifier: resolvedModel,
                unsupportedReason: String(format: l10n.unsupportedIntelFormat, normalizedBrand)
            )
        }

        if let extractedMChip = extractMSeriesDisplayName(from: normalizedBrand) {
            return AppleSiliconChipInfo(
                isAppleSiliconArchitecture: true,
                isSupportedAppleSilicon: true,
                cpuBrandString: normalizedBrand,
                chipDisplayName: extractedMChip,
                modelIdentifier: resolvedModel,
                cpuCoreTopologyLabel: resolvedTopology,
                cpuPerformanceCoreCount: resolvedCores.performance,
                cpuEfficiencyCoreCount: resolvedCores.efficiency,
                cpuTotalCoreCount: resolvedCores.total,
                gpuCoreCount: resolvedGPUCoreCount,
                gpuModelName: resolvedGPUModelName,
                ssdModelName: resolvedSSDModelName,
                ssdCapacityBytes: resolvedSSDCapacityBytes,
                unsupportedReason: nil
            )
        }

        if normalizedBrand.isEmpty {
            return AppleSiliconChipInfo(
                isAppleSiliconArchitecture: true,
                isSupportedAppleSilicon: true,
                cpuBrandString: "",
                chipDisplayName: "Apple Silicon",
                modelIdentifier: resolvedModel,
                cpuCoreTopologyLabel: resolvedTopology,
                cpuPerformanceCoreCount: resolvedCores.performance,
                cpuEfficiencyCoreCount: resolvedCores.efficiency,
                cpuTotalCoreCount: resolvedCores.total,
                gpuCoreCount: resolvedGPUCoreCount,
                gpuModelName: resolvedGPUModelName,
                ssdModelName: resolvedSSDModelName,
                ssdCapacityBytes: resolvedSSDCapacityBytes,
                unsupportedReason: nil
            )
        }

        return AppleSiliconChipInfo(
            isAppleSiliconArchitecture: true,
            isSupportedAppleSilicon: false,
            cpuBrandString: normalizedBrand,
            chipDisplayName: normalizedBrand,
            modelIdentifier: resolvedModel,
            unsupportedReason: String(format: l10n.unsupportedOtherProcessorFormat, normalizedBrand)
        )
    }

    // MARK: - Helpers

    /// Extracts `"M4 Pro"` from `"Apple M4 Pro"`, `"M1"` from `"Apple M1"`, `"M5 Ultra"` from `"Apple M5 Ultra"`, etc.
    private static func extractMSeriesDisplayName(from normalizedBrand: String) -> String? {
        guard !normalizedBrand.isEmpty else { return nil }
        let tokens = normalizedBrand.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return nil }

        let searchStart = tokens[0].caseInsensitiveCompare("Apple") == .orderedSame ? 1 : 0
        guard searchStart < tokens.count else { return nil }

        let generationToken = tokens[searchStart]
        guard isMGenerationToken(generationToken) else { return nil }

        return tokens[searchStart...].joined(separator: " ")
    }

    private static func isMGenerationToken(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        guard bytes.count >= 2, bytes[0] == 0x4D /* 'M' */ else { return false }
        return bytes.dropFirst().allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    private static func queryPerfLevels() -> [(name: String, physicalCPUCount: Int)] {
        guard let rawLevelCount = querySysctlInt32("hw.nperflevels"), rawLevelCount > 0 else {
            return []
        }
        let levelCount = min(Int(rawLevelCount), 16)
        var levels: [(name: String, physicalCPUCount: Int)] = []
        levels.reserveCapacity(levelCount)
        for index in 0..<levelCount {
            let name = querySysctlString("hw.perflevel\(index).name") ?? ""
            let physicalCPU = Int(querySysctlInt32("hw.perflevel\(index).physicalcpu") ?? 0)
            levels.append((name: name, physicalCPUCount: physicalCPU))
        }
        return levels
    }

    private static func querySysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func querySysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

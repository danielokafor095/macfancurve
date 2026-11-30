import Foundation
import CoreFoundation
import IOKit

/// One-shot native IOKit hardware metadata (GPU core count/model and internal SSD model/capacity)
/// queried without `sudo` or subprocesses and cached once per process.
struct AppleSiliconHardwareExtras: Sendable, Equatable {
    struct SSDCandidate: Sendable, Equatable {
        let productName: String?
        let physicalInterconnect: String?
        let physicalInterconnectLocation: String?
        let mediumType: String?
        let capacityBytes: UInt64?
    }

    let gpuCoreCount: Int?
    let gpuModelName: String?
    let ssdModelName: String?
    let ssdCapacityBytes: UInt64?

    static let empty = AppleSiliconHardwareExtras(
        gpuCoreCount: nil,
        gpuModelName: nil,
        ssdModelName: nil,
        ssdCapacityBytes: nil
    )

    /// Process-wide one-shot cached discovery backed by Swift's thread-safe `static let`.
    static let cachedCurrent: AppleSiliconHardwareExtras = queryLive()

    /// Performs a live read-only IOKit query for GPU and internal SSD metadata.
    static func queryLive() -> AppleSiliconHardwareExtras {
        let gpu = queryGPUInfo()
        let ssd = queryInternalSSDInfo()
        return AppleSiliconHardwareExtras(
            gpuCoreCount: gpu.coreCount,
            gpuModelName: gpu.modelName,
            ssdModelName: ssd.modelName,
            ssdCapacityBytes: ssd.capacityBytes
        )
    }

    // MARK: - GPU Discovery (AGXAccelerator -> IOAccelerator fallback)

    private static func queryGPUInfo() -> (coreCount: Int?, modelName: String?) {
        let primary = queryAcceleratorService(named: "AGXAccelerator")
        if primary.coreCount != nil && primary.modelName != nil {
            return primary
        }
        let fallback = queryAcceleratorService(named: "IOAccelerator")
        return (
            coreCount: primary.coreCount ?? fallback.coreCount,
            modelName: primary.modelName ?? fallback.modelName
        )
    }

    private static func queryAcceleratorService(named serviceClassName: String) -> (coreCount: Int?, modelName: String?) {
        guard let matching = IOServiceMatching(serviceClassName) else {
            return (nil, nil)
        }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else {
            return (nil, nil)
        }
        defer { IOObjectRelease(iterator) }

        var bestCoreCount: Int?
        var bestModelName: String?

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            let coreObj = IORegistryEntryCreateCFProperty(
                service,
                "gpu-core-count" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue()
            let modelObj = IORegistryEntryCreateCFProperty(
                service,
                "model" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue()

            let coreCount = parsePositiveInt(from: coreObj)
            let modelName = parseTrimmedString(from: modelObj)

            if bestCoreCount == nil, let coreCount {
                bestCoreCount = coreCount
            }
            if bestModelName == nil, let modelName {
                bestModelName = modelName
            }
            if bestCoreCount != nil && bestModelName != nil {
                break
            }
        }

        return (bestCoreCount, bestModelName)
    }

    // MARK: - Internal SSD Discovery (IOBlockStorageDevice -> IOMedia)

    private static func queryInternalSSDInfo() -> (modelName: String?, capacityBytes: UInt64?) {
        guard let matching = IOServiceMatching("IOBlockStorageDevice") else {
            return (nil, nil)
        }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else {
            return (nil, nil)
        }
        defer { IOObjectRelease(iterator) }

        var candidates: [SSDCandidate] = []

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            let protocolDict = IORegistryEntryCreateCFProperty(
                service,
                "Protocol Characteristics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any]
            let deviceDict = IORegistryEntryCreateCFProperty(
                service,
                "Device Characteristics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any]

            let candidate = SSDCandidate(
                productName: parseTrimmedString(from: deviceDict?["Product Name"]),
                physicalInterconnect: parseTrimmedString(from: protocolDict?["Physical Interconnect"]),
                physicalInterconnectLocation: parseTrimmedString(from: protocolDict?["Physical Interconnect Location"]),
                mediumType: parseTrimmedString(from: deviceDict?["Medium Type"]),
                capacityBytes: nil
            )

            guard isQualifyingInternalSSD(candidate) else {
                continue
            }

            let capacityBytes = queryWholeMediaSize(for: service)
            candidates.append(
                SSDCandidate(
                    productName: candidate.productName,
                    physicalInterconnect: candidate.physicalInterconnect,
                    physicalInterconnectLocation: candidate.physicalInterconnectLocation,
                    mediumType: candidate.mediumType,
                    capacityBytes: capacityBytes
                )
            )
        }

        return selectInternalSSD(from: candidates)
    }

    private static func queryWholeMediaSize(for blockStorageDevice: io_registry_entry_t) -> UInt64? {
        var childIterator: io_iterator_t = 0
        let kr = IORegistryEntryCreateIterator(
            blockStorageDevice,
            kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively),
            &childIterator
        )
        guard kr == KERN_SUCCESS, childIterator != 0 else {
            return nil
        }
        defer { IOObjectRelease(childIterator) }

        var fallbackWholeSize: UInt64?

        while true {
            let child = IOIteratorNext(childIterator)
            guard child != 0 else { break }
            defer { IOObjectRelease(child) }

            guard IOObjectConformsTo(child, "IOMedia") != 0 else {
                continue
            }
            let wholeObj = IORegistryEntryCreateCFProperty(
                child,
                "Whole" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue()
            guard parseBool(from: wholeObj) == true else {
                continue
            }
            let sizeObj = IORegistryEntryCreateCFProperty(
                child,
                "Size" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue()
            guard let size = parsePositiveUInt64(from: sizeObj) else {
                continue
            }

            if IOObjectConformsTo(child, "AppleAPFSMedia") == 0 {
                return size
            }
            if let existing = fallbackWholeSize {
                if size > existing { fallbackWholeSize = size }
            } else {
                fallbackWholeSize = size
            }
        }

        return fallbackWholeSize
    }

    // MARK: - Pure Deterministic Candidate Selection & CF Parsing Helpers

    static func isQualifyingInternalSSD(_ candidate: SSDCandidate) -> Bool {
        guard let location = trimmedNonEmpty(candidate.physicalInterconnectLocation)?.lowercased(),
              location == "internal"
        else {
            return false
        }
        guard let medium = trimmedNonEmpty(candidate.mediumType)?.lowercased(),
              medium == "solid state"
        else {
            return false
        }

        let interconnectLower = trimmedNonEmpty(candidate.physicalInterconnect)?.lowercased() ?? ""
        let productLower = trimmedNonEmpty(candidate.productName)?.lowercased() ?? ""

        let excludedInterconnects = ["virtual interface", "secure digital"]
        if excludedInterconnects.contains(where: { interconnectLower.contains($0) }) {
            return false
        }

        let excludedProducts = ["disk image", "sdxc reader", "virtual interface", "secure digital"]
        if excludedProducts.contains(where: { productLower.contains($0) }) {
            return false
        }

        return true
    }

    static func selectInternalSSD(from candidates: [SSDCandidate]) -> (modelName: String?, capacityBytes: UInt64?) {
        var best: (priority: Int, completeness: Int, capacity: UInt64, model: String?, bytes: UInt64?)?

        for candidate in candidates where isQualifyingInternalSSD(candidate) {
            let model = trimmedNonEmpty(candidate.productName)
            let bytes = candidate.capacityBytes.flatMap { $0 > 0 ? $0 : nil }
            guard model != nil || bytes != nil else { continue }

            let priority = interconnectPriority(candidate.physicalInterconnect)
            let completeness = (model != nil ? 1 : 0) + (bytes != nil ? 1 : 0)
            let capacityRank = bytes ?? 0

            if let current = best {
                let isBetter = (priority > current.priority)
                    || (priority == current.priority && completeness > current.completeness)
                    || (priority == current.priority && completeness == current.completeness && capacityRank > current.capacity)
                if isBetter {
                    best = (priority, completeness, capacityRank, model, bytes)
                }
            } else {
                best = (priority, completeness, capacityRank, model, bytes)
            }
        }

        return (best?.model, best?.bytes)
    }

    private static func interconnectPriority(_ interconnect: String?) -> Int {
        let lower = trimmedNonEmpty(interconnect)?.lowercased() ?? ""
        if lower.contains("apple fabric") { return 3 }
        if lower.contains("nvme") || lower.contains("pci-express") || lower.contains("pcie") { return 2 }
        return 1
    }

    static func parsePositiveInt(from value: Any?) -> Int? {
        guard let value else { return nil }
        let cfValue = value as AnyObject
        guard CFGetTypeID(cfValue) == CFNumberGetTypeID(),
              let number = value as? NSNumber
        else {
            return nil
        }
        let intVal = number.intValue
        return intVal > 0 ? intVal : nil
    }

    static func parsePositiveUInt64(from value: Any?) -> UInt64? {
        guard let value else { return nil }
        let cfValue = value as AnyObject
        guard CFGetTypeID(cfValue) == CFNumberGetTypeID(),
              let number = value as? NSNumber
        else {
            return nil
        }
        guard number.doubleValue > 0 else { return nil }
        let uintVal = number.uint64Value
        return uintVal > 0 ? uintVal : nil
    }

    static func parseBool(from value: Any?) -> Bool? {
        guard let value else { return nil }
        let cfValue = value as AnyObject
        guard CFGetTypeID(cfValue) == CFBooleanGetTypeID(),
              let number = value as? NSNumber
        else {
            return nil
        }
        return number.boolValue
    }

    static func parseTrimmedString(from value: Any?) -> String? {
        guard let value else { return nil }
        let raw: String
        if let string = value as? String {
            raw = string
        } else if let data = value as? Data {
            let prefixBytes = data.prefix { $0 != 0 }
            raw = String(decoding: prefixBytes, as: UTF8.self)
        } else {
            return nil
        }
        return trimmedNonEmpty(raw)
    }

    static func trimmedNonEmpty(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}

public extension AppleSiliconChipInfo {
    /// Formats raw storage capacity in decimal SI (`1000^3` GB / `1000^4` TB):
    /// - Returns `nil` when `bytes == 0`.
    /// - Values `>= 990_000_000_000` format as whole `TB` when within 2% of an integer TB (e.g. `1 TB`, `2 TB`, `4 TB`, `8 TB`),
    ///   otherwise rounded to 1 decimal place (e.g. `1.5 TB`).
    /// - Values below `990_000_000_000` format as rounded whole `GB` (e.g. `500 GB`, `251 GB`).
    static func formatStorageCapacity(bytes: UInt64) -> String? {
        guard bytes > 0 else { return nil }

        let terabyteThreshold: UInt64 = 990_000_000_000
        if bytes >= terabyteThreshold {
            let tb = Double(bytes) / 1_000_000_000_000.0
            let nearestWhole = tb.rounded()
            if nearestWhole >= 1.0, abs(tb - nearestWhole) / nearestWhole <= 0.02 {
                return "\(Int(nearestWhole)) TB"
            }
            let roundedTenths = (tb * 10.0).rounded() / 10.0
            if roundedTenths == roundedTenths.rounded() {
                return "\(Int(roundedTenths)) TB"
            }
            return String(format: "%.1f TB", locale: Locale(identifier: "en_US_POSIX"), roundedTenths)
        }

        let roundedGB = Int((Double(bytes) / 1_000_000_000.0).rounded())
        if roundedGB > 0 {
            return "\(roundedGB) GB"
        }

        let roundedMB = Int((Double(bytes) / 1_000_000.0).rounded())
        return roundedMB > 0 ? "\(roundedMB) MB" : nil
    }
}

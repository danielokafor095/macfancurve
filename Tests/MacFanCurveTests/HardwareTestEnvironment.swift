import Darwin
import Foundation
import SMCKit

/// Detects CI runners and virtualized macOS hosts where live AppleSMC and IOKit
/// physical-hardware smoke tests cannot access real sensors, fans, GPU cores, or SSDs.
enum HardwareTestEnvironment {
    private static let truthyValues: Set<String> = ["1", "true", "yes"]

    /// Returns `true` when running inside a CI environment (`CI` or `GITHUB_ACTIONS` set to a
    /// truthy value) or on an Apple Virtualization.framework VM (`VirtualMac*`).
    static func isVirtualizedOrCI(
        environment: [String: String],
        hardwareModel: String
    ) -> Bool {
        if isTruthy(environment["CI"]) || isTruthy(environment["GITHUB_ACTIONS"]) {
            return true
        }
        return hardwareModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .hasPrefix("VirtualMac")
    }

    /// Returns `true` only on non-CI, non-virtualized physical Apple Silicon Macs.
    static var supportsLivePhysicalHardwareSmokeTests: Bool {
        !isVirtualizedOrCI(
            environment: ProcessInfo.processInfo.environment,
            hardwareModel: currentHardwareModel()
        ) && AppleSiliconChipInfo.current().isSupportedAppleSilicon
    }

    static func currentHardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else {
            return ""
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else {
            return ""
        }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func isTruthy(_ rawValue: String?) -> Bool {
        guard let rawValue else { return false }
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return truthyValues.contains(normalized)
    }
}

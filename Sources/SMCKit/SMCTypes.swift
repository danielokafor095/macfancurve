import Foundation

/// Low-level errors returned by SMC / IOHID hardware access.
public enum SMCError: Error, LocalizedError, Sendable, Equatable {
    case serviceNotFound
    case openFailed(Int32)
    case callFailed(key: String, kernReturn: Int32)
    case smcResultFailed(key: String, code: UInt8)
    case keyNotFound(String)
    case unsupportedDataType(key: String, dataType: String, size: Int)
    case invalidValue(String)
    case permissionDenied(String)
    case unsupportedHardware(String)

    public var errorDescription: String? {
        let l10n = SMCLocalization.localizedTable()
        switch self {
        case .serviceNotFound:
            return l10n.serviceNotFound
        case .openFailed(let kr):
            return String(format: l10n.openFailedFormat, kr)
        case .callFailed(let key, let kr):
            return String(format: l10n.callFailedFormat, key, kr)
        case .smcResultFailed(let key, let code):
            if code == SMCKeyDataPacket.resultNotWritable {
                return String(format: l10n.smcNotWritableFormat, key, UInt32(code))
            }
            return String(format: l10n.smcResultFailedFormat, key, UInt32(code))
        case .keyNotFound(let key):
            return String(format: l10n.keyNotFoundFormat, key)
        case .unsupportedDataType(let key, let dataType, let size):
            return String(format: l10n.unsupportedDataTypeFormat, key, dataType, size)
        case .invalidValue(let detail):
            return String(format: l10n.invalidValueFormat, detail)
        case .permissionDenied(let detail):
            return String(format: l10n.permissionDeniedFormat, detail)
        case .unsupportedHardware(let detail):
            return detail
        }
    }
}

/// 4-character SMC key code (big-endian UInt32).
public struct SMCFourCC: Sendable, Equatable, Hashable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ string: String) {
        var bytes = Array(string.utf8.prefix(4))
        while bytes.count < 4 {
            bytes.append(0x20) // ASCII space
        }
        self.rawValue =
            (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    public var description: String {
        let bytes: [UInt8] = [
            UInt8((rawValue >> 24) & 0xFF),
            UInt8((rawValue >> 16) & 0xFF),
            UInt8((rawValue >> 8) & 0xFF),
            UInt8(rawValue & 0xFF),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Metadata for an SMC key obtained via `kSMCGetKeyInfo`.
public struct SMCKeyInfo: Sendable, Equatable {
    public let key: String
    public let dataSize: UInt32
    public let dataType: SMCFourCC
    public let dataAttributes: UInt8

    public init(key: String, dataSize: UInt32, dataType: SMCFourCC, dataAttributes: UInt8) {
        self.key = key
        self.dataSize = dataSize
        self.dataType = dataType
        self.dataAttributes = dataAttributes
    }
}

/// Raw fan telemetry read from AppleSMC.
public struct SMCFanReading: Sendable, Equatable, Codable {
    public let index: Int
    public let label: String
    public let actualRPM: Int
    public let minRPM: Int
    public let maxRPM: Int
    public let targetRPM: Int
    public let isManual: Bool

    public init(
        index: Int,
        label: String,
        actualRPM: Int,
        minRPM: Int,
        maxRPM: Int,
        targetRPM: Int,
        isManual: Bool
    ) {
        self.index = index
        self.label = label
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.isManual = isManual
    }
}

/// Raw hardware temperature sensor reading from IOHID or AppleSMC.
public struct SMCTemperatureReading: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Equatable, Codable {
        case soc
        case cpu
        case gpu
        case battery
        case storage
        case ambient
        case other
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let celsius: Double

    public init(id: String, name: String, kind: Kind, celsius: Double) {
        self.id = id
        self.name = name
        self.kind = kind
        self.celsius = celsius
    }
}

/// Read-only hardware telemetry snapshot produced by `SMCKit`.
public struct SMCHardwareSnapshot: Sendable, Equatable {
    public let hardwareModel: String
    public let chipDisplayName: String
    public let fans: [SMCFanReading]
    public let temperatures: [SMCTemperatureReading]
    public let forceTestEnabled: Bool?

    public init(
        hardwareModel: String,
        chipDisplayName: String = "",
        fans: [SMCFanReading],
        temperatures: [SMCTemperatureReading],
        forceTestEnabled: Bool? = nil
    ) {
        self.hardwareModel = hardwareModel
        self.chipDisplayName = chipDisplayName
        self.fans = fans
        self.temperatures = temperatures
        self.forceTestEnabled = forceTestEnabled
    }
}

/// Controls which thermal sensors are freshly queried from AppleSMC vs reused from the last full sweep.
public enum SMCThermalReadMode: Sendable, Equatable, Hashable {
    /// Queries every discovered thermal sensor and refreshes the secondary-sensor cache.
    case full
    /// Queries only essential core sensors (`.cpu`, `.gpu`, plus `.soc` fallback when no CPU/GPU keys exist,
    /// plus any `additionalKinds` required by an active curve) and merges cached readings for secondary sensors.
    case essential(additionalKinds: Set<SMCTemperatureReading.Kind>)

    public static let essential: SMCThermalReadMode = .essential(additionalKinds: [])
}

/// Abstraction for rootless read-only hardware telemetry (mockable in tests).
public protocol SMCTelemetryProviding: Sendable {
    func readSnapshot() throws -> SMCHardwareSnapshot
    func readSnapshot(mode: SMCThermalReadMode) throws -> SMCHardwareSnapshot
    func hardwareModelIdentifier() -> String
    func chipInfo() -> AppleSiliconChipInfo
}

public extension SMCTelemetryProviding {
    func readSnapshot(mode: SMCThermalReadMode) throws -> SMCHardwareSnapshot {
        try readSnapshot()
    }

    func chipInfo() -> AppleSiliconChipInfo {
        AppleSiliconChipInfo.current()
    }
}

/// Abstraction for privileged SMC fan control (used by `MacFanCurveHelper`, mockable in tests).
public protocol SMCFanControlling: Sendable {
    func readFans() throws -> [SMCFanReading]
    func setAutoMode() throws -> [SMCFanReading]
    func setManualTargets(_ targets: [Int: Int]) throws -> [SMCFanReading]
    func setFullBlast() throws -> [SMCFanReading]
}

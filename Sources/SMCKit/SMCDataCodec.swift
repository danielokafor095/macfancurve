import Foundation

/// Byte-level encoding/decoding for AppleSMC value types (`flt `, `ui8 `, `ui16`, `ui32`, `fpe2`, `sp78`, `ioft`, `ch8*`).
public enum SMCDataCodec {
    public static let typeFloat = SMCFourCC("flt ")
    public static let typeUInt8 = SMCFourCC("ui8 ")
    public static let typeUInt16 = SMCFourCC("ui16")
    public static let typeUInt32 = SMCFourCC("ui32")
    public static let typeFPE2 = SMCFourCC("fpe2")
    public static let typeSP78 = SMCFourCC("sp78")
    public static let typeIOFT = SMCFourCC("ioft")
    public static let typeFlag = SMCFourCC("flag")
    public static let typeString = SMCFourCC("ch8*")
    public static let typeFDS = SMCFourCC("{fds")

    /// Decodes a numeric SMC value into `Double` following Apple Silicon endianness rules:
    /// - `flt `: 4-byte IEEE-754 float32 little-endian
    /// - `ui8 ` / `flag`: 1-byte unsigned integer
    /// - `ui16` / `ui32` / `fpe2` / `sp78`: big-endian
    /// - `ioft`: 8-byte little-endian Q48.16 fixed-point
    public static func decodeDouble(
        key: String,
        dataType: SMCFourCC,
        bytes: [UInt8]
    ) throws -> Double {
        switch dataType {
        case typeFloat:
            guard bytes.count >= 4 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            let bits =
                UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            return Double(Float(bitPattern: bits))

        case typeUInt8, typeFlag:
            guard bytes.count >= 1 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            return Double(bytes[0])

        case typeUInt16:
            guard bytes.count >= 2 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            let value = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(value)

        case typeUInt32:
            guard bytes.count >= 4 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            let value =
                (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(value)

        case typeFPE2:
            guard bytes.count >= 2 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0

        case typeSP78:
            guard bytes.count >= 2 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0

        case typeIOFT:
            guard bytes.count >= 8 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            var raw: UInt64 = 0
            for idx in 0..<8 {
                raw |= UInt64(bytes[idx]) << (UInt64(idx) * 8)
            }
            return Double(raw) / 65_536.0

        default:
            throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
        }
    }

    public static func decodeUInt8(key: String, dataType: SMCFourCC, bytes: [UInt8]) throws -> UInt8 {
        switch dataType {
        case typeUInt8, typeFlag:
            guard bytes.count >= 1 else {
                throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: bytes.count)
            }
            return bytes[0]
        default:
            let numeric = try decodeDouble(key: key, dataType: dataType, bytes: bytes)
            guard numeric >= 0, numeric <= 255 else {
                let l10n = SMCLocalization.localizedTable()
                throw SMCError.invalidValue(String(format: l10n.uint8OutOfRangeFormat, key, String(numeric)))
            }
            return UInt8(numeric.rounded())
        }
    }

    /// Encodes a target RPM value into bytes matching the target key's native SMC data type (`flt ` LE or legacy `fpe2` BE).
    public static func encodeRPM(_ rpm: Int, for key: String, dataType: SMCFourCC) throws -> [UInt8] {
        guard rpm >= 0 else {
            let l10n = SMCLocalization.localizedTable()
            throw SMCError.invalidValue(String(format: l10n.negativeRPMFormat, rpm))
        }
        switch dataType {
        case typeFloat:
            let bits = Float(rpm).bitPattern
            return [
                UInt8(bits & 0xFF),
                UInt8((bits >> 8) & 0xFF),
                UInt8((bits >> 16) & 0xFF),
                UInt8((bits >> 24) & 0xFF),
            ]
        case typeFPE2:
            let scaled = UInt16(clamping: rpm * 4)
            return [
                UInt8((scaled >> 8) & 0xFF),
                UInt8(scaled & 0xFF),
            ]
        default:
            throw SMCError.unsupportedDataType(key: key, dataType: dataType.description, size: 0)
        }
    }

    /// Encodes a single `ui8 ` / `flag` value.
    public static func encodeUInt8(_ value: UInt8) -> [UInt8] {
        [value]
    }

    /// Safely decodes an optional `F{i}ID` fan descriptor (`{fds` 16-byte struct with ASCII label at bytes `4..<16`, or `ch8*`).
    public static func decodeFanIDLabel(dataType: SMCFourCC, bytes: [UInt8]) -> String? {
        let labelBytes: ArraySlice<UInt8>
        switch dataType {
        case typeFDS:
            guard bytes.count >= 16 else { return nil }
            labelBytes = bytes[4..<16]
        case typeString:
            labelBytes = bytes[...]
        default:
            return nil
        }

        let nulTerminated = labelBytes.prefix { $0 != 0 }
        guard !nulTerminated.isEmpty else { return nil }
        // Require printable ASCII bytes so binary garbage is never surfaced as a UI fan label.
        guard nulTerminated.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return nil }

        let decoded = String(decoding: nulTerminated, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }
}

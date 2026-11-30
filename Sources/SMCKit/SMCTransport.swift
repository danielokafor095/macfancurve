import Foundation
import IOKit
import Darwin
import os

/// Low-level key-value I/O transport for AppleSMC (backed by IOKit in production, mockable in unit tests).
protocol SMCKeyTransport: Sendable {
    func keyInfo(for key: String) throws -> SMCKeyInfo
    func readRawBytes(for key: String) throws -> (info: SMCKeyInfo, bytes: [UInt8])
    func writeRawBytes(_ bytes: [UInt8], for key: String) throws
    func enumerateAllKeys() throws -> [String]
}

extension SMCKeyTransport {
    func enumerateAllKeys() throws -> [String] {
        throw SMCError.keyNotFound("#KEY")
    }
}

/// Thread-safe IOKit `AppleSMC` transport with lazy service open and `kSMCGetKeyInfo` metadata caching.
final class IOKitSMCTransport: SMCKeyTransport, Sendable {
    private struct ConnectionState {
        var connection: io_connect_t = 0
        var keyInfoCache: [String: SMCKeyInfo] = [:]
        var missingKeys: Set<String> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: ConnectionState())

    /// Selector index 2 (`kSMCHandleYPCEvent`) on `AppleSMC`.
    private static let smcHandleYPCEventSelector: UInt32 = 2

    init() {}

    deinit {
        state.withLock { s in
            if s.connection != 0 {
                IOServiceClose(s.connection)
                s.connection = 0
            }
        }
    }

    func keyInfo(for key: String) throws -> SMCKeyInfo {
        try state.withLock { s in
            let conn = try ensureOpenLocked(&s)
            return try getKeyInfoLocked(key: key, conn: conn, state: &s)
        }
    }

    func readRawBytes(for key: String) throws -> (info: SMCKeyInfo, bytes: [UInt8]) {
        try state.withLock { s in
            let conn = try ensureOpenLocked(&s)
            let info = try getKeyInfoLocked(key: key, conn: conn, state: &s)

            var input = SMCKeyDataPacket()
            input.key = SMCFourCC(key).rawValue
            input.keyInfoDataSize = info.dataSize
            input.data8 = SMCKeyDataPacket.cmdReadBytes

            let output = try callSMCLocked(key: key, input: input, conn: conn)
            if output.result == SMCKeyDataPacket.resultKeyNotFound {
                s.missingKeys.insert(key)
                throw SMCError.keyNotFound(key)
            }
            guard output.result == SMCKeyDataPacket.resultSuccess else {
                throw SMCError.smcResultFailed(key: key, code: output.result)
            }
            return (info, output.payloadBytes(count: Int(info.dataSize)))
        }
    }

    func writeRawBytes(_ bytes: [UInt8], for key: String) throws {
        try state.withLock { s in
            let conn = try ensureOpenLocked(&s)
            let info = try getKeyInfoLocked(key: key, conn: conn, state: &s)
            guard bytes.count == Int(info.dataSize) else {
                let l10n = SMCLocalization.localizedTable()
                throw SMCError.invalidValue(String(format: l10n.writeLengthMismatchFormat, key, info.dataSize, bytes.count))
            }

            var input = SMCKeyDataPacket()
            input.key = SMCFourCC(key).rawValue
            input.keyInfoDataSize = info.dataSize
            input.data8 = SMCKeyDataPacket.cmdWriteBytes
            input.setPayloadBytes(bytes)

            let output = try callSMCLocked(key: key, input: input, conn: conn)
            if output.result == SMCKeyDataPacket.resultKeyNotFound {
                throw SMCError.keyNotFound(key)
            }
            guard output.result == SMCKeyDataPacket.resultSuccess else {
                throw SMCError.smcResultFailed(key: key, code: output.result)
            }
        }
    }

    func enumerateAllKeys() throws -> [String] {
        try state.withLock { s in
            let conn = try ensureOpenLocked(&s)
            let countInfo = try getKeyInfoLocked(key: "#KEY", conn: conn, state: &s)

            var countInput = SMCKeyDataPacket()
            countInput.key = SMCFourCC("#KEY").rawValue
            countInput.keyInfoDataSize = countInfo.dataSize
            countInput.data8 = SMCKeyDataPacket.cmdReadBytes

            let countOutput = try callSMCLocked(key: "#KEY", input: countInput, conn: conn)
            if countOutput.result == SMCKeyDataPacket.resultKeyNotFound {
                throw SMCError.keyNotFound("#KEY")
            }
            guard countOutput.result == SMCKeyDataPacket.resultSuccess else {
                throw SMCError.smcResultFailed(key: "#KEY", code: countOutput.result)
            }

            let rawCount = try SMCDataCodec.decodeDouble(
                key: "#KEY",
                dataType: countInfo.dataType,
                bytes: countOutput.payloadBytes(count: Int(countInfo.dataSize))
            )
            guard rawCount.isFinite, rawCount > 0, rawCount <= 16_384 else {
                return []
            }

            let total = Int(rawCount.rounded())
            var keys: [String] = []
            keys.reserveCapacity(total)

            for index in 0..<total {
                var idxInput = SMCKeyDataPacket()
                idxInput.data8 = SMCKeyDataPacket.cmdReadIndex
                idxInput.data32 = UInt32(index)

                let idxOutput = try callSMCLocked(key: "#KEY[\(index)]", input: idxInput, conn: conn)
                if idxOutput.result == SMCKeyDataPacket.resultSuccess, idxOutput.key != 0 {
                    keys.append(SMCFourCC(rawValue: idxOutput.key).description)
                }
            }
            return keys
        }
    }

    // MARK: - Locked IOKit Helpers

    private func ensureOpenLocked(_ s: inout ConnectionState) throws -> io_connect_t {
        if s.connection != 0 {
            return s.connection
        }
        guard let matching = IOServiceMatching("AppleSMC") else {
            throw SMCError.serviceNotFound
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            throw SMCError.serviceNotFound
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess, conn != 0 else {
            throw SMCError.openFailed(kr)
        }
        s.connection = conn
        return conn
    }

    private func getKeyInfoLocked(
        key: String,
        conn: io_connect_t,
        state s: inout ConnectionState
    ) throws -> SMCKeyInfo {
        if let cached = s.keyInfoCache[key] { return cached }
        if s.missingKeys.contains(key) { throw SMCError.keyNotFound(key) }

        var input = SMCKeyDataPacket()
        input.key = SMCFourCC(key).rawValue
        input.data8 = SMCKeyDataPacket.cmdGetKeyInfo

        let output = try callSMCLocked(key: key, input: input, conn: conn)
        if output.result == SMCKeyDataPacket.resultKeyNotFound {
            s.missingKeys.insert(key)
            throw SMCError.keyNotFound(key)
        }
        guard output.result == SMCKeyDataPacket.resultSuccess else {
            throw SMCError.smcResultFailed(key: key, code: output.result)
        }

        let info = SMCKeyInfo(
            key: key,
            dataSize: output.keyInfoDataSize,
            dataType: SMCFourCC(rawValue: output.keyInfoDataType),
            dataAttributes: output.keyInfoDataAttributes
        )
        s.keyInfoCache[key] = info
        return info
    }

    private func callSMCLocked(key: String, input: SMCKeyDataPacket, conn: io_connect_t) throws -> SMCKeyDataPacket {
        var output = SMCKeyDataPacket()
        var outputSize = SMCKeyDataPacket.byteCount

        let kr: kern_return_t = input.storage.withUnsafeBytes { inPtr in
            output.storage.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(
                    conn,
                    Self.smcHandleYPCEventSelector,
                    inPtr.baseAddress,
                    SMCKeyDataPacket.byteCount,
                    outPtr.baseAddress,
                    &outputSize
                )
            }
        }

        guard kr == kIOReturnSuccess else {
            if kr == kIOReturnNotPrivileged {
                let l10n = SMCLocalization.localizedTable()
                throw SMCError.permissionDenied(String(format: l10n.adminPrivilegesRequiredFormat, key))
            }
            throw SMCError.callFailed(key: key, kernReturn: kr)
        }
        return output
    }
}

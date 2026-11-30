import Foundation
import Darwin

/// Commands accepted by the privileged `MacFanCurveHelper` LaunchDaemon over its Unix Domain Socket.
public enum HelperCommand: Codable, Sendable, Equatable {
    case ping
    case getStatus
    case setAuto
    case setFullBlast(failsafeLeaseSeconds: Double?)
    case setTarget(spec: FanTargetSpec, failsafeLeaseSeconds: Double?)
    case heartbeat(failsafeLeaseSeconds: Double?)
}

/// Request envelope sent from `MacFanCurveApp` to `MacFanCurveHelper`.
public struct HelperRequest: Codable, Sendable, Equatable {
    public let id: UUID
    public let protocolVersion: Int
    public let command: HelperCommand

    public init(
        id: UUID = UUID(),
        protocolVersion: Int = MacFanCurveIdentifiers.helperProtocolVersion,
        command: HelperCommand
    ) {
        self.id = id
        self.protocolVersion = protocolVersion
        self.command = command
    }
}

/// Machine-readable error codes returned by `MacFanCurveHelper`.
public enum HelperErrorCode: String, Codable, Sendable, Equatable {
    case protocolVersionMismatch
    case unauthorizedPeer
    case invalidRequest
    case invalidRPM
    case smcFailure
    case internalError
}

/// Runtime metadata returned by the privileged helper.
public struct HelperDaemonInfo: Codable, Sendable, Equatable {
    public let helperVersion: String
    public let protocolVersion: Int
    public let pid: Int32
    public let uptimeSeconds: Double
    public let manualControlActive: Bool
    public let failsafeLeaseRemainingSeconds: Double?

    public init(
        helperVersion: String,
        protocolVersion: Int,
        pid: Int32,
        uptimeSeconds: Double,
        manualControlActive: Bool,
        failsafeLeaseRemainingSeconds: Double?
    ) {
        self.helperVersion = helperVersion
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.uptimeSeconds = uptimeSeconds
        self.manualControlActive = manualControlActive
        self.failsafeLeaseRemainingSeconds = failsafeLeaseRemainingSeconds
    }
}

/// Result of a fan write command applied by `MacFanCurveHelper`.
public struct AppliedFanState: Codable, Sendable, Equatable {
    public let fans: [FanInfo]
    public let manualControlActive: Bool
    public let clampedTargets: [Int: Int]?

    public init(fans: [FanInfo], manualControlActive: Bool, clampedTargets: [Int: Int]? = nil) {
        self.fans = fans
        self.manualControlActive = manualControlActive
        self.clampedTargets = clampedTargets
    }
}

/// Typed payload inside `HelperResponse`.
public enum HelperResponsePayload: Codable, Sendable, Equatable {
    case pong(HelperDaemonInfo)
    case status(info: HelperDaemonInfo, fans: [FanInfo])
    case applied(AppliedFanState)
}

/// Response envelope returned from `MacFanCurveHelper` to `MacFanCurveApp`.
public struct HelperResponse: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let protocolVersion: Int
    public let ok: Bool
    public let payload: HelperResponsePayload?
    public let errorCode: HelperErrorCode?
    public let errorMessage: String?

    public init(
        requestID: UUID,
        protocolVersion: Int = MacFanCurveIdentifiers.helperProtocolVersion,
        ok: Bool,
        payload: HelperResponsePayload? = nil,
        errorCode: HelperErrorCode? = nil,
        errorMessage: String? = nil
    ) {
        self.requestID = requestID
        self.protocolVersion = protocolVersion
        self.ok = ok
        self.payload = payload
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }

    public static func success(
        requestID: UUID,
        payload: HelperResponsePayload
    ) -> HelperResponse {
        HelperResponse(requestID: requestID, ok: true, payload: payload)
    }

    public static func failure(
        requestID: UUID,
        code: HelperErrorCode,
        message: String
    ) -> HelperResponse {
        HelperResponse(requestID: requestID, ok: false, errorCode: code, errorMessage: message)
    }
}

/// 4-byte big-endian length-prefixed JSON framing over POSIX stream sockets.
public enum HelperWireCodec {
    public static func encodeFrame<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(value)
        guard payload.count <= MacFanCurveIdentifiers.maxIPCMessageBytes else {
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.string("helper.ipc.payload_too_large", fallback: "Message payload exceeds maximum size")
            )
        }
        var length = UInt32(payload.count).bigEndian
        var framed = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
        framed.append(payload)
        return framed
    }

    public static func decodePayload<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    public static func writeFrame<T: Encodable>(_ value: T, to fd: Int32) throws {
        let frame = try encodeFrame(value)
        try writeAll(frame, to: fd)
    }

    public static func readFrame<T: Decodable>(
        _ type: T.Type,
        from fd: Int32,
        maxBytes: Int = MacFanCurveIdentifiers.maxIPCMessageBytes
    ) throws -> T {
        let header = try readExact(count: MemoryLayout<UInt32>.size, from: fd)
        let length: UInt32 =
            (UInt32(header[0]) << 24)
            | (UInt32(header[1]) << 16)
            | (UInt32(header[2]) << 8)
            | UInt32(header[3])
        guard length > 0, Int(length) <= maxBytes else {
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.format("helper.ipc.invalid_frame_length", fallback: "Invalid frame length: %u", length)
            )
        }
        let body = try readExact(count: Int(length), from: fd)
        do {
            return try decodePayload(type, from: body)
        } catch {
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.format("helper.ipc.json_decode_failed", fallback: "JSON decoding failed: %@", error.localizedDescription)
            )
        }
    }

    public static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < rawBuffer.count {
                let ptr = base.advanced(by: totalSent)
                let remaining = rawBuffer.count - totalSent
                let written = Darwin.send(fd, ptr, remaining, 0)
                if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        throw FanControlError.timeout
                    }
                    throw FanControlError.helperUnavailable(
                        MacFanCurveL10n.format("helper.ipc.socket_write_failed", fallback: "Socket write failed (errno=%d)", err)
                    )
                }
                if written == 0 {
                    throw FanControlError.helperUnavailable(
                        MacFanCurveL10n.string("helper.ipc.peer_closed", fallback: "Connection closed by peer")
                    )
                }
                totalSent += written
            }
        }
    }

    public static func readExact(count: Int, from fd: Int32) throws -> Data {
        var buffer = Data(count: count)
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalRead = 0
            while totalRead < count {
                let ptr = base.advanced(by: totalRead)
                let remaining = count - totalRead
                let n = Darwin.recv(fd, ptr, remaining, 0)
                if n < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        throw FanControlError.timeout
                    }
                    throw FanControlError.helperUnavailable(
                        MacFanCurveL10n.format("helper.ipc.socket_read_failed", fallback: "Socket read failed (errno=%d)", err)
                    )
                }
                if n == 0 {
                    throw FanControlError.helperUnavailable(
                        MacFanCurveL10n.string("helper.ipc.helper_closed_early", fallback: "Helper closed the connection unexpectedly")
                    )
                }
                totalRead += n
            }
        }
        return buffer
    }

    public static func applySocketTimeouts(fd: Int32, timeoutSeconds: Double) {
        let clamped = max(0.2, timeoutSeconds)
        let secs = Int(clamped)
        let usecs = Int32((clamped - Double(secs)) * 1_000_000)
        var tv = timeval(tv_sec: secs, tv_usec: usecs)
        withUnsafePointer(to: &tv) { ptr in
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    }
}

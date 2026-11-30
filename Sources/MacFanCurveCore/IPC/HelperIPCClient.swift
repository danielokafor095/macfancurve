import Foundation
import Darwin

/// Abstraction for communicating with the privileged `MacFanCurveHelper` daemon (mockable in tests).
public protocol HelperIPCClientProtocol: Sendable {
    func isHelperInstalledOnDisk() -> Bool
    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse
    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse
}

public extension HelperIPCClientProtocol {
    func send(_ command: HelperCommand) async throws -> HelperResponse {
        try await send(command, timeoutSeconds: 3.0)
    }

    func sendSynchronously(_ command: HelperCommand) throws -> HelperResponse {
        try sendSynchronously(command, timeoutSeconds: 1.5)
    }
}

/// POSIX Unix Domain Socket client for talking to `MacFanCurveHelper`.
public struct UnixSocketHelperClient: HelperIPCClientProtocol, Sendable {
    /// Dedicated concurrent GCD queue isolating blocking POSIX `connect`/`send`/`recv` I/O
    /// from Swift Concurrency's fixed-width cooperative thread pool during 3–15s SMC unlocks.
    private static let ioQueue = DispatchQueue(
        label: "org.macfancurve.ipc-client",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public let socketPath: String
    public let helperBinaryPath: String
    public let launchDaemonPlistPath: String

    public init(
        socketPath: String = MacFanCurveIdentifiers.socketPath,
        helperBinaryPath: String = MacFanCurveIdentifiers.helperInstallPath,
        launchDaemonPlistPath: String = MacFanCurveIdentifiers.launchDaemonPlistPath
    ) {
        self.socketPath = socketPath
        self.helperBinaryPath = helperBinaryPath
        self.launchDaemonPlistPath = launchDaemonPlistPath
    }

    public func isHelperInstalledOnDisk() -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: helperBinaryPath) || fm.fileExists(atPath: launchDaemonPlistPath) || fm.fileExists(atPath: socketPath)
    }

    public func send(_ command: HelperCommand, timeoutSeconds: Double = 3.0) async throws -> HelperResponse {
        try await withCheckedThrowingContinuation { continuation in
            Self.ioQueue.async {
                do {
                    let response = try self.sendSynchronously(command, timeoutSeconds: timeoutSeconds)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double = 1.5) throws -> HelperResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.socket_create_failed", fallback: "Failed to create Unix socket (errno=%d)", errno)
            )
        }
        defer { _ = Darwin.close(fd) }

        HelperWireCodec.applySocketTimeouts(fd: fd, timeoutSeconds: timeoutSeconds)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxPathLen else {
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.string("helper.ipc.socket_path_too_long", fallback: "Socket path is too long")
            )
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            dst.initializeMemory(as: UInt8.self, repeating: 0)
            for (idx, byte) in pathBytes.enumerated() {
                dst[idx] = byte
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let connectResult: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connectResult != 0 {
            let err = errno
            if err == ENOENT || err == ECONNREFUSED {
                if !FileManager.default.fileExists(atPath: helperBinaryPath)
                    && !FileManager.default.fileExists(atPath: launchDaemonPlistPath)
                {
                    throw FanControlError.helperNotInstalled
                }
                throw FanControlError.helperUnavailable(
                    MacFanCurveL10n.format("helper.ipc.helper_not_running", fallback: "Background fan control helper is not running (errno=%d)", err)
                )
            }
            if err == EACCES || err == EPERM {
                throw FanControlError.permissionDenied(
                    MacFanCurveL10n.format("helper.ipc.socket_permission_denied", fallback: "Permission denied accessing helper socket (errno=%d)", err)
                )
            }
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.connect_failed", fallback: "Failed to connect to helper service (errno=%d)", err)
            )
        }

        let request = HelperRequest(command: command)
        var writeError: Error?
        do {
            try HelperWireCodec.writeFrame(request, to: fd)
        } catch {
            writeError = error
        }

        let response: HelperResponse
        do {
            response = try HelperWireCodec.readFrame(HelperResponse.self, from: fd)
        } catch {
            if let writeError {
                throw writeError
            }
            throw error
        }

        // Pre-auth peer rejections are sent before the daemon parses the request envelope,
        // so check unauthorizedPeer before enforcing requestID correlation.
        if !response.ok && response.errorCode == .unauthorizedPeer {
            throw FanControlError.permissionDenied(
                response.errorMessage ?? MacFanCurveL10n.string("helper.ipc.auth_failed", fallback: "Client authentication failed")
            )
        }

        guard response.requestID == request.id else {
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.string("helper.ipc.request_id_mismatch", fallback: "Response request ID mismatch")
            )
        }

        if !response.ok {
            let msg = response.errorMessage ?? MacFanCurveL10n.string("helper.ipc.unknown_error", fallback: "Helper returned an unknown error")
            switch response.errorCode {
            case .unauthorizedPeer:
                throw FanControlError.permissionDenied(msg)
            case .invalidRPM:
                throw FanControlError.smcWriteFailed(msg)
            case .smcFailure:
                throw FanControlError.smcWriteFailed(msg)
            case .protocolVersionMismatch, .invalidRequest:
                throw FanControlError.ipcProtocolError(msg)
            case .internalError, .none:
                throw FanControlError.helperUnavailable(msg)
            }
        }

        return response
    }
}

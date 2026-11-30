import Foundation
import Darwin
import os

/// Unix Domain Socket IPC server backing `MacFanCurveHelper` (fully runnable on temporary paths in unit tests).
public final class UnixSocketHelperServer: @unchecked Sendable {
    public let socketPath: String
    public let socketPermissions: mode_t
    public let maxConcurrentClients: Int
    public let clientTimeoutSeconds: Double
    public let processor: HelperCommandProcessor
    public let peerValidator: any HelperPeerValidating

    private struct WatchdogMetrics: Sendable {
        var isArmed: Bool = false
        var armCount: Int = 0
        var fireCount: Int = 0
        var scheduledDeadline: Date? = nil
    }

    private static let watchdogQueueKey = DispatchSpecificKey<UInt8>()

    private let clientQueue = DispatchQueue(label: "org.macfancurve.helper.clients", attributes: .concurrent)
    private let watchdogQueue = DispatchQueue(label: "org.macfancurve.helper.watchdog")
    private let watchdogLeeway: DispatchTimeInterval
    private let lifecycleLock = OSAllocatedUnfairLock(initialState: false)
    private let activeClientsLock = OSAllocatedUnfairLock(initialState: 0)
    private let watchdogMetricsLock = OSAllocatedUnfairLock(initialState: WatchdogMetrics())
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    /// On-demand single-shot watchdog timer (only accessed on `watchdogQueue`; `nil` whenever in Auto mode).
    private var watchdogTimer: DispatchSourceTimer?
    private var watchdogGeneration: UInt64 = 0

    public convenience init(
        socketPath: String = MacFanCurveIdentifiers.socketPath,
        socketPermissions: mode_t = 0o666,
        maxConcurrentClients: Int = 16,
        clientTimeoutSeconds: Double = MacFanCurveIdentifiers.helperWriteCommandTimeoutSeconds,
        processor: HelperCommandProcessor,
        peerValidator: any HelperPeerValidating = DefaultHelperPeerValidator()
    ) {
        self.init(
            socketPath: socketPath,
            socketPermissions: socketPermissions,
            maxConcurrentClients: maxConcurrentClients,
            clientTimeoutSeconds: clientTimeoutSeconds,
            processor: processor,
            peerValidator: peerValidator,
            watchdogLeeway: .milliseconds(200)
        )
    }

    init(
        socketPath: String = MacFanCurveIdentifiers.socketPath,
        socketPermissions: mode_t = 0o666,
        maxConcurrentClients: Int = 16,
        clientTimeoutSeconds: Double = MacFanCurveIdentifiers.helperWriteCommandTimeoutSeconds,
        processor: HelperCommandProcessor,
        peerValidator: any HelperPeerValidating = DefaultHelperPeerValidator(),
        watchdogLeeway: DispatchTimeInterval
    ) {
        self.socketPath = socketPath
        self.socketPermissions = socketPermissions
        self.maxConcurrentClients = max(1, maxConcurrentClients)
        self.clientTimeoutSeconds = max(1.0, clientTimeoutSeconds)
        self.processor = processor
        self.peerValidator = peerValidator
        self.watchdogLeeway = watchdogLeeway
        self.watchdogQueue.setSpecific(key: Self.watchdogQueueKey, value: 1)
    }

    deinit {
        stop(restoreAuto: false)
    }

    public func start() throws {
        let alreadyRunning = lifecycleLock.withLock { running -> Bool in
            if running { return true }
            running = true
            return false
        }
        guard !alreadyRunning else { return }

        unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            lifecycleLock.withLock { $0 = false }
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.server_socket_create_failed", fallback: "Failed to create server socket (errno=%d)", errno)
            )
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            _ = Darwin.close(fd)
            lifecycleLock.withLock { $0 = false }
            throw FanControlError.ipcProtocolError(
                MacFanCurveL10n.string("helper.ipc.server_socket_path_too_long", fallback: "Server socket path is too long")
            )
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            dst.initializeMemory(as: UInt8.self, repeating: 0)
            for (idx, byte) in pathBytes.enumerated() {
                dst[idx] = byte
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let bindResult: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            lifecycleLock.withLock { $0 = false }
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.server_bind_failed", fallback: "Failed to bind socket %@ (errno=%d)", socketPath, err)
            )
        }

        guard chmod(socketPath, socketPermissions) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            unlink(socketPath)
            lifecycleLock.withLock { $0 = false }
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.server_chmod_failed", fallback: "Failed to set socket permissions (errno=%d)", err)
            )
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            unlink(socketPath)
            lifecycleLock.withLock { $0 = false }
            throw FanControlError.helperUnavailable(
                MacFanCurveL10n.format("helper.ipc.server_listen_failed", fallback: "Failed to listen on socket (errno=%d)", err)
            )
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        self.listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: clientQueue)
        source.setEventHandler { [weak self] in
            self?.drainIncomingConnections()
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }
        self.acceptSource = source
        source.resume()

        // On-demand single-shot watchdog: stays completely disarmed (0 wakeups/s) in System Auto mode
        // and arms/reschedules a single timer only when manual/curve control holds an active failsafe lease.
        processor.setLeaseStateChangeHandler { [weak self] in
            self?.scheduleWatchdogSync()
        }
        scheduleWatchdogSync()
    }

    public func stop(restoreAuto: Bool = true) {
        let wasRunning = lifecycleLock.withLock { running -> Bool in
            guard running else { return false }
            running = false
            return true
        }
        guard wasRunning else { return }

        processor.setLeaseStateChangeHandler(nil)
        if DispatchQueue.getSpecific(key: Self.watchdogQueueKey) != nil {
            disarmWatchdogTimerOnQueue()
        } else {
            watchdogQueue.sync {
                self.disarmWatchdogTimerOnQueue()
            }
        }
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(socketPath)

        if restoreAuto {
            processor.restoreAutoOnShutdown()
        }
    }

    // MARK: - On-Demand Single-Shot Watchdog Timer

    var isWatchdogTimerArmed: Bool {
        watchdogMetricsLock.withLock { $0.isArmed }
    }

    var watchdogArmCount: Int {
        watchdogMetricsLock.withLock { $0.armCount }
    }

    var watchdogFireCount: Int {
        watchdogMetricsLock.withLock { $0.fireCount }
    }

    var watchdogScheduledDeadline: Date? {
        watchdogMetricsLock.withLock { $0.scheduledDeadline }
    }

    func flushWatchdogQueueForTesting() {
        watchdogQueue.sync {}
    }

    private func scheduleWatchdogSync() {
        watchdogQueue.async { [weak self] in
            self?.syncWatchdogTimerOnQueue()
        }
    }

    private func syncWatchdogTimerOnQueue() {
        guard lifecycleLock.withLock({ $0 }) else {
            disarmWatchdogTimerOnQueue()
            return
        }
        guard let lease = processor.currentFailsafeLeaseDeadline() else {
            disarmWatchdogTimerOnQueue()
            return
        }

        let remainingSeconds = lease.deadline.timeIntervalSince(lease.now)
        if remainingSeconds <= 0 {
            _ = processor.checkFailsafeLeaseExpiration()
            guard let refreshed = processor.currentFailsafeLeaseDeadline() else {
                disarmWatchdogTimerOnQueue()
                return
            }
            let nextDelay = max(0.01, refreshed.deadline.timeIntervalSince(refreshed.now))
            scheduleSingleShotWatchdogOnQueue(deadline: refreshed.deadline, delaySeconds: nextDelay)
            return
        }

        scheduleSingleShotWatchdogOnQueue(deadline: lease.deadline, delaySeconds: remainingSeconds)
    }

    private func scheduleSingleShotWatchdogOnQueue(deadline: Date, delaySeconds: TimeInterval) {
        if let existing = watchdogTimer {
            existing.setEventHandler {}
            existing.cancel()
            watchdogTimer = nil
        }

        watchdogGeneration &+= 1
        let generation = watchdogGeneration
        // Add a 5ms pad above the wall-clock delta so the single-shot wakeup lands at or just after
        // `leaseExpiresAt` on the first fire without needing a follow-up timer due to clock quantization.
        let clampedSeconds = min(max(delaySeconds + 0.005, 0.01), 3600.0)
        let delayNanoseconds = Int(clampedSeconds * 1_000_000_000.0)

        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(
            deadline: .now() + .nanoseconds(delayNanoseconds),
            repeating: .never,
            leeway: watchdogLeeway
        )
        timer.setEventHandler { [weak self] in
            self?.handleWatchdogTimerFired(expectedGeneration: generation)
        }
        watchdogTimer = timer
        watchdogMetricsLock.withLock { metrics in
            metrics.isArmed = true
            metrics.armCount += 1
            metrics.scheduledDeadline = deadline
        }
        timer.resume()
    }

    private func handleWatchdogTimerFired(expectedGeneration: UInt64) {
        guard expectedGeneration == watchdogGeneration else { return }
        guard lifecycleLock.withLock({ $0 }) else {
            disarmWatchdogTimerOnQueue()
            return
        }

        watchdogMetricsLock.withLock { $0.fireCount += 1 }
        _ = processor.checkFailsafeLeaseExpiration()

        guard let remaining = processor.currentFailsafeLeaseDeadline() else {
            disarmWatchdogTimerOnQueue()
            return
        }
        let nextDelay = max(0.01, remaining.deadline.timeIntervalSince(remaining.now))
        scheduleSingleShotWatchdogOnQueue(deadline: remaining.deadline, delaySeconds: nextDelay)
    }

    private func disarmWatchdogTimerOnQueue() {
        watchdogGeneration &+= 1
        if let existing = watchdogTimer {
            existing.setEventHandler {}
            existing.cancel()
            watchdogTimer = nil
        }
        watchdogMetricsLock.withLock { metrics in
            metrics.isArmed = false
            metrics.scheduledDeadline = nil
        }
    }

    private func drainIncomingConnections() {
        let fd = listenFD
        guard fd >= 0 else { return }

        while true {
            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                break
            }

            let admitted = activeClientsLock.withLock { count -> Bool in
                guard count < maxConcurrentClients else { return false }
                count += 1
                return true
            }
            guard admitted else {
                _ = Darwin.close(clientFD)
                continue
            }

            clientQueue.async { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFD)
                    return
                }
                self.handleClientConnection(fd: clientFD)
            }
        }
    }

    private func handleClientConnection(fd: Int32) {
        defer {
            _ = Darwin.close(fd)
            activeClientsLock.withLock { $0 = max(0, $0 - 1) }
        }
        HelperWireCodec.applySocketTimeouts(fd: fd, timeoutSeconds: clientTimeoutSeconds)

        // Validate peer credentials BEFORE reading/parsing untrusted frames.
        let peer = HelperPeerIdentity.extract(from: fd)
        if case .denied(let reason) = peerValidator.validate(peer: peer) {
            let rejection = HelperResponse.failure(
                requestID: UUID(),
                code: .unauthorizedPeer,
                message: reason
            )
            try? HelperWireCodec.writeFrame(rejection, to: fd)
            return
        }

        let request: HelperRequest
        do {
            request = try HelperWireCodec.readFrame(HelperRequest.self, from: fd)
        } catch {
            return
        }

        let response = processor.handle(request)
        try? HelperWireCodec.writeFrame(response, to: fd)
    }
}

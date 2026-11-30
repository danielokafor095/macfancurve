import Foundation
import Darwin

/// Snapshot of a running OS process.
public struct RunningProcessSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let name: String
    public let executablePath: String

    public init(pid: Int32, name: String, executablePath: String) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
    }
}

/// Abstraction for listing running processes (mockable in unit tests).
public protocol ProcessInspecting: Sendable {
    func runningProcesses() -> [RunningProcessSnapshot]
}

/// Zero-subprocess process inspector using macOS `libproc`.
public struct DarwinProcessInspector: ProcessInspecting, Sendable {
    /// macOS `p_comm` (`MAXCOMLEN`) is 16 bytes (15 chars + NUL); names at or above this length may be truncated.
    private static let possibleTruncationLength = 15

    public init() {}

    public func runningProcesses() -> [RunningProcessSnapshot] {
        // Note: proc_listallpids takes buffer size in bytes, but returns the number of PIDs (not bytes).
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = Int(estimatedCount) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let returnedCount = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard returnedCount > 0 else { return [] }

        let count = min(Int(returnedCount), capacity)
        var snapshots: [RunningProcessSnapshot] = []
        snapshots.reserveCapacity(count)

        var nameBuffer = [CChar](repeating: 0, count: 256)
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }

            let nameLen = Int(proc_name(pid, &nameBuffer, UInt32(nameBuffer.count)))
            if nameLen > 0 {
                let procName = Self.decodeUTF8(from: nameBuffer, length: nameLen)
                let execPath: String
                if nameLen >= Self.possibleTruncationLength {
                    let pathLen = Int(proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)))
                    execPath = pathLen > 0 ? Self.decodeUTF8(from: pathBuffer, length: pathLen) : ""
                } else {
                    execPath = ""
                }
                snapshots.append(RunningProcessSnapshot(pid: pid, name: procName, executablePath: execPath))
            } else {
                let pathLen = Int(proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)))
                guard pathLen > 0 else { continue }
                let execPath = Self.decodeUTF8(from: pathBuffer, length: pathLen)
                let procName = ConflictDetector.executableBasename(from: execPath)
                guard !procName.isEmpty else { continue }
                snapshots.append(RunningProcessSnapshot(pid: pid, name: procName, executablePath: execPath))
            }
        }

        return snapshots
    }

    /// Fast-path process scan for `ConflictDetector`: queries `proc_name` first and avoids `String` allocations
    /// and `proc_pidpath` syscalls for the vast majority of unrelated OS processes.
    func candidateProcesses(
        matching controllers: [ConflictDetector.PreparedController],
        excludingPID: Int32
    ) -> [RunningProcessSnapshot] {
        guard !controllers.isEmpty else { return [] }
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = Int(estimatedCount) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let returnedCount = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard returnedCount > 0 else { return [] }

        let count = min(Int(returnedCount), capacity)
        let hasNonASCIINeedle = controllers.contains { !$0.isASCII }
        var candidates: [RunningProcessSnapshot] = []
        var nameBuffer = [CChar](repeating: 0, count: 256)
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0, pid != excludingPID else { continue }

            let nameLen = Int(proc_name(pid, &nameBuffer, UInt32(nameBuffer.count)))
            if nameLen > 0 {
                let mightMatch: Bool
                if hasNonASCIINeedle {
                    mightMatch = true
                } else {
                    mightMatch = nameBuffer.withUnsafeBytes { rawBuf in
                        let bytes = UnsafeBufferPointer(
                            start: rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            count: min(nameLen, rawBuf.count)
                        )
                        return ConflictDetector.mightMatchASCIIBuffer(
                            bytes,
                            controllers: controllers,
                            allowTruncatedPrefix: nameLen >= Self.possibleTruncationLength
                        )
                    }
                }
                guard mightMatch else { continue }

                let procName = Self.decodeUTF8(from: nameBuffer, length: nameLen)
                let pathLen = Int(proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)))
                let execPath = pathLen > 0 ? Self.decodeUTF8(from: pathBuffer, length: pathLen) : ""
                candidates.append(RunningProcessSnapshot(pid: pid, name: procName, executablePath: execPath))
            } else {
                let pathLen = Int(proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)))
                guard pathLen > 0 else { continue }
                let execPath = Self.decodeUTF8(from: pathBuffer, length: pathLen)
                let procName = ConflictDetector.executableBasename(from: execPath)
                guard !procName.isEmpty else { continue }
                candidates.append(RunningProcessSnapshot(pid: pid, name: procName, executablePath: execPath))
            }
        }

        return candidates
    }

    private static func decodeUTF8(from buffer: [CChar], length: Int) -> String {
        buffer.withUnsafeBytes { rawBuf in
            let clamped = min(length, rawBuf.count)
            guard clamped > 0, let base = rawBuf.baseAddress else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: base, count: clamped), as: UTF8.self)
        }
    }
}

/// Detects both competing fan-control processes and unexpected SMC mode/target drift.
public struct ConflictDetector: Sendable {
    struct PreparedController: Sendable {
        let processName: String
        let displayName: String
        let needleUTF8: [UInt8]
        let isASCII: Bool
    }

    /// Static precomputed lowercase UTF-8 needles for built-in known competing controllers.
    private static let staticLowercasedASCIINeedles: [String: [UInt8]] = [
        "com.crystalidea.macsfancontrol.smcwrite": Array("com.crystalidea.macsfancontrol.smcwrite".utf8),
        "Macs Fan Control": Array("macs fan control".utf8),
        "MacsFanControl": Array("macsfancontrol".utf8),
        "iStatMenusFans": Array("istatmenusfans".utf8),
        "TGProHelper": Array("tgprohelper".utf8),
        "TG Pro": Array("tg pro".utf8),
        "TGPro": Array("tgpro".utf8),
        "smcFanControl": Array("smcfancontrol".utf8),
        "eu.exelban.Stats.SMC.Helper": Array("eu.exelban.stats.smc.helper".utf8),
    ]

    public let processInspector: any ProcessInspecting
    public let knownControllers: [(processName: String, displayName: String)]
    public let selfPID: Int32
    private let preparedControllers: [PreparedController]

    public init(
        processInspector: any ProcessInspecting = DarwinProcessInspector(),
        knownControllers: [(processName: String, displayName: String)] = MacFanCurveIdentifiers.competingControllers,
        selfPID: Int32 = getpid()
    ) {
        self.processInspector = processInspector
        self.knownControllers = knownControllers
        self.selfPID = selfPID
        self.preparedControllers = knownControllers.map { known in
            if let cached = Self.staticLowercasedASCIINeedles[known.processName] {
                return PreparedController(
                    processName: known.processName,
                    displayName: known.displayName,
                    needleUTF8: cached,
                    isASCII: true
                )
            }
            let asciiOnly = known.processName.utf8.allSatisfy { $0 < 0x80 }
            let needleBytes: [UInt8] = asciiOnly
                ? known.processName.utf8.map(Self.asciiLower)
                : Array(known.processName.lowercased().utf8)
            return PreparedController(
                processName: known.processName,
                displayName: known.displayName,
                needleUTF8: needleBytes,
                isASCII: asciiOnly
            )
        }
    }

    /// Pure string basename extraction after the final `/` (strips trailing `/`, zero filesystem `lstat()` calls).
    public static func executableBasename(from path: String) -> String {
        let utf8 = path.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] == UInt8(ascii: "/") {
                end = prev
            } else {
                break
            }
        }
        guard end > utf8.startIndex else { return "" }

        var start = end
        while start > utf8.startIndex {
            let prev = utf8.index(before: start)
            if utf8[prev] == UInt8(ascii: "/") {
                break
            }
            start = prev
        }
        return String(decoding: utf8[start..<end], as: UTF8.self)
    }

    public func detectRunningControllers() -> [CompetingControllerInfo] {
        guard !preparedControllers.isEmpty else { return [] }
        let processes: [RunningProcessSnapshot]
        if let darwinInspector = processInspector as? DarwinProcessInspector {
            processes = darwinInspector.candidateProcesses(matching: preparedControllers, excludingPID: selfPID)
        } else {
            processes = processInspector.runningProcesses()
        }

        var detected: [CompetingControllerInfo] = []
        var seen = Set<String>()

        for proc in processes where proc.pid != selfPID {
            let baseName = proc.executablePath.isEmpty ? "" : Self.executableBasename(from: proc.executablePath)
            guard let matched = matchController(procName: proc.name, baseName: baseName) else {
                continue
            }

            let key = "\(matched.processName)-\(proc.pid)"
            if seen.insert(key).inserted {
                detected.append(
                    CompetingControllerInfo(
                        processName: matched.processName,
                        displayName: matched.displayName,
                        pid: proc.pid,
                        source: .runningProcess
                    )
                )
            }
        }

        return detected
    }

    private func matchController(procName: String, baseName: String) -> PreparedController? {
        for known in preparedControllers {
            if Self.matchesExact(procName, needle: known) || (!baseName.isEmpty && Self.matchesExact(baseName, needle: known)) {
                return known
            }
        }
        for known in preparedControllers {
            if Self.matchesContains(procName, needle: known) || (!baseName.isEmpty && Self.matchesContains(baseName, needle: known)) {
                return known
            }
        }
        return nil
    }

    static func mightMatchASCIIBuffer(
        _ bytes: UnsafeBufferPointer<UInt8>,
        controllers: [PreparedController],
        allowTruncatedPrefix: Bool
    ) -> Bool {
        guard !bytes.isEmpty else { return false }
        for controller in controllers {
            let needle = controller.needleUTF8
            if containsASCII(bytes, lowerNeedle: needle) {
                return true
            }
            if allowTruncatedPrefix && needle.count > bytes.count && isASCIIPrefix(bytes, ofLowerNeedle: needle) {
                return true
            }
        }
        return false
    }

    private static func matchesExact(_ text: String, needle: PreparedController) -> Bool {
        if needle.isASCII {
            return withUTF8Bytes(of: text) { equalsASCII($0, lowerNeedle: needle.needleUTF8) }
        }
        return Array(text.lowercased().utf8) == needle.needleUTF8
    }

    private static func matchesContains(_ text: String, needle: PreparedController) -> Bool {
        guard !needle.needleUTF8.isEmpty else { return false }
        if needle.isASCII {
            return withUTF8Bytes(of: text) { containsASCII($0, lowerNeedle: needle.needleUTF8) }
        }
        let lowerBytes = Array(text.lowercased().utf8)
        return lowerBytes.withUnsafeBufferPointer { containsRawBytes($0, needle: needle.needleUTF8) }
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    private static func withUTF8Bytes<R>(of text: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        if let result = text.utf8.withContiguousStorageIfAvailable(body) {
            return result
        }
        let fallback = Array(text.utf8)
        return fallback.withUnsafeBufferPointer(body)
    }

    private static func equalsASCII(_ bytes: UnsafeBufferPointer<UInt8>, lowerNeedle: [UInt8]) -> Bool {
        guard bytes.count == lowerNeedle.count else { return false }
        for idx in 0..<bytes.count {
            if asciiLower(bytes[idx]) != lowerNeedle[idx] { return false }
        }
        return true
    }

    private static func containsASCII(_ bytes: UnsafeBufferPointer<UInt8>, lowerNeedle: [UInt8]) -> Bool {
        let needleCount = lowerNeedle.count
        guard needleCount > 0, bytes.count >= needleCount else { return false }
        let first = lowerNeedle[0]
        let maxStart = bytes.count - needleCount
        var start = 0
        while start <= maxStart {
            if asciiLower(bytes[start]) == first {
                var offset = 1
                while offset < needleCount && asciiLower(bytes[start &+ offset]) == lowerNeedle[offset] {
                    offset &+= 1
                }
                if offset == needleCount { return true }
            }
            start &+= 1
        }
        return false
    }

    private static func isASCIIPrefix(_ bytes: UnsafeBufferPointer<UInt8>, ofLowerNeedle lowerNeedle: [UInt8]) -> Bool {
        guard !bytes.isEmpty, bytes.count <= lowerNeedle.count else { return false }
        for idx in 0..<bytes.count {
            if asciiLower(bytes[idx]) != lowerNeedle[idx] { return false }
        }
        return true
    }

    private static func containsRawBytes(_ bytes: UnsafeBufferPointer<UInt8>, needle: [UInt8]) -> Bool {
        let needleCount = needle.count
        guard needleCount > 0, bytes.count >= needleCount else { return false }
        let first = needle[0]
        let maxStart = bytes.count - needleCount
        var start = 0
        while start <= maxStart {
            if bytes[start] == first {
                var offset = 1
                while offset < needleCount && bytes[start &+ offset] == needle[offset] {
                    offset &+= 1
                }
                if offset == needleCount { return true }
            }
            start &+= 1
        }
        return false
    }
}

/// Tracks consecutive SMC state drift polls to distinguish brief hardware transitions from genuine external interference.
public struct SMCDriftTracker: Sendable {
    public let toleranceRPM: Int
    public let requiredConsecutiveDrifts: Int

    private var consecutiveDriftCount: Int = 0

    public init(toleranceRPM: Int = 250, requiredConsecutiveDrifts: Int = 2) {
        self.toleranceRPM = max(50, toleranceRPM)
        self.requiredConsecutiveDrifts = max(1, requiredConsecutiveDrifts)
    }

    public mutating func reset() {
        consecutiveDriftCount = 0
    }

    /// Evaluates observed fans against expected manual targets. Returns a drift conflict once consecutive drift threshold is met.
    public mutating func evaluate(
        expectedManualTargets: [Int: Int]?,
        observedFans: [FanInfo]
    ) -> CompetingControllerInfo? {
        guard let expected = expectedManualTargets, !expected.isEmpty, !observedFans.isEmpty else {
            consecutiveDriftCount = 0
            return nil
        }

        var driftReasons: [String] = []
        for fan in observedFans {
            guard let expectedRPM = expected[fan.index] else { continue }
            if fan.mode != .manual {
                driftReasons.append(MacFanCurveL10n.format("conflict.drift.reset_auto", fan.name))
            } else if abs(fan.targetRPM - expectedRPM) > toleranceRPM {
                driftReasons.append(MacFanCurveL10n.format("conflict.drift.rpm_changed", fan.name, fan.targetRPM, expectedRPM))
            }
        }

        if driftReasons.isEmpty {
            consecutiveDriftCount = 0
            return nil
        }

        consecutiveDriftCount += 1
        guard consecutiveDriftCount >= requiredConsecutiveDrifts else {
            return nil
        }

        let expectedDesc = expected.sorted { $0.key < $1.key }
            .map { "F\($0.key)=\($0.value) RPM" }
            .joined(separator: ", ")
        let observedDesc = driftReasons.joined(separator: MacFanCurveL10n.string("conflict.drift.separator"))

        return CompetingControllerInfo(
            processName: "ExternalSMCController",
            displayName: MacFanCurveL10n.string("conflict.drift.display_name"),
            pid: nil,
            source: .smcStateDrift(expected: expectedDesc, observed: observedDesc)
        )
    }
}

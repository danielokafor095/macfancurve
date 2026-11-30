import MacFanCurveCore
import Foundation
import os

enum HelperInstallError: Error, LocalizedError, Equatable {
    case cancelled
    case helperBinaryNotFound
    case invalidPath(String)
    case authorizationFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return MacFanCurveL10n.string("helper.installer.cancelled")
        case .helperBinaryNotFound:
            return MacFanCurveL10n.string("helper.installer.binary_missing")
        case .invalidPath(let detail):
            return MacFanCurveL10n.format("helper.installer.invalid_path", detail)
        case .authorizationFailed(let detail):
            return MacFanCurveL10n.format("helper.installer.auth_failed", detail)
        }
    }
}

/// Installs and uninstalls the privileged `MacFanCurveHelper` LaunchDaemon via an out-of-process
/// `/usr/bin/osascript -` invocation running asynchronously on a dedicated serial `DispatchQueue`.
/// Running OSA out-of-process keeps Apple Event Manager and `SecurityAgent` completely off the
/// Swift Concurrency cooperative pool and main thread so other macOS apps are never stalled.
struct HelperInstaller: Sendable {
    static let osascriptExecutableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    static let osascriptArguments = ["-"]

    private static let executionQueue = DispatchQueue(label: "org.macfancurve.helper-installer")
    private static let pipeDrainFallbackMs = 250

    /// Locates the bundled `MacFanCurveHelper` executable inside `MacFanCurve.app` (with build-directory fallback for dev runs).
    func locateBundledHelperBinary() -> URL? {
        let fm = FileManager.default
        let bundleURL = Bundle.main.bundleURL

        var candidates: [URL] = [
            bundleURL.appendingPathComponent("Contents/Library/HelperTools/\(MacFanCurveIdentifiers.helperLabel)"),
            bundleURL.appendingPathComponent("Contents/Library/HelperTools/MacFanCurveHelper"),
            bundleURL.appendingPathComponent("Contents/Helpers/MacFanCurveHelper"),
            bundleURL.appendingPathComponent("Contents/MacOS/MacFanCurveHelper"),
        ]

        if let execURL = Bundle.main.executableURL {
            let execDir = execURL.deletingLastPathComponent()
            candidates.append(execDir.appendingPathComponent("MacFanCurveHelper"))
            candidates.append(execDir.appendingPathComponent(MacFanCurveIdentifiers.helperLabel))
        }

        for candidate in candidates {
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// Installs or upgrades `MacFanCurveHelper` into `/Library/PrivilegedHelperTools/` and registers the LaunchDaemon in `/Library/LaunchDaemons/`.
    func installHelper(isUpgrade: Bool = false) async throws {
        guard let sourceBinary = locateBundledHelperBinary() else {
            throw HelperInstallError.helperBinaryNotFound
        }
        try validateShellPath(sourceBinary.path)

        let plistContent = MacFanCurveIdentifiers.launchDaemonPlistContent()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-helper-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempPlistURL = tempDir.appendingPathComponent("\(MacFanCurveIdentifiers.helperLabel).plist")
        try validateShellPath(tempPlistURL.path)
        try plistContent.write(to: tempPlistURL, atomically: true, encoding: .utf8)

        let command = HelperLaunchDaemonCommandBuilder.installCommand(
            sourceBinaryPath: sourceBinary.path,
            sourcePlistPath: tempPlistURL.path
        )
        let prompt = isUpgrade
            ? MacFanCurveL10n.string("helper.installer.prompt_upgrade")
            : MacFanCurveL10n.string("helper.installer.prompt_install")

        try await runPrivilegedShellScript(command, prompt: prompt)
    }

    /// Stops and removes the privileged `MacFanCurveHelper` LaunchDaemon cleanly (SIGTERM triggers Auto-restore inside the helper).
    func uninstallHelper() async throws {
        let command = HelperLaunchDaemonCommandBuilder.uninstallCommand()

        try await runPrivilegedShellScript(
            command,
            prompt: MacFanCurveL10n.string("helper.installer.prompt_uninstall")
        )
    }

    // MARK: - Testable Script Construction & Error Parsing

    static func buildPrivilegedAppleScript(shellCommand: String, prompt: String) -> String {
        let escapedCommand = appleScriptEscape(shellCommand)
        let escapedPrompt = appleScriptEscape(prompt)
        return "do shell script \"\(escapedCommand)\" with prompt \"\(escapedPrompt)\" with administrator privileges\n"
    }

    static func parseOSAScriptFailure(terminationStatus: Int32, stderr: String) -> HelperInstallError {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("(-128)") || trimmed.contains("error -128") {
            return .cancelled
        }
        guard !trimmed.isEmpty else {
            return .authorizationFailed(
                MacFanCurveL10n.format("helper.installer.unknown_auth_error", Int(terminationStatus))
            )
        }
        let cleaned: String
        if let range = trimmed.range(of: "execution error: ") {
            cleaned = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            cleaned = trimmed
        }
        return .authorizationFailed(cleaned.isEmpty ? trimmed : cleaned)
    }

    // MARK: - Asynchronous Out-of-Process Execution

    private func runPrivilegedShellScript(_ shellCommand: String, prompt: String) async throws {
        let scriptSource = Self.buildPrivilegedAppleScript(shellCommand: shellCommand, prompt: prompt)
        _ = try await Self.runOSAScriptProcess(scriptSource: scriptSource)
    }

    @discardableResult
    static func runOSAScriptProcess(
        executableURL: URL = osascriptExecutableURL,
        arguments: [String] = osascriptArguments,
        scriptSource: String
    ) async throws -> String {
        if Task.isCancelled {
            throw HelperInstallError.cancelled
        }
        guard let scriptData = scriptSource.data(using: .utf8) else {
            throw HelperInstallError.authorizationFailed(MacFanCurveL10n.string("helper.installer.script_init_failed"))
        }

        let processBox = LockedProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                executionQueue.async {
                    let process = Process()
                    process.executableURL = executableURL
                    process.arguments = arguments

                    let stdinPipe = Pipe()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    let stdoutCollector = LockedPipeCollector()
                    let stderrCollector = LockedPipeCollector()
                    let ioGroup = DispatchGroup()
                    let stdoutClosed = OSAllocatedUnfairLock(initialState: false)
                    let stderrClosed = OSAllocatedUnfairLock(initialState: false)
                    let completionGuard = OSAllocatedUnfairLock(initialState: false)

                    let stdoutHandle = stdoutPipe.fileHandleForReading
                    let stderrHandle = stderrPipe.fileHandleForReading

                    @Sendable func markPipeEOF(_ flag: OSAllocatedUnfairLock<Bool>) {
                        let shouldLeave = flag.withLock { alreadyClosed -> Bool in
                            guard !alreadyClosed else { return false }
                            alreadyClosed = true
                            return true
                        }
                        if shouldLeave {
                            ioGroup.leave()
                        }
                    }

                    ioGroup.enter()
                    stdoutHandle.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            markPipeEOF(stdoutClosed)
                        } else {
                            stdoutCollector.append(chunk)
                        }
                    }

                    ioGroup.enter()
                    stderrHandle.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            markPipeEOF(stderrClosed)
                        } else {
                            stderrCollector.append(chunk)
                        }
                    }

                    @Sendable func resumeOnce(_ result: Result<String, Error>) {
                        let shouldResume = completionGuard.withLock { alreadyResumed -> Bool in
                            guard !alreadyResumed else { return false }
                            alreadyResumed = true
                            return true
                        }
                        guard shouldResume else { return }
                        processBox.clearProcess()
                        stdoutHandle.readabilityHandler = nil
                        stderrHandle.readabilityHandler = nil
                        markPipeEOF(stdoutClosed)
                        markPipeEOF(stderrClosed)
                        try? stdoutHandle.close()
                        try? stderrHandle.close()
                        continuation.resume(with: result)
                    }

                    process.terminationHandler = { terminated in
                        let status = terminated.terminationStatus
                        let finalize: @Sendable () -> Void = {
                            if processBox.wasCancelled {
                                resumeOnce(.failure(HelperInstallError.cancelled))
                            } else if status == 0 {
                                let out = String(decoding: stdoutCollector.snapshot(), as: UTF8.self)
                                resumeOnce(.success(out))
                            } else {
                                let err = String(decoding: stderrCollector.snapshot(), as: UTF8.self)
                                resumeOnce(.failure(Self.parseOSAScriptFailure(terminationStatus: status, stderr: err)))
                            }
                        }
                        ioGroup.notify(queue: executionQueue, execute: finalize)
                        executionQueue.asyncAfter(
                            deadline: .now() + .milliseconds(pipeDrainFallbackMs),
                            execute: finalize
                        )
                    }

                    guard processBox.setIfNotCancelled(process) else {
                        try? stdinPipe.fileHandleForWriting.close()
                        resumeOnce(.failure(HelperInstallError.cancelled))
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        try? stdinPipe.fileHandleForWriting.close()
                        let resultError: Error = processBox.wasCancelled
                            ? HelperInstallError.cancelled
                            : HelperInstallError.authorizationFailed(error.localizedDescription)
                        resumeOnce(.failure(resultError))
                        return
                    }

                    if processBox.wasCancelled {
                        try? stdinPipe.fileHandleForWriting.close()
                        if process.isRunning {
                            process.terminate()
                        }
                        return
                    }

                    do {
                        if !scriptData.isEmpty {
                            try stdinPipe.fileHandleForWriting.write(contentsOf: scriptData)
                        }
                        try stdinPipe.fileHandleForWriting.close()
                    } catch {
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                }
            }
        } onCancel: {
            processBox.markCancelled()
            executionQueue.async {
                processBox.terminateIfRunning()
            }
        }
    }

    private func validateShellPath(_ path: String) throws {
        guard !path.isEmpty else {
            throw HelperInstallError.invalidPath(MacFanCurveL10n.string("helper.installer.empty_path"))
        }
        if path.contains("\0") || path.contains("\n") || path.contains("\r") {
            throw HelperInstallError.invalidPath(MacFanCurveL10n.string("helper.installer.illegal_path_chars"))
        }
    }

    static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

private final class LockedProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    var wasCancelled: Bool {
        lock.withLock { isCancelled }
    }

    func setIfNotCancelled(_ next: Process) -> Bool {
        lock.withLock {
            guard !isCancelled else { return false }
            process = next
            return true
        }
    }

    func clearProcess() {
        lock.withLock { process = nil }
    }

    func markCancelled() {
        lock.withLock { isCancelled = true }
    }

    func terminateIfRunning() {
        let running = lock.withLock { process }
        if let running, running.isRunning {
            running.terminate()
        }
    }
}

private final class LockedPipeCollector: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: Data())

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        storage.withLock { $0.append(data) }
    }

    func snapshot() -> Data {
        storage.withLock { $0 }
    }
}

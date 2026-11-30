import Foundation

/// Outcome of invoking privileged helper installation or upgrade.
public enum HelperInstallOutcome: Sendable, Equatable {
    case installed
    case cancelled
}

/// Pure shell command builder for privileged `MacFanCurveHelper` LaunchDaemon install/uninstall.
///
/// Key design invariant: after `launchctl bootstrap system <plist>` on a daemon with
/// `RunAtLoad = true` and `KeepAlive = true`, `launchd` immediately spawns the helper.
/// Never follow `bootstrap` with `launchctl kickstart -k`: sending `SIGTERM` milliseconds
/// after spawn kills the process during macOS first-exec `syspolicyd` verification and
/// triggers `launchd`'s `ThrottleInterval` respawn penalty.
public enum HelperLaunchDaemonCommandBuilder {
    public static func installCommand(
        sourceBinaryPath: String,
        sourcePlistPath: String,
        destinationBinaryPath: String = MacFanCurveIdentifiers.helperInstallPath,
        destinationPlistPath: String = MacFanCurveIdentifiers.launchDaemonPlistPath,
        socketPath: String = MacFanCurveIdentifiers.socketPath,
        helperLabel: String = MacFanCurveIdentifiers.helperLabel
    ) -> String {
        let srcBin = shellQuote(sourceBinaryPath)
        let srcPlist = shellQuote(sourcePlistPath)
        let dstBin = shellQuote(destinationBinaryPath)
        let dstPlist = shellQuote(destinationPlistPath)
        let sockPath = shellQuote(socketPath)
        let serviceTarget = shellQuote("system/\(helperLabel)")

        // Join with "; " under `set -e` and isolate optional `|| true` commands in subshells so
        // POSIX left-associative `&& ... || true` never swallows `install` or `bootstrap` failures.
        // Retry `bootstrap` once after a short pause if `bootout` teardown was still settling.
        let bootstrapWithRetry =
            "(/bin/launchctl bootstrap system \(dstPlist) >/dev/null 2>&1"
            + " || (sleep 0.2; (/bin/launchctl bootout \(serviceTarget) >/dev/null 2>&1 || true);"
            + " /bin/launchctl bootstrap system \(dstPlist)))"

        return [
            "set -e",
            "mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons",
            "(/bin/launchctl bootout \(serviceTarget) >/dev/null 2>&1 || true)",
            "rm -f \(sockPath)",
            "install -m 755 -o root -g wheel \(srcBin) \(dstBin)",
            "install -m 644 -o root -g wheel \(srcPlist) \(dstPlist)",
            "(/bin/launchctl enable \(serviceTarget) >/dev/null 2>&1 || true)",
            bootstrapWithRetry,
        ].joined(separator: "; ")
    }

    public static func uninstallCommand(
        destinationBinaryPath: String = MacFanCurveIdentifiers.helperInstallPath,
        destinationPlistPath: String = MacFanCurveIdentifiers.launchDaemonPlistPath,
        socketPath: String = MacFanCurveIdentifiers.socketPath,
        logPath: String = MacFanCurveIdentifiers.helperLogPath,
        helperLabel: String = MacFanCurveIdentifiers.helperLabel
    ) -> String {
        let dstBin = shellQuote(destinationBinaryPath)
        let dstPlist = shellQuote(destinationPlistPath)
        let sockPath = shellQuote(socketPath)
        let logFile = shellQuote(logPath)
        let serviceTarget = shellQuote("system/\(helperLabel)")

        return [
            "set -e",
            "(/bin/launchctl bootout \(serviceTarget) >/dev/null 2>&1 || true)",
            "rm -f \(dstPlist) \(dstBin) \(sockPath) \(logFile)",
        ].joined(separator: "; ")
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

/// Coordinates on-demand helper verification, upgrade/install prompting, and readiness polling.
///
/// Always performs a lightweight live probe before requesting administrator authorization when
/// cached state is anything other than `.connected`, eliminating spurious prompts caused by
/// stale `.notInstalled`, `.disconnected`, `.permissionDenied`, or outdated `.needsUpdate` state.
public enum HelperProvisioningCoordinator {
    /// Adaptive readiness probe intervals (total budget 3.8s, first check at 40ms) covering both
    /// instant warm starts and first-exec macOS `syspolicyd` provenance scans without a blind 250ms stall.
    public static let defaultReadinessPollDelaysMs: [Int] = [
        40, 60, 80, 100, 100, 120, 150, 150, 200, 200,
        250, 250, 250, 250, 300, 300, 300, 300, 300, 300,
    ]

    /// Ensures the privileged helper is ready before issuing a fan control write command.
    /// - Returns `true` when control can proceed.
    /// - Returns `false` when the user cancelled administrator authorization and no usable helper exists.
    /// - Throws when installation fails or the freshly started helper never becomes reachable within the poll window.
    public static func ensureReady(
        isolation: isolated (any Actor)? = #isolation,
        currentStatus: () async -> HelperConnectionStatus,
        recheckConnection: () async -> HelperConnectionStatus,
        installHelper: (_ isUpgrade: Bool) async throws -> HelperInstallOutcome,
        waitDelaysMs: [Int] = defaultReadinessPollDelaysMs,
        sleepMilliseconds: (Int) async -> Void = { ms in
            try? await Task.sleep(for: .milliseconds(ms))
        }
    ) async throws -> Bool {
        if case .connected = await currentStatus() {
            return true
        }

        // Always perform a lightweight live helper check before asking for admin authorization.
        let probed = await recheckConnection()
        if case .connected = probed {
            return true
        }

        let isUpgrade: Bool = {
            if case .needsUpdate = probed { return true }
            return false
        }()

        let outcome = try await installHelper(isUpgrade)
        if outcome == .cancelled {
            // If an older compatible helper is still connected, gracefully proceed via it.
            return isUpgrade && probed.canControlFans
        }

        var latest = probed
        for (index, delayMs) in waitDelaysMs.enumerated() {
            await sleepMilliseconds(delayMs)
            latest = await recheckConnection()
            if case .connected = latest {
                return true
            }
            if !isUpgrade && latest.canControlFans {
                return true
            }
            if index == waitDelaysMs.count - 1 && latest.canControlFans {
                return true
            }
        }

        if latest.canControlFans {
            return true
        }

        throw FanControlError.helperUnavailable(
            MacFanCurveL10n.string("helper.ipc.start_timeout", fallback: "Background fan control helper timed out while starting. Please try again.")
        )
    }
}

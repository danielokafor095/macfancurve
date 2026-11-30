import Foundation
import SMCKit

/// Re-exported Apple Silicon M-series hardware identity for UI and service consumers importing `MacFanCurveCore`.
public typealias AppleSiliconChipInfo = SMCKit.AppleSiliconChipInfo

/// Shared identifiers, filesystem paths, and LaunchDaemon template shared across `MacFanCurveApp`, `MacFanCurveHelper`, and `MacFanCurveCore`.
public enum MacFanCurveIdentifiers {
    public static let appName = "MacFanCurve"
    public static let bundleIdentifier = "org.macfancurve.app"
    public static let helperLabel = "org.macfancurve.helper"
    public static let helperVersion = "1.0.0"
    public static let helperProtocolVersion = 1

    /// IPC read/write timeout for privileged fan write commands (headroom above 15.0s Apple Silicon unlock window).
    public static let helperWriteCommandTimeoutSeconds: Double = 20.0

    public static let helperInstallPath = "/Library/PrivilegedHelperTools/org.macfancurve.helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/org.macfancurve.helper.plist"
    public static let socketPath = "/var/run/org.macfancurve.helper.sock"
    public static let helperLogPath = "/var/log/org.macfancurve.helper.log"

    public static let applicationSupportDirectoryName = "MacFanCurve"
    public static let presetsFileName = "presets.json"
    public static let preferencesFileName = "preferences.json"

    /// Default client heartbeat failsafe lease duration (seconds) when `restoreAutoOnQuit` is enabled.
    public static let defaultFailsafeLeaseSeconds: Double = 20.0

    /// Maximum IPC message payload size (64 KiB).
    public static let maxIPCMessageBytes: Int = 65_536

    /// Known competing fan-control processes and background helpers checked by `ConflictDetector` (most-specific first).
    public static var competingControllers: [(processName: String, displayName: String)] {
        [
            ("com.crystalidea.macsfancontrol.smcwrite", MacFanCurveL10n.string("conflict.macs_fan_control_helper")),
            ("Macs Fan Control", "Macs Fan Control"),
            ("MacsFanControl", "Macs Fan Control"),
            ("iStatMenusFans", "iStat Menus"),
            ("TGProHelper", MacFanCurveL10n.string("conflict.tg_pro_helper")),
            ("TG Pro", "TG Pro"),
            ("TGPro", "TG Pro"),
            ("smcFanControl", "smcFanControl"),
            ("eu.exelban.Stats.SMC.Helper", MacFanCurveL10n.string("conflict.stats_helper")),
        ]
    }

    /// Default `~/Library/Application Support/MacFanCurve` directory URL.
    public static var defaultApplicationSupportURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
    }

    /// Generates the canonical LaunchDaemon property list XML so `HelperInstaller` and `MacFanCurveHelper` stay in sync.
    public static func launchDaemonPlistContent(
        helperPath: String = helperInstallPath,
        socketPath: String = socketPath
    ) -> String {
        let escapedHelperPath = xmlEscaped(helperPath)
        let escapedSocketPath = xmlEscaped(socketPath)
        let escapedLabel = xmlEscaped(helperLabel)
        let escapedLogPath = xmlEscaped(helperLogPath)

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(escapedLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escapedHelperPath)</string>
                <string>--socket</string>
                <string>\(escapedSocketPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ThrottleInterval</key>
            <integer>1</integer>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>StandardOutPath</key>
            <string>\(escapedLogPath)</string>
            <key>StandardErrorPath</key>
            <string>\(escapedLogPath)</string>
        </dict>
        </plist>
        """
    }

    private static func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

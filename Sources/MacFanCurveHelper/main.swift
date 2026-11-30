import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt
import MacFanCurveCore
import SMCKit

/// Bridges IOKit system sleep/wake notifications (`IORegisterForSystemPower`) inside a root LaunchDaemon
/// where `NSWorkspace` is unavailable.
final class SystemPowerObserver: @unchecked Sendable {
    // IOKit power message constants (defined via C macros in <IOKit/IOMessage.h>)
    private static let msgCanSystemSleep: UInt32 = 0xe0000270
    private static let msgSystemWillSleep: UInt32 = 0xe0000280
    private static let msgSystemHasPoweredOn: UInt32 = 0xe0000300

    private let processor: HelperCommandProcessor
    private var rootPort: io_connect_t = 0
    private var notifierObject: io_object_t = 0
    private var notifyPortRef: IONotificationPortRef?
    private let powerQueue = DispatchQueue(label: "org.macfancurve.helper.power")

    init(processor: HelperCommandProcessor) {
        self.processor = processor
    }

    func start() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(
            refcon,
            &notifyPortRef,
            { refcon, _, messageType, messageArgument in
                guard let refcon else { return }
                let observer = Unmanaged<SystemPowerObserver>.fromOpaque(refcon).takeUnretainedValue()
                observer.handlePowerMessage(type: messageType, argument: messageArgument)
            },
            &notifierObject
        )
        guard rootPort != 0, let notifyPortRef else {
            fputs("MacFanCurveHelper: warning: failed to register for IOKit system power notifications\n", stderr)
            return
        }
        IONotificationPortSetDispatchQueue(notifyPortRef, powerQueue)
    }

    func stop() {
        if notifierObject != 0 {
            IODeregisterForSystemPower(&notifierObject)
            notifierObject = 0
        }
        if let notifyPortRef {
            IONotificationPortDestroy(notifyPortRef)
            self.notifyPortRef = nil
        }
        if rootPort != 0 {
            IOServiceClose(rootPort)
            rootPort = 0
        }
    }

    private func handlePowerMessage(type: UInt32, argument: UnsafeMutableRawPointer?) {
        let argInt = Int(bitPattern: argument)
        switch type {
        case Self.msgCanSystemSleep:
            IOAllowPowerChange(rootPort, argInt)
        case Self.msgSystemWillSleep:
            processor.handleSystemWillSleep()
            IOAllowPowerChange(rootPort, argInt)
        case Self.msgSystemHasPoweredOn:
            // Wait ~2.5s after wake for AppleSMC & thermalmonitord to stabilize before re-applying manual targets.
            powerQueue.asyncAfter(deadline: .now() + .milliseconds(2500)) { [processor] in
                processor.handleSystemHasPoweredOn()
            }
        default:
            break
        }
    }
}

private func parseSocketPath(from args: [String]) -> String {
    if let idx = args.firstIndex(of: "--socket"), idx + 1 < args.count {
        return args[idx + 1]
    }
    return MacFanCurveIdentifiers.socketPath
}

private func shouldSkipCodeSigningCheck(args: [String]) -> Bool {
    #if DEBUG
    return args.contains("--allow-unsigned-clients")
    #else
    return false
    #endif
}

let chipInfo = AppleSiliconChipInfo.current()
guard chipInfo.isSupportedAppleSilicon else {
    let reason = chipInfo.unsupportedReason ?? MacFanCurveL10n.string(
        "error.unsupported_apple_silicon",
        fallback: SMCLocalization.unsupportedAppleSiliconFallback()
    )
    fputs("MacFanCurveHelper unsupported hardware: \(reason)\n", stderr)
    exit(1)
}

let arguments = CommandLine.arguments
let socketPath = parseSocketPath(from: arguments)
let requireSignature = !shouldSkipCodeSigningCheck(args: arguments)

let smc = LiveSMCProvider()
let processor = HelperCommandProcessor(smcController: smc)
let validator = DefaultHelperPeerValidator(
    expectedSigningIdentifier: MacFanCurveIdentifiers.bundleIdentifier,
    requireSigningIdentifier: requireSignature
)
let server = UnixSocketHelperServer(
    socketPath: socketPath,
    socketPermissions: 0o666,
    processor: processor,
    peerValidator: validator
)
let powerObserver = SystemPowerObserver(processor: processor)

// Ignore default termination on SIGPIPE / SIGTERM / SIGINT so our clean shutdown restores Auto mode first.
signal(SIGPIPE, SIG_IGN)
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)

let shutdownHandler: @Sendable () -> Void = {
    fputs("MacFanCurveHelper: shutting down and restoring System Auto mode\n", stderr)
    powerObserver.stop()
    server.stop(restoreAuto: true)
    exit(0)
}

let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigTermSource.setEventHandler(handler: shutdownHandler)
sigTermSource.resume()

let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigIntSource.setEventHandler(handler: shutdownHandler)
sigIntSource.resume()

do {
    try server.start()
    powerObserver.start()
    fputs("MacFanCurveHelper \(MacFanCurveIdentifiers.helperVersion) listening on \(socketPath)\n", stderr)
    dispatchMain()
} catch {
    fputs("MacFanCurveHelper fatal error: \(error.localizedDescription)\n", stderr)
    processor.restoreAutoOnShutdown()
    exit(1)
}

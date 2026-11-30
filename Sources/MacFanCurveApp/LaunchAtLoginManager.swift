import MacFanCurveCore
import Foundation
import ServiceManagement

/// Represents the current `SMAppService.mainApp` Login Item registration state.
enum LaunchAtLoginState: Equatable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable(String)

    var isEnabled: Bool {
        self == .enabled
    }

    var statusDescription: String {
        switch self {
        case .enabled:
            return MacFanCurveL10n.string("settings.login_item.enabled")
        case .disabled:
            return MacFanCurveL10n.string("settings.login_item.disabled")
        case .requiresApproval:
            return MacFanCurveL10n.string("settings.login_item.requires_approval")
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Manages macOS Launch at Login via `SMAppService.mainApp` (macOS 13+).
@MainActor
final class LaunchAtLoginManager {
    private let isDemoMode: Bool
    private var simulatedEnabled = false

    init(isDemoMode: Bool = false) {
        self.isDemoMode = isDemoMode
    }

    var currentState: LaunchAtLoginState {
        if isDemoMode {
            return simulatedEnabled ? .enabled : .disabled
        }
        guard isRunningFromAppBundle else {
            return .unavailable(MacFanCurveL10n.string("settings.login_item.run_from_app"))
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable(MacFanCurveL10n.string("settings.login_item.service_unavailable"))
        @unknown default:
            return .disabled
        }
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginState {
        if isDemoMode {
            simulatedEnabled = enabled
            return currentState
        }
        guard isRunningFromAppBundle else {
            return currentState
        }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        return currentState
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }
}

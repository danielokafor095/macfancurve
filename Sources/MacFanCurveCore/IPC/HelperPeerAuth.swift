import Foundation
import Darwin
import Security
import SystemConfiguration

/// Verified OS identity of a Unix Domain Socket peer connecting to `MacFanCurveHelper`.
public struct HelperPeerIdentity: Sendable, Equatable {
    public let uid: uid_t
    public let gid: gid_t
    public let pid: pid_t?
    public let signingIdentifier: String?

    public init(uid: uid_t, gid: gid_t, pid: pid_t? = nil, signingIdentifier: String? = nil) {
        self.uid = uid
        self.gid = gid
        self.pid = pid
        self.signingIdentifier = signingIdentifier
    }

    /// Extracts peer UID, GID, PID, and validated code-signing identifier (`LOCAL_PEERTOKEN`) from an accepted socket.
    public static func extract(from fd: Int32) -> HelperPeerIdentity {
        var euid: uid_t = uid_t.max
        var egid: gid_t = gid_t.max
        if getpeereid(fd, &euid, &egid) != 0 {
            euid = uid_t.max
            egid = gid_t.max
        }

        var pid: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        let pidOK = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLen) == 0

        let signingID = extractSigningIdentifier(from: fd)
        return HelperPeerIdentity(
            uid: euid,
            gid: egid,
            pid: pidOK ? pid : nil,
            signingIdentifier: signingID
        )
    }

    private static func extractSigningIdentifier(from fd: Int32) -> String? {
        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        // LOCAL_PEERTOKEN = 0x006 in <sys/un.h>
        let localPeerTokenOpt: Int32 = 0x006
        guard getsockopt(fd, SOL_LOCAL, localPeerTokenOpt, &token, &tokenLen) == 0,
              Int(tokenLen) == MemoryLayout<audit_token_t>.size
        else {
            return nil
        }

        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary

        var secCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &secCode) == errSecSuccess,
              let code = secCode
        else {
            return nil
        }

        // Verify live code-signature integrity (works for ad-hoc signed org.macfancurve.app as well as Developer ID).
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            return nil
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticRef = staticCode
        else {
            return nil
        }

        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(staticRef, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any]
        else {
            return nil
        }

        return info[kSecCodeInfoIdentifier as String] as? String
    }
}

/// Outcome of validating a connecting Unix Domain Socket peer.
public enum HelperPeerValidationResult: Sendable, Equatable {
    case allowed
    case denied(String)
}

/// Security validator invoked on every accepted Unix Domain Socket client connection.
public protocol HelperPeerValidating: Sendable {
    func validate(peer: HelperPeerIdentity) -> HelperPeerValidationResult
}

/// Production peer security policy for locally ad-hoc signed macOS apps:
/// 1. `uid == 0` OR matches active GUI console user (`SCDynamicStoreCopyConsoleUser`, fallback `uid >= 501`).
/// 2. Verifies `kSecCodeInfoIdentifier == "org.macfancurve.app"` extracted via `LOCAL_PEERTOKEN`.
public struct DefaultHelperPeerValidator: HelperPeerValidating, Sendable {
    public let expectedSigningIdentifier: String?
    public let requireSigningIdentifier: Bool
    public let consoleUIDProvider: @Sendable () -> uid_t?

    public init(
        expectedSigningIdentifier: String? = MacFanCurveIdentifiers.bundleIdentifier,
        requireSigningIdentifier: Bool = true,
        consoleUIDProvider: @escaping @Sendable () -> uid_t? = DefaultHelperPeerValidator.activeConsoleUID
    ) {
        self.expectedSigningIdentifier = expectedSigningIdentifier
        self.requireSigningIdentifier = requireSigningIdentifier
        self.consoleUIDProvider = consoleUIDProvider
    }

    public func validate(peer: HelperPeerIdentity) -> HelperPeerValidationResult {
        guard peer.uid != uid_t.max else {
            return .denied(MacFanCurveL10n.string("helper.auth.cannot_verify_uid", fallback: "Unable to verify client user identity"))
        }

        let uidAllowed: Bool
        if peer.uid == 0 {
            uidAllowed = true
        } else if let consoleUID = consoleUIDProvider() {
            uidAllowed = (peer.uid == consoleUID)
        } else {
            uidAllowed = (peer.uid >= 501)
        }

        guard uidAllowed else {
            return .denied(
                MacFanCurveL10n.format("helper.auth.unauthorized_uid", fallback: "Rejected connection from unauthorized UID %u", peer.uid)
            )
        }

        if requireSigningIdentifier, let expected = expectedSigningIdentifier, peer.uid != 0 {
            guard peer.signingIdentifier == expected else {
                let observed = peer.signingIdentifier
                    ?? MacFanCurveL10n.string("helper.auth.unsigned", fallback: "<unsigned>")
                return .denied(
                    MacFanCurveL10n.format(
                        "helper.auth.signing_mismatch",
                        fallback: "Client signing identifier mismatch (expected %@, got %@)",
                        expected,
                        observed
                    )
                )
            }
        }

        return .allowed
    }

    public static func activeConsoleUID() -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) != nil else {
            return nil
        }
        return uid
    }
}

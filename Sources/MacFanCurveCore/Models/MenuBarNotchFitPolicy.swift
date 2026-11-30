import CoreGraphics
import Foundation

/// Outcome of evaluating an `NSStatusItem` window frame against a display's right-of-notch safe area.
public enum MenuBarNotchFitDecision: Sendable, Equatable {
    /// Window has not yet been placed into the menu bar (e.g. AppKit's transient `y = -37` frame)
    /// or has zero width; no state change occurred.
    case ignoredUnplaced

    /// Current rendered mode fits cleanly with no mode change required.
    case unchanged(MenuBarDisplayMode)

    /// Current rendered mode collided with the camera notch and stepped down to a narrower mode.
    case degraded(from: MenuBarDisplayMode, to: MenuBarDisplayMode)

    /// Current rendered mode still collides, but the policy is already at the narrowest mode in the chain.
    case clampedAtMinimum(MenuBarDisplayMode)

    /// Display has no notch or enough clearance (including hysteresis) returned; promoted to a wider mode.
    case recovered(from: MenuBarDisplayMode, to: MenuBarDisplayMode)
}

/// Pure, deterministic state machine that prevents `NSStatusItem` clipping behind the MacBook camera notch.
///
/// Temporarily steps down the rendered menu bar mode when `windowFrame.minX` crosses into the notch
/// (`auxRightArea.minX`) without modifying persisted `AppPreferences`, and promotes back only when
/// `availableClearance >= observedWidth + recoveryHysteresis` (or immediately on non-notched displays).
public struct MenuBarNotchFitPolicy: Sendable, Equatable {
    public static let defaultCollisionTolerance: CGFloat = 0.5
    public static let defaultRecoveryHysteresis: CGFloat = 16.0
    public static let defaultVerticalPlacementSlack: CGFloat = 24.0

    public private(set) var effectiveMode: MenuBarDisplayMode
    public private(set) var hasFans: Bool
    public private(set) var degradationChain: [MenuBarDisplayMode]
    public private(set) var currentIndex: Int
    public private(set) var observedWidths: [MenuBarDisplayMode: CGFloat]

    public let collisionTolerance: CGFloat
    public let recoveryHysteresis: CGFloat
    public let verticalPlacementSlack: CGFloat

    public init(
        effectiveMode: MenuBarDisplayMode,
        hasFans: Bool,
        collisionTolerance: CGFloat = defaultCollisionTolerance,
        recoveryHysteresis: CGFloat = defaultRecoveryHysteresis,
        verticalPlacementSlack: CGFloat = defaultVerticalPlacementSlack
    ) {
        self.effectiveMode = effectiveMode
        self.hasFans = hasFans
        self.degradationChain = Self.degradationChain(for: effectiveMode, hasFans: hasFans)
        self.currentIndex = 0
        self.observedWidths = [:]
        self.collisionTolerance = collisionTolerance
        self.recoveryHysteresis = recoveryHysteresis
        self.verticalPlacementSlack = verticalPlacementSlack
    }

    /// Mode currently selected for rendering in the menu bar.
    public var renderedMode: MenuBarDisplayMode {
        degradationChain[currentIndex]
    }

    /// `true` when temporarily rendering a narrower mode than `effectiveMode` due to notch pressure.
    public var isDegraded: Bool {
        currentIndex > 0
    }

    /// `true` when at least one narrower fallback mode remains in `degradationChain`.
    public var canDegradeFurther: Bool {
        currentIndex + 1 < degradationChain.count
    }

    /// Ordered fallback chain from the user's preferred mode down to `.iconOnly`.
    public static func degradationChain(
        for effectiveMode: MenuBarDisplayMode,
        hasFans: Bool
    ) -> [MenuBarDisplayMode] {
        if !hasFans {
            return effectiveMode == .iconOnly ? [.iconOnly] : [.temperature, .iconOnly]
        }
        switch effectiveMode {
        case .rpmAndTemperature:
            return [.rpmAndTemperature, .temperature, .iconOnly]
        case .rpm:
            return [.rpm, .iconOnly]
        case .temperature:
            return [.temperature, .iconOnly]
        case .iconOnly:
            return [.iconOnly]
        }
    }

    /// Filters out `nil`, empty, or non-finite rects returned for non-notched displays.
    public static func normalizedAuxiliaryRightArea(_ rect: CGRect?) -> CGRect? {
        guard let rect,
              !rect.isNull,
              !rect.isInfinite,
              rect.width > 0,
              rect.height > 0
        else {
            return nil
        }
        return rect
    }

    /// Returns `true` only when `windowFrame` has positive width and sits vertically inside the menu bar band,
    /// strictly ignoring AppKit's transient pre-placement frame (such as `{{0, -37}, {147, 37}}` at launch).
    public static func isPlacedInMenuBar(
        windowFrame: CGRect,
        auxRightArea: CGRect,
        verticalSlack: CGFloat = defaultVerticalPlacementSlack
    ) -> Bool {
        guard windowFrame.width > 0,
              !windowFrame.isNull,
              !windowFrame.isInfinite
        else {
            return false
        }
        return windowFrame.minY >= auxRightArea.minY - verticalSlack
            && windowFrame.maxY >= auxRightArea.minY
            && windowFrame.minY <= auxRightArea.maxY + verticalSlack
    }

    /// Returns `true` when the status item's left edge intrudes past the notch boundary (`auxRightArea.minX`).
    public static func isCollidingWithNotch(
        windowFrame: CGRect,
        auxRightArea: CGRect,
        tolerance: CGFloat = defaultCollisionTolerance
    ) -> Bool {
        windowFrame.minX < auxRightArea.minX - tolerance
    }

    /// Total horizontal space available from the notch's right edge (`auxRightArea.minX`) to the status item's right edge (`windowFrame.maxX`).
    public static func availableClearance(windowFrame: CGRect, auxRightArea: CGRect) -> CGFloat {
        windowFrame.maxX - auxRightArea.minX
    }

    /// Synchronizes user preference or hardware topology changes.
    /// Resets degradation state and observed widths only when `effectiveMode` or `hasFans` actually changes.
    /// - Returns: `true` if configuration changed and state was reset.
    @discardableResult
    public mutating func updateConfiguration(
        effectiveMode: MenuBarDisplayMode,
        hasFans: Bool
    ) -> Bool {
        guard effectiveMode != self.effectiveMode || hasFans != self.hasFans else {
            return false
        }
        self.effectiveMode = effectiveMode
        self.hasFans = hasFans
        self.degradationChain = Self.degradationChain(for: effectiveMode, hasFans: hasFans)
        self.currentIndex = 0
        self.observedWidths = [:]
        return true
    }

    /// Evaluates the live status item window frame against the screen's right-of-notch safe area.
    @discardableResult
    public mutating func evaluate(
        windowFrame: CGRect,
        auxRightArea: CGRect?
    ) -> MenuBarNotchFitDecision {
        guard let auxRight = Self.normalizedAuxiliaryRightArea(auxRightArea) else {
            if currentIndex > 0 {
                let previous = renderedMode
                currentIndex = 0
                return .recovered(from: previous, to: renderedMode)
            }
            return .unchanged(renderedMode)
        }

        guard Self.isPlacedInMenuBar(
            windowFrame: windowFrame,
            auxRightArea: auxRight,
            verticalSlack: verticalPlacementSlack
        ) else {
            return .ignoredUnplaced
        }

        observedWidths[renderedMode] = windowFrame.width

        if Self.isCollidingWithNotch(
            windowFrame: windowFrame,
            auxRightArea: auxRight,
            tolerance: collisionTolerance
        ) {
            if currentIndex + 1 < degradationChain.count {
                let previous = renderedMode
                currentIndex += 1
                return .degraded(from: previous, to: renderedMode)
            }
            return .clampedAtMinimum(renderedMode)
        }

        if currentIndex > 0 {
            let availableWidth = Self.availableClearance(windowFrame: windowFrame, auxRightArea: auxRight)
            for candidateIndex in 0..<currentIndex {
                let candidateMode = degradationChain[candidateIndex]
                guard let knownWidth = observedWidths[candidateMode] else { continue }
                if availableWidth >= knownWidth + recoveryHysteresis {
                    let previous = renderedMode
                    currentIndex = candidateIndex
                    return .recovered(from: previous, to: candidateMode)
                }
            }
        }

        return .unchanged(renderedMode)
    }
}

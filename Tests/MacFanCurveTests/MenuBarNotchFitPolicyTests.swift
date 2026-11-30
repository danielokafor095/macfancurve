import CoreGraphics
import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("MenuBarNotchFitPolicy Geometry & Hysteresis")
struct MenuBarNotchFitPolicyTests {
    /// Measured M1 Pro 14" (MacBookPro18,3, 1512×982) right-of-notch menu bar safe area (`X=848..1512`).
    private let m1ProAuxRight = CGRect(x: 848, y: 945, width: 664, height: 37)

    @Test("Reproduces M1 Pro a.txt launch timeline: ignores y=-37, degrades on X=807 collision, fits in .temperature")
    func m1ProExactReproduction() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)
        #expect(policy.degradationChain == [.rpmAndTemperature, .temperature, .iconOnly])
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)

        // t=0.0s: AppKit transient pre-placement frame at y = -37 must be strictly ignored.
        let prePlacementFrame = CGRect(x: 0, y: -37, width: 147, height: 37)
        #expect(MenuBarNotchFitPolicy.isPlacedInMenuBar(windowFrame: prePlacementFrame, auxRightArea: m1ProAuxRight) == false)
        let d0 = policy.evaluate(windowFrame: prePlacementFrame, auxRightArea: m1ProAuxRight)
        #expect(d0 == .ignoredUnplaced)
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)
        #expect(policy.observedWidths.isEmpty)

        // Zero-width window frames are also ignored.
        let zeroWidthFrame = CGRect(x: 807, y: 945, width: 0, height: 37)
        #expect(policy.evaluate(windowFrame: zeroWidthFrame, auxRightArea: m1ProAuxRight) == .ignoredUnplaced)

        // t=0.5s: WindowServer places status item at X=807..954 (W=147), overlapping notch X=663..848 by 41pt.
        let collidingFrame = CGRect(x: 807, y: 945, width: 147, height: 37)
        #expect(MenuBarNotchFitPolicy.isPlacedInMenuBar(windowFrame: collidingFrame, auxRightArea: m1ProAuxRight) == true)
        #expect(MenuBarNotchFitPolicy.isCollidingWithNotch(windowFrame: collidingFrame, auxRightArea: m1ProAuxRight) == true)
        let d1 = policy.evaluate(windowFrame: collidingFrame, auxRightArea: m1ProAuxRight)
        #expect(d1 == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.renderedMode == .temperature)
        #expect(policy.isDegraded == true)
        #expect(policy.observedWidths[.rpmAndTemperature] == 147)

        // After stepping down to .temperature (W=62), right edge remains at X=954 -> X=892..954 fits cleanly (>= 848).
        let fittedTempFrame = CGRect(x: 892, y: 945, width: 62, height: 37)
        #expect(MenuBarNotchFitPolicy.availableClearance(windowFrame: fittedTempFrame, auxRightArea: m1ProAuxRight) == 106)
        let d2 = policy.evaluate(windowFrame: fittedTempFrame, auxRightArea: m1ProAuxRight)
        #expect(d2 == .unchanged(.temperature))
        #expect(policy.renderedMode == .temperature)
        #expect(policy.isDegraded == true)
        #expect(policy.observedWidths[.temperature] == 62)
    }

    @Test("Cascades .rpmAndTemperature -> .temperature -> .iconOnly under 50pt notch clearance and clamps cleanly")
    func tighterNotchSpaceCascadesToIconOnly() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)
        // Right edge pinned at X=898 -> only 50pt available right of auxRight.minX (848).
        let maxX: CGFloat = 898

        let rpmTempFrame = CGRect(x: maxX - 112, y: 945, width: 112, height: 37) // X=786..898
        #expect(policy.evaluate(windowFrame: rpmTempFrame, auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.renderedMode == .temperature)

        let tempFrame = CGRect(x: maxX - 62, y: 945, width: 62, height: 37) // X=836..898 (still < 848)
        #expect(policy.evaluate(windowFrame: tempFrame, auxRightArea: m1ProAuxRight) == .degraded(from: .temperature, to: .iconOnly))
        #expect(policy.renderedMode == .iconOnly)

        let iconFrame = CGRect(x: maxX - 38, y: 945, width: 38, height: 37) // X=860..898 (fits!)
        #expect(policy.evaluate(windowFrame: iconFrame, auxRightArea: m1ProAuxRight) == .unchanged(.iconOnly))
        #expect(policy.renderedMode == .iconOnly)
        #expect(policy.isDegraded == true)
        #expect(policy.canDegradeFurther == false)

        // Even if space shrinks below iconOnly width, policy clamps without crashing or oscillating.
        let extremeFrame = CGRect(x: 830, y: 945, width: 38, height: 37)
        #expect(policy.evaluate(windowFrame: extremeFrame, auxRightArea: m1ProAuxRight) == .clampedAtMinimum(.iconOnly))
        #expect(policy.renderedMode == .iconOnly)
    }

    @Test("Enforces 16pt recovery hysteresis to prevent oscillation and promotes cleanly once clearance returns")
    func hysteresisPreventsFlappingAndPromotesCleanly() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)

        // Compact .rpmAndTemperature (112pt) collides when availableWidth = 100pt (maxX = 948).
        let collideFrame = CGRect(x: 836, y: 945, width: 112, height: 37)
        #expect(policy.evaluate(windowFrame: collideFrame, auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.observedWidths[.rpmAndTemperature] == 112)

        // Space opens slightly to 115pt (maxX = 963): > 112pt, but < 112 + 16 (128pt) -> MUST stay degraded!
        let tightClearanceFrame = CGRect(x: 963 - 62, y: 945, width: 62, height: 37)
        #expect(MenuBarNotchFitPolicy.availableClearance(windowFrame: tightClearanceFrame, auxRightArea: m1ProAuxRight) == 115)
        #expect(policy.evaluate(windowFrame: tightClearanceFrame, auxRightArea: m1ProAuxRight) == .unchanged(.temperature))
        #expect(policy.renderedMode == .temperature)

        // Boundary just below 112 + 16 = 128pt (127.5pt): still stays degraded.
        let justBelowThreshold = CGRect(x: 848 + 127.5 - 62, y: 945, width: 62, height: 37)
        #expect(policy.evaluate(windowFrame: justBelowThreshold, auxRightArea: m1ProAuxRight) == .unchanged(.temperature))

        // Space opens to 135pt (maxX = 983, >= 112 + 16): cleanly promotes back to .rpmAndTemperature!
        let wideClearanceFrame = CGRect(x: 983 - 62, y: 945, width: 62, height: 37)
        #expect(MenuBarNotchFitPolicy.availableClearance(windowFrame: wideClearanceFrame, auxRightArea: m1ProAuxRight) == 135)
        #expect(policy.evaluate(windowFrame: wideClearanceFrame, auxRightArea: m1ProAuxRight) == .recovered(from: .temperature, to: .rpmAndTemperature))
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)

        // Settled wider mode at X=871..983 stays stable.
        let settledWideFrame = CGRect(x: 983 - 112, y: 945, width: 112, height: 37)
        #expect(policy.evaluate(windowFrame: settledWideFrame, auxRightArea: m1ProAuxRight) == .unchanged(.rpmAndTemperature))
    }

    @Test("Supports staged partial recovery from .iconOnly -> .temperature -> .rpmAndTemperature")
    func stagedPartialRecoveryFromIconOnly() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)

        // Cascade all the way to .iconOnly.
        #expect(policy.evaluate(windowFrame: CGRect(x: 786, y: 945, width: 112, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.evaluate(windowFrame: CGRect(x: 836, y: 945, width: 62, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .temperature, to: .iconOnly))

        // Clearance = 85pt (>= 62 + 16 = 78, < 112 + 16 = 128) -> recovers one step to .temperature.
        let partialClearanceFrame = CGRect(x: 848 + 85 - 38, y: 945, width: 38, height: 37)
        #expect(policy.evaluate(windowFrame: partialClearanceFrame, auxRightArea: m1ProAuxRight) == .recovered(from: .iconOnly, to: .temperature))
        #expect(policy.renderedMode == .temperature)
        #expect(policy.isDegraded == true)

        // Clearance = 135pt (>= 112 + 16 = 128) -> recovers full .rpmAndTemperature.
        let fullClearanceFrame = CGRect(x: 848 + 135 - 62, y: 945, width: 62, height: 37)
        #expect(policy.evaluate(windowFrame: fullClearanceFrame, auxRightArea: m1ProAuxRight) == .recovered(from: .temperature, to: .rpmAndTemperature))
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)
    }

    @Test("Respects 0.5pt sub-pixel collision tolerance at the notch boundary")
    func collisionToleranceBoundary() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)

        // minX = 847.6 is within 0.5pt tolerance of 848.0 -> no collision.
        let withinTolerance = CGRect(x: 847.6, y: 945, width: 112, height: 37)
        #expect(MenuBarNotchFitPolicy.isCollidingWithNotch(windowFrame: withinTolerance, auxRightArea: m1ProAuxRight) == false)
        #expect(policy.evaluate(windowFrame: withinTolerance, auxRightArea: m1ProAuxRight) == .unchanged(.rpmAndTemperature))

        // minX = 847.4 crosses beyond 0.5pt tolerance -> collides.
        let pastTolerance = CGRect(x: 847.4, y: 945, width: 112, height: 37)
        #expect(MenuBarNotchFitPolicy.isCollidingWithNotch(windowFrame: pastTolerance, auxRightArea: m1ProAuxRight) == true)
        #expect(policy.evaluate(windowFrame: pastTolerance, auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
    }

    @Test("Never degrades on non-notched external display and recovers immediately when moved off notched display")
    func externalDisplayNeverDegradesAndImmediatelyRecovers() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)

        // Starting on non-notched external display (auxRight == nil or .zero): never degrades.
        let externalFrame = CGRect(x: 120, y: 1416, width: 112, height: 24)
        #expect(policy.evaluate(windowFrame: externalFrame, auxRightArea: nil) == .unchanged(.rpmAndTemperature))
        #expect(policy.evaluate(windowFrame: externalFrame, auxRightArea: .zero) == .unchanged(.rpmAndTemperature))
        #expect(policy.isDegraded == false)

        // Move to notched MacBook and degrade to .iconOnly.
        #expect(policy.evaluate(windowFrame: CGRect(x: 786, y: 945, width: 112, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.evaluate(windowFrame: CGRect(x: 836, y: 945, width: 62, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .temperature, to: .iconOnly))
        #expect(policy.isDegraded == true)

        // Move back to external display (auxRight == nil): immediate full recovery to .rpmAndTemperature!
        #expect(policy.evaluate(windowFrame: externalFrame, auxRightArea: nil) == .recovered(from: .iconOnly, to: .rpmAndTemperature))
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)
    }

    @Test("Resets degradation cleanly on explicit mode or topology change, ignoring unchanged updates")
    func explicitUserModeChangeResetsDegradation() {
        var policy = MenuBarNotchFitPolicy(effectiveMode: .rpmAndTemperature, hasFans: true)
        #expect(policy.evaluate(windowFrame: CGRect(x: 807, y: 945, width: 112, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .rpmAndTemperature, to: .temperature))
        #expect(policy.isDegraded == true)

        // Unchanged config (e.g. telemetry ticks or toggling restoreAutoOnQuit) must NOT reset degradation.
        #expect(policy.updateConfiguration(effectiveMode: .rpmAndTemperature, hasFans: true) == false)
        #expect(policy.renderedMode == .temperature)
        #expect(policy.isDegraded == true)
        #expect(policy.observedWidths[.rpmAndTemperature] == 112)

        // User explicitly switches display mode to .rpm -> resets state & chain fresh.
        #expect(policy.updateConfiguration(effectiveMode: .rpm, hasFans: true) == true)
        #expect(policy.degradationChain == [.rpm, .iconOnly])
        #expect(policy.renderedMode == .rpm)
        #expect(policy.isDegraded == false)
        #expect(policy.observedWidths.isEmpty)

        // User switches back to .rpmAndTemperature -> tries .rpmAndTemperature fresh again.
        #expect(policy.updateConfiguration(effectiveMode: .rpmAndTemperature, hasFans: true) == true)
        #expect(policy.renderedMode == .rpmAndTemperature)
        #expect(policy.isDegraded == false)
    }

    @Test("Builds exact degradation chains for single-fan (hasFans=true) and fanless (hasFans=false) Macs")
    func singleFanAndFanlessDegradationChains() {
        // Fan-equipped Macs (1/2/3+ fans)
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .rpmAndTemperature, hasFans: true) == [.rpmAndTemperature, .temperature, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .rpm, hasFans: true) == [.rpm, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .temperature, hasFans: true) == [.temperature, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .iconOnly, hasFans: true) == [.iconOnly])

        var rpmPolicy = MenuBarNotchFitPolicy(effectiveMode: .rpm, hasFans: true)
        #expect(rpmPolicy.evaluate(windowFrame: CGRect(x: 820, y: 945, width: 96, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .rpm, to: .iconOnly))
        #expect(rpmPolicy.renderedMode == .iconOnly)
        #expect(rpmPolicy.evaluate(windowFrame: CGRect(x: 848 + 115 - 38, y: 945, width: 38, height: 37), auxRightArea: m1ProAuxRight) == .recovered(from: .iconOnly, to: .rpm))
        #expect(rpmPolicy.renderedMode == .rpm)

        // Fanless Macs (0 fans — MacBook Air)
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .temperature, hasFans: false) == [.temperature, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .rpmAndTemperature, hasFans: false) == [.temperature, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .rpm, hasFans: false) == [.temperature, .iconOnly])
        #expect(MenuBarNotchFitPolicy.degradationChain(for: .iconOnly, hasFans: false) == [.iconOnly])

        var fanlessPolicy = MenuBarNotchFitPolicy(effectiveMode: .temperature, hasFans: false)
        #expect(fanlessPolicy.evaluate(windowFrame: CGRect(x: 836, y: 945, width: 62, height: 37), auxRightArea: m1ProAuxRight) == .degraded(from: .temperature, to: .iconOnly))
        #expect(fanlessPolicy.renderedMode == .iconOnly)
        #expect(fanlessPolicy.evaluate(windowFrame: CGRect(x: 1000, y: 1000, width: 38, height: 24), auxRightArea: nil) == .recovered(from: .iconOnly, to: .temperature))
        #expect(fanlessPolicy.renderedMode == .temperature)

        // Switching hasFans from true -> false resets state cleanly.
        #expect(rpmPolicy.updateConfiguration(effectiveMode: .temperature, hasFans: false) == true)
        #expect(rpmPolicy.degradationChain == [.temperature, .iconOnly])
        #expect(rpmPolicy.renderedMode == .temperature)
        #expect(rpmPolicy.isDegraded == false)
    }
}

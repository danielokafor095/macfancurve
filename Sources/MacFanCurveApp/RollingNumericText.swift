import Foundation
import SwiftUI

/// Global configuration toggle for `RollingNumericText`.
/// Automatically disables animations during static `--render-snapshots` exports so offscreen
/// screenshots render crisp plain `Text` with zero mid-transition frames.
enum RollingNumericTextConfig {
    nonisolated(unsafe) static var disableAnimations: Bool = defaultDisabled(arguments: CommandLine.arguments)

    static func defaultDisabled(arguments: [String]) -> Bool {
        arguments.dropFirst().contains("--render-snapshots")
    }
}

enum RollingNumericDirection: Equatable, Sendable {
    case up
    case down

    /// Vertical SwiftUI offsets (`+y` is downward): `.up` slides the old digit upward out
    /// (`0 -> -travel`) and the new digit upward in from below (`+travel -> 0`).
    func verticalOffsets(travel: CGFloat, settled: Bool) -> (outgoingY: CGFloat, incomingY: CGFloat) {
        switch self {
        case .up:
            (outgoingY: settled ? -travel : 0, incomingY: settled ? 0 : travel)
        case .down:
            (outgoingY: settled ? travel : 0, incomingY: settled ? 0 : -travel)
        }
    }
}

struct RollingNumericSlot: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case digit(current: Character, previous: Character?, direction: RollingNumericDirection, changeID: UInt64)
        case staticChunk(String)
    }

    let id: String
    let kind: Kind

    var isRolling: Bool {
        if case .digit(_, let previous, _, _) = kind {
            return previous != nil
        }
        return false
    }
}

/// Pure, deterministic right-aligned character-slot diffing model powering `RollingNumericText`.
/// Aligns numeric digits from the right so grouping commas (`980` <-> `1,020`) and order-of-magnitude
/// shifts (`99.9°C` <-> `100.0°C`) match place values cleanly while leaving unchanged digits static.
struct RollingNumericTransitionState: Equatable, Sendable {
    private(set) var currentText: String
    private(set) var currentNumericValue: Double?
    private(set) var slots: [RollingNumericSlot]
    private(set) var generation: UInt64 = 0

    init(text: String, numericValue: Double? = nil) {
        self.currentText = text
        self.currentNumericValue = numericValue ?? Self.parseNumericValue(text)
        self.slots = Self.buildStaticSlots(for: text, preservingChangeIDs: [:])
    }

    var hasActiveRoll: Bool {
        slots.contains(where: \.isRolling)
    }

    mutating func reset(to text: String, numericValue: Double?) {
        currentText = text
        currentNumericValue = numericValue ?? Self.parseNumericValue(text)
        slots = Self.buildStaticSlots(for: text, preservingChangeIDs: [:])
    }

    @discardableResult
    mutating func transition(to nextText: String, numericValue nextValue: Double?) -> Bool {
        let resolvedNextValue = nextValue ?? Self.parseNumericValue(nextText)
        guard nextText != currentText else {
            currentNumericValue = resolvedNextValue
            return false
        }

        let direction = Self.resolveDirection(
            oldValue: currentNumericValue,
            newValue: resolvedNextValue,
            oldText: currentText,
            newText: nextText
        )

        var oldDigitsRTL: [Character] = []
        var oldChangeIDsByRTL: [Int: UInt64] = [:]
        for slot in slots.reversed() {
            if case .digit(let ch, _, _, let changeID) = slot.kind {
                let rtlIndex = oldDigitsRTL.count
                oldDigitsRTL.append(ch)
                oldChangeIDsByRTL[rtlIndex] = changeID
            }
        }

        let rawTokens = Self.tokenize(nextText)
        let totalDigits = rawTokens.reduce(0) { count, token in
            if case .digit = token { return count + 1 }
            return count
        }
        let totalStatics = rawTokens.count - totalDigits

        var nextSlots: [RollingNumericSlot] = []
        nextSlots.reserveCapacity(rawTokens.count)
        var seenDigits = 0
        var seenStatics = 0
        var anyDigitChanged = false

        for token in rawTokens {
            switch token {
            case .digit(let newDigit):
                let rtlIndex = totalDigits - 1 - seenDigits
                seenDigits += 1
                if rtlIndex < oldDigitsRTL.count {
                    let oldDigit = oldDigitsRTL[rtlIndex]
                    if oldDigit != newDigit {
                        generation &+= 1
                        anyDigitChanged = true
                        nextSlots.append(
                            RollingNumericSlot(
                                id: "d\(rtlIndex)",
                                kind: .digit(
                                    current: newDigit,
                                    previous: oldDigit,
                                    direction: direction,
                                    changeID: generation
                                )
                            )
                        )
                    } else {
                        nextSlots.append(
                            RollingNumericSlot(
                                id: "d\(rtlIndex)",
                                kind: .digit(
                                    current: newDigit,
                                    previous: nil,
                                    direction: direction,
                                    changeID: oldChangeIDsByRTL[rtlIndex] ?? 0
                                )
                            )
                        )
                    }
                } else {
                    nextSlots.append(
                        RollingNumericSlot(
                            id: "d\(rtlIndex)",
                            kind: .digit(
                                current: newDigit,
                                previous: nil,
                                direction: direction,
                                changeID: 0
                            )
                        )
                    )
                }

            case .staticChunk(let chunk):
                let rtlStaticIndex = totalStatics - 1 - seenStatics
                seenStatics += 1
                nextSlots.append(RollingNumericSlot(id: "s\(rtlStaticIndex)", kind: .staticChunk(chunk)))
            }
        }

        currentText = nextText
        currentNumericValue = resolvedNextValue
        slots = nextSlots
        return anyDigitChanged
    }

    mutating func settleCompletedRolls() {
        slots = slots.map { slot in
            switch slot.kind {
            case .digit(let current, _, let direction, let changeID):
                RollingNumericSlot(
                    id: slot.id,
                    kind: .digit(current: current, previous: nil, direction: direction, changeID: changeID)
                )
            case .staticChunk:
                slot
            }
        }
    }

    /// All numeric transitions roll upward (old digit slides upward out, new digit slides
    /// upward in from below), regardless of whether the value increases or decreases.
    static func resolveDirection(
        oldValue: Double?,
        newValue: Double?,
        oldText: String,
        newText: String
    ) -> RollingNumericDirection {
        .up
    }

    static func parseNumericValue(_ text: String) -> Double? {
        var buffer = ""
        buffer.reserveCapacity(text.count)
        var sawDecimal = false
        for ch in text {
            if ch.isASCII && ch.isNumber {
                buffer.append(ch)
            } else if ch == "." && !sawDecimal {
                sawDecimal = true
                buffer.append(ch)
            } else if ch == "-" && buffer.isEmpty {
                buffer.append(ch)
            }
        }
        return Double(buffer)
    }

    private enum RawToken {
        case digit(Character)
        case staticChunk(String)
    }

    private static func tokenize(_ text: String) -> [RawToken] {
        var result: [RawToken] = []
        var pendingStatic = ""
        for ch in text {
            if ch.isASCII && ch.isNumber {
                if !pendingStatic.isEmpty {
                    result.append(.staticChunk(pendingStatic))
                    pendingStatic.removeAll(keepingCapacity: true)
                }
                result.append(.digit(ch))
            } else {
                pendingStatic.append(ch)
            }
        }
        if !pendingStatic.isEmpty {
            result.append(.staticChunk(pendingStatic))
        }
        return result
    }

    private static func buildStaticSlots(
        for text: String,
        preservingChangeIDs: [Int: UInt64]
    ) -> [RollingNumericSlot] {
        let tokens = tokenize(text)
        let totalDigits = tokens.reduce(0) { acc, token in
            if case .digit = token { return acc + 1 }
            return acc
        }
        let totalStatics = tokens.count - totalDigits

        var slots: [RollingNumericSlot] = []
        slots.reserveCapacity(tokens.count)
        var seenDigits = 0
        var seenStatics = 0
        for token in tokens {
            switch token {
            case .digit(let ch):
                let rtlIndex = totalDigits - 1 - seenDigits
                seenDigits += 1
                slots.append(
                    RollingNumericSlot(
                        id: "d\(rtlIndex)",
                        kind: .digit(
                            current: ch,
                            previous: nil,
                            direction: .up,
                            changeID: preservingChangeIDs[rtlIndex] ?? 0
                        )
                    )
                )
            case .staticChunk(let chunk):
                let rtlStaticIndex = totalStatics - 1 - seenStatics
                seenStatics += 1
                slots.append(RollingNumericSlot(id: "s\(rtlStaticIndex)", kind: .staticChunk(chunk)))
            }
        }
        return slots
    }
}

/// Leak-free pure-SwiftUI vertical rolling numeric readout.
/// Every digit `Text` stays at fixed font size and `1.0x` scale using GPU offset/opacity transitions
/// only, so CoreGraphics caches at most 10 static glyphs (`0–9`) per font style with zero
/// `CGFontStrike` growth. Uses an invisible static `Text(text).monospacedDigit()` baseline anchor
/// so `.firstTextBaseline`, intrinsic width, and row height match static `Text` identically.
struct RollingNumericText: View {
    let text: String
    var numericValue: Double? = nil
    var isAnimated: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state: RollingNumericTransitionState
    @State private var hasAppeared = false
    @State private var settleTask: Task<Void, Never>?

    init(text: String, numericValue: Double? = nil, isAnimated: Bool = true) {
        self.text = text
        self.numericValue = numericValue
        self.isAnimated = isAnimated
        _state = State(initialValue: RollingNumericTransitionState(text: text, numericValue: numericValue))
    }

    static func shouldAnimate(
        isAnimated: Bool,
        reduceMotion: Bool,
        hasAppeared: Bool,
        globallyDisabled: Bool = RollingNumericTextConfig.disableAnimations
    ) -> Bool {
        isAnimated && !reduceMotion && hasAppeared && !globallyDisabled
    }

    private var effectiveAnimated: Bool {
        Self.shouldAnimate(
            isAnimated: isAnimated,
            reduceMotion: reduceMotion,
            hasAppeared: hasAppeared
        )
    }

    var body: some View {
        Group {
            if !effectiveAnimated {
                Text(text)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .lineLimit(1)
            } else {
                Text(text)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .lineLimit(1)
                    .opacity(0)
                    .accessibilityHidden(true)
                    .overlay(alignment: .center) {
                        rollingSlotsRow
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(text)
            }
        }
        .onAppear {
            state.reset(to: text, numericValue: numericValue)
            hasAppeared = true
        }
        .onDisappear {
            settleTask?.cancel()
            settleTask = nil
            hasAppeared = false
        }
        .onChange(of: text) { _, nextText in
            handleTextChange(nextText)
        }
        .onChange(of: isAnimated) { _, _ in
            cancelAndResetToStatic(text: text)
        }
        .onChange(of: reduceMotion) { _, _ in
            cancelAndResetToStatic(text: text)
        }
    }

    private var rollingSlotsRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(state.slots) { slot in
                switch slot.kind {
                case .staticChunk(let chunk):
                    Text(chunk)
                        .monospacedDigit()
                        .contentTransition(.identity)
                        .lineLimit(1)
                case .digit(let current, let previous, let direction, let changeID):
                    if let previous {
                        RollingDigitSlotView(
                            oldDigit: previous,
                            newDigit: current,
                            direction: direction,
                            changeID: changeID
                        )
                    } else {
                        Text(String(current))
                            .monospacedDigit()
                            .contentTransition(.identity)
                            .lineLimit(1)
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func handleTextChange(_ nextText: String) {
        guard effectiveAnimated else {
            cancelAndResetToStatic(text: nextText)
            return
        }
        settleTask?.cancel()
        settleTask = nil
        let didRoll = state.transition(to: nextText, numericValue: numericValue)
        guard didRoll else { return }

        let targetGeneration = state.generation
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, state.generation == targetGeneration else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                state.settleCompletedRolls()
            }
        }
    }

    private func cancelAndResetToStatic(text targetText: String) {
        settleTask?.cancel()
        settleTask = nil
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            state.reset(to: targetText, numericValue: numericValue)
        }
    }
}

private struct RollingDigitSlotView: View {
    let oldDigit: Character
    let newDigit: Character
    let direction: RollingNumericDirection
    let changeID: UInt64

    var body: some View {
        Text(String(newDigit))
            .monospacedDigit()
            .contentTransition(.identity)
            .lineLimit(1)
            .opacity(0)
            .accessibilityHidden(true)
            .overlay {
                GeometryReader { proxy in
                    let travel = max(proxy.size.height * 0.72, 8)
                    RollingDigitPair(
                        oldDigit: oldDigit,
                        newDigit: newDigit,
                        direction: direction,
                        travel: travel
                    )
                    .id(changeID)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .clipped()
    }
}

private struct RollingDigitPair: View {
    let oldDigit: Character
    let newDigit: Character
    let direction: RollingNumericDirection
    let travel: CGFloat

    @State private var settled = false

    var body: some View {
        let offsets = direction.verticalOffsets(travel: travel, settled: settled)

        ZStack {
            Text(String(oldDigit))
                .monospacedDigit()
                .contentTransition(.identity)
                .lineLimit(1)
                .offset(y: offsets.outgoingY)
                .opacity(settled ? 0 : 1)
                .accessibilityHidden(true)

            Text(String(newDigit))
                .monospacedDigit()
                .contentTransition(.identity)
                .lineLimit(1)
                .offset(y: offsets.incomingY)
                .opacity(settled ? 1 : 0)
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.24, bounce: 0.08)) {
                settled = true
            }
        }
    }
}

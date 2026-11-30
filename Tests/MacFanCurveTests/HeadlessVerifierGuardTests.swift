import Foundation
import Testing

@Suite("Headless Verifier & Test Anti-Blocking Guards")
struct HeadlessVerifierGuardTests {
    @Test("Verifiers and unit tests never invoke modal popups, blocking alerts, or foreground focus steals")
    func verifiersAndTestsContainNoModalOrFocusStealingCalls() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let verifierDir = repoRoot.appendingPathComponent("Sources/MacFanCurveApp", isDirectory: true)
        let testsDir = repoRoot.appendingPathComponent("Tests/MacFanCurveTests", isDirectory: true)
        let fm = FileManager.default

        let verifierFiles = try fm.contentsOfDirectory(at: verifierDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("MenuAndWindowVerifier") && $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let testFiles = try fm.contentsOfDirectory(at: testsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "HeadlessVerifierGuardTests.swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(!verifierFiles.isEmpty)
        #expect(!testFiles.isEmpty)

        // Forbidden modal / popup / focus-steal APIs constructed without literal self-matches.
        let forbiddenTokens: [(token: String, reason: String)] = [
            ("popUp" + ".performClick", "opens a visible NSPopUpButton dropdown and blocks in NSMenuTrackingSession"),
            ("menu" + ".popUp(", "opens a blocking modal NSMenu popup"),
            (".popUp(" + "positioning:", "opens a blocking modal NSMenu popup"),
            ("NSMenu" + ".popUpContextMenu", "opens a blocking modal context menu"),
            ("cancelTracking" + "WithoutAnimation", "relies on fragile timer dismissal of a live modal popup menu"),
            (".run" + "Modal(", "blocks execution in a modal AppKit dialog loop"),
            ("NSApp" + ".activate(", "steals desktop focus from the user"),
            (".makeKeyAndOrder" + "Front(", "flashes a verifier window on screen and steals key focus"),
            (".order" + "Front(", "orders a verifier window in front instead of presentHeadlessWindow/orderBack"),
        ]

        for fileURL in verifierFiles + testFiles {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let codeLines = Self.nonCommentLines(in: source)
            for (lineNo, line) in codeLines {
                for rule in forbiddenTokens {
                    #expect(
                        !line.contains(rule.token),
                        "\(fileURL.lastPathComponent):\(lineNo) must not use '\(rule.token)' (\(rule.reason))"
                    )
                }
                if line.contains("controller.show(") {
                    #expect(
                        line.contains("headlessForTesting: true"),
                        "\(fileURL.lastPathComponent):\(lineNo) must pass headlessForTesting: true when calling controller.show(...)"
                    )
                }
            }
        }
    }

    @Test("Language switcher verifier keeps headless NSPopUpButton dropdown title inspection")
    func languageSwitcherVerifierInspectsPopUpTitlesHeadlessly() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fileURL = repoRoot.appendingPathComponent(
            "Sources/MacFanCurveApp/MenuAndWindowVerifier+LanguageSwitcher.swift"
        )
        let source = try String(contentsOf: fileURL, encoding: .utf8)
        let codeOnly = Self.nonCommentLines(in: source).map(\.text).joined(separator: "\n")

        #expect(codeOnly.contains("func popUpMenuTitles("))
        #expect(codeOnly.contains("expectedDisplayTitles"))
        #expect(codeOnly.contains("expectedLanguageTitles"))
        #expect(!codeOnly.contains("performClick("))
    }

    private static func nonCommentLines(in source: String) -> [(lineNumber: Int, text: String)] {
        var result: [(Int, String)] = []
        var inBlockComment = false
        for (idx, rawLine) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = String(rawLine)
            if inBlockComment {
                if let endRange = line.range(of: "*/") {
                    line = String(line[endRange.upperBound...])
                    inBlockComment = false
                } else {
                    continue
                }
            }
            while let startRange = line.range(of: "/*") {
                if let endRange = line[startRange.upperBound...].range(of: "*/") {
                    line.removeSubrange(startRange.lowerBound..<endRange.upperBound)
                } else {
                    line = String(line[..<startRange.lowerBound])
                    inBlockComment = true
                    break
                }
            }
            if let slashRange = line.range(of: "//") {
                line = String(line[..<slashRange.lowerBound])
            }
            result.append((idx + 1, line))
        }
        return result
    }
}

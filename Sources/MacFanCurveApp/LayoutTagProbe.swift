import AppKit
import Foundation
import SwiftUI

/// Controls whether `.layoutTag(_:value:)` mounts invisible `PassThroughProbeNSView` bridges.
/// Disabled by default in production Release builds to eliminate 30–50+ unused AppKit
/// `NSViewRepresentable` bridges; automatically enabled for `--verify-menu`,
/// `--render-snapshots`, and XCTest environments.
enum LayoutTagProbeConfig {
    nonisolated(unsafe) static var isEnabled: Bool = defaultEnabled(
        arguments: CommandLine.arguments,
        environment: ProcessInfo.processInfo.environment
    )

    static func defaultEnabled(
        arguments: [String],
        environment: [String: String]
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        for arg in arguments.dropFirst() {
            if arg == "--verify-menu" || arg == "--render-snapshots" {
                return true
            }
        }
        return false
    }
}

/// Transparent pass-through view tagging an `NSView` identifier (and optional live rendered text)
/// for deterministic live-frame geometry and localization verification.
struct LayoutTagProbe: NSViewRepresentable {
    let identifier: String
    var renderedText: String? = nil

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughProbeNSView(frame: .zero)
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.observedText = renderedText
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.identifier = NSUserInterfaceItemIdentifier(identifier)
        (nsView as? PassThroughProbeNSView)?.observedText = renderedText
    }
}

extension View {
    @ViewBuilder
    func layoutTag(_ identifier: String, value: String? = nil) -> some View {
        if LayoutTagProbeConfig.isEnabled {
            background(LayoutTagProbe(identifier: identifier, renderedText: value))
        } else {
            self
        }
    }
}

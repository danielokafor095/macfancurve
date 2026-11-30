import AppKit
import MacFanCurveCore

/// Native `NSMenuDelegate` dropdown menu construction and actions for `StatusBarController`.
extension StatusBarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        Task { [service = viewModel.service] in
            await service.refreshNow()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    func refreshOpenMenuTelemetryItems() {
        if let fanItem = liveFanMenuItem, viewModel.hasFans {
            let fanSummary = MacFanCurveFormat.fanTelemetrySummary(viewModel.fans)
            let fanKey = viewModel.fanCount == 1 ? "menubar.fan_line_single" : "menubar.fan_line"
            let fanLine = MacFanCurveL10n.format(fanKey, fanSummary)
            if fanItem.title != fanLine {
                updateMonospacedMenuItemTitle(fanItem, title: fanLine)
            }
        }
        if let tempItem = liveTempMenuItem {
            let tempLine = MacFanCurveL10n.format("menubar.core_temp_line", MacFanCurveFormat.coreTempSummary(viewModel.thermal))
            if tempItem.title != tempLine {
                updateMonospacedMenuItemTitle(tempItem, title: tempLine)
            }
        }
    }

    /// Rebuilds the minimal native dropdown menu from live state.
    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        liveFanMenuItem = nil
        liveTempMenuItem = nil

        let snapshot = viewModel.snapshot

        if !viewModel.hasFans {
            let tempLine = MacFanCurveL10n.format("menubar.core_temp_line", MacFanCurveFormat.coreTempSummary(viewModel.thermal))
            let tempItem = makeMenuItem(title: tempLine, isEnabled: false, monospacedDigits: true)
            liveTempMenuItem = tempItem
            menu.addItem(tempItem)
            menu.addItem(makeMenuItem(title: Self.fanlessNoteMenuTitle, isEnabled: false))
        } else {
            // 1. Live telemetry lines (monospaced, disabled)
            let fanSummary = MacFanCurveFormat.fanTelemetrySummary(viewModel.fans)
            let fanKey = viewModel.fanCount == 1 ? "menubar.fan_line_single" : "menubar.fan_line"
            let fanLine = MacFanCurveL10n.format(fanKey, fanSummary)
            let fanItem = makeMenuItem(title: fanLine, isEnabled: false, monospacedDigits: true)
            liveFanMenuItem = fanItem
            menu.addItem(fanItem)

            let tempLine = MacFanCurveL10n.format("menubar.core_temp_line", MacFanCurveFormat.coreTempSummary(viewModel.thermal))
            let tempItem = makeMenuItem(title: tempLine, isEnabled: false, monospacedDigits: true)
            liveTempMenuItem = tempItem
            menu.addItem(tempItem)

            // 2. Emergency thermal protection notice (ONLY when actively overriding)
            if snapshot.thermalOverride != nil {
                menu.addItem(makeMenuItem(title: MacFanCurveL10n.string("thermal.override.banner"), isEnabled: false))
                menu.addItem(
                    makeMenuItem(
                        title: MacFanCurveL10n.string("thermal.override.restore_auto"),
                        action: #selector(handleDismissThermalOverride),
                        isEnabled: true
                    )
                )
            }

            if let transientError = viewModel.transientError, !transientError.isEmpty {
                let errorItem = makeMenuItem(
                    title: Self.compactTransientErrorTitle(transientError),
                    isEnabled: false
                )
                errorItem.toolTip = transientError
                errorItem.image = NSImage(
                    systemSymbolName: "exclamationmark.triangle",
                    accessibilityDescription: MacFanCurveL10n.string("app.alert.apply_failed.title")
                )
                menu.addItem(errorItem)
            }

            menu.addItem(.separator())

            // 3. All configurations (System Auto, custom configs, Full Blast) — always clickable
            for preset in viewModel.menuOrderedPresets {
                let item = makeMenuItem(
                    title: MacFanCurveFormat.presetMenuTitle(preset),
                    action: #selector(handleSelectPreset(_:)),
                    isEnabled: true,
                    monospacedDigits: true
                )
                item.representedObject = preset.id
                item.state = snapshot.activePresetID == preset.id ? .on : .off
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        // 4. Preferences & Quit
        menu.addItem(
            makeMenuItem(
                title: MacFanCurveL10n.string("menubar.preferences"),
                action: #selector(handleOpenPreferences),
                keyEquivalent: ",",
                isEnabled: true
            )
        )
        menu.addItem(
            makeMenuItem(
                title: MacFanCurveL10n.string("menubar.quit"),
                action: #selector(handleQuit),
                keyEquivalent: "q",
                isEnabled: true
            )
        )
    }

    // MARK: - Menu Helpers

    static func compactTransientErrorTitle(_ message: String, maxLength: Int = 52) -> String {
        let flattened = message
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > maxLength else { return flattened }
        return String(flattened.prefix(max(1, maxLength - 1))) + "…"
    }

    private func makeMenuItem(
        title: String,
        action: Selector? = nil,
        keyEquivalent: String = "",
        isEnabled: Bool,
        monospacedDigits: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = action == nil ? nil : self
        item.isEnabled = isEnabled
        if monospacedDigits {
            updateMonospacedMenuItemTitle(item, title: title)
        }
        return item
    }

    private func updateMonospacedMenuItemTitle(_ item: NSMenuItem, title: String) {
        item.title = title
        let size = NSFont.menuFont(ofSize: 0).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
    }

    // MARK: - Actions

    @objc private func handleSelectPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let preset = viewModel.preset(for: id)
        else { return }
        viewModel.activatePreset(preset, surfaceErrorAlert: true)
    }

    @objc private func handleDismissThermalOverride() {
        viewModel.dismissThermalOverride(surfaceErrorAlert: true)
    }

    @objc private func handleOpenPreferences() {
        viewModel.openPreferences()
    }

    @objc private func handleQuit() {
        viewModel.quitApp()
    }
}

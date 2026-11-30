import MacFanCurveCore
import Foundation

/// Clean formatting helpers for MacFanCurve menu bar text, NSMenu items, and macOS 15.7–26.x Preferences views.
enum MacFanCurveFormat {
    static func rpm(_ value: Int) -> String {
        "\(rpmNumber(value)) RPM"
    }

    static func rpmNumber(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    /// Compact axis label for RPM Y-axis ticks (e.g. `2.3k`, `6.8k`, or `900`).
    static func compactRPMTick(_ value: Int) -> String {
        let clamped = max(0, value)
        if clamped >= 1_000 {
            return String(format: "%.1fk", Double(clamped) / 1_000.0)
        }
        return "\(clamped)"
    }

    /// Formats a curve speed percentage strictly as mapped hardware `RPM`.
    static func curveRPM(_ speedPercent: Double, minRPM: Int, maxRPM: Int) -> String {
        rpm(FanCurvePoint.rpm(forPercent: speedPercent, minRPM: minRPM, maxRPM: maxRPM))
    }

    /// Concise summary used in the sidebar and menu bar items (e.g. `4,650 RPM` or `2,600 / 2,800 RPM`).
    static func compactTargetSummary(_ spec: FanTargetSpec) -> String {
        switch spec {
        case .linked(let rpm):
            return Self.rpm(rpm)
        case .perFan(let map):
            let sorted = map.sorted { $0.key < $1.key }
            if sorted.count == 2, sorted[0].key == 0, sorted[1].key == 1 {
                if sorted[0].value == sorted[1].value {
                    return Self.rpm(sorted[0].value)
                }
                return "\(rpmNumber(sorted[0].value)) / \(rpmNumber(sorted[1].value)) RPM"
            }
            if sorted.count == 1 {
                return Self.rpm(sorted[0].value)
            }
            return sorted.map { rpmNumber($0.value) }.joined(separator: " / ") + " RPM"
        }
    }

    static func presetSidebarSummary(_ mode: FanPresetMode) -> String {
        switch mode {
        case .auto:
            return MacFanCurveL10n.string("preset.auto.sidebar_summary")
        case .fullBlast:
            return MacFanCurveL10n.string("preset.fullBlast.sidebar_summary")
        case .custom(let spec):
            return compactTargetSummary(spec)
        case .curve(let spec):
            return spec.summaryText
        }
    }

    static func presetMenuTitle(_ preset: FanPreset) -> String {
        switch preset.mode {
        case .auto, .fullBlast:
            return preset.localizedDisplayName
        case .custom(let spec):
            return "\(preset.localizedDisplayName) · \(compactTargetSummary(spec))"
        case .curve(let spec):
            return MacFanCurveL10n.format("curve.menu_item_format", preset.localizedDisplayName, spec.summaryText)
        }
    }

    static func celsius(_ value: Double?, decimals: Int = 0) -> String {
        guard let value else { return "--°C" }
        return String(format: "%.\(decimals)f°C", value)
    }

    static func coreTempSummary(_ thermal: ThermalSnapshot?) -> String {
        guard let temp = thermal?.primaryTempC else { return MacFanCurveL10n.string("format.reading") }
        return celsius(temp, decimals: 0)
    }

    static func fanTelemetrySummary(_ fans: [FanInfo]) -> String {
        guard !fans.isEmpty else { return MacFanCurveL10n.string("format.reading") }
        if fans.count == 1 {
            return rpm(fans[0].actualRPM)
        }
        if fans.count == 2, fans[0].index == 0, fans[1].index == 1 {
            return MacFanCurveL10n.format("format.dual_fan_rpm", rpmNumber(fans[0].actualRPM), rpmNumber(fans[1].actualRPM))
        }
        return fans.map {
            MacFanCurveL10n.multiFanRPMItem(fanNumber: $0.index + 1, formattedRPM: rpmNumber($0.actualRPM))
        }.joined(separator: " · ") + " RPM"
    }

    static func formattedChipName(_ chipDisplayName: String) -> String {
        let trimmed = chipDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Apple Silicon" }
        if trimmed.hasPrefix("Apple") {
            return trimmed
        }
        return "Apple \(trimmed)"
    }

    static func fanTopologyLabel(fanCount: Int) -> String {
        switch fanCount {
        case 0:
            return MacFanCurveL10n.string("format.topology.fanless")
        case 1:
            return MacFanCurveL10n.string("format.topology.single_fan")
        case 2:
            return MacFanCurveL10n.string("format.topology.dual_fan")
        default:
            return MacFanCurveL10n.format("format.topology.multi_fan", fanCount)
        }
    }

    static func chipTopologySummary(profile: HardwareProfile) -> String {
        "\(formattedChipName(profile.chipDisplayName)) · \(fanTopologyLabel(fanCount: profile.fanCount))"
    }

    static func chipNameWithCoreTopology(profile: HardwareProfile) -> String {
        let chip = formattedChipName(profile.chipDisplayName)
        guard let topology = MacFanCurveL10n.cpuCoreTopologyLabel(profile: profile)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !topology.isEmpty
        else {
            return chip
        }
        return "\(chip) · \(topology)"
    }

    static func gpuHeaderDetail(profile: HardwareProfile) -> String? {
        let trimmedGPUModel = profile.gpuModelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChip = profile.chipDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let validCoreCount = profile.gpuCoreCount.flatMap { $0 > 0 ? $0 : nil }

        let resolvedModel: String?
        if let trimmedGPUModel, !trimmedGPUModel.isEmpty {
            resolvedModel = formattedChipName(trimmedGPUModel)
        } else if validCoreCount != nil, !trimmedChip.isEmpty {
            resolvedModel = formattedChipName(trimmedChip)
        } else {
            resolvedModel = nil
        }

        if let coreCount = validCoreCount {
            let coreLabel = MacFanCurveL10n.gpuCoreCountLabel(coreCount)
            if let resolvedModel {
                return "\(resolvedModel) · \(coreLabel)"
            }
            return coreLabel
        }
        return resolvedModel
    }

    static func ssdHeaderDetail(profile: HardwareProfile) -> String? {
        let trimmedModel = profile.ssdModelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        let capacity = profile.ssdCapacityBytes.flatMap { AppleSiliconChipInfo.formatStorageCapacity(bytes: $0) }

        switch (model, capacity) {
        case (let m?, let c?):
            return "\(m) · \(c)"
        case (let m?, nil):
            return m
        case (nil, let c?):
            return c
        case (nil, nil):
            return nil
        }
    }

    static func sidebarSymbol(for preset: FanPreset) -> String {
        switch preset.mode {
        case .auto:
            return "a.circle"
        case .fullBlast:
            return "bolt.fill"
        case .custom:
            return preset.icon.isEmpty ? "fanblades" : preset.icon
        case .curve:
            return preset.icon.isEmpty ? "gauge.with.needle" : preset.icon
        }
    }
}

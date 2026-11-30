import Foundation

public extension HardwareProfile {
    /// Verified baseline profile for Apple M3 Pro MacBook Pro (Mac15,6: 2317–6800 RPM).
    static var mac15_6Default: HardwareProfile {
        HardwareProfile(
            modelIdentifier: "Mac15,6",
            chipDisplayName: "M3 Pro",
            cpuCoreTopologyLabel: "5P + 6E",
            cpuPerformanceCoreCount: 5,
            cpuEfficiencyCoreCount: 6,
            cpuTotalCoreCount: 11,
            gpuCoreCount: 14,
            gpuModelName: "Apple M3 Pro",
            ssdModelName: "APPLE SSD AP0512Z",
            ssdCapacityBytes: 500_277_792_768,
            fanRanges: [
                FanHardwareRange(index: 0, rawLabel: "Left side", minRPM: 2317, maxRPM: 6800, fanCount: 2),
                FanHardwareRange(index: 1, rawLabel: "Right side", minRPM: 2317, maxRPM: 6800, fanCount: 2),
            ]
        )
    }

    /// Representative 0-fan MacBook Air (M3) profile for previews and topology tests.
    static let macBookAirM3Fanless = HardwareProfile.fanless(
        modelIdentifier: "Mac15,12",
        chipDisplayName: "M3",
        cpuCoreTopologyLabel: "4P + 4E",
        cpuPerformanceCoreCount: 4,
        cpuEfficiencyCoreCount: 4,
        cpuTotalCoreCount: 8,
        gpuCoreCount: 10,
        gpuModelName: "Apple M3",
        ssdModelName: "APPLE SSD AP0512Z",
        ssdCapacityBytes: 500_277_792_768
    )

    /// Representative 1-fan Mac mini (M4: 1700–4900 RPM) profile for previews and topology tests.
    static var macMiniM4SingleFan: HardwareProfile {
        HardwareProfile(
            modelIdentifier: "Mac16,10",
            chipDisplayName: "M4",
            cpuCoreTopologyLabel: "4P + 6E",
            cpuPerformanceCoreCount: 4,
            cpuEfficiencyCoreCount: 6,
            cpuTotalCoreCount: 10,
            gpuCoreCount: 10,
            gpuModelName: "Apple M4",
            ssdModelName: "APPLE SSD AP0512Z",
            ssdCapacityBytes: 500_277_792_768,
            fanRanges: [
                FanHardwareRange(index: 0, rawLabel: "Main", minRPM: 1700, maxRPM: 4900, fanCount: 1),
            ]
        )
    }

    /// Representative 2-fan Mac Studio (M2 Max: 1325–3500 RPM) profile for previews and topology tests.
    static var macStudioM2MaxDualFan: HardwareProfile {
        HardwareProfile(
            modelIdentifier: "Mac14,13",
            chipDisplayName: "M2 Max",
            cpuCoreTopologyLabel: "8P + 4E",
            cpuPerformanceCoreCount: 8,
            cpuEfficiencyCoreCount: 4,
            cpuTotalCoreCount: 12,
            gpuCoreCount: 38,
            gpuModelName: "Apple M2 Max",
            ssdModelName: "APPLE SSD AP1024Z",
            ssdCapacityBytes: 1_000_555_581_440,
            fanRanges: [
                FanHardwareRange(index: 0, rawLabel: "Left side", minRPM: 1325, maxRPM: 3500, fanCount: 2),
                FanHardwareRange(index: 1, rawLabel: "Right side", minRPM: 1325, maxRPM: 3500, fanCount: 2),
            ]
        )
    }

    /// Representative 3-fan Mac Pro (M2 Ultra: 1000–3200 RPM) profile for previews and topology tests.
    static var macProM2UltraTripleFan: HardwareProfile {
        HardwareProfile(
            modelIdentifier: "Mac14,8",
            chipDisplayName: "M2 Ultra",
            cpuCoreTopologyLabel: "16P + 8E",
            cpuPerformanceCoreCount: 16,
            cpuEfficiencyCoreCount: 8,
            cpuTotalCoreCount: 24,
            gpuCoreCount: 76,
            gpuModelName: "Apple M2 Ultra",
            ssdModelName: "APPLE SSD AP2048Z",
            ssdCapacityBytes: 2_001_111_162_880,
            fanRanges: [
                FanHardwareRange(index: 0, rawLabel: "Fan 1", minRPM: 1000, maxRPM: 3200, fanCount: 3),
                FanHardwareRange(index: 1, rawLabel: "Fan 2", minRPM: 1000, maxRPM: 3200, fanCount: 3),
                FanHardwareRange(index: 2, rawLabel: "Fan 3", minRPM: 1000, maxRPM: 3200, fanCount: 3),
            ]
        )
    }
}

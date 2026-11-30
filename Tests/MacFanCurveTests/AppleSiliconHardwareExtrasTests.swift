import Foundation
import CoreFoundation
import Testing
@testable import SMCKit
@testable import MacFanCurveCore

@Suite("Apple Silicon IOKit GPU & Internal SSD Hardware Metadata")
struct AppleSiliconHardwareExtrasTests {
    @Test("formatStorageCapacity formats decimal SI GB/TB accurately across Apple SSD sizes")
    func storageCapacityFormatting() {
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 0) == nil)
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 121_332_826_112) == "121 GB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 251_000_193_024) == "251 GB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 500_277_792_768) == "500 GB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 989_000_000_000) == "989 GB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 990_000_000_000) == "1 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 1_000_555_581_440) == "1 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 1_024_000_000_000) == "1 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 1_500_000_000_000) == "1.5 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 2_001_111_162_880) == "2 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 4_002_222_325_760) == "4 TB")
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: 8_004_444_651_520) == "8 TB")
    }

    @Test("CF property parsers handle CFNumber, CFBoolean, CFString, and NUL-terminated UTF-8 CFData safely")
    func cfPropertyParsingSafety() {
        #expect(AppleSiliconHardwareExtras.parsePositiveInt(from: NSNumber(value: 14)) == 14)
        #expect(AppleSiliconHardwareExtras.parsePositiveInt(from: NSNumber(value: 0)) == nil)
        #expect(AppleSiliconHardwareExtras.parsePositiveInt(from: NSNumber(value: -4)) == nil)
        #expect(AppleSiliconHardwareExtras.parsePositiveInt(from: kCFBooleanTrue) == nil)
        #expect(AppleSiliconHardwareExtras.parsePositiveInt(from: "14") == nil)

        #expect(AppleSiliconHardwareExtras.parsePositiveUInt64(from: NSNumber(value: 500_277_792_768 as UInt64)) == 500_277_792_768)
        #expect(AppleSiliconHardwareExtras.parsePositiveUInt64(from: NSNumber(value: 0 as UInt64)) == nil)
        #expect(AppleSiliconHardwareExtras.parsePositiveUInt64(from: NSNumber(value: -10 as Int64)) == nil)
        #expect(AppleSiliconHardwareExtras.parsePositiveUInt64(from: kCFBooleanTrue) == nil)

        #expect(AppleSiliconHardwareExtras.parseBool(from: kCFBooleanTrue) == true)
        #expect(AppleSiliconHardwareExtras.parseBool(from: kCFBooleanFalse) == false)
        #expect(AppleSiliconHardwareExtras.parseBool(from: NSNumber(value: 1)) == nil)

        #expect(AppleSiliconHardwareExtras.parseTrimmedString(from: "  Apple M3 Pro \n") == "Apple M3 Pro")
        #expect(AppleSiliconHardwareExtras.parseTrimmedString(from: "   ") == nil)
        let nulTerminatedData = Data("  Apple M4 Max\0\0".utf8)
        #expect(AppleSiliconHardwareExtras.parseTrimmedString(from: nulTerminatedData) == "Apple M4 Max")
        #expect(AppleSiliconHardwareExtras.parseTrimmedString(from: Data([0, 0])) == nil)
    }

    @Test("Internal SSD selector filters SDXC/Disk Image/External/HDD and prefers Apple Fabric/NVMe/PCIe")
    func internalSSDCandidateSelection() {
        let sdxc = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "Built In SDXC Reader",
            physicalInterconnect: "Secure Digital",
            physicalInterconnectLocation: "Internal",
            mediumType: "Solid State",
            capacityBytes: 64_000_000_000
        )
        let diskImage = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "Disk Image",
            physicalInterconnect: "Virtual Interface",
            physicalInterconnectLocation: "Internal",
            mediumType: "Solid State",
            capacityBytes: 100_000_000_000
        )
        let externalUSB = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "Samsung T7",
            physicalInterconnect: "USB",
            physicalInterconnectLocation: "External",
            mediumType: "Solid State",
            capacityBytes: 2_000_000_000_000
        )
        let internalHDD = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "Internal HDD",
            physicalInterconnect: "SATA",
            physicalInterconnectLocation: "Internal",
            mediumType: "Rotational",
            capacityBytes: 4_000_000_000_000
        )
        let internalSATA = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "Generic SATA SSD",
            physicalInterconnect: "SATA",
            physicalInterconnectLocation: "Internal",
            mediumType: "Solid State",
            capacityBytes: 1_000_000_000_000
        )
        let internalPCIe = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "PCIe NVMe Drive",
            physicalInterconnect: "PCI-Express",
            physicalInterconnectLocation: "Internal",
            mediumType: "Solid State",
            capacityBytes: 2_001_111_162_880
        )
        let appleFabric = AppleSiliconHardwareExtras.SSDCandidate(
            productName: "  APPLE SSD AP0512Z  ",
            physicalInterconnect: "Apple Fabric",
            physicalInterconnectLocation: "Internal",
            mediumType: "Solid State",
            capacityBytes: 500_277_792_768
        )

        // Excluded devices alone yield nil
        let none = AppleSiliconHardwareExtras.selectInternalSSD(from: [sdxc, diskImage, externalUSB, internalHDD])
        #expect(none.modelName == nil && none.capacityBytes == nil)

        // PCI-Express beats generic SATA
        let pcieWin = AppleSiliconHardwareExtras.selectInternalSSD(from: [internalSATA, internalPCIe, externalUSB])
        #expect(pcieWin.modelName == "PCIe NVMe Drive")
        #expect(pcieWin.capacityBytes == 2_001_111_162_880)

        // Apple Fabric beats PCI-Express and trims product name
        let fabricWin = AppleSiliconHardwareExtras.selectInternalSSD(from: [sdxc, internalSATA, internalPCIe, appleFabric, diskImage])
        #expect(fabricWin.modelName == "APPLE SSD AP0512Z")
        #expect(fabricWin.capacityBytes == 500_277_792_768)
    }

    @Test("AppleSiliconChipInfo.parse sanitizes GPU/SSD fields, clears them on unsupported Macs, and preserves Codable compatibility")
    func chipInfoParsingAndCodableCompatibility() throws {
        let valid = AppleSiliconChipInfo.parse(
            brandString: "Apple M3 Pro",
            modelIdentifier: "Mac15,6",
            cpuCoreTopologyLabel: "5P + 6E",
            gpuCoreCount: 14,
            gpuModelName: " Apple M3 Pro ",
            ssdModelName: " APPLE SSD AP0512Z ",
            ssdCapacityBytes: 500_277_792_768
        )
        #expect(valid.isSupportedAppleSilicon == true)
        #expect(valid.cpuPerformanceCoreCount == 5)
        #expect(valid.cpuEfficiencyCoreCount == 6)
        #expect(valid.cpuTotalCoreCount == 11)
        #expect(valid.gpuCoreCount == 14)
        #expect(valid.gpuModelName == "Apple M3 Pro")
        #expect(valid.ssdModelName == "APPLE SSD AP0512Z")
        #expect(valid.ssdCapacityBytes == 500_277_792_768)

        let sanitized = AppleSiliconChipInfo.parse(
            brandString: "Apple M3",
            modelIdentifier: "Mac15,12",
            gpuCoreCount: 0,
            gpuModelName: "   ",
            ssdModelName: "\n",
            ssdCapacityBytes: 0
        )
        #expect(sanitized.gpuCoreCount == nil)
        #expect(sanitized.gpuModelName == nil)
        #expect(sanitized.ssdModelName == nil)
        #expect(sanitized.ssdCapacityBytes == nil)

        let intel = AppleSiliconChipInfo.parse(
            brandString: "Intel(R) Core(TM) i9",
            modelIdentifier: "MacBookPro16,1",
            isArm64Architecture: false,
            hasArm64Hardware: false,
            gpuCoreCount: 14,
            gpuModelName: "AMD Radeon",
            ssdModelName: "APPLE SSD",
            ssdCapacityBytes: 500_277_792_768
        )
        #expect(intel.isSupportedAppleSilicon == false)
        #expect(intel.gpuCoreCount == nil)
        #expect(intel.gpuModelName == nil)
        #expect(intel.ssdModelName == nil)
        #expect(intel.ssdCapacityBytes == nil)

        // Codable round-trip and legacy JSON decoding without new keys
        let encoded = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(AppleSiliconChipInfo.self, from: encoded)
        #expect(decoded == valid)

        let legacyChipJSON = """
        {"isAppleSiliconArchitecture":true,"isSupportedAppleSilicon":true,"cpuBrandString":"Apple M3 Pro","chipDisplayName":"M3 Pro","modelIdentifier":"Mac15,6","cpuCoreTopologyLabel":"5P + 6E"}
        """
        let decodedLegacyChip = try JSONDecoder().decode(AppleSiliconChipInfo.self, from: Data(legacyChipJSON.utf8))
        #expect(decodedLegacyChip.chipDisplayName == "M3 Pro")
        #expect(decodedLegacyChip.gpuCoreCount == nil && decodedLegacyChip.ssdModelName == nil)
    }

    @Test("HardwareProfile, TelemetrySnapshot, MockFanControlService, and LiveFanControlService preserve GPU/SSD metadata")
    func coreModelsAndServicesMetadataPropagation() async throws {
        // Default representative hardware profiles
        #expect(HardwareProfile.mac15_6Default.cpuPerformanceCoreCount == 5)
        #expect(HardwareProfile.mac15_6Default.cpuEfficiencyCoreCount == 6)
        #expect(HardwareProfile.mac15_6Default.cpuTotalCoreCount == 11)
        #expect(HardwareProfile.mac15_6Default.gpuCoreCount == 14)
        #expect(HardwareProfile.mac15_6Default.gpuModelName == "Apple M3 Pro")
        #expect(HardwareProfile.mac15_6Default.ssdModelName == "APPLE SSD AP0512Z")
        #expect(HardwareProfile.mac15_6Default.ssdCapacityBytes == 500_277_792_768)

        #expect(HardwareProfile.macBookAirM3Fanless.gpuCoreCount == 10)
        #expect(HardwareProfile.macBookAirM3Fanless.ssdCapacityBytes == 500_277_792_768)
        #expect(HardwareProfile.macMiniM4SingleFan.gpuCoreCount == 10)
        #expect(HardwareProfile.macStudioM2MaxDualFan.gpuCoreCount == 38)
        #expect(HardwareProfile.macStudioM2MaxDualFan.ssdCapacityBytes == 1_000_555_581_440)
        #expect(HardwareProfile.macProM2UltraTripleFan.gpuCoreCount == 76)
        #expect(HardwareProfile.macProM2UltraTripleFan.ssdCapacityBytes == 2_001_111_162_880)

        // HardwareProfile Codable round-trip & legacy JSON compatibility
        let encodedProfile = try JSONEncoder().encode(HardwareProfile.mac15_6Default)
        let decodedProfile = try JSONDecoder().decode(HardwareProfile.self, from: encodedProfile)
        #expect(decodedProfile == HardwareProfile.mac15_6Default)

        let legacyProfileJSON = #"{"modelIdentifier":"Mac15,6","chipDisplayName":"M3 Pro","fanRanges":[]}"#
        let decodedLegacyProfile = try JSONDecoder().decode(HardwareProfile.self, from: Data(legacyProfileJSON.utf8))
        #expect(decodedLegacyProfile.gpuCoreCount == nil && decodedLegacyProfile.ssdCapacityBytes == nil)

        // MockFanControlService preserves GPU/SSD metadata across initialSnapshot, refreshNow, and scenario switches
        let mock = MockFanControlService(scenario: .normal)
        let initialTelemetry = try #require(mock.initialSnapshot.telemetry)
        #expect(initialTelemetry.gpuCoreCount == 14)
        #expect(initialTelemetry.gpuModelName == "Apple M3 Pro")
        #expect(initialTelemetry.ssdModelName == "APPLE SSD AP0512Z")
        #expect(initialTelemetry.ssdCapacityBytes == 500_277_792_768)
        #expect(initialTelemetry.hardwareProfile.gpuCoreCount == 14)
        #expect(initialTelemetry.hardwareProfile.ssdCapacityBytes == 500_277_792_768)

        await mock.refreshNow()
        let refreshedProfile = await mock.hardwareProfile
        #expect(refreshedProfile.gpuCoreCount == 14)
        #expect(refreshedProfile.ssdModelName == "APPLE SSD AP0512Z")
        #expect(refreshedProfile.ssdCapacityBytes == 500_277_792_768)

        await mock.setScenario(.fanless)
        let airProfile = await mock.hardwareProfile
        #expect(airProfile.gpuCoreCount == 10 && airProfile.gpuModelName == "Apple M3")
        #expect(airProfile.ssdModelName == "APPLE SSD AP0512Z")

        // LiveFanControlService.makeTelemetrySnapshot forwards chipInfo metadata
        let chip = AppleSiliconChipInfo.parse(
            brandString: "Apple M2 Max",
            modelIdentifier: "Mac14,13",
            cpuCoreTopologyLabel: "8P + 4E",
            gpuCoreCount: 38,
            gpuModelName: "Apple M2 Max",
            ssdModelName: "APPLE SSD AP1024Z",
            ssdCapacityBytes: 1_000_555_581_440
        )
        let raw = SMCHardwareSnapshot(hardwareModel: "Mac14,13", chipDisplayName: "M2 Max", fans: [], temperatures: [])
        let liveSnap = LiveFanControlService.makeTelemetrySnapshot(from: raw, chipInfo: chip, timestamp: Date())
        #expect(liveSnap.gpuCoreCount == 38)
        #expect(liveSnap.gpuModelName == "Apple M2 Max")
        #expect(liveSnap.ssdModelName == "APPLE SSD AP1024Z")
        #expect(liveSnap.ssdCapacityBytes == 1_000_555_581_440)
        #expect(liveSnap.hardwareProfile.gpuCoreCount == 38)
        #expect(liveSnap.hardwareProfile.ssdCapacityBytes == 1_000_555_581_440)
    }

    @Test("GPU core count localization formats accurately in zh-Hans and en")
    func gpuCoreCountLocalization() {
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.format("thermal.gpu.cores", 14) == "14 核")
            #expect(MacFanCurveL10n.gpuCoreCountLabel(14) == "14 核")
            #expect(MacFanCurveL10n.gpuCoreCountLabel(38) == "38 核")
        }
        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.format("thermal.gpu.cores", 14) == "14-Core")
            #expect(MacFanCurveL10n.gpuCoreCountLabel(14) == "14-Core")
            #expect(MacFanCurveL10n.gpuCoreCountLabel(38) == "38-Core")
        }
    }

    @Test("HardwareTestEnvironment detects CI flags and VirtualMac hosts while allowing physical Macs")
    func hardwareTestEnvironmentGating() {
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: ["CI": "true"], hardwareModel: "Mac15,6") == true)
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: ["CI": "1"], hardwareModel: "Mac15,6") == true)
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: ["CI": "YES"], hardwareModel: "Mac15,6") == true)
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: ["GITHUB_ACTIONS": "true"], hardwareModel: "Mac15,6") == true)
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: [:], hardwareModel: "VirtualMac2,1") == true)

        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: [:], hardwareModel: "Mac15,6") == false)
        #expect(HardwareTestEnvironment.isVirtualizedOrCI(environment: ["CI": "false", "GITHUB_ACTIONS": "0"], hardwareModel: "Mac15,6") == false)
    }

    @Test(
        "Live smoke test discovers real GPU cores and internal SSD cleanly without sudo or leaks",
        .enabled(if: HardwareTestEnvironment.supportsLivePhysicalHardwareSmokeTests)
    )
    func liveHostGPUAndSSDSmokeTest() throws {
        let chip = AppleSiliconChipInfo.current()
        guard chip.isSupportedAppleSilicon else { return }

        let gpuCores = try #require(chip.gpuCoreCount)
        #expect(gpuCores > 0)

        let gpuModel = try #require(chip.gpuModelName)
        #expect(!gpuModel.isEmpty)

        let ssdModel = try #require(chip.ssdModelName)
        #expect(!ssdModel.isEmpty)

        let ssdBytes = try #require(chip.ssdCapacityBytes)
        #expect(ssdBytes > 0)
        #expect(AppleSiliconChipInfo.formatStorageCapacity(bytes: ssdBytes) != nil)

        // Repeated direct IOKit queries return identical metadata quickly and release all handles cleanly.
        let baseline = AppleSiliconHardwareExtras.queryLive()
        #expect(baseline.gpuCoreCount == gpuCores)
        #expect(baseline.gpuModelName == gpuModel)
        #expect(baseline.ssdModelName == ssdModel)
        #expect(baseline.ssdCapacityBytes == ssdBytes)

        let startedAt = ContinuousClock.now
        for _ in 0..<5 {
            let repeated = AppleSiliconHardwareExtras.queryLive()
            #expect(repeated == baseline)
        }
        let elapsed = ContinuousClock.now - startedAt
        #expect(elapsed < .seconds(1))
    }
}

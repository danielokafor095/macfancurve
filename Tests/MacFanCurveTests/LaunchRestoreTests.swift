import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("Launch Strategy Restoration & Preferences Preservation")
struct LaunchRestoreTests {
    private func makeTempDir(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-launch-restore-\(suffix)-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Restores saved custom preset after quit Auto-restore and relaunch")
    func restoresCustomPresetAcrossQuitAndRelaunch() async throws {
        let dir = makeTempDir("quit-relaunch")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Session 1: Create and apply custom preset, then terminate app (sends Auto to SMC, keeps preference)
        let helper1 = LaunchRestoreStubHelper()
        let presetStore1 = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let prefStore1 = PreferencesStore(directoryURL: dir)
        let custom = try presetStore1.createPreset(
            name: "编译散热",
            mode: .custom(.perFan([0: 3800, 1: 4200]))
        )

        let service1 = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper1,
            presetStore: presetStore1,
            preferencesStore: prefStore1
        )
        try await service1.applyPreset(custom)
        #expect(prefStore1.preferences.lastActivePresetID == custom.id)
        #expect(prefStore1.preferences.lastAdHocTarget == nil)

        service1.handleAppWillTerminateSynchronously()
        #expect(helper1.writeCommands().last == .setAuto)
        // Quitting must NOT erase remembered fan strategy in preferences.json
        #expect(PreferencesStore(directoryURL: dir).preferences.lastActivePresetID == custom.id)

        // Session 2: Brand-new LiveFanControlService pointing at the same storage directory
        let helper2 = LaunchRestoreStubHelper()
        let service2 = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper2,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )
        await service2.startMonitoring()
        await service2.stopMonitoring()

        let restoredSnap = await service2.currentSnapshot
        #expect(restoredSnap.activeSelection == .preset(custom.id))
        #expect(restoredSnap.lastError == nil)

        let writes = helper2.writeCommands()
        #expect(writes.count == 1)
        if case .setTarget(let spec, let lease) = writes.first {
            #expect(spec == .perFan([0: 3800, 1: 4200]))
            #expect(lease == MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds)
        } else {
            Issue.record("Expected relaunch to apply saved custom preset via setTarget, got \(writes)")
        }

        // Subsequent poll must not re-send launch restore write
        await service2.refreshNow()
        #expect(helper2.writeCommands().count == 1)
    }

    @Test("Restores saved Full Blast and ad-hoc custom target across relaunch")
    func restoresFullBlastAndAdHocTargetAcrossRelaunch() async throws {
        let dir = makeTempDir("fullblast-adhoc")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Full Blast round-trip
        let helper1 = LaunchRestoreStubHelper()
        let service1 = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper1,
            presetStore: PresetStore(directoryURL: dir),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )
        try await service1.applyFullBlast()
        service1.handleAppWillTerminateSynchronously()
        #expect(helper1.writeCommands().last == .setAuto)

        let helper2 = LaunchRestoreStubHelper()
        let service2 = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper2,
            presetStore: PresetStore(directoryURL: dir),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )
        await service2.startMonitoring()
        await service2.stopMonitoring()
        #expect(await service2.currentSnapshot.activeSelection == .preset(FanPreset.fullBlastPresetID))
        if case .setFullBlast = helper2.writeCommands().first {
            // Expected
        } else {
            Issue.record("Expected setFullBlast on relaunch")
        }

        // 2. Ad-hoc target round-trip
        let adHocSpec = FanTargetSpec.linked(rpm: 4400)
        try await service2.applyCustomTarget(adHocSpec)
        service2.handleAppWillTerminateSynchronously()

        let helper3 = LaunchRestoreStubHelper()
        let service3 = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper3,
            presetStore: PresetStore(directoryURL: dir),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )
        await service3.startMonitoring()
        await service3.stopMonitoring()
        #expect(await service3.currentSnapshot.activeSelection == .adHoc(adHocSpec))
        if case .setTarget(let spec, _) = helper3.writeCommands().first {
            #expect(spec == adHocSpec)
        } else {
            Issue.record("Expected setTarget for saved ad-hoc strategy")
        }
    }

    @Test("Restores saved custom preset once helper transitions from unavailable on poll 1 to ready on poll 2")
    func restoresAfterHelperBecomesAvailableOnLaterPoll() async throws {
        let dir = makeTempDir("delayed-helper")
        defer { try? FileManager.default.removeItem(at: dir) }

        let presetStore = PresetStore(directoryURL: dir)
        let prefStore = PreferencesStore(directoryURL: dir)
        _ = try prefStore.update { prefs in
            prefs.restoreLastPresetOnLaunch = true
            prefs.lastActivePresetID = FanPreset.balancedSeedPresetID
        }

        // Poll 1: Helper temporarily disconnected
        let helper = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .disconnected("守护进程启动中"))
        let service = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore
        )
        await service.startMonitoring()
        await service.stopMonitoring()

        let poll1Snap = await service.currentSnapshot
        #expect(poll1Snap.helperStatus.canControlFans == false)
        #expect(poll1Snap.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(helper.writeCommands().isEmpty)

        // Poll 2: Helper becomes connected -> pending launch restore MUST apply now
        helper.state.withLock { $0.connectivity = .connected }
        await service.refreshNow()

        let poll2Snap = await service.currentSnapshot
        #expect(poll2Snap.helperStatus.canControlFans == true)
        #expect(poll2Snap.activeSelection == .preset(FanPreset.balancedSeedPresetID))
        #expect(helper.writeCommands().count == 1)

        // Poll 3: Already restored -> no duplicate writes
        await service.refreshNow()
        #expect(helper.writeCommands().count == 1)
    }

    @Test("Retries transient failure on launch restore, caps permanent failures, and resets counter on reconnect")
    func retriesTransientFailureAndResetsAfterReconnect() async throws {
        let dir = makeTempDir("transient-retry")
        defer { try? FileManager.default.removeItem(at: dir) }

        let presetStore = PresetStore(directoryURL: dir)
        let prefStore = PreferencesStore(directoryURL: dir)
        _ = try prefStore.update { prefs in
            prefs.restoreLastPresetOnLaunch = true
            prefs.lastActivePresetID = FanPreset.performanceSeedPresetID
        }

        // Part A: Transient failure on first attempt succeeds on retry
        let helper = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .connected)
        helper.state.withLock { $0.failNextWriteCount = 1 }

        let service = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore
        )
        await service.startMonitoring()
        await service.stopMonitoring()

        let afterFirstFail = await service.currentSnapshot
        #expect(afterFirstFail.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(afterFirstFail.lastError != nil)
        #expect(helper.writeCommands().count == 1)

        // Next poll retries and succeeds
        await service.refreshNow()
        let afterRetry = await service.currentSnapshot
        #expect(afterRetry.activeSelection == .preset(FanPreset.performanceSeedPresetID))
        #expect(afterRetry.lastError == nil)
        #expect(helper.writeCommands().count == 2)

        // Part B: Permanent failure stops after 5 attempts and resets when helper disconnects & reconnects
        let helperPermanent = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .connected)
        helperPermanent.state.withLock { $0.failAllWrites = true }
        let servicePermanent = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperPermanent,
            presetStore: PresetStore(directoryURL: dir),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )

        for _ in 0..<7 {
            await servicePermanent.refreshNow()
        }
        #expect(helperPermanent.writeCommands().count == 5)

        // Helper disconnects, then reconnects with writes healthy -> retry counter resets and restore succeeds
        helperPermanent.state.withLock {
            $0.connectivity = .disconnected("重启中")
            $0.failAllWrites = false
        }
        await servicePermanent.refreshNow()
        #expect(helperPermanent.writeCommands().count == 5)

        helperPermanent.state.withLock { $0.connectivity = .connected }
        await servicePermanent.refreshNow()
        #expect(helperPermanent.writeCommands().count == 6)
        #expect(await servicePermanent.currentSnapshot.activeSelection == .preset(FanPreset.performanceSeedPresetID))
    }

    @Test("updatePreferences preserves persisted lastActivePresetID and lastAdHocTarget against stale copies")
    func updatePreferencesPreservesRememberedStrategy() async throws {
        let dir = makeTempDir("stale-prefs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let helper = LaunchRestoreStubHelper()
        let presetStore = PresetStore(directoryURL: dir)
        let prefStore = PreferencesStore(directoryURL: dir)
        let service = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore
        )

        try await service.applyPreset(id: FanPreset.balancedSeedPresetID)
        #expect(prefStore.preferences.lastActivePresetID == FanPreset.balancedSeedPresetID)

        // Caller sends a stale AppPreferences copy whose lastActivePresetID == nil
        var stale = AppPreferences.default
        stale.menuBarDisplayMode = .temperature
        stale.restoreAutoOnQuit = false
        stale.lastActivePresetID = nil
        stale.lastAdHocTarget = nil

        try await service.updatePreferences(stale)

        let persisted = PreferencesStore(directoryURL: dir).preferences
        #expect(persisted.menuBarDisplayMode == .temperature)
        #expect(persisted.restoreAutoOnQuit == false)
        #expect(persisted.lastActivePresetID == FanPreset.balancedSeedPresetID)
        #expect(persisted.lastAdHocTarget == nil)

        // Verify ad-hoc target is also preserved across stale preference updates
        let adHoc = FanTargetSpec.linked(rpm: 4100)
        try await service.applyCustomTarget(adHoc)
        stale.menuBarDisplayMode = .iconOnly
        try await service.updatePreferences(stale)

        let persistedAdHoc = PreferencesStore(directoryURL: dir).preferences
        #expect(persistedAdHoc.menuBarDisplayMode == .iconOnly)
        #expect(persistedAdHoc.lastActivePresetID == nil)
        #expect(persistedAdHoc.lastAdHocTarget == adHoc)

        // Verify MockFanControlService shares the same preservation contract
        let mockDir = makeTempDir("stale-prefs-mock")
        defer { try? FileManager.default.removeItem(at: mockDir) }
        let mock = MockFanControlService(scenario: .normal, directoryURL: mockDir)
        try await mock.applyPreset(id: FanPreset.lightSeedPresetID)
        try await mock.updatePreferences(stale)
        #expect(mock.preferencesStore.preferences.lastActivePresetID == FanPreset.lightSeedPresetID)
        #expect(mock.preferencesStore.preferences.menuBarDisplayMode == .iconOnly)
    }

    @Test("Explicit user choice cancels pending and in-flight launch restoration")
    func explicitUserChoiceCancelsPendingAndInFlightLaunchRestore() async throws {
        // Case A: Pending restore while helper unavailable -> user explicitly applies another preset once ready
        let dirA = makeTempDir("cancel-pending")
        defer { try? FileManager.default.removeItem(at: dirA) }

        let prefStoreA = PreferencesStore(directoryURL: dirA)
        _ = try prefStoreA.update { $0.lastActivePresetID = FanPreset.performanceSeedPresetID }

        let helperA = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .disconnected("尚未就绪"))
        let serviceA = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperA,
            presetStore: PresetStore(directoryURL: dirA),
            preferencesStore: prefStoreA
        )
        await serviceA.refreshNow()
        #expect(helperA.writeCommands().isEmpty)

        helperA.state.withLock { $0.connectivity = .connected }
        try await serviceA.applyPreset(id: FanPreset.lightSeedPresetID)
        await serviceA.refreshNow()

        let snapA = await serviceA.currentSnapshot
        #expect(snapA.activeSelection == .preset(FanPreset.lightSeedPresetID))
        #expect(prefStoreA.preferences.lastActivePresetID == FanPreset.lightSeedPresetID)
        #expect(helperA.writeCommands().count == 1)

        // Case B: Launch restore write is in-flight when user explicitly selects another preset
        let dirB = makeTempDir("cancel-inflight")
        defer { try? FileManager.default.removeItem(at: dirB) }

        let prefStoreB = PreferencesStore(directoryURL: dirB)
        _ = try prefStoreB.update { $0.lastActivePresetID = FanPreset.performanceSeedPresetID }

        let helperB = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .connected)
        helperB.state.withLock { $0.pauseNextWrite = true }

        let serviceB = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperB,
            presetStore: PresetStore(directoryURL: dirB),
            preferencesStore: prefStoreB
        )

        let launchTask = Task {
            await serviceB.refreshNow()
        }
        await helperB.waitUntilPausedWriteStarts()

        // While launch restore write for performanceSeedPresetID is suspended, user explicitly selects lightSeedPresetID
        try await serviceB.applyPreset(id: FanPreset.lightSeedPresetID)
        #expect(await serviceB.currentSnapshot.activeSelection == .preset(FanPreset.lightSeedPresetID))

        // Unblock the stale in-flight launch restore and wait for it to finish
        helperB.releasePausedWrite()
        await launchTask.value

        let finalSnapB = await serviceB.currentSnapshot
        #expect(finalSnapB.activeSelection == .preset(FanPreset.lightSeedPresetID))
        #expect(PreferencesStore(directoryURL: dirB).preferences.lastActivePresetID == FanPreset.lightSeedPresetID)
    }

    @Test("Auto preset and deleted saved preset stay cleanly on Auto with zero launch writes")
    func autoAndDeletedSavedPresetFallbackCleanly() async throws {
        // 1. Saved Auto preset does not trigger redundant write on launch
        let dirAuto = makeTempDir("saved-auto")
        defer { try? FileManager.default.removeItem(at: dirAuto) }
        let prefAuto = PreferencesStore(directoryURL: dirAuto)
        _ = try prefAuto.update { $0.lastActivePresetID = FanPreset.autoPresetID }

        let helperAuto = LaunchRestoreStubHelper()
        let serviceAuto = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperAuto,
            presetStore: PresetStore(directoryURL: dirAuto),
            preferencesStore: prefAuto
        )
        await serviceAuto.startMonitoring()
        await serviceAuto.stopMonitoring()
        #expect(await serviceAuto.currentSnapshot.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(helperAuto.writeCommands().isEmpty)

        // 2. Saved preset deleted before launch falls back cleanly to Auto
        let dirDeleted = makeTempDir("saved-deleted")
        defer { try? FileManager.default.removeItem(at: dirDeleted) }
        let presetStoreDeleted = PresetStore(directoryURL: dirDeleted)
        let ephemeral = try presetStoreDeleted.createPreset(name: "临时方案", mode: .custom(.linked(rpm: 3500)))
        let prefDeleted = PreferencesStore(directoryURL: dirDeleted)
        _ = try prefDeleted.update { $0.lastActivePresetID = ephemeral.id }
        try presetStoreDeleted.deletePreset(id: ephemeral.id)

        let helperDeleted = LaunchRestoreStubHelper()
        let serviceDeleted = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperDeleted,
            presetStore: presetStoreDeleted,
            preferencesStore: prefDeleted
        )
        await serviceDeleted.startMonitoring()
        await serviceDeleted.stopMonitoring()
        #expect(await serviceDeleted.currentSnapshot.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(helperDeleted.writeCommands().isEmpty)

        // 3. Saved preset deleted while helper is still unavailable clears pending restore cleanly on reconnect
        let dirPendingDel = makeTempDir("pending-deleted")
        defer { try? FileManager.default.removeItem(at: dirPendingDel) }
        let presetStorePending = PresetStore(directoryURL: dirPendingDel)
        let pendingCustom = try presetStorePending.createPreset(name: "待删方案", mode: .custom(.linked(rpm: 3700)))
        let prefPending = PreferencesStore(directoryURL: dirPendingDel)
        _ = try prefPending.update { $0.lastActivePresetID = pendingCustom.id }

        let helperPending = LaunchRestoreStubHelper(installedOnDisk: true, connectivity: .disconnected("连接中"))
        let servicePending = LiveFanControlService(
            telemetryProvider: LaunchRestoreStubTelemetry(),
            helperClient: helperPending,
            presetStore: presetStorePending,
            preferencesStore: prefPending
        )
        await servicePending.refreshNow()
        try presetStorePending.deletePreset(id: pendingCustom.id)
        helperPending.state.withLock { $0.connectivity = .connected }
        await servicePending.refreshNow()

        #expect(await servicePending.currentSnapshot.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(helperPending.writeCommands().isEmpty)
    }
}

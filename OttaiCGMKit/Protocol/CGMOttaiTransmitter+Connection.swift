//
//  CGMOttaiTransmitter+Connection.swift
//  OttaiCGMKit

//  Split from CGMOttaiTransmitter.swift (point 6): connection lifecycle, service discovery and BLE helpers.
//  Pure code move - no logic changes. Member access relaxed from
//  private to module-internal so extensions in separate files work.

import CoreBluetooth
import Foundation
import os

extension CGMOttaiTransmitter {
    // MARK: - connect / disconnect

    /// Every connection starts from zero. The sensor gives a new login challenge
    /// each time, and the characteristic objects from the old connection are no
    /// longer valid. Without this reset, a reconnect after a Bluetooth drop kept
    /// the old session key and old handles: no new login, every write failed with
    /// "The handle is invalid", the sensor dropped the link again, and so on until
    /// the user switched the connection off and on by hand.
    func resetConnectionState() {
        interruptLifetimeOperation()
        // WS-4: a new connection is a new plausibility session (donor resets the guard
        // on pairing / bound-sensor / session start).
        plausibilityGuardLock.lock()
        plausibilityGuard = OttaiPlausibilityGuard()
        plausibilityGuardLock.unlock()
        lifetimeReadOwner = nil
        lifetimeReadsBlocked = false
        commandReadOutstanding = false
        delivery.invalidate()
        lastReportedSensorStartMs = 0
        connectionGeneration += 1
        connectionID = UUID().uuidString
        phase = .idle
        authStep = .none
        actStep = .none
        commandStatus = -1
        discoveredServices.removeAll()
        rediscoveredServices.removeAll()
        characteristics.removeAll()
        connectedPeripheral = nil
        deviceTimeBytes = []
        appKeyPair = nil
        sessionKeyHex = ""
        serverAuthHostBytes = nil
        serverAuthFlagBytes = nil
        serverActivating = false
        serverFrames = nil
        globalActivationWrites = []
        globalActivationWriteIndex = 0
        globalActivationFirmware = ""
        preparingCNFactory = false
        preparingSyaiFactory = false
        syaiLegacyFirmwareValidated = false
        preparationBindInFlight = false
        pendingActivation = false
        expectedRediscoveryCount = 0
        liveReadInFlight = false
        lastVerifyFailed = false
        historyGapPending = false
        livePollTimer?.cancel()
        livePollTimer = nil
        clearPendingHistoryRange()
    }



    /// Drop the link, so the base class reconnects and the login starts again.
    /// Does nothing if a newer connection came in the meantime.
    func recoverAndReconnect(_ reason: String) {
        let gen = connectionGeneration
        trace("%{public}@ — reconnecting", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, reason)
        workQueue.asyncAfter(deadline: .now() + Self.reauthDelay) { [weak self] in
            guard let self = self, self.connectionGeneration == gen else { return }
            self.disconnect()
        }
    }

    /// The sensor refused the auth write. When the device signature also failed, we
    /// are most likely talking to the wrong physical sensor (an old one with the same
    /// name). After two such logins, forget it and scan for another sensor.
    func handleAuthWriteFailure() {
        if lastVerifyFailed { wrongSensorStrikes += 1 }
        if lastVerifyFailed && wrongSensorStrikes >= 2 {
            rotateAwayFromWrongSensor()
        } else {
            recoverAndReconnect("auth write failed")
        }
    }

    func rotateAwayFromWrongSensor() {
        wrongSensorStrikes = 0
        serverAuthSignatureFailures = 0
        if let address = deviceAddress {
            rejectedIdentifiersLock.lock()
            rejectedPeripheralIdentifiers.insert(address)
            rejectedIdentifiersLock.unlock()
        }
        trace("login keeps failing with a bad device signature — this looks like the wrong sensor; forgetting it and scanning for another one", log: log, category: ConstantsLog.categoryCGMOttai, type: .error)
        disconnectAndForget()
        workQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            _ = self?.startScanning()
        }
    }


    func afterDelay(_ seconds: TimeInterval, _ block: @escaping () -> Void) {
        let gen = connectionGeneration
        workQueue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self = self, self.connectionGeneration == gen else { return }
            block()
        }
    }

    // MARK: - service discovery



    func char(_ uuidString: String) -> CBCharacteristic? {
        characteristics[CBUUID(string: uuidString).full128]
    }

    func onServicesDiscovered() {
        authKeys = materials.authKeys
        switch ottaiAuthEntryMode(
            hasAuthKeys: authKeys != nil,
            pendingBind: OttaiRegistry.loadPendingBind(sensorId) > 0,
            bootstrapPending: OttaiRegistry.isV3CredentialBootstrapPending(sensorId),
            sessionAvailable: OttaiCloudClient.isSignedIn,
            activationRequested: activationRequested && activationContextIsCurrent()
        ) {
        case .storedMaterialAuth:
            phase = .enablingNotify
            // order: history, live, cgm-info
            for uuid in [OttaiConstants.charGlucoseHistory, OttaiConstants.charGlucoseLive, OttaiConstants.charCgmInfoNotify] {
                if let ch = char(uuid) { setNotifyValue(true, for: ch) }
            }
            afterDelay(0.6) { [weak self] in self?.startAuth() }
        case .awaitingBind:
            trace("sensor activated through the server; waiting for the bind", log: log, category: ConstantsLog.categoryCGMOttai, type: .info)
            startPendingBind()
        case .serverAssistedActivation:
            guard OttaiRegion.region(forApiBase: OttaiRegistry.loadApiBase()) != nil else {
                giveUpServerActivation("This sensor account has no supported authentication and preparation flow.")
                return
            }
            serverActivationStarts += 1
            if serverActivationStarts > Self.maxServerActivationStarts {
                giveUpServerActivation("no success in \(Self.maxServerActivationStarts) connections")
                return
            }
            trace("starting server-assisted activation attempt=%{public}d/%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, serverActivationStarts, Self.maxServerActivationStarts)
            serverActivating = true
            startAuth()
        case .blocked:
            // No keys yet, or a new sensor waiting for Activate. Stay connected and do nothing.
            trace("no auth keys and no activation request — idle", log: log, category: ConstantsLog.categoryCGMOttai, type: .error)
        }
    }

    // MARK: - Bluetooth helpers

    func readLiveGlucose(_ reason: String) {
        guard !sessionKeyHex.isEmpty else { return }
        trace("read live glucose reason=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, reason)
        liveReadInFlight = true
        readChar(OttaiConstants.charGlucoseLive)
    }

    func readChar(_ characteristic: String) {
        if characteristic == OttaiConstants.charCommand { commandReadOutstanding = true }
        #if DEBUG
        if let hook = lifetimeTestRead { hook(characteristic); return }
        #endif
        guard let ch = char(characteristic) else {
            trace("read skipped: characteristic %{public}@ not discovered", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, String(characteristic.prefix(8)))
            return
        }
        readValueForCharacteristic(for: ch)
    }

    @discardableResult
    func writeChar(_ characteristic: String, _ value: [UInt8]) -> Bool {
        #if DEBUG
        if let hook = lifetimeTestWrite { return hook(characteristic, value) }
        #endif
        guard let ch = char(characteristic) else {
            trace("write skipped: characteristic %{public}@ not discovered", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, String(characteristic.prefix(8)))
            return false
        }
        return writeDataToPeripheral(data: Data(value), characteristicToWriteTo: ch, type: .withResponse)
    }


    #if DEBUG
    /// File-local protocol seams. Tests supply a transport only; all advancement,
    /// persistence and reply handling still runs through the production methods.
    func configureLifetimeTest(sessionKeyHex: String, account: OttaiAccountContext) {
        workQueue.sync {
            lifetimeTestContext = true
            self.sessionKeyHex = sessionKeyHex
            lifetimeAccount = account
            activationAccount = account
            authKeys = [[UInt8](repeating: 0, count: 16)]
            phase = .streaming
            authStep = .done
        }
    }

    func beginLifetimeTest(activation: Bool, targetMs: Int64 = OttaiConstants.extendedLifetimeMs) {
        workQueue.sync {
            if activation {
                commandStatus = 2
                actStep = .maxActive
                maxActiveAttemptMs = targetMs
                beginActivationLifetime(targetMs)
            } else { beginActiveLifetimeOperation() }
        }
    }

    func beginActivationTransportTest(global: Bool, materials: OttaiRegistry.DeviceMaterials) throws {
        try workQueue.sync {
            self.materials = materials
            commandStatus = 2
            maxActiveCandidatesMs = [OttaiConstants.extendedLifetimeMs]
            maxActiveCandidateIndex = 0
            maxActiveAttemptMs = OttaiConstants.extendedLifetimeMs
            if global {
                globalActivationWrites = try OttaiGlobalActivation.writes(materials: materials, sessionKeyHex: sessionKeyHex,
                    durationMs: OttaiConstants.extendedLifetimeMs)
                globalActivationWriteIndex = 0
                actStep = .globalM8
                writeGlobalActivationStep()
            } else {
                actStep = .rtc
                writeRtc()
            }
        }
    }

    func prepareLegacySyaiColdStartTest() {
        workQueue.sync {
            activationAccount = nil
            authKeys = nil
            materials.keyAHex = ""
            phase = .idle
            commandStatus = 2
        }
    }

    func beginLegacySyaiAuthenticationTest(material: OttaiCloudClient.V3AuthMaterial) {
        workQueue.sync {
            guard usesLegacySyaiServerActivation else { return }
            authKeys = nil
            serverActivating = true
            phase = .auth
            sessionKeyHex = ""
            applyServerAuthentication(material)
        }
    }

    func beginPreparationProofTest() {
        workQueue.sync {
            authKeys = nil
            serverActivating = true
            phase = .auth
            serverAuthFlagBytes = [UInt8](repeating: 1, count: 32)
            authStep = .writeAppSign
            sessionKeyHex = ""
            handleWriteAck(uuid: OttaiConstants.charAuthSign)
        }
    }

    func finishActivationDiscoveryTest() {
        workQueue.sync {
            guard pendingActivation else { return }
            pendingActivation = false
            if serverActivating {
                if usesLegacySyaiServerActivation { startServerActivationWrites() }
                else { readServerFirmware() }
            } else { startActivationWrites() }
        }
    }

    func finishPreparationDiscoveryTest() {
        workQueue.sync {
            guard pendingActivation, serverActivating else { return }
            pendingActivation = false
            readServerFirmware()
        }
    }

    func resumeActivationTransportTest(materials: OttaiRegistry.DeviceMaterials) {
        workQueue.sync {
            self.materials = materials
            commandStatus = 2
            actStep = .none
            startActivationWrites()
        }
    }

    func receiveLifetimeTest(uuid: String, value: [UInt8]) {
        workQueue.sync { handleValue(uuid: uuid, value: value) }
    }

    func acknowledgeLifetimeTest(uuid: String) {
        workQueue.sync { handleWriteAck(uuid: uuid) }
    }

    func failLifetimeTest() {
        workQueue.sync { failLifetimeOperation("The lifetime operation timed out. Reconnect and read its result; no activation was sent.") }
    }

    func disconnectLifetimeTest() { workQueue.sync { resetConnectionState() } }

    struct StreamingTestSnapshot {
        let lastLiveNotifyAtMs: Int64
        let lastLiveFrameAtMs: Int64
        let streamStartTimeMs: Int64
        let acceptedLiveTimes: [Int: Int64]
        let confirmedActiveTimeMs: Int64
        let learnedRecordSize: Int
    }

    /// Only supplies a deterministic transport state; encrypted frames still enter
    /// handleValue/handleGlucosePayload and the production acceptance pipeline.
    func configureStreamingTest(materials: OttaiRegistry.DeviceMaterials) {
        workQueue.sync {
            self.materials = materials
            authKeys = materials.authKeys
            phase = .streaming
            commandStatus = 3
            authStep = .done
            initialFlushDone = true
            initialHistoryRequested = true
            liveReadInFlight = false
        }
    }

    func streamingTestSnapshot() -> StreamingTestSnapshot {
        workQueue.sync {
            StreamingTestSnapshot(lastLiveNotifyAtMs: lastLiveNotifyAtMs, lastLiveFrameAtMs: lastLiveFrameAtMs,
                streamStartTimeMs: streamStartTimeMs, acceptedLiveTimes: acceptedLiveTimes,
                confirmedActiveTimeMs: materials.activeTimeMs, learnedRecordSize: learnedRecordSize)
        }
    }

    func pollStreamingTest() {
        workQueue.sync { livePollFired() }
    }
    #endif

    // MARK: - small helpers

    func nowMs() -> Int64 {
        #if DEBUG
        if let clock = streamingTestNow { return clock() }
        #endif
        return Int64(Date().timeIntervalSince1970 * 1000)
    }
    func shortLE(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    func longToBytesLE(_ v: Int64) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 8)
        for i in 0 ..< 8 { out[i] = UInt8((v >> (i * 8)) & 0xFF) }
        return out
    }
}

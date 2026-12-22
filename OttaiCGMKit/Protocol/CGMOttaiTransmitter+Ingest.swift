//
//  CGMOttaiTransmitter+Ingest.swift
//  OttaiCGMKit

//  Split from CGMOttaiTransmitter.swift (point 6): live/history packet ingest, reading checks, dataNo bookkeeping and history chain.
//  Pure code move - no logic changes. Member access relaxed from
//  private to module-internal so extensions in separate files work.

import CoreBluetooth
import Foundation
import os

extension CGMOttaiTransmitter {
    // MARK: - live and history packets

    func handleGlucosePayload(_ cipher: [UInt8], live: Bool, notification: Bool = false) {
        if sessionKeyHex.isEmpty { return }
        if live && commandStatus >= 4 {
            handleEndedLiveBuffer(cipher)
            return
        }
        let receivedAtMs = nowMs()
        let kind = live ? "live" : "history"
        guard let payload = OttaiCrypto.decryptPayload(cipher, sessionKeyHex: sessionKeyHex) else {
            trace("%{public}@ decrypt failed len=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, kind, cipher.count)
            return
        }
        let widthBeforeFrame = learnedRecordSize
        learnRecordSize(payload)
        let records = OttaiParser.frameRecords(payload, deviceVersion: materials.deviceVersion, learned: heldRecordSize())
        if records.isEmpty {
            trace("%{public}@ no records payloadLen=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, kind, payload.count)
            if live {
                afterDelay(1.8) { [weak self] in _ = self?.requestRecentHistory("empty-live") }
            } else if activeHistoryEndExclusive > 0 {
                // An empty answer is still an answer. Do not let it stop the chain.
                cancelHistoryWatchdog()
                historyRetryCount = 0
                advanceHistoryChunkChain()
            }
            return
        }
        let activeMs = effectiveActiveTimeMs()
        let readings: [OttaiReading]
        if live {
            readings = [OttaiParser.toReading(records.last!, method: materials.method, coefficients: materials.coefficients, activeTimeMs: activeMs)]
        } else {
            readings = records.map { OttaiParser.toReading($0, method: materials.method, coefficients: materials.coefficients, activeTimeMs: activeMs) }
        }
        if !live && OttaiOutputFilter.isMisframedFrame(readings) {
            learnedRecordSize = widthBeforeFrame
            OttaiRegistry.saveRecordSize(sensorId, widthBeforeFrame)
            trace("discarding misframed history; restoring record width=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, widthBeforeFrame)
            if activeHistoryEndExclusive > 0 {
                cancelHistoryWatchdog()
                historyRetryCount = 0
                advanceHistoryChunkChain()
            }
            return
        }
        let previousDataNo = lastDataNo
        // A dataNo far past the sensor's real position means a broken packet.
        // Throw those records away before we change any state.
        let ceiling = dataNoCeiling(live: live)
        let plausible = ceiling == Int.max ? readings : readings.filter { $0.record.dataNo <= ceiling }
        if plausible.count < readings.count {
            trace("%{public}@ dropped %{public}d corrupt records dataNo>ceiling=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, kind, readings.count - plausible.count, ceiling)
        }
        noteCeilingOutcome(offered: readings.count, kept: plausible.count, ceiling: ceiling)
        if live && !plausible.isEmpty { lastLiveFrameAtMs = receivedAtMs }
        if live, notification, let reading = plausible.last, reading.valid, reading.record.rawCurrent > 0 {
            lastLiveNotifyAtMs = receivedAtMs
        }

        var emitted: [(dataNo: Int, glucose: GlucoseData)] = []
        for (index, r) in plausible.enumerated() {
            if !r.valid {
                trace("%{public}@ record rejected dataNo=%{public}d runtime=%{public}d raw=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, kind, r.record.dataNo, r.record.runtimeSec, r.record.rawCurrent)
                continue
            }
            if materials.method.isEmpty {
                trace("no method — skipping emit dataNo=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, r.record.dataNo)
                continue
            }
            // WS-4: the plausibility guard is fed inside emitReading (every decoded
            // sample, including hard-rejected ones) and never gates forwarding.
            if let e = emitReading(r, live: live, receivedAtMs: receivedAtMs, batch: plausible, batchIndex: index) {
                emitted.append(e)
            }
        }
        let newestDataNo = records.map { OttaiParser.parseRecord($0).dataNo }.max() ?? -1
        trace("%{public}@ decoded records=%{public}d newestDataNo=%{public}d emitted=%{public}d activeMs=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, kind, records.count, newestDataNo, emitted.count, "\(effectiveActiveTimeMs())")

        if !emitted.isEmpty { deliverOrBuffer(emitted) }

        if live {
            let liveDataNo = lastDataNo
            let previousForHistory = previousDataNoForHistory(previousDataNo, liveDataNo)
            if !initialFlushDone && !initialHistoryRequested && liveDataNo > 0 {
                // First live reading after a start: ask only for what xDrip is missing.
                if let range = Self.startupBackfillRange(liveDataNo: liveDataNo, lastDataNo: previousForHistory, deliveredDataNo: deliveredDataNo) {
                    if requestHistoryRange("room-backfill", start: range.start, count: range.count) { initialHistoryRequested = true }
                } else {
                    initialHistoryRequested = true
                    trace("skip history reason=room-backfill previous=%{public}d delivered=%{public}d live=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, previousForHistory, deliveredDataNo, liveDataNo)
                }
            } else if previousForHistory < 0 || liveDataNo - previousForHistory - 1 > 0 {
                historyGapPending = true
                afterDelay(1.5) { [weak self] in self?.requestHistoryAfterLive(previousForHistory, liveDataNo) }
            }
        } else {
            if !continueHistoryAfterPayload(plausible) {
                // A long history burst can end a few minutes behind the clock. Read
                // live right after it, unless live is already fresh.
                if shouldReadLiveAfterHistory(receivedAtMs) {
                    afterDelay(1.0) { [weak self] in
                        guard let self = self, self.commandStatus < 4 else { return }
                        self.readLiveGlucose("post-history")
                        self.scheduleLivePoll()
                    }
                }
            }
        }
    }

    /// An ended sensor gives no live readings. We only take the last dataNo from
    /// the live buffer and fetch history up to it. No glucose is published.
    func handleEndedLiveBuffer(_ cipher: [UInt8]) {
        guard let payload = OttaiCrypto.decryptPayload(cipher, sessionKeyHex: sessionKeyHex) else { return }
        let latest = OttaiParser.frameRecords(payload, deviceVersion: materials.deviceVersion, learned: heldRecordSize())
            .map(OttaiParser.parseRecord).max { $0.dataNo < $1.dataNo }
        guard let latest = latest else {
            trace("ended live buffer has no records", log: log, category: ConstantsLog.categoryCGMOttai, type: .info)
            return
        }
        let previousDataNo = lastDataNo
        noteSeenDataNo(latest.dataNo)
        // Only a confirmed activation time may date this backfill. A guessed time
        // would give wrong dates.
        if streamStartTimeMs <= 0 && materials.activeTimeMs > 0 {
            _ = seedStreamTimeAnchor(latest.dataNo, materials.activeTimeMs + Int64(latest.runtimeSec) * 1000, "ended-live")
        }
        trace("ended live buffer indexed dataNo=%{public}d; glucose suppressed", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, latest.dataNo)
        afterDelay(4.5) { [weak self] in
            guard let self = self, self.commandStatus >= 4, self.phase == .streaming, !self.sessionKeyHex.isEmpty else { return }
            guard !self.initialHistoryRequested else { return }
            // Include the last record itself: an ended sensor sends no live reading that would bring it.
            guard let range = Self.startupBackfillRange(liveDataNo: self.lastDataNo + 1, lastDataNo: previousDataNo, deliveredDataNo: self.deliveredDataNo) else {
                self.initialHistoryRequested = true
                trace("skip history reason=ended-backfill previous=%{public}d delivered=%{public}d last=%{public}d", log: self.log, category: ConstantsLog.categoryCGMOttai, type: .info, previousDataNo, self.deliveredDataNo, self.lastDataNo)
                return
            }
            if self.requestHistoryRange("ended-backfill", start: range.start, count: range.count) { self.initialHistoryRequested = true }
        }
    }

    /// The learned layout to frame with, or nil while nothing has proved one.
    func heldRecordSize() -> Int? { learnedRecordSize > 0 ? learnedRecordSize : nil }

    /// Learn the record size from a packet that is big enough to prove it. If a packet
    /// would choose a different size, log it once, with the counts for both sizes, so the
    /// log shows why. Only once, so a strange sensor cannot fill the log.
    func learnRecordSize(_ payload: [UInt8]) {
        let decisive = learnedRecordSize == 0
            ? OttaiParser.decisiveRecordSize(payload, deviceVersion: materials.deviceVersion)
            : OttaiParser.contentRecordSize(payload)
        if let decisive = decisive {
            recordSizeDisagreementLogged = false
            if decisive != learnedRecordSize {
                let previous = learnedRecordSize
                learnedRecordSize = decisive
                OttaiRegistry.saveRecordSize(sensorId, decisive)
                trace("record size learned=%{public}d previous=%{public}d len=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, decisive, previous, payload.count)
            }
            return
        }
        guard learnedRecordSize > 0 else { return }
        let wouldChoose = OttaiParser.chooseRecordSize(payload, deviceVersion: materials.deviceVersion)
        if wouldChoose == learnedRecordSize {
            recordSizeDisagreementLogged = false
            return
        }
        if recordSizeDisagreementLogged { return }
        recordSizeDisagreementLogged = true
        let (nine, eight) = OttaiParser.recordSizeEvidence(payload)
        trace("record size held=%{public}d payloadWould=%{public}d nine=%{public}d eight=%{public}d len=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, learnedRecordSize, wouldChoose, nine, eight, payload.count)
    }

    // MARK: - one reading and all its checks (same order as the Kotlin)

    func emitReading(_ r: OttaiReading, live: Bool, receivedAtMs: Int64, batch: [OttaiReading], batchIndex: Int) -> (dataNo: Int, glucose: GlucoseData)? {
        let mmol = Float(r.adjustGlucose)
        let mgdl = Double(mmol) * Self.mgdlPerMmoll
        notePlausibilitySample(r, mmol: mmol)
        if let reason = OttaiOutputFilter.hardRejectReason(record: r.record, mmol: mmol) {
            return rejectReading(r, mmol: mmol, live: live, reason: "hard-\(reason)")
        }
        if mgdl <= 1 { return rejectReading(r, mmol: mmol, live: live, reason: "mgdl=\(mgdl)") }
        if let reason = recentRejectedSampleReason(r, mmol: mmol) {
            return rejectReading(r, mmol: mmol, live: live, reason: reason)
        }
        repairAheadLastDataNoIfNeeded(acceptedDataNo: r.record.dataNo, live: live)
        let advancesDataNo = r.record.dataNo > lastDataNo
        let sampleMs = resolveSampleTimeMs(r, live: live, receivedAtMs: receivedAtMs)
        if sampleMs <= 0 {
            trace("no active-time anchor — skipping emit dataNo=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, r.record.dataNo)
            return nil
        }
        if OttaiRegistry.loadApiBase() == OttaiConstants.apiBaseGlobal, warmupAnchorMs() <= 0 {
            return rejectReading(r, mmol: mmol, live: live, reason: "activation-time unknown")
        }
        if OttaiConstants.isWithinWarmup(activationStartMs: warmupAnchorMs(), sampleMs: sampleMs, preheatPeriodMs: materials.preheatPeriodMs) {
            return rejectReading(r, mmol: mmol, live: live, reason: "warmup")
        }
        if let reason = continuityRejectReason(r, mmol: mmol, sampleMs: sampleMs, live: live, batch: batch, batchIndex: batchIndex) {
            noteContinuityRejection(dataNo: r.record.dataNo, sampleMs: sampleMs)
            return rejectReading(r, mmol: mmol, live: live, reason: reason)
        }
        if live && acceptedLiveTimes[r.record.dataNo] == nil {
            // Only accepted, new counters can confirm the sensor start time.
            let monitorMs = r.monitorTimeMs
            let hintMs = monitorMs > 0 && monitorMs <= receivedAtMs && receivedAtMs - monitorMs <= Self.currentSampleFreshMs
                ? monitorMs : receivedAtMs
            offerConfirmedActiveTime(hintMs - Int64(r.record.dataNo) * Self.recordIntervalMs, dataNo: r.record.dataNo)
            if let corrected = arrivalCorrection.accept(anchor: streamStartTimeMs, counter: r.record.dataNo, received: receivedAtMs) {
                streamStartTimeMs = corrected
            }
            acceptedLiveTimes[r.record.dataNo] = sampleMs
            acceptedLiveOrder.append(r.record.dataNo)
            if acceptedLiveOrder.count > 64 {
                acceptedLiveTimes.removeValue(forKey: acceptedLiveOrder.removeFirst())
            }
        }
        let previousGlucoseAtMs = lastGlucoseAtMs
        let freshLiveSample = live && isFreshLiveSample(receivedAtMs: receivedAtMs, sampleMs: sampleMs)
        let newest = sampleMs >= previousGlucoseAtMs
        if newest && (!live || freshLiveSample) {
            lastGlucoseAtMs = sampleMs
        }
        rememberAcceptedReading(r, mmol: mmol, sampleMs: sampleMs)
        if advancesDataNo { noteSeenDataNo(r.record.dataNo) }
        trace("BG dataNo=%{public}d mmol=%{public}@ mgdl=%{public}@ raw=%{public}d T=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, r.record.dataNo, String(format: "%.2f", Double(mmol)), String(format: "%.0f", mgdl), r.record.rawCurrent, String(format: "%.1f", r.record.temperatureC))
        // Like the Kotlin: history is always kept. A live reading is kept only when
        // it is fresh and newer than the last one. An old record that comes from the
        // live characteristic is never shown as the current value.
        let shouldPersist = !live || (freshLiveSample && sampleMs > previousGlucoseAtMs)
        if !shouldPersist {
            trace("live sample not persisted (fresh=%{public}@ newer=%{public}@) dataNo=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, freshLiveSample.description, (sampleMs > previousGlucoseAtMs).description, r.record.dataNo)
            return nil
        }
        // xDrip only: the same reading also goes to the Syai cloud (if turned on)
        cloudUploader.enqueue(reading: r, mmol: Double(mmol), sampleMs: sampleMs, receivedAtMs: receivedAtMs, live: live)
        return (r.record.dataNo, GlucoseData(timeStamp: Date(timeIntervalSince1970: Double(sampleMs) / 1000.0), glucoseLevelRaw: mgdl))
    }

    /// WS-4: feeds the vendored 1:1 donor plausibility guard (OttaiPlausibilityGuard)
    /// with every decoded sample: unclamped mmol, raw current, dataNo as sequence.
    /// Same input set as the donor's ingest guard. Events are observability only
    /// (developer trace) — they never gate readings. The donor marks the sensor
    /// failed on `.broken`; that behavior is intentionally NOT adopted here.
    func notePlausibilitySample(_ r: OttaiReading, mmol: Float) {
        plausibilityGuardLock.lock()
        let event = plausibilityGuard.record(
            sequence: UInt16(truncatingIfNeeded: r.record.dataNo),
            current: Double(r.record.rawCurrent),
            glucoseMmolL: Double(mmol))
        plausibilityGuardLock.unlock()
        guard let event else { return }
        if event.level == .broken {
            trace("plausibility BROKEN: %{public}@ — dataNo=%{public}d mmol=%{public}0.2f current=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, event.reason.rawValue, r.record.dataNo, Double(mmol), r.record.rawCurrent)
        } else {
            trace("plausibility attention: %{public}@ — dataNo=%{public}d mmol=%{public}0.2f current=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .default, event.reason.rawValue, r.record.dataNo, Double(mmol), r.record.rawCurrent)
        }
    }

    /// WS-4: guard state exposed for diagnostics/UI. Never gates readings.
    var plausibilityAttentionActive: Bool {
        plausibilityGuardLock.lock()
        defer { plausibilityGuardLock.unlock() }
        return plausibilityGuard.attentionActive
    }

    func rejectReading(_ r: OttaiReading, mmol: Float, live: Bool, reason: String) -> (dataNo: Int, glucose: GlucoseData)? {
        rememberRejectedReading(r, mmol: mmol)
        trace("%{public}@ BG rejected reason=%{public}@ dataNo=%{public}d mmol=%{public}@ raw=%{public}d T=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, live ? "live" : "history", reason, r.record.dataNo, String(format: "%.2f", Double(mmol)), r.record.rawCurrent, String(format: "%.1f", r.record.temperatureC))
        return nil
    }

    func rememberRejectedReading(_ r: OttaiReading, mmol: Float) {
        let key = r.record.dataNo
        if recentlyRejectedSamples[key] == nil {
            recentlyRejectedOrder.append(key)
            if recentlyRejectedOrder.count > 64 {
                recentlyRejectedSamples.removeValue(forKey: recentlyRejectedOrder.removeFirst())
            }
        }
        recentlyRejectedSamples[key] = RejectedSample(rawCurrent: r.record.rawCurrent, mmol: mmol)
    }

    func recentRejectedSampleReason(_ r: OttaiReading, mmol: Float) -> String? {
        guard let rejected = recentlyRejectedSamples[r.record.dataNo] else { return nil }
        let sameRaw = rejected.rawCurrent == r.record.rawCurrent
        let sameValue = abs(rejected.mmol - mmol) < 0.05
        return (sameRaw || sameValue) ? "recent-rejected raw=\(rejected.rawCurrent) mmol=\(rejected.mmol)" : nil
    }

    func isFreshLiveSample(receivedAtMs: Int64, sampleMs: Int64) -> Bool {
        receivedAtMs > 0 && sampleMs > 0 &&
            abs(receivedAtMs - sampleMs) <= Self.currentSampleFreshMs + Self.currentSampleFloorGraceMs
    }

    func shouldReadLiveAfterHistory(_ receivedAtMs: Int64) -> Bool {
        if lastLiveFrameAtMs <= 0 { return true }
        let since = receivedAtMs - lastLiveFrameAtMs
        return since < 0 || since >= Self.recordIntervalMs
    }

    // MARK: - dataNo bookkeeping

    func noteSeenDataNo(_ dataNo: Int) {
        if dataNo <= lastDataNo { return }
        lastDataNo = dataNo
        OttaiRegistry.saveLastDataNo(sensorId, dataNo)
    }

    func isPersistedDataNoAheadOfLive(_ previousDataNo: Int, _ liveDataNo: Int) -> Bool {
        previousDataNo >= 0 && liveDataNo >= 0 && previousDataNo > liveDataNo + Self.maxReasonableDataNoAhead
    }

    func previousDataNoForHistory(_ previousDataNo: Int, _ liveDataNo: Int) -> Int {
        isPersistedDataNoAheadOfLive(previousDataNo, liveDataNo) ? -1 : previousDataNo
    }

    func repairAheadLastDataNoIfNeeded(acceptedDataNo: Int, live: Bool) {
        guard live, isPersistedDataNoAheadOfLive(lastDataNo, acceptedDataNo) else { return }
        trace("reset ahead lastDataNo previous=%{public}d acceptedLive=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, lastDataNo, acceptedDataNo)
        lastDataNo = acceptedDataNo - 1
        OttaiRegistry.saveLastDataNo(sensorId, lastDataNo)
        if deliveredDataNo > lastDataNo {
            deliveredDataNo = 0
            OttaiRegistry.saveDeliveredDataNo(sensorId, 0)
        }
    }

    /// The highest dataNo we accept. Only a real activation time (from the cloud
    /// or confirmed by two anchors) may set this limit.
    func dataNoCeiling(live: Bool) -> Int {
        if ceilingDistrusted { return Int.max }
        let start = materials.activeTimeMs
        let now = nowMs()
        if start > 0 && start < now {
            let elapsed = Int(min((now - start) / Self.recordIntervalMs, Int64(Int.max / 2)))
            return elapsed + Self.maxReasonableDataNoAhead
        }
        if live { return Int.max }
        return lastDataNo > 0 ? lastDataNo + Self.maxReasonableDataNoAhead : Int.max
    }

    func noteCeilingOutcome(offered: Int, kept: Int, ceiling: Int) {
        if offered <= 0 || ceiling == Int.max { return }
        if kept > 0 { consecutiveCeilingFullDrops = 0; return }
        consecutiveCeilingFullDrops += 1
        if !ceilingDistrusted && consecutiveCeilingFullDrops >= Self.maxConsecutiveCeilingFullDrops {
            ceilingDistrusted = true
            trace("dataNo ceiling=%{public}d rejected %{public}d payloads in a row — distrusting it for this session", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, ceiling, consecutiveCeilingFullDrops)
        }
    }

    // MARK: - continuity check (spike filter)

    func rememberAcceptedReading(_ r: OttaiReading, mmol: Float, sampleMs: Int64) {
        recentlyRejectedSamples.removeValue(forKey: r.record.dataNo)
        noteContinuityEvaluated(dataNo: r.record.dataNo, sampleMs: sampleMs)
        // The baseline only moves forward. An old history record must not replace
        // a newer baseline.
        if lastAcceptedDataNo >= 0 && r.record.dataNo < lastAcceptedDataNo { return }
        lastAcceptedDataNo = r.record.dataNo
        lastAcceptedSampleMs = sampleMs
        lastAcceptedMmol = mmol
        lastAcceptedRawCurrent = r.record.rawCurrent
        consecutiveContinuityRejects = 0
        OttaiRegistry.saveContinuityBaseline(sensorId, dataNo: r.record.dataNo, sampleMs: sampleMs, mmol: mmol, rawCurrent: r.record.rawCurrent)
    }

    func noteContinuityRejection(dataNo: Int, sampleMs: Int64) {
        consecutiveContinuityRejects += 1
        noteContinuityEvaluated(dataNo: dataNo, sampleMs: sampleMs)
    }

    func noteContinuityEvaluated(dataNo: Int, sampleMs: Int64) {
        if dataNo < lastEvaluatedDataNo { return }
        lastEvaluatedDataNo = dataNo
        lastEvaluatedSampleMs = sampleMs
    }

    func isAdjacentSample(previousDataNo: Int, previousSampleMs: Int64, dataNo: Int, sampleMs: Int64) -> Bool {
        if previousDataNo < 0 { return false }
        if (1 ... 2).contains(dataNo - previousDataNo) { return true }
        if previousSampleMs <= 0 || sampleMs <= previousSampleMs { return false }
        return (1 ... (2 * Self.recordIntervalMs + 15_000)).contains(sampleMs - previousSampleMs)
    }

    func isAdjacentToLastEvaluated(dataNo: Int, sampleMs: Int64) -> Bool {
        isAdjacentSample(previousDataNo: lastEvaluatedDataNo, previousSampleMs: lastEvaluatedSampleMs, dataNo: dataNo, sampleMs: sampleMs)
    }

    func isImmediatelyBeforeLastAccepted(dataNo: Int, sampleMs: Int64) -> Bool {
        let nextDataNo = lastAcceptedDataNo
        if nextDataNo < 0 { return false }
        if (1 ... 2).contains(nextDataNo - dataNo) { return true }
        let nextMs = lastAcceptedSampleMs
        if nextMs <= 0 || sampleMs >= nextMs { return false }
        return (1 ... (2 * Self.recordIntervalMs + 15_000)).contains(nextMs - sampleMs)
    }

    func continuityRejectReason(_ r: OttaiReading, mmol: Float, sampleMs: Int64, live: Bool, batch: [OttaiReading], batchIndex: Int) -> String? {
        // After a few rejections in a row, give up and take the next sample as the
        // new baseline (the sensor may really have jumped, e.g. an electrode restart).
        if consecutiveContinuityRejects >= Self.maxConsecutiveContinuityRejects {
            trace("continuity gate yielding after %{public}d consecutive rejections; re-baselining on dataNo=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, consecutiveContinuityRejects, r.record.dataNo)
            return nil
        }
        if isAdjacentToLastEvaluated(dataNo: r.record.dataNo, sampleMs: sampleMs),
           OttaiOutputFilter.isOneMinuteRawExcursion(candidateMmol: mmol, candidateRaw: r.record.rawCurrent, baselineMmol: lastAcceptedMmol, baselineRaw: lastAcceptedRawCurrent) {
            return "continuity-prev dataNo=\(lastAcceptedDataNo) mmol=\(lastAcceptedMmol) raw=\(lastAcceptedRawCurrent)"
        }
        if !live,
           isImmediatelyBeforeLastAccepted(dataNo: r.record.dataNo, sampleMs: sampleMs),
           OttaiOutputFilter.isOneMinuteRawExcursion(candidateMmol: mmol, candidateRaw: r.record.rawCurrent, baselineMmol: lastAcceptedMmol, baselineRaw: lastAcceptedRawCurrent) {
            return "continuity-next dataNo=\(lastAcceptedDataNo) mmol=\(lastAcceptedMmol) raw=\(lastAcceptedRawCurrent)"
        }
        if !live, let reason = historyIsolatedSpikeReason(batch, batchIndex, r, mmol) { return reason }
        return nil
    }

    struct NeighborSample { let dataNo: Int; let mmol: Float; let rawCurrent: Int }

    func historyIsolatedSpikeReason(_ batch: [OttaiReading], _ batchIndex: Int, _ candidate: OttaiReading, _ candidateMmol: Float) -> String? {
        let previous = neighborSample(batch, start: batchIndex - 1, step: -1)
        let next = neighborSample(batch, start: batchIndex + 1, step: 1)
        let previousAdjacent = previous.map { (1 ... 2).contains(candidate.record.dataNo - $0.dataNo) } ?? false
        let nextAdjacent = next.map { (1 ... 2).contains($0.dataNo - candidate.record.dataNo) } ?? false
        if previousAdjacent, nextAdjacent, let p = previous, let n = next {
            let neighborsAgree = abs(p.mmol - n.mmol) < OttaiOutputFilter.singleSampleDeltaMmol
            if neighborsAgree,
               OttaiOutputFilter.isOneMinuteRawExcursion(candidateMmol: candidateMmol, candidateRaw: candidate.record.rawCurrent, baselineMmol: p.mmol, baselineRaw: p.rawCurrent),
               OttaiOutputFilter.isOneMinuteRawExcursion(candidateMmol: candidateMmol, candidateRaw: candidate.record.rawCurrent, baselineMmol: n.mmol, baselineRaw: n.rawCurrent) {
                return "history-isolated prev=\(p.dataNo) next=\(n.dataNo)"
            }
        }
        if !previousAdjacent, nextAdjacent, candidate.record.dataNo <= 5, let n = next,
           OttaiOutputFilter.isOneMinuteRawExcursion(candidateMmol: candidateMmol, candidateRaw: candidate.record.rawCurrent, baselineMmol: n.mmol, baselineRaw: n.rawCurrent) {
            return "history-start next=\(n.dataNo)"
        }
        return nil
    }

    func neighborSample(_ batch: [OttaiReading], start: Int, step: Int) -> NeighborSample? {
        var index = start
        while batch.indices.contains(index) {
            let reading = batch[index]
            if reading.valid {
                let mmol = Float(reading.adjustGlucose)
                if OttaiOutputFilter.hardRejectReason(record: reading.record, mmol: mmol) == nil {
                    return NeighborSample(dataNo: reading.record.dataNo, mmol: mmol, rawCurrent: reading.record.rawCurrent)
                }
            }
            index += step
        }
        return nil
    }

    // MARK: - cgm-info packets

    func handleCgmInfo(_ value: [UInt8]) {
        let head = value.prefix(2).map { String(format: "%02x", $0) }.joined()
        trace("cgm-info len=%{public}d head=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, value.count, head)
        // Note: the 0x0477 packet is NOT glucose. Nothing is published from cgm-info.
        guard value.count >= 4, value[0] == 0x07, value[1] == 0x77 else { return }
        let seconds = Int(value[2]) | (Int(value[3]) << 8)
        guard seconds >= 5, seconds <= 3600 else { return }
        let next = min(Int64(seconds) * 1000, Self.maxLivePollIntervalMs)
        if next == livePollIntervalMs { return }
        livePollIntervalMs = next
        trace("live poll interval=%{public}ds from cgm-info raw=%{public}ds", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, Int(next / 1000), seconds)
        if phase == .streaming, !sessionKeyHex.isEmpty { scheduleLivePoll() }
    }

    func handleMaxActiveRead(_ value: [UInt8]) {
        guard let owner = lifetimeReadOwner else { return }
        lifetimeReadOwner = nil
        let duration = OttaiLifetimeTransaction.decode(value, sessionKeyHex: sessionKeyHex)
        if var transaction = lifetimeTransaction {
            guard owner == transaction.id, lifetimeContextIsCurrent() else {
                failLifetimeOperation("The lifetime reply belongs to another operation or session."); return
            }
            let effect = transaction.duration(duration)
            lifetimeTransaction = transaction
            runLifetimeEffect(effect)
        } else if owner == "display", let duration {
            adoptActivatedMaxActive(duration, evidence: .sensorReadback)
        }
    }

    func readLifetimeForDisplay() {
        guard lifetimeTransaction == nil, lifetimeReadOwner == nil, !lifetimeReadsBlocked,
              !sessionKeyHex.isEmpty, actStep == .none || actStep == .done else { return }
        lifetimeReadOwner = "display"
        readChar(OttaiConstants.charMaxActiveTime)
        afterDelay(10) { [weak self] in
            guard let self, self.lifetimeReadOwner == "display" else { return }
            self.lifetimeReadOwner = nil
            self.lifetimeReadsBlocked = true
        }
    }

    /// Explicit user action only. A remaining durable intent is reconciled using reads;
    /// reconnect, restart and app upgrade never submit a second write.
    func extendActiveSensorLifetime() {
        workQueue.async { [weak self] in self?.beginActiveLifetimeOperation() }
    }

    func beginActiveLifetimeOperation() {
        guard lifetimeTransaction == nil, lifetimeReadOwner == nil, !lifetimeReadsBlocked,
              !commandReadOutstanding, actStep == .none || actStep == .done,
              !pendingActivation, !activationRequested, !serverActivating,
              phase == .streaming, !sessionKeyHex.isEmpty, authKeys != nil else {
            OttaiRegistry.saveLifetimeStatus(sensorId, "Lifetime is busy or the connection is not ready. Reconnect and retry."); return
        }
        #if DEBUG
        let account = lifetimeTestContext ? (lifetimeAccount ?? OttaiRegistry.accountContext()) : OttaiRegistry.accountContext()
        #else
        let account = OttaiRegistry.accountContext()
        #endif
        #if DEBUG
        let sessionAvailable = lifetimeTestContext || OttaiCloudClient.isSignedIn
        #else
        let sessionAvailable = OttaiCloudClient.isSignedIn
        #endif
        guard sessionAvailable, let bluetoothID = deviceAddress, UUID(uuidString: bluetoothID) != nil else {
            OttaiRegistry.saveLifetimeStatus(sensorId, "Sign in and connect to this sensor before changing its lifetime."); return
        }
        let pending = OttaiRegistry.loadLifetimeIntent(sensorId)
        guard !OttaiRegistry.hasLifetimeIntent(sensorId) || pending != nil else {
            OttaiRegistry.saveLifetimeStatus(sensorId, "The saved lifetime request is unreadable. No new write was sent."); return
        }
        if let pending, !pending.matches(sensorID: sensorId, bluetoothID: bluetoothID, account: account) {
            OttaiRegistry.saveLifetimeStatus(sensorId, "An unresolved lifetime request belongs to another account or Bluetooth sensor. Restore that connection and read its result first."); return
        }
        lifetimeAccount = account
        lifetimeBluetoothID = bluetoothID
        lifetimeConnectionID = connectionID
        let transaction = OttaiLifetimeTransaction(mode: pending == nil ? .extendActive : .reconcile)
        lifetimeTransaction = transaction
        OttaiRegistry.saveLifetimeStatus(sensorId, pending == nil ? "Checking the active sensor before requesting 30 days total…" : "Reading the previous request result; no lifetime write will be sent…")
        runLifetimeEffect(transaction.firstEffect)
    }

    func beginActivationLifetime(_ targetMs: Int64) {
        guard lifetimeTransaction == nil, lifetimeReadOwner == nil, !lifetimeReadsBlocked,
              activationContextIsCurrent(), !sessionKeyHex.isEmpty else {
            failActivation("The lifetime read-back is busy or unavailable. Reconnect before starting the sensor."); return
        }
        lifetimeAccount = activationAccount
        lifetimeBluetoothID = deviceAddress ?? ""
        lifetimeConnectionID = connectionID
        let transaction = OttaiLifetimeTransaction(mode: .activation, targetMs: targetMs)
        lifetimeTransaction = transaction
        runLifetimeEffect(transaction.firstEffect)
    }

    func lifetimeContextIsCurrent() -> Bool {
        #if DEBUG
        if lifetimeTestContext {
            return !released && lifetimeConnectionID == connectionID && lifetimeBluetoothID == deviceAddress
                && !sessionKeyHex.isEmpty && (lifetimeTransaction?.mode != .activation || activationContextIsCurrent())
        }
        #endif
        guard !released, let account = lifetimeAccount, OttaiRegistry.isCurrent(account),
              lifetimeBluetoothID == deviceAddress, lifetimeConnectionID == connectionID,
              !sessionKeyHex.isEmpty, connectedPeripheral?.state == .connected else { return false }
        if lifetimeTransaction?.mode == .activation { return activationContextIsCurrent() }
        return true
    }

    func runLifetimeEffect(_ effect: OttaiLifetimeTransaction.Effect) {
        guard let transaction = lifetimeTransaction else { return }
        switch effect {
        case .none: return
        case .failed(let message):
            failLifetimeOperation(message); return
        case .activationVerified(let duration):
            guard lifetimeContextIsCurrent() else { failLifetimeOperation("The activation session changed during read-back."); return }
            lifetimeTransaction = nil
            adoptActivatedMaxActive(duration, evidence: .sensorReadback)
            if actStep == .globalM8 {
                globalActivationWriteIndex += 1
                writeGlobalActivationStep()
            } else { advanceActivation() }
            return
        case .activeVerified(let duration, let wrote):
            guard lifetimeContextIsCurrent() else { failLifetimeOperation("The active sensor session changed during read-back."); return }
            lifetimeTransaction = nil
            adoptActivatedMaxActive(duration, evidence: .sensorReadback)
            OttaiRegistry.clearLifetimeIntent(sensorId)
            let days = duration / 86_400_000
            OttaiRegistry.saveLifetimeStatus(sensorId, "Lifetime parameter read from the active sensor: \(days) days total from its original start. \(wrote ? "Requested parameter confirmed." : "Read-only check completed.") Actual operation beyond the original expiry is unverified.")
            return
        case .readStatus:
            guard lifetimeContextIsCurrent(), charIsReadable(OttaiConstants.charCommand) else {
                failLifetimeOperation("The sensor status cannot be read on this connection."); return
            }
            readChar(OttaiConstants.charCommand)
        case .readDuration:
            guard lifetimeContextIsCurrent(), lifetimeReadOwner == nil, charIsReadable(OttaiConstants.charMaxActiveTime) else {
                failLifetimeOperation("The lifetime characteristic cannot be read. No activation was sent."); return
            }
            lifetimeReadOwner = transaction.id
            readChar(OttaiConstants.charMaxActiveTime)
        case .persistAndWrite:
            guard lifetimeContextIsCurrent(), (transaction.mode == .activation || commandStatus == 3),
                  charIsReadable(OttaiConstants.charMaxActiveTime),
                  charIsWritable(OttaiConstants.charMaxActiveTime),
                  let encrypted = OttaiCrypto.encryptPayload(longToBytesLE(transaction.targetMs / 1000), sessionKeyHex: sessionKeyHex) else {
                failLifetimeOperation("The lifetime characteristic or authenticated encryption is unavailable. No activation was sent."); return
            }
            if transaction.mode == .extendActive {
                let originalStart = effectiveActiveTimeMs()
                guard originalStart <= 0 || nowMs() - originalStart < transaction.targetMs else {
                    failLifetimeOperation("This sensor has already reached 30 days from its original start. No lifetime write was sent."); return
                }
                guard let account = lifetimeAccount else { failLifetimeOperation("The account changed."); return }
                let intent = OttaiLifetimeIntent(sensorID: sensorId, bluetoothID: lifetimeBluetoothID,
                    apiBase: account.apiBase, userID: account.userId, targetMs: transaction.targetMs, requestedAtMs: nowMs())
                guard OttaiRegistry.saveLifetimeIntent(intent) else { failLifetimeOperation("Could not save the lifetime request. No write was sent."); return }
            }
            lifetimeTransaction?.writeIssued()
            guard writeChar(OttaiConstants.charMaxActiveTime, encrypted) else {
                failLifetimeOperation("The lifetime write could not be submitted. Reconnect and read its result."); return
            }
        }
        armLifetimeTimeout()
    }

    func armLifetimeTimeout() {
        guard let transaction = lifetimeTransaction else { return }
        let id = transaction.id, stage = transaction.stage
        afterDelay(10) { [weak self] in
            guard let self, self.lifetimeTransaction?.id == id, self.lifetimeTransaction?.stage == stage else { return }
            self.failLifetimeOperation("The lifetime operation timed out. Reconnect and read its result; no activation was sent.")
        }
    }

    func failLifetimeOperation(_ message: String) {
        let activation = lifetimeTransaction?.mode == .activation
        lifetimeTransaction = nil
        lifetimeReadOwner = nil
        // Late ATT replies in this connection must not satisfy another operation.
        lifetimeReadsBlocked = true
        OttaiRegistry.saveLifetimeStatus(sensorId, message)
        if activation { failActivation(message) }
    }

    func interruptLifetimeOperation() {
        guard lifetimeTransaction != nil else { return }
        failLifetimeOperation("The connection ended before lifetime verification. Reconnect and read the result; no request will be replayed automatically.")
    }

    func charIsReadable(_ uuid: String) -> Bool {
        #if DEBUG
        if let availability = lifetimeTestReadable { return availability(uuid) }
        if lifetimeTestRead != nil { return true }
        #endif
        return char(uuid)?.properties.contains(.read) == true
    }

    func charIsWritable(_ uuid: String) -> Bool {
        #if DEBUG
        if lifetimeTestWrite != nil { return true }
        #endif
        return char(uuid)?.properties.contains(.write) == true
    }

    func isCurrentCallback(_ peripheral: CBPeripheral, _ characteristic: CBCharacteristic) -> Bool {
        !released && peripheral.state == .connected && connectedPeripheral === peripheral
            && char(characteristic.uuid.full128) === characteristic
    }

    // MARK: - live poll

    func scheduleLivePoll() {
        livePollTimer?.cancel()
        guard phase == .streaming, !sessionKeyHex.isEmpty else { return }
        let delayMs = min(max(livePollIntervalMs, 5_000), 3_600_000)
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + .milliseconds(Int(delayMs)))
        timer.setEventHandler { [weak self] in self?.livePollFired() }
        timer.resume()
        livePollTimer = timer
    }

    func livePollFired() {
        guard phase == .streaming, !sessionKeyHex.isEmpty, commandStatus < 4 else { return }
        // Wait while notifications keep coming on time.
        let sinceNotifyMs = nowMs() - lastLiveNotifyAtMs
        if lastLiveNotifyAtMs > 0 && sinceNotifyMs < livePollIntervalMs {
            scheduleLivePoll()
            return
        }
        readLiveGlucose("poll")
        scheduleLivePoll()
    }

    // MARK: - history requests, block chain and watchdog

    /// What to ask the sensor for right after a start. `liveDataNo` is the record that
    /// just came in (the range ends before it). `lastDataNo` is the last record we saw
    /// before it (0 or less = nothing known). `deliveredDataNo` is the saved mark of what
    /// xDrip already has. Nil when nothing is missing. The Kotlin uses previousDataNo the
    /// same way; the delivered mark also covers readings that were still in the start
    /// buffer when the app died. A sensor we know nothing about gets the last 24 h. That
    /// is also the most one start ever asks for.
    static func startupBackfillRange(liveDataNo: Int, lastDataNo: Int, deliveredDataNo: Int) -> (start: Int, count: Int)? {
        guard liveDataNo > 0 else { return nil }
        let oldest = max(0, liveDataNo - initialBackfillRecords)
        guard lastDataNo > 0 else { return (oldest, liveDataNo - oldest) }
        var basis = lastDataNo
        if deliveredDataNo > 0 && deliveredDataNo < basis { basis = deliveredDataNo }
        let start = max(basis + 1, oldest)
        let count = liveDataNo - start
        return count > 0 ? (start, count) : nil
    }

    @discardableResult
    func requestRecentHistory(_ reason: String) -> Bool {
        let endExclusive = lastDataNo
        guard endExclusive > 0 else { return false }
        let start = max(0, endExclusive - Self.recentHistoryRecords)
        return requestHistoryRange(reason, start: start, count: endExclusive - start)
    }

    func requestHistoryAfterLive(_ previousDataNo: Int, _ liveDataNo: Int) {
        historyGapPending = false
        guard liveDataNo > 0 else { return }
        let missingBeforeLive = liveDataNo - previousDataNo - 1
        if previousDataNo >= 0 && missingBeforeLive <= 0 { return }
        let count = previousDataNo < 0 ? liveDataNo : missingBeforeLive
        guard count > 0, count <= 0xFFFF else { return }
        let start = previousDataNo < 0 ? 0 : previousDataNo + 1
        _ = requestHistoryRange("post-live", start: start, count: count)
    }

    @discardableResult
    func requestHistoryRange(_ reason: String, start: Int, count: Int) -> Bool {
        if start < 0 || count <= 0 || count > 0xFFFF { return false }
        let bypassCooldown = reason == "manual" || reason == "room-backfill" || reason == "initial" || reason == "ended-backfill"
        if !bypassCooldown && nowMs() - lastHistoryRequestAtMs < Self.historyRequestCooldownMs { return false }
        clearPendingHistoryRange()
        let requestCount = min(count, Self.historyRequestChunkRecords)
        let issued = issueHistoryRequest(reason, start: start, count: requestCount)
        if issued && requestCount < count {
            pendingHistoryReason = reason
            pendingHistoryNextStart = start + requestCount
            pendingHistoryEndExclusive = start + count
            trace("history chunked reason=%{public}@ start=%{public}d count=%{public}d first=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, reason, start, count, requestCount)
        }
        return issued
    }

    func issueHistoryRequest(_ reason: String, start: Int, count: Int) -> Bool {
        guard phase == .streaming, !sessionKeyHex.isEmpty, start >= 0, count > 0 else { return false }
        let payload = shortLE(start) + shortLE(count)
        guard writeChar(OttaiConstants.charHistoryRequest, payload) else { return false }
        lastHistoryRequestAtMs = nowMs()
        if start != activeHistoryStart || start + count != activeHistoryEndExclusive { historyChunkBestDataNo = -1 }
        activeHistoryStart = start
        activeHistoryEndExclusive = start + count
        armHistoryWatchdog()
        trace("request history reason=%{public}@ start=%{public}d count=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, reason, start, count)
        return true
    }

    func requestPendingHistoryChunk() {
        guard let reason = pendingHistoryReason else { return }
        let start = pendingHistoryNextStart
        let endExclusive = pendingHistoryEndExclusive
        let remaining = endExclusive - start
        if remaining <= 0 { clearPendingHistoryRange(); return }
        let count = min(remaining, Self.historyRequestChunkRecords)
        guard issueHistoryRequest("\(reason)-chunk", start: start, count: count) else {
            clearPendingHistoryRange()
            return
        }
        pendingHistoryNextStart = start + count
        if pendingHistoryNextStart >= endExclusive {
            pendingHistoryReason = nil
            pendingHistoryNextStart = 0
            pendingHistoryEndExclusive = 0
        }
    }

    /// Returns true while the chain is still running.
    func continueHistoryAfterPayload(_ readings: [OttaiReading]) -> Bool {
        let activeEnd = activeHistoryEndExclusive
        if activeEnd <= 0 { return pendingHistoryReason != nil }
        guard let maxDataNo = readings.map({ $0.record.dataNo }).max() else { return false }
        if maxDataNo > historyChunkBestDataNo { historyRetryCount = 0; historyChunkBestDataNo = maxDataNo }
        if maxDataNo + 1 < activeEnd {
            armHistoryWatchdog() // only part of the block came
            return true
        }
        cancelHistoryWatchdog()
        activeHistoryEndExclusive = -1
        activeHistoryStart = -1
        if pendingHistoryReason == nil { return false }
        scheduleNextChunk()
        trace("history chunk complete through=%{public}d next=%{public}d end=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, maxDataNo, pendingHistoryNextStart, pendingHistoryEndExclusive)
        return true
    }

    func advanceHistoryChunkChain() {
        activeHistoryEndExclusive = -1
        activeHistoryStart = -1
        if pendingHistoryReason == nil { return }
        scheduleNextChunk()
    }

    func scheduleNextChunk() {
        historyChunkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.requestPendingHistoryChunk() }
        historyChunkWork = work
        workQueue.asyncAfter(deadline: .now() + Self.historyChunkDelay, execute: work)
    }

    func armHistoryWatchdog() {
        historyWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkHistoryWatchdog() }
        historyWatchdog = work
        workQueue.asyncAfter(deadline: .now() + Self.historyPageTimeout, execute: work)
    }

    func cancelHistoryWatchdog() {
        historyWatchdog?.cancel()
        historyWatchdog = nil
    }

    func checkHistoryWatchdog() {
        guard phase == .streaming, !sessionKeyHex.isEmpty else { return }
        let end = activeHistoryEndExclusive
        let start = activeHistoryStart
        if end <= 0 { return }
        if start < 0 || end <= start { historyRetryCount = 0; advanceHistoryChunkChain(); return }
        if historyRetryCount < Self.historyMaxRetries {
            historyRetryCount += 1
            trace("history page watchdog: no progress for chunk [%{public}d,%{public}d) — retry %{public}d/%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, start, end, historyRetryCount, Self.historyMaxRetries)
            if !issueHistoryRequest("watchdog-retry", start: start, count: end - start) { advanceHistoryChunkChain() }
        } else {
            trace("history page watchdog: chunk [%{public}d,%{public}d) failed after retries — skipping", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, start, end)
            historyRetryCount = 0
            advanceHistoryChunkChain()
        }
    }

    func clearPendingHistoryRange() {
        historyChunkWork?.cancel(); historyChunkWork = nil
        cancelHistoryWatchdog()
        historyRetryCount = 0
        historyChunkBestDataNo = -1
        pendingHistoryReason = nil
        pendingHistoryNextStart = 0
        pendingHistoryEndExclusive = 0
        activeHistoryEndExclusive = -1
        activeHistoryStart = -1
    }

}

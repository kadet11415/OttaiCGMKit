//
//  CGMOttaiTransmitter+Delivery.swift
//  OttaiCGMKit

//  Split from CGMOttaiTransmitter.swift (point 6): sample-time anchoring and giving readings to xDrip.
//  Pure code move - no logic changes. Member access relaxed from
//  private to module-internal so extensions in separate files work.

import CoreBluetooth
import Foundation
import os

extension CGMOttaiTransmitter {
    // MARK: - sample times

    func effectiveActiveTimeMs() -> Int64 {
        if materials.activeTimeMs > 0 { return materials.activeTimeMs }
        if streamStartTimeMs > 0 { return streamStartTimeMs }
        return provisionalActiveTimeMs > 0 ? provisionalActiveTimeMs : 0
    }

    /// The start time the warmup check may trust: the cloud time, or else the
    /// moment we sent the activation command. Never a guessed time.
    func warmupAnchorMs() -> Int64 {
        materials.activeTimeMs > 0 ? materials.activeTimeMs : (activationCommandSentAtMs > 0 ? activationCommandSentAtMs : 0)
    }

    func resolveSampleTimeMs(_ r: OttaiReading, live: Bool, receivedAtMs: Int64) -> Int64 {
        if live, let accepted = acceptedLiveTimes[r.record.dataNo] { return accepted }
        if streamStartTimeMs > 0 && (streamStartReliable || !live) {
            let anchored = streamStartTimeMs + Int64(r.record.dataNo) * Self.recordIntervalMs
            return live && receivedAtMs > 0 ? min(anchored, receivedAtMs) : anchored
        }
        if live && receivedAtMs > 0 && r.record.dataNo >= 0 {
            let monitorMs = r.monitorTimeMs
            if monitorMs > 0 && monitorMs <= receivedAtMs && receivedAtMs - monitorMs <= Self.currentSampleFreshMs {
                return seedStreamTimeAnchor(r.record.dataNo, monitorMs, "monitor-live", reliable: true, receivedAtMs: receivedAtMs)
            }
            if monitorMs > 0 {
                trace("ignore stale live monitor timestamp dataNo=%{public}d delta=%{public}ds", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, r.record.dataNo, Int(abs(receivedAtMs - monitorMs) / 1000))
            }
            return seedStreamTimeAnchor(r.record.dataNo, receivedAtMs, "live", reliable: true, receivedAtMs: receivedAtMs)
        }
        if r.monitorTimeMs > 0 {
            return seedStreamTimeAnchor(r.record.dataNo, r.monitorTimeMs, "monitor")
        }
        let activeMs = effectiveActiveTimeMs()
        if activeMs > 0 {
            return seedStreamTimeAnchor(r.record.dataNo, activeMs + Int64(r.record.runtimeSec) * 1000, "active")
        }
        return r.monitorTimeMs
    }

    func seedStreamTimeAnchor(_ dataNo: Int, _ sampleHintMs: Int64, _ reason: String, reliable: Bool = false, receivedAtMs: Int64 = 0) -> Int64 {
        if dataNo < 0 || sampleHintMs <= 0 { return sampleHintMs }
        let sampleMs = sampleHintMs
        let start = sampleMs - Int64(dataNo) * Self.recordIntervalMs
        if start > 0 {
            let old = streamStartTimeMs
            // A time from the real clock is never replaced by a guessed time.
            if old > 0 && streamStartReliable && !reliable {
                return old + Int64(dataNo) * Self.recordIntervalMs
            }
            streamStartTimeMs = start
            streamStartReliable = reliable
            arrivalCorrection.seed(start: start, arrivalStart: reliable && receivedAtMs > 0 ? receivedAtMs - Int64(dataNo) * Self.recordIntervalMs : 0)
            if old == 0 || abs(old - start) > Self.recordIntervalMs {
                trace("stream time anchor dataNo=%{public}d start=%{public}@ source=%{public}@ reliable=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, dataNo, "\(start / 1000)", reason, reliable.description)
            }
        }
        return sampleMs
    }

    /// Two start times, found on their own, must agree before we save the
    /// activation time. A broken dataNo gives a time far away; a real pair is
    /// within a minute or two.
    func offerConfirmedActiveTime(_ startMs: Int64, dataNo: Int) {
        if startMs <= 0 || materials.activeTimeMs > 0 { return }
        let now = nowMs()
        if startMs > now || now - startMs > OttaiConstants.extendedLifetimeMs {
            trace("implausible activation start=%{public}@ ignored", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, "\(startMs / 1000)")
            return
        }
        let pending = pendingConfirmedStartMs
        if pending <= 0 {
            pendingConfirmedStartMs = startMs
            pendingConfirmedDataNo = dataNo
            trace("activation start candidate=%{public}@ awaiting corroboration", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, "\(startMs / 1000)")
            return
        }
        guard pendingConfirmedDataNo != dataNo else { return }
        if abs(pending - startMs) <= Self.confirmedStartAgreementMs {
            materials.activeTimeMs = startMs
            provisionalActiveTimeMs = 0
            OttaiRegistry.saveActiveTimeMs(sensorId, startMs)
            OttaiRegistry.saveProvisionalActiveTime(sensorId, 0)
            trace("confirmed activeTime=%{public}@ persisted from live anchor", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, "\(startMs / 1000)")
            reportSensorSessionIfNeeded()
            return
        }
        trace("activation start candidates disagree: %{public}@ vs %{public}@; re-arming corroboration", log: log, category: ConstantsLog.categoryCGMOttai, type: .error, "\(pending / 1000)", "\(startMs / 1000)")
        pendingConfirmedStartMs = startMs
        pendingConfirmedDataNo = dataNo
    }

    func setProvisionalActiveTime(_ activeTimeMs: Int64, _ reason: String) {
        if activeTimeMs <= 0 || materials.activeTimeMs > 0 { return }
        // The guessed time may only move to an earlier moment.
        if provisionalActiveTimeMs > 0 && activeTimeMs >= provisionalActiveTimeMs { return }
        provisionalActiveTimeMs = activeTimeMs
        OttaiRegistry.saveProvisionalActiveTime(sensorId, activeTimeMs)
        trace("provisional activeTime set source=%{public}@", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, reason)
    }

    /// The delegate reconstructs the start from the newest measurement, not delivery time.
    /// A delayed/backfilled batch must retain the original session and warm-up boundary.
    static func sensorAge(for readings: [GlucoseData], activeTimeMs: Int64) -> TimeInterval? {
        guard activeTimeMs > 0, !readings.isEmpty,
              readings.allSatisfy({ $0.timeStamp.timeIntervalSince1970.isFinite }),
              let latest = readings.map(\.timeStamp).max() else { return nil }
        let age = latest.timeIntervalSince1970 - Double(activeTimeMs) / 1000.0
        return age.isFinite && age >= 0 ? age : nil
    }

    /// xDrip only: tell xDrip when this sensor started, so the home screen shows the
    /// warm-up countdown and the sensor age. Without this, the session is only created
    /// when the first reading is processed — and during the warm-up no reading is
    /// processed, so the screen said "waiting for data" with no countdown.
    /// Reports each start once. Does nothing when xDrip already has a session within
    /// 10 minutes of ours (a report stops and starts the xDrip sensor session).
    func reportSensorSessionIfNeeded() {
        let startMs = effectiveActiveTimeMs()
        guard startMs > 0, startMs != lastReportedSensorStartMs, let token = delivery.token() else { return }
        lastReportedSensorStartMs = startMs
        if let existing = UserDefaults.standard.activeSensorStartDate,
           abs(existing.timeIntervalSince1970 - Double(startMs) / 1000.0) < 10 * 60 {
            return
        }
        trace("reporting sensor session start=%{public}@ to xDrip", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, "\(startMs / 1000)")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.delivery.allows(token) else { return }
            self.cgmTransmitterDelegate?.newSensorDetected(sensorStartDate: Date(timeIntervalSince1970: Double(startMs) / 1000.0))
        }
    }

    // MARK: - giving readings to xDrip (see the file header)

    func deliverOrBuffer(_ emitted: [(dataNo: Int, glucose: GlucoseData)]) {
        if !initialFlushDone {
            for p in emitted { initialBuffer[p.dataNo] = p.glucose }
            flushGeneration += 1
            let gen = flushGeneration
            workQueue.asyncAfter(deadline: .now() + 5.0) { [weak self] in self?.flushInitialBufferIfIdle(gen) }
        } else {
            deliver(emitted.map { $0.glucose }.sorted { $0.timeStamp > $1.timeStamp }, upTo: emitted.map { $0.dataNo }.max() ?? 0)
        }
    }

    func flushInitialBufferIfIdle(_ generation: Int) {
        guard !initialFlushDone, flushGeneration == generation else { return }
        initialFlushDone = true
        let arr = Array(initialBuffer.values).sorted { $0.timeStamp > $1.timeStamp }
        let newestDataNo = initialBuffer.keys.max() ?? 0
        initialBuffer.removeAll()
        guard !arr.isEmpty else { return }
        trace("flushing initial backfill count=%{public}d", log: log, category: ConstantsLog.categoryCGMOttai, type: .info, arr.count)
        deliver(arr, upTo: newestDataNo)
    }

    /// Gives the readings to xDrip on the main queue. `newestDataNo` is the highest
    /// dataNo in the batch. Once xDrip has stored the batch, it can become the saved
    /// "delivered" mark (see `noteDelivered(upTo:)`).
    func deliver(_ readings: [GlucoseData], upTo newestDataNo: Int) {
        guard !readings.isEmpty, let token = delivery.token() else { return }
        let sensorAge = Self.sensorAge(for: readings, activeTimeMs: effectiveActiveTimeMs())
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.delivery.allows(token) else { return }
            var arr = readings
            self.cgmTransmitterDelegate?.cgmTransmitterInfoReceived(glucoseData: &arr, transmitterBatteryInfo: nil, sensorAge: sensorAge)
            self.workQueue.async { [weak self] in
                guard let self, self.delivery.allows(token) else { return }
                self.noteDelivered(upTo: newestDataNo)
            }
        }
    }

    /// Moves the saved "delivered" mark forward. Not while older records are still on
    /// the way (a gap fill is planned or history blocks are still coming): the next
    /// start would then not see the hole.
    func noteDelivered(upTo dataNo: Int) {
        guard dataNo > deliveredDataNo else { return }
        guard !historyGapPending, activeHistoryEndExclusive <= 0, pendingHistoryReason == nil else { return }
        deliveredDataNo = dataNo
        OttaiRegistry.saveDeliveredDataNo(sensorId, dataNo)
    }

}

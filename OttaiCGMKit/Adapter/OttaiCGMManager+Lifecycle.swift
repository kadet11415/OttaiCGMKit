//
//  OttaiCGMManager+Lifecycle.swift
//  OttaiCGMKit
//
//  WS-6: public surface for the donor lifecycle model and the applicator QR
//  pre-filter, so the Loop app (or any other consumer) can drive both without
//  reaching into the transmitter. Donor reference: ReXdripswift WS-6
//  (SyaiKit/Sensor lifecycle types, MIT, Nightscout Foundation).
//

import Foundation

extension OttaiCGMManager {
    /// WS-6 (б): the current sensor lifecycle, assembled from live state
    /// (donor SyaiSensorLifecycle model; device-state-wins-over-guard).
    /// The kit has no user settings for wear/preheat durations (unlike the
    /// donor app), so the caller supplies them; nil durations fall through to
    /// .noSensor per the donor model.
    public func sensorLifecycle(activeDuration: TimeInterval?, preheatDuration: TimeInterval?) -> SyaiSensorLifecycle {
        let s = lockedState.value
        let t = transmitter
        let lastGlucoseAtMs = t?.lastGlucoseAtMs ?? 0
        let commandStatus = t?.commandStatus ?? -1
        return OttaiLifecycleStatus.lifecycle(.init(
            paired: s.sensorId != nil,
            activatedAt: s.activatedAt,
            latestReadingAt: lastGlucoseAtMs > 0 ? Date(timeIntervalSince1970: Double(lastGlucoseAtMs) / 1000) : nil,
            hasLiveMonitor: t?.connectedPeripheral != nil,
            activeDuration: activeDuration,
            preheatDuration: preheatDuration,
            commandStatus: commandStatus >= 0 ? commandStatus : nil,
            guardAttention: t?.plausibilityAttentionActive ?? false
        ))
    }

    /// WS-6 (в): arms the applicator QR pre-filter on the active transmitter.
    /// While `mac` is set, only BLE discoveries carrying that MAC proceed to
    /// connect; if none does within `timeout`, the filter disarms itself and
    /// `onNoMatch` fires (the caller falls back to the full scan). A nil `mac`
    /// disarms the filter.
    public func setApplicatorFilter(mac: String?, timeout: TimeInterval = 10, onNoMatch: (() -> Void)? = nil) {
        transmitter?.setApplicatorFilter(mac: mac, timeout: timeout, onNoMatch: onNoMatch)
    }
}
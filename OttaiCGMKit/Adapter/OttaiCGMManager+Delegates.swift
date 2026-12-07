// Delegate conformances that bridge the vendored Ottai BLE protocol into the
// LoopKit CGMManager. The vendored transmitter is internal to this module, so the
// conformances are internal too (the public surface is the CGMManager protocol).
import Foundation
import CoreBluetooth
import HealthKit
import LoopKit
import os.log

extension OttaiCGMManager: CGMTransmitterDelegate {
    func newSensorDetected(sensorStartDate: Date?) {
        setState { s in
            if s.activatedAt == nil { s.activatedAt = sensorStartDate ?? Date() }
            s.lastCommunication = Date()
        }
    }

    func sensorStopDetected() {
        setState { s in
            s.activatedAt = nil
            s.lastCommunication = Date()
        }
    }

    func sensorNotDetected() {
        // No live data; leave the session intact (the sensor may be transiently out of range).
    }

    func cgmTransmitterInfoReceived(glucoseData: inout [GlucoseData],
                                    transmitterBatteryInfo: TransmitterBatteryInfo?,
                                    sensorAge: TimeInterval?) {
        let unit = HKUnit.milligramsPerDeciliter
        let samples = glucoseData.compactMap { g -> NewGlucoseSample? in
            guard g.glucoseLevelRaw > 0 else { return nil }
            let mgdl = min(max(g.glucoseLevelRaw, 20), 400)
            return NewGlucoseSample(
                date: g.timeStamp,
                quantity: HKQuantity(unit: unit, doubleValue: mgdl),
                condition: nil,
                trend: nil,
                trendRate: nil,
                isDisplayOnly: false,
                wasUserEntered: false,
                syncIdentifier: "ottai-\(lockedState.value.sensorId ?? "x")-\(Int(g.timeStamp.timeIntervalSince1970))",
                device: device
            )
        }
        setState { s in s.lastCommunication = Date() }
        if !samples.isEmpty {
            let r: CGMReadingResult = .newData(samples)
            delegateQueue?.async {
                self.cgmManagerDelegate?.cgmManager(self, hasNew: r)
            }
        }
    }

    func errorOccurred(xDripError: XdripError) {
        let msg = "Ottai CGM error: \(xDripError.errorDescription ?? "unknown")"
        os_log("%{public}s", log: log, type: .error, msg)
    }
}

extension OttaiCGMManager: BluetoothTransmitterDelegate {
    func didConnectTo(bluetoothTransmitter: BluetoothTransmitter) {
        // The vendored startSensor guard requires a connected peripheral (its
        // deviceAddress is the CB peripheral UUID, set during connection). Fire any
        // pending activation request the user made from here, now that it can pass.
        let pending = pendingActivation.value
        pendingActivation.value = nil
        if pending != nil {
            transmitter?.startSensor(sensorCode: nil, startDate: pending ?? Date())
        }
        setState { s in s.lastCommunication = Date() }
    }
    func didDisconnectFrom(bluetoothTransmitter: BluetoothTransmitter) {
        // Keep the session; the transmitter resumes on its connection cycle.
    }
    func deviceDidUpdateBluetoothState(state: CBManagerState, bluetoothTransmitter: BluetoothTransmitter) {}
    func transmitterNeedsPairing(bluetoothTransmitter: BluetoothTransmitter) {}
    func successfullyPaired() {}
    func pairingFailed() {}
    func error(message: String) {
        os_log("%{public}s: %{public}s", log: log, type: .error, "Ottai BLE error:", message)
    }
    func heartBeat() {
        setState { s in s.lastCommunication = Date() }
    }
}

// OttaiCGMManager — LoopKit CGMManager adapter wrapping the vendored Ottai/Syai
// BLE transmitter (CGMOttaiTransmitter). It owns the transmitter, drives its
// session, and converts the xDrip GlucoseData the protocol emits into LoopKit
// NewGlucoseSample values for Loop to use in the closed loop.
import Foundation
import CoreBluetooth
import HealthKit
import LoopKit
import os.log

public class OttaiCGMManager: CGMManager {
    // internal (not private) so the delegate conformances in OttaiCGMManager+Delegates.swift
    // (same module, different file) can reach it.
    let log = OSLog(category: "OttaiCGMManager")

    // MARK: - Persisted state (carried in rawState; mirrored in Keychain for credentials)

    struct State: Codable, Equatable {
        var sensorId: String?
        var deviceAddress: String?
        var deviceName: String?
        var activatedAt: Date?
        var lastCommunication: Date?
    }

    private var state: State
    var lockedState: Locked<State>
    private let keychain = KeychainManager()

    // MARK: - The vendored protocol engine

    // internal (not private) so the cloud control API in OttaiCGMManager+Cloud.swift
    // (same module, different file) can rebuild the transmitter and drive activation.
    var transmitter: CGMOttaiTransmitter?
    let queue = DispatchQueue(label: "com.loopkit.ottai.CGMManager")
    let cloudQueue = DispatchQueue(label: "com.loopkit.ottai.cloud")
    /// Set by startSensor(_:); consumed by didConnectTo once deviceAddress exists.
    let pendingActivation = Locked<Date?>(nil)

    // MARK: - LoopKit delegate / status plumbing

    private let delegate = WeakSynchronizedDelegate<CGMManagerDelegate>()
    private let statusObservers = WeakSynchronizedSet<CGMManagerStatusObserver>()

    // MARK: - CGMManager

    public static let pluginIdentifier: String = "OttaiCGMManager"
    public let localizedTitle: String = "Ottai / Syai"
    /// Honest onboarding state: the cycle is complete when a cloud session exists
    /// AND a sensor is selected. Flips via cgmManagerDidUpdateState on sign-in/out.
    public var isOnboarded: Bool {
        OttaiCloudClient.isSignedIn && lockedState.value.sensorId != nil
    }

    public weak var cgmManagerDelegate: CGMManagerDelegate? {
        get { delegate.delegate }
        set { delegate.delegate = newValue }
    }
    public var delegateQueue: DispatchQueue! {
        get { delegate.queue }
        set { delegate.queue = newValue }
    }

    public var providesBLEHeartbeat: Bool { true }
    public var managedDataInterval: TimeInterval? { .hours(3) }
    public var shouldSyncToRemoteService: Bool { true }
    public var appURL: URL? { nil }

    public var rawState: RawStateValue {
        guard let encoded = try? JSONEncoder().encode(lockedState.value),
              let data = encoded as? Data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return ["state": obj]
    }

    public var debugDescription: String {
        let s = lockedState.value
        return "## OttaiCGMManager\nsensorId: \(String(describing: s.sensorId))\naddress: \(String(describing: s.deviceAddress))"
    }

    public var cgmManagerStatus: CGMManagerStatus {
        let s = lockedState.value
        return CGMManagerStatus(
            hasValidSensorSession: s.activatedAt != nil,
            lastCommunicationDate: s.lastCommunication,
            device: device
        )
    }

    public var glucoseDisplay: GlucoseDisplayable? { nil }

    public func getSoundBaseURL() -> URL? { nil }
    public func getSounds() -> [Alert.Sound] { [] }
    public func acknowledgeAlert(alertIdentifier: Alert.AlertIdentifier, completion: @escaping (Error?) -> Void) {
        completion(nil)
    }
    public func initializationComplete(for pluggables: [Pluggable]) {}

    var device: HKDevice? {
        let s = lockedState.value
        return HKDevice(
            name: s.sensorId ?? s.deviceName ?? "Ottai",
            manufacturer: "Ottai",
            model: "Ottai",
            hardwareVersion: nil, firmwareVersion: nil,
            softwareVersion: "OttaiCGMKit",
            localIdentifier: nil, udiDeviceIdentifier: nil
        )
    }

    // MARK: - Init

    public convenience init() {
        self.init(state: State())
    }

    public required convenience init?(rawState: RawStateValue) {
        var state = State()
        if let obj = rawState["state"] as? [String: Any],
           let encoded = try? JSONSerialization.data(withJSONObject: obj),
           let decoded = try? JSONDecoder().decode(State.self, from: encoded) {
            state = decoded
        }
        self.init(state: state)
    }

    init(state: State) {
        self.state = state
        self.lockedState = Locked(state)
        rebuildTransmitter()
    }

    func rebuildTransmitter() {
        // internal (not private) so the cloud control API in OttaiCGMManager+Cloud.swift
        // (same module) can rebuild after sensor selection / sign-out.
        let old = transmitter
        guard let sensorId = lockedState.value.sensorId else {
            transmitter = nil
            old?.prepareForRelease()
            return
        }
        let s = lockedState.value
        transmitter = CGMOttaiTransmitter(
            address: s.deviceAddress,
            name: s.deviceName,
            sensorId: sensorId,
            bluetoothTransmitterDelegate: self,
            cGMTransmitterDelegate: self
        )
        old?.prepareForRelease()
    }

    // MARK: - Data fetching

    public func fetchNewDataIfNeeded(_ completion: @escaping (CGMReadingResult) -> Void) {
        queue.async {
            if self.transmitter == nil {
                completion(.noData)
                return
            }
            // Kick the session; live + backfill readings arrive through the CGMTransmitter
            // delegate (cgmTransmitterInfoReceived) and are forwarded to the LoopKit delegate.
            self.transmitter?.connect()
            completion(.noData)
        }
    }

    // MARK: - Status observers

    public func addStatusObserver(_ observer: CGMManagerStatusObserver, queue: DispatchQueue) {
        statusObservers.insert(observer, queue: queue)
    }
    public func removeStatusObserver(_ observer: CGMManagerStatusObserver) {
        statusObservers.removeElement(observer)
    }

    public func delete(completion: @escaping () -> Void) {
        notifyDelegateOfDeletion(completion: completion)
    }

    // MARK: - State mutation

    func setState(_ changes: (inout State) -> Void) {
        let new = lockedState.mutate { s in changes(&s) }
        let changed = new != lockedState.value
        self.state = new
        if changed {
            delegateQueue?.async {
                self.cgmManagerDelegate?.cgmManagerDidUpdateState(self)
                self.cgmManagerDelegate?.cgmManager(self, didUpdate: self.cgmManagerStatus)
            }
            statusObservers.forEach { $0.cgmManager(self, didUpdate: self.cgmManagerStatus) }
        }
    }
}

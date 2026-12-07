// OttaiCGMManager+Cloud.swift
// The public control API for the full Ottai/Syai cycle: region selection, cloud
// sign-in (email+password for Global/Syai, phone+SMS for China), the account
// sensor list, sensor selection, and sensor activation (startSensor).
//
// The vendored cloud engine (OttaiCloudClient, OttaiRegistry, OttaiAccountSensors,
// OttaiSyaiClient) is internal to this module. This file exposes exactly the
// surface the separate OttaiCGMKitUI module needs to drive the cycle; everything
// stays behind `public` methods on OttaiCGMManager.
//
// Threading: cloud work runs on `cloudQueue` (serial); completions arrive on main.
import Foundation
import LoopKit

/// The cloud region for an Ottai / Syai account: which server, and which sign-in flow.
/// Mirrors the rexdrip `OttaiRegion` mapping (china -> phone+SMS, global/syai -> email+password).
public enum OttaiCloudRegion: String, CaseIterable, Identifiable {
    case china = "China"
    case global = "Global"
    case syai = "Syai"

    public var id: String { rawValue }

    var apiBase: String {
        switch self {
        case .china: return OttaiConstants.apiBase
        case .global: return OttaiConstants.apiBaseGlobal
        case .syai: return OttaiConstants.apiBaseSyai
        }
    }

    var webBase: String? {
        switch self {
        case .china: return nil
        case .global: return OttaiConstants.webBaseOttai
        case .syai: return OttaiConstants.webBaseSyai
        }
    }

    /// China signs in with phone + SMS code; Global and Syai use email + password.
    public var usesSms: Bool { self == .china }

    static func from(apiBase: String) -> OttaiCloudRegion {
        OttaiCloudRegion.allCases.first { $0.apiBase == apiBase } ?? .syai
    }

    /// The region of the currently persisted cloud session.
    public static var current: OttaiCloudRegion {
        from(apiBase: OttaiRegistry.loadApiBase())
    }
}

/// A sensor visible to the signed-in cloud account (read-only view of OttaiAccountSensor).
public struct OttaiCloudSensor: Equatable, Identifiable {
    public let id: String
    public let mac: String
    public let serialNumber: String
    public let firmware: String
    public let boundToAccount: Bool
    public let detail: String

    init(_ sensor: OttaiAccountSensor) {
        self.id = sensor.mac
        self.mac = sensor.mac
        self.serialNumber = sensor.serialNumber
        self.firmware = sensor.firmware
        self.boundToAccount = sensor.boundToAccount
        self.detail = sensor.title
    }
}

/// Errors surfaced by the cloud control API.
public enum OttaiCloudError: LocalizedError {
    case notSignedIn
    case requestFailed(String)
    case invalidSensorID

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Sign in to the Ottai / Syai cloud first."
        case .requestFailed(let text):
            return text.isEmpty ? "The cloud request failed." : text
        case .invalidSensorID:
            return "The sensor Cloud ID (MAC) is not valid."
        }
    }
}

extension OttaiCGMManager {

    // MARK: - Account state

    public static var isSignedIn: Bool { OttaiCloudClient.isSignedIn }
    public var isSignedIn: Bool { OttaiCloudClient.isSignedIn }

    /// The account login saved from the last successful sign-in (for prefill).
    public static var savedAccountLogin: String { OttaiRegistry.loadAccountLogin() }

    /// The selected sensor's Cloud ID (canonical MAC), or nil when none is chosen.
    public var selectedSensorID: String? { lockedState.value.sensorId }

    /// Whether the selected sensor has a started activation record.
    public var isActivationStarted: Bool {
        guard let id = lockedState.value.sensorId else { return false }
        return OttaiRegistry.activationStarted(id)
    }

    /// Notify Loop that the cloud session changed (isOnboarded may have flipped).
    func notifyCloudSessionChanged() {
        delegateQueue?.async {
            self.cgmManagerDelegate?.cgmManagerDidUpdateState(self)
        }
    }

    // MARK: - Region

    /// Select the cloud region. Tokens are region-specific, so this clears the
    /// current account session; saved sensor materials stay keyed by sensor ID.
    public func setRegion(_ region: OttaiCloudRegion) {
        cloudQueue.async {
            if OttaiCloudRegion.from(apiBase: OttaiRegistry.loadApiBase()) != region {
                OttaiRegistry.clearAccountSession()
                OttaiRegistry.saveApiBase(region.apiBase)
            }
            DispatchQueue.main.async { self.notifyCloudSessionChanged() }
        }
    }

    // MARK: - Sign-in

    /// Email + password sign-in (Global and Syai regions).
    public func signIn(email: String, password: String, region: OttaiCloudRegion,
                       completion: @escaping (Result<Void, Error>) -> Void) {
        cloudQueue.async {
            // The Global native contract requires the persisted api base to match
            // before sign-in; keep it in sync with the selected region.
            OttaiRegistry.saveApiBase(region.apiBase)
            let result = OttaiCloudClient.perform {
                OttaiCloudClient.mailLogin(email: email, password: password,
                                           webBase: region.webBase ?? OttaiConstants.webBaseOttai)
            }
            self.finishCloudLogin(result, savedLogin: email.trimmingCharacters(in: .whitespaces), completion: completion)
        }
    }

    /// China sign-in, step 1: request the SMS code. Returns the request id.
    public func requestSmsCode(phone: String, completion: @escaping (Result<String, Error>) -> Void) {
        cloudQueue.async {
            let result = OttaiCloudClient.perform { OttaiCloudClient.requestSmsCode(phone: phone) }
            DispatchQueue.main.async {
                if let requestId = result.value, !requestId.isEmpty {
                    completion(.success(requestId))
                } else {
                    completion(.failure(OttaiCloudError.requestFailed(result.errorText)))
                }
            }
        }
    }

    /// China sign-in, step 2: verify the SMS code and create the session.
    public func signIn(phone: String, code: String, requestId: String,
                       completion: @escaping (Result<Void, Error>) -> Void) {
        cloudQueue.async {
            let result = OttaiCloudClient.perform { OttaiCloudClient.smsLogin(phone: phone, code: code, requestId: requestId) }
            self.finishCloudLogin(result, savedLogin: phone.trimmingCharacters(in: .whitespaces), completion: completion)
        }
    }

    /// Drop the cloud session (tokens, profile, saved login). Sensor materials stay.
    public func signOut() {
        cloudQueue.async {
            _ = OttaiCloudClient.perform { OttaiCloudClient.logout() }
            DispatchQueue.main.async {
                self.setState { s in
                    s.sensorId = nil
                    s.deviceAddress = nil
                    s.deviceName = nil
                    s.activatedAt = nil
                }
                self.queue.async { self.rebuildTransmitter() }
                self.notifyCloudSessionChanged()
            }
        }
    }

    private func finishCloudLogin<Value>(_ result: OttaiCloudClient.OperationResult<Value>,
                                         savedLogin: String? = nil,
                                         completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.async {
            if let failure = result.failure {
                completion(.failure(OttaiCloudError.requestFailed(failure.displayText)))
            } else {
                if let savedLogin { OttaiRegistry.saveAccountLogin(savedLogin) }
                self.notifyCloudSessionChanged()
                completion(.success(()))
            }
        }
    }

    // MARK: - Account sensors

    /// Read-only list of the sensors bound to (or historically visible for) the
    /// signed-in account. Selecting one only saves its ID on this phone.
    public func loadAccountSensors(completion: @escaping (Result<[OttaiCloudSensor], Error>) -> Void) {
        cloudQueue.async {
            let result = OttaiCloudClient.accountSensors()
            DispatchQueue.main.async {
                switch result {
                case .success(let snapshot):
                    completion(.success(snapshot.sensors.map { OttaiCloudSensor($0) }))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    /// Choose the sensor to run. Clears any previous CB identity (addresses are
    /// per-peripheral) and rebuilds the transmitter for the new sensor ID.
    public func selectSensor(cloudID: String) throws {
        guard let canonical = OttaiAccountSensors.canonicalMAC(cloudID) else {
            throw OttaiCloudError.invalidSensorID
        }
        setState { s in
            s.sensorId = canonical
            s.deviceAddress = nil
            s.deviceName = nil
            s.activatedAt = nil
        }
        queue.async { self.rebuildTransmitter() }
    }

    // MARK: - Activation (start sensor)

    /// Request the Ottai activation (the irreversible "start sensor"). The vendored
    /// transmitter refuses it unless signed in, the sensor ID is a MAC, and a BLE
    /// peripheral is connected — so connect first and let the delegate fire it.
    public func startSensor(startDate: Date = Date()) {
        queue.async {
            guard self.lockedState.value.sensorId != nil else { return }
            self.pendingActivation.value = startDate
            self.rebuildTransmitter()
            self.transmitter?.connect()
        }
    }
}
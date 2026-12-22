//
//  SyaiAlertCondition.swift
//  OttaiCGMKit
//
//  WS-6 (1): vendored from the donor SyaiKit (MIT, Nightscout Foundation,
//  SyaiKit/Sensor/SyaiAlertCondition.swift), trimmed as in the donor port:
//  the LoopKit-bound members (identifier(managerIdentifier:),
//  alert(managerIdentifier:), interruptionLevel) are removed; the enum, the
//  currentlyFiring mapping and the title/body strings are kept. Localized
//  strings are plain literals (the kit has no localization bundle).
//

import Foundation

public enum SyaiAlertCondition: String, CaseIterable, Sendable {
    case signalLost
    case expired
    case failed
    case unactivated

    public static func currentlyFiring(for lifecycle: SyaiSensorLifecycle) -> Set<SyaiAlertCondition> {
        switch lifecycle {
        case .signalLost: return [.signalLost]
        case .expired: return [.expired]
        case .failed: return [.failed]
        case .unactivated: return [.unactivated]
        case .active,
             .noSensor,
             .warmup: return []
        }
    }

    public var title: String {
        switch self {
        case .signalLost: return "Signal Loss"
        case .expired: return "Sensor Expired"
        case .failed: return "Sensor Malfunction"
        case .unactivated: return "Sensor Not Activated"
        }
    }

    public var body: String {
        switch self {
        case .signalLost:
            return "Signal lost. Check that your sensor is nearby and Bluetooth is on."
        case .expired:
            return "Sensor expired. Replace your sensor now."
        case .failed:
            return "Sensor malfunction. Replace your sensor now."
        case .unactivated:
            return "Sensor reports as not activated. If this continues, remove and re-pair it."
        }
    }
}
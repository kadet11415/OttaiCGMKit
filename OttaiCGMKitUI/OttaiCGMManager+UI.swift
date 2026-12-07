// OttaiCGMManager+UI.swift
// Minimal CGMManagerUI conformance for the rexdrip-derived Ottai/Syai adapter.
// The core (OttaiCGMKit) ships the CGMManager; the UI framework supplies the
// LoopKit UI surface so Loop can onboard and show the manager in settings.
import Foundation
import LoopKit
import LoopKitUI
import OttaiCGMKit

// A small highlight used for the status bar. Kept in the UI module (like G7/Eversense).
public struct OttaiCGMKitDeviceStatusHighlight: DeviceStatusHighlight, Equatable {
    public let localizedMessage: String
    public let imageName: String
    public let state: DeviceStatusHighlightState
    init(localizedMessage: String, imageName: String, state: DeviceStatusHighlightState) {
        self.localizedMessage = localizedMessage
        self.imageName = imageName
        self.state = state
    }
}

extension OttaiCGMManager: CGMManagerUI {

    public static var onboardingImage: UIImage? { nil }

    public var smallImage: UIImage? {
        UIImage(named: "g7", in: Bundle(for: OttaiUICoordinator.self), compatibleWith: nil)
    }

    public static func setupViewController(bluetoothProvider: BluetoothProvider,
                                           displayGlucosePreference: DisplayGlucosePreference,
                                           colorPalette: LoopUIColorPalette,
                                           allowDebugFeatures: Bool,
                                           prefersToSkipUserInteraction: Bool) -> SetupUIResult<CGMManagerViewController, CGMManagerUI>
    {
        // The Ottai sensor is provisioned/paired via the Ottai app (cloud credentials,
        // coefficients). Loop only consumes the BLE glucose stream, so onboarding is a
        // simple confirmation: create the manager and mark it onboarded.
        let vc = OttaiUICoordinator(colorPalette: colorPalette,
                                    displayGlucosePreference: displayGlucosePreference,
                                    allowDebugFeatures: allowDebugFeatures)
        return .userInteractionRequired(vc)
    }

    public func settingsViewController(bluetoothProvider: BluetoothProvider,
                                       displayGlucosePreference: DisplayGlucosePreference,
                                       colorPalette: LoopUIColorPalette,
                                       allowDebugFeatures: Bool) -> CGMManagerViewController
    {
        return OttaiUICoordinator(cgmManager: self,
                                  colorPalette: colorPalette,
                                  displayGlucosePreference: displayGlucosePreference,
                                  allowDebugFeatures: allowDebugFeatures)
    }

    // MARK: - CGMStatusIndicator

    public var cgmStatusHighlight: DeviceStatusHighlight? {
        let status = cgmManagerStatus
        if !status.hasValidSensorSession {
            return OttaiCGMKitDeviceStatusHighlight(
                localizedMessage: LocalizedString("No Sensor", comment: "Ottai status: no active sensor session"),
                imageName: "dot.radiowaves.left.and.right",
                state: .warning)
        }
        if let last = status.lastCommunicationDate, last.timeIntervalSinceNow < -900 {
            return OttaiCGMKitDeviceStatusHighlight(
                localizedMessage: LocalizedString("Signal\nLoss", comment: "Ottai status: signal loss"),
                imageName: "exclamationmark.circle.fill",
                state: .warning)
        }
        return nil
    }

    public var cgmLifecycleProgress: DeviceLifecycleProgress? { nil }
    public var cgmStatusBadge: DeviceStatusBadge? { nil }
}

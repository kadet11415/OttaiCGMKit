// Kit-local shim for the app-coupled types that the vendored *generic* xDrip BLE
// protocol files (CGMTransmitter*.swift) reference. The Ottai/Aidex transmitters
// themselves do NOT use these; they are only needed so the shared protocol compiles
// in isolation. Every definition here is minimal and self-contained — it deliberately
// omits xDrip's Core Data / UI / app-service coupling (those types appear only as
// parameter types with no-op default implementations in the protocol).
import Foundation

// MARK: - String helper used by the vendored CGMTransmitter.swift
extension String {
    /// xDrip provides String.startsWith; the vendored product-name logic relies on it.
    func startsWith(_ prefix: String) -> Bool { hasPrefix(prefix) }
}

// MARK: - User defaults keys used by the vendored CGMTransmitter.swift
extension UserDefaults {
    var activeSensorTransmitterId: String? {
        get { string(forKey: "loopkit.ottai.activeSensorTransmitterId") }
        set { set(newValue, forKey: "loopkit.ottai.activeSensorTransmitterId") }
    }
    var activeSensorStartDate: Date? {
        get { object(forKey: "loopkit.ottai.activeSensorStartDate") as? Date }
        set { set(newValue, forKey: "loopkit.ottai.activeSensorStartDate") }
    }
    var activeSensorMaxSensorAgeInDays: Double? {
        get { object(forKey: "loopkit.ottai.activeSensorMaxSensorAgeInDays") as? Double }
        set { set(newValue, forKey: "loopkit.ottai.activeSensorMaxSensorAgeInDays") }
    }
}

// MARK: - Calibration (param type only; xDrip's is a Core Data entity)
struct Calibration {
    var timeStamp: Date = Date()
    var bg: Double = 0
    var rawValue: Double = 0
    var adjustedRawValue: Double = 0
    var slope: Double = 0
    var intercept: Double = 0
}

// MARK: - CGM session / health param types (no-op delegate payloads)
struct CGMSensorSessionStartResult {}

enum CGMSensorHealthEvent: Equatable {
    case recovered
    case temporary
    case terminal
}

// MARK: - Minimal Dexcom algorithm status (param type only)
enum DexcomAlgorithmState: UInt8, CustomStringConvertible, Equatable {
    case unknown = 0
    case okay = 6
    case needsCalibration = 7
    var description: String { "Dexcom algorithm state" }
}

// MARK: - Dexcom G7 calibration rejection (used as associated value + .traceDescription)
enum DexcomG7CalibrationRejectionReason: Equatable {
    case unspecified, outsideRange, timestampInFuture, duplicate, earlierThanSessionStart,
         notInOrder, alreadyEntered, disabled, notPermitted, calibrationBoundsFailed,
         extremeOutlier, stale
    case unknown(UInt8)

    var traceDescription: String {
        switch self {
        case .unspecified: return "unspecified"
        case .outsideRange: return "outside range"
        case .timestampInFuture: return "timestamp in future"
        case .duplicate: return "duplicate"
        case .earlierThanSessionStart: return "earlier than session start"
        case .notInOrder: return "not in order"
        case .alreadyEntered: return "already entered"
        case .disabled: return "disabled"
        case .notPermitted: return "not permitted"
        case .calibrationBoundsFailed: return "calibration bounds failed"
        case .extremeOutlier: return "extreme outlier"
        case .stale: return "stale"
        case let .unknown(r): return "unknown (\(r))"
        }
    }
}

// MARK: - Indicator color (used by CGMTransmitterCalibrationStatus.indicatorColor)
enum DexcomSensorStatusIndicatorColor {
    case green, yellow, orange, red
}

// MARK: - CGMG5Transmitter (param type only in the delegate; needs to exist)
class CGMG5Transmitter: BluetoothTransmitter {}

// MARK: - OS-AID sharing policy (self-contained)
enum OSAidSharingPolicy: Equatable {
    case allowed, requiresExplicitConsent, blocked
}

// MARK: - Troubleshooting log model (minimal; recorded via a no-op store)
enum TroubleshootingLogLevel { case standard, detailed }

enum TroubleshootingBluetoothActivity: String, Equatable {
    case scanning, connecting, connected, connectionRestored, disconnected,
         connectionFailed, connectionTimedOut, poweredOff, unauthorized,
         pairingRequested, pairingSucceeded, pairingFailed
}
enum TroubleshootingBluetoothDeviceActivity: String, Equatable {
    case added, connected, connectionRequested, disconnected, removed, reconnectedToExisting
}
enum TroubleshootingCGMActivity: String, Equatable {
    case connected, disconnected, connectionRequested, authenticationStarted,
         authenticationSucceeded, authenticationFailed, sensorOkay, sensorExpired
}

enum TroubleshootingBluetoothDeviceName: String, Equatable {
    case ottai = "Ottai"
    case syai = "Syai"
    case aidex = "Aidex"
    case libre = "Libre"
    case dexcom = "Dexcom"
    /// Maps an advertised Core Bluetooth name to a known device name, else nil.
    init?(_ name: String?) {
        guard let name else { return nil }
        let up = name.uppercased()
        if up.hasPrefix("OTTAI") { self = .ottai }
        else if up.hasPrefix("SYAI") { self = .syai }
        else if up.hasPrefix("AIDEX") || up.hasPrefix("AIDEX") { self = .aidex }
        else if up.hasPrefix("LIBRE") { self = .libre }
        else if up.hasPrefix("D") { self = .dexcom }
        else { return nil }
    }
}

enum TroubleshootingLogSource: String, Equatable {
    case ottai, aidex, libre, dexcom, miaoMiao, bubble, other
    init(directTransmitterType: CGMTransmitterType, detailedDescription: String) {
        switch directTransmitterType {
        case .ottai: self = .ottai
        case .Aidex: self = .aidex
        case .Libre2, .Libre3: self = .libre
        case .dexcom, .dexcomG7: self = .dexcom
        case .miaomiao: self = .miaoMiao
        case .Bubble: self = .bubble
        default: self = .other
        }
    }
}

enum TroubleshootingLogKind: Equatable {
    case bluetooth(TroubleshootingBluetoothActivity)
    case bluetoothDevice(name: TroubleshootingBluetoothDeviceName, activity: TroubleshootingBluetoothDeviceActivity)
    case cgm(source: TroubleshootingLogSource, activity: TroubleshootingCGMActivity)
}

struct TroubleshootingLogEntry: Equatable, Identifiable {
    let id: UUID
    let timestamp: Date
    let level: TroubleshootingLogLevel
    let kind: TroubleshootingLogKind
    init(id: UUID = UUID(), timestamp: Date = Date(), level: TroubleshootingLogLevel, kind: TroubleshootingLogKind) {
        self.id = id; self.timestamp = timestamp; self.level = level; self.kind = kind
    }
    static func standard(_ kind: TroubleshootingLogKind, timestamp: Date = Date()) -> TroubleshootingLogEntry {
        TroubleshootingLogEntry(timestamp: timestamp, level: .standard, kind: kind)
    }
    static func detailed(_ kind: TroubleshootingLogKind, timestamp: Date = Date()) -> TroubleshootingLogEntry {
        TroubleshootingLogEntry(timestamp: timestamp, level: .detailed, kind: kind)
    }
}

// MARK: - Constants referenced by the vendored CGMTransmitter.swift (real values)
enum ConstantsDefaultAlertLevels {
    static let defaultBatteryAlertLevelDexcomG5 = 270
    static let defaultBatteryAlertLevelDexcomG7 = 215
    static let defaultBatteryAlertLevelMiaoMiao = 20
    static let defaultBatteryAlertLevelBubble = 20
    static let defaultBatteryAlertLevelLibre2 = 20
}
enum ConstantsBluetoothPairing {
    static let dummyDexcomG7TypeTransmitterId = "DX0000"
}
enum ConstantsHomeView {
    static let applicationName: String = "Loop"
}
enum ConstantsUI {
    static let timeFormatAM = "am"
    static let timeFormatPM = "pm"
}
enum DefaultsKey {
    static let lastKnownDeviceAddress = "lastKnownDeviceAddress"
    static let lastKnownDeviceName = "lastKnownDeviceName"
}

// MARK: - UI strings referenced by the vendored CGMTransmitter*.swift
enum Texts_HomeView {
    static let sensorManagementCalibrationQueued = "Calibration queued"
    static let sensorManagementCalibrationSentShort = "Sent"
    static let sensorManagementCalibrationProcessing = "Processing"
    static let sensorManagementCalibrationCompletedShort = "Done"
    static let sensorManagementCalibrationRejectedShort = "Rejected"
    static let sensorManagementCalibrationErrorShort = "Error"
    static let waitingForDataSource = "Waiting for data…"
}

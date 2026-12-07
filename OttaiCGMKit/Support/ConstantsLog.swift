// Minimal kit-local ConstantsLog.
// Only the members referenced by the vendored Ottai BLE protocol are provided,
// so this file stays self-contained (no xDrip app coupling).
import Foundation

enum ConstantsLog {
    static let subSystem = "org.loopkit.OttaiCGMKit"
    static let categoryCGMOttai = "CGMOttai"
    static let categoryBlueToothTransmitter = "BlueToothTransmitter"
    static let tracePrefix = "OttaiCGMKit-Trace"
    static let debuglogging = "ottaiCGMKitDebugLogging"
    static let dateFormatNSLog = "y-MM-dd HH:mm:ss.SSSS"
}

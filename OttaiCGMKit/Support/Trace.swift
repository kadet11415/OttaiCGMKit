// Minimal kit-local trace() — the vendored Ottai BLE protocol logs through this.
// Faithful to xDrip's call-site signature; the troubleshooting bookkeeping is
// reduced to a no-op store so the file stays self-contained (no xDrip app coupling).
import Foundation
import os.log

/// No-op troubleshooting store; the vendored protocol records BLE events through it.
final class TroubleshootingLogStore {
    static let shared = TroubleshootingLogStore()
    func record(_ entry: TroubleshootingLogEntry) { /* no-op in the Loop context */ }
}

func trace(
    _ message: StaticString,
    log: OSLog,
    category: String,
    type: OSLogType,
    troubleshooting: TroubleshootingLogEntry? = nil,
    _ args: CVarArg...
) {
    if let troubleshooting {
        TroubleshootingLogStore.shared.record(troubleshooting)
    }
    switch args.count {
    case 0: os_log(message, log: log, type: type)
    case 1: os_log(message, log: log, type: type, args[0])
    case 2: os_log(message, log: log, type: type, args[0], args[1])
    case 3: os_log(message, log: log, type: type, args[0], args[1], args[2])
    case 4: os_log(message, log: log, type: type, args[0], args[1], args[2], args[3])
    case 5: os_log(message, log: log, type: type, args[0], args[1], args[2], args[3], args[4])
    case 6: os_log(message, log: log, type: type, args[0], args[1], args[2], args[3], args[4], args[5])
    default: os_log(message, log: log, type: type)
    }
}

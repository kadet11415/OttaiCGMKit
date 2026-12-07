import Foundation

/// Minimal kit-local XdripError (the vendored delegate references it).
protocol XdripError {
    var errorDescription: String? { get }
    var priority: XdripErrorPriority { get }
}

enum XdripErrorPriority: String {
    case LOW = "LOW"
    case MEDIUM = "MEDIUM"
    case HIGH = "HIGH"
}

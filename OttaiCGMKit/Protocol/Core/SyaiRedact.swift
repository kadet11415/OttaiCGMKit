//
//  SyaiRedact.swift
//  OttaiCGMKit
//
//  Vendored from SyaiKit/Common/SyaiDiagnostics.swift (SyaiRedact only;
//  ReXdripswift WS-3 port, 2026-12-16).
//
//  Copyright (c) 2026 Nightscout Foundation.
//  Licensed under the MIT License. See LICENSE in the project root.
//

import Foundation

/// Masks identifiers before they reach the log file, which users attach to
/// public bug reports.
enum SyaiRedact {
    /// Keeps the last two bytes, enough to tell sensors apart in one log.
    static func mac(_ mac: String?) -> String {
        guard let mac, !mac.isEmpty else { return "nil" }
        let hex = mac.filter(\.isHexDigit)
        guard hex.count > 4 else { return "…" }
        return "…" + hex.suffix(4).uppercased()
    }

    static func email(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), at > email.startIndex else { return "<redacted>" }
        return "\(email[email.startIndex])***\(email[at...])"
    }
}
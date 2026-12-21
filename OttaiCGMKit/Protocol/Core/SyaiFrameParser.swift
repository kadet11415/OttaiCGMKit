//
//  SyaiFrameParser.swift
//  OttaiCGMKit
//
//  Trimmed port of SyaiKit/Core/SyaiFrameParser.swift (ReXdripswift WS-1, 2026-12-16).
//
//  Copyright (c) 2026 Nightscout Foundation.
//  Licensed under the MIT License. See LICENSE in the project root.
//
//  The kit does NOT vendor the donor decode line (SyaiDecryptedFrame,
//  SyaiGlucoseDecoder, the V1.6/V1.7 byte-window structs): the kit parses
//  through its own OttaiParser + OttaiFormula. Only the hardware-verified
//  VERSION GATE is ported here — OttaiParser uses it to confirm a record
//  size when content evidence is weak.
//

import Foundation

/// Hardware-verified firmware-version mapping for the Ottai/Syai decode line.
/// Only V1.6 and V1.7 have hardware-verified byte-windows; every other version
/// is unverified, so the version layer never confirms a record size for it
/// (readings are still produced from content evidence — the kit's gate is
/// hybrid: confirmation-only, never rejection).
enum SyaiFrameParser {

    /// V1.8 and V2.0 firmware parse as V1.7: the vendor's own version profiles
    /// give both parse version V1.7 with 9-byte records.
    static func parseVersion(forDeviceVersion version: String) -> String {
        if version.contains("V1.7") || version.contains("V1.8.") || version.contains("V2.0.") { return "V1.7" }
        if version.contains("V1.6") { return "V1.6" }
        return "V1.5"
    }

    /// Whether readings from this parse version can be decoded at all.
    static func isVerified(parseVersion: String) -> Bool {
        parseVersion == "V1.7" || parseVersion == "V1.6"
    }
}
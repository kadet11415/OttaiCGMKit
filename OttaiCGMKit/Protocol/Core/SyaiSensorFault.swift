//
//  SyaiSensorFault.swift
//  OttaiCGMKit
//
//  WS-6 (1): vendored from the donor SyaiKit (MIT, Nightscout Foundation,
//  SyaiKit/Common/SyaiSensorKit.swift) — only the fault type, which is all
//  the lifecycle model needs. LoopKit-bound members of the donor file were
//  not ported (the kit exposes LoopKit state through its own adapter).
//

import Foundation

public struct SyaiSensorFault: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The cmd characteristic latched to a fault state (>= 4). This is the
        /// only positively identified fault signal in the protocol; it is terminal
        /// and must be treated as replace-the-sensor. It persists into the
        /// manager state and surfaces as a malfunction status.
        case deviceStateObsolete(state: Int)

        /// The cmd characteristic reports a state below "activated" (0 starting,
        /// 1 self-test, 2 unactivated) on a sensor we already hold an
        /// `activatedAt` for — its lifecycle state doesn't match what we expect.
        /// Terminal: nothing this session reports can be trusted for dosing.
        case deviceStateUnactivated(state: Int)

        /// Client-side verdict: the raw electrode current stayed below the
        /// plausibility floor for a full streak. The cmd state does not report this
        /// failure mode — it reads healthy while the electrode is dead — so it is
        /// detected from the data stream. Terminal and persisted, but ending the
        /// sensor stays user-confirmed.
        case signalImplausible

        /// An `errorInfo` payload. Nothing in this channel is currently known to
        /// be a fault; it carries routine `0x77XX` status frames on every connect,
        /// so this case exists for a future positively identified encoding and is
        /// never produced today.
        case errorInfo
    }

    public let kind: Kind
    public let raw: Data
    public let receivedAt: Date

    public var isTerminal: Bool {
        switch kind {
        case .deviceStateObsolete,
             .deviceStateUnactivated,
             .signalImplausible: return true
        case .errorInfo: return false
        }
    }

    public init(kind: Kind = .errorInfo, raw: Data, receivedAt: Date) {
        self.kind = kind
        self.raw = raw
        self.receivedAt = receivedAt
    }
}
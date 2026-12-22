//
//  OttaiLifetimeTests.swift
//  OttaiCGMKitTests
//
//  Lifetime-model gate, ported from JugglucoNG
//  "Common/src/test/java/tk/glucodata/drivers/ottai/OttaiLifetimeTests.kt".
//  Covers epoch normalization, the 10–45-day sanitize bounds, the activation
//  candidate ladder (NG semantics: a cloud lifetime longer than the 30-day
//  ladder is requested FIRST, up to the 45-day cap), expected-lifetime
//  precedence (accepted > cloud > default), and the activation command-status
//  guards. Tests for functions the kit does not vendor yet (ended-sensor
//  recovery, acceptedMaxActiveToCommit, NFC wake, activation ad probing) are
//  intentionally left in the donor.
//

import XCTest
@testable import OttaiCGMKit

final class OttaiLifetimeTests: XCTestCase {
    private static let dayMs: Int64 = 24 * 60 * 60 * 1000

    func testV3EpochSecondsAreNormalizedToPersistenceMilliseconds() {
        XCTAssertEqual(1_787_489_036_000, normalizeOttaiActiveTimeMs(1_787_489_036))
        XCTAssertEqual(1_787_489_036_000, normalizeOttaiActiveTimeMs(1_787_489_036_000))
        XCTAssertEqual(0, normalizeOttaiActiveTimeMs(0))
    }

    func testImpossibleLifetimeValuesCannotProduceFarFutureEndDates() {
        XCTAssertEqual(28 * Self.dayMs, OttaiConstants.sanitizeActiveExpireMs(28 * Self.dayMs))
        XCTAssertEqual(0, OttaiConstants.sanitizeActiveExpireMs(4_204_901_547_000))
        XCTAssertEqual(
            OttaiConstants.defaultActiveExpireMs,
            OttaiConstants.expectedLifetimeMs(cloudActiveExpireMs: 4_204_901_547_000, acceptedMaxActiveMs: 0)
        )
    }

    func testActivationNegotiatesDownToCloudRatedLifetime() {
        let cloudFourteenDays: Int64 = 14 * Self.dayMs

        XCTAssertEqual(
            ((15...30).reversed() + [14]).map { $0 * Self.dayMs },
            OttaiConstants.activationMaxActiveCandidatesMs(cloudActiveExpireMs: cloudFourteenDays)
        )
    }

    func testActivationTriesLongerCloudLifetimeFirst() {
        let cloudFortyDays: Int64 = 40 * Self.dayMs

        XCTAssertEqual(
            ([40] + Array((15...30).reversed())).map { $0 * Self.dayMs },
            OttaiConstants.activationMaxActiveCandidatesMs(cloudActiveExpireMs: cloudFortyDays)
        )
    }

    func testActivationDoesNotDuplicateCloudDurationInsideLadder() {
        let cloudTwentyFiveDays: Int64 = 25 * Self.dayMs

        XCTAssertEqual(
            Array((15...30).reversed()).map { $0 * Self.dayMs },
            OttaiConstants.activationMaxActiveCandidatesMs(cloudActiveExpireMs: cloudTwentyFiveDays)
        )
    }

    func testExpectedLifetimeUsesAcceptedMaxActive() {
        XCTAssertEqual(
            25 * Self.dayMs,
            OttaiConstants.expectedLifetimeMs(
                cloudActiveExpireMs: 14 * Self.dayMs,
                acceptedMaxActiveMs: 25 * Self.dayMs
            )
        )
        XCTAssertEqual(
            14 * Self.dayMs,
            OttaiConstants.expectedLifetimeMs(
                cloudActiveExpireMs: 14 * Self.dayMs,
                acceptedMaxActiveMs: 0
            )
        )
    }

    func testCommandStatusBelowThreeRequiresActivation() {
        XCTAssertFalse(OttaiConstants.commandNeedsActivation(-1))
        XCTAssertTrue(OttaiConstants.commandNeedsActivation(0))
        XCTAssertTrue(OttaiConstants.commandNeedsActivation(1))
        XCTAssertTrue(OttaiConstants.commandNeedsActivation(2))
        XCTAssertFalse(OttaiConstants.commandNeedsActivation(3))
        XCTAssertFalse(OttaiConstants.commandNeedsActivation(4))
    }

    func testActivationRequiresExplicitUserRequest() {
        XCTAssertFalse(OttaiConstants.shouldStartActivation(commandStatus: 2, explicitlyRequested: false))
        XCTAssertTrue(OttaiConstants.shouldStartActivation(commandStatus: 2, explicitlyRequested: true))
        XCTAssertFalse(OttaiConstants.shouldStartActivation(commandStatus: 3, explicitlyRequested: true))
        XCTAssertFalse(OttaiConstants.shouldStartActivation(commandStatus: 4, explicitlyRequested: true))
    }
}
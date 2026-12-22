//
//  SyaiLoginErrorTests.swift
//  OttaiCGMKitTests
//
//  WS-2: pins the Syai login business-code mapping — known codes get the
//  human text (plus the region hint for the wrong-tenant shapes), unknown
//  codes stay unmapped so the caller keeps its raw "http=... biz=..." shape.
//  Ported from ReXdripswift "xDrip Tests/OttaiRegionTests.swift" (cfb5cb7a).
//

@testable import OttaiCGMKit
import XCTest

final class SyaiLoginErrorTests: XCTestCase {

    func testLoginErrorTextMapsKnownSyaiCodes() {
        // Credential errors share one message; the wrong-tenant hint rides along.
        let invalid = OttaiSyaiClient.loginErrorText("User_InvalidParams")
        XCTAssertNotNil(invalid)
        XCTAssertTrue(invalid!.contains("incorrect username or password"))
        XCTAssertTrue(invalid!.contains(SyaiLoginErrorCode.regionMismatchHint))
        // An unknown user is reported exactly like a bad password.
        XCTAssertEqual(OttaiSyaiClient.loginErrorText("User_NotExist"), invalid)
        // Other shapes keep their own distinct message, without the hint.
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_NotExist_ByPhone")!.contains("phone number"))
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_TimestampExpired")!.contains("date & time"))
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_FAILED_RETRY_TIMES")!.contains("1 hour"))
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_IpPhoneLimitExceeded")!.contains("too many attempts"))
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_Deleted")!.contains("deleted"))
        XCTAssertTrue(OttaiSyaiClient.loginErrorText("User_Disabled")!.contains("disabled"))
    }

    func testLoginErrorTextLeavesUnknownCodesUnmapped() {
        XCTAssertNil(OttaiSyaiClient.loginErrorText(""))
        XCTAssertNil(OttaiSyaiClient.loginErrorText("200"))
        XCTAssertNil(OttaiSyaiClient.loginErrorText("AuthFailed_TokenInvalid"))
        XCTAssertNil(OttaiSyaiClient.loginErrorText("user_invalidparams"))
    }

    func testOnlyCredentialShapesSuggestARegionMismatch() {
        let suggesting = Set(SyaiLoginErrorCode.allCases.filter(\.suggestsRegionMismatch).map(\.rawValue))
        XCTAssertEqual(suggesting, ["User_InvalidParams", "User_NotExist"])
        for code in SyaiLoginErrorCode.allCases {
            let text = OttaiSyaiClient.loginErrorText(code.rawValue)
            XCTAssertNotNil(text, "\(code)")
            if code.suggestsRegionMismatch {
                XCTAssertTrue(text!.hasPrefix(code.description))
                XCTAssertTrue(text!.contains(SyaiLoginErrorCode.regionMismatchHint))
            } else {
                XCTAssertEqual(text, code.description)
            }
        }
    }
}
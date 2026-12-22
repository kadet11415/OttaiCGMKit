//
//  SyaiLoginErrorCode.swift
//  OttaiCGMKit
//
//  WS-2: human-readable mapping for the Syai server login business codes,
//  ported from the donor SyaiKit (MIT, Nightscout Foundation,
//  SyaiKit/Server/Account/SyaiLoginError.swift). The kit talks to three
//  product bases; this enum covers the codes api.syai.com returns on a
//  rejected login. Values are byte-identical to the donor wire codes.
//

import Foundation

enum SyaiLoginErrorCode: String, CaseIterable {
    // Credential errors. The server uses a separate code per failure shape, but to the
    // user they all mean "wrong account or password", so they share one message.
    case invalidParams = "User_InvalidParams"
    case notExist = "User_NotExist"
    case blankParams = "User_BlankParams"
    case invalidPasswordLength = "User_InvalidPasswordLength"
    case invalidUsernameLength = "User_InvalidUsernameLength"
    case invalidApp = "User_Invalid_app"

    // Registered by phone number. The China base signs in with phone + SMS; a
    // phone-registered account on another base needs its own message rather
    // than the "wrong password" one, which would send the user round in circles.
    case notExistByPhone = "User_NotExist_ByPhone"

    // Account errors
    case accountDeleted = "User_Deleted"
    case accountDisabled = "User_Disabled"

    // Retry cooldown
    case failedRetryTimes = "User_FAILED_RETRY_TIMES"
    case ipPhoneLimitExceeded = "User_IpPhoneLimitExceeded"

    // Device clock skew: the signed request timestamp is outside the server's window
    case timestampExpired = "User_TimestampExpired"

    /// True when the failure is just as likely to be the **wrong tenant** as a
    /// wrong password: the same email can exist on only one of the regional
    /// backends, and an unknown user is reported exactly like a bad password.
    var suggestsRegionMismatch: Bool {
        switch self {
        case .invalidParams, .notExist:
            return true
        case .blankParams, .invalidPasswordLength, .invalidUsernameLength, .invalidApp,
             .notExistByPhone, .accountDeleted, .accountDisabled, .failedRetryTimes,
             .ipPhoneLimitExceeded, .timestampExpired:
            return false
        }
    }

    /// Shown after a failure that the selected region could explain.
    static var regionMismatchHint: String {
        "Make sure the selected region matches the Syai app you signed up with."
    }

    var description: String {
        switch self {
        case .invalidParams, .notExist, .blankParams, .invalidPasswordLength, .invalidUsernameLength,
             .invalidApp:
            return "incorrect username or password entered, please retry"
        case .notExistByPhone:
            return "this account was registered with a phone number, which can't be used here; sign in with the email account from the Syai app you signed up with"
        case .timestampExpired:
            return "check your device's date & time and retry"
        case .ipPhoneLimitExceeded:
            return "too many attempts, please try again later"
        case .accountDeleted:
            return "your account has been deleted"
        case .accountDisabled:
            return "your account has been disabled"
        case .failedRetryTimes:
            return "too many attempts, please retry after 1 hour"
        }
    }
}
// Minimal test-host app for OttaiCGMKitTests.
//
// The kit's unit tests have no host app of their own, so Xcode runs them inside
// its generic `com.apple.dt.xctest.tool` agent — a process with no application
// identity. The data-protection keychain rejects every SecItem call from such a
// process with errSecMissingEntitlement (-34018), which made the Keychain bridge
// (OttaiSecrets) untestable. Hosting the tests in this tiny app gives the test
// process a real identity (team + bundle id), so the keychain works.
//
// The app itself is deliberately empty: it exists only to be a process.

import SwiftUI

@main
struct OttaiCGMKitTestsHostApp: App {
    var body: some Scene {
        WindowGroup {
            EmptyView()
        }
    }
}
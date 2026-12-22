//
//  OttaiRegionTests.swift
//  OttaiCGMKitTests
//
//  WS-7: pins the two-level cloud model: family (Ottai / Syai) + server region,
//  byte-identical API bases, per-tenant Syai wire identities, and the
//  machine-stable raw values used by the onboarding picker.
//  Ported from ReXdripswift "xDrip Tests/OttaiRegionTests.swift" (3c19588a);
//  the login-error mapping tests live in SyaiLoginErrorTests.swift.
//

@testable import OttaiCGMKit
import XCTest

final class OttaiRegionTests: XCTestCase {

    func testRegionApiBasesAreByteIdentical() {
        XCTAssertEqual(OttaiRegion.ottaiChina.apiBase, "https://api.ottai.com")
        XCTAssertEqual(OttaiRegion.ottaiGlobal.apiBase, "https://seas.ottai.com")
        XCTAssertEqual(OttaiRegion.syaiGlobal.apiBase, "https://api.syai.com")
        XCTAssertEqual(OttaiRegion.syaiRussia.apiBase, "https://ru.syai.com")
        XCTAssertEqual(OttaiRegion.syaiChina.apiBase, "https://api.aliyun.syai.com")
    }

    func testFromApiBaseRoundTripsAndUnknownFallsBackToSyaiGlobal() {
        for region in OttaiRegion.allCases {
            XCTAssertEqual(OttaiRegion.from(apiBase: region.apiBase), region)
            XCTAssertEqual(OttaiRegion.region(forApiBase: region.apiBase), region)
        }
        // The old ru.syai.com legacy folding is gone: it is a real tenant now.
        XCTAssertEqual(OttaiRegion.from(apiBase: "https://ru.syai.com"), .syaiRussia)
        XCTAssertEqual(OttaiRegion.from(apiBase: ""), .syaiGlobal)
        XCTAssertEqual(OttaiRegion.from(apiBase: "https://example.invalid"), .syaiGlobal)
        XCTAssertNil(OttaiRegion.region(forApiBase: "https://example.invalid"))
        XCTAssertNil(OttaiRegion.region(forApiBase: ""))
    }

    func testFamilyGroupingAndPickerOrder() {
        XCTAssertEqual(OttaiFamily.allCases, [.ottai, .syai])
        XCTAssertEqual(OttaiFamily.allCases.map(\.displayName), ["Ottai", "Syai"])
        XCTAssertEqual(OttaiRegion.regions(in: .ottai), [.ottaiChina, .ottaiGlobal])
        XCTAssertEqual(OttaiRegion.regions(in: .syai), [.syaiGlobal, .syaiRussia, .syaiChina])
        XCTAssertEqual(OttaiRegion.regions(in: .syai).map(\.displayName), ["Global", "Russia", "China"])
        XCTAssertEqual(OttaiRegion.regions(in: .ottai).map(\.displayName), ["China", "Global"])
        for region in OttaiRegion.allCases {
            XCTAssertEqual(OttaiRegion.regions(in: region.family).contains(region), true)
            XCTAssertEqual(region.qualifiedDisplayName, "\(region.family.displayName) · \(region.displayName)")
        }
    }

    func testWebBaseAndSmsFlags() {
        XCTAssertNil(OttaiRegion.ottaiChina.webBase)
        XCTAssertTrue(OttaiRegion.ottaiChina.usesSms)
        XCTAssertEqual(OttaiRegion.ottaiGlobal.webBase, "https://www.ottai.com/api/cgm/web")
        XCTAssertFalse(OttaiRegion.ottaiGlobal.usesSms)
        XCTAssertEqual(OttaiRegion.ottaiChina.family, .ottai)
        XCTAssertEqual(OttaiRegion.ottaiGlobal.family, .ottai)
        for region in [OttaiRegion.syaiGlobal, .syaiRussia, .syaiChina] {
            XCTAssertEqual(region.family, .syai)
            XCTAssertEqual(region.webBase, "https://www.syai.com/api/cgm/web")
            XCTAssertFalse(region.usesSms)
        }
    }

    func testIsSyaiFamilyCoversAllSyaiTenants() {
        XCTAssertTrue(OttaiRegion.isSyaiFamily(OttaiConstants.apiBaseSyai))
        XCTAssertTrue(OttaiRegion.isSyaiFamily("https://ru.syai.com"))
        XCTAssertTrue(OttaiRegion.isSyaiFamily("https://api.aliyun.syai.com"))
        XCTAssertFalse(OttaiRegion.isSyaiFamily(OttaiConstants.apiBase))
        XCTAssertFalse(OttaiRegion.isSyaiFamily(OttaiConstants.apiBaseGlobal))
        XCTAssertFalse(OttaiRegion.isSyaiFamily("https://example.invalid"))
        XCTAssertFalse(OttaiRegion.isSyaiFamily(nil))
    }

    func testNormalizeApiBaseKeepsSyaiTenantsDistinct() {
        // No more folding of the RU tenant into api.syai.com.
        XCTAssertEqual(OttaiRegistry.normalizeApiBase("https://ru.syai.com"), "https://ru.syai.com")
        XCTAssertEqual(OttaiRegistry.normalizeApiBase("https://api.aliyun.syai.com"), "https://api.aliyun.syai.com")
        XCTAssertEqual(OttaiRegistry.normalizeApiBase(OttaiConstants.apiBaseSyai), OttaiConstants.apiBaseSyai)
        XCTAssertEqual(OttaiRegistry.normalizeApiBase(nil), OttaiConstants.apiBase)
        XCTAssertEqual(OttaiRegistry.normalizeApiBase(""), OttaiConstants.apiBase)
        XCTAssertEqual(OttaiRegistry.normalizeApiBase("  https://seas.ottai.com  "), "https://seas.ottai.com")
    }

    func testRequiresWakeCoversSyaiFamily() {
        XCTAssertTrue(OttaiNFCWake.requiresWake(apiBase: OttaiConstants.apiBase))
        XCTAssertTrue(OttaiNFCWake.requiresWake(apiBase: OttaiConstants.apiBaseSyai))
        XCTAssertTrue(OttaiNFCWake.requiresWake(apiBase: "https://ru.syai.com"))
        XCTAssertTrue(OttaiNFCWake.requiresWake(apiBase: "https://api.aliyun.syai.com"))
        XCTAssertFalse(OttaiNFCWake.requiresWake(apiBase: OttaiConstants.apiBaseGlobal))
        XCTAssertFalse(OttaiNFCWake.requiresWake(apiBase: "https://example.invalid"))
    }

    func testSyaiWireIdentityPinned() {
        XCTAssertEqual(OttaiRegion.syaiFallbackAppName, "Syai Tag")
        // Syai global keeps the app's historically pinned identity so existing
        // accounts do not regress.
        XCTAssertEqual(OttaiRegion.syaiGlobal.syaiIdentity?.packageName, "com.syai.tag")
        XCTAssertEqual(OttaiRegion.syaiGlobal.syaiIdentity?.versionName, "1.35.0")
        XCTAssertEqual(OttaiRegion.syaiGlobal.syaiIdentity?.versionCode, "263931")
        XCTAssertNil(OttaiRegion.syaiGlobal.syaiIdentity?.countryOverride)
        // RU/CN identities are ported from SyaiKit (MIT, Nightscout Foundation).
        XCTAssertEqual(OttaiRegion.syaiRussia.syaiIdentity?.packageName, "com.syai.tag.ru")
        XCTAssertEqual(OttaiRegion.syaiRussia.syaiIdentity?.versionName, "1.38.0")
        XCTAssertEqual(OttaiRegion.syaiRussia.syaiIdentity?.versionCode, "264631")
        XCTAssertEqual(OttaiRegion.syaiRussia.syaiIdentity?.countryOverride, "RU")
        XCTAssertEqual(OttaiRegion.syaiChina.syaiIdentity?.packageName, "com.syai.tag")
        XCTAssertEqual(OttaiRegion.syaiChina.syaiIdentity?.versionName, "1.39.0")
        XCTAssertEqual(OttaiRegion.syaiChina.syaiIdentity?.versionCode, "264831")
        XCTAssertEqual(OttaiRegion.syaiChina.syaiIdentity?.countryOverride, "CN")
        XCTAssertNil(OttaiRegion.ottaiChina.syaiIdentity)
        XCTAssertNil(OttaiRegion.ottaiGlobal.syaiIdentity)
    }

    func testRawValuesAreMachineStableKeys() {
        XCTAssertEqual(OttaiRegion.allCases.map(\.rawValue),
                       ["ottai-china", "ottai-global", "syai-global", "syai-russia", "syai-china"])
        XCTAssertEqual(OttaiFamily.allCases.map(\.rawValue), ["ottai", "syai"])
    }

    func testCurrentSyaiTenantFollowsRegistry() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "ottai_api_base")
        defer {
            if let saved { defaults.set(saved, forKey: "ottai_api_base") }
            else { defaults.removeObject(forKey: "ottai_api_base") }
        }
        defaults.set("https://ru.syai.com", forKey: "ottai_api_base")
        XCTAssertEqual(OttaiRegion.currentSyaiTenant(), .syaiRussia)
        defaults.set("https://api.aliyun.syai.com", forKey: "ottai_api_base")
        XCTAssertEqual(OttaiRegion.currentSyaiTenant(), .syaiChina)
        defaults.set(OttaiConstants.apiBaseSyai, forKey: "ottai_api_base")
        XCTAssertEqual(OttaiRegion.currentSyaiTenant(), .syaiGlobal)
        // Ottai bases (or garbage) fall back to the global Syai tenant.
        defaults.set(OttaiConstants.apiBase, forKey: "ottai_api_base")
        XCTAssertEqual(OttaiRegion.currentSyaiTenant(), .syaiGlobal)
        defaults.set("https://example.invalid", forKey: "ottai_api_base")
        XCTAssertEqual(OttaiRegion.currentSyaiTenant(), .syaiGlobal)
    }
}

//
//  OttaiRegion.swift
//  OttaiCGMKit
//
//  WS-7: cloud family + server-region model for the Ottai/Syai transmitter.
//  Onboarding is two-step: the user first picks a family (Ottai or Syai),
//  then the server region inside that family.
//
//  Syai tenant wire identities for Russia/China are ported from SyaiKit
//  (MIT, Nightscout Foundation, SyaiRegion.swift). The Syai *global* tenant
//  keeps the app's historically pinned identity so existing accounts do
//  not regress.
//
//  Ported from ReXdripswift "Core/OttaiRegion.swift" (3c19588a); the kit
//  version replaces the earlier three-case OttaiCloudRegion and keeps the
//  public surface the OttaiCGMKitUI module needs (Identifiable, current).
//

import Foundation

/// The cloud family picked in the first onboarding step: Ottai (China/Global)
/// or Syai (Global/Russia/China).
public enum OttaiFamily: String, CaseIterable {
    case ottai
    case syai

    public var displayName: String {
        switch self {
        case .ottai: return "Ottai"
        case .syai: return "Syai"
        }
    }
}

/// Per-tenant wire identity sent in OttaiSyaiClient request headers.
public struct OttaiSyaiWireIdentity: Equatable {
    public let packageName: String
    public let versionName: String
    public let versionCode: String
    /// Overrides the device locale for the `country`/`region` request headers
    /// when non-nil (SyaiKit: the RU tenant sends RU, the CN tenant sends CN).
    public let countryOverride: String?

    public init(packageName: String, versionName: String, versionCode: String, countryOverride: String? = nil) {
        self.packageName = packageName
        self.versionName = versionName
        self.versionCode = versionCode
        self.countryOverride = countryOverride
    }
}

/// The server region an Ottai / Syai account lives on: which API base, which
/// sign-in flow, and (for the Syai family) which wire identity to send.
public enum OttaiRegion: String, CaseIterable, Identifiable {
    case ottaiChina = "ottai-china"
    case ottaiGlobal = "ottai-global"
    case syaiGlobal = "syai-global"
    case syaiRussia = "syai-russia"
    case syaiChina = "syai-china"

    public var id: String { rawValue }

    public var family: OttaiFamily {
        switch self {
        case .ottaiChina, .ottaiGlobal: return .ottai
        case .syaiGlobal, .syaiRussia, .syaiChina: return .syai
        }
    }

    /// Picker label for the second onboarding step and the region detail row.
    public var displayName: String {
        switch self {
        case .ottaiChina, .syaiChina: return "China"
        case .ottaiGlobal, .syaiGlobal: return "Global"
        case .syaiRussia: return "Russia"
        }
    }

    /// Unambiguous label when region names collide between families.
    public var qualifiedDisplayName: String {
        "\(family.displayName) · \(displayName)"
    }

    public var apiBase: String {
        switch self {
        case .ottaiChina: return OttaiConstants.apiBase
        case .ottaiGlobal: return OttaiConstants.apiBaseGlobal
        case .syaiGlobal: return OttaiConstants.apiBaseSyai
        case .syaiRussia: return OttaiConstants.apiBaseSyaiRussia
        case .syaiChina: return OttaiConstants.apiBaseSyaiChina
        }
    }

    /// Web-login base used by the e-mail sign-in flow; nil means SMS/phone
    /// sign-in instead. All Syai tenants share one web base — the actual login
    /// goes through the tenant API base via OttaiSyaiClient.
    public var webBase: String? {
        switch self {
        case .ottaiChina: return nil
        case .ottaiGlobal: return OttaiConstants.webBaseOttai
        case .syaiGlobal, .syaiRussia, .syaiChina: return OttaiConstants.webBaseSyai
        }
    }

    /// China signs in with a phone number + SMS code.
    public var usesSms: Bool { self == .ottaiChina }

    /// Wire identity of a Syai-family tenant; nil for the Ottai family.
    public var syaiIdentity: OttaiSyaiWireIdentity? {
        switch self {
        case .syaiGlobal:
            return OttaiSyaiWireIdentity(packageName: OttaiRegion.syaiPackageName,
                                         versionName: OttaiRegion.syaiVersionName,
                                         versionCode: OttaiRegion.syaiVersionCode)
        case .syaiRussia:
            // SyaiKit (MIT, Nightscout Foundation) — SyaiRegion.russia.
            return OttaiSyaiWireIdentity(packageName: "com.syai.tag.ru",
                                         versionName: "1.38.0",
                                         versionCode: "264631",
                                         countryOverride: "RU")
        case .syaiChina:
            // SyaiKit (MIT, Nightscout Foundation) — SyaiRegion.china.
            return OttaiSyaiWireIdentity(packageName: "com.syai.tag",
                                         versionName: "1.39.0",
                                         versionCode: "264831",
                                         countryOverride: "CN")
        case .ottaiChina, .ottaiGlobal:
            return nil
        }
    }

    /// Regions offered inside one family, in picker order.
    public static func regions(in family: OttaiFamily) -> [OttaiRegion] {
        allCases.filter { $0.family == family }
    }

    /// Exact match; nil for unknown bases.
    public static func region(forApiBase apiBase: String) -> OttaiRegion? {
        allCases.first { $0.apiBase == apiBase }
    }

    /// Display mapping with a fallback: unknown bases are treated as the Syai
    /// family (same semantics as the old `.syai` fallback).
    public static func from(apiBase: String) -> OttaiRegion {
        region(forApiBase: apiBase) ?? .syaiGlobal
    }

    /// True when the stored base belongs to the Syai family (any tenant).
    public static func isSyaiFamily(_ apiBase: String?) -> Bool {
        guard let apiBase else { return false }
        return region(forApiBase: apiBase)?.family == .syai
    }

    /// The Syai tenant the registry currently points at. Falls back to the
    /// global tenant when the stored base is an Ottai base or unknown.
    public static func currentSyaiTenant() -> OttaiRegion {
        let region = from(apiBase: OttaiRegistry.loadApiBase())
        return region.family == .syai ? region : .syaiGlobal
    }

    /// The region of the currently persisted cloud session (kit addition for
    /// the settings row; same semantics as the old OttaiCloudRegion.current).
    public static var current: OttaiRegion {
        from(apiBase: OttaiRegistry.loadApiBase())
    }

    // MARK: Syai global wire identity (historically pinned by the app).

    public static let syaiFallbackAppName = "Syai Tag"
    public static let syaiPackageName = "com.syai.tag"
    public static let syaiVersionName = "1.35.0"
    public static let syaiVersionCode = "263931"
}
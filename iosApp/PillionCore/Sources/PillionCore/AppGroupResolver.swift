import Foundation

/// Resolves the App Group shared by the iOS container app and `PillionBroadcast` extension across
/// ALL sideloaders (SideStore, AltStore, Sideloadly, Feather, ESign, Xcode Personal Team).
///
/// Why this is needed (upstream issue #32):
/// AltStore/SideStore record renamed groups in `ALTAppGroups` inside Info.plist, whereas Sideloadly,
/// Feather, ESign, and Xcode rewrite `com.apple.security.application-groups` in `embedded.mobileprovision`
/// without setting `ALTAppGroups`. Parsing `embedded.mobileprovision` directly finds the granted group ID
/// regardless of which re-signer installed the IPA.
public enum AppGroupResolver {
    public static let original = "group.app.pillion"

    public struct ProvisionInfo: Equatable, Sendable {
        public let applicationGroups: [String]
        public let teamPrefixes: [String]

        public init(applicationGroups: [String], teamPrefixes: [String]) {
            self.applicationGroups = applicationGroups
            self.teamPrefixes = teamPrefixes
        }
    }

    /// Extracts XML plist entitlements from a CMS-signed `embedded.mobileprovision` blob.
    public static func parseMobileProvision(_ data: Data) -> ProvisionInfo? {
        guard let startTag = "<plist".data(using: .utf8),
              let endTag = "</plist>".data(using: .utf8),
              let startRange = data.range(of: startTag),
              let endRange = data.range(of: endTag, options: [], in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }
        let xmlData = data[startRange.lowerBound..<endRange.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        let prefixes = plist["ApplicationIdentifierPrefix"] as? [String] ?? []
        return ProvisionInfo(applicationGroups: groups, teamPrefixes: prefixes)
    }

    /// Deduplicates candidates while preserving priority order.
    public static func buildCandidates(
        ownProvision: ProvisionInfo?,
        appProvision: ProvisionInfo?,
        ownAltGroups: [String],
        appAltGroups: [String],
        appBundleId: String?
    ) -> [String] {
        var raw = [String]()
        // 1. Entitlements explicitly granted in embedded.mobileprovision (most authoritative).
        if let own = ownProvision { raw.append(contentsOf: own.applicationGroups) }
        if let app = appProvision { raw.append(contentsOf: app.applicationGroups) }
        // 2. Sideloader ALTAppGroups metadata (AltStore / SideStore).
        raw.append(contentsOf: ownAltGroups)
        raw.append(contentsOf: appAltGroups)
        // 3. Original un-rewritten group ID.
        raw.append(original)
        // 4. Common sideloader synthesis patterns using team prefix / rewritten bundle ID.
        let teams = (ownProvision?.teamPrefixes ?? []) + (appProvision?.teamPrefixes ?? [])
        for team in teams where !team.isEmpty {
            raw.append("\(original).\(team)")
            raw.append("\(team).\(original)")
        }
        if let bid = appBundleId, !bid.isEmpty {
            raw.append("group.\(bid)")
        }
        var seen = Set<String>()
        return raw.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Container app bundle URL (`Bundle.main` in app, `../..` from `PlugIns/*.appex` in extension).
    public static let appBundleURL: URL = {
        let bundle = Bundle.main.bundleURL
        return bundle.pathExtension == "appex"
            ? bundle.deletingLastPathComponent().deletingLastPathComponent()
            : bundle
    }()

    /// The container app's Info.plist dictionary.
    public static let appInfo: [String: Any] = {
        NSDictionary(contentsOf: appBundleURL.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
    }()

    /// Ordered candidate group IDs probed on this install.
    public static let candidates: [String] = {
        let ownProv = (try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")))
            .flatMap(parseMobileProvision)
        let appProv: ProvisionInfo?
        if Bundle.main.bundleURL != appBundleURL {
            appProv = (try? Data(contentsOf: appBundleURL.appendingPathComponent("embedded.mobileprovision")))
                .flatMap(parseMobileProvision)
        } else {
            appProv = nil
        }
        let ownAlt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        let appAlt = appInfo["ALTAppGroups"] as? [String] ?? []
        let appBid = appInfo["CFBundleIdentifier"] as? String ?? Bundle.main.bundleIdentifier
        return buildCandidates(
            ownProvision: ownProv,
            appProvision: appProv,
            ownAltGroups: ownAlt,
            appAltGroups: appAlt,
            appBundleId: appBid
        )
    }()

    /// The first candidate ID for which iOS grants a usable shared container, or nil.
    public static let id: String? = candidates.first {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
    }

    /// Resolved shared container URL (cached once), or nil if no App Group entitlement survived re-signing.
    public static let container: URL? = id.flatMap {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
    }
}

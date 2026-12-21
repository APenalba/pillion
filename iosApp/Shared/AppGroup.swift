import Foundation
import PillionCore

/// Compatibility facade delegating to `PillionCore.AppGroupResolver` (which parses
/// `embedded.mobileprovision` entitlements as well as `ALTAppGroups` so SideStore, AltStore,
/// Sideloadly, Feather, ESign, and Xcode Personal Team installs all resolve the shared container).
enum AppGroup {
    static let original = AppGroupResolver.original
    static var appInfo: [String: Any] { AppGroupResolver.appInfo }
    static var candidates: [String] { AppGroupResolver.candidates }
    static var id: String? { AppGroupResolver.id }
    static var container: URL? { AppGroupResolver.container }
}

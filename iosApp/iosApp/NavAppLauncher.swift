import UIKit
import PillionCore

/// Detects installed navigation apps via `LSApplicationQueriesSchemes` + `canOpenURL`
/// and launches the user's preferred navigator with one tap.
enum NavAppLauncher {
    static func availableAppIds() -> [String] {
        NavAppOption.detectAvailable { url in
            UIApplication.shared.canOpenURL(url)
        }.map(\.rawValue)
    }

    static func open(appId: String) {
        guard let option = NavAppOption.fromId(appId) else { return }
        DispatchQueue.main.async {
            UIApplication.shared.open(option.probeURL, options: [:], completionHandler: nil)
        }
    }
}

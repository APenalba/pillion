import UIKit
import PillionCore

/// Settings → "Share diagnostic logs": opens the share sheet with the extension's log files from
/// the App Group, or a diagnostic summary explaining why no log was found.
enum DebugLogShare {
    static func present() {
        let fm = FileManager.default
        var items = [DebugLog.current, DebugLog.previous].compactMap { $0 }.filter { fm.fileExists(atPath: $0.path) }
        if items.isEmpty {
            let provNote: String = {
                let url = AppGroupResolver.appBundleURL.appendingPathComponent("embedded.mobileprovision")
                if let data = try? Data(contentsOf: url), let info = AppGroupResolver.parseMobileProvision(data) {
                    return "mobileprovision groups=\(info.applicationGroups) teams=\(info.teamPrefixes)"
                }
                return "embedded.mobileprovision not readable"
            }()
            let why = AppGroup.id == nil
                ? "app group unavailable\ntried: \(AppGroup.candidates.joined(separator: ", "))\n\(provNote)"
                : "no log yet — start mirroring first (resolved app group: \(AppGroup.id!))"
            let note = fm.temporaryDirectory.appendingPathComponent("pillion-debug.txt")
            try? why.write(to: note, atomically: true, encoding: .utf8)
            items = [note]
        }
        guard let top = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        top.present(sheet, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

import SwiftUI
import ReplayKit

/// Hosts the (hidden, off-screen) system broadcast picker. The Compose "Start mirroring" button
/// triggers it via `BroadcastBridge`, so the user never sees this control directly.
struct BroadcastPickerHost: UIViewRepresentable {
    let bridge: BroadcastBridge

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.preferredExtension = Self.resolveBroadcastExtensionBundleId()
        view.showsMicrophoneButton = false
        bridge.register(view)
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}

    /// Discover the embedded ReplayKit Broadcast Upload Extension bundle ID at runtime from
    /// `PlugIns/*.appex/Info.plist`, surviving arbitrary bundle ID rewrites by any sideloader.
    private static func resolveBroadcastExtensionBundleId() -> String {
        if let pluginsURL = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(at: pluginsURL, includingPropertiesForKeys: nil) {
            for url in items where url.pathExtension == "appex" {
                let plistURL = url.appendingPathComponent("Info.plist")
                if let dict = NSDictionary(contentsOf: plistURL) as? [String: Any],
                   let ext = dict["NSExtension"] as? [String: Any],
                   let point = ext["NSExtensionPointIdentifier"] as? String,
                   point == "com.apple.broadcast-services-upload",
                   let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty {
                    return bid
                }
            }
        }
        let appId = Bundle.main.bundleIdentifier ?? "app.pillion.dev"
        return "\(appId).broadcast"
    }
}

import Foundation
import PillionCore

/// Darwin notifications shared between the container app and `PillionBroadcast` extension.
enum BroadcastSignal {
    static let started = "app.pillion.broadcast.started"
    static let stopped = "app.pillion.broadcast.stopped"
    static let stats = "app.pillion.broadcast.stats"
    static let settingsChanged = "app.pillion.settings.changed"

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true)
    }
}

/// A bidirectional NaviLite byte link the broadcast extension streams over — implemented by the bike
/// (`EAConn`, External Accessory) and the dev emulator (`TCPConn`, plain TCP).
protocol DashConn: AnyObject {
    var logger: ((String) -> Void)? { get set }
    /// True once the link has died or `close()` was called; reads throw from then on.
    var isClosed: Bool { get }
    func connect() throws
    func write(_ data: Data)
    /// Enqueue immutable packet segments (zero-copy framing). `onAccepted` fires with the monotonic
    /// timestamp when the final byte of this packet has been accepted by the underlying stream.
    func writeSegments(_ segments: [Data], onAccepted: ((Double) -> Void)?)
    /// Wait up to `timeout` seconds for currently queued outbound bytes to be accepted by the stream.
    func drainOutput(timeout: TimeInterval)
    func readFrame(timeout: TimeInterval) throws -> NaviFrame
    func close()
}

/// Extension configuration backed by atomic App Group JSON (`pillion-settings.json`) with
/// UserDefaults fallback so settings changes apply immediately without restarting the broadcast.
enum BroadcastConfig {
    static let dashProtocol = "com.garmin.navilite.data"
    #if DEBUG
    static let emulatorHost = "127.0.0.1"
    static let emulatorPort: UInt16 = 7220
    #endif

    private static var sharedDefaults: UserDefaults? {
        AppGroup.id.flatMap { UserDefaults(suiteName: $0) }
    }

    static func liveSettings() -> BroadcastSettingsSnapshot {
        if let snap = BroadcastSettingsSnapshot.read(from: AppGroup.container) {
            return snap
        }
        // Fallback to legacy UserDefaults keys written by BroadcastMirrorController.
        let fpsVal = sharedDefaults?.integer(forKey: "stream.maxFps") ?? 0
        let qVal = sharedDefaults?.integer(forKey: "stream.quality") ?? 0
        let presetStr = sharedDefaults?.string(forKey: "stream.preset") ?? ""
        let layoutStr = sharedDefaults?.string(forKey: "stream.layout") ?? ""
        let codecStr = sharedDefaults?.string(forKey: "stream.codec") ?? ""
        let alertEnabled = sharedDefaults?.object(forKey: "alert.disconnectEnabled") == nil
            ? true : (sharedDefaults?.bool(forKey: "alert.disconnectEnabled") ?? true)
        let alertSound = sharedDefaults?.object(forKey: "alert.disconnectSound") == nil
            ? true : (sharedDefaults?.bool(forKey: "alert.disconnectSound") ?? true)
        return BroadcastSettingsSnapshot(
            maxFps: (1...30).contains(fpsVal) ? fpsVal : 20,
            quality: (10...80).contains(qVal) ? qVal : 55,
            preset: StreamPreset(rawValue: presetStr) ?? .balanced,
            layout: ScaleLayout(rawValue: layoutStr) ?? .fill,
            codec: CodecPreference(rawValue: codecStr) ?? .auto,
            disconnectAlertEnabled: alertEnabled,
            disconnectAlertSound: alertSound
        )
    }
}

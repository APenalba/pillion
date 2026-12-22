import Foundation

/// Platform-agnostic descriptor of a connected ExternalAccessory (enables pure unit tests without MFi hardware).
public struct BikeAccessoryDescriptor: Equatable, Sendable {
    public let name: String
    public let protocolStrings: [String]
    public let connectionID: Int

    public init(name: String, protocolStrings: [String], connectionID: Int) {
        self.name = name
        self.protocolStrings = protocolStrings
        self.connectionID = connectionID
    }
}

/// Live bike detection result surfaced on the Home screen before starting a broadcast.
public struct BikeAccessoryState: Equatable, Sendable {
    public let connected: Bool
    public let accessoryName: String?
    public let connectionID: Int?

    public init(connected: Bool, accessoryName: String? = nil, connectionID: Int? = nil) {
        self.connected = connected
        self.accessoryName = accessoryName
        self.connectionID = connectionID
    }
}

public enum BikeAccessoryMatcher {
    public static let naviliteProtocol = "com.garmin.navilite.data"

    /// Finds the first connected accessory advertising the NaviLite iAP2 protocol.
    public static func evaluate(
        accessories: [BikeAccessoryDescriptor],
        protocolString: String = naviliteProtocol
    ) -> BikeAccessoryState {
        guard let match = accessories.first(where: { $0.protocolStrings.contains(protocolString) }) else {
            return BikeAccessoryState(connected: false, accessoryName: nil, connectionID: nil)
        }
        let trimmed = match.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return BikeAccessoryState(
            connected: true,
            accessoryName: trimmed.isEmpty ? nil : trimmed,
            connectionID: match.connectionID
        )
    }
}

/// Supported navigation apps for quick-launch while broadcasting on iOS.
public enum NavAppOption: String, CaseIterable, Equatable, Sendable {
    case waze = "waze"
    case googleMaps = "googlemaps"
    case appleMaps = "applemaps"

    public var displayName: String {
        switch self {
        case .waze: return "Waze"
        case .googleMaps: return "Google Maps"
        case .appleMaps: return "Apple Maps"
        }
    }

    public var probeURL: URL {
        switch self {
        case .waze: return URL(string: "waze://")!
        case .googleMaps: return URL(string: "comgooglemaps://")!
        case .appleMaps: return URL(string: "maps://")!
        }
    }

    public static func fromId(_ id: String) -> NavAppOption? {
        allCases.first { $0.rawValue.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Returns installed apps in priority order (Waze -> Google Maps -> Apple Maps).
    /// Always falls back to Apple Maps if none report openable so the shortcut stays usable.
    public static func detectAvailable(canOpen: (URL) -> Bool) -> [NavAppOption] {
        let found = allCases.filter { canOpen($0.probeURL) }
        return found.isEmpty ? [.appleMaps] : found
    }
}

/// State machine ensuring at most one disconnect alert per link drop while riding,
/// suppressing alerts on intentional user stop, before the bike was ever connected, or during
/// a clean bike key-off (Yamaha CCUs send `STOP_CONTENT_UPDATE` ~0.4-1.4s before BT disconnect).
public struct DisconnectAlertTracker: Sendable {
    public private(set) var hasConnectedInSession = false
    public private(set) var alertSentForCurrentDrop = false
    public private(set) var lastDashPauseAt: Double?

    public init() {}

    public mutating func onHandshakeSucceeded() {
        hasConnectedInSession = true
        alertSentForCurrentDrop = false
        lastDashPauseAt = nil
    }

    public mutating func onDashPaused(at monotonicTime: Double) {
        lastDashPauseAt = monotonicTime
    }

    public mutating func onDashResumed() {
        lastDashPauseAt = nil
    }

    /// Returns true if a local disconnect notification should be delivered right now.
    public mutating func shouldNotifyOnDisconnect(
        alertEnabled: Bool,
        isIntentionalStop: Bool,
        now: Double? = nil,
        dashPaused: Bool = false,
        recentPauseWindowSec: Double = 4.0
    ) -> Bool {
        guard alertEnabled, !isIntentionalStop, hasConnectedInSession, !alertSentForCurrentDrop else {
            return false
        }
        if dashPaused {
            return false
        }
        if let now = now, let pauseAt = lastDashPauseAt, (now - pauseAt) <= recentPauseWindowSec {
            return false
        }
        alertSentForCurrentDrop = true
        return true
    }

    public mutating func reset() {
        hasConnectedInSession = false
        alertSentForCurrentDrop = false
        lastDashPauseAt = nil
    }
}

/// Normalized Live Activity presentation model derived from `BroadcastStatsSnapshot`.
public struct LiveActivityPresentation: Equatable, Sendable {
    public let phase: String
    public let fps: Double
    public let connected: Bool
    public let kbPerFrame: Int
    public let codec: String
    public let statusText: String

    public init(
        phase: String,
        fps: Double,
        connected: Bool,
        kbPerFrame: Int,
        codec: String,
        statusText: String
    ) {
        self.phase = phase
        self.fps = fps
        self.connected = connected
        self.kbPerFrame = kbPerFrame
        self.codec = codec
        self.statusText = statusText
    }

    public static func from(snapshot: BroadcastStatsSnapshot) -> LiveActivityPresentation {
        switch snapshot.phase {
        case .streaming:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: snapshot.fps,
                connected: true,
                kbPerFrame: Int(snapshot.kbPerFrame.rounded()),
                codec: snapshot.codec,
                statusText: "Emitiendo"
            )
        case .paused:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: true,
                kbPerFrame: Int(snapshot.kbPerFrame.rounded()),
                codec: snapshot.codec,
                statusText: "En pausa"
            )
        case .connecting:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: snapshot.codec,
                statusText: "Conectando…"
            )
        case .waiting:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: snapshot.codec,
                statusText: "Esperando moto"
            )
        case .reconnecting:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: snapshot.codec,
                statusText: "Reconectando…"
            )
        case .error:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: snapshot.codec,
                statusText: "Desconectada"
            )
        case .idle:
            return LiveActivityPresentation(
                phase: snapshot.phase.rawValue,
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: snapshot.codec,
                statusText: "Detenida"
            )
        }
    }
}

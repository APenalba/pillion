import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import PillionCore

#if canImport(ActivityKit)
@available(iOS 16.2, *)
public struct PillionLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var phase: String
        public var fps: Double
        public var connected: Bool
        public var kbPerFrame: Int
        public var codec: String
        public var statusText: String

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

        public init(from presentation: LiveActivityPresentation) {
            self.phase = presentation.phase
            self.fps = presentation.fps
            self.connected = presentation.connected
            self.kbPerFrame = presentation.kbPerFrame
            self.codec = presentation.codec
            self.statusText = presentation.statusText
        }
    }

    public var bikeName: String

    public init(bikeName: String) {
        self.bikeName = bikeName
    }
}
#endif

/// Graceful Live Activity controller usable from both `iosApp` (start/update/end) and
/// `PillionBroadcast` (best-effort 1 Hz updates while Waze/Maps is in the foreground).
/// Degrades silently on iOS < 16.2 or if the user has disabled Live Activities.
enum PillionLiveActivityBridge {
    private static var loggedUpdateProbe = false

    static func startIfNeeded(bikeName: String, presentation: LiveActivityPresentation) {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let state = PillionLiveActivityAttributes.ContentState(from: presentation)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(15))
            if let existing = Activity<PillionLiveActivityAttributes>.activities.first {
                Task {
                    await existing.update(content)
                }
                return
            }
            let attrs = PillionLiveActivityAttributes(bikeName: bikeName)
            do {
                _ = try Activity.request(attributes: attrs, content: content, pushType: nil)
            } catch {
                DebugLog.append("PillionLA: unable to start Live Activity (\(error.localizedDescription))")
            }
        }
        #endif
    }

    static func update(presentation: LiveActivityPresentation) {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            let activities = Activity<PillionLiveActivityAttributes>.activities
            if !loggedUpdateProbe {
                loggedUpdateProbe = true
                DebugLog.append("PillionLA: update probe activities=\(activities.count)")
            }
            guard !activities.isEmpty else { return }
            let state = PillionLiveActivityAttributes.ContentState(from: presentation)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(15))
            Task {
                for activity in activities {
                    await activity.update(content)
                }
            }
        }
        #endif
    }

    static func end() {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            let activities = Activity<PillionLiveActivityAttributes>.activities
            guard !activities.isEmpty else { return }
            let finalState = PillionLiveActivityAttributes.ContentState(
                phase: "idle",
                fps: 0,
                connected: false,
                kbPerFrame: 0,
                codec: "",
                statusText: "Detenida"
            )
            let content = ActivityContent(state: finalState, staleDate: nil)
            Task {
                for activity in activities {
                    await activity.end(content, dismissalPolicy: .immediate)
                }
            }
        }
        #endif
    }
}

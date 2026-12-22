import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PillionWidgetBundle: WidgetBundle {
    var body: some Widget {
        PillionLiveActivityWidget()
    }
}

struct PillionLiveActivityWidget: Widget {
    private let accentTeal = Color(red: 0.20, green: 0.85, blue: 0.78)
    private let warnAmber = Color(red: 0.95, green: 0.61, blue: 0.07)
    private let errorRed = Color(red: 1.0, green: 0.42, blue: 0.42)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PillionLiveActivityAttributes.self) { context in
            // Lock Screen / Banner Live Activity
            HStack(spacing: 14) {
                Circle()
                    .fill(statusColor(for: context.state))
                    .frame(width: 12, height: 12)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Pillion")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("· \(context.attributes.bikeName)")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.7))
                    }
                    Text(subtitle(for: context.state, isStale: context.isStale))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 0) {
                    Text(fpsDisplay(for: context.state, isStale: context.isStale))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundColor(statusColor(for: context.state))
                    if context.state.phase == "streaming" && !context.isStale {
                        Text("FPS")
                            .font(.caption2.bold())
                            .foregroundColor(.white.opacity(0.65))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .activityBackgroundTint(Color(red: 0.06, green: 0.08, blue: 0.11))
            .activitySystemActionForegroundColor(accentTeal)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor(for: context.state))
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Pillion")
                                .font(.headline)
                                .foregroundColor(.white)
                            Text(context.attributes.bikeName)
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(fpsDisplay(for: context.state, isStale: context.isStale))
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundColor(statusColor(for: context.state))
                        if context.state.phase == "streaming" && !context.isStale {
                            Text("fps")
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(
                            context.isStale && context.state.phase == "streaming" ? "En ruta · abre Pillion" : context.state.statusText,
                            systemImage: statusIcon(for: context.state)
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundColor(statusColor(for: context.state))

                        Spacer()

                        if context.state.phase == "streaming" && !context.isStale && context.state.kbPerFrame > 0 {
                            Text("\(context.state.kbPerFrame) KB/f · \(context.state.codec)")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(0.75))
                        }
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: statusIcon(for: context.state))
                    .foregroundColor(statusColor(for: context.state))
                    .font(.caption.bold())
            } compactTrailing: {
                Text(compactTrailingText(for: context.state, isStale: context.isStale))
                    .font(.caption.monospacedDigit().bold())
                    .foregroundColor(statusColor(for: context.state))
            } minimal: {
                Image(systemName: statusIcon(for: context.state))
                    .foregroundColor(statusColor(for: context.state))
                    .font(.caption2.bold())
            }
            .keylineTint(statusColor(for: context.state))
        }
    }

    private func statusColor(for state: PillionLiveActivityAttributes.ContentState) -> Color {
        switch state.phase {
        case "streaming": return accentTeal
        case "paused", "connecting", "waiting", "reconnecting": return warnAmber
        default: return errorRed
        }
    }

    private func statusIcon(for state: PillionLiveActivityAttributes.ContentState) -> String {
        switch state.phase {
        case "streaming": return "dot.radiowaves.left.and.right"
        case "paused": return "pause.fill"
        case "connecting", "waiting", "reconnecting": return "arrow.triangle.2.circlepath"
        default: return "exclamationmark.triangle.fill"
        }
    }

    private func fpsDisplay(for state: PillionLiveActivityAttributes.ContentState, isStale: Bool) -> String {
        if state.phase == "streaming" {
            return isStale ? "ACTIVO" : String(format: "%.1f", state.fps)
        }
        return state.connected ? "PAUSA" : "OFF"
    }

    private func compactTrailingText(for state: PillionLiveActivityAttributes.ContentState, isStale: Bool) -> String {
        if state.phase == "streaming" {
            return isStale ? "ON" : "\(Int(state.fps.rounded())) fps"
        }
        if state.phase == "reconnecting" || state.phase == "connecting" || state.phase == "waiting" {
            return "…"
        }
        return "OFF"
    }

    private func subtitle(for state: PillionLiveActivityAttributes.ContentState, isStale: Bool) -> String {
        if state.phase == "streaming" {
            if isStale {
                return "Emitiendo en segundo plano · abre Pillion para ver FPS"
            }
            if state.kbPerFrame > 0 {
                return "\(state.statusText) · \(state.kbPerFrame) KB/f · \(state.codec)"
            }
        }
        return state.statusText
    }
}

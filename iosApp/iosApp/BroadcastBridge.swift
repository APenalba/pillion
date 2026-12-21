import SwiftUI
import ReplayKit
import UserNotifications
import ComposeApp
import PillionCore

/// Connects the shared Compose UI to iOS screen broadcasting:
/// - "Iniciar emisión" button -> triggers the system broadcast picker,
/// - live Settings changes -> atomically synced to `PillionBroadcast` via App Group + Darwin ping,
/// - live `EAAccessoryManager` bike detection -> Home screen status card,
/// - extension broadcast start/stop/stats Darwin notifications -> shared `MirrorState` + Dynamic Island Live Activity!
final class BroadcastBridge: ObservableObject {
    let controller: BroadcastMirrorController        // NaviLite (Bluetooth / MFi via ReplayKit)
    let sdlController: SdlBroadcastController        // SDL (USB / iAP2)
    private let sdlSession: SdlSession
    private var bikeMonitor: BikeAccessoryMonitor?
    private weak var picker: RPSystemBroadcastPickerView?
    private var foregroundObserver: NSObjectProtocol?
    private var lastSettingsWriteAt: TimeInterval = 0
    private var pendingSettingsWork: DispatchWorkItem?
    private var activeBroadcast = false
    private var stalenessTimer: Timer?

    init() {
        controller = BroadcastMirrorController()
        sdlController = SdlBroadcastController()
        let sdlController = self.sdlController
        sdlSession = SdlSession(onState: { state in
            DispatchQueue.main.async {
                switch state {
                case .idle: sdlController.setIdle()
                case .connecting: sdlController.setConnecting()
                case .streaming: sdlController.setStreaming()
                case .error(let message): sdlController.setError(message: message)
                }
            }
        })
        controller.appGroup = AppGroup.id
        controller.onToggle = { [weak self] in self?.triggerPicker() }
        controller.onSettingsChanged = { [weak self] cfg in
            self?.syncSettingsToExtension(cfg)
        }
        self.sdlController.onStart = { [weak self] in self?.sdlSession.start() }
        self.sdlController.onStop = { [weak self] in self?.sdlSession.stop() }

        bikeMonitor = BikeAccessoryMonitor { [weak self] state in
            self?.controller.updateBikeConnection(connected: state.connected, accessoryName: state.accessoryName)
        }

        observeBroadcastSignals()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.bikeMonitor?.refresh()
            self?.refreshStatsFromExtension()
        }
        // Hydrate immediately in case broadcast was started from iOS Control Center.
        refreshStatsFromExtension()
    }

    deinit {
        stalenessTimer?.invalidate()
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(center, me)
        if let obs = foregroundObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setBroadcastActive(_ active: Bool) {
        activeBroadcast = active
        if active {
            if stalenessTimer == nil {
                stalenessTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                    self?.refreshStatsFromExtension()
                }
            }
        } else {
            stalenessTimer?.invalidate()
            stalenessTimer = nil
        }
    }

    func makeViewController() -> UIViewController {
        let groupStatus: String
        if let id = AppGroup.id {
            groupStatus = "Activo (\(id))"
        } else {
            groupStatus = "No disponible — telemetría/ajustes limitados (probados \(AppGroup.candidates.prefix(2).joined(separator: ", ")))"
        }
        return MainViewControllerKt.MainViewController(
            naviliteController: controller,
            sdlController: sdlController,
            appGroupStatus: groupStatus,
            availableNavAppIds: NavAppLauncher.availableAppIds(),
            onOpenNavApp: { appId in NavAppLauncher.open(appId: appId) },
            onRequestNotificationPermission: { Self.requestNotificationPermission() },
            onShareDebugLog: { DebugLogShare.present() }
        )
    }

    private static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Called by `BroadcastPickerHost` once the (hidden) picker view exists.
    func register(_ picker: RPSystemBroadcastPickerView) { self.picker = picker }

    private func triggerPicker() {
        guard let picker = picker, let button = Self.firstButton(in: picker) else { return }
        button.sendActions(for: .touchUpInside)
    }

    private static func firstButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton { return button }
        for sub in view.subviews { if let b = firstButton(in: sub) { return b } }
        return nil
    }

    private func syncSettingsToExtension(_ cfg: IosStreamConfig) {
        let snap = BroadcastSettingsSnapshot(
            maxFps: Int(cfg.maxFps),
            quality: Int(cfg.quality),
            preset: StreamPreset(rawValue: cfg.preset) ?? .balanced,
            layout: ScaleLayout(rawValue: cfg.layout) ?? .fill,
            codec: CodecPreference(rawValue: cfg.codec) ?? .auto,
            disconnectAlertEnabled: cfg.disconnectAlertEnabled,
            disconnectAlertSound: cfg.disconnectAlertSound
        )
        // Debounce rapid slider drags slightly (80 ms) while still flushing immediately on first edit.
        pendingSettingsWork?.cancel()
        let now = Date().timeIntervalSince1970
        let work = DispatchWorkItem { [weak self] in
            snap.write(to: AppGroup.container)
            Self.postDarwin("app.pillion.settings.changed")
            self?.lastSettingsWriteAt = Date().timeIntervalSince1970
        }
        pendingSettingsWork = work
        if now - lastSettingsWriteAt > 0.08 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }
    }

    private static func postDarwin(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true
        )
    }

    private func observeBroadcastSignals() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: CFNotificationCallback = { _, observer, name, _, _ in
            guard let observer = observer, let name = name else { return }
            let bridge = Unmanaged<BroadcastBridge>.fromOpaque(observer).takeUnretainedValue()
            let signal = name.rawValue as String
            DispatchQueue.main.async {
                switch signal {
                case "app.pillion.broadcast.started":
                    bridge.setBroadcastActive(true)
                    bridge.controller.setActive(active: true)
                    let initial = LiveActivityPresentation.from(snapshot: BroadcastStatsSnapshot(phase: .connecting))
                    PillionLiveActivityBridge.startIfNeeded(bikeName: "Yamaha", presentation: initial)
                    bridge.refreshStatsFromExtension()
                case "app.pillion.broadcast.stopped":
                    bridge.setBroadcastActive(false)
                    bridge.controller.setActive(active: false)
                    PillionLiveActivityBridge.end()
                case "app.pillion.broadcast.stats":
                    bridge.refreshStatsFromExtension()
                default:
                    break
                }
            }
        }
        for name in ["app.pillion.broadcast.started", "app.pillion.broadcast.stopped", "app.pillion.broadcast.stats"] {
            CFNotificationCenterAddObserver(center, me, callback, name as CFString, nil, .deliverImmediately)
        }
    }

    private func refreshStatsFromExtension() {
        guard let snap = BroadcastStatsSnapshot.read(from: AppGroup.container) else {
            if activeBroadcast { controller.setActive(active: true) }
            return
        }
        let age = Date().timeIntervalSince1970 - snap.ts
        guard age < 6.0 else {
            // Extension died (e.g. Jetsam) without posting .stopped: return cleanly to Idle.
            if activeBroadcast && age > 10.0 {
                setBroadcastActive(false)
                controller.setActive(active: false)
                PillionLiveActivityBridge.end()
            } else if activeBroadcast {
                controller.setActive(active: true)
            }
            return
        }

        let presentation = LiveActivityPresentation.from(snapshot: snap)
        switch snap.phase {
        case .idle:
            setBroadcastActive(false)
            controller.setActive(active: false)
            PillionLiveActivityBridge.end()
        case .waiting, .connecting, .reconnecting:
            setBroadcastActive(true)
            controller.setConnecting()
            PillionLiveActivityBridge.startIfNeeded(bikeName: "Yamaha", presentation: presentation)
        case .streaming, .paused:
            setBroadcastActive(true)
            controller.updateStats(
                fps: snap.fps,
                kbPerFrame: Int32(snap.kbPerFrame.rounded()),
                linkKBps: snap.linkKBps,
                ackMs: Int32(snap.ackMs),
                effectiveQuality: Int32(snap.effectiveQuality),
                codecLabel: snap.phase == .paused ? "\(snap.codec) · en pausa" : snap.codec
            )
            PillionLiveActivityBridge.startIfNeeded(bikeName: "Yamaha", presentation: presentation)
        case .error:
            setBroadcastActive(true)
            controller.setError(message: snap.error ?? "Error de conexión")
            PillionLiveActivityBridge.update(presentation: presentation)
        }
    }
}

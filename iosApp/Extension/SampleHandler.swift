import Foundation
import ReplayKit
import CoreMedia
import CoreVideo
import ImageIO
import ExternalAccessory
import UserNotifications
import os
import PillionCore

/// Extension logging that survives `log collect`: NSLog content is privacy-redacted (<private>) in
/// collected archives, so use os_log with %{public} to keep FPS/ACK/codec stats readable.
private let extOSLog = OSLog(subsystem: "app.pillion.ext", category: "stream")
func extLog(_ s: String) {
    os_log("%{public}@", log: extOSLog, type: .default, s)
    DebugLog.append(s)
}

/// Broadcast Upload Extension: captures the whole screen system-wide and streams it to the Yamaha
/// MT-07 / MT-09 / XSR / R9 / XMAX dash over NaviLite (MFi ExternalAccessory iAP2).
class SampleHandler: RPBroadcastSampleHandler {
    private struct CaptureGeomKey: Equatable {
        let fmt: OSType
        let w: Int
        let h: Int
        let orient: UInt32
    }

    private let stateCond = NSCondition()
    private var running = false
    private var activeConn: DashConn?
    private var latestSlot: (pb: CVPixelBuffer, orient: CGImagePropertyOrientation, captureAt: Double)?
    private var settingsDirty = false
    private var liveSettings = BroadcastSettingsSnapshot()
    private var lastLoggedGeomKey: CaptureGeomKey?
    private var firstFrameAuditLogged = false
    private let statsQueue = DispatchQueue(label: "app.pillion.ext.stats", qos: .utility)

    // Shared streaming state guarded by `stateCond` while a session is active.
    private var controller = StreamingController()
    private var readerDone = false
    private var sessionTransport = "bike"
    private var dash = NaviLite.defaultDashSize
    private var disconnectTracker = DisconnectAlertTracker()
    private var eaObservers: [NSObjectProtocol] = []

    // Per-1s telemetry accumulators (guarded by `stateCond`).
    private var statAcks = 0
    private var statAckBytes = 0
    private var statAckMsTotal = 0.0
    private var statEncodeMsTotal = 0.0
    private var statScaleMsTotal = 0.0
    private var statJpegMsTotal = 0.0
    private var statEncodedFrames = 0
    private var statLastEffQ = 40
    private var statLastFrameKB = 0.0
    private var statLastBudgetKB = 0.0
    private var ignoredAckLogCount = 0

    // Reusable low-RAM imaging objects owned solely by the sender thread.
    // Benchmarked on macOS/iOS: Lanczos3 (`highQualityResampling: false`) is ~15-20% faster with
    // slightly smaller JPEG bytes and equal/higher road-label text-SSIM than Lanczos5.
    private let downscaler = FrameDownscaler(highQualityResampling: false)
    private let encoder = CompactJPEGEncoder()
    private var workFrame = Frame420(width: 480, height: 240)
    private var lastSentFrame = Frame420(width: 480, height: 240)
    private var hasLastSentFrame = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let initialSettings = BroadcastConfig.liveSettings()
        stateCond.lock()
        running = true
        liveSettings = initialSettings
        settingsDirty = false
        lastLoggedGeomKey = nil
        firstFrameAuditLogged = false
        stateCond.unlock()

        DebugLog.rotate(header: logHeader(settings: initialSettings))
        extLog("PillionExt: settings — fps=\(initialSettings.maxFps) q=\(initialSettings.quality) preset=\(initialSettings.preset.rawValue) layout=\(initialSettings.layout.rawValue) codec=\(initialSettings.codec.rawValue)")
        registerSettingsObserver()
        registerAccessoryObservers()
        disconnectTracker.reset()
        publishStats(phase: .waiting)
        BroadcastSignal.post(BroadcastSignal.started)

        let sessionThread = Thread { [weak self] in self?.sessionLoop() }
        sessionThread.name = "pillion-session"
        sessionThread.qualityOfService = .userInitiated
        sessionThread.start()
    }

    private func logHeader(settings: BroadcastSettingsSnapshot) -> String {
        let info = AppGroup.appInfo
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let group = AppGroup.id.map { "resolved \($0)" } ?? "UNAVAILABLE (tried \(AppGroup.candidates))"
        let memStr = Self.availableMemoryMB().map { "\($0)MB avail" } ?? "?MB"
        return "Pillion \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")) — "
            + "\(ProcessInfo.processInfo.operatingSystemVersionString) — \(model) — \(memStr) — "
            + "fps=\(settings.maxFps) q=\(settings.quality) preset=\(settings.preset.rawValue) "
            + "layout=\(settings.layout.rawValue) codec=\(settings.codec.rawValue) — app group \(group)"
    }

    private static func availableMemoryMB() -> Int? {
        #if os(iOS)
        return Int(os_proc_available_memory() / (1024 * 1024))
        #else
        return nil
        #endif
    }

    private func registerSettingsObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        let cb: CFNotificationCallback = { _, observer, _, _, _ in
            guard let observer = observer else { return }
            let handler = Unmanaged<SampleHandler>.fromOpaque(observer).takeUnretainedValue()
            handler.markSettingsDirty()
        }
        CFNotificationCenterAddObserver(
            center, me, cb,
            BroadcastSignal.settingsChanged as CFString, nil, .deliverImmediately
        )
    }

    private func unregisterSettingsObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let me = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(center, me, CFNotificationName(BroadcastSignal.settingsChanged as CFString), nil)
    }

    private func registerAccessoryObservers() {
        let mgr = EAAccessoryManager.shared()
        mgr.registerForLocalNotifications()
        let nc = NotificationCenter.default
        let connectObs = nc.addObserver(forName: .EAAccessoryDidConnect, object: nil, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            self.stateCond.lock()
            self.stateCond.broadcast()
            self.stateCond.unlock()
        }
        let disconnectObs = nc.addObserver(forName: .EAAccessoryDidDisconnect, object: nil, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            let stillPresent = EAAccessoryManager.shared().connectedAccessories.contains {
                $0.protocolStrings.contains(BroadcastConfig.dashProtocol)
            }
            if !stillPresent {
                self.stateCond.lock()
                let conn = self.activeConn
                let transport = self.sessionTransport
                self.stateCond.broadcast()
                self.stateCond.unlock()
                if transport == "bike", let conn = conn {
                    extLog("PillionExt: EAAccessoryDidDisconnect — closing active bike session")
                    conn.close()
                }
            }
        }
        eaObservers = [connectObs, disconnectObs]
    }

    private func unregisterAccessoryObservers() {
        let nc = NotificationCenter.default
        for obs in eaObservers {
            nc.removeObserver(obs)
        }
        eaObservers.removeAll()
        EAAccessoryManager.shared().unregisterForLocalNotifications()
    }

    private func notifyBikeDisconnectedIfNeeded() {
        let now = StreamingController.monotonicNow()
        stateCond.lock()
        let settings = liveSettings
        let intentionalStop = !running
        let paused = controller.dashPaused
        let shouldAlert = disconnectTracker.shouldNotifyOnDisconnect(
            alertEnabled: settings.disconnectAlertEnabled,
            isIntentionalStop: intentionalStop,
            now: now,
            dashPaused: paused
        )
        stateCond.unlock()
        guard shouldAlert else { return }

        let content = UNMutableNotificationContent()
        content.title = "Moto desconectada"
        content.body = "Se perdió la conexión con el cuadro. Se reconectará automáticamente al volver el contacto."
        if settings.disconnectAlertSound {
            content.sound = .default
        }
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let req = UNNotificationRequest(identifier: "app.pillion.disconnect", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            if let error = error {
                extLog("PillionExt: disconnect notification error: \(error.localizedDescription)")
            }
        }
        extLog("PillionExt: sent local disconnect notification (sound=\(settings.disconnectAlertSound))")
    }

    private func clearDisconnectNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["app.pillion.disconnect"])
    }

    private func waitInSessionLoop(_ seconds: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        stateCond.lock()
        if running {
            _ = stateCond.wait(until: deadline)
        }
        stateCond.unlock()
    }

    private func markSettingsDirty() {
        stateCond.lock()
        settingsDirty = true
        stateCond.broadcast()
        stateCond.unlock()
    }

    private func isRunning() -> Bool {
        stateCond.lock()
        defer { stateCond.unlock() }
        return running
    }

    // MARK: - Session / Reconnect Loop

    private func sessionLoop() {
        var lastList = ""
        var lastTransport = ""

        while isRunning() {
            let accs = EAAccessoryManager.shared().connectedAccessories
            let list = accs.map { "\($0.name) \($0.protocolStrings)" }.joined(separator: "; ")
            if list != lastList {
                lastList = list
                extLog("PillionExt: \(accs.count) accessory(ies): \(list)")
            }

            var c: DashConn?
            var transport = "bike"
            if accs.contains(where: { $0.protocolStrings.contains(BroadcastConfig.dashProtocol) }) {
                c = EAConn()
            }
            #if DEBUG
            if c == nil {
                c = TCPConn(host: BroadcastConfig.emulatorHost, port: BroadcastConfig.emulatorPort)
                transport = "emulator"
            }
            #endif

            guard let next = c else {
                if lastTransport != "waiting" {
                    lastTransport = "waiting"
                    extLog("PillionExt: waiting for bike")
                    publishStats(phase: .waiting)
                }
                waitInSessionLoop(1.0)
                continue
            }

            if transport != lastTransport {
                lastTransport = transport
                extLog("PillionExt: transport = \(transport)")
            }
            next.logger = { s in extLog("PillionExt: \(s)") }

            stateCond.lock()
            activeConn = next
            sessionTransport = transport
            stateCond.unlock()

            publishStats(phase: .connecting)
            do {
                try next.connect()
                try handshake(conn: next)
                stateCond.lock()
                disconnectTracker.onHandshakeSucceeded()
                stateCond.unlock()
                clearDisconnectNotification()
                streamSession(conn: next)
            } catch {
                let msg = (error as NSError).localizedDescription
                extLog("PillionExt session err: \(msg)")
                publishStats(phase: .reconnecting, error: msg)
                next.close()
                notifyBikeDisconnectedIfNeeded()
            }

            stateCond.lock()
            if activeConn === next { activeConn = nil }
            stateCond.unlock()

            if isRunning() {
                extLog("PillionExt: session ended — retrying")
                publishStats(phase: .reconnecting)
                notifyBikeDisconnectedIfNeeded()
                waitInSessionLoop(1.5)
            }
        }
    }

    private func handshake(conn: DashConn) throws {
        var f = try conn.readFrame(timeout: 12)
        while f.svc != Int(NaviLite.Service.esnUpdate) { f = try conn.readFrame(timeout: 12) }
        conn.write(NaviLite.frame(NaviLite.frameTypePhone, NaviLite.Service.esnAck, NaviLite.pdtValue, [1, 0]))
        conn.write(NaviLite.frame(NaviLite.frameTypePhone, NaviLite.Service.authRequest, NaviLite.pdtPointer, NaviLite.hexB("1c07000100000000")))

        f = try conn.readFrame(timeout: 12)
        while f.svc != Int(NaviLite.Service.secData) { f = try conn.readFrame(timeout: 12) }
        guard let ackPayload = NaviLite.secDataAckPayload(f.payload) else {
            throw NSError(domain: "PillionExt", code: 2, userInfo: [NSLocalizedDescriptionKey: "malformed SEC_DATA (\(f.payload.count)B)"])
        }
        conn.write(NaviLite.frame(NaviLite.frameTypePhone, NaviLite.Service.secDataAck, NaviLite.pdtPointer, ackPayload))

        let ccu = NaviLite.partNumber(f.payload)
        let resolvedDash = NaviLite.dashSize(ccuPartNumber: ccu)
        stateCond.lock()
        dash = resolvedDash
        stateCond.unlock()

        let dw = Int(resolvedDash.width), dh = Int(resolvedDash.height)
        if workFrame.width != dw || workFrame.height != dh {
            workFrame = Frame420(width: dw, height: dh)
            lastSentFrame = Frame420(width: dw, height: dh)
            hasLastSentFrame = false
        }
        extLog("PillionExt: CCU \(ccu) — dash \(dw)x\(dh)")

        for (s, p, pl) in NaviLite.setupBurst {
            conn.write(NaviLite.frame(NaviLite.frameTypePhone, s, p, pl))
        }
        extLog("PillionExt: auth + setup done")
    }

    // MARK: - Dedicated Reader + Event-Driven Pipelined Sender

    private func streamSession(conn: DashConn) {
        let now = StreamingController.monotonicNow()
        stateCond.lock()
        let settings = liveSettings
        controller = StreamingController(initialCodec: settings.codec, now: now, ackTimeoutSec: 2.0, deadLinkTimeoutSec: 8.0)
        readerDone = false
        statAcks = 0; statAckBytes = 0; statAckMsTotal = 0
        statEncodeMsTotal = 0; statScaleMsTotal = 0; statJpegMsTotal = 0; statEncodedFrames = 0
        statLastEffQ = settings.quality; statLastFrameKB = 0; statLastBudgetKB = 0; ignoredAckLogCount = 0
        stateCond.unlock()

        encoder.reset(maxQuality: settings.quality)
        firstFrameAuditLogged = false

        let readerThread = Thread { [weak self] in
            self?.readerLoop(conn: conn)
        }
        readerThread.name = "pillion-ack-reader"
        readerThread.qualityOfService = .userInitiated
        readerThread.start()

        let linkDead = pushLoop(conn: conn)

        // Graceful drain BEFORE close when shutting down cleanly (prevents Issue #26 CCU hang).
        if !linkDead {
            conn.drainOutput(timeout: 0.20)
        }
        conn.close()
        stateCond.lock()
        let joinDeadline = Date(timeIntervalSinceNow: 1.5)
        while !readerDone {
            if !stateCond.wait(until: joinDeadline) { break }
        }
        stateCond.unlock()
    }

    private func readerLoop(conn: DashConn) {
        defer {
            stateCond.lock()
            readerDone = true
            stateCond.broadcast()
            stateCond.unlock()
        }
        while isRunning() && !conn.isClosed {
            do {
                let frame = try conn.readFrame(timeout: 0.5)
                let arrivedAt = StreamingController.monotonicNow()
                if frame.svc == Int(NaviLite.Service.imageAck) {
                    stateCond.lock()
                    let prevMode = controller.ackMode
                    let match = controller.onImageAck(payload: frame.payload, receivedAt: arrivedAt)
                    if let mf = match.matchedFrame {
                        statAcks += 1
                        statAckBytes += mf.wireBytes
                        if let accMs = match.acceptanceToAckMs {
                            statAckMsTotal += accMs
                        } else if let e2e = match.endToEndMs {
                            statAckMsTotal += e2e
                        }
                        if prevMode != controller.ackMode {
                            extLog("PillionExt: ACK mode -> \(controller.ackMode.rawValue) (window=\(controller.maxInFlight), payload=\(frame.payload.count)B)")
                        }
                    } else if let ignored = match.ignoredSeq {
                        ignoredAckLogCount += 1
                        if ignoredAckLogCount <= 3 || ignoredAckLogCount % 20 == 0 {
                            extLog("PillionExt: ignored stale/unknown IMAGE_ACK seq=\(ignored) (total=\(ignoredAckLogCount))")
                        }
                    }
                    stateCond.broadcast()
                    stateCond.unlock()
                } else {
                    stateCond.lock()
                    controller.onAnyInboundFrame(receivedAt: arrivedAt)
                    let isContentCmd = (frame.svc == Int(NaviLite.Service.startContentUpdate)
                        || frame.svc == Int(NaviLite.Service.stopContentUpdate))
                    let wasPaused = controller.dashPaused
                    if isContentCmd {
                        controller.onDashCommand(serviceType: frame.svc, payload: frame.payload)
                    }
                    let nowPaused = controller.dashPaused
                    if isContentCmd && wasPaused != nowPaused {
                        if nowPaused {
                            disconnectTracker.onDashPaused(at: arrivedAt)
                        } else {
                            disconnectTracker.onDashResumed()
                        }
                    }
                    if isContentCmd { stateCond.broadcast() }
                    stateCond.unlock()
                    if isContentCmd && wasPaused != nowPaused {
                        extLog("PillionExt: dash \(nowPaused ? "paused" : "resumed") NAVI_IMAGE (svc \(frame.svc))")
                        publishStats(phase: nowPaused ? .paused : .streaming)
                    }
                }
            } catch {
                if conn.isClosed || !isRunning() { break }
            }
        }
    }

    /// Returns true if exited due to dead link / connection failure, false on clean broadcast stop.
    private func pushLoop(conn: DashConn) -> Bool {
        var cachedJpeg: Data?
        // If we already have a captured frame from before a reconnect, re-encode & ship it immediately
        // so a static screen never leaves the dash blank after reconnect.
        var needsReencode = hasLastSentFrame
        var sharpenedStatic = false
        var lastActiveMotionAt = 0.0
        var consecutiveAuditFailures = 0
        var nextSendDeadline = StreamingController.monotonicNow()
        var lastShipAt = 0.0
        var lastStatsAt = StreamingController.monotonicNow()
        var lastSettingsPollAt = StreamingController.monotonicNow()
        var lastLayout = liveSettings.layout

        while true {
            let now = StreamingController.monotonicNow()

            // Hot-reload live settings on Darwin signal OR every 2s fallback (always advance poll timestamp!).
            var reloadNow = false
            stateCond.lock()
            let pollDue = (now - lastSettingsPollAt) >= 2.0
            if settingsDirty || pollDue {
                reloadNow = settingsDirty || (pollDue && AppGroup.container != nil)
                settingsDirty = false
                if pollDue { lastSettingsPollAt = now }
            }
            stateCond.unlock()

            if reloadNow {
                lastSettingsPollAt = now
                let updated = BroadcastConfig.liveSettings()
                stateCond.lock()
                let changed = (updated != liveSettings)
                if changed {
                    let oldCodec = liveSettings.codec
                    liveSettings = updated
                    if updated.codec != oldCodec {
                        controller.updateCodecPreference(updated.codec)
                        cachedJpeg = nil
                        if hasLastSentFrame { needsReencode = true }
                    }
                }
                stateCond.unlock()
                if changed {
                    sharpenedStatic = false
                    if updated.layout != lastLayout {
                        hasLastSentFrame = false
                        cachedJpeg = nil
                        needsReencode = false
                        lastLayout = updated.layout
                    }
                    extLog("PillionExt: live settings updated — fps=\(updated.maxFps) q=\(updated.quality) preset=\(updated.preset.rawValue) layout=\(updated.layout.rawValue) codec=\(updated.codec.rawValue)")
                }
            }

            // Event-driven wait under `stateCond` (ZERO 15ms polling!).
            stateCond.lock()
            if !running {
                stateCond.unlock()
                return false
            }
            if conn.isClosed || readerDone {
                stateCond.unlock()
                return true
            }

            let timeoutRes = controller.checkTimeouts(now: now)
            if timeoutRes.timedOutFrames > 0 || timeoutRes.linkDead {
                if let fallbackTier = timeoutRes.fellBackToTier {
                    extLog("PillionExt: no ACK on previous codec -> auto-fallback to \(fallbackTier.rawValue)")
                    encoder.reset(maxQuality: liveSettings.quality)
                    firstFrameAuditLogged = false
                    cachedJpeg = nil
                    if hasLastSentFrame { needsReencode = true }
                } else if timeoutRes.resetPreferredTier {
                    extLog("PillionExt: dash silent across all tiers -> resetting to \(controller.activeCodecTier.rawValue)")
                    encoder.reset(maxQuality: liveSettings.quality)
                    cachedJpeg = nil
                    if hasLastSentFrame { needsReencode = true }
                } else if timeoutRes.timedOutFrames > 0 {
                    extLog("PillionExt: IMAGE_ACK timeout (consecutive=\(controller.consecutiveTimeouts), est=\(Int(controller.estimatedBps / 1024))KB/s)")
                }
                if timeoutRes.linkDead {
                    stateCond.unlock()
                    extLog("PillionExt: no inbound traffic for \(Int(controller.deadLinkTimeoutSec))s — link dead")
                    return true
                }
            }

            let settings = liveSettings
            let sendInterval = 1.0 / Double(max(1, min(settings.maxFps, 30)))
            let canSend = controller.canSendNow
            let hasSlot = (latestSlot != nil)
            let activeTier = controller.activeCodecTier
            let canReencodeStatic = !hasSlot && needsReencode && hasLastSentFrame
            let sharpEligible = hasLastSentFrame && !sharpenedStatic
                && activeTier == .compactTurbo
                && encoder.currentLumaScalePct > CompactJPEGEncoder.qualityToMinScalePct(settings.quality) + 12.0
            let canSharpenNow = !hasSlot && !canReencodeStatic && sharpEligible
            let needIdleSharpen = canSharpenNow && lastActiveMotionAt > 0 && (now - lastActiveMotionAt) >= 0.35
            let needKeepAlive = !hasSlot && !canReencodeStatic && !needIdleSharpen && cachedJpeg != nil && lastShipAt > 0 && (now - lastShipAt) >= 1.0
            let pacingReady = now >= nextSendDeadline

            if !(canSend && pacingReady && (hasSlot || canReencodeStatic || needIdleSharpen || needKeepAlive)) {
                var waitUntilSec = 0.25
                if canSend && (hasSlot || canReencodeStatic || needIdleSharpen || needKeepAlive) && !pacingReady {
                    waitUntilSec = max(0.001, nextSendDeadline - now)
                } else if canSend && canSharpenNow && lastActiveMotionAt > 0 {
                    waitUntilSec = max(0.005, min(0.25, 0.35 - (now - lastActiveMotionAt)))
                } else if canSend && !hasSlot && cachedJpeg != nil && lastShipAt > 0 {
                    waitUntilSec = max(0.005, min(0.25, 1.0 - (now - lastShipAt)))
                }
                _ = stateCond.wait(until: Date(timeIntervalSinceNow: waitUntilSec))
                stateCond.unlock()
                maybePublishStats(now: StreamingController.monotonicNow(), lastStatsAt: &lastStatsAt)
                continue
            }

            var taken = latestSlot
            latestSlot = nil
            let byteBudget = controller.targetByteBudget(preset: settings.preset, targetFps: settings.maxFps)
            statLastBudgetKB = Double(byteBudget) / 1024.0
            stateCond.unlock()

            let jpegToShip: Data
            let captureTs: Double
            let isKeepAliveFrame: Bool

            if let item = taken {
                captureTs = item.captureAt
                let tEnc0 = StreamingController.monotonicNow()
                var downscaled: DownscaledFrame?
                autoreleasepool {
                    downscaled = downscaler.downscale(
                        item.pb, orientation: item.orient, layout: settings.layout, into: workFrame
                    )
                }
                let scaleMs = (StreamingController.monotonicNow() - tEnc0) * 1000.0
                // Explicitly drop the ReplayKit CVPixelBuffer BEFORE dirty-check, JPEG encode, and I/O!
                taken = nil

                guard let ds = downscaled else {
                    Thread.sleep(forTimeInterval: 0.01)
                    continue
                }

                // 16x16 luma + 8x8 chroma block SAD dirty-frame gate:
                // When ReplayKit keeps delivering unchanged buffers on a static screen, NEVER
                // re-encode them as active motion — instead fire one-shot idle sharpen at >=350ms
                // or ship `cachedJpeg` at >=1.0s with `isKeepAlive: true` (0 ms JPEG encode!).
                if case .yuv420(let curYuv) = ds,
                   hasLastSentFrame,
                   !needsReencode,
                   !curYuv.differs(from: lastSentFrame) {
                    let afterDiff = StreamingController.monotonicNow()
                    if sharpEligible && lastActiveMotionAt > 0 && (afterDiff - lastActiveMotionAt) >= 0.35 {
                        let tSharp0 = afterDiff
                        guard let jpg = encodeAndAudit(
                            ds: .yuv420(lastSentFrame), tier: activeTier, settings: settings, byteBudget: byteBudget,
                            tEnc0: tSharp0, scaleMs: 0.0, sharpStatic: true, consecutiveAuditFailures: &consecutiveAuditFailures
                        ) else {
                            sharpenedStatic = true
                            continue
                        }
                        sharpenedStatic = true
                        cachedJpeg = jpg
                        jpegToShip = jpg
                        isKeepAliveFrame = true
                    } else if (afterDiff - lastShipAt) >= 1.0, let cached = cachedJpeg {
                        jpegToShip = cached
                        isKeepAliveFrame = true
                    } else {
                        nextSendDeadline = max(nextSendDeadline, afterDiff + sendInterval)
                        maybePublishStats(now: afterDiff, lastStatsAt: &lastStatsAt)
                        continue
                    }
                } else {
                    guard let jpg = encodeAndAudit(
                        ds: ds, tier: activeTier, settings: settings, byteBudget: byteBudget,
                        tEnc0: tEnc0, scaleMs: scaleMs, consecutiveAuditFailures: &consecutiveAuditFailures
                    ) else {
                        continue
                    }

                    if case .yuv420(let curYuv) = ds {
                        lastSentFrame.copy(from: curYuv)
                        hasLastSentFrame = true
                    }
                    needsReencode = false
                    sharpenedStatic = false
                    lastActiveMotionAt = StreamingController.monotonicNow()
                    cachedJpeg = jpg
                    jpegToShip = jpg
                    isKeepAliveFrame = false
                }
            } else if needsReencode && hasLastSentFrame {
                // Re-encode the retained tiny 480x240 YUV420 frame under the newly selected/fallback tier.
                captureTs = now
                let tEnc0 = StreamingController.monotonicNow()
                guard let jpg = encodeAndAudit(
                    ds: .yuv420(lastSentFrame), tier: activeTier, settings: settings, byteBudget: byteBudget,
                    tEnc0: tEnc0, scaleMs: 0.0, consecutiveAuditFailures: &consecutiveAuditFailures
                ) else {
                    continue
                }
                needsReencode = false
                sharpenedStatic = false
                cachedJpeg = jpg
                jpegToShip = jpg
                isKeepAliveFrame = false
            } else if needIdleSharpen {
                // One-shot sharpen after 350ms static: snap street names crisp at full maxQuality
                // without disturbing adaptive motion scale.
                captureTs = now
                let tEnc0 = StreamingController.monotonicNow()
                guard let jpg = encodeAndAudit(
                    ds: .yuv420(lastSentFrame), tier: activeTier, settings: settings, byteBudget: byteBudget,
                    tEnc0: tEnc0, scaleMs: 0.0, sharpStatic: true, consecutiveAuditFailures: &consecutiveAuditFailures
                ) else {
                    sharpenedStatic = true
                    continue
                }
                sharpenedStatic = true
                cachedJpeg = jpg
                jpegToShip = jpg
                isKeepAliveFrame = true
            } else if let cached = cachedJpeg {
                captureTs = now
                jpegToShip = cached
                isKeepAliveFrame = true
            } else {
                continue
            }

            let enqueuedAt = StreamingController.monotonicNow()
            stateCond.lock()
            if !running {
                stateCond.unlock()
                return false
            }
            if conn.isClosed {
                stateCond.unlock()
                return true
            }
            let seq = controller.allocateSequence()
            let segments = NaviLite.imageFrameSegments(imageType: 3, seq: seq, jpeg: jpegToShip)
            let wireBytes = segments.reduce(0) { $0 + $1.count }
            controller.onFrameEnqueued(
                seq: seq, wireBytes: wireBytes, captureAt: captureTs,
                enqueuedAt: enqueuedAt, isKeepAlive: isKeepAliveFrame
            )
            stateCond.unlock()

            conn.writeSegments(segments) { [weak self] acceptedAt in
                guard let self = self else { return }
                self.stateCond.lock()
                self.controller.onFrameStreamAccepted(seq: seq, acceptedAt: acceptedAt)
                self.stateCond.broadcast()
                self.stateCond.unlock()
            }

            lastShipAt = enqueuedAt
            let advanced = nextSendDeadline + sendInterval
            nextSendDeadline = advanced < enqueuedAt ? (enqueuedAt + sendInterval) : advanced

            maybePublishStats(now: StreamingController.monotonicNow(), lastStatsAt: &lastStatsAt)
        }
    }

    private func encodeAndAudit(
        ds: DownscaledFrame,
        tier: ActiveCodecTier,
        settings: BroadcastSettingsSnapshot,
        byteBudget: Int,
        tEnc0: Double,
        scaleMs: Double,
        sharpStatic: Bool = false,
        consecutiveAuditFailures: inout Int
    ) -> Data? {
        let tJpg0 = StreamingController.monotonicNow()
        guard let encoded = autoreleasepool(invoking: {
            if sharpStatic {
                return encoder.encodeSharpStatic(
                    ds,
                    tier: tier,
                    preset: settings.preset,
                    maxQuality: settings.quality
                )
            }
            return encoder.encodeToBudget(
                ds,
                tier: tier,
                preset: settings.preset,
                maxQuality: settings.quality,
                targetBudgetBytes: byteBudget
            )
        }) else {
            Thread.sleep(forTimeInterval: 0.01)
            return nil
        }

        let tDone = StreamingController.monotonicNow()
        let jpegMs = (tDone - tJpg0) * 1000.0
        let encMs = (tDone - tEnc0) * 1000.0
        let dw = workFrame.width, dh = workFrame.height
        let auditIssues = JPEGAudit.validate(encoded.data, width: dw, height: dh)
        let finalJpg: Data
        if auditIssues.isEmpty {
            finalJpg = encoded.data
            consecutiveAuditFailures = 0
        } else if let stripped = JPEGAudit.strip(encoded.data),
                  JPEGAudit.validate(stripped, width: dw, height: dh).isEmpty {
            finalJpg = stripped
            consecutiveAuditFailures = 0
        } else {
            consecutiveAuditFailures += 1
            if consecutiveAuditFailures == 1 {
                extLog("PillionExt: JPEG audit failed on \(tier.shortLabel) (\(auditIssues.joined(separator: ", ")))")
            } else if consecutiveAuditFailures >= 3 {
                stateCond.lock()
                let next = controller.forceFallbackAfterAuditFailure()
                stateCond.unlock()
                if let next = next {
                    extLog("PillionExt: 3 consecutive audit failures -> switching codec to \(next.rawValue)")
                    encoder.reset(maxQuality: settings.quality)
                    firstFrameAuditLogged = false
                }
                consecutiveAuditFailures = 0
            }
            Thread.sleep(forTimeInterval: 0.01)
            return nil
        }

        if !firstFrameAuditLogged {
            firstFrameAuditLogged = true
            extLog("PillionExt: first \(tier.shortLabel) frame — \(JPEGAudit.describeSegments(finalJpg)) (\(String(format: "%.1f", encMs))ms)")
        }

        stateCond.lock()
        statEncodeMsTotal += encMs
        statScaleMsTotal += scaleMs
        statJpegMsTotal += jpegMs
        statEncodedFrames += 1
        statLastEffQ = encoded.effectiveQuality
        statLastFrameKB = Double(finalJpg.count) / 1024.0
        stateCond.unlock()
        return finalJpg
    }

    private func maybePublishStats(now: Double, lastStatsAt: inout Double) {
        let dt = now - lastStatsAt
        guard dt >= 1.0 else { return }
        lastStatsAt = now

        stateCond.lock()
        let acks = statAcks
        let ackBytes = statAckBytes
        let ackMsAvg = acks > 0 ? Int((statAckMsTotal / Double(acks)).rounded()) : Int((controller.estimatedAckLatencySec * 1000.0).rounded())
        let encMsAvg = statEncodedFrames > 0 ? (statEncodeMsTotal / Double(statEncodedFrames)) : 0.0
        let scaleMsAvg = statEncodedFrames > 0 ? (statScaleMsTotal / Double(statEncodedFrames)) : 0.0
        let jpegMsAvg = statEncodedFrames > 0 ? (statJpegMsTotal / Double(statEncodedFrames)) : 0.0
        let effQ = statLastEffQ
        let lastKB = statLastFrameKB
        let budgetKB = statLastBudgetKB
        let estKBps = controller.estimatedBps / 1024.0
        let tier = controller.activeCodecTier
        let ackMode = controller.ackMode
        let window = controller.maxInFlight
        let paused = controller.dashPaused
        let transport = sessionTransport
        let dashStr = "\(Int(dash.width))x\(Int(dash.height))"
        statAcks = 0; statAckBytes = 0; statAckMsTotal = 0
        statEncodeMsTotal = 0; statScaleMsTotal = 0; statJpegMsTotal = 0; statEncodedFrames = 0
        stateCond.unlock()

        let fps = Double(acks) / dt
        let avgKB = acks > 0 ? (Double(ackBytes) / 1024.0 / Double(acks)) : lastKB
        let linkKBps = acks > 0 ? (Double(ackBytes) / 1024.0 / dt) : 0.0
        let availMB = Self.availableMemoryMB()

        let memPart = availMB.map { " mem\($0)MB" } ?? ""
        let modeTag = ackMode == .sequenceBased ? "seq\(window)" : "w1"
        let fpsS = String(format: "%.1f", fps)
        let kbS = String(format: "%.1f", avgKB)
        let budS = String(format: "%.1f", budgetKB)
        let kbpsS = String(format: "%.1f", linkKBps)
        let estS = String(format: "%.0f", estKBps)
        let encS = String(format: "%.1f", encMsAvg)
        let scS = String(format: "%.1f", scaleMsAvg)
        let jpS = String(format: "%.1f", jpegMsAvg)
        let logLine = "PillionExt: FPS \(fpsS)  \(kbS)KB/f (b\(budS))  \(kbpsS)KB/s (est \(estS))  ack \(ackMsAvg)ms  enc \(encS)ms (\(scS)+\(jpS))  Q\(effQ)  \(tier.shortLabel)/\(modeTag)\(memPart)"

        let snap = BroadcastStatsSnapshot(
            ts: Date().timeIntervalSince1970,
            phase: paused ? .paused : .streaming,
            fps: fps,
            kbPerFrame: avgKB,
            linkKBps: linkKBps,
            ackMs: ackMsAvg,
            encodeMs: encMsAvg,
            effectiveQuality: effQ,
            codec: tier.shortLabel,
            transport: transport,
            dash: dashStr,
            availableMemMB: availMB,
            error: nil
        )
        statsQueue.async {
            extLog(logLine)
            snap.write(to: AppGroup.container)
            BroadcastSignal.post(BroadcastSignal.stats)
        }
    }

    private func publishStats(phase: BroadcastStatsSnapshot.Phase, error: String? = nil) {
        stateCond.lock()
        let codecLabel = controller.activeCodecTier.shortLabel
        let transport = sessionTransport
        let dashStr = "\(Int(dash.width))x\(Int(dash.height))"
        stateCond.unlock()
        let snap = BroadcastStatsSnapshot(
            ts: Date().timeIntervalSince1970,
            phase: phase,
            codec: codecLabel,
            transport: transport,
            dash: dashStr,
            availableMemMB: Self.availableMemoryMB(),
            error: error
        )
        let emit = {
            snap.write(to: AppGroup.container)
            BroadcastSignal.post(BroadcastSignal.stats)
        }
        if phase == .idle {
            // Drain prior async stats writes in FIFO order before writing `.idle` on extension exit.
            statsQueue.sync(execute: emit)
        } else {
            statsQueue.async(execute: emit)
        }
    }

    // MARK: - ReplayKit Sample Capture (Holds <= 1 IOSurface)

    override func processSampleBuffer(_ sb: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let captureAt = StreamingController.monotonicNow()

        var orient = CGImagePropertyOrientation.up
        if let n = CMGetAttachment(sb, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let o = CGImagePropertyOrientation(rawValue: n.uint32Value) {
            orient = o
        }
        let fix: CGImagePropertyOrientation
        switch orient {
        case .left: fix = .right
        case .right: fix = .left
        case .leftMirrored: fix = .rightMirrored
        case .rightMirrored: fix = .leftMirrored
        default: fix = orient
        }

        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let geomKey = CaptureGeomKey(fmt: fmt, w: w, h: h, orient: orient.rawValue)

        var shouldLogFormat = false
        stateCond.lock()
        guard running else {
            stateCond.unlock()
            return
        }
        if lastLoggedGeomKey != geomKey {
            lastLoggedGeomKey = geomKey
            shouldLogFormat = true
        }
        latestSlot = (pb, fix, captureAt)
        stateCond.signal()
        stateCond.unlock()

        if shouldLogFormat {
            let fourcc = String(bytes: [
                UInt8((fmt >> 24) & 0xff), UInt8((fmt >> 16) & 0xff),
                UInt8((fmt >> 8) & 0xff), UInt8(fmt & 0xff),
            ], encoding: .ascii) ?? String(format: "0x%08x", fmt)
            let planes = CVPixelBufferGetPlaneCount(pb)
            let iosurf = (CVPixelBufferGetIOSurface(pb) != nil)
            let mem = Self.availableMemoryMB().map { "\($0)MB avail" } ?? "?MB"
            extLog("PillionExt: capture format=\(fourcc) \(w)x\(h) planes=\(planes) iosurface=\(iosurf) orient=\(orient.rawValue)->\(fix.rawValue) \(mem)")
        }
    }

    override func broadcastFinished() {
        unregisterSettingsObserver()
        unregisterAccessoryObservers()
        stateCond.lock()
        running = false
        latestSlot = nil
        let conn = activeConn
        stateCond.broadcast()
        stateCond.unlock()

        // Allow in-flight frame to finish writing cleanly before closing EASession.
        conn?.drainOutput(timeout: 0.20)
        conn?.close()

        clearDisconnectNotification()
        publishStats(phase: .idle)
        BroadcastSignal.post(BroadcastSignal.stopped)
    }
}

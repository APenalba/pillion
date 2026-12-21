import Foundation
import ReplayKit
import CoreMedia
import CoreVideo
import ImageIO
import ExternalAccessory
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
///
/// Architecture highlights (optimized for iPhone 16 Pro + 50 MB Broadcast Extension Jetsam limit):
/// - Zero-Metal CPU `vImage` anti-aliased downscaling directly on ReplayKit's 420f/420v planes
///   (drops peak RAM from ~40 MB to <18 MB and eliminates iOS's single-pass bilinear aliasing).
/// - Retains AT MOST 1 ReplayKit `CVPixelBuffer` (released immediately after ~1.5 ms downscale,
///   before JPEG encode or Bluetooth I/O — prevents ReplayKit pool starvation).
/// - Vendored `libjpeg-turbo` with navigation-tuned flat luma DQT + coarse chroma DQT + optimized
///   Huffman tables (-64..71% bytes at equal road-label sharpness), with automatic 3-tier hardware
///   compatibility fallback (`compactTurbo -> standardTurbo -> appleImageIO`).
/// - Dedicated `.userInitiated` inbound ACK reader thread with 16-bit LE sequence matching (auto
///   downgrading to single-flight FIFO if a CCU sends short ACKs), true throughput-based byte-budget
///   control (fixes Issue #32 quality collapse), and zero-copy segmented framing.
/// - Event-driven `NSCondition` wakeup (zero `usleep(15000)` polling) + 16x16 block SAD dirty-frame
///   gate + live Settings hot-reload + 1 Hz live telemetry pushed back to the iOS HomeScreen.
class SampleHandler: RPBroadcastSampleHandler {
    private let stateCond = NSCondition()
    private var running = false
    private var activeConn: DashConn?
    private var latestSlot: (pb: CVPixelBuffer, orient: CGImagePropertyOrientation, captureAt: Double)?
    private var settingsDirty = false
    private var liveSettings = BroadcastSettingsSnapshot()
    private var formatLogged = false
    private var firstFrameAuditLogged = false

    // Shared streaming state guarded by `stateCond` while a session is active.
    private var controller = StreamingController()
    private var readerDone = false
    private var sessionTransport = "bike"
    private var dash = NaviLite.defaultDashSize

    // Per-1s telemetry accumulators (guarded by `stateCond`).
    private var statAcks = 0
    private var statAckBytes = 0
    private var statAckMsTotal = 0.0
    private var statEncodeMsTotal = 0.0
    private var statEncodedFrames = 0
    private var statLastEffQ = 40
    private var statLastFrameKB = 0.0

    // Reusable low-RAM imaging objects owned solely by the sender thread.
    private let downscaler = FrameDownscaler(highQualityResampling: true)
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
        formatLogged = false
        firstFrameAuditLogged = false
        stateCond.unlock()

        DebugLog.rotate(header: logHeader(settings: initialSettings))
        extLog("PillionExt: settings — fps=\(initialSettings.maxFps) q=\(initialSettings.quality) preset=\(initialSettings.preset.rawValue) layout=\(initialSettings.layout.rawValue) codec=\(initialSettings.codec.rawValue)")
        registerSettingsObserver()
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
                Thread.sleep(forTimeInterval: 1.0)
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
                streamSession(conn: next)
            } catch {
                let msg = (error as NSError).localizedDescription
                extLog("PillionExt session err: \(msg)")
                publishStats(phase: .reconnecting, error: msg)
            }

            // Graceful drain before closing to avoid CCU stall (Issue #26).
            next.drainOutput(timeout: 0.20)
            next.close()

            stateCond.lock()
            if activeConn === next { activeConn = nil }
            stateCond.unlock()

            if isRunning() {
                extLog("PillionExt: session ended — retrying")
                publishStats(phase: .reconnecting)
                Thread.sleep(forTimeInterval: 1.5)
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
        dash = resolvedDash
        let dw = Int(resolvedDash.width), dh = Int(resolvedDash.height)
        if workFrame.width != dw || workFrame.height != dh {
            workFrame = Frame420(width: dw, height: dh)
            lastSentFrame = Frame420(width: dw, height: dh)
        }
        hasLastSentFrame = false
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
        controller = StreamingController(initialCodec: settings.codec, now: now, ackTimeoutSec: 1.2, deadLinkTimeoutSec: 5.0)
        readerDone = false
        statAcks = 0; statAckBytes = 0; statAckMsTotal = 0; statEncodeMsTotal = 0; statEncodedFrames = 0
        statLastEffQ = settings.quality; statLastFrameKB = 0
        stateCond.unlock()

        encoder.reset(maxQuality: settings.quality)
        firstFrameAuditLogged = false

        // Launch dedicated `.userInitiated` inbound reader thread so ACKs are timestamped immediately
        // upon arrival and dash commands (55/56) are never delayed by encoding or pacing sleeps.
        let readerThread = Thread { [weak self] in
            self?.readerLoop(conn: conn)
        }
        readerThread.name = "pillion-ack-reader"
        readerThread.qualityOfService = .userInitiated
        readerThread.start()

        pushLoop(conn: conn)

        // Ensure reader exits cleanly before sessionLoop closes/reopens.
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
                        extLog("PillionExt: ignored stale/unknown IMAGE_ACK seq=\(ignored)")
                    }
                    stateCond.broadcast()
                    stateCond.unlock()
                } else if frame.svc == Int(NaviLite.Service.startContentUpdate)
                            || frame.svc == Int(NaviLite.Service.stopContentUpdate) {
                    stateCond.lock()
                    let wasPaused = controller.dashPaused
                    controller.onDashCommand(serviceType: frame.svc, payload: frame.payload)
                    let nowPaused = controller.dashPaused
                    stateCond.broadcast()
                    stateCond.unlock()
                    if wasPaused != nowPaused {
                        extLog("PillionExt: dash \(nowPaused ? "paused" : "resumed") NAVI_IMAGE (svc \(frame.svc))")
                        publishStats(phase: nowPaused ? .paused : .streaming)
                    }
                }
            } catch {
                // Normal 0.5s read timeout lets us check `running` cleanly; only exit on link close.
                if conn.isClosed || !isRunning() { break }
            }
        }
    }

    private func pushLoop(conn: DashConn) {
        var cachedJpeg: Data?
        var nextSendDeadline = StreamingController.monotonicNow()
        var lastShipAt = 0.0
        var lastStatsAt = StreamingController.monotonicNow()
        var lastSettingsPollAt = StreamingController.monotonicNow()
        var lastLayout = liveSettings.layout

        while true {
            let now = StreamingController.monotonicNow()

            // Hot-reload live settings on Darwin signal OR every 2s fallback.
            var reloadNow = false
            stateCond.lock()
            if settingsDirty || (now - lastSettingsPollAt) >= 2.0 {
                reloadNow = settingsDirty || AppGroup.container != nil
                settingsDirty = false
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
                    }
                }
                stateCond.unlock()
                if changed {
                    if updated.layout != lastLayout {
                        hasLastSentFrame = false
                        lastLayout = updated.layout
                    }
                    extLog("PillionExt: live settings updated — fps=\(updated.maxFps) q=\(updated.quality) preset=\(updated.preset.rawValue) layout=\(updated.layout.rawValue) codec=\(updated.codec.rawValue)")
                }
            }

            // Acquire next eligible action under `stateCond` (event-driven wait — ZERO 15ms polling!).
            stateCond.lock()
            if !running || conn.isClosed || readerDone {
                stateCond.unlock()
                return
            }

            // Check ACK timeouts + automatic 3-tier codec fallback + dead-link watchdog.
            let timeoutRes = controller.checkTimeouts(now: now)
            if timeoutRes.timedOutFrames > 0 {
                if let fallbackTier = timeoutRes.fellBackToTier {
                    extLog("PillionExt: no ACK on previous codec -> auto-fallback to \(fallbackTier.rawValue)")
                    encoder.reset(maxQuality: liveSettings.quality)
                    firstFrameAuditLogged = false
                } else {
                    extLog("PillionExt: IMAGE_ACK timeout (consecutive=\(controller.consecutiveTimeouts), est=\(Int(controller.estimatedBps / 1024))KB/s)")
                }
                if timeoutRes.linkDead {
                    stateCond.unlock()
                    extLog("PillionExt: no IMAGE_ACK for \(Int(controller.deadLinkTimeoutSec))s — link dead")
                    return
                }
            }

            let settings = liveSettings
            let sendInterval = 1.0 / Double(max(1, min(settings.maxFps, 30)))
            let canSend = controller.canSendNow
            let hasSlot = (latestSlot != nil)
            let needKeepAlive = !hasSlot && cachedJpeg != nil && lastShipAt > 0 && (now - lastShipAt) >= 1.0
            let pacingReady = now >= nextSendDeadline

            if !(canSend && pacingReady && (hasSlot || needKeepAlive)) {
                // Compute exact next wakeup deadline so we sleep zero milliseconds longer than needed.
                var waitUntilSec = 0.25
                if canSend && (hasSlot || needKeepAlive) && !pacingReady {
                    waitUntilSec = max(0.001, nextSendDeadline - now)
                } else if canSend && !hasSlot && cachedJpeg != nil && lastShipAt > 0 {
                    waitUntilSec = max(0.005, min(0.25, 1.0 - (now - lastShipAt)))
                }
                _ = stateCond.wait(until: Date(timeIntervalSinceNow: waitUntilSec))
                stateCond.unlock()
                maybePublishStats(now: StreamingController.monotonicNow(), lastStatsAt: &lastStatsAt)
                continue
            }

            // Take ownership of the single latest pixel buffer slot immediately (releases on scope exit!).
            let taken = latestSlot
            latestSlot = nil
            let activeTier = controller.activeCodecTier
            let byteBudget = controller.targetByteBudget(preset: settings.preset, targetFps: settings.maxFps)
            stateCond.unlock()

            let jpegToShip: Data
            let captureTs: Double

            if let item = taken {
                captureTs = item.captureAt
                let tEnc0 = StreamingController.monotonicNow()
                var downscaled: DownscaledFrame?
                autoreleasepool {
                    downscaled = downscaler.downscale(
                        item.pb, orientation: item.orient, layout: settings.layout, into: workFrame
                    )
                }
                // `item.pb` is never retained past this line!

                guard let ds = downscaled else {
                    // Brief sleep on unexpected downscale failure prevents hot-spinning.
                    Thread.sleep(forTimeInterval: 0.01)
                    continue
                }

                // 16x16 block SAD dirty-frame gate: skip re-encoding visually identical frames
                // (refreshing from cached JPEG once/sec keeps the dash fresh with zero queue lag).
                if case .yuv420(let curYuv) = ds,
                   hasLastSentFrame,
                   !curYuv.differs(from: lastSentFrame),
                   (now - lastShipAt) < 1.0 {
                    maybePublishStats(now: StreamingController.monotonicNow(), lastStatsAt: &lastStatsAt)
                    continue
                }

                guard let encoded = autoreleasepool(invoking: {
                    encoder.encodeToBudget(
                        ds,
                        tier: activeTier,
                        preset: settings.preset,
                        maxQuality: settings.quality,
                        targetBudgetBytes: byteBudget
                    )
                }) else {
                    Thread.sleep(forTimeInterval: 0.01)
                    continue
                }

                let encMs = (StreamingController.monotonicNow() - tEnc0) * 1000.0
                let dw = workFrame.width, dh = workFrame.height
                let auditIssues = JPEGAudit.validate(encoded.data, width: dw, height: dh)
                let finalJpg: Data
                if auditIssues.isEmpty {
                    finalJpg = encoded.data
                } else if let stripped = JPEGAudit.strip(encoded.data),
                          JPEGAudit.validate(stripped, width: dw, height: dh).isEmpty {
                    finalJpg = stripped
                } else {
                    extLog("PillionExt: JPEG audit failed (\(auditIssues.joined(separator: ", "))) — skipping frame")
                    continue
                }

                if !firstFrameAuditLogged {
                    firstFrameAuditLogged = true
                    extLog("PillionExt: first \(activeTier.shortLabel) frame — \(JPEGAudit.describeSegments(finalJpg)) (\(String(format: "%.1f", encMs))ms)")
                }

                if case .yuv420(let curYuv) = ds {
                    lastSentFrame.copy(from: curYuv)
                    hasLastSentFrame = true
                }
                cachedJpeg = finalJpg
                jpegToShip = finalJpg

                stateCond.lock()
                statEncodeMsTotal += encMs
                statEncodedFrames += 1
                statLastEffQ = encoded.effectiveQuality
                statLastFrameKB = Double(finalJpg.count) / 1024.0
                stateCond.unlock()
            } else if let cached = cachedJpeg {
                // Static-screen 1 Hz keep-alive: zero re-encode, zero retained CVPixelBuffer!
                captureTs = now
                jpegToShip = cached
            } else {
                continue
            }

            // Enqueue zero-copy segmented NaviLite frame and track exact stream-acceptance timestamp.
            let enqueuedAt = StreamingController.monotonicNow()
            stateCond.lock()
            if !running || conn.isClosed {
                stateCond.unlock()
                return
            }
            let seq = controller.allocateSequence()
            let segments = NaviLite.imageFrameSegments(imageType: 3, seq: seq, jpeg: jpegToShip)
            let wireBytes = segments.reduce(0) { $0 + $1.count }
            controller.onFrameEnqueued(seq: seq, wireBytes: wireBytes, captureAt: captureTs, enqueuedAt: enqueuedAt)
            stateCond.unlock()

            conn.writeSegments(segments) { [weak self] acceptedAt in
                guard let self = self else { return }
                self.stateCond.lock()
                self.controller.onFrameStreamAccepted(seq: seq, acceptedAt: acceptedAt)
                self.stateCond.broadcast()
                self.stateCond.unlock()
            }

            lastShipAt = enqueuedAt
            // Absolute monotonic pacing: never add encode time to sendInterval, and never burst
            // old catch-up frames after a static pause.
            let advanced = nextSendDeadline + sendInterval
            nextSendDeadline = advanced < enqueuedAt ? (enqueuedAt + sendInterval) : advanced

            maybePublishStats(now: StreamingController.monotonicNow(), lastStatsAt: &lastStatsAt)
        }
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
        let effQ = statLastEffQ
        let lastKB = statLastFrameKB
        let estKBps = controller.estimatedBps / 1024.0
        let tier = controller.activeCodecTier
        let ackMode = controller.ackMode
        let paused = controller.dashPaused
        let transport = sessionTransport
        statAcks = 0; statAckBytes = 0; statAckMsTotal = 0; statEncodeMsTotal = 0; statEncodedFrames = 0
        stateCond.unlock()

        let fps = Double(acks) / dt
        let avgKB = acks > 0 ? (Double(ackBytes) / 1024.0 / Double(acks)) : lastKB
        let linkKBps = acks > 0 ? (Double(ackBytes) / 1024.0 / dt) : estKBps
        let availMB = Self.availableMemoryMB()
        let dashStr = "\(Int(dash.width))x\(Int(dash.height))"

        let memPart = availMB.map { " mem\($0)MB" } ?? ""
        let modeTag = ackMode == .sequenceBased ? "seq2" : "w1"
        let fpsS = String(format: "%.1f", fps)
        let kbS = String(format: "%.1f", avgKB)
        let kbpsS = String(format: "%.1f", linkKBps)
        let estS = String(format: "%.0f", estKBps)
        let encS = String(format: "%.1f", encMsAvg)
        extLog("PillionExt: FPS \(fpsS)  \(kbS)KB/f  \(kbpsS)KB/s (est \(estS))  ack \(ackMsAvg)ms  enc \(encS)ms  Q\(effQ)  \(tier.shortLabel)/\(modeTag)\(memPart)")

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
        snap.write(to: AppGroup.container)
        BroadcastSignal.post(BroadcastSignal.stats)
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
        snap.write(to: AppGroup.container)
        BroadcastSignal.post(BroadcastSignal.stats)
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

        var shouldLogFormat = false
        stateCond.lock()
        guard running else {
            stateCond.unlock()
            return
        }
        if !formatLogged {
            formatLogged = true
            shouldLogFormat = true
        }
        // Replacing latestSlot immediately releases any previously unread ReplayKit IOSurface.
        latestSlot = (pb, fix, captureAt)
        stateCond.signal()
        stateCond.unlock()

        if shouldLogFormat {
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            let fourcc = String(bytes: [
                UInt8((fmt >> 24) & 0xff), UInt8((fmt >> 16) & 0xff),
                UInt8((fmt >> 8) & 0xff), UInt8(fmt & 0xff),
            ], encoding: .ascii) ?? String(format: "0x%08x", fmt)
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            let planes = CVPixelBufferGetPlaneCount(pb)
            let iosurf = (CVPixelBufferGetIOSurface(pb) != nil)
            let mem = Self.availableMemoryMB().map { "\($0)MB avail" } ?? "?MB"
            extLog("PillionExt: capture format=\(fourcc) \(w)x\(h) planes=\(planes) iosurface=\(iosurf) orient=\(orient.rawValue)->\(fix.rawValue) \(mem)")
        }
    }

    override func broadcastFinished() {
        unregisterSettingsObserver()
        stateCond.lock()
        running = false
        latestSlot = nil
        let conn = activeConn
        stateCond.broadcast()
        stateCond.unlock()

        // Allow in-flight frame to finish writing cleanly before tearing down EASession.
        conn?.drainOutput(timeout: 0.20)
        conn?.close()

        publishStats(phase: .idle)
        BroadcastSignal.post(BroadcastSignal.stopped)
    }
}

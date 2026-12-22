import Foundation

/// Tracks in-flight NaviLite image frames, matches IMAGE_ACK (service 80) by 16-bit LE sequence
/// (falling back safely to single-flight FIFO if a CCU sends short or non-sequence ACKs),
/// estimates true Bluetooth/iAP2 delivery throughput, adapts windowing, and drives safe automatic
/// 3-tier codec compatibility fallback.
///
/// Pure Foundation + deterministic monotonic timestamps — zero sleeps, zero I/O, 100% unit-testable.
public final class StreamingController {
    public enum AckMode: String, Sendable {
        case probing
        case sequenceBased
        case fifoSingleFlight
    }

    public struct InFlightFrame: Equatable, Sendable {
        public let seq: UInt16
        public let wireBytes: Int
        public let captureAt: Double
        public let enqueuedAt: Double
        public var acceptedAt: Double?
        public let codecTier: ActiveCodecTier
        public let isKeepAlive: Bool
        public let isPostIdle: Bool

        public init(
            seq: UInt16,
            wireBytes: Int,
            captureAt: Double,
            enqueuedAt: Double,
            acceptedAt: Double? = nil,
            codecTier: ActiveCodecTier,
            isKeepAlive: Bool = false,
            isPostIdle: Bool = false
        ) {
            self.seq = seq
            self.wireBytes = wireBytes
            self.captureAt = captureAt
            self.enqueuedAt = enqueuedAt
            self.acceptedAt = acceptedAt
            self.codecTier = codecTier
            self.isKeepAlive = isKeepAlive
            self.isPostIdle = isPostIdle
        }
    }

    public struct AckMatchResult: Equatable, Sendable {
        public let matchedFrame: InFlightFrame?
        public let ignoredSeq: UInt16?
        public let serviceIntervalSec: Double?
        public let acceptanceToAckMs: Double?
        public let endToEndMs: Double?
    }

    public struct TimeoutResult: Equatable, Sendable {
        public let timedOutFrames: Int
        public let fellBackToTier: ActiveCodecTier?
        public let resetPreferredTier: Bool
        public let linkDead: Bool
    }

    public private(set) var ackMode: AckMode = .probing
    public private(set) var inFlight: [InFlightFrame] = []
    public private(set) var activeCodecTier: ActiveCodecTier
    public private(set) var preferredCodecTier: ActiveCodecTier
    public private(set) var codecConfirmed: Bool = false
    public private(set) var dashPaused: Bool = false

    /// True while any in-flight frame has not yet had its final byte accepted by `OutputStream.write`.
    public var hasPendingStreamAcceptance: Bool {
        inFlight.contains(where: { $0.acceptedAt == nil })
    }

    /// EWMA estimated end-to-end active delivery throughput in bytes/sec (ratio of EWMAs:
    /// `ewmaActiveBytes / estimatedServiceSec`, immune to batched-ACK Jensen's inequality spikes!).
    public private(set) var estimatedBps: Double = 65_000.0
    /// EWMA active wire bytes per frame (paired with `estimatedServiceSec`).
    private var ewmaActiveBytes: Double = 4_875.0
    /// EWMA active inter-ACK completion interval in seconds (true pipeline service time).
    public private(set) var estimatedServiceSec: Double = 0.075
    /// EWMA active stream-acceptance-to-ACK RTT in seconds (includes queueing when window == 2).
    public private(set) var estimatedAckLatencySec: Double = 0.070
    /// Active sequence-based window size (2 by default; drops to 1 only under sustained severe congestion).
    private var sequenceWindow: Int = 2
    private var highLatencyStreak: Int = 0
    private var healthyLatencyStreak: Int = 0
    /// True monotonic time of last valid ACK (or session start / idle resume).
    public private(set) var lastAckAt: Double
    /// Monotonic time of last inbound NaviLite frame of ANY service type from the bike.
    public private(set) var lastInboundAt: Double
    /// Monotonic time of previous ACK completion (for inter-ACK service interval measurement).
    private var prevAckAt: Double = 0
    /// Monotonic time of previous NON-keep-alive ACK (detects BT Classic Sniff Mode idle gaps).
    private var lastActiveAckAt: Double = 0
    /// Consecutive ACK timeouts since last successful ACK.
    public private(set) var consecutiveTimeouts: Int = 0
    /// Consecutive timeouts on accepted frames while trying to confirm the current codec tier.
    private var unconfirmedTimeouts: Int = 0
    /// Next 16-bit sequence number (1...65535).
    private var nextSeq: UInt16 = 1

    public let allowAutoFallback: Bool
    public let deadLinkTimeoutSec: Double
    public let ackTimeoutSec: Double

    public init(
        initialCodec: CodecPreference = .auto,
        now: Double = 0,
        ackTimeoutSec: Double = 2.0,
        deadLinkTimeoutSec: Double = 8.0
    ) {
        let initialTier: ActiveCodecTier
        switch initialCodec {
        case .auto:
            initialTier = .compactTurbo
            self.allowAutoFallback = true
        case .standard:
            initialTier = .standardTurbo
            self.allowAutoFallback = true
        case .apple:
            initialTier = .appleImageIO
            self.allowAutoFallback = false
        }
        self.activeCodecTier = initialTier
        self.preferredCodecTier = initialTier
        self.lastAckAt = now
        self.lastInboundAt = now
        self.ackTimeoutSec = ackTimeoutSec
        self.deadLinkTimeoutSec = deadLinkTimeoutSec
    }

    /// Maximum frames allowed un-ACKed simultaneously.
    /// - Probing / short-ACK FIFO CCUs: strictly 1 (unambiguous!).
    /// - Confirmed sequence-bearing ACKs: 2 by default (needed to keep BT + CCU pipelined at ~150 ms
    ///   2-in-flight RTT on Yamaha MT-07); drops to 1 with hysteresis ONLY after sustained severe
    ///   congestion (6 consecutive active ACKs > 350 ms) and recovers after 4 active ACKs < 240 ms.
    public var maxInFlight: Int {
        switch ackMode {
        case .sequenceBased:
            return sequenceWindow
        case .probing, .fifoSingleFlight:
            return 1
        }
    }

    /// True if sender may encode and enqueue a new frame right now:
    /// - Dash hasn't requested STOP_CONTENT_UPDATE (56)
    /// - In-flight window has a free slot
    /// - Zero frames currently waiting for stream acceptance in `EAConn` (prevents output bufferbloat!)
    public var canSendNow: Bool {
        !dashPaused && inFlight.count < maxInFlight && !hasPendingStreamAcceptance
    }

    /// Target JPEG payload byte budget for the next frame given user's preset & target FPS.
    /// Caps effective FPS only at the dash's physical hardware decode ceiling (~22 fps), NEVER at
    /// `1 / estimatedAckLatencySec` (whose 2-in-flight pipelined RTT of ~150 ms previously inverted
    /// rate control — pinning quality at Q45/7 KB while riding and crushing to Q10 when stopped!).
    public func targetByteBudget(preset: StreamPreset, targetFps: Int) -> Int {
        let sliderFps = Double(max(1, min(targetFps, 30)))
        let effFps = min(sliderFps, 22.0)
        let rawBudget = Int((estimatedBps * preset.linkUtilization) / effFps) - 19
        return max(preset.minFrameBudget, min(rawBudget, 28_000))
    }

    /// Allocate the next 16-bit frame sequence number (1...65535).
    public func allocateSequence() -> UInt16 {
        let s = nextSeq
        nextSeq = (s == UInt16.max) ? 1 : (s &+ 1)
        return s
    }

    /// Record ANY inbound frame from the dash (keeps dead-link watchdog accurate even when idle/paused).
    public func onAnyInboundFrame(receivedAt: Double) {
        lastInboundAt = receivedAt
    }

    /// Record a frame handed off to the transport's send queue.
    /// - `isKeepAlive`: true for cached static-screen keep-alives / idle sharpen frames so BT Classic
    ///   Sniff Mode wake latency (300-530 ms) never poisons active bandwidth/window estimates.
    public func onFrameEnqueued(
        seq: UInt16,
        wireBytes: Int,
        captureAt: Double,
        enqueuedAt: Double,
        isKeepAlive: Bool = false
    ) {
        if inFlight.isEmpty && (enqueuedAt - lastAckAt) > 2.0 {
            lastAckAt = enqueuedAt
        }
        let idleGap = (lastActiveAckAt > 0) ? (enqueuedAt - lastActiveAckAt) : 0.0
        if !isKeepAlive && inFlight.isEmpty && idleGap > 5.0 {
            // After an extended idle stretch, start the next motion burst pipelined (window = 2).
            sequenceWindow = 2
            highLatencyStreak = 0
            healthyLatencyStreak = 0
        }
        let postIdle = isKeepAlive || (inFlight.isEmpty && lastActiveAckAt > 0 && idleGap > 0.35)
        inFlight.append(InFlightFrame(
            seq: seq,
            wireBytes: wireBytes,
            captureAt: captureAt,
            enqueuedAt: enqueuedAt,
            acceptedAt: nil,
            codecTier: activeCodecTier,
            isKeepAlive: isKeepAlive,
            isPostIdle: postIdle
        ))
    }

    /// Record the monotonic timestamp when `OutputStream.write` accepted the final byte of `seq`.
    public func onFrameStreamAccepted(seq: UInt16, acceptedAt: Double) {
        if let idx = inFlight.firstIndex(where: { $0.seq == seq }) {
            inFlight[idx].acceptedAt = acceptedAt
        }
    }

    /// Process an inbound `IMAGE_ACK` (service 80) immediately upon arrival on the reader thread.
    public func onImageAck(payload: [UInt8], receivedAt: Double) -> AckMatchResult {
        lastInboundAt = receivedAt
        let parsedSeq = NaviLite.parseImageAckSequence(payload)

        let matchedIndex: Int?
        switch ackMode {
        case .probing:
            if let seq = parsedSeq, let idx = inFlight.firstIndex(where: { $0.seq == seq }) {
                // Exact 16-bit LE sequence match confirmed!
                ackMode = .sequenceBased
                matchedIndex = idx
            } else if !inFlight.isEmpty {
                // Either short (0-1 byte) payload OR non-sequence 2+ byte status payload:
                // safely lock into unambiguous FIFO single-flight rather than ignoring ACKs forever.
                ackMode = .fifoSingleFlight
                matchedIndex = 0
            } else {
                return AckMatchResult(matchedFrame: nil, ignoredSeq: parsedSeq, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
            }

        case .sequenceBased:
            guard let seq = parsedSeq else {
                ackMode = .fifoSingleFlight
                matchedIndex = inFlight.isEmpty ? nil : 0
                if matchedIndex == nil {
                    return AckMatchResult(matchedFrame: nil, ignoredSeq: nil, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
                }
                break
            }
            matchedIndex = inFlight.firstIndex(where: { $0.seq == seq })
            if matchedIndex == nil {
                return AckMatchResult(matchedFrame: nil, ignoredSeq: seq, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
            }

        case .fifoSingleFlight:
            matchedIndex = inFlight.isEmpty ? nil : 0
            if matchedIndex == nil {
                return AckMatchResult(matchedFrame: nil, ignoredSeq: parsedSeq, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
            }
        }

        let idx = matchedIndex!
        let frame = inFlight[idx]
        inFlight.removeFirst(idx + 1)

        codecConfirmed = true
        consecutiveTimeouts = 0
        unconfirmedTimeouts = 0
        lastAckAt = receivedAt
        if !frame.isKeepAlive {
            lastActiveAckAt = receivedAt
        }

        // True active service interval: excludes idle gaps before enqueuedAt AND overlap billed to prevAck.
        let startRef = max(frame.enqueuedAt, prevAckAt)
        let service = receivedAt - startRef
        prevAckAt = receivedAt

        let isActiveSample = !frame.isKeepAlive && !frame.isPostIdle
        var instService: Double? = nil
        if service >= 0.004 && service <= 2.5 {
            instService = service
            if isActiveSample {
                // Ratio of EWMAs (`ewmaBytes / ewmaService`) avoids Jensen's inequality spikes
                // when two ACKs arrive back-to-back in a single Bluetooth RX burst (e.g. 130ms + 10ms).
                let alpha = (service > estimatedServiceSec) ? 0.24 : 0.18
                ewmaActiveBytes = (1.0 - alpha) * ewmaActiveBytes + alpha * Double(frame.wireBytes)
                estimatedServiceSec = (1.0 - alpha) * estimatedServiceSec + alpha * service
                let ratioBps = ewmaActiveBytes / max(0.020, estimatedServiceSec)
                estimatedBps = min(max(ratioBps, 12_000.0), 250_000.0)
            }
        }

        let accMs: Double?
        if let acceptedAt = frame.acceptedAt {
            let lat = max(0, receivedAt - acceptedAt)
            if isActiveSample {
                estimatedAckLatencySec = 0.8 * estimatedAckLatencySec + 0.2 * min(lat, 1.0)
                updateSequenceWindow(activeAckLatencySec: lat)
            } else if sequenceWindow == 1 && lat < 0.16 {
                // Fast healthy keep-alive/wake ACKs can still help restore seq2 after congestion clears.
                updateSequenceWindow(activeAckLatencySec: lat)
            }
            accMs = lat * 1000.0
        } else {
            accMs = nil
        }
        let e2eMs = max(0, receivedAt - frame.captureAt) * 1000.0

        return AckMatchResult(
            matchedFrame: frame,
            ignoredSeq: nil,
            serviceIntervalSec: instService,
            acceptanceToAckMs: accMs,
            endToEndMs: e2eMs
        )
    }

    private func updateSequenceWindow(activeAckLatencySec lat: Double) {
        if lat > 0.35 {
            highLatencyStreak += 1
            healthyLatencyStreak = 0
            if sequenceWindow == 2 && highLatencyStreak >= 6 {
                sequenceWindow = 1
                highLatencyStreak = 0
            }
        } else if lat < 0.24 {
            healthyLatencyStreak += 1
            highLatencyStreak = 0
            if sequenceWindow == 1 && healthyLatencyStreak >= 4 {
                sequenceWindow = 2
                healthyLatencyStreak = 0
            }
        } else {
            highLatencyStreak = 0
            healthyLatencyStreak = 0
        }
    }

    /// Handle dash-to-phone content control commands (services 55 / 56).
    public func onDashCommand(serviceType: Int, payload: [UInt8]) {
        guard !payload.isEmpty else { return }
        let contentType = payload[0]
        guard contentType == 1 else { return } // NAVI_IMAGE
        if serviceType == Int(NaviLite.Service.stopContentUpdate) {
            dashPaused = true
        } else if serviceType == Int(NaviLite.Service.startContentUpdate) {
            dashPaused = false
        }
    }

    /// Step down codec on repeated local JPEG audit failures so the stream can never stall silently.
    public func forceFallbackAfterAuditFailure() -> ActiveCodecTier? {
        guard let next = activeCodecTier.nextFallback() else { return nil }
        activeCodecTier = next
        unconfirmedTimeouts = 0
        return next
    }

    /// Check whether the oldest in-flight frame has timed out without an ACK.
    /// - Keeps unaccepted (`acceptedAt == nil`) frames in `inFlight` so a BT stall cannot build an
    ///   unbounded stale queue inside `EAConn`.
    /// - Only triggers codec fallback when frames were actually accepted by the stream and dash is unpaused.
    /// - If every fallback tier gets zero ACKs (dash not on NAV screen), resets back to preferred tier.
    /// - Requires both zero ACKs AND zero inbound frames of any type for `deadLinkTimeoutSec` before
    ///   declaring the link dead.
    public func checkTimeouts(now: Double) -> TimeoutResult {
        guard let oldest = inFlight.first else {
            return TimeoutResult(timedOutFrames: 0, fellBackToTier: nil, resetPreferredTier: false, linkDead: false)
        }
        let refTime = oldest.acceptedAt ?? oldest.enqueuedAt
        guard (now - refTime) >= ackTimeoutSec else {
            return TimeoutResult(timedOutFrames: 0, fellBackToTier: nil, resetPreferredTier: false, linkDead: false)
        }

        let oldestWasAccepted = (oldest.acceptedAt != nil)
        let cleared: Int
        if oldestWasAccepted {
            // Clear only accepted frames; leave any still-queued unaccepted frame intact to block
            // further enqueues until the stream drains or deadLinkTimeoutSec trips.
            let before = inFlight.count
            inFlight.removeAll { $0.acceptedAt != nil }
            cleared = before - inFlight.count
        } else {
            cleared = 0
        }

        consecutiveTimeouts += 1
        estimatedServiceSec = min(2.0, estimatedServiceSec / 0.70)
        estimatedBps = max(15_000.0, estimatedBps * 0.70)

        var fellBack: ActiveCodecTier? = nil
        var resetPreferred = false
        if oldestWasAccepted && !dashPaused && !codecConfirmed && allowAutoFallback {
            unconfirmedTimeouts += 1
            if unconfirmedTimeouts >= 2 {
                if let next = activeCodecTier.nextFallback() {
                    activeCodecTier = next
                    unconfirmedTimeouts = 0
                    fellBack = next
                    lastAckAt = now
                } else {
                    // Exhausted all tiers with zero ACKs -> dash likely not on NAV screen yet, not a codec bug.
                    activeCodecTier = preferredCodecTier
                    unconfirmedTimeouts = 0
                    resetPreferred = true
                }
            }
        }

        let noAcksLongEnough = (now - lastAckAt) >= deadLinkTimeoutSec
        let noInboundLongEnough = (now - lastInboundAt) >= deadLinkTimeoutSec
        let stuckUnaccepted = !oldestWasAccepted && (now - oldest.enqueuedAt) >= deadLinkTimeoutSec
        let linkDead = !dashPaused && ((noAcksLongEnough && noInboundLongEnough) || stuckUnaccepted)

        return TimeoutResult(
            timedOutFrames: cleared,
            fellBackToTier: fellBack,
            resetPreferredTier: resetPreferred,
            linkDead: linkDead
        )
    }

    /// Re-apply live codec preference change from Settings.
    public func updateCodecPreference(_ pref: CodecPreference) {
        switch pref {
        case .auto:
            preferredCodecTier = .compactTurbo
            if activeCodecTier != .compactTurbo {
                activeCodecTier = .compactTurbo
                codecConfirmed = false
                unconfirmedTimeouts = 0
            }
        case .standard:
            preferredCodecTier = .standardTurbo
            if activeCodecTier != .standardTurbo {
                activeCodecTier = .standardTurbo
                codecConfirmed = false
                unconfirmedTimeouts = 0
            }
        case .apple:
            preferredCodecTier = .appleImageIO
            activeCodecTier = .appleImageIO
            codecConfirmed = true
            unconfirmedTimeouts = 0
        }
    }

    /// Monotonic uptime seconds (immune to wall-clock adjustments, works on both iOS and macOS).
    public static func monotonicNow() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}

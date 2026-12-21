import Foundation

/// Tracks in-flight NaviLite image frames, matches IMAGE_ACK (service 80) by 16-bit LE sequence
/// (falling back cleanly to single-flight FIFO if a CCU sends 0- or 1-byte ACKs), estimates true
/// Bluetooth/iAP2 delivery throughput, adapts windowing, and drives automatic codec fallback.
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

        public init(
            seq: UInt16,
            wireBytes: Int,
            captureAt: Double,
            enqueuedAt: Double,
            acceptedAt: Double? = nil,
            codecTier: ActiveCodecTier
        ) {
            self.seq = seq
            self.wireBytes = wireBytes
            self.captureAt = captureAt
            self.enqueuedAt = enqueuedAt
            self.acceptedAt = acceptedAt
            self.codecTier = codecTier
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
        public let linkDead: Bool
    }

    public private(set) var ackMode: AckMode = .probing
    public private(set) var inFlight: [InFlightFrame] = []
    public private(set) var activeCodecTier: ActiveCodecTier
    public private(set) var codecConfirmed: Bool = false
    public private(set) var dashPaused: Bool = false

    /// True while any in-flight frame has not yet had its final byte accepted by `OutputStream.write`.
    public var hasPendingStreamAcceptance: Bool {
        inFlight.contains(where: { $0.acceptedAt == nil })
    }

    /// EWMA estimated end-to-end delivery throughput in bytes/sec.
    public private(set) var estimatedBps: Double = 55_000.0
    /// EWMA stream-acceptance-to-ACK latency in seconds (approximates radio tail + dash JPEG decode).
    public private(set) var estimatedAckLatencySec: Double = 0.060
    /// True monotonic time of last valid ACK (or session start).
    public private(set) var lastAckAt: Double
    /// Monotonic time of previous ACK completion (for inter-ACK service time measurement).
    private var prevAckAt: Double = 0
    /// Consecutive ACK timeouts since last successful ACK.
    public private(set) var consecutiveTimeouts: Int = 0
    /// Consecutive timeouts while trying to confirm the current codec tier (before first ACK).
    private var unconfirmedTimeouts: Int = 0
    /// Next 16-bit sequence number (1...65535, matching Android & existing iOS starting at 1).
    private var nextSeq: UInt16 = 1

    public let allowAutoFallback: Bool
    public let deadLinkTimeoutSec: Double
    public let ackTimeoutSec: Double

    public init(
        initialCodec: CodecPreference = .auto,
        now: Double = 0,
        ackTimeoutSec: Double = 1.2,
        deadLinkTimeoutSec: Double = 5.0
    ) {
        switch initialCodec {
        case .auto:
            self.activeCodecTier = .compactTurbo
            self.allowAutoFallback = true
        case .standard:
            self.activeCodecTier = .standardTurbo
            self.allowAutoFallback = true
        case .apple:
            self.activeCodecTier = .appleImageIO
            self.allowAutoFallback = false
        }
        self.lastAckAt = now
        self.ackTimeoutSec = ackTimeoutSec
        self.deadLinkTimeoutSec = deadLinkTimeoutSec
    }

    /// Maximum frames allowed un-ACKed simultaneously.
    /// - During initial probe (first frames) or short-ACK FIFO CCUs: strictly 1 (unambiguous!).
    /// - Once sequence-bearing ACKs are confirmed: 2 (overlaps ~45-55ms CCU decode with BT transmit!).
    public var maxInFlight: Int {
        switch ackMode {
        case .sequenceBased: return 2
        case .probing, .fifoSingleFlight: return 1
        }
    }

    /// True if sender may encode and enqueue a new frame right now:
    /// - Dash hasn't requested STOP_CONTENT_UPDATE (56)
    /// - In-flight window has a free slot
    /// - Zero frames currently sitting unaccepted in `EAConn.outQueue` (eliminates output bufferbloat!)
    public var canSendNow: Bool {
        !dashPaused && inFlight.count < maxInFlight && !hasPendingStreamAcceptance
    }

    /// Target JPEG payload byte budget for the next frame given user's preset & target FPS.
    public func targetByteBudget(preset: StreamPreset, targetFps: Int) -> Int {
        let fps = Double(max(1, min(targetFps, 30)))
        // Account for 19-byte NaviLite header+CRC+meta overhead.
        let rawBudget = Int((estimatedBps * preset.linkUtilization) / fps) - 19
        return max(preset.minFrameBudget, min(rawBudget, 28_000))
    }

    /// Allocate the next 16-bit frame sequence number (never 0 on wrap, matching clean positive sequence).
    public func allocateSequence() -> UInt16 {
        let s = nextSeq
        nextSeq = (s == UInt16.max) ? 1 : (s &+ 1)
        return s
    }

    /// Record a frame handed off to the transport's send queue.
    public func onFrameEnqueued(seq: UInt16, wireBytes: Int, captureAt: Double, enqueuedAt: Double) {
        if inFlight.isEmpty && (enqueuedAt - lastAckAt) > 2.0 {
            // Returning from an idle/static screen gap: reset watchdog baseline so the old idle gap
            // isn't mistaken for a dead link.
            lastAckAt = enqueuedAt
        }
        inFlight.append(InFlightFrame(
            seq: seq,
            wireBytes: wireBytes,
            captureAt: captureAt,
            enqueuedAt: enqueuedAt,
            acceptedAt: nil,
            codecTier: activeCodecTier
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
        let parsedSeq = NaviLite.parseImageAckSequence(payload)

        let matchedIndex: Int?
        if let seq = parsedSeq {
            if ackMode == .probing {
                ackMode = .sequenceBased
            }
            matchedIndex = inFlight.firstIndex(where: { $0.seq == seq })
            if matchedIndex == nil {
                return AckMatchResult(matchedFrame: nil, ignoredSeq: seq, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
            }
        } else {
            // Short (0- or 1-byte) ACK payload: switch permanently to unambiguous FIFO single-flight.
            ackMode = .fifoSingleFlight
            matchedIndex = inFlight.isEmpty ? nil : 0
            if matchedIndex == nil {
                return AckMatchResult(matchedFrame: nil, ignoredSeq: nil, serviceIntervalSec: nil, acceptanceToAckMs: nil, endToEndMs: nil)
            }
        }

        let idx = matchedIndex!
        let frame = inFlight[idx]
        // Drop any older un-ACKed frames superseded by a newer sequence ACK (e.g. dropped earlier ACK).
        inFlight.removeFirst(idx + 1)

        codecConfirmed = true
        consecutiveTimeouts = 0
        unconfirmedTimeouts = 0
        lastAckAt = receivedAt

        // True active service interval: excludes idle gaps before enqueuedAt AND excludes overlap
        // already billed to the previous ACK!
        let startRef = max(frame.enqueuedAt, prevAckAt)
        let service = receivedAt - startRef
        prevAckAt = receivedAt

        var instService: Double? = nil
        if service >= 0.004 && service <= 2.0 {
            instService = service
            let instBps = Double(frame.wireBytes) / service
            // Clamp wild instantaneous spikes (e.g. buffered burst ACKs) while adapting smoothly.
            let clampedBps = min(max(instBps, 12_000.0), 400_000.0)
            let alpha = (clampedBps < estimatedBps) ? 0.28 : 0.18 // fast backoff, smooth recovery
            estimatedBps = (1.0 - alpha) * estimatedBps + alpha * clampedBps
        }

        let accMs: Double?
        if let acceptedAt = frame.acceptedAt {
            let lat = max(0, receivedAt - acceptedAt)
            estimatedAckLatencySec = 0.8 * estimatedAckLatencySec + 0.2 * min(lat, 1.0)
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

    /// Check whether the oldest in-flight frame has timed out without an ACK.
    /// Drives automatic codec tier fallback if the CCU never ACKs the initial tier,
    /// and signals dead-link reconnect after `deadLinkTimeoutSec` with zero ACKs.
    public func checkTimeouts(now: Double) -> TimeoutResult {
        guard let oldest = inFlight.first else {
            return TimeoutResult(timedOutFrames: 0, fellBackToTier: nil, linkDead: false)
        }
        let refTime = oldest.acceptedAt ?? oldest.enqueuedAt
        guard (now - refTime) >= ackTimeoutSec else {
            return TimeoutResult(timedOutFrames: 0, fellBackToTier: nil, linkDead: false)
        }

        let cleared = inFlight.count
        inFlight.removeAll()
        consecutiveTimeouts += 1

        // Back off estimated throughput on genuine timeout (gentle floor at 15 KB/s).
        estimatedBps = max(15_000.0, estimatedBps * 0.65)

        var fellBack: ActiveCodecTier? = nil
        if !codecConfirmed && allowAutoFallback {
            unconfirmedTimeouts += 1
            // Step down after 2 consecutive un-ACKed frames on the initial unconfirmed tier (~2.4s).
            if unconfirmedTimeouts >= 2, let next = activeCodecTier.nextFallback() {
                activeCodecTier = next
                unconfirmedTimeouts = 0
                fellBack = next
                // Give the fallback tier a clean watchdog window.
                lastAckAt = now
            }
        }

        let linkDead = (now - lastAckAt) >= deadLinkTimeoutSec
        return TimeoutResult(timedOutFrames: cleared, fellBackToTier: fellBack, linkDead: linkDead)
    }

    /// Re-apply live codec preference change from Settings.
    public func updateCodecPreference(_ pref: CodecPreference) {
        switch pref {
        case .auto:
            if activeCodecTier != .compactTurbo {
                activeCodecTier = .compactTurbo
                codecConfirmed = false
                unconfirmedTimeouts = 0
            }
        case .standard:
            if activeCodecTier != .standardTurbo {
                activeCodecTier = .standardTurbo
                codecConfirmed = false
                unconfirmedTimeouts = 0
            }
        case .apple:
            activeCodecTier = .appleImageIO
            codecConfirmed = true
        }
    }

    /// Monotonic uptime seconds (immune to wall-clock adjustments, works on both iOS and macOS).
    public static func monotonicNow() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}

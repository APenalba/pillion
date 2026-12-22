import XCTest
import Accelerate
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
@testable import PillionCore

final class PillionCoreTests: XCTestCase {

    // MARK: - 1. NaviLite protocol parity tests (match Kotlin ProtocolTest captured vectors)

    func testCrcMatchesCapturedSecDataAck() {
        let frame = NaviLite.frame(6, 0x54, 1, NaviLite.hexB("b0a04756"))
        let crcHex = frame[12..<16].map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(crcHex, "24f0735b")
    }

    func testEchoAuthCapturedVectors() {
        let cases: [(String, String, String)] = [
            ("3a3a3c27483e3b3c3a273a3abaaa4d5c", "006-B4160-00", "b0a04756"),
            ("3a3a3c27483e3b3c3a273a3ac12b8a7b", "006-B4160-00", "cb218071"),
            ("3a3a3c27483e3b3c3a273a3a43719e55", "006-B4160-00", "497b945f"),
            ("3a3a3c274839333f38273a392504211c", "006-B3952-03", "2f0e2b16"),
        ]
        for (seedHex, expectedPart, expectedNonce) in cases {
            let seed = NaviLite.hexB(seedHex)
            XCTAssertEqual(NaviLite.partNumber(seed), expectedPart)
            let ack = NaviLite.secDataAckPayload(seed)
            XCTAssertEqual(ack?.map { String(format: "%02x", $0) }.joined(), expectedNonce)
        }
        XCTAssertNil(NaviLite.secDataAckPayload([1, 2, 3]))
    }

    func testDashSizePerCcuPartNumber() {
        XCTAssertEqual(NaviLite.dashSize(ccuPartNumber: "006-B4160-00"), CGSize(width: 480, height: 240))
        XCTAssertEqual(NaviLite.dashSize(ccuPartNumber: "006-B3952-03"), CGSize(width: 480, height: 234))
        XCTAssertEqual(NaviLite.dashSize(ccuPartNumber: "006-XXXXX-99"), CGSize(width: 480, height: 240))
    }

    func testSegmentedImageFrameMatchesContiguousByteForByte() {
        let jpeg = Data((0..<4321).map { UInt8(($0 &* 37) & 0xff) })
        let seq: UInt16 = 0x1234
        let segs = NaviLite.imageFrameSegments(imageType: 3, seq: seq, jpeg: jpeg)
        var joined = Data()
        for s in segs { joined.append(s) }

        var payload: [UInt8] = [3, UInt8(seq & 0xff), UInt8((seq >> 8) & 0xff)]
        payload.append(contentsOf: jpeg)
        let expected = NaviLite.frame(NaviLite.frameTypePhone, NaviLite.Service.image, NaviLite.pdtPointer, payload)

        XCTAssertEqual(joined, expected)
    }

    func testParseImageAckSequence() {
        XCTAssertEqual(NaviLite.parseImageAckSequence([0x34, 0x12]), 0x1234)
        XCTAssertEqual(NaviLite.parseImageAckSequence([0xff, 0xff]), 0xffff)
        XCTAssertNil(NaviLite.parseImageAckSequence([]))
        XCTAssertNil(NaviLite.parseImageAckSequence([1]))
    }

    // MARK: - 2. CJPEGTurbo + JPEGAudit + CGImageSource decode tests

    func testCompactAndStandardTurboEncodeValidateAndDecodeBothDashSizes() {
        let encoder = CompactJPEGEncoder()
        for (w, h) in [(480, 240), (480, 234)] {
            let f = makeTestFrame420(width: w, height: h)
            for tier in [ActiveCodecTier.compactTurbo, .standardTurbo, .appleImageIO] {
                let res = encoder.encodeToBudget(.yuv420(f), tier: tier, preset: .balanced, maxQuality: 55, targetBudgetBytes: 5_000)
                XCTAssertNotNil(res, "Encode failed for \(tier) \(w)x\(h)")
                guard let jpg = res?.data else { continue }

                let problems = JPEGAudit.validate(jpg, width: w, height: h)
                XCTAssertEqual(problems, [], "Validation failed for \(tier) \(w)x\(h): \(problems) [\(JPEGAudit.describeSegments(jpg))]")

                // Verify Apple ImageIO decodes it cleanly to the exact dimensions.
                let src = CGImageSourceCreateWithData(jpg as CFData, nil)
                XCTAssertNotNil(src)
                let cg = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                XCTAssertNotNil(cg, "CGImageSource failed to decode \(tier) \(w)x\(h)")
                XCTAssertEqual(cg?.width, w)
                XCTAssertEqual(cg?.height, h)
            }
        }
    }

    func testJPEGAuditStripsExifAndICC() {
        let encoder = CompactJPEGEncoder()
        let f = makeTestFrame420(width: 480, height: 240)
        guard let clean = encoder.encodeCompactTurbo(.yuv420(f), lumaScalePct: 120) else {
            return XCTFail("encode failed")
        }
        // Inject synthetic APP1 (Exif) and APP2 (ICC) and COM right after SOI.
        var dirty = Data([0xFF, 0xD8])
        dirty.append(contentsOf: [0xFF, 0xE1, 0x00, 0x0A, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x01, 0x02])
        dirty.append(contentsOf: [0xFF, 0xE2, 0x00, 0x08, 0x49, 0x43, 0x43, 0x00, 0xAA, 0xBB])
        dirty.append(contentsOf: [0xFF, 0xFE, 0x00, 0x06, 0x48, 0x69, 0x21, 0x00])
        dirty.append(clean.dropFirst(2))

        XCTAssertFalse(JPEGAudit.validate(dirty, width: 480, height: 240).isEmpty)
        guard let stripped = JPEGAudit.strip(dirty) else {
            return XCTFail("strip returned nil")
        }
        XCTAssertEqual(JPEGAudit.validate(stripped, width: 480, height: 240), [])
        XCTAssertEqual(stripped.count, clean.count)
    }

    func testByteBudgetConvergesQuickly() {
        let encoder = CompactJPEGEncoder()
        encoder.reset(maxQuality: 70)
        let mapFrame = makeMapLikeFrame420(width: 480, height: 240)
        var lastBytes = 0
        for _ in 0..<5 {
            if let r = encoder.encodeToBudget(.yuv420(mapFrame), tier: .compactTurbo, preset: .balanced, maxQuality: 70, targetBudgetBytes: 5_000) {
                lastBytes = r.data.count
            }
        }
        XCTAssertLessThanOrEqual(lastBytes, 6_000, "Budget controller should converge near 5 KB budget on map content, got \(lastBytes)B")
        XCTAssertGreaterThanOrEqual(lastBytes, 2_500)
    }

    // MARK: - 3. FrameDownscaler 4-orientation pixel parity vs CoreImage

    func testDownscalerMatchesCoreImageOrientationForAllFourRotations() {
        // Asymmetric 4-quadrant 420f buffer (portrait 240x480 so sideways rotations produce 480x240 exact):
        // Top-Left = bright white (Y=235), Top-Right = dark (Y=30),
        // Bottom-Left = mid-bright (Y=180), Bottom-Right = mid-dark (Y=90).
        let pb = makeQuadrant420fBuffer(width: 240, height: 480)
        let downscaler = FrameDownscaler(highQualityResampling: false)
        let ci = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

        for orient in [CGImagePropertyOrientation.up, .down, .left, .right] {
            let frame = Frame420(width: 480, height: 240)
            guard case .yuv420(let out)? = downscaler.downscale(pb, orientation: orient, layout: .fill, into: frame) else {
                return XCTFail("downscale failed for orient \(orient)")
            }

            // Build exact reference using CIImage.oriented(orient) with identical fill crop.
            let ciImg = CIImage(cvPixelBuffer: pb).oriented(orient)
            let e = ciImg.extent
            let targetAspect: CGFloat = 2.0
            let srcAspect = e.width / e.height
            let cropRect: CGRect
            if srcAspect > targetAspect {
                let cw = e.height * targetAspect
                cropRect = CGRect(x: e.origin.x + (e.width - cw) / 2, y: e.origin.y, width: cw, height: e.height)
            } else {
                let ch = e.width / targetAspect
                let cy = e.origin.y + (e.height - ch) * 0.55
                cropRect = CGRect(x: e.origin.x, y: cy, width: e.width, height: ch)
            }
            let t = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
                .concatenating(CGAffineTransform(scaleX: 480.0 / cropRect.width, y: 240.0 / cropRect.height))
            let rendered = ciImg.cropped(to: cropRect).transformed(by: t).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 240))
            // Use canonical top-down CGImage created by CIContext as ground-truth reference
            // (eliminates any ambiguity about render(_:toBitmap:) vertical row order!).
            guard let cg = ci.createCGImage(rendered, from: CGRect(x: 0, y: 0, width: 480, height: 240)) else {
                return XCTFail("createCGImage failed")
            }
            var rgba = [UInt8](repeating: 0, count: 480 * 240 * 4)
            rgba.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress, width: 480, height: 240, bitsPerComponent: 8,
                    bytesPerRow: 480 * 4, space: srgb,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return }
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 480, height: 240))
            }

            // Sample centers of all 4 quadrants (top-left, top-right, bottom-left, bottom-right)
            // in top-left image coordinates and assert matching luma within tolerance.
            let probes = [(120, 60), (360, 60), (120, 180), (360, 180)]
            for (px, py) in probes {
                let cpuY = Int(out.y[py * out.paddedWidth + px])
                let ciOff = (py * 480 + px) * 4
                let ciY = Int(rgba[ciOff]) // grayscale quadrants so R==G==B==Y
                XCTAssertLessThanOrEqual(
                    abs(cpuY - ciY), 22,
                    "Orientation \(orient.rawValue) mismatch at (\(px),\(py)): cpuY=\(cpuY) ciY=\(ciY)"
                )
            }
        }
    }

    func testDirtyFrameSADDetector() {
        let a = makeTestFrame420(width: 480, height: 240)
        let b = Frame420(width: 480, height: 240)
        b.copy(from: a)
        XCTAssertFalse(a.differs(from: b))

        // Tiny 1-level noise shouldn't trigger dirty
        b.y[10 * b.paddedWidth + 10] = b.y[10 * b.paddedWidth + 10] &+ 1
        XCTAssertFalse(a.differs(from: b))

        // Real UI update (e.g. speed readout / street banner pixel block change) triggers dirty
        for r in 32..<48 {
            for c in 64..<80 {
                b.y[r * b.paddedWidth + c] = 250
            }
        }
        XCTAssertTrue(a.differs(from: b))

        // Small 9px digit update (~600 SAD, below old 768 threshold) MUST now trigger dirty
        let c = Frame420(width: 480, height: 240)
        c.copy(from: a)
        for r in 100..<109 {
            for col in 200..<203 {
                c.y[r * c.paddedWidth + col] = UInt8(clamping: Int(c.y[r * c.paddedWidth + col]) + 24)
            }
        }
        XCTAssertTrue(a.differs(from: c), "Small 9px speed/distance digit update should trigger dirty")

        // Equal-luma route traffic color change (chroma-only) MUST now trigger dirty
        let d = Frame420(width: 480, height: 240)
        d.copy(from: a)
        for r in 20..<28 {
            for col in 40..<48 {
                d.cr[r * d.chromaWidth + col] = UInt8(clamping: Int(d.cr[r * d.chromaWidth + col]) + 20)
            }
        }
        XCTAssertTrue(a.differs(from: d), "Chroma-only traffic color update should trigger dirty")
    }

    // MARK: - 4. StreamingController: ACK matching, wraparound, FIFO fallback, codec fallback, dash commands

    func testHybridAckMatcherSequenceAndWraparound() {
        let ctrl = StreamingController(initialCodec: .auto, now: 10.0)
        XCTAssertEqual(ctrl.ackMode, .probing)
        XCTAssertEqual(ctrl.maxInFlight, 1)

        let s1 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 5000, captureAt: 10.0, enqueuedAt: 10.002)
        XCTAssertFalse(ctrl.canSendNow) // pending acceptance + probing window=1
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: 10.050)
        XCTAssertFalse(ctrl.canSendNow) // probing window still 1

        // Matching 16-bit LE ACK unlocks sequenceBased mode (window=2) & confirms codec.
        let r1 = ctrl.onImageAck(payload: [UInt8(s1 & 0xff), UInt8(s1 >> 8)], receivedAt: 10.100)
        XCTAssertEqual(r1.matchedFrame?.seq, s1)
        XCTAssertEqual(ctrl.ackMode, .sequenceBased)
        XCTAssertEqual(ctrl.maxInFlight, 2)
        XCTAssertTrue(ctrl.codecConfirmed)
        XCTAssertTrue(ctrl.canSendNow)

        // Unknown/stale ACK is safely ignored without touching active inFlight.
        let s2 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s2, wireBytes: 5000, captureAt: 10.101, enqueuedAt: 10.102)
        ctrl.onFrameStreamAccepted(seq: s2, acceptedAt: 10.150)
        let stale = ctrl.onImageAck(payload: [UInt8(s1 & 0xff), UInt8(s1 >> 8)], receivedAt: 10.160)
        XCTAssertNil(stale.matchedFrame)
        XCTAssertEqual(stale.ignoredSeq, s1)
        XCTAssertEqual(ctrl.inFlight.count, 1)

        // With s2 accepted and window=2, sender CAN pipeline s3 right away!
        XCTAssertTrue(ctrl.canSendNow)
        let s3 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s3, wireBytes: 5000, captureAt: 10.161, enqueuedAt: 10.162)
        XCTAssertFalse(ctrl.canSendNow) // s3 not accepted yet
        ctrl.onFrameStreamAccepted(seq: s3, acceptedAt: 10.210)
        XCTAssertFalse(ctrl.canSendNow) // window full (2 in flight)

        // If s2's ACK was lost and s3's ACK arrives, both s2 & s3 clear cleanly!
        let r3 = ctrl.onImageAck(payload: [UInt8(s3 & 0xff), UInt8(s3 >> 8)], receivedAt: 10.255)
        XCTAssertEqual(r3.matchedFrame?.seq, s3)
        XCTAssertTrue(ctrl.inFlight.isEmpty)
    }

    func testShortAckDowngradesToFifoSingleFlight() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        let s1 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 4000, captureAt: 0, enqueuedAt: 0)
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: 0.04)
        let r = ctrl.onImageAck(payload: [0x01], receivedAt: 0.09)
        XCTAssertEqual(r.matchedFrame?.seq, s1)
        XCTAssertEqual(ctrl.ackMode, .fifoSingleFlight)
        XCTAssertEqual(ctrl.maxInFlight, 1)
    }

    func testCoreImageFallbackRowOrderMatchesTopDown() {
        // Create a BGRA CVPixelBuffer (forces CoreImage fallback path) with bright top half & dark bottom half.
        var pbOpt: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        CVPixelBufferCreate(kCFAllocatorDefault, 480, 240, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOpt)
        let pb = pbOpt!
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        for r in 0..<240 {
            let v: UInt8 = r < 120 ? 235 : 30
            for c in 0..<480 {
                let off = r * stride + c * 4
                base[off] = v; base[off + 1] = v; base[off + 2] = v; base[off + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        let ds = FrameDownscaler()
        let frame = Frame420(width: 480, height: 240)
        guard case .bgra(let data, let w, let h, let outStride)? = ds.downscale(pb, orientation: .up, layout: .fill, into: frame) else {
            return XCTFail("expected CoreImage BGRA fallback")
        }
        XCTAssertEqual(w, 480); XCTAssertEqual(h, 240)
        // Row 30 (top half) MUST be bright (~235), Row 210 (bottom half) MUST be dark (~30)!
        let topVal = Int(data[30 * outStride + 240 * 4])
        let botVal = Int(data[210 * outStride + 240 * 4])
        XCTAssertGreaterThan(topVal, 200, "CoreImage fallback output is upside down! top=\(topVal) bot=\(botVal)")
        XCTAssertLessThan(botVal, 60, "CoreImage fallback output is upside down! top=\(topVal) bot=\(botVal)")
    }

    func testNonSequenceTwoByteAckFallsBackToFifoSingleFlight() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        let s1 = ctrl.allocateSequence() // seq = 1
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 4000, captureAt: 0, enqueuedAt: 0)
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: 0.04)
        // Suppose a CCU sends 2 status bytes [0x00, 0x00] that are NOT the echoed sequence!
        let r = ctrl.onImageAck(payload: [0x00, 0x00], receivedAt: 0.09)
        XCTAssertEqual(r.matchedFrame?.seq, s1)
        XCTAssertEqual(ctrl.ackMode, .fifoSingleFlight)
        XCTAssertEqual(ctrl.maxInFlight, 1)
    }

    func testAutomaticThreeTierCodecFallback() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0, ackTimeoutSec: 1.0, deadLinkTimeoutSec: 8.0)
        XCTAssertEqual(ctrl.activeCodecTier, .compactTurbo)

        // 2 timeouts on accepted Compact Turbo frames -> falls back to Standard Turbo
        let s1 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 5000, captureAt: 0, enqueuedAt: 0)
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: 0.05)
        XCTAssertNil(ctrl.checkTimeouts(now: 1.1).fellBackToTier)

        let s2 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s2, wireBytes: 5000, captureAt: 1.1, enqueuedAt: 1.1)
        ctrl.onFrameStreamAccepted(seq: s2, acceptedAt: 1.15)
        let fb1 = ctrl.checkTimeouts(now: 2.2)
        XCTAssertEqual(fb1.fellBackToTier, .standardTurbo)
        XCTAssertEqual(ctrl.activeCodecTier, .standardTurbo)
        XCTAssertFalse(fb1.linkDead)

        // 2 more timeouts on accepted Standard Turbo frames -> falls back to Apple ImageIO
        let s3 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s3, wireBytes: 5000, captureAt: 2.2, enqueuedAt: 2.2)
        ctrl.onFrameStreamAccepted(seq: s3, acceptedAt: 2.25)
        XCTAssertNil(ctrl.checkTimeouts(now: 3.3).fellBackToTier)

        let s4 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s4, wireBytes: 5000, captureAt: 3.3, enqueuedAt: 3.3)
        ctrl.onFrameStreamAccepted(seq: s4, acceptedAt: 3.35)
        let fb2 = ctrl.checkTimeouts(now: 4.4)
        XCTAssertEqual(fb2.fellBackToTier, .appleImageIO)
        XCTAssertEqual(ctrl.activeCodecTier, .appleImageIO)
    }

    func testDashStartStopCommands() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        XCTAssertTrue(ctrl.canSendNow)
        ctrl.onDashCommand(serviceType: Int(NaviLite.Service.stopContentUpdate), payload: [1, 0])
        XCTAssertTrue(ctrl.dashPaused)
        XCTAssertFalse(ctrl.canSendNow)
        ctrl.onDashCommand(serviceType: Int(NaviLite.Service.startContentUpdate), payload: [1, 0])
        XCTAssertFalse(ctrl.dashPaused)
        XCTAssertTrue(ctrl.canSendNow)
    }

    // MARK: - 5. Deterministic MT-07 Link Simulator (proves FPS gain & fixes Issue #32)

    func testDeterministicMT07LinkSimulator() {
        // Simulate 10 seconds of streaming on a 55 KB/s Bluetooth iAP2 link with 45 ms CCU decode delay
        // and periodic 0.8s static screen pauses (which broke the legacy controller in Issue #32).
        let sim55 = simulateMT07Link(linkBps: 55_000, decodeSec: 0.045, durationSec: 10.0, targetFps: 20, preset: .balanced, includeStaticPauses: false)
        XCTAssertGreaterThanOrEqual(sim55.fps, 9.5, "Expected >=9.5 fps at 55 KB/s, got \(sim55.fps)")
        XCTAssertLessThanOrEqual(sim55.fps, 55_000.0 / Double(sim55.avgBytes) + 1.0)
        XCTAssertGreaterThanOrEqual(sim55.minBudgetBytes, StreamPreset.balanced.minFrameBudget)

        // With 100 KB/s link, should easily sustain 14-18+ fps without exceeding decoder ceiling (1/0.045 = 22.2 fps).
        let sim100 = simulateMT07Link(linkBps: 100_000, decodeSec: 0.045, durationSec: 10.0, targetFps: 20, preset: .performance, includeStaticPauses: false)
        XCTAssertGreaterThanOrEqual(sim100.fps, 15.0, "Expected >=15 fps at 100 KB/s, got \(sim100.fps)")
        XCTAssertLessThanOrEqual(sim100.fps, 22.5)

        // Issue #32 regression test: static pauses at 8 fps MUST NOT collapse throughput estimate or quality!
        let simPauses = simulateMT07Link(linkBps: 55_000, decodeSec: 0.045, durationSec: 10.0, targetFps: 8, preset: .sharpness, includeStaticPauses: true)
        XCTAssertGreaterThanOrEqual(simPauses.finalEstimatedBps, 35_000, "Static pauses must not poison EWMA bandwidth estimate (got \(simPauses.finalEstimatedBps))")
        XCTAssertGreaterThanOrEqual(simPauses.minBudgetBytes, StreamPreset.sharpness.minFrameBudget)
    }

    // MARK: - 6. AppGroupResolver embedded.mobileprovision & BroadcastStats IPC tests

    func testMobileProvisionParsingAndCandidateOrder() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>ApplicationIdentifierPrefix</key>
            <array><string>ABC123XYZ9</string></array>
            <key>Entitlements</key>
            <dict>
                <key>com.apple.security.application-groups</key>
                <array><string>group.app.pillion.ABC123XYZ9</string></array>
            </dict>
        </dict>
        </plist>
        """
        // Wrap with synthetic binary CMS header & trailer bytes like a real mobileprovision.
        var blob = Data([0x30, 0x82, 0x10, 0x00, 0x06, 0x09])
        blob.append(xml.data(using: .utf8)!)
        blob.append(contentsOf: [0x00, 0x01, 0x02, 0xFF])

        let info = AppGroupResolver.parseMobileProvision(blob)
        XCTAssertEqual(info?.applicationGroups, ["group.app.pillion.ABC123XYZ9"])
        XCTAssertEqual(info?.teamPrefixes, ["ABC123XYZ9"])

        let cands = AppGroupResolver.buildCandidates(
            ownProvision: info,
            appProvision: nil,
            ownAltGroups: ["group.alt.sidestore"],
            appAltGroups: [],
            appBundleId: "app.pillion.dev.ABC123XYZ9"
        )
        XCTAssertEqual(cands.first, "group.app.pillion.ABC123XYZ9")
        XCTAssertTrue(cands.contains("group.alt.sidestore"))
        XCTAssertTrue(cands.contains("group.app.pillion"))
        XCTAssertEqual(cands.count, Set(cands).count, "Candidates must be deduplicated")
    }

    func testSettingsAndStatsAtomicJsonRoundTrip() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pillion-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let settings = BroadcastSettingsSnapshot(
            maxFps: 24, quality: 65, preset: .performance, layout: .fill, codec: .auto,
            disconnectAlertEnabled: true, disconnectAlertSound: false
        )
        settings.write(to: dir)
        XCTAssertEqual(BroadcastSettingsSnapshot.read(from: dir), settings)

        // Backwards-compatible decoding of legacy settings JSON missing disconnectAlert* fields.
        let legacyJson = #"{"maxFps":20,"quality":55,"preset":"balanced","layout":"fill","codec":"auto"}"#.data(using: .utf8)!
        let decodedLegacy = try? JSONDecoder().decode(BroadcastSettingsSnapshot.self, from: legacyJson)
        XCTAssertEqual(decodedLegacy?.disconnectAlertEnabled, true)
        XCTAssertEqual(decodedLegacy?.disconnectAlertSound, true)

        let stats = BroadcastStatsSnapshot(
            ts: 1234.5, phase: .streaming, fps: 14.2, kbPerFrame: 4.8, linkKBps: 68.1,
            ackMs: 49, encodeMs: 1.4, effectiveQuality: 52, codec: "Turbo", transport: "bike", dash: "480x240", availableMemMB: 34
        )
        stats.write(to: dir)
        XCTAssertEqual(BroadcastStatsSnapshot.read(from: dir), stats)
    }

    // MARK: - 7. Ride usability helpers (EAAccessory matcher, NavApp launcher, Disconnect alerts, Live Activity)

    func testBikeAccessoryMatcherDetectsNaviLiteAndHandlesDisconnect() {
        let unrelated = BikeAccessoryDescriptor(name: "Cardo Packtalk", protocolStrings: ["com.cardo.audio"], connectionID: 1)
        let yamaha = BikeAccessoryDescriptor(name: "Yamaha MT-07", protocolStrings: ["com.garmin.navilite.data"], connectionID: 42)

        XCTAssertEqual(BikeAccessoryMatcher.evaluate(accessories: [unrelated]), BikeAccessoryState(connected: false))
        XCTAssertEqual(
            BikeAccessoryMatcher.evaluate(accessories: [unrelated, yamaha]),
            BikeAccessoryState(connected: true, accessoryName: "Yamaha MT-07", connectionID: 42)
        )
        XCTAssertEqual(BikeAccessoryMatcher.evaluate(accessories: []), BikeAccessoryState(connected: false))
    }

    func testNavAppDetectionRespectsInstalledSchemesAndFallback() {
        let all = NavAppOption.detectAvailable { _ in true }
        XCTAssertEqual(all, [.waze, .googleMaps, .appleMaps])

        let onlyGoogle = NavAppOption.detectAvailable { $0.scheme == "comgooglemaps" }
        XCTAssertEqual(onlyGoogle, [.googleMaps])

        let none = NavAppOption.detectAvailable { _ in false }
        XCTAssertEqual(none, [.appleMaps])
    }

    func testDisconnectAlertTrackerDeduplicatesAndResetsOnReconnect() {
        var tracker = DisconnectAlertTracker()
        // Never connected yet -> do not fire alert.
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false))

        tracker.onHandshakeSucceeded()
        // Intentional stop -> do not fire alert.
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: true))
        // Disabled -> do not fire alert.
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: false, isIntentionalStop: false))
        // Real drop while riding -> fires once.
        XCTAssertTrue(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false))
        // Retry loop second failure -> deduplicated.
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false))

        // Reconnect succeeds -> re-arms for future drops.
        tracker.onHandshakeSucceeded()
        XCTAssertTrue(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false))
    }

    func testDisconnectAlertSuppressedOnKeyOffAfterDashPause() {
        var tracker = DisconnectAlertTracker()
        tracker.onHandshakeSucceeded()

        // Normal MT-07 key-off: CCU sends STOP_CONTENT_UPDATE (svc 56) ~0.4-1.4s before BT disconnect.
        tracker.onDashPaused(at: 100.0)
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false, now: 101.4, dashPaused: true))
        XCTAssertFalse(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false, now: 101.4, dashPaused: false))

        // If riding resumed and later BT actually drops mid-ride, alert MUST fire.
        tracker.onDashResumed()
        XCTAssertTrue(tracker.shouldNotifyOnDisconnect(alertEnabled: true, isIntentionalStop: false, now: 110.0, dashPaused: false))
    }

    // MARK: - 8. MT-07 Real-Ride Log Regression Tests (0.3.0-opt.3)

    func testBudgetDoesNotInvertUnderPipelinedMT07Load() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        var t = 0.0
        // Simulate 40 pipelined frames matching the real MT-07 log: ~6.5 KB/f, ~78 KB/s, 155ms 2-in-flight RTT.
        let s1 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 6_500, captureAt: t, enqueuedAt: t)
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: t + 0.002)
        _ = ctrl.onImageAck(payload: [UInt8(s1 & 0xff), UInt8(s1 >> 8)], receivedAt: t + 0.075)
        XCTAssertEqual(ctrl.ackMode, .sequenceBased)

        t = 0.075
        var prevSeq: UInt16? = nil
        for i in 0..<40 {
            let seq = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: seq, wireBytes: 6_500, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: seq, acceptedAt: t + 0.002)
            if let old = prevSeq {
                // ACK arrives ~155 ms after acceptance (2 frames in flight, 78 ms cadence -> ~83 KB/s).
                _ = ctrl.onImageAck(payload: [UInt8(old & 0xff), UInt8(old >> 8)], receivedAt: t + 0.078)
            }
            prevSeq = seq
            t += 0.078
            if i == 39, let last = prevSeq {
                _ = ctrl.onImageAck(payload: [UInt8(last & 0xff), UInt8(last >> 8)], receivedAt: t + 0.078)
            }
        }

        // Under Performance @ 25 fps, budget MUST bind near ~3.4-4.2 KB (NOT ~11 KB pinned at Q45!).
        let perfBudget = ctrl.targetByteBudget(preset: .performance, targetFps: 25)
        XCTAssertLessThanOrEqual(perfBudget, 4_500, "Performance budget must bind under 2-in-flight MT-07 RTT (got \(perfBudget)B)")
        XCTAssertGreaterThanOrEqual(perfBudget, StreamPreset.performance.minFrameBudget)

        // Balanced and Sharpness budgets must step upward monotonically.
        let balBudget = ctrl.targetByteBudget(preset: .balanced, targetFps: 20)
        let sharpBudget = ctrl.targetByteBudget(preset: .sharpness, targetFps: 15)
        XCTAssertGreaterThan(balBudget, perfBudget)
        XCTAssertGreaterThan(sharpBudget, balBudget)
    }

    func testKeepAliveAndSniffWakeDoNotPoisonBandwidthOrWindow() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        var t = 0.0
        // Warm up active riding at ~80 KB/s (6.4 KB every 80 ms, 150 ms RTT).
        for i in 0..<20 {
            let seq = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: seq, wireBytes: 6_400, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: seq, acceptedAt: t + 0.002)
            _ = ctrl.onImageAck(payload: [UInt8(seq & 0xff), UInt8(seq >> 8)], receivedAt: t + 0.080)
            t += 0.080
            if i == 0 { XCTAssertEqual(ctrl.ackMode, .sequenceBased) }
        }
        let bpsBeforeIdle = ctrl.estimatedBps
        XCTAssertGreaterThan(bpsBeforeIdle, 65_000)
        XCTAssertEqual(ctrl.maxInFlight, 2)

        // Simulate 60 seconds of static screen with 1 Hz keep-alives taking 450 ms each (BT Classic Sniff Mode).
        for _ in 0..<60 {
            t += 1.0
            let seq = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: seq, wireBytes: 5_000, captureAt: t, enqueuedAt: t, isKeepAlive: true)
            ctrl.onFrameStreamAccepted(seq: seq, acceptedAt: t + 0.002)
            _ = ctrl.onImageAck(payload: [UInt8(seq & 0xff), UInt8(seq >> 8)], receivedAt: t + 0.450)
        }
        XCTAssertEqual(ctrl.estimatedBps, bpsBeforeIdle, accuracy: 1.0, "Keep-alives must never poison active estimatedBps")
        XCTAssertEqual(ctrl.maxInFlight, 2, "Keep-alives must never collapse seq2 window")

        // First fresh motion frame waking BT out of Sniff Mode (380 ms wake RTT) MUST also not poison estimates.
        t += 0.50
        let wakeSeq = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: wakeSeq, wireBytes: 5_500, captureAt: t, enqueuedAt: t, isKeepAlive: false)
        ctrl.onFrameStreamAccepted(seq: wakeSeq, acceptedAt: t + 0.002)
        _ = ctrl.onImageAck(payload: [UInt8(wakeSeq & 0xff), UInt8(wakeSeq >> 8)], receivedAt: t + 0.380)
        XCTAssertEqual(ctrl.estimatedBps, bpsBeforeIdle, accuracy: 1.0, "Post-idle Sniff wake must not poison active estimatedBps")
        XCTAssertEqual(ctrl.maxInFlight, 2)
    }

    func testWindowHysteresisSurvivesMT07JitterAndDropsOnlyOnSustainedCongestion() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        var t = 0.0
        let s1 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s1, wireBytes: 5_000, captureAt: t, enqueuedAt: t)
        ctrl.onFrameStreamAccepted(seq: s1, acceptedAt: t)
        _ = ctrl.onImageAck(payload: [UInt8(s1 & 0xff), UInt8(s1 >> 8)], receivedAt: t + 0.080)
        t += 0.085
        XCTAssertEqual(ctrl.maxInFlight, 2)

        // Normal MT-07 2-in-flight RTT (155-230 ms) MUST NEVER collapse window to 1.
        for lat in [0.16, 0.19, 0.21, 0.22, 0.18, 0.23, 0.17, 0.20] {
            let s = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: s, wireBytes: 6_000, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: s, acceptedAt: t)
            _ = ctrl.onImageAck(payload: [UInt8(s & 0xff), UInt8(s >> 8)], receivedAt: t + lat)
            t += lat + 0.01
            XCTAssertEqual(ctrl.maxInFlight, 2, "Normal MT-07 latency \(lat)s must not drop seq2 window")
        }

        // 6 consecutive active ACKs > 350 ms -> drops cleanly to 1.
        for i in 0..<6 {
            let s = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: s, wireBytes: 6_000, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: s, acceptedAt: t)
            _ = ctrl.onImageAck(payload: [UInt8(s & 0xff), UInt8(s >> 8)], receivedAt: t + 0.40)
            t += 0.41
            if i < 5 { XCTAssertEqual(ctrl.maxInFlight, 2) }
        }
        XCTAssertEqual(ctrl.maxInFlight, 1, "Sustained >350ms congestion should back off to window=1")

        // 4 consecutive healthy active ACKs < 240 ms -> recovers cleanly to 2.
        for i in 0..<4 {
            let s = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: s, wireBytes: 5_000, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: s, acceptedAt: t)
            _ = ctrl.onImageAck(payload: [UInt8(s & 0xff), UInt8(s >> 8)], receivedAt: t + 0.14)
            t += 0.15
            if i < 3 { XCTAssertEqual(ctrl.maxInFlight, 1) }
        }
        XCTAssertEqual(ctrl.maxInFlight, 2, "Recovered healthy link should restore window=2")
    }

    func testEncodeSharpStaticPreservesMotionScale() {
        let encoder = CompactJPEGEncoder()
        let mapFrame = makeMapLikeFrame420(width: 480, height: 240)
        // Drive adaptive scale high (compressed motion) under Performance @ 3.4 KB budget.
        for _ in 0..<5 {
            _ = encoder.encodeToBudget(.yuv420(mapFrame), tier: .compactTurbo, preset: .performance, maxQuality: 45, targetBudgetBytes: 3_400)
        }
        let motionScaleBefore = encoder.currentLumaScalePct
        XCTAssertGreaterThan(motionScaleBefore, CompactJPEGEncoder.qualityToMinScalePct(45) + 10.0)

        let sharp = encoder.encodeSharpStatic(.yuv420(mapFrame), tier: .compactTurbo, preset: .performance, maxQuality: 45)
        XCTAssertNotNil(sharp)
        XCTAssertEqual(sharp?.effectiveQuality, 45)
        XCTAssertEqual(encoder.currentLumaScalePct, motionScaleBefore, accuracy: 0.001, "Sharp static frame must not perturb motion scale")
        if let jpg = sharp?.data {
            XCTAssertEqual(JPEGAudit.validate(jpg, width: 480, height: 240), [])
        }
    }

    func testBatchedAcksDoNotSpikeEstimatedBps() {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        var t = 0.0
        // Establish 2-in-flight steady state at ~70 KB/s (5 KB every ~71 ms).
        let s0 = ctrl.allocateSequence()
        ctrl.onFrameEnqueued(seq: s0, wireBytes: 5_000, captureAt: t, enqueuedAt: t)
        ctrl.onFrameStreamAccepted(seq: s0, acceptedAt: t + 0.001)
        _ = ctrl.onImageAck(payload: [UInt8(s0 & 0xff), UInt8(s0 >> 8)], receivedAt: t + 0.071)
        t += 0.071

        // Simulate 15 pairs of Bluetooth-batched ACKs: 132 ms pause followed by 10 ms burst (mean 71 ms = ~70 KB/s).
        for _ in 0..<15 {
            let sA = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: sA, wireBytes: 5_000, captureAt: t, enqueuedAt: t)
            ctrl.onFrameStreamAccepted(seq: sA, acceptedAt: t + 0.001)
            let sB = ctrl.allocateSequence()
            ctrl.onFrameEnqueued(seq: sB, wireBytes: 5_000, captureAt: t + 0.002, enqueuedAt: t + 0.002)
            ctrl.onFrameStreamAccepted(seq: sB, acceptedAt: t + 0.003)

            _ = ctrl.onImageAck(payload: [UInt8(sA & 0xff), UInt8(sA >> 8)], receivedAt: t + 0.132)
            _ = ctrl.onImageAck(payload: [UInt8(sB & 0xff), UInt8(sB >> 8)], receivedAt: t + 0.142)
            t += 0.142
            XCTAssertLessThan(ctrl.estimatedBps, 95_000, "Batched BT ACKs must not cause fake 130-150 KB/s spike (got \(ctrl.estimatedBps))")
            XCTAssertGreaterThan(ctrl.estimatedBps, 50_000)
        }
    }

    func testLandscapeBoxPreDecimationMatchesCoreImage() {
        // Real iPhone 16 Pro ReplayKit capture geometry: 884x1920 420f rotated landscape (.left / .right -> 3.68x shrink).
        let pb = makeQuadrant420fBuffer(width: 884, height: 1920)
        let downscaler = FrameDownscaler(highQualityResampling: false)
        let ci = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

        for orient in [CGImagePropertyOrientation.left, .right] {
            let frame = Frame420(width: 480, height: 240)
            guard case .yuv420(let out)? = downscaler.downscale(pb, orientation: orient, layout: .fill, into: frame) else {
                return XCTFail("downscale failed for landscape orient \(orient)")
            }
            let ciImg = CIImage(cvPixelBuffer: pb).oriented(orient)
            let e = ciImg.extent
            let cw = e.height * 2.0
            let cropRect = CGRect(x: e.origin.x + (e.width - cw) / 2, y: e.origin.y, width: cw, height: e.height)
            let t = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
                .concatenating(CGAffineTransform(scaleX: 480.0 / cropRect.width, y: 240.0 / cropRect.height))
            let rendered = ciImg.cropped(to: cropRect).transformed(by: t).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 240))
            guard let cg = ci.createCGImage(rendered, from: CGRect(x: 0, y: 0, width: 480, height: 240)) else {
                return XCTFail("createCGImage failed")
            }
            var rgba = [UInt8](repeating: 0, count: 480 * 240 * 4)
            rgba.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress, width: 480, height: 240, bitsPerComponent: 8,
                    bytesPerRow: 480 * 4, space: srgb,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return }
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 480, height: 240))
            }
            for (px, py) in [(120, 60), (360, 60), (120, 180), (360, 180)] {
                let cpuY = Int(out.y[py * out.paddedWidth + px])
                let ciY = Int(rgba[(py * 480 + px) * 4])
                XCTAssertLessThanOrEqual(abs(cpuY - ciY), 22, "Box2x2 landscape orient \(orient.rawValue) mismatch at (\(px),\(py)): cpu=\(cpuY) ci=\(ciY)")
            }
        }
    }

    func testLiveActivityPresentationMapping() {
        let streaming = LiveActivityPresentation.from(snapshot: BroadcastStatsSnapshot(
            phase: .streaming, fps: 14.6, kbPerFrame: 5.2, codec: "Turbo"
        ))
        XCTAssertTrue(streaming.connected)
        XCTAssertEqual(streaming.statusText, "Emitiendo")
        XCTAssertEqual(streaming.kbPerFrame, 5)
        XCTAssertEqual(streaming.fps, 14.6, accuracy: 0.01)

        let reconnecting = LiveActivityPresentation.from(snapshot: BroadcastStatsSnapshot(phase: .reconnecting))
        XCTAssertFalse(reconnecting.connected)
        XCTAssertEqual(reconnecting.statusText, "Reconectando…")
    }

    // MARK: - Helpers

    private struct SimResult {
        let fps: Double
        let avgBytes: Int
        let minBudgetBytes: Int
        let finalEstimatedBps: Double
    }

    private func simulateMT07Link(
        linkBps: Double,
        decodeSec: Double,
        durationSec: Double,
        targetFps: Int,
        preset: StreamPreset,
        includeStaticPauses: Bool
    ) -> SimResult {
        let ctrl = StreamingController(initialCodec: .auto, now: 0)
        var t = 0.0
        var wireBusyUntil = 0.0
        var dashBusyUntil = 0.0
        var pendingAcks: [(seq: UInt16, arriveAt: Double)] = []
        var ackedCount = 0
        var totalBytes = 0
        var minBudget = Int.max
        let minInterval = 1.0 / Double(targetFps)
        var lastSend = -1.0

        while t < durationSec {
            // Deliver any ACKs due at or before t.
            while let idx = pendingAcks.firstIndex(where: { $0.arriveAt <= t + 1e-6 }) {
                let item = pendingAcks.remove(at: idx)
                let res = ctrl.onImageAck(payload: [UInt8(item.seq & 0xff), UInt8(item.seq >> 8)], receivedAt: item.arriveAt)
                if let f = res.matchedFrame {
                    ackedCount += 1
                    totalBytes += f.wireBytes
                }
            }

            // Simulate static screen pauses (every 2.5s, pause capture for 0.8s).
            let inPause = includeStaticPauses && (t.truncatingRemainder(dividingBy: 2.5) > 1.7)
            if !inPause && ctrl.canSendNow && (t - lastSend) >= minInterval - 1e-6 {
                let budget = ctrl.targetByteBudget(preset: preset, targetFps: targetFps)
                minBudget = min(minBudget, budget)
                let wireBytes = budget + 19
                let seq = ctrl.allocateSequence()
                ctrl.onFrameEnqueued(seq: seq, wireBytes: wireBytes, captureAt: t, enqueuedAt: t)
                let txStart = max(t, wireBusyUntil)
                let txEnd = txStart + Double(wireBytes) / linkBps
                wireBusyUntil = txEnd
                // Model stream acceptance happening right before wire finish.
                ctrl.onFrameStreamAccepted(seq: seq, acceptedAt: txEnd)
                let decodeStart = max(txEnd, dashBusyUntil)
                let ackAt = decodeStart + decodeSec
                dashBusyUntil = ackAt
                pendingAcks.append((seq: seq, arriveAt: ackAt))
                lastSend = t
            }

            // Advance virtual clock to the next interesting event (zero sleeps!).
            let nextAck = pendingAcks.map(\.arriveAt).min() ?? durationSec
            let nextPace = lastSend + minInterval
            var nextT = min(durationSec, nextAck)
            if ctrl.canSendNow && !inPause {
                nextT = min(nextT, max(t + 0.001, nextPace))
            } else if inPause {
                nextT = min(nextT, t + 0.05)
            }
            t = max(t + 0.0005, nextT)
        }
        return SimResult(
            fps: Double(ackedCount) / durationSec,
            avgBytes: ackedCount > 0 ? totalBytes / ackedCount : 0,
            minBudgetBytes: minBudget,
            finalEstimatedBps: ctrl.estimatedBps
        )
    }

    private func makeTestFrame420(width: Int, height: Int) -> Frame420 {
        let f = Frame420(width: width, height: height)
        for r in 0..<height {
            for c in 0..<width {
                let isBox = (r >= 20 && r < 90 && c >= 20 && c < 200)
                let isRoad = abs(r - c / 2) < 6
                f.y[r * f.paddedWidth + c] = isBox ? ((r + c) % 4 == 0 ? 240 : 60) : (isRoad ? 220 : 140)
            }
        }
        for r in 0..<(height / 2) {
            for c in 0..<(width / 2) {
                f.cb[r * f.chromaWidth + c] = (r < 45 && c < 100) ? 95 : 132
                f.cr[r * f.chromaWidth + c] = (r < 45 && c < 100) ? 90 : 124
            }
        }
        f.padEdges()
        return f
    }

    private func makeMapLikeFrame420(width: Int, height: Int) -> Frame420 {
        let f = Frame420(width: width, height: height)
        for r in 0..<height {
            for c in 0..<width {
                let banner = (r >= 8 && r < 68 && c >= 12 && c < 220)
                let roadH = (r % 36 < 5)
                let roadV = (c % 48 < 5)
                let diag = abs((r * 2) - c) < 8
                let textStripe = banner && (r % 10 < 3) && (c > 60) && ((c / 4) % 2 == 0)
                let yVal: UInt8
                if textStripe { yVal = 248 }
                else if banner { yVal = 65 }
                else if diag { yVal = 115 }
                else if roadH || roadV { yVal = 240 }
                else { yVal = 215 }
                f.y[r * f.paddedWidth + c] = yVal
            }
        }
        f.padEdges()
        return f
    }

    private func makeQuadrant420fBuffer(width: Int, height: Int) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs as CFDictionary, &pb)
        let buffer = pb!
        CVPixelBufferLockBaseAddress(buffer, [])
        let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for r in 0..<height {
            let bottom = r >= height / 2
            for c in 0..<width {
                let right = c >= width / 2
                let val: UInt8
                switch (bottom, right) {
                case (false, false): val = 235 // Top-Left: bright white
                case (false, true):  val = 30  // Top-Right: very dark
                case (true, false):  val = 175 // Bottom-Left: mid-bright
                case (true, true):   val = 95  // Bottom-Right: mid-dark
                }
                yBase[r * yStride + c] = val
            }
        }
        for r in 0..<(height / 2) {
            memset(cBase + r * cStride, 128, width)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CJPEGTurbo

/// Byte-budget JPEG encoder supporting 3 tiers with identical Yamaha/Garmin CCU baseline output:
/// - `.compactTurbo`: libjpeg-turbo with flattened nav luma table (alpha=0.25), tuned chroma table, and optimized Huffman (-64..71% bytes vs legacy)
/// - `.standardTurbo`: libjpeg-turbo with standard IJG tables + standard Annex-K Huffman (matches Android Bitmap.compress byte structure)
/// - `.appleImageIO`: Apple CGImageDestination + JPEGAudit.strip compatibility fallback
public final class CompactJPEGEncoder {
    /// Current adaptive luma quantization scale percentage for Compact Turbo (100 = baseline flat table;
    /// lower = sharper/larger, higher = smaller/more compressed).
    public private(set) var currentLumaScalePct: Double = 130.0
    /// Current IJG / ImageIO quality (10...80) for Standard Turbo / Apple ImageIO tiers.
    public private(set) var currentStdQuality: Double = 45.0

    public struct EncodedResult {
        public let data: Data
        public let effectiveQuality: Int // normalized 10...80 readout for telemetry
        public let encodeAttempts: Int
    }

    public init() {}

    public func reset(maxQuality: Int) {
        currentStdQuality = Double(min(max(maxQuality, 10), 80))
        currentLumaScalePct = Self.qualityToMinScalePct(maxQuality)
    }

    /// Maps the user's max quality slider (10..80) to the sharpest allowed luma scale % (lower = sharper).
    /// q80 -> 45% (razor sharp), q55 -> 85%, q40 -> 115%, q20 -> 185%.
    public static func qualityToMinScalePct(_ maxQuality: Int) -> Double {
        let clamped = Double(min(max(maxQuality, 10), 80))
        // Exponential mapping matching bytes ~ scale^-0.78
        return max(40.0, 230.0 - (clamped - 10.0) * (185.0 / 70.0))
    }

    /// Approximate 10...80 quality display value corresponding to a Compact Turbo scale %.
    public static func scalePctToDisplayQuality(_ scalePct: Double) -> Int {
        let q = 80.0 - (scalePct - 45.0) * (70.0 / 185.0)
        return min(max(Int(q.rounded()), 10), 80)
    }

    /// Encode a downscaled frame targeting `targetBudgetBytes` while honoring `preset` and `maxQuality`.
    /// Performs 1 encode in steady state; runs at most 1 fast correction pass if frame size overshoots
    /// budget by >30% (e.g. abrupt scene transition from dark screen to dense map).
    public func encodeToBudget(
        _ frame: DownscaledFrame,
        tier: ActiveCodecTier,
        preset: StreamPreset,
        maxQuality: Int,
        targetBudgetBytes: Int
    ) -> EncodedResult? {
        let clampedBudget = max(preset.minFrameBudget, targetBudgetBytes)
        switch tier {
        case .compactTurbo:
            let minScale = Self.qualityToMinScalePct(maxQuality)
            let maxScale = max(minScale, Double(preset.maxLumaScalePct))
            currentLumaScalePct = min(max(currentLumaScalePct, minScale), maxScale)
            let useMediumChroma = (preset == .sharpness)

            guard let first = encodeCompactTurbo(frame, lumaScalePct: Int(currentLumaScalePct.rounded()), mediumChroma: useMediumChroma) else {
                return nil
            }
            var chosen = first
            var attempts = 1

            // Power-law predictor: bytes ~ scale^-0.78 => scale' = scale * (bytes / budget)^(1/0.78).
            let ratio = Double(first.count) / Double(clampedBudget)
            let idealScale = currentLumaScalePct * pow(ratio, 1.0 / 0.78)
            let smoothed = clampStep(current: currentLumaScalePct, target: idealScale, minFactor: 0.78, maxFactor: 1.35)
            let nextScale = min(max(smoothed, minScale), maxScale)

            // If we overshot budget by >30% and have room to tighten scale, do one immediate re-encode (~0.6ms).
            if ratio > 1.30 && nextScale > currentLumaScalePct + 4.0 {
                let emergencyScale = min(maxScale, max(nextScale, currentLumaScalePct * pow(ratio, 1.0 / 0.78)))
                if let second = encodeCompactTurbo(frame, lumaScalePct: Int(emergencyScale.rounded()), mediumChroma: useMediumChroma),
                   second.count < first.count {
                    chosen = second
                    currentLumaScalePct = emergencyScale
                    attempts = 2
                } else {
                    currentLumaScalePct = nextScale
                }
            } else {
                currentLumaScalePct = nextScale
            }

            return EncodedResult(
                data: chosen,
                effectiveQuality: Self.scalePctToDisplayQuality(currentLumaScalePct),
                encodeAttempts: attempts
            )

        case .standardTurbo, .appleImageIO:
            let minQ = Double(min(maxQuality, preset.minStandardQuality))
            let maxQ = Double(maxQuality)
            currentStdQuality = min(max(currentStdQuality, minQ), maxQ)

            let firstOpt: Data? = (tier == .standardTurbo)
                ? encodeStandardTurbo(frame, quality: Int(currentStdQuality.rounded()))
                : encodeAppleImageIO(frame, quality: currentStdQuality / 100.0)
            guard let first = firstOpt else { return nil }
            var chosen = first
            var attempts = 1

            let ratio = Double(first.count) / Double(clampedBudget)
            let nextQ: Double
            if ratio > 1.12 {
                let drop = min(12.0, (ratio - 1.0) * 28.0)
                nextQ = max(minQ, currentStdQuality - drop)
            } else if ratio < 0.85 {
                let rise = min(6.0, (1.0 - ratio) * 18.0)
                nextQ = min(maxQ, currentStdQuality + rise)
            } else {
                nextQ = currentStdQuality
            }

            if ratio > 1.35 && nextQ < currentStdQuality - 3.0 {
                let emergencyQ = max(minQ, currentStdQuality - min(20.0, (ratio - 1.0) * 35.0))
                let secondOpt: Data? = (tier == .standardTurbo)
                    ? encodeStandardTurbo(frame, quality: Int(emergencyQ.rounded()))
                    : encodeAppleImageIO(frame, quality: emergencyQ / 100.0)
                if let second = secondOpt, second.count < first.count {
                    chosen = second
                    currentStdQuality = emergencyQ
                    attempts = 2
                } else {
                    currentStdQuality = nextQ
                }
            } else {
                currentStdQuality = nextQ
            }

            return EncodedResult(
                data: chosen,
                effectiveQuality: Int(currentStdQuality.rounded()),
                encodeAttempts: attempts
            )
        }
    }

    /// One-shot full-sharpness encode for static scenes (e.g. stopped at a red light) using the
    /// user's `maxQuality` ceiling WITHOUT perturbing adaptive motion `currentLumaScalePct`.
    public func encodeSharpStatic(
        _ frame: DownscaledFrame,
        tier: ActiveCodecTier,
        preset: StreamPreset,
        maxQuality: Int
    ) -> EncodedResult? {
        let clampedQ = min(max(maxQuality, 10), 80)
        switch tier {
        case .compactTurbo:
            let minScale = Self.qualityToMinScalePct(clampedQ)
            let useMediumChroma = (preset == .sharpness)
            guard let jpg = encodeCompactTurbo(frame, lumaScalePct: Int(minScale.rounded()), mediumChroma: useMediumChroma) else {
                return nil
            }
            return EncodedResult(
                data: jpg,
                effectiveQuality: Self.scalePctToDisplayQuality(minScale),
                encodeAttempts: 1
            )
        case .standardTurbo:
            guard let jpg = encodeStandardTurbo(frame, quality: clampedQ) else { return nil }
            return EncodedResult(data: jpg, effectiveQuality: clampedQ, encodeAttempts: 1)
        case .appleImageIO:
            guard let jpg = encodeAppleImageIO(frame, quality: Double(clampedQ) / 100.0) else { return nil }
            return EncodedResult(data: jpg, effectiveQuality: clampedQ, encodeAttempts: 1)
        }
    }

    /// Direct one-shot Compact Turbo encode (also used by benchmarks & unit tests).
    public func encodeCompactTurbo(_ frame: DownscaledFrame, lumaScalePct: Int, mediumChroma: Bool = false, optimize: Bool = true) -> Data? {
        let chroma = mediumChroma ? QuantTables.navChromaMedium : QuantTables.navChromaCoarse
        return encodeWithLibjpeg(frame, luma: QuantTables.navLumaFlat, chroma: chroma, scaleOrQuality: lumaScalePct, chromaScale: 100, optimize: optimize)
    }

    /// Direct one-shot Standard Turbo encode (IJG tables + standard Annex-K Huffman — matches Android).
    public func encodeStandardTurbo(_ frame: DownscaledFrame, quality: Int, optimize: Bool = false) -> Data? {
        return encodeWithLibjpeg(frame, luma: nil, chroma: nil, scaleOrQuality: quality, chromaScale: 100, optimize: optimize)
    }

    /// Direct one-shot Apple ImageIO encode + JFIF-only metadata strip.
    public func encodeAppleImageIO(_ frame: DownscaledFrame, quality: Double) -> Data? {
        let rawData: Data?
        switch frame {
        case .yuv420(let f):
            // Convert tiny 480x240 YUV420 to RGBA for CGImageDestination fallback.
            let rgba = Self.yuv420ToRGBA(f)
            rawData = Self.encodeRGBAWithImageIO(rgba: rgba, width: f.width, height: f.height, quality: quality)
        case .bgra(let data, let width, let height, let stride):
            rawData = Self.encodeBGRAWithImageIO(bgra: data, width: width, height: height, stride: stride, quality: quality)
        }
        guard let raw = rawData else { return nil }
        return JPEGAudit.strip(raw) ?? raw
    }

    private func encodeWithLibjpeg(
        _ frame: DownscaledFrame,
        luma: [UInt32]?,
        chroma: [UInt32]?,
        scaleOrQuality: Int,
        chromaScale: Int,
        optimize: Bool
    ) -> Data? {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outSize: Int = 0
        let optFlag: Int32 = optimize ? 1 : 0

        let rc: Int32 = {
            switch frame {
            case .yuv420(let f):
                return f.y.withUnsafeBufferPointer { yBuf in
                    f.cb.withUnsafeBufferPointer { cbBuf in
                        f.cr.withUnsafeBufferPointer { crBuf in
                            if let l = luma, let c = chroma {
                                return l.withUnsafeBufferPointer { lBuf in
                                    c.withUnsafeBufferPointer { cBuf in
                                        pj_encode_yuv420(
                                            yBuf.baseAddress, Int32(f.paddedWidth),
                                            cbBuf.baseAddress, crBuf.baseAddress, Int32(f.chromaWidth),
                                            Int32(f.width), Int32(f.height),
                                            lBuf.baseAddress, cBuf.baseAddress,
                                            Int32(scaleOrQuality), Int32(chromaScale), optFlag,
                                            &outPtr, &outSize
                                        )
                                    }
                                }
                            } else {
                                return pj_encode_yuv420(
                                    yBuf.baseAddress, Int32(f.paddedWidth),
                                    cbBuf.baseAddress, crBuf.baseAddress, Int32(f.chromaWidth),
                                    Int32(f.width), Int32(f.height),
                                    nil, nil,
                                    Int32(scaleOrQuality), Int32(chromaScale), optFlag,
                                    &outPtr, &outSize
                                )
                            }
                        }
                    }
                }
            case .bgra(let data, let width, let height, let stride):
                return data.withUnsafeBufferPointer { bBuf in
                    if let l = luma, let c = chroma {
                        return l.withUnsafeBufferPointer { lBuf in
                            c.withUnsafeBufferPointer { cBuf in
                                pj_encode_bgra(
                                    bBuf.baseAddress, Int32(stride),
                                    Int32(width), Int32(height),
                                    lBuf.baseAddress, cBuf.baseAddress,
                                    Int32(scaleOrQuality), Int32(chromaScale), optFlag,
                                    &outPtr, &outSize
                                )
                            }
                        }
                    } else {
                        return pj_encode_bgra(
                            bBuf.baseAddress, Int32(stride),
                            Int32(width), Int32(height),
                            nil, nil,
                            Int32(scaleOrQuality), Int32(chromaScale), optFlag,
                            &outPtr, &outSize
                        )
                    }
                }
            }
        }()

        guard rc == 0, let ptr = outPtr, outSize > 0 else {
            if let ptr = outPtr { pj_free(ptr) }
            return nil
        }
        // Transfer ownership directly to Data with custom deallocator (zero extra copy!).
        return Data(bytesNoCopy: ptr, count: outSize, deallocator: .custom { rawPtr, _ in
            pj_free(rawPtr.assumingMemoryBound(to: UInt8.self))
        })
    }

    private func clampStep(current: Double, target: Double, minFactor: Double, maxFactor: Double) -> Double {
        let lo = current * minFactor
        let hi = current * maxFactor
        return min(max(target, lo), hi)
    }

    private static func yuv420ToRGBA(_ f: Frame420) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: f.width * f.height * 4)
        for row in 0..<f.height {
            let yRow = row * f.paddedWidth
            let cRow = (row >> 1) * f.chromaWidth
            let dstRow = row * f.width * 4
            for col in 0..<f.width {
                let y = Int(f.y[yRow + col])
                let cb = Int(f.cb[cRow + (col >> 1)]) - 128
                let cr = Int(f.cr[cRow + (col >> 1)]) - 128
                let r = y + ((1436 * cr + 512) >> 10)
                let g = y - ((352 * cb + 731 * cr + 512) >> 10)
                let b = y + ((1815 * cb + 512) >> 10)
                let off = dstRow + col * 4
                out[off]     = UInt8(clamping: r)
                out[off + 1] = UInt8(clamping: g)
                out[off + 2] = UInt8(clamping: b)
                out[off + 3] = 255
            }
        }
        return out
    }

    private static func encodeRGBAWithImageIO(rgba: [UInt8], width: Int, height: Int, quality: Double) -> Data? {
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: cs, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return encodeCGImage(cg, quality: quality)
    }

    private static func encodeBGRAWithImageIO(bgra: [UInt8], width: Int, height: Int, stride: Int, quality: Double) -> Data? {
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let data = Data(bgra)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: cs, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return encodeCGImage(cg, quality: quality)
    }

    private static func encodeCGImage(_ cg: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 0.95),
        ]
        CGImageDestinationAddImage(dest, cg, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

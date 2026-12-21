import Foundation
import Accelerate
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
#if canImport(Metal)
import Metal
#endif

/// Result of downscaling a ReplayKit `CVPixelBuffer` to the dash size.
public enum DownscaledFrame {
    /// Native planar 4:2:0 output (zero Metal, zero GPU readback, lowest RAM).
    case yuv420(Frame420)
    /// Packed 32-bit BGRA fallback (only used if source is BGRA / 10-bit HDR).
    case bgra(data: [UInt8], width: Int, height: Int, stride: Int)
}

/// Anti-aliased screen downscaler targeting 480x240 (or 480x234) with <2 MB scratch memory.
///
/// Primary path: pure CPU Accelerate `vImageScale_Planar8` + `vImageScale_CbCr8` directly on
/// ReplayKit's native `420f`/`420v` bi-planar YCbCr planes (eliminating Metal/CIContext's
/// default 256 MB memory footprint and iOS's single-pass bilinear aliasing).
/// Fallback path: lazy memory-capped `CIContext` with `highQualityDownsample: true` for BGRA / 10-bit.
public final class FrameDownscaler {
    private var preRotY: [UInt8] = []
    private var preRotCbCr: [UInt8] = []
    private var preRotCb: [UInt8] = []
    private var preRotCr: [UInt8] = []
    private var tempBuf: [UInt8] = []
    private var bgraScratch: [UInt8] = []
    private var lazyCI: CIContext?

    // Video-range ('420v') -> full-range JFIF LUTs.
    private static let videoToFullY: [UInt8] = (0..<256).map { v in
        let scaled = ((Double(v) - 16.0) * 255.0 / 219.0).rounded()
        return UInt8(min(max(scaled, 0), 255))
    }
    private static let videoToFullC: [UInt8] = (0..<256).map { v in
        let scaled = ((Double(v) - 128.0) * 255.0 / 224.0 + 128.0).rounded()
        return UInt8(min(max(scaled, 0), 255))
    }

    /// Use high-quality Lanczos5 resampling by default for sharp, shimmer-free road text.
    public var highQualityResampling: Bool

    public init(highQualityResampling: Bool = true) {
        self.highQualityResampling = highQualityResampling
    }

    /// Computes source crop in buffer coordinates and destination placement in oriented dash coordinates.
    public struct Geometry: Equatable, Sendable {
        public let bufCropX: Int
        public let bufCropY: Int
        public let bufCropW: Int
        public let bufCropH: Int
        public let dstOriX: Int
        public let dstOriY: Int
        public let dstOriW: Int
        public let dstOriH: Int
        public let preRotW: Int
        public let preRotH: Int
        public let rotationConstant: UInt8 // vImage kRotate*
        public let sideways: Bool
    }

    public static func computeGeometry(
        bufW: Int,
        bufH: Int,
        orientation: CGImagePropertyOrientation,
        dashW: Int,
        dashH: Int,
        layout: ScaleLayout
    ) -> Geometry {
        let rotConst: UInt8
        let sideways: Bool
        switch orientation {
        case .right, .rightMirrored:
            rotConst = UInt8(kRotate90DegreesClockwise)
            sideways = true
        case .left, .leftMirrored:
            rotConst = UInt8(kRotate90DegreesCounterClockwise)
            sideways = true
        case .down, .downMirrored:
            rotConst = UInt8(kRotate180DegreesClockwise)
            sideways = false
        default:
            rotConst = UInt8(kRotate0DegreesClockwise)
            sideways = false
        }

        let oriW = sideways ? bufH : bufW
        let oriH = sideways ? bufW : bufH
        let targetAspect = Double(dashW) / Double(dashH)
        let oriAspect = Double(oriW) / Double(oriH)

        let oriCropX: Int
        let oriCropY: Int
        let oriCropW: Int
        let oriCropH: Int
        let dstOriX: Int
        let dstOriY: Int
        let dstOriW: Int
        let dstOriH: Int

        switch layout {
        case .fill, .portraitBand:
            // Crop cleanly to the dash's exact aspect ratio (2:1 for MT-07, 480:234 for XMAX).
            if oriAspect > targetAspect {
                // Wider than dash (e.g. landscape iPhone 16 Pro 2.17:1 -> trim left/right safe insets).
                oriCropH = oriH & ~1
                oriCropW = min(oriW & ~1, max(2, Int((Double(oriCropH) * targetAspect).rounded()) & ~1))
                oriCropX = ((oriW - oriCropW) / 2) & ~1
                oriCropY = ((oriH - oriCropH) / 2) & ~1
            } else {
                // Taller than dash (e.g. portrait phone -> centered 2:1 band slightly above center for map UI).
                oriCropW = oriW & ~1
                oriCropH = min(oriH & ~1, max(2, Int((Double(oriCropW) / targetAspect).rounded()) & ~1))
                oriCropX = ((oriW - oriCropW) / 2) & ~1
                let anchor = 0.45
                oriCropY = min(oriH - oriCropH, max(0, Int((Double(oriH - oriCropH) * anchor).rounded()) & ~1))
            }
            dstOriX = 0
            dstOriY = 0
            dstOriW = dashW
            dstOriH = dashH

        case .fitMCU:
            // Fit full screen inside dash, snapping vertical letterbox to a 16-row MCU boundary
            // so the black bar never splits macroblocks (-7% JPEG bytes vs centered fractional bars).
            oriCropX = 0
            oriCropY = 0
            oriCropW = oriW & ~1
            oriCropH = oriH & ~1
            let scale = min(Double(dashW) / Double(oriW), Double(dashH) / Double(oriH))
            let fitW = min(dashW, max(2, Int((Double(oriW) * scale).rounded()) & ~1))
            var fitH = min(dashH, max(2, Int((Double(oriH) * scale).rounded()) & ~1))
            if fitW == dashW && fitH < dashH {
                // Snap height to nearest 16px MCU boundary (e.g. 220.8 -> 224) and pin to y=0.
                let snapped = min(dashH, max(16, ((fitH + 8) / 16) * 16))
                fitH = snapped
                dstOriX = 0
                dstOriY = 0
            } else {
                dstOriX = ((dashW - fitW) / 2) & ~1
                dstOriY = ((dashH - fitH) / 2) & ~1
            }
            dstOriW = fitW
            dstOriH = fitH
        }

        // Map oriented crop rect back into top-left buffer coordinates (guaranteed even for 4:2:0).
        let bufCropX: Int
        let bufCropY: Int
        let bufCropW: Int
        let bufCropH: Int
        switch rotConst {
        case UInt8(kRotate90DegreesClockwise): // .right: ox = bufH - 1 - by, oy = bx
            bufCropX = oriCropY & ~1
            bufCropW = min(bufW - bufCropX, oriCropH) & ~1
            bufCropY = max(0, (bufH - (oriCropX + oriCropW))) & ~1
            bufCropH = min(bufH - bufCropY, oriCropW) & ~1
        case UInt8(kRotate90DegreesCounterClockwise): // .left: ox = by, oy = bufW - 1 - bx
            bufCropX = max(0, (bufW - (oriCropY + oriCropH))) & ~1
            bufCropW = min(bufW - bufCropX, oriCropH) & ~1
            bufCropY = oriCropX & ~1
            bufCropH = min(bufH - bufCropY, oriCropW) & ~1
        case UInt8(kRotate180DegreesClockwise): // .down
            bufCropX = max(0, (bufW - (oriCropX + oriCropW))) & ~1
            bufCropW = min(bufW - bufCropX, oriCropW) & ~1
            bufCropY = max(0, (bufH - (oriCropY + oriCropH))) & ~1
            bufCropH = min(bufH - bufCropY, oriCropH) & ~1
        default: // .up
            bufCropX = oriCropX & ~1
            bufCropW = min(bufW - bufCropX, oriCropW) & ~1
            bufCropY = oriCropY & ~1
            bufCropH = min(bufH - bufCropY, oriCropH) & ~1
        }

        let preRotW = (sideways ? dstOriH : dstOriW) & ~1
        let preRotH = (sideways ? dstOriW : dstOriH) & ~1

        return Geometry(
            bufCropX: bufCropX,
            bufCropY: bufCropY,
            bufCropW: max(2, bufCropW),
            bufCropH: max(2, bufCropH),
            dstOriX: dstOriX,
            dstOriY: dstOriY,
            dstOriW: dstOriW,
            dstOriH: dstOriH,
            preRotW: max(2, preRotW),
            preRotH: max(2, preRotH),
            rotationConstant: rotConst,
            sideways: sideways
        )
    }

    /// Downscale `pb` into `frame` (YUV420 fast path) or return BGRA fallback.
    /// Does NOT retain `pb` after returning.
    public func downscale(
        _ pb: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        layout: ScaleLayout,
        into frame: Frame420
    ) -> DownscaledFrame? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        if fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
            let isVideoRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let isBT709 = Self.isBT709Matrix(pb)
            if downscaleBiPlanar420(pb, orientation: orientation, layout: layout,
                                    isVideoRange: isVideoRange, isBT709: isBT709, into: frame) {
                return .yuv420(frame)
            }
        }
        return downscaleCoreImageFallback(pb, orientation: orientation, layout: layout,
                                          dashW: frame.width, dashH: frame.height)
    }

    private static func isBT709Matrix(_ pb: CVPixelBuffer) -> Bool {
        if let dict = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any],
           let raw = dict[kCVImageBufferYCbCrMatrixKey as String] {
            let str = raw as! CFString
            return CFStringCompare(str, kCVImageBufferYCbCrMatrix_ITU_R_709_2, []) == .compareEqualTo
        }
        // ReplayKit HD buffers default to BT.709 when unspecified.
        return CVPixelBufferGetHeight(pb) >= 720
    }

    private func ensureTempBuffer(bytes: Int) {
        if tempBuf.count < bytes {
            tempBuf = [UInt8](repeating: 0, count: bytes)
        }
    }

    private func downscaleBiPlanar420(
        _ pb: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        layout: ScaleLayout,
        isVideoRange: Bool,
        isBT709: Bool,
        into frame: Frame420
    ) -> Bool {
        guard CVPixelBufferGetPlaneCount(pb) >= 2 else { return false }
        let lockErr = CVPixelBufferLockBaseAddress(pb, .readOnly)
        guard lockErr == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return false }

        let bufW = CVPixelBufferGetWidthOfPlane(pb, 0)
        let bufH = CVPixelBufferGetHeightOfPlane(pb, 0)
        let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let cRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)

        let g = Self.computeGeometry(
            bufW: bufW, bufH: bufH, orientation: orientation,
            dashW: frame.width, dashH: frame.height, layout: layout
        )

        let flags: vImage_Flags = highQualityResampling ? vImage_Flags(kvImageHighQualityResampling) : vImage_Flags(kvImageNoFlags)
        let preYBytes = g.preRotW * g.preRotH
        let preCW = g.preRotW / 2
        let preCH = g.preRotH / 2
        let preCbCrBytes = preCW * 2 * preCH
        let preCBytes = preCW * preCH

        if preRotY.count < preYBytes { preRotY = [UInt8](repeating: 0, count: preYBytes) }
        if preRotCbCr.count < preCbCrBytes { preRotCbCr = [UInt8](repeating: 0, count: preCbCrBytes) }
        if preRotCb.count < preCBytes { preRotCb = [UInt8](repeating: 0, count: preCBytes) }
        if preRotCr.count < preCBytes { preRotCr = [UInt8](repeating: 0, count: preCBytes) }

        let needsClear = (g.dstOriW < frame.width || g.dstOriH < frame.height)
        if needsClear { frame.clearBlack() }

        // 1. Scale Y plane from cropped source ROI into preRotY (or directly into frame.y if unrotated full-frame).
        var srcY = vImage_Buffer(
            data: yBase.advanced(by: g.bufCropY * yRowBytes + g.bufCropX),
            height: vImagePixelCount(g.bufCropH),
            width: vImagePixelCount(g.bufCropW),
            rowBytes: yRowBytes
        )
        let directY = (g.rotationConstant == UInt8(kRotate0DegreesClockwise))
        var errY: vImage_Error = kvImageNoError
        if directY {
            frame.y.withUnsafeMutableBytes { dstRaw in
                let dstPtr = dstRaw.baseAddress!.advanced(by: g.dstOriY * frame.paddedWidth + g.dstOriX)
                var dstY = vImage_Buffer(
                    data: dstPtr,
                    height: vImagePixelCount(g.dstOriH),
                    width: vImagePixelCount(g.dstOriW),
                    rowBytes: frame.paddedWidth
                )
                let needed = vImageScale_Planar8(&srcY, &dstY, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
                if needed > 0 { ensureTempBuffer(bytes: needed) }
                errY = tempBuf.withUnsafeMutableBytes { tmp in
                    vImageScale_Planar8(&srcY, &dstY, tmp.baseAddress, flags)
                }
            }
        } else {
            preRotY.withUnsafeMutableBytes { preRaw in
                var preY = vImage_Buffer(
                    data: preRaw.baseAddress!,
                    height: vImagePixelCount(g.preRotH),
                    width: vImagePixelCount(g.preRotW),
                    rowBytes: g.preRotW
                )
                let needed = vImageScale_Planar8(&srcY, &preY, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
                if needed > 0 { ensureTempBuffer(bytes: needed) }
                errY = tempBuf.withUnsafeMutableBytes { tmp in
                    vImageScale_Planar8(&srcY, &preY, tmp.baseAddress, flags)
                }
            }
        }
        guard errY == kvImageNoError else { return false }

        // 2. Scale interleaved CbCr plane.
        var srcC = vImage_Buffer(
            data: cBase.advanced(by: (g.bufCropY / 2) * cRowBytes + g.bufCropX),
            height: vImagePixelCount(g.bufCropH / 2),
            width: vImagePixelCount(g.bufCropW / 2),
            rowBytes: cRowBytes
        )
        var errC: vImage_Error = kvImageNoError
        preRotCbCr.withUnsafeMutableBytes { preRaw in
            var preC = vImage_Buffer(
                data: preRaw.baseAddress!,
                height: vImagePixelCount(preCH),
                width: vImagePixelCount(preCW),
                rowBytes: preCW * 2
            )
            let needed = vImageScale_CbCr8(&srcC, &preC, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
            if needed > 0 { ensureTempBuffer(bytes: needed) }
            errC = tempBuf.withUnsafeMutableBytes { tmp in
                vImageScale_CbCr8(&srcC, &preC, tmp.baseAddress, flags)
            }
        }
        guard errC == kvImageNoError else { return false }

        // 3. Deinterleave tiny scaled CbCr into preRotCb / preRotCr (or directly into frame.cb/cr if unrotated).
        let dstCX = g.dstOriX / 2
        let dstCY = g.dstOriY / 2
        let dstCW = g.dstOriW / 2
        let dstCH = g.dstOriH / 2

        if directY {
            preRotCbCr.withUnsafeBufferPointer { srcBuf in
                frame.cb.withUnsafeMutableBufferPointer { cbBuf in
                    frame.cr.withUnsafeMutableBufferPointer { crBuf in
                        let s = srcBuf.baseAddress!
                        let b = cbBuf.baseAddress!
                        let r = crBuf.baseAddress!
                        for row in 0..<dstCH {
                            let sOff = row * preCW * 2
                            let dOff = (dstCY + row) * frame.chromaWidth + dstCX
                            for col in 0..<dstCW {
                                b[dOff + col] = s[sOff + col * 2]
                                r[dOff + col] = s[sOff + col * 2 + 1]
                            }
                        }
                    }
                }
            }
        } else {
            preRotCbCr.withUnsafeBufferPointer { srcBuf in
                preRotCb.withUnsafeMutableBufferPointer { cbBuf in
                    preRotCr.withUnsafeMutableBufferPointer { crBuf in
                        let s = srcBuf.baseAddress!
                        let b = cbBuf.baseAddress!
                        let r = crBuf.baseAddress!
                        for i in 0..<preCBytes {
                            b[i] = s[i * 2]
                            r[i] = s[i * 2 + 1]
                        }
                    }
                }
            }

            // 4. Rotate tiny Y (115 KB), Cb (28 KB), Cr (28 KB) planes into frame.
            var rErrY: vImage_Error = kvImageNoError
            var rErrB: vImage_Error = kvImageNoError
            var rErrR: vImage_Error = kvImageNoError

            preRotY.withUnsafeMutableBytes { sRaw in
                frame.y.withUnsafeMutableBytes { dRaw in
                    var src = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(g.preRotH), width: vImagePixelCount(g.preRotW), rowBytes: g.preRotW)
                    var dst = vImage_Buffer(data: dRaw.baseAddress!.advanced(by: g.dstOriY * frame.paddedWidth + g.dstOriX), height: vImagePixelCount(g.dstOriH), width: vImagePixelCount(g.dstOriW), rowBytes: frame.paddedWidth)
                    rErrY = vImageRotate90_Planar8(&src, &dst, g.rotationConstant, 0, vImage_Flags(kvImageNoFlags))
                }
            }
            preRotCb.withUnsafeMutableBytes { sRaw in
                frame.cb.withUnsafeMutableBytes { dRaw in
                    var src = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(preCH), width: vImagePixelCount(preCW), rowBytes: preCW)
                    var dst = vImage_Buffer(data: dRaw.baseAddress!.advanced(by: dstCY * frame.chromaWidth + dstCX), height: vImagePixelCount(dstCH), width: vImagePixelCount(dstCW), rowBytes: frame.chromaWidth)
                    rErrB = vImageRotate90_Planar8(&src, &dst, g.rotationConstant, 128, vImage_Flags(kvImageNoFlags))
                }
            }
            preRotCr.withUnsafeMutableBytes { sRaw in
                frame.cr.withUnsafeMutableBytes { dRaw in
                    var src = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(preCH), width: vImagePixelCount(preCW), rowBytes: preCW)
                    var dst = vImage_Buffer(data: dRaw.baseAddress!.advanced(by: dstCY * frame.chromaWidth + dstCX), height: vImagePixelCount(dstCH), width: vImagePixelCount(dstCW), rowBytes: frame.chromaWidth)
                    rErrR = vImageRotate90_Planar8(&src, &dst, g.rotationConstant, 128, vImage_Flags(kvImageNoFlags))
                }
            }
            guard rErrY == kvImageNoError, rErrB == kvImageNoError, rErrR == kvImageNoError else { return false }
        }

        // 5. Video-range ('420v') -> full-range JFIF expansion on active ROI only.
        if isVideoRange {
            frame.y.withUnsafeMutableBytes { raw in
                var srcBuf = vImage_Buffer(data: raw.baseAddress!.advanced(by: g.dstOriY * frame.paddedWidth + g.dstOriX), height: vImagePixelCount(g.dstOriH), width: vImagePixelCount(g.dstOriW), rowBytes: frame.paddedWidth)
                var dstBuf = srcBuf
                Self.videoToFullY.withUnsafeBufferPointer { lut in
                    _ = vImageTableLookUp_Planar8(&srcBuf, &dstBuf, lut.baseAddress!, vImage_Flags(kvImageNoFlags))
                }
            }
            frame.cb.withUnsafeMutableBytes { raw in
                var srcBuf = vImage_Buffer(data: raw.baseAddress!.advanced(by: dstCY * frame.chromaWidth + dstCX), height: vImagePixelCount(dstCH), width: vImagePixelCount(dstCW), rowBytes: frame.chromaWidth)
                var dstBuf = srcBuf
                Self.videoToFullC.withUnsafeBufferPointer { lut in
                    _ = vImageTableLookUp_Planar8(&srcBuf, &dstBuf, lut.baseAddress!, vImage_Flags(kvImageNoFlags))
                }
            }
            frame.cr.withUnsafeMutableBytes { raw in
                var srcBuf = vImage_Buffer(data: raw.baseAddress!.advanced(by: dstCY * frame.chromaWidth + dstCX), height: vImagePixelCount(dstCH), width: vImagePixelCount(dstCW), rowBytes: frame.chromaWidth)
                var dstBuf = srcBuf
                Self.videoToFullC.withUnsafeBufferPointer { lut in
                    _ = vImageTableLookUp_Planar8(&srcBuf, &dstBuf, lut.baseAddress!, vImage_Flags(kvImageNoFlags))
                }
            }
        }

        // 6. Fast fixed-point BT.709 -> BT.601 conversion on active ROI (JFIF assumes BT.601).
        if isBT709 {
            Self.convertBT709ToBT601(
                frame: frame,
                x0: g.dstOriX, y0: g.dstOriY,
                w: g.dstOriW, h: g.dstOriH
            )
        }

        // 7. Replicate bottom/right edges for non-16-multiple dash heights (e.g. 480x234).
        frame.padEdges()
        return true
    }

    /// Fixed-point (Q10) BT.709 -> BT.601 full-range YCbCr conversion on a tiny 480x240 frame (~60 us).
    /// Y'  = Y  + 0.1016*(Cb-128) + 0.1961*(Cr-128)
    /// Cb' = 128 + 0.9899*(Cb-128) - 0.1107*(Cr-128)
    /// Cr' = 128 - 0.0725*(Cb-128) + 0.9834*(Cr-128)
    private static func convertBT709ToBT601(frame: Frame420, x0: Int, y0: Int, w: Int, h: Int) {
        let cx0 = x0 / 2
        let cy0 = y0 / 2
        let cw = w / 2
        let ch = h / 2
        let yStride = frame.paddedWidth
        let cStride = frame.chromaWidth

        frame.y.withUnsafeMutableBufferPointer { yBuf in
            frame.cb.withUnsafeMutableBufferPointer { cbBuf in
                frame.cr.withUnsafeMutableBufferPointer { crBuf in
                    let yp = yBuf.baseAddress!
                    let bp = cbBuf.baseAddress!
                    let rp = crBuf.baseAddress!
                    for cy in 0..<ch {
                        let cRow = (cy0 + cy) * cStride + cx0
                        let yRow0 = (y0 + cy * 2) * yStride + x0
                        let yRow1 = yRow0 + yStride
                        for cx in 0..<cw {
                            let cb = Int(bp[cRow + cx]) - 128
                            let cr = Int(rp[cRow + cx]) - 128
                            let dy = (104 * cb + 201 * cr + 512) >> 10
                            let ncb = 128 + ((1014 * cb - 113 * cr + 512) >> 10)
                            let ncr = 128 + ((-74 * cb + 1007 * cr + 512) >> 10)
                            bp[cRow + cx] = UInt8(clamping: ncb)
                            rp[cRow + cx] = UInt8(clamping: ncr)

                            let xOff = cx * 2
                            yp[yRow0 + xOff]     = UInt8(clamping: Int(yp[yRow0 + xOff]) + dy)
                            yp[yRow0 + xOff + 1] = UInt8(clamping: Int(yp[yRow0 + xOff + 1]) + dy)
                            yp[yRow1 + xOff]     = UInt8(clamping: Int(yp[yRow1 + xOff]) + dy)
                            yp[yRow1 + xOff + 1] = UInt8(clamping: Int(yp[yRow1 + xOff + 1]) + dy)
                        }
                    }
                }
            }
        }
    }

    private func getOrCreateCIContext() -> CIContext {
        if let existing = lazyCI { return existing }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var opts: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .highQualityDownsample: true,
            .workingColorSpace: srgb,
            .workingFormat: CIFormat.RGBA8,
            .outputColorSpace: srgb,
        ]
        #if os(iOS)
        if #available(iOS 17.0, *) {
            opts[.memoryTarget] = 16 // MB (default is 256 MB vs 50 MB extension limit)
        }
        #endif
        #if canImport(Metal)
        if let dev = MTLCreateSystemDefaultDevice() {
            let ctx = CIContext(mtlDevice: dev, options: opts)
            lazyCI = ctx
            return ctx
        }
        #endif
        let ctx = CIContext(options: opts)
        lazyCI = ctx
        return ctx
    }

    private func downscaleCoreImageFallback(
        _ pb: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        layout: ScaleLayout,
        dashW: Int,
        dashH: Int
    ) -> DownscaledFrame? {
        return autoreleasepool {
            let ci = getOrCreateCIContext()
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            let w = CGFloat(dashW), h = CGFloat(dashH)
            let oriented = CIImage(cvPixelBuffer: pb).oriented(orientation)
            let e = oriented.extent
            guard e.width > 0 && e.height > 0 else { return nil }

            let canvas = CGRect(x: 0, y: 0, width: w, height: h)
            let targetAspect = w / h
            let srcAspect = e.width / e.height
            let composited: CIImage

            switch layout {
            case .fill, .portraitBand:
                let cropRect: CGRect
                if srcAspect > targetAspect {
                    let cw = e.height * targetAspect
                    cropRect = CGRect(x: e.origin.x + (e.width - cw) / 2, y: e.origin.y, width: cw, height: e.height)
                } else {
                    let ch = e.width / targetAspect
                    // CIImage y=0 is bottom; anchor 0.45 from top = 0.55 from bottom.
                    let cy = e.origin.y + (e.height - ch) * 0.55
                    cropRect = CGRect(x: e.origin.x, y: cy, width: e.width, height: ch)
                }
                let cropped = oriented.cropped(to: cropRect)
                let sx = w / cropRect.width
                let sy = h / cropRect.height
                let t = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
                    .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                composited = cropped.transformed(by: t, highQualityDownsample: true).cropped(to: canvas)

            case .fitMCU:
                let scale = min(w / e.width, h / e.height)
                let scaled = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
                let se = scaled.extent
                let tx = (w - se.width) / 2 - se.origin.x
                let ty = (h - se.height) / 2 - se.origin.y
                let centered = scaled.transformed(by: CGAffineTransform(translationX: tx, y: ty))
                composited = centered.composited(over: CIImage(color: .black).cropped(to: canvas)).cropped(to: canvas)
            }

            let stride = dashW * 4
            let total = stride * dashH
            if bgraScratch.count != total { bgraScratch = [UInt8](repeating: 0, count: total) }
            // CoreImage renders toBitmap bottom-up; flip explicitly to top-down (y' = h - y) for JPEG scanlines.
            let topDown = composited.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
            bgraScratch.withUnsafeMutableBytes { raw in
                ci.render(topDown, toBitmap: raw.baseAddress!, rowBytes: stride, bounds: canvas, format: .BGRA8, colorSpace: srgb)
            }
            return .bgra(data: bgraScratch, width: dashW, height: dashH, stride: stride)
        }
    }
}

import Foundation
import Accelerate
import CoreGraphics
import CoreImage
import CoreText
import CoreVideo
import ImageIO
import PillionCore

// MARK: - Synthetic 2622x1206 iPhone 16 Pro Navigation Frame Generator (Day & Night)

struct NavFixture {
    let name: String
    let pixelBuffer: CVPixelBuffer
    let refFillY: [Float]     // Ideal area-average reference (480x240, fill 2:1)
    let textMask: [Bool]      // Pixels containing road labels & turn arrows
}

func makeSyntheticNavFixture(name: String, night: Bool) -> NavFixture {
    let w = 2622, h = 1206
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    var bgra = [UInt8](repeating: 255, count: w * h * 4)
    var maskBytes = [UInt8](repeating: 0, count: w * h)

    bgra.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo
        ) else { fatalError("CGContext failed") }

        // Background map surface
        ctx.setFillColor(night
            ? CGColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1)
            : CGColor(red: 0.94, green: 0.94, blue: 0.91, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Parks & water polygons
        ctx.setFillColor(night
            ? CGColor(red: 0.11, green: 0.18, blue: 0.14, alpha: 1)
            : CGColor(red: 0.80, green: 0.91, blue: 0.78, alpha: 1))
        ctx.fill(CGRect(x: 150, y: 120, width: 520, height: 340))
        ctx.fill(CGRect(x: 1750, y: 650, width: 640, height: 420))

        // City road grid (secondary + arterial + highways)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for i in stride(from: 60, to: w, by: 160) {
            ctx.setStrokeColor(night
                ? CGColor(red: 0.22, green: 0.25, blue: 0.33, alpha: 1)
                : CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1))
            ctx.setLineWidth(i % 320 == 60 ? 22 : 12)
            ctx.move(to: CGPoint(x: i, y: 0))
            ctx.addLine(to: CGPoint(x: i + 180, y: h))
            ctx.strokePath()
        }
        for j in stride(from: 80, to: h, by: 140) {
            ctx.setStrokeColor(night
                ? CGColor(red: 0.28, green: 0.31, blue: 0.39, alpha: 1)
                : CGColor(red: 0.99, green: 0.87, blue: 0.45, alpha: 1))
            ctx.setLineWidth(j % 280 == 80 ? 28 : 14)
            ctx.move(to: CGPoint(x: 0, y: j))
            ctx.addLine(to: CGPoint(x: w, y: j - 90))
            ctx.strokePath()
        }

        // Active blue navigation route polyline
        ctx.setStrokeColor(CGColor(red: 0.16, green: 0.48, blue: 0.98, alpha: 1))
        ctx.setLineWidth(44)
        ctx.move(to: CGPoint(x: 420, y: 80))
        ctx.addLine(to: CGPoint(x: 1120, y: 480))
        ctx.addLine(to: CGPoint(x: 1680, y: 740))
        ctx.addLine(to: CGPoint(x: 2220, y: 1100))
        ctx.strokePath()

        // Green top-left turn guidance banner (Waze / Google Maps style)
        let bannerRect = CGRect(x: 140, y: h - 380, width: 1020, height: 310)
        let bannerPath = CGPath(roundedRect: bannerRect, cornerWidth: 36, cornerHeight: 36, transform: nil)
        ctx.setFillColor(CGColor(red: 0.06, green: 0.48, blue: 0.25, alpha: 1))
        ctx.addPath(bannerPath)
        ctx.fillPath()

        // Turn arrow inside banner
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(32)
        ctx.move(to: CGPoint(x: 280, y: h - 310))
        ctx.addLine(to: CGPoint(x: 280, y: h - 180))
        ctx.addLine(to: CGPoint(x: 210, y: h - 180))
        ctx.strokePath()

        // Speed badge bottom-left
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 150, y: 120, width: 190, height: 190))
        ctx.setStrokeColor(CGColor(red: 0.85, green: 0.12, blue: 0.12, alpha: 1))
        ctx.setLineWidth(20)
        ctx.strokeEllipse(in: CGRect(x: 160, y: 130, width: 170, height: 170))

        // Draw crisp street labels & turn instructions + record their mask
        func drawText(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor) {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
            let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!)
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
            let bounds = CTLineGetImageBounds(line, ctx).insetBy(dx: -16, dy: -16)
            let minX = max(0, Int(bounds.minX)), maxX = min(w - 1, Int(bounds.maxX))
            let minY = max(0, h - 1 - Int(bounds.maxY)), maxY = min(h - 1, h - 1 - Int(bounds.minY))
            if minX <= maxX && minY <= maxY {
                for r in minY...maxY {
                    for c in minX...maxX { maskBytes[r * w + c] = 255 }
                }
            }
        }

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let labelColor = night ? CGColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1) : CGColor(red: 0.15, green: 0.15, blue: 0.17, alpha: 1)
        drawText("300 m", x: 370, y: CGFloat(h - 195), size: 96, color: white)
        drawText("Carrer de Mallorca", x: 370, y: CGFloat(h - 275), size: 58, color: white)
        drawText("then Passeig de Gracia", x: 370, y: CGFloat(h - 338), size: 42, color: white)
        drawText("80", x: 196, y: 185, size: 84, color: CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        drawText("Av. Diagonal", x: 1350, y: 780, size: 44, color: labelColor)
        drawText("Gran Via", x: 1620, y: 420, size: 44, color: labelColor)
        drawText("Ronda Litoral", x: 1850, y: 210, size: 42, color: labelColor)
        drawText("14 min  ·  9.4 km", x: 1120, y: 100, size: 52, color: labelColor)
    }

    // Convert BGRA -> IOSurface-backed 420f CVPixelBuffer (matching ReplayKit format).
    var pbOpt: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
    CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs as CFDictionary, &pbOpt)
    let pb = pbOpt!
    CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVPixelBufferLockBaseAddress(pb, [])
    let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)

    // BT.709 full-range RGB -> YCbCr 4:2:0
    for r in 0..<h {
        let sRow = r * w * 4
        let yRow = r * yStride
        for c in 0..<w {
            let b = Double(bgra[sRow + c * 4])
            let g = Double(bgra[sRow + c * 4 + 1])
            let rv = Double(bgra[sRow + c * 4 + 2])
            let y = 0.2126 * rv + 0.7152 * g + 0.0722 * b
            yBase[yRow + c] = UInt8(clamping: Int(y.rounded()))
        }
    }
    for r in stride(from: 0, to: h, by: 2) {
        let cRow = (r / 2) * cStride
        for c in stride(from: 0, to: w, by: 2) {
            var rv = 0.0, g = 0.0, b = 0.0
            for dr in 0..<2 {
                let sRow = (r + dr) * w * 4
                for dc in 0..<2 {
                    b += Double(bgra[sRow + (c + dc) * 4])
                    g += Double(bgra[sRow + (c + dc) * 4 + 1])
                    rv += Double(bgra[sRow + (c + dc) * 4 + 2])
                }
            }
            rv *= 0.25; g *= 0.25; b *= 0.25
            let cb = 128.0 - 0.1146 * rv - 0.3854 * g + 0.5 * b
            let cr = 128.0 + 0.5 * rv - 0.4542 * g - 0.0458 * b
            cBase[cRow + c] = UInt8(clamping: Int(cb.rounded()))
            cBase[cRow + c + 1] = UInt8(clamping: Int(cr.rounded()))
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])

    // Build ideal 480x240 fill-crop BT.601 luma reference & downscaled text mask.
    let cropW = 2412, cropH = 1206, cropX = (w - cropW) / 2
    var refY = [Float](repeating: 0, count: 480 * 240)
    var textMask = [Bool](repeating: false, count: 480 * 240)
    for dy in 0..<240 {
        let sy0 = dy * cropH / 240
        let sy1 = max(sy0 + 1, (dy + 1) * cropH / 240)
        for dx in 0..<480 {
            let sx0 = cropX + dx * cropW / 480
            let sx1 = max(sx0 + 1, cropX + (dx + 1) * cropW / 480)
            var sumY = 0.0
            var cnt = 0.0
            var hitText = false
            for sy in sy0..<sy1 {
                let sRow = sy * w * 4
                for sx in sx0..<sx1 {
                    let b = Double(bgra[sRow + sx * 4])
                    let g = Double(bgra[sRow + sx * 4 + 1])
                    let rv = Double(bgra[sRow + sx * 4 + 2])
                    sumY += 0.299 * rv + 0.587 * g + 0.114 * b
                    cnt += 1
                    if maskBytes[sy * w + sx] > 0 { hitText = true }
                }
            }
            refY[dy * 480 + dx] = Float(sumY / max(cnt, 1))
            textMask[dy * 480 + dx] = hitText
        }
    }

    return NavFixture(name: name, pixelBuffer: pb, refFillY: refY, textMask: textMask)
}

func decodeJpegLuma(_ jpeg: Data, width: Int, height: Int) -> [Float]? {
    guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
          cg.width == width && cg.height == height else { return nil }
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    rgba.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    var y = [Float](repeating: 0, count: width * height)
    for i in 0..<(width * height) {
        let r = Float(rgba[i * 4])
        let g = Float(rgba[i * 4 + 1])
        let b = Float(rgba[i * 4 + 2])
        y[i] = 0.299 * r + 0.587 * g + 0.114 * b
    }
    return y
}

/// Fast local 8x8 window SSIM over all pixels and over `mask` (text & arrow pixels).
func computeSSIM(ref: [Float], test: [Float], width: Int, height: Int, mask: [Bool]) -> (whole: Double, text: Double) {
    let c1: Float = (0.01 * 255) * (0.01 * 255)
    let c2: Float = (0.03 * 255) * (0.03 * 255)
    var wholeSum = 0.0, wholeCnt = 0.0
    var textSum = 0.0, textCnt = 0.0

    for y0 in stride(from: 0, to: height - 7, by: 4) {
        for x0 in stride(from: 0, to: width - 7, by: 4) {
            var mx: Float = 0, my: Float = 0
            var hasText = false
            for dy in 0..<8 {
                let row = (y0 + dy) * width + x0
                for dx in 0..<8 {
                    let idx = row + dx
                    mx += ref[idx]; my += test[idx]
                    if mask[idx] { hasText = true }
                }
            }
            mx /= 64; my /= 64
            var vx: Float = 0, vy: Float = 0, vxy: Float = 0
            for dy in 0..<8 {
                let row = (y0 + dy) * width + x0
                for dx in 0..<8 {
                    let dxv = ref[row + dx] - mx
                    let dyv = test[row + dx] - my
                    vx += dxv * dxv; vy += dyv * dyv; vxy += dxv * dyv
                }
            }
            vx /= 63; vy /= 63; vxy /= 63
            let ssim = Double(((2 * mx * my + c1) * (2 * vxy + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2)))
            wholeSum += ssim; wholeCnt += 1
            if hasText { textSum += ssim; textCnt += 1 }
        }
    }
    return (wholeSum / max(wholeCnt, 1), textSum / max(textCnt, 1))
}

func legacyEncode(_ pb: CVPixelBuffer, ci: CIContext, quality: Double) -> Data? {
    autoreleasepool {
        let w: CGFloat = 480, h: CGFloat = 240
        let img = CIImage(cvPixelBuffer: pb)
        let e = img.extent
        let scale = min(w / e.width, h / e.height)
        let s = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let se = s.extent
        let tx = (w - se.width) / 2 - se.origin.x
        let ty = (h - se.height) / 2 - se.origin.y
        let centered = s.transformed(by: CGAffineTransform(translationX: tx, y: ty))
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        let cropped = centered.composited(over: CIImage(color: .black).cropped(to: canvas)).cropped(to: canvas)
        let opts: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality,
        ]
        return ci.jpegRepresentation(of: cropped, colorSpace: CGColorSpaceCreateDeviceRGB(), options: opts)
    }
}

// MARK: - Main benchmark runner

let args = CommandLine.arguments
let checkMode = args.contains("--check")
let outDir = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
let iterations = args.firstIndex(of: "--iterations").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 80

let fixtures = [
    makeSyntheticNavFixture(name: "Day Map (2622x1206)", night: false),
    makeSyntheticNavFixture(name: "Night Map (2622x1206)", night: true),
]

// Explicit highQualityDownsample: false to faithfully reproduce iOS's legacy single-pass bilinear bug on macOS.
let legacyCI = CIContext(options: [.cacheIntermediates: false, .highQualityDownsample: false])
let downscalerHQ = FrameDownscaler(highQualityResampling: true)
let downscalerL3 = FrameDownscaler(highQualityResampling: false)
let encoder = CompactJPEGEncoder()
let frame = Frame420(width: 480, height: 240)

var md = "## Pillion iOS Pipeline Benchmark (`macos-15-intel` Release)\n\n"
md += "| Scene | Pipeline | Median ms | JPEG Bytes | Stripped Δ | Text-SSIM | Whole SSIM | Est. FPS @ 55 KB/s | Est. FPS @ 100 KB/s | CCU Audit |\n"
md += "|---|---|---:|---:|---:|---:|---:|---:|---:|---|\n"

var checkFailures = [String]()

for fx in fixtures {
    struct Entry {
        let label: String
        let run: () -> Data?
        let isFillRef: Bool
        let enforceStrictAudit: Bool
    }

    let entries: [Entry] = [
        Entry(label: "Legacy (Bilinear + ImageIO q40)", run: {
            legacyEncode(fx.pixelBuffer, ci: legacyCI, quality: 0.40)
        }, isFillRef: false, enforceStrictAudit: false),
        Entry(label: "Apple Opt (vImage L5 + Fill + ImageIO q40 + Strip)", run: {
            guard let ds = downscalerHQ.downscale(fx.pixelBuffer, orientation: .up, layout: .fill, into: frame) else { return nil }
            return encoder.encodeAppleImageIO(ds, quality: 0.40)
        }, isFillRef: true, enforceStrictAudit: true),
        Entry(label: "Standard Turbo (vImage L5 + Fill + IJG q40)", run: {
            guard let ds = downscalerHQ.downscale(fx.pixelBuffer, orientation: .up, layout: .fill, into: frame) else { return nil }
            return encoder.encodeStandardTurbo(ds, quality: 40, optimize: false)
        }, isFillRef: true, enforceStrictAudit: true),
        Entry(label: "Compact Turbo L5 Balanced (Flat DQT + Opt DHT, s135)", run: {
            guard let ds = downscalerHQ.downscale(fx.pixelBuffer, orientation: .up, layout: .fill, into: frame) else { return nil }
            return encoder.encodeCompactTurbo(ds, lumaScalePct: 135, mediumChroma: false, optimize: true)
        }, isFillRef: true, enforceStrictAudit: true),
        Entry(label: "Compact Turbo L3 Balanced (Flat DQT + Opt DHT, s135)", run: {
            guard let ds = downscalerL3.downscale(fx.pixelBuffer, orientation: .up, layout: .fill, into: frame) else { return nil }
            return encoder.encodeCompactTurbo(ds, lumaScalePct: 135, mediumChroma: false, optimize: true)
        }, isFillRef: true, enforceStrictAudit: true),
        Entry(label: "Compact Turbo L3 Fast (Flat DQT + Opt DHT, s190)", run: {
            guard let ds = downscalerL3.downscale(fx.pixelBuffer, orientation: .up, layout: .fill, into: frame) else { return nil }
            return encoder.encodeCompactTurbo(ds, lumaScalePct: 190, mediumChroma: false, optimize: true)
        }, isFillRef: true, enforceStrictAudit: true),
    ]

    for entry in entries {
        // Warmup
        for _ in 0..<5 { _ = entry.run() }

        var times = [Double]()
        times.reserveCapacity(iterations)
        var sampleJpg = Data()
        for _ in 0..<iterations {
            let t0 = StreamingController.monotonicNow()
            if let d = entry.run() { sampleJpg = d }
            let t1 = StreamingController.monotonicNow()
            times.append((t1 - t0) * 1000.0)
        }
        times.sort()
        let medianMs = times[times.count / 2]
        let stripped = JPEGAudit.strip(sampleJpg) ?? sampleJpg
        let metaDelta = sampleJpg.count - stripped.count
        let problems = JPEGAudit.validate(sampleJpg, width: 480, height: 240)
        if entry.enforceStrictAudit && !problems.isEmpty {
            checkFailures.append("\(fx.name) / \(entry.label): \(problems.joined(separator: ", "))")
        }

        let ssimStr: (String, String)
        if entry.isFillRef, let decY = decodeJpegLuma(sampleJpg, width: 480, height: 240) {
            let (whole, text) = computeSSIM(ref: fx.refFillY, test: decY, width: 480, height: 240, mask: fx.textMask)
            ssimStr = (String(format: "%.3f", text), String(format: "%.3f", whole))
        } else {
            ssimStr = ("— (fit)", "— (fit)")
        }

        // Realistic 2-in-flight pipelined FPS estimate bounded by link bandwidth and ~45ms CCU decode ceiling.
        let wireBytes = Double(sampleJpg.count + 19)
        let fps55 = min(22.0, 55_000.0 / wireBytes)
        let fps100 = min(22.0, 100_000.0 / wireBytes)
        let auditLabel = problems.isEmpty ? "PASS" : "WARN (\(problems.first!))"

        let msStr = String(format: "%.2f ms", medianMs)
        let fps55Str = String(format: "%.1f fps", fps55)
        let fps100Str = String(format: "%.1f fps", fps100)
        let deltaStr = metaDelta == 0 ? "0 B" : "-\(metaDelta) B"
        md += "| \(fx.name) | \(entry.label) | \(msStr) | \(sampleJpg.count) B | \(deltaStr) | \(ssimStr.0) | \(ssimStr.1) | \(fps55Str) | \(fps100Str) | \(auditLabel) |\n"
    }
}

print(md)

if let dir = outDir {
    let url = URL(fileURLWithPath: dir)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try? md.write(to: url.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
}

if checkMode && !checkFailures.isEmpty {
    fputs("BENCHMARK CHECK FAILED:\n\(checkFailures.joined(separator: "\n"))\n", stderr)
    exit(1)
}

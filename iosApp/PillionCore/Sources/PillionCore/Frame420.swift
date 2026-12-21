import Foundation

/// Reusable planar YCbCr 4:2:0 frame buffer sized to the dash panel (480x240 or 480x234),
/// padded vertically to a multiple of 16 rows for zero-copy `libjpeg` raw-data encoding.
public final class Frame420 {
    public let width: Int
    public let height: Int
    public let paddedWidth: Int
    public let paddedHeight: Int
    public let chromaWidth: Int
    public let chromaHeight: Int

    public var y: [UInt8]
    public var cb: [UInt8]
    public var cr: [UInt8]

    public init(width: Int = 480, height: Int = 240) {
        self.width = width
        self.height = height
        self.paddedWidth = ((width + 15) / 16) * 16
        self.paddedHeight = ((height + 15) / 16) * 16
        self.chromaWidth = self.paddedWidth / 2
        self.chromaHeight = self.paddedHeight / 2
        self.y = [UInt8](repeating: 0, count: self.paddedWidth * self.paddedHeight)
        self.cb = [UInt8](repeating: 128, count: self.chromaWidth * self.chromaHeight)
        self.cr = [UInt8](repeating: 128, count: self.chromaWidth * self.chromaHeight)
    }

    /// Clear entire frame to pure black (Y=0, Cb=128, Cr=128).
    public func clearBlack() {
        y.withUnsafeMutableBytes { memset($0.baseAddress!, 0, $0.count) }
        cb.withUnsafeMutableBytes { memset($0.baseAddress!, 128, $0.count) }
        cr.withUnsafeMutableBytes { memset($0.baseAddress!, 128, $0.count) }
    }

    /// Replicate edge rows/columns into MCU padding (e.g. rows 234..239 for 480x234 XMAX/NMAX dash).
    public func padEdges() {
        if height < paddedHeight && height > 0 {
            let lastY = height - 1
            y.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress!
                let src = base + lastY * paddedWidth
                for row in height..<paddedHeight {
                    memcpy(base + row * paddedWidth, src, paddedWidth)
                }
            }
            let validChromaH = (height + 1) / 2
            if validChromaH < chromaHeight && validChromaH > 0 {
                let lastC = validChromaH - 1
                cb.withUnsafeMutableBufferPointer { buf in
                    let base = buf.baseAddress!
                    let src = base + lastC * chromaWidth
                    for row in validChromaH..<chromaHeight {
                        memcpy(base + row * chromaWidth, src, chromaWidth)
                    }
                }
                cr.withUnsafeMutableBufferPointer { buf in
                    let base = buf.baseAddress!
                    let src = base + lastC * chromaWidth
                    for row in validChromaH..<chromaHeight {
                        memcpy(base + row * chromaWidth, src, chromaWidth)
                    }
                }
            }
        }
        if width < paddedWidth && width > 0 {
            for row in 0..<paddedHeight {
                let fill = y[row * paddedWidth + (width - 1)]
                for col in width..<paddedWidth { y[row * paddedWidth + col] = fill }
            }
            let validChromaW = (width + 1) / 2
            if validChromaW < chromaWidth && validChromaW > 0 {
                for row in 0..<chromaHeight {
                    let fb = cb[row * chromaWidth + (validChromaW - 1)]
                    let fr = cr[row * chromaWidth + (validChromaW - 1)]
                    for col in validChromaW..<chromaWidth {
                        cb[row * chromaWidth + col] = fb
                        cr[row * chromaWidth + col] = fr
                    }
                }
            }
        }
    }

    /// Copy pixel planes from another matching Frame420 without reallocating.
    public func copy(from other: Frame420) {
        guard other.paddedWidth == paddedWidth && other.paddedHeight == paddedHeight else { return }
        y.withUnsafeMutableBytes { dst in
            other.y.withUnsafeBytes { src in _ = memcpy(dst.baseAddress!, src.baseAddress!, dst.count) }
        }
        cb.withUnsafeMutableBytes { dst in
            other.cb.withUnsafeBytes { src in _ = memcpy(dst.baseAddress!, src.baseAddress!, dst.count) }
        }
        cr.withUnsafeMutableBytes { dst in
            other.cr.withUnsafeBytes { src in _ = memcpy(dst.baseAddress!, src.baseAddress!, dst.count) }
        }
    }

    /// Fast 16x16 block Sum-of-Absolute-Differences dirty-frame check on the Y plane.
    /// Returns true as soon as any 16x16 block exceeds `blockSADThreshold` (default ~3 luma levels/px),
    /// allowing static or micro-shimmer frames to skip JPEG encoding and Bluetooth transmission.
    public func differs(from previous: Frame420, blockSADThreshold: Int = 16 * 16 * 3) -> Bool {
        guard previous.width == width && previous.height == height else { return true }
        return y.withUnsafeBufferPointer { cur in
            previous.y.withUnsafeBufferPointer { prev in
                guard let a = cur.baseAddress, let b = prev.baseAddress else { return true }
                let stride = paddedWidth
                let blocksY = height / 16
                let blocksX = width / 16
                for by in 0..<blocksY {
                    let rowBase = by * 16
                    for bx in 0..<blocksX {
                        let colBase = bx * 16
                        var sad = 0
                        for r in 0..<16 {
                            let off = (rowBase + r) * stride + colBase
                            // Stride by 2 horizontally for 2x faster check (~15us per frame) while
                            // catching any text, arrow, speed, or map movement reliably.
                            var c = 0
                            while c < 16 {
                                let d0 = Int(a[off + c]) - Int(b[off + c])
                                let d1 = Int(a[off + c + 1]) - Int(b[off + c + 1])
                                sad += (d0 < 0 ? -d0 : d0) + (d1 < 0 ? -d1 : d1)
                                c += 2
                            }
                        }
                        if sad >= blockSADThreshold { return true }
                    }
                }
                return false
            }
        }
    }
}

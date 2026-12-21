import Foundation

/// JPEG bitstream marker stripper and Yamaha/Garmin CCU baseline validator.
/// Guarantees every JPEG emitted onto the NaviLite wire is strict baseline SOF0, 8-bit DQT,
/// 3-component YCbCr 4:2:0, JFIF APP0 only, exact dash dimensions, and cleanly terminated by EOI.
public enum JPEGAudit {
    private static let jfifApp0: [UInt8] = [
        0xFF, 0xE0, 0x00, 0x10,
        0x4A, 0x46, 0x49, 0x46, 0x00, // "JFIF\0"
        0x01, 0x01,                   // v1.01
        0x00,                         // aspect ratio units
        0x00, 0x01, 0x00, 0x01,       // 1:1
        0x00, 0x00,                   // no thumbnail
    ]

    /// Strip all non-essential metadata segments (APP1 Exif/XMP, APP2 ICC/MPF, APP13/14, COM).
    /// Ensures a canonical 18-byte JFIF APP0 follows SOI.
    public static func strip(_ data: Data) -> Data? {
        return data.withUnsafeBytes { raw -> Data? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

            var out = Data(capacity: count)
            out.append(0xFF)
            out.append(0xD8)
            var wroteJFIF = false
            var i = 2

            while i + 2 <= count {
                guard bytes[i] == 0xFF else { return nil }
                var j = i + 1
                while j < count && bytes[j] == 0xFF { j += 1 }
                guard j < count else { return nil }
                let marker = bytes[j]
                i = j - 1

                if marker == 0xD9 {
                    out.append(0xFF)
                    out.append(0xD9)
                    return out
                }
                if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
                    i += 2
                    continue
                }
                guard i + 4 <= count else { return nil }
                let segLen = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
                guard segLen >= 2, i + 2 + segLen <= count else { return nil }

                if marker == 0xDA {
                    if !wroteJFIF {
                        // Insert canonical JFIF right after SOI if the encoder omitted it.
                        out.insert(contentsOf: jfifApp0, at: 2)
                        wroteJFIF = true
                    }
                    // Copy SOS + entropy-coded scan + EOI verbatim (trimming any trailing bytes past EOI).
                    var end = count
                    if end >= 2 && !(bytes[end - 2] == 0xFF && bytes[end - 1] == 0xD9) {
                        // Search backwards for EOI if encoder padded trailing bytes.
                        var k = end - 2
                        while k > i + 2 + segLen {
                            if bytes[k] == 0xFF && bytes[k + 1] == 0xD9 {
                                end = k + 2
                                break
                            }
                            k -= 1
                        }
                    }
                    out.append(contentsOf: bytes[i..<end])
                    return out
                }

                let isJFIF = marker == 0xE0
                    && segLen >= 16
                    && bytes[i + 4] == 0x4A
                    && bytes[i + 5] == 0x46
                    && bytes[i + 6] == 0x49
                    && bytes[i + 7] == 0x46
                    && bytes[i + 8] == 0x00

                if isJFIF && !wroteJFIF {
                    out.append(contentsOf: bytes[i..<(i + 2 + segLen)])
                    wroteJFIF = true
                } else if marker == 0xDB || marker == 0xC0 || marker == 0xC4 || marker == 0xDD {
                    if !wroteJFIF {
                        out.append(contentsOf: jfifApp0)
                        wroteJFIF = true
                    }
                    out.append(contentsOf: bytes[i..<(i + 2 + segLen)])
                }
                i += 2 + segLen
            }
            return nil
        }
    }

    /// Validate that a JPEG conforms to all Garmin/Yamaha CCU baseline requirements.
    /// Returns an empty array if fully valid, otherwise human-readable defect descriptions.
    public static func validate(_ data: Data, width: Int, height: Int) -> [String] {
        return data.withUnsafeBytes { raw -> [String] in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else {
                return ["missing SOI"]
            }

            var problems = [String]()
            var i = 2
            var sawSOF0 = false
            var sawJFIF = false
            var dqtCount = 0

            while i + 2 <= count {
                guard bytes[i] == 0xFF else {
                    problems.append("desync at offset \(i)")
                    return problems
                }
                var j = i + 1
                while j < count && bytes[j] == 0xFF { j += 1 }
                guard j < count else { break }
                let marker = bytes[j]
                i = j - 1

                if marker == 0xD9 {
                    problems.append("EOI before SOS")
                    return problems
                }
                guard i + 4 <= count else { break }
                let segLen = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
                guard segLen >= 2, i + 2 + segLen <= count else {
                    problems.append(String(format: "truncated marker %02X", marker))
                    return problems
                }

                switch marker {
                case 0xE0:
                    if segLen >= 7
                        && bytes[i + 4] == 0x4A && bytes[i + 5] == 0x46
                        && bytes[i + 6] == 0x49 && bytes[i + 7] == 0x46 && bytes[i + 8] == 0x00 {
                        sawJFIF = true
                    } else {
                        problems.append("non-JFIF APP0 (\(segLen + 2)B)")
                    }
                case 0xE1...0xEF, 0xFE:
                    problems.append(String(format: "unexpected metadata %02X (%dB)", marker, segLen + 2))
                case 0xC0:
                    sawSOF0 = true
                    if segLen < 17 {
                        problems.append("short SOF0")
                    } else {
                        let prec = bytes[i + 4]
                        let h = (Int(bytes[i + 5]) << 8) | Int(bytes[i + 6])
                        let w = (Int(bytes[i + 7]) << 8) | Int(bytes[i + 8])
                        let nf = bytes[i + 9]
                        if prec != 8 { problems.append("precision \(prec) != 8") }
                        if w != width || h != height { problems.append("dims \(w)x\(h) != \(width)x\(height)") }
                        if nf != 3 {
                            problems.append("components \(nf) != 3")
                        } else {
                            let s0 = bytes[i + 11]
                            let s1 = bytes[i + 14]
                            let s2 = bytes[i + 17]
                            if s0 != 0x22 || s1 != 0x11 || s2 != 0x11 {
                                problems.append(String(format: "sampling %02X/%02X/%02X != 4:2:0", s0, s1, s2))
                            }
                        }
                    }
                case 0xC1...0xCF where marker != 0xC4:
                    problems.append(String(format: "forbidden SOF/DAC %02X", marker))
                case 0xDB:
                    var k = i + 4
                    let segEnd = i + 2 + segLen
                    while k < segEnd {
                        let pq = bytes[k] >> 4
                        let tq = bytes[k] & 0x0F
                        if pq != 0 { problems.append("16-bit DQT") }
                        if tq > 1 { problems.append("DQT id \(tq) > 1") }
                        dqtCount += 1
                        k += (pq == 0 ? 65 : 129)
                    }
                case 0xDA:
                    if !sawSOF0 { problems.append("SOS before SOF0") }
                    if !sawJFIF { problems.append("missing JFIF APP0") }
                    if dqtCount == 0 { problems.append("missing DQT") }
                    if bytes[count - 2] != 0xFF || bytes[count - 1] != 0xD9 {
                        problems.append("missing EOI or trailing bytes")
                    }
                    return problems
                default:
                    break
                }
                i += 2 + segLen
            }
            problems.append("truncated before SOS")
            return problems
        }
    }

    /// Compact segment dump for first-frame diagnostic logging.
    public static func describeSegments(_ data: Data) -> String {
        return data.withUnsafeBytes { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return "invalid(\(count)B)" }
            var parts = ["SOI"]
            var i = 2
            while i + 4 <= count && bytes[i] == 0xFF {
                let m = bytes[i + 1]
                let len = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
                guard len >= 2, i + 2 + len <= count else { parts.append("TRUNC"); break }
                switch m {
                case 0xE0: parts.append("APP0(\(len + 2)B)")
                case 0xE1...0xEF: parts.append(String(format: "APP%d(%dB)", m - 0xE0, len + 2))
                case 0xFE: parts.append("COM(\(len + 2)B)")
                case 0xDB: parts.append("DQT(\(len + 2)B)")
                case 0xC4: parts.append("DHT(\(len + 2)B)")
                case 0xC0:
                    if len >= 7 {
                        let h = (Int(bytes[i + 5]) << 8) | Int(bytes[i + 6])
                        let w = (Int(bytes[i + 7]) << 8) | Int(bytes[i + 8])
                        parts.append("SOF0(\(w)x\(h))")
                    } else {
                        parts.append("SOF0(short)")
                    }
                case 0xDA:
                    parts.append("SOS..EOI")
                    return parts.joined(separator: " ") + " total=\(count)B"
                default:
                    parts.append(String(format: "%02X(%dB)", m, len + 2))
                }
                i += 2 + len
            }
            return parts.joined(separator: " ") + " total=\(count)B"
        }
    }
}

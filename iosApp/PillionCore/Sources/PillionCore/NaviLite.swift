import Foundation
import CoreGraphics

/// A NaviLite frame decoded off the wire.
public struct NaviFrame: Equatable, Sendable {
    public let svc: Int
    public let payload: [UInt8]

    public init(svc: Int, payload: [UInt8]) {
        self.svc = svc
        self.payload = payload
    }
}

/// Canonical Swift NaviLite wire codec matching Kotlin `NaviLiteCodec` and `Crc32Mpeg2` byte-for-byte.
/// Supports zero-copy segmented image framing with streaming CRC-32/MPEG-2.
public enum NaviLite {
    public static let magic: [UInt8] = [0x6e, 0x41, 0x6c, 0x40] // "nAl@"
    public static let headerSize = 12
    public static let crcSize = 4
    public static let framePrefixSize = 16
    public static let maxReasonablePayload = 65_536

    public static let frameTypePhone: UInt8 = 6
    public static let pdtValue: UInt8 = 0
    public static let pdtPointer: UInt8 = 1

    public enum Service {
        public static let image: UInt8 = 0
        public static let road: UInt8 = 3
        public static let navStatus: UInt8 = 2
        public static let home: UInt8 = 10
        public static let office: UInt8 = 11
        public static let appSetting: UInt8 = 12
        public static let gps: UInt8 = 13
        public static let zoom: UInt8 = 14
        public static let speedLimit: UInt8 = 17
        public static let dayNight: UInt8 = 31
        public static let authRequest: UInt8 = 33
        public static let startContentUpdate: UInt8 = 55
        public static let stopContentUpdate: UInt8 = 56
        public static let esnUpdate: UInt8 = 66
        public static let sysInfo: UInt8 = 69
        public static let imageAck: UInt8 = 80
        public static let esnAck: UInt8 = 81
        public static let authAck: UInt8 = 82
        public static let secData: UInt8 = 83
        public static let secDataAck: UInt8 = 84
    }

    public static let crcTable: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i) << 24
            for _ in 0..<8 {
                c = (c & 0x8000_0000) != 0 ? ((c << 1) ^ 0x04C1_1DB7) : (c << 1)
            }
            t[i] = c
        }
        return t
    }()

    @inlinable
    public static func crc32Update(_ crc: UInt32, bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var c = crc
        crcTable.withUnsafeBufferPointer { table in
            for i in 0..<bytes.count {
                let idx = Int(((c >> 24) ^ UInt32(bytes[i])) & 0xff)
                c = (c << 8) ^ table[idx]
            }
        }
        return c
    }

    public static func crc32Update(_ crc: UInt32, data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return crc }
            return crc32Update(crc, bytes: UnsafeBufferPointer(start: base, count: raw.count))
        }
    }

    public static func crc32(_ bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { buf in
            crc32Update(0xFFFF_FFFF, bytes: buf)
        }
    }

    public static func crc32(_ data: Data) -> UInt32 {
        crc32Update(0xFFFF_FFFF, data: data)
    }

    /// Build a full contiguous NaviLite frame (used for small handshake/setup messages).
    public static func frame(_ ft: UInt8, _ svc: UInt8, _ pdt: UInt8, _ payload: [UInt8]) -> Data {
        let size = payload.count
        var out = Data(capacity: framePrefixSize + size)
        let header: [UInt8] = [
            0x6e, 0x41, 0x6c, 0x40, 1, ft, svc,
            UInt8(size & 0xff),
            UInt8((size >> 8) & 0xff),
            UInt8((size >> 16) & 0xff),
            UInt8((size >> 24) & 0xff),
            pdt,
        ]
        var c: UInt32 = 0xFFFF_FFFF
        header.withUnsafeBufferPointer { c = crc32Update(c, bytes: $0) }
        payload.withUnsafeBufferPointer { c = crc32Update(c, bytes: $0) }

        out.append(contentsOf: header)
        out.append(UInt8(c & 0xff))
        out.append(UInt8((c >> 8) & 0xff))
        out.append(UInt8((c >> 16) & 0xff))
        out.append(UInt8((c >> 24) & 0xff))
        out.append(contentsOf: payload)
        return out
    }

    /// Build a zero-copy two-segment IMAGE_FRAME_UPDATE packet:
    /// segment 0 = 12B header + 4B CRC + 3B image meta (19 bytes),
    /// segment 1 = immutable JPEG Data (zero extra JPEG copy!).
    public static func imageFrameSegments(
        imageType: UInt8 = 3,
        seq: UInt16,
        jpeg: Data
    ) -> [Data] {
        let payloadSize = 3 + jpeg.count
        var prefix = [UInt8](repeating: 0, count: 19)
        prefix[0] = 0x6e; prefix[1] = 0x41; prefix[2] = 0x6c; prefix[3] = 0x40
        prefix[4] = 1
        prefix[5] = frameTypePhone
        prefix[6] = Service.image
        prefix[7] = UInt8(payloadSize & 0xff)
        prefix[8] = UInt8((payloadSize >> 8) & 0xff)
        prefix[9] = UInt8((payloadSize >> 16) & 0xff)
        prefix[10] = UInt8((payloadSize >> 24) & 0xff)
        prefix[11] = pdtPointer
        // bytes 12..15 = CRC (filled below)
        prefix[16] = imageType
        prefix[17] = UInt8(seq & 0xff)
        prefix[18] = UInt8((seq >> 8) & 0xff)

        var c: UInt32 = 0xFFFF_FFFF
        prefix.withUnsafeBufferPointer { buf in
            c = crc32Update(c, bytes: UnsafeBufferPointer(start: buf.baseAddress, count: 12))
            c = crc32Update(c, bytes: UnsafeBufferPointer(start: buf.baseAddress! + 16, count: 3))
        }
        c = crc32Update(c, data: jpeg)

        prefix[12] = UInt8(c & 0xff)
        prefix[13] = UInt8((c >> 8) & 0xff)
        prefix[14] = UInt8((c >> 16) & 0xff)
        prefix[15] = UInt8((c >> 24) & 0xff)

        return [Data(prefix), jpeg]
    }

    /// Echo-auth: de-obfuscate the last 4 bytes of SEC_DATA (XOR 0x0A). Returns nil if malformed.
    public static func secDataAckPayload(_ seed: [UInt8]) -> [UInt8]? {
        guard seed.count >= 4 else { return nil }
        let start = seed.count - 4
        return (0..<4).map { seed[start + $0] ^ 0x0a }
    }

    /// Extract ASCII CCU part number from SEC_DATA payload.
    public static func partNumber(_ seed: [UInt8]) -> String {
        guard seed.count > 4 else { return "?" }
        return String(bytes: seed[0..<(seed.count - 4)].map { $0 ^ 0x0a }, encoding: .ascii) ?? "?"
    }

    /// Parse 16-bit little-endian sequence number echoed by IMAGE_ACK (service 80).
    /// Returns nil for short (0- or 1-byte) ACKs so callers can fall back to FIFO single-flight.
    public static func parseImageAckSequence(_ payload: [UInt8]) -> UInt16? {
        guard payload.count >= 2 else { return nil }
        return UInt16(payload[0]) | (UInt16(payload[1]) << 8)
    }

    /// Default 480x240 dash TFT (MT-07 / MT-09 / XSR900 / R9 / Tracer).
    public static let defaultDashSize = CGSize(width: 480, height: 240)

    /// Navigation viewport size per CCU part number (XMAX/NMAX 006-B3952 uses 480x234).
    public static func dashSize(ccuPartNumber: String) -> CGSize {
        ccuPartNumber.hasPrefix("006-B3952") ? CGSize(width: 480, height: 234) : defaultDashSize
    }

    /// Post-auth setup burst expected by Yamaha/Garmin CCU before accepting images.
    public static let setupBurst: [(UInt8, UInt8, [UInt8])] = [
        (Service.navStatus, pdtValue, [0, 0]),
        (Service.dayNight, pdtValue, [1, 0]),
        (Service.home, pdtValue, [0, 0]),
        (Service.office, pdtValue, [0, 0]),
        (Service.gps, pdtValue, [1, 0]),
        (Service.appSetting, pdtValue, [0, 0]),
        (Service.zoom, pdtPointer, hexB("07190600302e32206d69")),
        (Service.road, pdtPointer, []),
        (Service.speedLimit, pdtPointer, hexB("00000000036d7068")),
        (Service.gps, pdtValue, [1, 0]),
        (Service.appSetting, pdtValue, [1, 0]),
    ]

    public static func hexB(_ s: String) -> [UInt8] {
        var r = [UInt8]()
        r.reserveCapacity(s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            r.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return r
    }
}

import Foundation
import Darwin
import PillionCore

#if DEBUG

/// Dev transport: streams NaviLite to the TCP dash emulator (`receiver.py`) over a plain socket.
/// Used in DEBUG builds when no bike ExternalAccessory is connected.
final class TCPConn: DashConn {
    private let host: String
    private let port: UInt16
    private let stateLock = NSLock()
    private var fd: Int32 = -1
    private var inBuf = [UInt8]()
    private var inHead = 0
    var logger: ((String) -> Void)?
    var isClosed: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return fd < 0
    }

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    func connect() throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw err("socket() failed") }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            Darwin.close(s)
            throw err("bad host '\(host)'")
        }
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard r == 0 else {
            Darwin.close(s)
            throw err("connect(\(host):\(port)) failed — emulator running in TCP mode?")
        }
        var one: Int32 = 1
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        stateLock.lock()
        fd = s
        stateLock.unlock()
        logger?("TCP connected to \(host):\(port)")
    }

    func write(_ data: Data) {
        writeSegments([data], onAccepted: nil)
    }

    func writeSegments(_ segments: [Data], onAccepted: ((Double) -> Void)?) {
        stateLock.lock()
        let s = fd
        stateLock.unlock()
        guard s >= 0 else { return }
        for seg in segments where !seg.isEmpty {
            let ok = seg.withUnsafeBytes { raw -> Bool in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
                var off = 0
                while off < seg.count {
                    let n = Darwin.send(s, base + off, seg.count - off, 0)
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
            if !ok { close(); return }
        }
        onAccepted?(StreamingController.monotonicNow())
    }

    func drainOutput(timeout: TimeInterval) {}

    func readFrame(timeout: TimeInterval) throws -> NaviFrame {
        let deadline = StreamingController.monotonicNow() + timeout
        while true {
            try fill(16, deadlineMono: deadline)
            if inBuf[inHead] == 0x6e && inBuf[inHead + 1] == 0x41 && inBuf[inHead + 2] == 0x6c && inBuf[inHead + 3] == 0x40 {
                break
            }
            inHead += 1
            compactInBuf()
        }
        let size = Int(inBuf[inHead + 7])
            | (Int(inBuf[inHead + 8]) << 8)
            | (Int(inBuf[inHead + 9]) << 16)
            | (Int(inBuf[inHead + 10]) << 24)
        guard size >= 0 && size <= NaviLite.maxReasonablePayload else {
            throw err("invalid TCP frame payload size \(size)")
        }
        try fill(16 + size, deadlineMono: deadline)
        let svc = Int(inBuf[inHead + 6])
        let payload = size > 0 ? Array(inBuf[(inHead + 16)..<(inHead + 16 + size)]) : []
        inHead += 16 + size
        compactInBuf()
        return NaviFrame(svc: svc, payload: payload)
    }

    func close() {
        stateLock.lock()
        let s = fd
        fd = -1
        stateLock.unlock()
        if s >= 0 {
            Darwin.shutdown(s, SHUT_RDWR)
            Darwin.close(s)
        }
    }

    private func compactInBuf() {
        if inHead == inBuf.count {
            inBuf.removeAll(keepingCapacity: true)
            inHead = 0
        } else if inHead >= 16_384 {
            inBuf.removeFirst(inHead)
            inHead = 0
        }
    }

    private func fill(_ n: Int, deadlineMono: Double) throws {
        stateLock.lock()
        let s = fd
        stateLock.unlock()
        guard s >= 0 else { throw err("closed") }

        var tmp = [UInt8](repeating: 0, count: 8192)
        while (inBuf.count - inHead) < n {
            let remain = deadlineMono - StreamingController.monotonicNow()
            if remain <= 0 { throw err("read timeout") }
            var tv = timeval(
                tv_sec: Int(remain),
                tv_usec: Int32((remain - floor(remain)) * 1_000_000)
            )
            if tv.tv_sec == 0 && tv.tv_usec < 10_000 { tv.tv_usec = 10_000 }
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let r = tmp.withUnsafeMutableBytes { Darwin.recv(s, $0.baseAddress, $0.count, 0) }
            if r > 0 {
                inBuf.append(contentsOf: tmp[0..<r])
            } else {
                throw err("read timeout / closed")
            }
        }
    }

    private func err(_ s: String) -> NSError {
        NSError(domain: "TCPConn", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
    }
}
#endif

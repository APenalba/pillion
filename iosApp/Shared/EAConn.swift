import Foundation
import ExternalAccessory
import PillionCore

/// The bike transport: streams NaviLite to the real Yamaha/Garmin CCU over an MFi ExternalAccessory
/// (`com.garmin.navilite.data`, iAP2 over Bluetooth Classic).
///
/// Hardened for high-FPS streaming inside the Broadcast Upload Extension:
/// - Dedicated `.userInitiated` I/O thread retained strongly until teardown finishes.
/// - Explicit stream-open barrier in `connect()` (fails fast if EASession refuses to open).
/// - Segmented zero-copy output queue with O(1) cursor + 4 KB packet coalescing (merges the 19-byte
///   NaviLite header with the first JPEG bytes into a single full iAP2 write!), never holding the
///   queue lock during `OutputStream.write()`, bounded per-tick pump so ACKs are never starved,
///   explicit `-1` error handling and zero-write retry backoff.
/// - Per-packet `onAccepted(monotonicTime)` callback fired when the final byte is accepted by the stream.
/// - Loops `while inp.hasBytesAvailable` into a `[UInt8]` cursor buffer (zero `Data` slice index traps!).
/// - Single monotonic deadline for frame headers + generous payload continuation deadline so split
///   frames never drop across 0.5 s reader poll boundaries.
final class EAConn: NSObject, StreamDelegate, DashConn {
    private struct OutPacket {
        let segments: [Data]
        var segIndex: Int = 0
        var byteOffset: Int = 0
        let onAccepted: ((Double) -> Void)?
    }

    private var session: EASession?
    private var input: InputStream?
    private var output: OutputStream?
    private var streamThread: Thread?            // guarded by openCond; strong until deinit
    private var streamRunLoop: CFRunLoop?        // guarded by openCond
    private let ioDone = DispatchSemaphore(value: 0)

    private let openCond = NSCondition()
    private var inOpened = false
    private var outOpened = false
    private var openError: String?

    private let inCond = NSCondition()
    private var closed = false                   // guarded by inCond
    private var tornDown = false                 // guarded by inCond
    private var inBuf = [UInt8]()                // Array always rebases to 0 on removeFirst
    private var inHead = 0

    private let outCond = NSCondition()
    private var outPackets: [OutPacket] = []
    private var outHead = 0
    private var retryScheduled = false
    private var writeScratch = [UInt8](repeating: 0, count: 16_384) // owned solely by ea-io thread

    private let maxPumpBytesPerTick = 16_384     // keeps run loop responsive for inbound ACKs
    private let writeChunkSize = 16_384          // stage whole 4-8 KB NaviLite frame in one write; partial returns handled safely
    var logger: ((String) -> Void)?

    func connect() throws {
        let mgr = EAAccessoryManager.shared()
        let accs = mgr.connectedAccessories
        guard let acc = accs.first(where: { $0.protocolStrings.contains(BroadcastConfig.dashProtocol) }) else {
            throw err("CCU not found (no accessory advertising \(BroadcastConfig.dashProtocol)). Pair the bike + select NAV mode.")
        }
        guard let s = EASession(accessory: acc, forProtocol: BroadcastConfig.dashProtocol) else {
            throw err("could not open the bike session — another app (e.g. StreetCross) may be holding it; force-quit it")
        }
        guard let inp = s.inputStream, let outp = s.outputStream else {
            throw err("EASession created without streams")
        }
        session = s
        input = inp
        output = outp

        let t = Thread { [weak self] in
            guard let self = self else { return }
            self.runIOLoop(inp: inp, outp: outp)
        }
        t.name = "pillion-ea-io"
        t.qualityOfService = .userInitiated
        openCond.lock()
        streamThread = t
        openCond.unlock()
        t.start()

        // Wait for both streams to open (or fail) before returning to handshake.
        openCond.lock()
        let deadline = Date(timeIntervalSinceNow: 4.0)
        while !(inOpened && outOpened) && openError == nil && !isClosed {
            if !openCond.wait(until: deadline) { break }
        }
        let errMsg = openError
        let ready = inOpened && outOpened && !isClosed
        openCond.unlock()

        if !ready {
            close()
            throw err(errMsg ?? "EASession streams failed to open within 4s")
        }
        logger?("EASession opened for \(BroadcastConfig.dashProtocol)")
    }

    private func runIOLoop(inp: InputStream, outp: OutputStream) {
        let rl = CFRunLoopGetCurrent()
        openCond.lock()
        streamRunLoop = rl
        openCond.unlock()

        inp.delegate = self
        outp.delegate = self
        inp.schedule(in: .current, forMode: .default)
        outp.schedule(in: .current, forMode: .default)
        inp.open()
        outp.open()

        while !isClosed {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
        }

        inp.remove(from: .current, forMode: .default)
        outp.remove(from: .current, forMode: .default)
        inp.delegate = nil
        outp.delegate = nil
        inp.close()
        outp.close()

        openCond.lock()
        streamRunLoop = nil
        openCond.unlock()
        ioDone.signal()
    }

    func stream(_ s: Stream, handle e: Stream.Event) {
        switch e {
        case .openCompleted:
            openCond.lock()
            if s === input { inOpened = true }
            if s === output { outOpened = true }
            openCond.broadcast()
            openCond.unlock()
            if s === output { pumpOutput() }

        case .hasBytesAvailable:
            drainInput()

        case .hasSpaceAvailable:
            pumpOutput()

        case .errorOccurred:
            let msg = s.streamError?.localizedDescription ?? "unknown stream error"
            logger?("stream error: \(msg)")
            openCond.lock()
            if openError == nil { openError = msg }
            openCond.broadcast()
            openCond.unlock()
            markClosed()

        case .endEncountered:
            logger?("stream end")
            openCond.lock()
            if openError == nil { openError = "stream ended" }
            openCond.broadcast()
            openCond.unlock()
            markClosed()

        default:
            break
        }
    }

    private func drainInput() {
        guard let inp = input else { return }
        var tmp = [UInt8](repeating: 0, count: 8192)
        var received = [UInt8]()
        while inp.hasBytesAvailable {
            let n = inp.read(&tmp, maxLength: tmp.count)
            if n > 0 {
                received.append(contentsOf: tmp[0..<n])
            } else if n < 0 {
                let msg = inp.streamError?.localizedDescription ?? "read failed"
                logger?("input read error: \(msg)")
                markClosed()
                break
            } else {
                break
            }
        }
        if !received.isEmpty {
            inCond.lock()
            if inHead == inBuf.count {
                inBuf.removeAll(keepingCapacity: true)
                inHead = 0
            }
            inBuf.append(contentsOf: received)
            inCond.broadcast()
            inCond.unlock()
        }
    }

    /// Coalesces up to `writeChunkSize` (16 KB) across adjacent segments of the head packet into
    /// `writeScratch` (merging the 19-byte NaviLite header + entire JPEG into a single write when
    /// `EAOutputStream` accepts it, while advancing cleanly on partial writes) without holding `outCond`.
    @objc private func pumpOutput() {
        guard let out = output, !isClosed else { return }
        var pumped = 0
        var needRetry = false

        while pumped < maxPumpBytesPerTick && out.hasSpaceAvailable && !isClosed {
            let maxCopy = min(writeChunkSize, maxPumpBytesPerTick - pumped)
            var staged = 0

            // Stage bytes from the head packet (possibly spanning header segment + JPEG segment)
            // under outCond, then release the lock BEFORE calling out.write().
            outCond.lock()
            while outHead < outPackets.count && outPackets[outHead].segIndex >= outPackets[outHead].segments.count {
                let cb = outPackets[outHead].onAccepted
                outHead += 1
                compactOutQueueLocked()
                outCond.broadcast()
                outCond.unlock()
                cb?(StreamingController.monotonicNow())
                outCond.lock()
            }
            guard outHead < outPackets.count else {
                compactOutQueueLocked()
                outCond.broadcast()
                outCond.unlock()
                return
            }

            let pkt = outPackets[outHead]
            var sIdx = pkt.segIndex
            var sOff = pkt.byteOffset
            writeScratch.withUnsafeMutableBufferPointer { dstBuf in
                let dst = dstBuf.baseAddress!
                while staged < maxCopy && sIdx < pkt.segments.count {
                    let seg = pkt.segments[sIdx]
                    let avail = seg.count - sOff
                    if avail <= 0 {
                        sIdx += 1
                        sOff = 0
                        continue
                    }
                    let take = min(avail, maxCopy - staged)
                    seg.withUnsafeBytes { raw in
                        if let src = raw.baseAddress {
                            memcpy(dst.advanced(by: staged), src.advanced(by: sOff), take)
                        }
                    }
                    staged += take
                    sOff += take
                    if sOff >= seg.count {
                        sIdx += 1
                        sOff = 0
                    }
                }
            }
            outCond.unlock()

            guard staged > 0 else { continue }

            let written = writeScratch.withUnsafeBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return out.write(base, maxLength: staged)
            }

            if written > 0 {
                pumped += written
                var finishedCb: ((Double) -> Void)? = nil
                outCond.lock()
                if outHead < outPackets.count {
                    var rem = written
                    while rem > 0 && outPackets[outHead].segIndex < outPackets[outHead].segments.count {
                        let segLen = outPackets[outHead].segments[outPackets[outHead].segIndex].count
                        let leftInSeg = segLen - outPackets[outHead].byteOffset
                        if rem >= leftInSeg {
                            rem -= leftInSeg
                            outPackets[outHead].segIndex += 1
                            outPackets[outHead].byteOffset = 0
                        } else {
                            outPackets[outHead].byteOffset += rem
                            rem = 0
                        }
                    }
                    if outPackets[outHead].segIndex >= outPackets[outHead].segments.count {
                        finishedCb = outPackets[outHead].onAccepted
                        outHead += 1
                        compactOutQueueLocked()
                        outCond.broadcast()
                    }
                }
                outCond.unlock()
                if let cb = finishedCb {
                    cb(StreamingController.monotonicNow())
                }
            } else if written < 0 {
                let msg = out.streamError?.localizedDescription ?? "write error"
                logger?("output write error: \(msg)")
                markClosed()
                return
            } else {
                needRetry = true
                break
            }
        }

        outCond.lock()
        let hasMore = outHead < outPackets.count
        let shouldScheduleRetry = needRetry && hasMore && !retryScheduled
        if shouldScheduleRetry { retryScheduled = true }
        outCond.unlock()

        if shouldScheduleRetry {
            perform(#selector(retryPumpAfterZeroWrite), with: nil, afterDelay: 0.005)
        } else if hasMore && out.hasSpaceAvailable && !isClosed {
            openCond.lock()
            let t = streamThread
            openCond.unlock()
            if let t = t {
                perform(#selector(pumpOutput), on: t, with: nil, waitUntilDone: false)
            }
        }
    }

    @objc private func retryPumpAfterZeroWrite() {
        outCond.lock()
        retryScheduled = false
        outCond.unlock()
        pumpOutput()
    }

    private func compactOutQueueLocked() {
        if outHead == outPackets.count {
            outPackets.removeAll(keepingCapacity: true)
            outHead = 0
        } else if outHead >= 16 {
            outPackets.removeFirst(outHead)
            outHead = 0
        }
    }

    var isClosed: Bool {
        inCond.lock()
        defer { inCond.unlock() }
        return closed
    }

    private func markClosed() {
        inCond.lock()
        closed = true
        inCond.broadcast()
        inCond.unlock()

        outCond.lock()
        outPackets.removeAll()
        outHead = 0
        outCond.broadcast()
        outCond.unlock()

        openCond.lock()
        let rl = streamRunLoop
        openCond.unlock()
        if let rl = rl { CFRunLoopWakeUp(rl) }
    }

    func write(_ data: Data) {
        writeSegments([data], onAccepted: nil)
    }

    func writeSegments(_ segments: [Data], onAccepted: ((Double) -> Void)?) {
        guard !isClosed else { return }
        let nonEmpty = segments.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else {
            onAccepted?(StreamingController.monotonicNow())
            return
        }
        outCond.lock()
        if isClosed {
            outCond.unlock()
            return
        }
        outPackets.append(OutPacket(segments: nonEmpty, onAccepted: onAccepted))
        outCond.unlock()

        openCond.lock()
        let t = streamThread
        let rl = streamRunLoop
        openCond.unlock()
        if let t = t {
            perform(#selector(pumpOutput), on: t, with: nil, waitUntilDone: false)
            if let rl = rl { CFRunLoopWakeUp(rl) }
        }
    }

    func drainOutput(timeout: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        outCond.lock()
        while outHead < outPackets.count && !isClosed {
            if !outCond.wait(until: deadline) { break }
        }
        outCond.unlock()
    }

    func close() {
        inCond.lock()
        let first = !tornDown
        tornDown = true
        inCond.unlock()
        guard first else { return }

        markClosed()
        openCond.lock()
        let hasThread = (streamThread != nil)
        openCond.unlock()
        if hasThread {
            _ = ioDone.wait(timeout: .now() + 2.0)
        }
        // Streams and session are safely released on deinit after the I/O thread exits;
        // avoids any concurrent nil race if ioDone timed out.
    }

    private func readBytes(_ n: Int, deadlineMono: Double) throws -> [UInt8] {
        inCond.lock()
        defer { inCond.unlock() }
        while true {
            if closed { throw err("link closed") }
            let avail = inBuf.count - inHead
            if avail >= n { break }
            let remain = deadlineMono - StreamingController.monotonicNow()
            if remain <= 0 { throw err("read timeout") }
            if !inCond.wait(until: Date(timeIntervalSinceNow: remain)) {
                if closed { throw err("link closed") }
                if (inBuf.count - inHead) < n { throw err("read timeout") }
            }
        }
        let end = inHead + n
        let out = Array(inBuf[inHead..<end])
        inHead = end
        if inHead == inBuf.count {
            inBuf.removeAll(keepingCapacity: true)
            inHead = 0
        } else if inHead >= 16_384 {
            inBuf.removeFirst(inHead)
            inHead = 0
        }
        return out
    }

    func readFrame(timeout: TimeInterval) throws -> NaviFrame {
        let deadline = StreamingController.monotonicNow() + timeout
        var h = try readBytes(16, deadlineMono: deadline)
        while !(h[0] == 0x6e && h[1] == 0x41 && h[2] == 0x6c && h[3] == 0x40) {
            let b = try readBytes(1, deadlineMono: deadline)
            h.removeFirst()
            h.append(b[0])
        }
        let size = Int(h[7]) | (Int(h[8]) << 8) | (Int(h[9]) << 16) | (Int(h[10]) << 24)
        guard size >= 0 && size <= NaviLite.maxReasonablePayload else {
            throw err("invalid frame payload size \(size)")
        }
        // Once a valid header has been consumed, guarantee at least 1.0s for its payload so a
        // frame split across a short reader poll timeout is never lost.
        let payloadDeadline = max(deadline, StreamingController.monotonicNow() + 1.0)
        let payload = size > 0 ? try readBytes(size, deadlineMono: payloadDeadline) : []
        return NaviFrame(svc: Int(h[6]), payload: payload)
    }

    private func err(_ s: String) -> NSError {
        NSError(domain: "EAConn", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
    }
}

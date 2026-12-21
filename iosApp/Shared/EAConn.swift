import Foundation
import ExternalAccessory
import PillionCore

/// The bike transport: streams NaviLite to the real Yamaha/Garmin CCU over an MFi ExternalAccessory
/// (`com.garmin.navilite.data`, iAP2 over Bluetooth Classic).
///
/// Hardened for high-FPS streaming inside the Broadcast Upload Extension:
/// - Dedicated `.userInitiated` I/O thread retained strongly until teardown finishes.
/// - Explicit stream-open barrier in `connect()` (fails fast if EASession refuses to open).
/// - Segmented zero-copy output queue with O(1) cursor (no `Data.removeFirst`), never holding the
///   queue lock during `OutputStream.write()`, bounded per-tick pump so ACKs are never starved,
///   explicit `-1` error handling and zero-write retry backoff.
/// - Per-packet `onAccepted(monotonicTime)` callback fired when the final byte is accepted by the stream.
/// - Loops `while inp.hasBytesAvailable` on read events into a cursor-indexed input buffer.
/// - Single monotonic deadline + payload length cap in `readFrame(timeout:)`.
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
    private var streamThread: Thread?            // strong until ioDone fires
    private var streamRunLoop: CFRunLoop?
    private let ioDone = DispatchSemaphore(value: 0)

    private let openCond = NSCondition()
    private var inOpened = false
    private var outOpened = false
    private var openError: String?

    private let inCond = NSCondition()
    private var closed = false                   // guarded by inCond
    private var tornDown = false                 // guarded by inCond
    private var inBuf = Data()
    private var inHead = 0

    private let outCond = NSCondition()
    private var outPackets: [OutPacket] = []
    private var outHead = 0
    private var retryScheduled = false

    private let maxPumpBytesPerTick = 16_384     // keeps run loop responsive for inbound ACKs
    private let writeChunkSize = 4_096           // aligns with iOS iAP2 ~3.8-4 KB stream buffer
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
        streamThread = t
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
        var received = Data()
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
            inBuf.append(received)
            inCond.broadcast()
            inCond.unlock()
        }
    }

    @objc private func pumpOutput() {
        guard let out = output, !isClosed else { return }
        var pumped = 0
        var needRetry = false

        while pumped < maxPumpBytesPerTick && out.hasSpaceAvailable && !isClosed {
            // Snapshot next segment slice under outCond, then release lock before calling out.write()!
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
            let seg = outPackets[outHead].segments[outPackets[outHead].segIndex]
            let offset = outPackets[outHead].byteOffset
            let remaining = seg.count - offset
            let toWrite = min(remaining, writeChunkSize, maxPumpBytesPerTick - pumped)
            outCond.unlock()

            if toWrite <= 0 {
                outCond.lock()
                if outHead < outPackets.count {
                    outPackets[outHead].segIndex += 1
                    outPackets[outHead].byteOffset = 0
                }
                outCond.unlock()
                continue
            }

            let written = seg.withUnsafeBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return out.write(base.advanced(by: offset), maxLength: toWrite)
            }

            if written > 0 {
                pumped += written
                var finishedCb: ((Double) -> Void)? = nil
                outCond.lock()
                if outHead < outPackets.count {
                    outPackets[outHead].byteOffset += written
                    if outPackets[outHead].byteOffset >= seg.count {
                        outPackets[outHead].segIndex += 1
                        outPackets[outHead].byteOffset = 0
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
                // Stream returned 0 despite hasSpaceAvailable: schedule a short retry so queue cannot strand.
                needRetry = true
                break
            }
        }

        // If we hit our per-tick fairness quota and still have space + bytes, re-arm pump on next runloop turn.
        outCond.lock()
        let hasMore = outHead < outPackets.count
        let shouldScheduleRetry = needRetry && hasMore && !retryScheduled
        if shouldScheduleRetry { retryScheduled = true }
        outCond.unlock()

        if shouldScheduleRetry {
            perform(#selector(retryPumpAfterZeroWrite), with: nil, afterDelay: 0.005)
        } else if hasMore && out.hasSpaceAvailable && !isClosed {
            if let t = streamThread {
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

        if let t = streamThread {
            perform(#selector(pumpOutput), on: t, with: nil, waitUntilDone: false)
            openCond.lock()
            let rl = streamRunLoop
            openCond.unlock()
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
        if streamThread != nil {
            _ = ioDone.wait(timeout: .now() + 2.0)
        }
        streamThread = nil
        input = nil
        output = nil
        session = nil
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
        let payload = size > 0 ? try readBytes(size, deadlineMono: deadline) : []
        return NaviFrame(svc: Int(h[6]), payload: payload)
    }

    private func err(_ s: String) -> NSError {
        NSError(domain: "EAConn", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
    }
}

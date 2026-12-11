import Foundation

/// Byte-stream parser for Honda OBD1 HOBD over the BLE adapter. Pure (no I/O,
/// no actors) so it can be tested against captured logs (Tests/).
///
/// Stream: `[20 05 addr count cs]` echo of our command, then the ECU reply
/// `[00 count+3 data… cs]`. Every valid frame sums to 0 mod 256. With the
/// ignition off the adapter streams a floating K-line as continuous 0x00, so
/// on any implausible or checksum-failing frame the parser drops ONE byte and
/// resyncs instead of waiting forever.
nonisolated struct KLineParser {
    enum Event: Equatable {
        /// ECU RAM bytes for `addr…` (paired with the preceding echo).
        case response(addr: Int, bytes: [UInt8])
        /// A reply frame arrived but no echo matched it (lost echo, wrong length).
        case unpaired
        /// Clear-DTC acknowledgement `[01 03 FC]`.
        case clearAck
    }

    private(set) var buffer: [UInt8] = []
    private var pendingAddr: Int?
    private var pendingCount = 0

    /// Forget any half-received command (e.g. after a response timeout).
    mutating func resetPending() { pendingAddr = nil }

    mutating func feed(_ data: some Sequence<UInt8>) -> [Event] {
        buffer.append(contentsOf: data)
        var events: [Event] = []

        while buffer.count >= 2 {
            let frameLen = Int(buffer[1])
            // Only four frame shapes exist; anything else is noise. Checking the
            // exact length per type resyncs at once instead of stalling until
            // up to 32 bytes arrive behind a stray "length" byte.
            let plausible: Bool
            switch buffer[0] {
            case 0x20: plausible = frameLen == 5          // read echo
            case 0x21: plausible = frameLen == 4          // clear-DTC echo
            case 0x01: plausible = frameLen == 3          // clear-DTC ack
            case 0x00: plausible = (4...19).contains(frameLen)  // reply, 1-16 bytes
            default: plausible = false
            }
            if !plausible {
                buffer.removeFirst()
                continue
            }
            if buffer.count < frameLen { break }

            let sum = buffer[0..<frameLen].reduce(0) { $0 &+ Int($1) } & 0xFF
            if sum != 0 {
                buffer.removeFirst()
                continue
            }

            switch buffer[0] {
            case 0x20 where frameLen == 5:
                pendingAddr = Int(buffer[2])
                pendingCount = Int(buffer[3])
            case 0x21 where frameLen == 4:
                break   // clear-DTC command echo
            case 0x00:
                if let addr = pendingAddr, frameLen == pendingCount + 3, addr + pendingCount <= 256 {
                    events.append(.response(addr: addr, bytes: Array(buffer[2..<(2 + pendingCount)])))
                } else {
                    events.append(.unpaired)
                }
                pendingAddr = nil
            case 0x01:
                events.append(.clearAck)
            default:
                break
            }
            buffer.removeFirst(frameLen)
        }

        if buffer.count > 64 { buffer.removeFirst(buffer.count - 32) }
        return events
    }
}

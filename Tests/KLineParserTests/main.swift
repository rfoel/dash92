// Parser tests against K-line traffic captured from the real car (Nov 2026).
// Run: Tests/run.sh   (plain swiftc, no Xcode test target needed)
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if cond { print("  ✓ \(msg)") } else { failures += 1; print("  ✗ \(msg) (line \(line))") }
}

func chunks(_ name: String) -> [[UInt8]] {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let text = try! String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
    return text.split(separator: "\n").map { $0.split(separator: " ").map { UInt8($0, radix: 16)! } }
}

func run(_ input: [[UInt8]]) -> (events: [KLineParser.Event], parser: KLineParser) {
    var p = KLineParser()
    var out: [KLineParser.Event] = []
    for c in input { out += p.feed(c) }
    return (out, p)
}

let polled: Set<Int> = [0x00, 0x08, 0x10, 0x20, 0x30, 0x3C, 0x40, 0x50, 0x70, 0x78, 0x90, 0xB6, 0x61, 0xE0]

print("drive capture")
let drive = chunks("drive-rx.txt")
let (events, parser) = run(drive)
let responses = events.compactMap { e -> (Int, [UInt8])? in
    if case let .response(a, b) = e { return (a, b) } else { return nil }
}
check(responses.count > 500, "parses \(responses.count) responses")
check(events.filter { $0 == .unpaired }.count <= 2, "≤2 unpaired replies (\(events.filter { $0 == .unpaired }.count))")
check(responses.allSatisfy { polled.contains($0.0) }, "every response maps to a polled address")
let rpms = responses.filter { $0.0 == 0x00 }.map { Double(UInt16($0.1[0]) << 8 | UInt16($0.1[1])) / 4 }
check(rpms.allSatisfy { $0 >= 0 && $0 < 8000 }, "RPM (word/4) plausible, max \(Int(rpms.max() ?? 0))")
check(rpms.contains { $0 > 600 && $0 < 1100 }, "sees idle RPM")
check(parser.buffer.count < 32, "buffer drained (\(parser.buffer.count) bytes left)")

print("byte-by-byte delivery = same result")
let bytewise = run(drive.flatMap { $0 }.map { [$0] }).events
check(bytewise == events, "\(bytewise.count) events identical")

print("ignition-off flood")
let off = run(chunks("ignition-off-rx.txt"))
check(off.parser.buffer.count <= 64, "buffer bounded (\(off.parser.buffer.count))")
var flood = KLineParser()
let floodEvents = flood.feed([UInt8](repeating: 0, count: 5000))
check(floodEvents.isEmpty, "5000 zero bytes → no events")
check(flood.buffer.count <= 64, "buffer bounded after flood")
let after = flood.feed([0x20, 0x05, 0x00, 0x03, 0xD8, 0x00, 0x06, 0x0E, 0x10, 0x00, 0xDC])
check(after == [.response(addr: 0, bytes: [0x0E, 0x10, 0x00])], "resyncs when frames resume")

print("corruption")
var c = KLineParser()
let garbled = c.feed([0x7F, 0x13, 0x20, 0x05, 0x10, 0x01, 0xCA, 0x00, 0x04, 0x55, 0xA7])
check(garbled == [.response(addr: 0x10, bytes: [0x55])], "garbage before echo is skipped")
var u = KLineParser()
check(u.feed([0x00, 0x04, 0x55, 0xA7]) == [.unpaired], "reply without echo → unpaired")
var clr = KLineParser()
check(clr.feed([0x21, 0x04, 0x01, 0xDA, 0x01, 0x03, 0xFC]) == [.clearAck], "clear-DTC echo + ack")

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

// ECU decoding tests: RAM bytes → physical units, DTC nibbles, freeze frame,
// plus a replay of K-line traffic captured from the car (Nov 2026).
// Run: Tests/run.sh   (plain swiftc, no Xcode test target needed)
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if cond { print("  ✓ \(msg)") } else { failures += 1; print("  ✗ \(msg) (line \(line))") }
}
func near(_ a: Double?, _ b: Double, _ tol: Double = 0.01) -> Bool { a.map { abs($0 - b) <= tol } ?? false }

func ram(_ bytes: [Int: UInt8]) -> [UInt8?] {
    var r = [UInt8?](repeating: nil, count: 256)
    for (a, v) in bytes { r[a] = v }
    return r
}
func decode(_ bytes: [Int: UInt8], previous: ECUData = ECUData(), cylinders: Int = 4) -> ECUData {
    ECUDecoder.channels(ram: ram(bytes), previous: previous, cylinders: cylinders)
}

print("live channels")
check(near(decode([0x00: 0x0E, 0x01: 0x10]).rpm, 900), "RPM = word/4 (0x0E10 → 900)")
check(decode([0x02: 88]).speedKmh == 88, "VSS is km/h as-is")
check(near(decode([0x12: 42]).mapMbar, 240), "MAP raw 42 → 240 mbar")
check(near(decode([0x12: 140]).mapMbar, 975), "MAP raw 140 → 975 mbar (≈ atmosphere at WOT)")
check(near(decode([0x14: 25]).tpsPct, 0), "TPS raw 25 → 0%")
check(near(decode([0x14: 10]).tpsPct, 0), "TPS clamps below 0")
check(near(decode([0x14: 240]).tpsPct, 100), "TPS clamps above 100")
check(near(decode([0x15: 51]).o2V, 1.0), "O2 raw/51")
check(near(decode([0x17: 147]).batteryV, 14.16), "BAT raw 147 → 14.16 V")
check(near(decode([0x20: 0x80]).stftPct, 0), "STFT 0x80 → 0%")
check(near(decode([0x22: 0x86]).ltftPct, 4.69), "LTFT 0x86 → +4.69%")
check(near(decode([0x24: 0x03, 0x25: 0xE8]).injMs, 3.2), "INJ word 1000 → 3.2 ms")
check(near(decode([0x26: 80]).ignAdvDeg, 14), "IGN raw 80 → 14°")
check(near(decode([0x3C: 51]).knockV, 1.0), "knock raw/51")

print("flags")
let flags = decode([0x0C: 0x08, 0x0B: 0x20, 0x0F: 0x01, 0x08: 0x8A])
check(flags.vtec && flags.mil && flags.closedLoop, "VTEC 0x0C&08, MIL 0x0B&20, closed loop 0x0F&01")
check(flags.brake && flags.acSwitch && flags.vtecPressure, "brake/A-C/VTEC pressure from 0x08")
let off = decode([0x0C: 0xF7, 0x0B: 0xDF, 0x0F: 0xFE])
check(!off.vtec && !off.mil && !off.closedLoop, "other bits don't set the flags")
check(decode([0xB6: 0b0101]).misfireCylinders == [1, 3], "misfire bit i = cylinder i+1")
check(decode([0xB6: 0xF0], cylinders: 4).misfireCylinders.isEmpty, "bits past the cylinder count ignored")

print("thermistor")
let temps = (20...239).map { ECUDecoder.thermistorC(Double($0)) }
check(zip(temps, temps.dropFirst()).allSatisfy { $0 > $1 }, "°C falls as the raw value rises (20…239)")
check(near(ECUDecoder.thermistorC(0x30), 72.94), "raw 0x30 → 72.9 °C")
check(near(decode([0x10: 0x30]).ectC, 72.94) && near(decode([0x11: 0x30]).iatC, 72.94), "ECT and IAT share the curve")

print("unread bytes keep the previous value")
var prev = ECUData()
prev.ectC = 50
prev.rpm = 1234
let kept = decode([0x02: 10], previous: prev)
check(kept.ectC == 50 && kept.rpm == 1234 && kept.speedKmh == 10, "only channels with fresh bytes change")
check(decode([0x00: 0x0E]).rpm == 0, "RPM needs both bytes")

print("ECU id")
check(ECUDecoder.ecuID(ram: ram([0x78: 1, 0x79: 0x4A, 0x7A: 0x30, 0x7B: 0x30, 0x7C: 0x33])) == "01 4A 30 30 33", "5 bytes as hex")
check(ECUDecoder.ecuID(ram: ram([0x78: 1])) == nil, "nil until all 5 are read")

print("trouble codes")
func codes(_ b: [Int: UInt8], masks: [Int: UInt8] = [:], drop: Bool = false) -> [Int] {
    ECUDecoder.dtcs(ram: ram(b), ignoreMasks: masks, dropUnknown: drop)
}
check(codes([0x40: 0x01]) == [0], "0x40 low nibble → code 0")
check(codes([0x40: 0x10]) == [1], "0x40 high nibble → code 1")
check(codes([0x47: 0x11]) == [14, 15], "(addr-0x40)*2 + nibble")
check(codes([0x47: 0x11], masks: [0x47: 0x10]) == [14], "ignore mask strips bits first")
check(codes([0x41: 0x11], drop: true) == [3], "generic profile drops codes Honda doesn't list (2)")
check(codes([:]).isEmpty, "unread pages → no codes")

print("freeze frame")
check(ECUDecoder.freezeFrame(ram: ram([0x61: 62, 0x69: 0])) == nil, "battery byte 0 → nothing stored")
let ff = ECUDecoder.freezeFrame(ram: ram([0x61: 62, 0x69: 147, 0x66: 42, 0x6D: 0x80, 0xE2: 0x86, 0xE6: 47]))
check(ff?.vssKmh == 62 && near(ff?.batteryV, 14.16) && near(ff?.mapMbar, 240), "same formulas as live")
check(near(ff?.stftPct, 0) && near(ff?.ltftPct, 4.69) && ff?.clv == 47, "trims from FF1 0x6D / FF2 0xE2")

print("replay of a real drive")
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let text = try! String(contentsOf: dir.appendingPathComponent("drive-rx.txt"), encoding: .utf8)
var parser = KLineParser()
var mem = [UInt8?](repeating: nil, count: 256)
var d = ECUData()
var implausible: [String] = []
var sawIdle = false, sawWarmish = false, sawCharging = false
for line in text.split(separator: "\n") {
    for e in parser.feed(line.split(separator: " ").map { UInt8($0, radix: 16)! }) {
        guard case let .response(a, b) = e else { continue }
        for (i, x) in b.enumerated() { mem[a + i] = x }
        d = ECUDecoder.channels(ram: mem, previous: d, cylinders: 4)
        if !(0..<8000).contains(d.rpm) { implausible.append("rpm \(d.rpm)") }
        if let v = d.ectC, !(-20...130).contains(v) { implausible.append("ECT \(v)") }
        if let v = d.batteryV, !(5...16).contains(v) { implausible.append("BAT \(v)") }
        if let v = d.mapMbar, !(-75...1100).contains(v) { implausible.append("MAP \(v)") }
        if let v = d.ignAdvDeg, !(-6...60).contains(v) { implausible.append("IGN \(v)") }
        sawIdle = sawIdle || (600...1100).contains(d.rpm) && d.speedKmh == 0
        sawWarmish = sawWarmish || (d.ectC ?? 0) > 50
        sawCharging = sawCharging || (13.5...14.8).contains(d.batteryV ?? 0)
    }
}
check(implausible.isEmpty, "every decoded value plausible" + (implausible.isEmpty ? "" : ": \(implausible.prefix(3))"))
check(sawIdle && sawWarmish && sawCharging, "sees idle, a warming engine and the alternator charging")
check(ECUDecoder.dtcs(ram: mem, ignoreMasks: [:], dropUnknown: false).isEmpty, "healthy car: no codes in the capture")

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

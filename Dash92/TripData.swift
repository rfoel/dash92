import CoreLocation
import Foundation

// Read-only helpers that turn a trip's JSONL into chart-ready series and a
// small route thumbnail. Everything here runs off the main actor.

/// Only the fields the charts and map need; unknown keys (raw, GPS accuracy…)
/// are skipped by the decoder.
nonisolated struct ChartSampleRaw: Decodable {
    let t: Double
    let rpm: Double?
    let spd: Double?
    let ect: Double?
    let iat: Double?
    let map: Double?
    let tps: Double?
    let bat: Double?
    let o2: Double?
    let inj: Double?
    let ign: Double?
    let vtec: Bool?
    let lat: Double?
    let lon: Double?
    let stft: Double?
    let ltft: Double?
    let knk: Double?
    let cl: Bool?
    let age: Double?
    let load: Double?
}

nonisolated enum Channel: String, CaseIterable, Sendable {
    case spd, rpm, ect, iat, map, tps, load, stft, ltft, o2, ign, knk, bat
}

nonisolated struct ChartPoint: Identifiable, Sendable {
    let id: Int
    let x: Double      // minutes since trip start
    let y: Double
    let seg: Int       // line segment; a new one starts after stale/missing data
}

nonisolated struct TrackPoint: Sendable {
    let x: Double
    let lat: Double
    let lon: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

/// Aggregates computed from the samples themselves — fills in for trips
/// recorded before `TripStats` existed (schema 1).
nonisolated struct DerivedStats: Sendable {
    var fuelEstL: Double?
    var maxECT: Double?
    var minBat: Double?
    var maxBat: Double?
    var maxKnock: Double?
    var idleFrac: Double?
    var vtecSec: Double = 0
    var closedLoopFrac: Double?
    var staleSec: Double = 0
}

nonisolated struct TripSeries: Sendable {
    var durationMin: Double = 0
    var channels: [Channel: [ChartPoint]] = [:]
    var stale: [ClosedRange<Double>] = []
    var vtec: [ClosedRange<Double>] = []
    var track: [TrackPoint] = []
    var derived = DerivedStats()
    var bucketMin: Double = 0.1
    var hasV2: Bool = false

    func points(_ c: Channel) -> [ChartPoint] { channels[c] ?? [] }

    /// Channel value nearest to `x`, if a point lies within ~1.5 buckets.
    func value(_ c: Channel, at x: Double) -> Double? {
        guard let pts = channels[c], !pts.isEmpty else { return nil }
        let i = Self.nearestIndex(pts.count) { pts[$0].x < x }
        var best: ChartPoint?
        for j in [i - 1, i] where pts.indices.contains(j) {
            if best == nil || abs(pts[j].x - x) < abs(best!.x - x) { best = pts[j] }
        }
        guard let best, abs(best.x - x) <= bucketMin * 1.5 else { return nil }
        return best.y
    }

    func position(at x: Double) -> TrackPoint? {
        guard !track.isEmpty else { return nil }
        let i = Self.nearestIndex(track.count) { track[$0].x < x }
        return track[min(i, track.count - 1)]
    }

    /// First index whose predicate is false (binary search on sorted x).
    private static func nearestIndex(_ count: Int, _ before: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if before(mid) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

nonisolated enum TripData {
    /// Decodes every line of a JSONL trip. Joins lines into one JSON array
    /// (fast path); falls back to per-line decoding if a line is truncated.
    static func samples(at url: URL) -> [ChartSampleRaw] {
        guard var data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        while let last = data.last, last == 0x0A || last == 0x0D || last == 0x20 { data.removeLast() }
        var joined = Data(capacity: data.count + 2)
        joined.append(0x5B)
        joined.append(contentsOf: data.map { $0 == 0x0A ? 0x2C : $0 })
        joined.append(0x5D)
        let decoder = JSONDecoder()
        if let all = try? decoder.decode([ChartSampleRaw].self, from: joined) { return all }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(ChartSampleRaw.self, from: Data($0)) }
    }

    /// Downsampled chart series (~`target` buckets across the trip).
    static func series(at url: URL, injectorFlowCcMin: Double, target: Int = 320) -> TripSeries {
        let raw = samples(at: url)
        var out = TripSeries()
        guard let t0 = raw.first?.t, let t1 = raw.last?.t, t1 > t0 else { return out }
        let duration = (t1 - t0) / 60
        out.durationMin = duration
        let bucket = max(duration / Double(target), 1.0 / 60)
        out.bucketMin = bucket

        var acc: [Channel: (sum: Double, n: Int, max: Double)] = [:]
        var bucketXSum = 0.0, bucketN = 0
        var currentKey: (seg: Int, b: Int)?
        var seg = 0
        var nextID = 0
        var lastFreshT: Double?
        var staleStart: Double?
        var vtecStart: Double?
        var prevT: Double?
        var derived = DerivedStats()
        var fuel = 0.0, fuelSeen = false
        var runningSec = 0.0, idleSec = 0.0, clSec = 0.0, clSeen = false
        var hasV2 = false

        func flush() {
            guard let key = currentKey, bucketN > 0 else { return }
            let x = bucketXSum / Double(bucketN)
            for (c, a) in acc where a.n > 0 {
                // Knock is spiky: keep the peak, not the mean.
                let y = c == .knk ? a.max : a.sum / Double(a.n)
                out.channels[c, default: []].append(ChartPoint(id: nextID, x: x, y: y, seg: key.seg))
                nextID += 1
            }
            acc = [:]
            bucketXSum = 0
            bucketN = 0
        }

        for s in raw {
            let x = (s.t - t0) / 60
            let dt = prevT.map { min(max(s.t - $0, 0), 2) } ?? 0
            prevT = s.t
            if s.age != nil || s.stft != nil { hasV2 = true }

            if let lat = s.lat, let lon = s.lon, abs(lat) > 0.0001 {
                out.track.append(TrackPoint(x: x, lat: lat, lon: lon))
            }

            let stale = (s.age ?? 0) > 1.5
            if stale {
                if staleStart == nil { staleStart = x }
                derived.staleSec += dt
                continue
            }
            if let start = staleStart {
                out.stale.append(start...x)
                staleStart = nil
                seg += 1
            }
            // Gaps in recording (app suspended) also break the line.
            if let last = lastFreshT, s.t - last > 5 { seg += 1 }
            lastFreshT = s.t

            let key = (seg: seg, b: Int(x / bucket))
            if let k = currentKey, k.seg != key.seg || k.b != key.b { flush() }
            currentKey = key
            bucketXSum += x
            bucketN += 1

            func add(_ c: Channel, _ v: Double?) {
                guard let v, v.isFinite else { return }
                let a = acc[c] ?? (0, 0, -.infinity)
                acc[c] = (a.sum + v, a.n + 1, max(a.max, v))
            }
            let rpm = s.rpm ?? 0
            add(.spd, s.spd)
            add(.rpm, s.rpm)
            add(.ect, s.ect)
            add(.iat, s.iat)
            add(.map, s.map)
            add(.tps, s.tps)
            add(.load, s.load)
            add(.stft, s.stft)
            add(.ltft, s.ltft)
            add(.o2, s.o2)
            add(.ign, s.ign)
            add(.knk, s.knk)
            add(.bat, s.bat)

            let vtec = s.vtec == true && rpm > 300
            if vtec, vtecStart == nil { vtecStart = x }
            if !vtec, let v = vtecStart { out.vtec.append(v...x); vtecStart = nil }

            guard rpm > 300 else { continue }
            runningSec += dt
            if (s.spd ?? 0) <= 2 { idleSec += dt }
            if vtec { derived.vtecSec += dt }
            if let cl = s.cl { clSeen = true; if cl { clSec += dt } }
            if let inj = s.inj, inj > 0 {
                fuelSeen = true
                fuel += injectorFlowCcMin * 4 * (rpm / 2 * inj / 60_000) / 60 * dt / 1000
            }
            func hi(_ a: Double?, _ b: Double?) -> Double? { b.map { max(a ?? $0, $0) } ?? a }
            func lo(_ a: Double?, _ b: Double?) -> Double? { b.map { min(a ?? $0, $0) } ?? a }
            derived.maxECT = hi(derived.maxECT, s.ect)
            derived.maxBat = hi(derived.maxBat, s.bat)
            derived.minBat = lo(derived.minBat, s.bat)
            derived.maxKnock = hi(derived.maxKnock, s.knk)
        }
        flush()
        if let start = staleStart { out.stale.append(start...duration) }
        if let v = vtecStart { out.vtec.append(v...duration) }

        derived.fuelEstL = fuelSeen ? fuel : nil
        derived.idleFrac = runningSec > 30 ? idleSec / runningSec : nil
        derived.closedLoopFrac = clSeen && runningSec > 30 ? clSec / runningSec : nil
        out.derived = derived
        out.hasV2 = hasV2

        // The map doesn't need 5 Hz; ~1500 vertices is plenty.
        if out.track.count > 1500 {
            let step = Double(out.track.count) / 1500
            out.track = stride(from: 0.0, to: Double(out.track.count), by: step).map { out.track[Int($0)] }
        }
        return out
    }

    /// Route reduced to ≤ `maxPoints` lat/lon pairs, for list thumbnails.
    static func thumbnail(at url: URL, maxPoints: Int = 120) -> [[Double]] {
        let pts = samples(at: url).compactMap { s -> [Double]? in
            guard let lat = s.lat, let lon = s.lon, abs(lat) > 0.0001 else { return nil }
            return [lat, lon]
        }
        guard pts.count > maxPoints else { return pts }
        let step = Double(pts.count) / Double(maxPoints)
        return stride(from: 0.0, to: Double(pts.count), by: step).map { pts[Int($0)] } + [pts.last!]
    }
}

/// Route thumbnails cached in memory and on disk (Caches/), so the trip list
/// parses each JSONL at most once.
actor TripThumbnails {
    static let shared = TripThumbnails()

    private var memory: [UUID: [[Double]]] = [:]
    private let dir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = caches.appendingPathComponent("trip-thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func route(id: UUID, url: URL, cacheable: Bool) -> [[Double]] {
        if let hit = memory[id] { return hit }
        let file = dir.appendingPathComponent("\(id.uuidString).json")
        if cacheable, let data = try? Data(contentsOf: file),
           let cached = try? JSONDecoder().decode([[Double]].self, from: data) {
            memory[id] = cached
            return cached
        }
        let route = TripData.thumbnail(at: url)
        if cacheable {
            memory[id] = route
            if let data = try? JSONEncoder().encode(route) { try? data.write(to: file, options: .atomic) }
        }
        return route
    }
}

import Foundation

/// Sample history for the simulator (which can't reach a car): a few weeks of
/// commutes plus a weekend run, and the fill-ups that go with them, so every
/// screen has something to show. Only seeds empty stores; trips are recorded
/// at 1 Hz with the same schema as real ones.
@MainActor
enum DemoData {
    static func seedIfEmpty(trips: TripLogger, fuel: FuelTracker) {
        if trips.trips.isEmpty { seedTrips(trips) }
        if fuel.sessions.isEmpty { seedFuel(fuel) }
    }

    // MARK: Routes (São Paulo, public landmarks)

    // Waypoints follow a street grid, so route thumbnails look like real drives.
    private static let home: [[Double]] = [
        [-23.5880, -46.6820], [-23.5868, -46.6801], [-23.5871, -46.6770],
        [-23.5843, -46.6752], [-23.5826, -46.6731], [-23.5830, -46.6702],
        [-23.5802, -46.6688], [-23.5774, -46.6671], [-23.5768, -46.6640],
        [-23.5739, -46.6629], [-23.5712, -46.6611], [-23.5690, -46.6589],
        [-23.5662, -46.6592], [-23.5640, -46.6571], [-23.5614, -46.6559],
    ]
    private static let weekend: [[Double]] = [
        [-23.5880, -46.6820], [-23.5935, -46.6851], [-23.6012, -46.6869],
        [-23.6098, -46.6921], [-23.6185, -46.6950], [-23.6260, -46.6998],
        [-23.6352, -46.7031], [-23.6450, -46.7068], [-23.6563, -46.7052],
        [-23.6671, -46.7024], [-23.6780, -46.7041], [-23.6890, -46.7003],
        [-23.6962, -46.6978], [-23.7036, -46.6997],
    ]

    private static func seedTrips(_ logger: TripLogger) {
        var rng = SystemRandomNumberGenerator()
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var trip = 0
        for day in stride(from: 24, through: 1, by: -1) {
            guard let date = cal.date(byAdding: .day, value: -day, to: today) else { continue }
            let weekday = cal.component(.weekday, from: date)
            if weekday == 1 || weekday == 7 {
                if weekday == 7, day % 2 == 0 {
                    add(logger, route: weekend, start: date.addingTimeInterval(10 * 3600),
                        cold: true, highway: true, trip: trip, rng: &rng)
                    trip += 1
                }
                continue
            }
            guard day % 3 != 0 else { continue }   // not every weekday
            add(logger, route: home, start: date.addingTimeInterval(8 * 3600 + Double(day * 97 % 1800)),
                cold: true, highway: false, trip: trip, rng: &rng)
            add(logger, route: home.reversed(), start: date.addingTimeInterval(18 * 3600 + Double(day * 53 % 2400)),
                cold: false, highway: false, trip: trip + 1, rng: &rng)
            trip += 2
        }
    }

    /// Drives `route` at 1 Hz: stop-and-go in town, a VTEC pull now and then.
    private static func add(_ logger: TripLogger, route: [[Double]], start: Date, cold: Bool,
                            highway: Bool, trip: Int, rng: inout SystemRandomNumberGenerator) {
        let encoder = JSONEncoder()
        var jsonl = Data()
        var t = start.timeIntervalSince1970
        var seg = 0, segPos = 0.0
        var speed = 0.0, target = 0.0, holdUntil = 0
        var ect = cold ? Double.random(in: 22...32, using: &rng) : Double.random(in: 70...80, using: &rng)
        let iat0 = Double.random(in: 24...34, using: &rng)
        // LTFT drifts slowly lean over the weeks: something for the trend chart.
        let ltftBase = 1.0 + Double(trip) * 0.12
        var km = 0.0, maxSpd = 0.0, maxRpm = 0.0, n = 0

        func metres(_ a: [Double], _ b: [Double]) -> Double {
            let dLat = (b[0] - a[0]) * 111_320
            let dLon = (b[1] - a[1]) * 111_320 * cos(a[0] * .pi / 180)
            return (dLat * dLat + dLon * dLon).squareRoot()
        }

        var i = 0
        while seg < route.count - 1 {
            // Key on, engine off for 3 s, then idle 20 s before moving.
            let cranking = i < 3
            if i >= 23, i >= holdUntil {
                if speed < 1, target == 0 {
                    target = highway ? Double.random(in: 70...110, using: &rng) : Double.random(in: 35...70, using: &rng)
                } else if Int.random(in: 0..<40, using: &rng) == 0 {
                    target = highway ? Double.random(in: 60...115, using: &rng) : 0   // lights / traffic
                    holdUntil = i + (target == 0 ? Int.random(in: 15...45, using: &rng) : 20)
                }
            }
            let pull = !cranking && speed > 30 && Int.random(in: 0..<90, using: &rng) == 0
            let accel = pull ? 8.0 : (target - speed) * 0.12
            speed = max(0, min(speed + max(min(accel, 4), -6), 130))
            if i < 23 { speed = 0 }

            let gear: Double = speed < 15 ? 125 : speed < 30 ? 75 : speed < 50 ? 50 : speed < 75 ? 38 : 31
            var rpm = cranking ? 0 : speed < 2 ? 820 + Double.random(in: -20...20, using: &rng) : max(1100, speed * gear)
            if pull { rpm = Double.random(in: 5800...7200, using: &rng) }
            let tps = cranking ? 0 : pull ? 95 : max(0, min(100, accel * 9 + speed * 0.25 + Double.random(in: -2...2, using: &rng)))
            let map = cranking ? 930 : speed < 2 ? 300 + Double.random(in: -10...10, using: &rng) : 280 + tps * 6.8
            ect = cranking ? ect : min(91 + Double.random(in: -1...1, using: &rng), ect + (ect < 80 ? 0.09 : 0.02))
            let warm = ect >= 80
            let cl = warm && tps < 70 && !cranking
            let inj = cranking ? 0 : (0.6 + map / 1000 * 6.2) * (warm ? 1 : 1.2)
            let bat = cranking ? 12.55 - Double(trip % 5) * 0.03 : 14.05 + Double.random(in: -0.08...0.08, using: &rng)

            // Move along the route.
            var step = speed / 3.6
            km += step / 1000
            while step > 0, seg < route.count - 1 {
                let len = metres(route[seg], route[seg + 1])
                if segPos + step < len { segPos += step; step = 0 } else { step -= len - segPos; seg += 1; segPos = 0 }
            }
            let a = route[min(seg, route.count - 1)], b = route[min(seg + 1, route.count - 1)]
            let len = max(metres(a, b), 1), f = segPos / len
            let lat = a[0] + (b[0] - a[0]) * f, lon = a[1] + (b[1] - a[1]) * f

            let sample = TripSample(
                t: t, rpm: rpm.rounded(), spd: speed.rounded(),
                ect: ect, iat: iat0 + (speed < 5 ? 6 : 0), map: map, tps: tps, bat: bat,
                o2: cl ? 0.45 + 0.4 * sin(Double(i) * 1.7) : (pull ? 0.85 : 0.2), inj: inj,
                ign: cranking ? nil : 12 + (1 - tps / 100) * 18, vtec: rpm > 5500,
                lat: lat, lon: lon, alt: 760, gspd: speed, crs: nil,
                stft: cl ? Double.random(in: -3...3, using: &rng) : 0,
                ltft: ltftBase + Double.random(in: -0.4...0.4, using: &rng),
                knk: 0.08 + tps / 100 * 0.2, cl: cl, mil: false, age: 0.1)
            if let line = try? encoder.encode(sample) { jsonl.append(line); jsonl.append(0x0A) }
            maxSpd = max(maxSpd, speed); maxRpm = max(maxRpm, rpm)
            t += 1; i += 1; n += 1
            if i > 3600 { break }
        }
        let begin = Date(timeIntervalSince1970: start.timeIntervalSince1970)
        logger.importTrip(TripSummary(
            id: UUID(), start: begin, end: Date(timeIntervalSince1970: t),
            distanceKm: km, maxSpeedKmh: maxSpd, maxRPM: maxRpm, samples: n,
            fileName: "trip-sample-\(Int(begin.timeIntervalSince1970)).jsonl",
            demo: nil, schema: 2, sampleHz: 1, stats: nil), jsonl: jsonl)
    }

    // MARK: Fuel

    private static func seedFuel(_ fuel: FuelTracker) {
        let day = 86_400.0
        let now = Date()
        var odo = 186_210.0
        var sessions: [TankSession] = []
        let tanks: [(days: Double, km: Double, litres: Double)] = [
            (75, 402, 34.1), (58, 371, 32.8), (42, 418, 33.5), (24, 395, 31.9),
        ]
        for (k, tank) in tanks.enumerated() {
            let start = now.addingTimeInterval(-tank.days * day)
            let end = now.addingTimeInterval(-(k + 1 < tanks.count ? tanks[k + 1].days : 9) * day)
            sessions.append(TankSession(id: UUID(), startDate: start, endDate: end,
                                        fuelUsedL: tank.litres, distanceKm: tank.km, tankSizeL: fuel.tankSizeL,
                                        startOdometerKm: odo, endOdometerKm: odo + tank.km, full: true))
            odo += tank.km
        }
        sessions.append(TankSession(id: UUID(), startDate: now.addingTimeInterval(-9 * day), endDate: nil,
                                    fuelUsedL: 13.4, distanceKm: 158, tankSizeL: fuel.tankSizeL,
                                    startOdometerKm: odo))
        fuel.seed(sessions, odometerKm: odo + 158)
    }
}

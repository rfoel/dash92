import Foundation
import Combine

/// One stretch between two fill-ups (one row per fill-up, like a fuel log).
struct TankSession: Codable, Identifiable {
    let id: UUID
    let startDate: Date
    var endDate: Date?
    /// Running: injector estimate. Closed with reported litres: the litres
    /// pumped at the fill-up that closed it (= fuel burned, if that fill-up
    /// topped the tank to the brim).
    var fuelUsedL: Double
    var distanceKm: Double
    var tankSizeL: Double
    /// Cluster odometer when this tank was opened, if the user reported it at
    /// fill-up. Lets the next fill-up derive real distance from the delta.
    var startOdometerKm: Double?
    var endOdometerKm: Double? = nil
    /// The fill-up that closed this session filled the tank to the brim.
    /// nil = legacy (assumed full). Partial top-ups make per-session km/L
    /// meaningless — see `FuelTracker.groupKmPerL`.
    var full: Bool? = nil
    /// Litres in the tank when the session began; nil = full tank.
    var startFuelL: Double? = nil
    /// Injector-integrated fuel and VSS distance over what the app logged —
    /// never overwritten, used to auto-calibrate the injector flow.
    var estFuelL: Double? = nil
    var estDistanceKm: Double? = nil

    var avgKmPerL: Double? {
        fuelUsedL > 0.1 ? distanceKm / fuelUsedL : nil
    }

    var closedFull: Bool { endDate != nil && full != false }
}

/// Estimates fuel burn by integrating injector pulse width × RPM.
/// PGM-FI is sequential: each injector fires once per engine cycle (2 crank revs),
/// so pulses/min per injector = RPM / 2.
@MainActor
final class FuelTracker: ObservableObject {
    @Published private(set) var sessions: [TankSession] = []
    @Published var tankSizeL: Double = 45 {
        didSet { UserDefaults.standard.set(tankSizeL, forKey: "fuel.tankSizeL") }
    }
    @Published var injectorFlowCcMin: Double = 240 {
        didSet { UserDefaults.standard.set(injectorFlowCcMin, forKey: "fuel.injectorFlowCcMin") }
    }
    /// Virtual odometer: seeded from the cluster once, then integrated from VSS.
    @Published private(set) var odometerKm: Double? {
        didSet { if let v = odometerKm { UserDefaults.standard.set(v, forKey: "fuel.odometerKm") } }
    }

    private var lastTick: Date?
    private var unsavedSeconds: TimeInterval = 0
    private let fileURL: URL

    // Accumulated between publishes so observers aren't hit at 10-20 Hz.
    private var pendingFuelL = 0.0
    private var pendingKm = 0.0
    private var lastPublish = Date()

    var current: TankSession? {
        sessions.last(where: { $0.endDate == nil })
    }

    var history: [TankSession] {
        sessions.filter { $0.endDate != nil }.reversed()
    }

    var remainingL: Double? {
        current.map { max(($0.startFuelL ?? $0.tankSizeL) - $0.fuelUsedL, 0) }
    }

    /// km/L for the stretch between the full fill-ups around `session`
    /// (Σkm / Σlitres of the sessions in that group). nil while the group is
    /// still open (no full fill-up after it yet) or has no litres.
    func groupKmPerL(for session: TankSession) -> (kmPerL: Double, sessions: Int)? {
        var group: [TankSession] = []
        for s in sessions where s.endDate != nil {
            group.append(s)
            if s.closedFull {
                if group.contains(where: { $0.id == session.id }) {
                    let km = group.reduce(0) { $0 + $1.distanceKm }
                    let l = group.reduce(0) { $0 + $1.fuelUsedL }
                    return l > 0.1 ? (km / l, group.count) : nil
                }
                group = []
            }
        }
        return nil
    }

    /// Auto-adjust injector flow from full-to-full groups the app logged well.
    @Published var autoCalibrate: Bool = true {
        didSet { UserDefaults.standard.set(autoCalibrate, forKey: "fuel.autoCalibrate") }
    }
    @Published private(set) var lastCalibration: String? {
        didSet { UserDefaults.standard.set(lastCalibration, forKey: "fuel.lastCalibration") }
    }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("fuel_history.json")
        reload()
    }

    /// Reads settings and history from disk (launch, backup restore).
    func reload() {
        let defaults = UserDefaults.standard
        tankSizeL = defaults.object(forKey: "fuel.tankSizeL") as? Double ?? 45
        injectorFlowCcMin = defaults.object(forKey: "fuel.injectorFlowCcMin") as? Double ?? 240
        odometerKm = defaults.object(forKey: "fuel.odometerKm") as? Double
        autoCalibrate = defaults.object(forKey: "fuel.autoCalibrate") as? Bool ?? true
        lastCalibration = defaults.string(forKey: "fuel.lastCalibration")
        sessions = []
        load()
    }

    /// User fuelled up: close the running session and start a fresh one.
    ///
    /// If they report the litres pumped and the current odometer, the session
    /// being closed is corrected to ground truth — the odometer delta is the
    /// real distance, and the litres are what the closing fill-up pumped. With
    /// `full`, the litres equal the fuel burned since the previous full fill
    /// (spread over the sessions in between); without it, the new session
    /// starts from the estimated level plus the litres added.
    func fillTank(litersAdded: Double? = nil, odometerKm newOdo: Double? = nil, full: Bool = true) {
        let now = Date()
        flushPending()
        var startFuel: Double? = nil
        if let idx = sessions.lastIndex(where: { $0.endDate == nil }) {
            let levelBefore = remainingL
            sessions[idx].endDate = now
            sessions[idx].full = full
            if let newOdo, let startOdo = sessions[idx].startOdometerKm, newOdo > startOdo {
                sessions[idx].distanceKm = newOdo - startOdo
            }
            sessions[idx].endOdometerKm = newOdo ?? odometerKm
            if let litersAdded, litersAdded > 0 {
                sessions[idx].fuelUsedL = litersAdded
                if !full, let levelBefore {
                    startFuel = min(tankSizeL, levelBefore + litersAdded)
                }
            }
            if full { calibrateIfPossible() }
        }
        if let newOdo, newOdo >= 0 { odometerKm = newOdo }
        sessions.append(TankSession(id: UUID(), startDate: now, endDate: nil,
                                    fuelUsedL: 0, distanceKm: 0, tankSizeL: tankSizeL,
                                    startOdometerKm: newOdo ?? odometerKm,
                                    startFuelL: startFuel))
        lastTick = nil
        save()
    }

    /// Sample data: replaces an empty history with `sessions`.
    func seed(_ sessions: [TankSession], odometerKm odo: Double) {
        guard self.sessions.isEmpty else { return }
        self.sessions = sessions
        odometerKm = odo
        save()
    }

    /// First setup: open a tank at the level the driver reads off the gauge,
    /// so remaining fuel and range work before the first fill-up. No-op while
    /// a tank is already open.
    func startTracking(levelL: Double) {
        guard current == nil else { return }
        let level = min(max(levelL, 0), tankSizeL)
        sessions.append(TankSession(id: UUID(), startDate: Date(), endDate: nil,
                                    fuelUsedL: 0, distanceKm: 0, tankSizeL: tankSizeL,
                                    startOdometerKm: odometerKm,
                                    startFuelL: level >= tankSizeL ? nil : level))
        lastTick = nil
        save()
    }

    /// After a full fill-up: compare the injector estimate with the litres
    /// actually burned over the group since the previous full fill-up, and
    /// nudge `injectorFlowCcMin` halfway toward the value that would have
    /// matched. Needs the app to have logged ≥80% of the group's km.
    private func calibrateIfPossible() {
        guard autoCalibrate else { return }
        var group: [TankSession] = []
        for s in sessions.reversed() where s.endDate != nil {
            if !group.isEmpty && s.closedFull { break }
            group.append(s)
        }
        let km = group.reduce(0) { $0 + $1.distanceKm }
        let litres = group.reduce(0) { $0 + $1.fuelUsedL }
        let estL = group.reduce(0) { $0 + ($1.estFuelL ?? 0) }
        let estKm = group.reduce(0) { $0 + ($1.estDistanceKm ?? 0) }
        guard km > 100, litres > 5, estL > 1, estKm > 0 else { return }
        let coverage = min(estKm / km, 1)
        guard coverage >= 0.8 else {
            DebugLog.shared.log(String(format: "Calibration skipped: logged %.0f%% of %.0f km", coverage * 100, km))
            return
        }
        // Fuel actually burned over the logged km ≈ litres × coverage.
        let ratio = litres * coverage / estL
        let old = injectorFlowCcMin
        injectorFlowCcMin = min(max(old * (1 + 0.5 * (ratio - 1)), 150), 350)
        func n(_ v: Double, _ d: Int = 0) -> String { v.formatted(.number.precision(.fractionLength(d))) }
        let date = Date().formatted(date: .numeric, time: .omitted)
        lastCalibration = String(localized: "\(date): \(n(old)) → \(n(injectorFlowCcMin)) cc/min (actual \(n(litres, 1)) L × \(n(coverage * 100))% vs estimated \(n(estL, 1)) L)")
        DebugLog.shared.log("Calibration " + (lastCalibration ?? ""))
    }

    /// Undo an accidental fill-up: drop the running session and reopen the
    /// previous tank so tracking continues where it left off.
    func deleteCurrentSession() {
        guard let idx = sessions.lastIndex(where: { $0.endDate == nil }) else { return }
        pendingFuelL = 0
        pendingKm = 0
        sessions.remove(at: idx)
        if let prev = sessions.indices.last {
            sessions[prev].endDate = nil
        }
        lastTick = nil
        save()
    }

    func deleteSession(_ session: TankSession) {
        sessions.removeAll { $0.id == session.id }
        save()
    }

    private func flushPending() {
        if let idx = sessions.lastIndex(where: { $0.endDate == nil }) {
            sessions[idx].fuelUsedL += pendingFuelL
            sessions[idx].distanceKm += pendingKm
            sessions[idx].estFuelL = (sessions[idx].estFuelL ?? 0) + pendingFuelL
            sessions[idx].estDistanceKm = (sessions[idx].estDistanceKm ?? 0) + pendingKm
        }
        if let odo = odometerKm, pendingKm > 0 { odometerKm = odo + pendingKm }
        pendingFuelL = 0
        pendingKm = 0
    }

    /// Best consumption estimate from real data: this tank once it has some
    /// km, else the average of closed full-to-full groups. nil without data.
    var estimatedKmPerL: Double? {
        if let cur = current, let avg = cur.avgKmPerL, cur.distanceKm > 20 {
            return avg
        }
        // Group averages: per-session km/L is noise when fill-ups are partial.
        let closedAvgs = history.compactMap { groupKmPerL(for: $0)?.kmPerL }
        return closedAvgs.isEmpty ? nil : closedAvgs.reduce(0, +) / Double(closedAvgs.count)
    }

    /// Best consumption estimate available, for odometer corrections.
    private func bestKnownKmPerL() -> Double {
        estimatedKmPerL ?? 10   // ballpark for a D16Y8 until real data exists
    }

    /// Sets/corrects the odometer. Driving done without the app (positive delta)
    /// is charged to the running tank using the best known km/L, so the
    /// remaining-fuel estimate follows reality.
    func setOdometer(_ newKm: Double) {
        guard newKm >= 0 else { return }
        let delta = odometerKm.map { newKm - $0 }
        odometerKm = newKm

        if let delta, delta > 0,
           let idx = sessions.lastIndex(where: { $0.endDate == nil }) {
            let kmPerL = bestKnownKmPerL()
            sessions[idx].distanceKm += delta
            sessions[idx].fuelUsedL += delta / kmPerL
            DebugLog.shared.log(String(format: "Odometer +%.0f km off-app → +%.2f L burned (%.1f km/L)",
                                       delta, delta / kmPerL, kmPerL))
        }
        save()
    }

    /// Integrate consumption/distance. Call on every live data update.
    func tick(rpm: Double, injMs: Double?, speedKmh: Double) {
        let now = Date()
        defer { lastTick = now }
        guard let last = lastTick else { return }
        let dt = now.timeIntervalSince(last)
        // Long gap = app/car was off; don't extrapolate across it.
        guard dt > 0, dt < 5 else { return }
        guard let idx = sessions.lastIndex(where: { $0.endDate == nil }) else { return }

        if rpm > 0, let injMs, injMs > 0 {
            let pulsesPerMin = rpm / 2
            let cylinders = Double(VehicleStore.shared.profile.cylinders)
            let ccPerMin = injectorFlowCcMin * cylinders * (pulsesPerMin * injMs / 60_000)
            pendingFuelL += ccPerMin / 60 * dt / 1000
        }
        pendingKm += speedKmh * dt / 3600

        // Mutating `sessions` fires objectWillChange; keep that to ~1 Hz so the
        // dashboard isn't re-rendered on every ECU frame.
        if now.timeIntervalSince(lastPublish) >= 1 {
            lastPublish = now
            sessions[idx].fuelUsedL += pendingFuelL
            sessions[idx].distanceKm += pendingKm
            sessions[idx].estFuelL = (sessions[idx].estFuelL ?? 0) + pendingFuelL
            sessions[idx].estDistanceKm = (sessions[idx].estDistanceKm ?? 0) + pendingKm
            if let odo = odometerKm { odometerKm = odo + pendingKm }
            pendingFuelL = 0
            pendingKm = 0
        }

        unsavedSeconds += dt
        if unsavedSeconds > 20 {
            save()
        }
    }

    func save() {
        unsavedSeconds = 0
        flushPending()
        if let data = try? JSONEncoder().encode(sessions) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let loaded = try? JSONDecoder().decode([TankSession].self, from: data) else { return }
        sessions = loaded
    }
}

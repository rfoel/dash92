import Foundation
import CoreMotion
import Combine

struct PerfRun: Codable, Identifiable {
    let id: UUID
    let date: Date
    let kind: Kind
    let seconds: Double
    let meters: Double
    let maxG: Double

    enum Kind: String, Codable {
        case accel0to100
        case brake100to0
    }
}

/// Measures 0→100 km/h, 100→0 braking and live G-force.
/// Speed comes from the ECU (10 Hz); G from the phone's accelerometer.
@MainActor
final class PerformanceMeter: ObservableObject {
    enum Phase: Equatable {
        case idle
        case armedAccel      // waiting for standstill launch
        case runningAccel(started: Date)
        case armedBrake      // waiting to reach 100 then brake to 0
        case runningBrake(started: Date)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveG: (x: Double, y: Double) = (0, 0)
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var runs: [PerfRun] = []

    private let motion = CMMotionManager()
    private var speedCancellable: AnyCancellable?
    private var lastSpeed = 0.0
    private var lastSample = Date()
    private var distanceM = 0.0
    private var maxG = 0.0
    private let runsKey = "perf.runs"

    var best0to100: PerfRun? {
        runs.filter { $0.kind == .accel0to100 }.min { $0.seconds < $1.seconds }
    }
    var bestBrake: PerfRun? {
        runs.filter { $0.kind == .brake100to0 }.min { $0.meters < $1.meters }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: runsKey),
           let loaded = try? JSONDecoder().decode([PerfRun].self, from: data) {
            runs = loaded
        }
    }

    func start(ecu: ECUManager) {
        guard speedCancellable == nil else { return }
        speedCancellable = ecu.$data
            .map(\.speedKmh)
            .sink { [weak self] speed in
                self?.processSpeed(speed)
            }
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 1.0 / 30.0
            motion.startDeviceMotionUpdates(to: .main) { [weak self] dm, _ in
                guard let self, let dm else { return }
                self.liveG = Self.carFrameG(dm)
                let g = sqrt(pow(self.liveG.x, 2) + pow(self.liveG.y, 2))
                if self.phase != .idle { self.maxG = max(self.maxG, g) }
            }
        }
    }

    func stop() {
        speedCancellable?.cancel()
        speedCancellable = nil
        motion.stopDeviceMotionUpdates()
        phase = .idle
    }

    func armAccel() {
        resetRun()
        phase = .armedAccel
    }

    func armBrake() {
        resetRun()
        phase = .armedBrake
    }

    func cancel() {
        resetRun()
        phase = .idle
    }

    private func resetRun() {
        distanceM = 0
        maxG = 0
        elapsed = 0
    }

    private func processSpeed(_ speed: Double) {
        let now = Date()
        let dt = now.timeIntervalSince(lastSample)
        lastSample = now
        guard dt > 0, dt < 1 else { lastSpeed = speed; return }

        switch phase {
        case .armedAccel:
            if lastSpeed < 0.5 && speed >= 0.5 {
                phase = .runningAccel(started: now)
                distanceM = 0
                maxG = 0
            }
        case .runningAccel(let started):
            elapsed = now.timeIntervalSince(started)
            distanceM += speed / 3.6 * dt
            if speed >= 100 {
                finish(.accel0to100, started: started, now: now)
            } else if speed < 0.5 && elapsed > 3 {
                phase = .armedAccel   // stalled/aborted launch, re-arm
            }
        case .armedBrake:
            if lastSpeed >= 100 && speed < 100 {
                phase = .runningBrake(started: now)
                distanceM = 0
                maxG = 0
            }
        case .runningBrake(let started):
            elapsed = now.timeIntervalSince(started)
            distanceM += speed / 3.6 * dt
            if speed < 0.5 {
                finish(.brake100to0, started: started, now: now)
            } else if speed >= 100 {
                phase = .armedBrake   // sped back up, re-arm
            }
        case .idle:
            break
        }
        lastSpeed = speed
    }

    /// Projects device acceleration onto the car's axes using gravity, so the
    /// mount orientation (portrait, landscape, tilted) doesn't matter — only
    /// that the screen faces the driver. Returns (x: lateral, y: longitudinal),
    /// with y negative under forward acceleration (dot moves down = pushed back).
    private static func carFrameG(_ dm: CMDeviceMotion) -> (x: Double, y: Double) {
        let g = dm.gravity              // device-frame unit-ish vector, points down
        let a = dm.userAcceleration     // device-frame, gravity removed

        // Car "rearward" = screen normal (+Z) projected onto the horizontal plane.
        var fx = 0 - g.x * g.z
        var fy = 0 - g.y * g.z
        var fz = 1 - g.z * g.z
        let fLen = sqrt(fx * fx + fy * fy + fz * fz)
        guard fLen > 0.2 else {
            // Screen facing straight up/down (flat phone): fall back to raw XY.
            return (a.x, a.y)
        }
        fx /= fLen; fy /= fLen; fz /= fLen

        // Lateral axis = gravity × rearward (horizontal, perpendicular to travel).
        let lx = g.y * fz - g.z * fy
        let ly = g.z * fx - g.x * fz
        let lz = g.x * fy - g.y * fx

        let longitudinal = a.x * fx + a.y * fy + a.z * fz   // + = braking (pushed forward)
        let lateral = a.x * lx + a.y * ly + a.z * lz
        return (lateral, longitudinal)
    }

    private func finish(_ kind: PerfRun.Kind, started: Date, now: Date) {
        let run = PerfRun(id: UUID(), date: now, kind: kind,
                          seconds: now.timeIntervalSince(started),
                          meters: distanceM, maxG: maxG)
        runs.append(run)
        if let data = try? JSONEncoder().encode(runs) {
            UserDefaults.standard.set(data, forKey: runsKey)
        }
        phase = .idle
    }
}

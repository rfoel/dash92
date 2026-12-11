import AVFoundation
import UIKit
import UserNotifications

/// Sine-wave beeper on an AVAudioEngine with a .playback session, so alerts
/// sound even with the ringer switch on silent (system sounds don't).
final class Beeper {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let sampleRate = 44_100.0

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode,
                       format: AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        try? engine.start()
        player.play()
    }

    func beep(frequency: Double, duration: Double, times: Int = 1, gap: Double = 0.08) {
        if !engine.isRunning {
            try? engine.start()
            player.play()
        }
        for i in 0..<times {
            if let buffer = toneBuffer(frequency: frequency, duration: duration) {
                player.scheduleBuffer(buffer)
            }
            if i < times - 1, let silence = toneBuffer(frequency: 0, duration: gap) {
                player.scheduleBuffer(silence)
            }
        }
    }

    private func toneBuffer(frequency: Double, duration: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return nil }
        let frames = AVAudioFrameCount(duration * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        let attack = min(0.01 * sampleRate, Double(frames) / 4)
        for i in 0..<Int(frames) {
            // Short attack/release envelope so the beep doesn't click.
            let env = min(1.0, min(Double(i) / attack, Double(Int(frames) - i) / attack))
            samples[i] = Float(sin(2 * .pi * frequency * Double(i) / sampleRate) * 0.6 * env)
        }
        return buffer
    }
}

/// Watches live data and fires audio alerts:
/// overheat (repeating), shift light (once per pull), low fuel (once per tank).
@MainActor
final class AlertCenter {
    private let beeper = Beeper()

    private var lastOverheatBeep: Date?
    private var shiftArmed = true
    private var lowFuelArmed = true

    private let overheatECT = 105.0
    private let lowFuelL = 5.0
    private let lowFuelRearmL = 7.0

    func evaluate(_ d: ECUData, fuelRemainingL: Double?) {
        // Overheat: triple high beep every 10s while hot.
        if let ect = d.ectC, ect > overheatECT {
            if lastOverheatBeep.map({ Date().timeIntervalSince($0) > 10 }) ?? true {
                lastOverheatBeep = Date()
                beeper.beep(frequency: 880, duration: 0.18, times: 3)
            }
        } else {
            lastOverheatBeep = nil
        }

        // Shift light: one beep per pull, re-arms 500 rpm below the set point.
        let shiftRPM = VehicleStore.shared.profile.shiftLightRpm
        if d.rpm >= shiftRPM {
            if shiftArmed {
                shiftArmed = false
                beeper.beep(frequency: 1400, duration: 0.12, times: 2, gap: 0.04)
            }
        } else if d.rpm < shiftRPM - 500 {
            shiftArmed = true
        }

        // Low fuel: one long beep per tank, re-arms after refuelling.
        if let remaining = fuelRemainingL {
            if remaining < lowFuelL {
                if lowFuelArmed {
                    lowFuelArmed = false
                    beeper.beep(frequency: 620, duration: 0.5, times: 2, gap: 0.15)
                }
            } else if remaining > lowFuelRearmL {
                lowFuelArmed = true
            }
        }
    }
}

/// Posts dashboard notices (overheating, misfire, battery, low fuel, check
/// engine) as local notifications while the app runs in the background —
/// e.g. phone locked in a mount while a trip records. In the foreground the
/// banner on the dashboard is enough.
@MainActor
final class NoticeNotifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(kind: String, text: String, critical: Bool) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = critical ? String(localized: "Engine warning") : "Dash92"
        content.body = text
        content.sound = .default
        // Not .timeSensitive: that needs an entitlement personal teams can't get.
        content.interruptionLevel = .active
        // One per kind: a repeat replaces the previous one instead of stacking.
        let request = UNNotificationRequest(identifier: "notice-\(kind)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func clear(kind: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["notice-\(kind)"])
    }
}

import SwiftUI

extension Color {
    /// App accent. The car is Granada Black Pearl (NH-503P); black would vanish
    /// against the dark UI, so the accent is a steel grey.
    nonisolated static let brand = Color(hex: 0x5C6573)

    nonisolated init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

import SwiftUI

extension Color {
    /// App accent for the Granada Black theme: monochrome steel that keeps
    /// ~10:1 contrast against the background in both appearances (light steel
    /// on dark, dark slate on light). Prominent buttons tinted with it need
    /// `brandLabel` text.
    nonisolated static let brand = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(hex: 0xB8BEC7) : UIColor(hex: 0x3A3F47) })

    /// Dashboard background while VTEC is engaged.
    nonisolated static let vtecRed = Color(hex: 0x9E0B14)

    /// Text on a `brand` fill (the background colour, so it inverts too).
    nonisolated static let brandLabel = Color(UIColor.systemBackground)

    nonisolated init(hex: UInt32) {
        self.init(uiColor: UIColor(hex: hex))
    }
}

extension UIColor {
    nonisolated convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

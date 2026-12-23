import AppKit
import SwiftUI

extension PinaxPalette {
  public enum Devices {
    /// The pairing code, alike in both appearances: a reader wants dark
    /// modules on a light card, at least 7:1.
    static let codeInkValues = [RGBA(hex: 0x05505e), RGBA(hex: 0x2b5a3a)]
    static let codeCardValue = RGBA(hex: 0xfbf8ee)

    /// The deep teal and green the ink runs between.
    public static let codeInk = codeInkValues.map { Color(nsColor: $0.nsColor) }
    /// A warm off-white.
    public static let codeCard = Color(nsColor: codeCardValue.nsColor)

    /// A phone's row under the pointer.
    public static let rowHover = dynamic("rowHover") {
      $0 ? RGBA(255, 255, 255, 0.04) : RGBA(0, 0, 0, 0.03)
    }

    /// The drawn Mac and iPhone: their bodies and their screens.
    static let markBody = dynamic("markBody") { RGBA(hex: $0 ? 0x928374 : 0x665c54) }
    static let markScreen = dynamic("markScreen") { RGBA(hex: $0 ? 0x32302f : 0xfbf1c7) }

    private static func dynamic(_ name: String, _ value: @escaping @Sendable (Bool) -> RGBA) -> Color {
      Color(
        nsColor: NSColor(name: "pinax.devices.\(name)") { appearance in
          value(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
        })
    }
  }
}

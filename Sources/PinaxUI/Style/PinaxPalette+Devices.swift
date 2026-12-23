import SwiftUI

extension PinaxPalette {
  /// The pairing code, alike in both appearances: a reader wants dark modules
  /// on a light card, at least 7:1.
  public enum Devices {
    static let codeInkValues = [RGBA(hex: 0x05505e), RGBA(hex: 0x2b5a3a)]
    static let codeCardValue = RGBA(hex: 0xfbf8ee)

    /// The deep teal and green the ink runs between.
    public static let codeInk = codeInkValues.map { Color(nsColor: $0.nsColor) }
    /// A warm off-white.
    public static let codeCard = Color(nsColor: codeCardValue.nsColor)
  }
}

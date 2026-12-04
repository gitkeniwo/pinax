import AppKit
import SwiftUI

extension PinaxPalette {
  /// Colours for the gallery filter bar's capsules, active tinting, and badges.
  public enum FilterBar {
    /// Inactive capsule ground: `PinaxPalette.grp`.
    public static let capsuleGround = PinaxPalette.grp

    /// Active (non-default) capsule ground: `PinaxPalette.soft`.
    public static let activeGround = PinaxPalette.soft

    /// Active capsule hairline border.
    public static let activeStroke = Color(
      nsColor: dynamic("pinax.filterBar.activeStroke") { dark in
        dark ? RGBA(0x83, 0xa5, 0x98, 0.45) : RGBA(0x3d, 0x7c, 0x80, 0.45)
      })

    /// Active capsule value and icon ink (`PinaxPalette.accent`).
    public static let activeInk = PinaxPalette.accent

    /// `Aa` badge ground inside the `Match` capsule when Match case is enabled.
    public static let caseBadgeGround = Color(
      nsColor: dynamic("pinax.filterBar.caseBadgeGround") { dark in
        dark ? RGBA(0x83, 0xa5, 0x98, 0.22) : RGBA(0x3d, 0x7c, 0x80, 0.18)
      })

    /// Active filter count badge fill in the compact `Filters` button.
    public static let countBadgeFill = PinaxPalette.accentFill

    /// Up/down indicator pill inside filter capsules.
    public static let indicatorGround = PinaxPalette.Settings.popUpIndicator

    private static func dynamic(
      _ name: String, _ value: @escaping @Sendable (Bool) -> RGBA
    ) -> NSColor {
      NSColor(name: NSColor.Name(name)) { appearance in
        value(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
      }
    }
  }
}

import AppKit
import SwiftUI

// The inspector's own colours.
extension PinaxPalette {
  /// The Projects row's "1 live" dot (gruvbox's aqua: #689d6a light / #8ec07c dark).
  static func live(dark: Bool) -> RGBA {
    value(.aqua, dark: dark)
  }

  public static let liveDot = Color(
    nsColor: NSColor(name: NSColor.Name("pinax.live")) { appearance in
      live(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
    })
}

// Scheme B grouped floating cards & controls in the Library Inspector.
extension PinaxPalette {
  private static func inspectorDynamic(
    _ name: String, _ value: @escaping @Sendable (Bool) -> RGBA
  ) -> Color {
    Color(
      nsColor: NSColor(name: NSColor.Name(name)) { appearance in
        value(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
      })
  }

  static func inspectorCardValue(dark: Bool) -> RGBA {
    dark ? RGBA(255, 255, 255, 0.055) : RGBA(255, 255, 255, 0.42)
  }

  static func inspectorCardRingValue(dark: Bool) -> RGBA {
    dark ? RGBA(255, 255, 255, 0.085) : RGBA(0, 0, 0, 0.07)
  }

  static func inspectorCardDividerValue(dark: Bool) -> RGBA {
    dark ? RGBA(255, 255, 255, 0.07) : RGBA(0, 0, 0, 0.06)
  }

  /// Grouped floating card surface over `SidebarMaterialBackground`.
  public static let inspectorCard = inspectorDynamic("pinax.inspector.card") {
    inspectorCardValue(dark: $0)
  }

  /// Grouped card 0.5 pt hairline outer stroke.
  public static let inspectorCardRing = inspectorDynamic("pinax.inspector.cardRing") {
    inspectorCardRingValue(dark: $0)
  }

  /// 0.5 pt hairline divider between rows inside a grouped card.
  public static let inspectorCardDivider = inspectorDynamic("pinax.inspector.cardDivider") {
    inspectorCardDividerValue(dark: $0)
  }

  /// Recessed field ground inside a card (e.g. Tag Composer).
  public static let inspectorFieldCard = inspectorDynamic("pinax.inspector.fieldCard") {
    $0 ? RGBA(0, 0, 0, 0.22) : RGBA(0, 0, 0, 0.035)
  }

  /// Hairline border for recessed fields inside a card.
  public static let inspectorFieldLine = inspectorDynamic("pinax.inspector.fieldLine") {
    $0 ? RGBA(255, 255, 255, 0.10) : RGBA(0, 0, 0, 0.11)
  }

  /// Subtle 0.5 pt hairline border around the preview thumbnail.
  public static let inspectorPreviewRing = inspectorDynamic("pinax.inspector.previewRing") {
    $0 ? RGBA(255, 255, 255, 0.10) : RGBA(0, 0, 0, 0.06)
  }

  /// Subtle 0.5 pt border around split copy & icon action buttons.
  public static let inspectorButtonRing = inspectorDynamic("pinax.inspector.buttonRing") {
    $0 ? RGBA(255, 255, 255, 0.07) : RGBA(0, 0, 0, 0.065)
  }

  /// 0.5 pt internal divider inside the split copy button.
  public static let inspectorButtonSep = inspectorDynamic("pinax.inspector.buttonSep") {
    $0 ? RGBA(255, 255, 255, 0.10) : RGBA(0, 0, 0, 0.09)
  }

  /// Hover fill for inspector action buttons.
  public static let inspectorButtonHover = inspectorDynamic("pinax.inspector.buttonHover") {
    $0 ? RGBA(255, 255, 255, 0.13) : RGBA(0, 0, 0, 0.095)
  }

  /// Soft orange tint behind the S3 size pill when an image is large (≥ 1 MB).
  public static let inspectorLargeStatFill = inspectorDynamic("pinax.inspector.largeStatFill") { dark in
    let orange = value(.orange, dark: dark)
    return RGBA(orange.r, orange.g, orange.b, dark ? 0.18 : 0.14)
  }

  /// Soft red tint behind the active Favorite heart button.
  public static let inspectorFavOnFill = inspectorDynamic("pinax.inspector.favOnFill") { dark in
    let red = value(.red, dark: dark)
    return RGBA(red.r, red.g, red.b, dark ? 0.16 : 0.14)
  }

  /// Subtle 0.5 pt inner border around the 7-color `LabelBand`.
  public static let inspectorLabelBandRing = inspectorDynamic("pinax.inspector.labelBandRing") {
    $0 ? RGBA(255, 255, 255, 0.12) : RGBA(0, 0, 0, 0.14)
  }

  /// Neutral solid placeholder ground for uncached missing objects.
  public static let missingPlaceholderFill = inspectorDynamic("pinax.bucket.missingPlaceholder") {
    $0 ? RGBA(hex: 0x2c2c2e) : RGBA(hex: 0xd8d8dc)
  }

  /// Red "Gone" badge fill on Bucket ▸ Missing Objects tiles and inspector previews.
  public static let goneBadgeFill = inspectorDynamic("pinax.bucket.goneBadge") {
    $0 ? RGBA(hex: 0xe54840) : RGBA(hex: 0xd93a30)
  }
}

// The inspector's text fields: white 75 % over a 0.5 pt black 14 % line in
// the light appearance, black 20 % under white 14 % in the dark.
extension PinaxPalette {
  static func field(dark: Bool) -> RGBA {
    dark ? RGBA(0, 0, 0, 0.20) : RGBA(255, 255, 255, 0.75)
  }

  static func fieldLine(dark: Bool) -> RGBA {
    dark ? RGBA(255, 255, 255, 0.14) : RGBA(0, 0, 0, 0.14)
  }

  public static let fieldGround = Color(
    nsColor: NSColor(name: NSColor.Name("pinax.field")) { appearance in
      field(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
    })

  public static let fieldLine = Color(
    nsColor: NSColor(name: NSColor.Name("pinax.fieldLine")) { appearance in
      fieldLine(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).nsColor
    })
}

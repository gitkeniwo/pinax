import SwiftUI

/// Settings ▸ Drop Zone ▸ Look ▸ Transparency as the panel draws it: how
/// strong the panel's tint and the cards' fill are against the standard
/// look. Nothing else changes, so text, icons and the bottom pills stay as
/// they are. With Reduce Transparency the standard look holds.
struct DropZoneGlass: Equatable, Sendable {
  var panel: Double = 1
  var card: Double = 1

  static let standard = DropZoneGlass()
  /// The most a card's fill may reach at rest; under the pointer it may go
  /// to solid.
  static let cardCap = 0.95

  init() {}

  init(transparency: Int, reduceTransparency: Bool) {
    guard !reduceTransparency else { return }
    (panel, card) = DropZoneTransparency.factors(transparency)
  }
}

extension EnvironmentValues {
  /// Set by each zone's view for its cards.
  @Entry var dropZoneGlass = DropZoneGlass.standard
}

extension DropZonePalette {
  /// The palette with the panel's tint and the cards' fill at `glass`'s
  /// strength. A hovered card stays as much brighter than one at rest as
  /// it is in the standard look.
  func glass(_ glass: DropZoneGlass) -> DropZonePalette {
    guard glass != .standard else { return self }
    var palette = self
    let env = EnvironmentValues()
    let rest = Double(cardFill.resolve(in: env).opacity)
    let lift = Double(cardHoverFill.resolve(in: env).opacity) - rest
    let scaledRest = min(rest * glass.card, DropZoneGlass.cardCap)
    let panelOpacity = Double(panelTint.resolve(in: env).opacity)
    palette.panelTint = Self.color(panelTint, opacity: min(panelOpacity * glass.panel, 1), in: env)
    palette.cardFill = Self.color(cardFill, opacity: scaledRest, in: env)
    palette.cardHoverFill = Self.color(cardHoverFill, opacity: min(scaledRest + lift, 1), in: env)
    return palette
  }

  /// The panel's tint at `opacity`, keeping its hue: the edge bands' wash.
  func panelTint(opacity: Double) -> Color {
    Self.color(panelTint, opacity: opacity, in: EnvironmentValues())
  }

  private static func color(_ color: Color, opacity: Double, in env: EnvironmentValues) -> Color {
    var resolved = color.resolve(in: env)
    resolved.opacity = Float(opacity)
    return Color(resolved)
  }
}

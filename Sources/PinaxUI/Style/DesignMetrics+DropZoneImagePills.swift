import CoreGraphics

/// The pills on a Shelf thumbnail are the List card's pills on the picture:
/// the List's icon buttons and format chip (`cardGlyph…`, `formatPill…`),
/// the panel's pill rounding, and one dark glass for all of them.
extension DesignMetrics.dropZone {
  /// The action bar's rounding: the panel's other pills'.
  static var imagePillRadius: CGFloat { pillRadius }
  /// The action bar's buttons are the List card's icon row; the bar is
  /// 1 pt past them, as the List's hover capsule.
  static var imagePillButtonGap: CGFloat { cardButtonGap }
  static var imagePillPadding: CGFloat { actionCapsulePadding }
  /// 6 pt inside the picture's edges.
  static let imagePillInset: CGFloat = 6
  /// Room the format pill leaves for the switch or the × across from it.
  static let imagePillReserve: CGFloat = 44
  /// The Review switch's capsule: the format pill's height, 3 pt round the
  /// switch.
  static let imageSwitchPadding: CGFloat = 3
  /// The glass: the picture blurred 10 pt under a 32 % dark scrim, a
  /// white hairline at 18 %, and a shadow 2 pt down, 6 pt soft, at 28 %.
  static let imageGlassBlur: CGFloat = 10
  static let imageGlassScrim: Double = 0.32
  static let imageGlassRim: Double = 0.18
  static let imageGlassShadowRadius: CGFloat = 6
  static let imageGlassShadowOffset: CGFloat = 2
  static let imageGlassShadowOpacity: Double = 0.28
}

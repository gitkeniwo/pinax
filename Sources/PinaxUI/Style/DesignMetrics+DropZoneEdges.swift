import CoreGraphics

extension DesignMetrics.dropZone {
  /// The cards scroll under the header and the bottom pills. The list's
  /// content starts below the header (8 + 26 + 6 pt) and ends above the
  /// pills (8 + 26 + 6 pt), or 8 pt up where nothing floats at the bottom,
  /// so the first and last cards sit clear of the bars at the ends.
  static let listTopMargin: CGFloat = panelTopInset + headerHeight + headerGap
  static let listBarMargin: CGFloat = panelBottomInset + barHeight + barTop

  /// The progressive blur over the cards at the panel's edges: σ 8 pt at
  /// the edge, easing to 0 over 52 pt at the top and 64 pt at the bottom.
  static let edgeBlurRadius: CGFloat = 8
  static let edgeTopBand: CGFloat = 52
  static let edgeBottomBand: CGFloat = 64
  /// How far the blur reads, in σ: the layer grows by this much along each
  /// pass's axis and no more.
  static let edgeBlurReach: CGFloat = 2.5
  /// The longest step between two of the blur's samples; a wider blur takes
  /// more samples, never coarser ones.
  static let edgeBlurStep: CGFloat = 1
  /// At the edge the blurred cards gain 15 % saturation, so they keep
  /// their colour instead of greying.
  static let edgeBlurSaturation: Double = 0.15
  /// The panel-tint wash over each band: clear over its inner 30 %, then
  /// rising to 22 % at the edge (to solid with Reduce Transparency).
  static let edgeTintStart: CGFloat = 0.3
  static let edgeTintOpacity: Double = 0.22
}

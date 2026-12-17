import CoreGraphics

extension DesignMetrics.dropZone {
  /// The cards scroll under the header and the bottom pills. The list's
  /// content starts below the header (8 + 26 + 6 pt) and ends above the
  /// pills (8 + 26 + 6 pt), or 8 pt up where nothing floats at the bottom,
  /// so the first and last cards sit clear of the bars at the ends.
  static let listTopMargin: CGFloat = panelTopInset + headerHeight + headerGap
  static let listBarMargin: CGFloat = panelBottomInset + barHeight + barTop
  /// Above Review's two rows of pills (66 pt) the list ends 72 pt up.
  static let listReviewMargin: CGFloat = reviewBarHeight + barTop

  /// The progressive blur over the cards at the panel's edges: σ 8 pt from
  /// the edge to the bar's centre line, then easing to 0 by the line where
  /// the bar ends and the list begins. The first and last cards, at rest
  /// at the ends of the list, are clear of it.
  static let edgeBlurRadius: CGFloat = 8
  static let edgeTopFull: CGFloat = panelTopInset + headerHeight / 2
  static let edgeTopClear: CGFloat = listTopMargin
  static let edgeBottomFull: CGFloat = panelBottomInset + barHeight / 2
  static let edgeBottomClear: CGFloat = listBarMargin
  /// Under Review's two rows: full to the upper row's centre line (53 pt),
  /// clear by the bar's top (72 pt).
  static let edgeReviewFull: CGFloat = panelBottomInset + barHeight + barGap + barHeight / 2
  static let edgeReviewClear: CGFloat = listReviewMargin
  /// How far the blur reads, in σ: the layer grows by this much along each
  /// pass's axis and no more.
  static let edgeBlurReach: CGFloat = 2.5
  /// The longest step between two of the blur's samples; a wider blur takes
  /// more samples, never coarser ones.
  static let edgeBlurStep: CGFloat = 1
  /// At the edge the blurred cards gain 15 % saturation, so they keep
  /// their colour instead of greying.
  static let edgeBlurSaturation: Double = 0.15
  /// The panel-tint wash over each band follows the blur: 22 % up to the
  /// bar's centre line (solid with Reduce Transparency), clear by the line
  /// where the list begins.
  static let edgeTintOpacity: Double = 0.22
}

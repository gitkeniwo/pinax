import CoreGraphics

extension DesignMetrics {
  /// Layout metrics for the gallery filter bar and its capsules.
  public enum filterBar {
    public static let spacing: CGFloat = 6
    public static let controlHeight: CGFloat = 22
    public static let cornerRadius: CGFloat = 6

    public static let searchMinWidth: CGFloat = 150
    public static let searchLeadingPadding: CGFloat = 8
    public static let searchTrailingPadding: CGFloat = 6
    public static let searchInnerSpacing: CGFloat = 6

    public static let capsuleLeadingPadding: CGFloat = 8
    public static let capsuleTrailingPadding: CGFloat = 3
    public static let capsuleSpacing: CGFloat = 4
    public static let activeStrokeWidth: CGFloat = 0.5

    public static let indicatorWidth: CGFloat = 16
    public static let indicatorHeight: CGFloat = 18
    public static let indicatorRadius: CGFloat = 4
    public static let indicatorGlyphSize: CGFloat = 9.5

    public static let caseBadgeHorizontalPadding: CGFloat = 3
    public static let caseBadgeVerticalPadding: CGFloat = 1
    public static let caseBadgeRadius: CGFloat = 3

    public static let countBadgeMinWidth: CGFloat = 15
    public static let countBadgeHeight: CGFloat = 15
    public static let countBadgeHorizontalPadding: CGFloat = 4
  }
}

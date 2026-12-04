import CoreGraphics

// The Library inspector for a selection of two or more images.

extension DesignMetrics {
  /// The thumbnail grid, its pills and batch buttons, the Optimize row and
  /// its popover. The numbers are the canvas's inline CSS values.
  public enum librarySelection {
    /// Three columns of 62 pt tiles, 6 apart.
    public static let gridColumns = 3
    public static let gridSpacing: CGFloat = 6
    public static let tileHeight: CGFloat = 62
    /// The "+N" tile's figure.
    public static let moreFontSize: CGFloat = 13
    /// The two pills and the three buttons: 6 apart, the buttons 26 high.
    public static let rowSpacing: CGFloat = 6
    public static let buttonHeight: CGFloat = 26
    /// Add to Project… is half again as wide as its neighbours.
    public static let projectButtonWeight: CGFloat = 1.5
    /// A Folders or Used In row of the compact cards.
    public static let compactRowVerticalPadding: CGFloat = 5.5
    public static let compactRowSpacing: CGFloat = 7
    /// The Optimize row: 30 high, a 16 pt grey square with a sparkle.
    public static let optimizeRowMinHeight: CGFloat = 30
    public static let chevronGlyph: CGFloat = 11

    /// The popover: 310 wide, 16 in, 10 between its blocks.
    public static let popoverWidth: CGFloat = 310
    public static let popoverPadding: CGFloat = 16
    public static let popoverSpacing: CGFloat = 10
    /// The result box: 9 × 11 in, corner 8.
    public static let resultVerticalPadding: CGFloat = 9
    public static let resultHorizontalPadding: CGFloat = 11
    public static let resultRadius: CGFloat = 8
    public static let resultTitleSize: CGFloat = 15
    /// The saved-bytes pill beside the result's title.
    public static let pillHorizontalPadding: CGFloat = 6
    public static let pillVerticalPadding: CGFloat = 1.5
    public static let pillFillOpacity: Double = 0.16
  }
}

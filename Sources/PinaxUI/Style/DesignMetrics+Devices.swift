import CoreGraphics

extension DesignMetrics {
  /// Settings ▸ Devices.
  public enum devices {
    /// A phone's tile, and the column a step's number sits in.
    public static let tileSize: CGFloat = 28
    /// What belongs to a phone or a step starts under its name.
    public static let detailIndent = tileSize + DesignMetrics.settings.rowSpacing
    public static let chevronWidth: CGFloat = 12
    public static let stepNumberSize: CGFloat = 20
    /// A phone's name in its details.
    public static let nameFieldWidth: CGFloat = 220

    /// The pairing code's card. A phone reads a long code from here: 125
    /// modules with the light border still get 3 pt each.
    public static let codeCardSize: CGFloat = 400
    public static let codeCardRadius: CGFloat = 20
    /// The app's symbol in the clear square in the code's middle.
    public static let codeMarkRatio: CGFloat = 0.78
    public static let hiddenSymbolSize: CGFloat = 28
    public static let pagePadding = DesignMetrics.spacing.xl
    public static let pairedTileSize: CGFloat = 56

    /// The Mac and iPhone over the page before syncing is set up.
    public static let markWidth: CGFloat = 148
    public static let markHeight: CGFloat = 92
    public static let welcomeTextMaxWidth: CGFloat = 340
    public static let welcomeTopPadding = DesignMetrics.spacing.l
  }
}

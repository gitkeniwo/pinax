import CoreGraphics

extension DesignMetrics {
  /// Adding a backend, in the main window and as the New Backend sheet.
  public enum setup {
    public static let columnWidth: CGFloat = 480
    public static let spacing = DesignMetrics.spacing.m
    public static let sheetPadding = DesignMetrics.spacing.xl
    public static let sheetWidth = columnWidth + 2 * sheetPadding
    public static let columnInset = DesignMetrics.spacing.l
    public static let fieldWidth: CGFloat = 300
    /// The narrowest window leaves a field this.
    public static let fieldMinWidth: CGFloat = 100
    public static let fieldNoteSpacing = DesignMetrics.spacing.xs
    public static let titleSpacing: CGFloat = 2
    public static let markSize: CGFloat = 16
    public static let startButtonWidth: CGFloat = 208
    public static let startButtonSpacing = DesignMetrics.spacing.s
    /// The page that says why no library is open.
    public static let notOpenTextMaxWidth: CGFloat = 360
    /// The folded Name line and the check's footnote sit a little in.
    public static let noteInset: CGFloat = 2
  }
}

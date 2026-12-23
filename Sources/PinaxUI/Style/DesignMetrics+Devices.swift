import CoreGraphics

extension DesignMetrics {
  /// Settings ▸ Devices and its sheets.
  public enum devices {
    /// The pairing code's card. A phone reads a long code from here: 125
    /// modules with the light border still get 3 pt each.
    public static let codeCardSize: CGFloat = 420
    public static let codeCardRadius: CGFloat = 28
    /// The app's symbol in the clear square in the code's middle.
    public static let codeMarkRatio: CGFloat = 0.78
    public static let hiddenSymbolSize: CGFloat = 28
    /// A phone's name in its details.
    public static let nameFieldWidth: CGFloat = 220
  }
}

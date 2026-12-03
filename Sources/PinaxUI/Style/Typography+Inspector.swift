import SwiftUI

// The inspector's roles, its sizes read as the macOS text style of that
// size (body 13, callout 12, subheadline 11, caption 10).
extension View {
  /// The inspector header's file name (canvas 13.5 bold: body, within 1 pt).
  public func pinaxInspectorTitle() -> some View {
    font(.body.weight(.bold))
  }

  /// A band's key ("Source:", canvas 12, secondary grey).
  public func pinaxFieldKey() -> some View {
    font(.callout)
      .foregroundStyle(.secondary)
  }

  /// A band's value (canvas 12).
  public func pinaxFieldValue() -> some View {
    font(.callout)
  }

  /// The link's file name (canvas 12, weight 500).
  public func pinaxLinkName() -> some View {
    font(.callout.weight(.medium))
  }

  /// The link's "host › path" (canvas 11, tertiary grey).
  public func pinaxLinkPath() -> some View {
    font(.subheadline)
      .foregroundStyle(.tertiary)
  }

  /// The format pop-up's name (canvas 11.5).
  public func pinaxPopupLabel() -> some View {
    font(.subheadline)
  }

  /// "+ Add tag…" (canvas 11.5: subheadline, within 1 pt).
  public func pinaxTagField() -> some View {
    font(.subheadline)
  }

  /// S4 metadata strip left figure (file size): 11.5 pt medium, or semibold orange when large.
  public func pinaxInspectorMetaSize(isLarge: Bool) -> some View {
    font(.subheadline.weight(isLarge ? .semibold : .medium))
      .monospacedDigit()
      .foregroundStyle(isLarge ? AnyShapeStyle(PinaxPalette.ink(.orange)) : AnyShapeStyle(.primary))
  }

  /// S4 metadata strip right figure (dimensions): 11.5 pt regular secondary, tabular digits.
  public func pinaxInspectorMetaDimensions() -> some View {
    font(.subheadline)
      .monospacedDigit()
      .foregroundStyle(.secondary)
  }

  /// Scheme B section header title outside the card (11 pt semibold secondary).
  public func pinaxCardHeaderTitle() -> some View {
    font(.subheadline.weight(.semibold))
      .foregroundStyle(.secondary)
  }

  /// Scheme B section header count capsule text (10 pt medium tabular secondary).
  public func pinaxCardHeaderCount() -> some View {
    font(.caption.weight(.medium))
      .monospacedDigit()
      .foregroundStyle(.secondary)
  }

  /// Identity card row label ("Key", "SHA-256"): 11 pt medium secondary.
  public func pinaxIdentityLabel() -> some View {
    font(.subheadline.weight(.medium))
      .foregroundStyle(.secondary)
  }
}

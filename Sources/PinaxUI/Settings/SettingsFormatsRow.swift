import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// A settings row with a pop-up of formats that can each be on or off. Its
/// value is a pill per format that is on. Unlike `SettingsRow`, the title
/// keeps its width and the pop-up gives way in a narrow window, showing the
/// pills that fit and how many do not.
struct SettingsFormatsRow: View {
  let title: String
  let subtitle: String?
  let formats: Binding<Set<ConvertibleFormat>>

  init(_ title: String, subtitle: String?, formats: Binding<Set<ConvertibleFormat>>) {
    self.title = title
    self.subtitle = subtitle
    self.formats = formats
  }

  static let allFormats = "All Formats"
  static let noFormats = "None"
  static let restoreDefaults = "Restore Defaults"

  /// The value in words when it is not a row of pills.
  static func summary(_ formats: Set<ConvertibleFormat>) -> String? {
    if formats.isEmpty { return noFormats }
    if formats.count == ConvertibleFormat.allCases.count { return allFormats }
    return nil
  }

  /// The pop-up's tooltip: every format that is on, by name.
  static func help(_ formats: Set<ConvertibleFormat>) -> String {
    summary(formats)
      ?? ConvertibleFormat.ordered(formats).map(\.displayName).joined(separator: ", ")
  }

  func isOn(_ format: ConvertibleFormat) -> Binding<Bool> {
    Binding(
      get: { formats.wrappedValue.contains(format) },
      set: { on in
        var value = formats.wrappedValue
        if on { value.insert(format) } else { value.remove(format) }
        formats.wrappedValue = value
      })
  }

  func restore() {
    formats.wrappedValue = ConvertibleFormat.defaults
  }

  var body: some View {
    HStack(spacing: Metrics.rowSpacing) {
      SettingsRowLabel(title: title, subtitle: subtitle)
        .fixedSize()
      popUps
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
  }

  /// The first of the pop-ups that fits: all the pills, then one fewer.
  @ViewBuilder private var popUps: some View {
    let on = ConvertibleFormat.ordered(formats.wrappedValue)
    if let summary = Self.summary(formats.wrappedValue) {
      popUp { Text(summary) }
    } else {
      ViewThatFits(in: .horizontal) {
        ForEach(Array((0...on.count).reversed()), id: \.self) { shown in
          popUp { pills(Array(on.prefix(shown)), hidden: on.count - shown) }
        }
      }
    }
  }

  private func pills(_ shown: [ConvertibleFormat], hidden: Int) -> some View {
    HStack(spacing: Metrics.formatPillSpacing) {
      ForEach(shown, id: \.self) { format in
        Text(format.displayName)
          .pinaxSettingsFormatPill()
          .foregroundStyle(PinaxPalette.Settings.chipInk)
          .padding(.horizontal, Metrics.formatPillPadding)
          .frame(height: Metrics.formatPillHeight)
          .background(
            PinaxPalette.Settings.chip,
            in: RoundedRectangle(cornerRadius: Metrics.formatPillRadius, style: .continuous))
      }
      if hidden > 0 {
        Text("+\(hidden)")
          .pinaxSettingsFormatPill()
          .foregroundStyle(.secondary)
      }
    }
  }

  private func popUp<Value: View>(@ViewBuilder value: () -> Value) -> some View {
    Menu {
      ForEach(ConvertibleFormat.allCases, id: \.self) { format in
        Toggle(format.displayName, isOn: isOn(format))
      }
      Divider()
      Button(Self.restoreDefaults, action: restore)
    } label: {
      HStack(spacing: Metrics.popUpSpacing) {
        value()
        SettingsPopUpIndicator()
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(Self.help(formats.wrappedValue))
    .accessibilityLabel(title)
    .accessibilityValue(Self.help(formats.wrappedValue))
  }
}

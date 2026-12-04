import SwiftUI

/// The soft capsule on the right of a page's scope bar: an icon, a short
/// message in secondary text, and an accent-filled pill inside for the
/// page's one action. It gives way to the room the bar has: the message goes
/// first, then the icon.
struct ScopeCapsule: View {
  /// How much of the capsule the bar has room for.
  enum Style: CaseIterable {
    /// The icon, the message and the pill.
    case full
    /// The icon and the pill.
    case icon
    /// The pill alone (the icon alone when there is no pill).
    case bare

    func showsText(_ hasMessage: Bool = true) -> Bool { self == .full && hasMessage }

    func showsIcon(hasPill: Bool) -> Bool { self != .bare || !hasPill }
  }

  /// The inline action.
  struct Pill {
    let title: String
    var isEnabled = true
    let perform: () -> Void
  }

  var symbol: String?
  /// A spinner in place of the icon, for a check in progress.
  var showsSpinner = false
  let text: String
  var pill: Pill?
  var style: Style = .full

  var body: some View {
    let showsIcon = (symbol != nil || showsSpinner) && style.showsIcon(hasPill: pill != nil)
    let showsText = style.showsText()
    HStack(spacing: DesignMetrics.spacing.xs) {
      if showsIcon {
        if showsSpinner {
          ProgressView().controlSize(.small).scaleEffect(0.7)
            .frame(width: 14, height: 14)
        } else if let symbol {
          Image(systemName: symbol)
        }
      }
      if showsText {
        Text(text)
          .monospacedDigit()
          .lineLimit(1)
      }
      if let pill {
        Button(action: pill.perform) {
          Text(pill.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
              pill.isEnabled ? PinaxPalette.accentFill : Color.secondary.opacity(0.45),
              in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!pill.isEnabled)
      }
    }
    .pinaxCapsuleLabel()
    .foregroundStyle(.secondary)
    .padding(.leading, showsIcon || showsText ? DesignMetrics.soft.capsuleHorizontalPadding : 3)
    .padding(.trailing, pill != nil ? 3 : DesignMetrics.soft.capsuleHorizontalPadding)
    .frame(height: DesignMetrics.soft.capsuleHeight)
    .background(PinaxPalette.soft, in: Capsule())
    .fixedSize()
  }
}

extension View {
  /// A menu's label as a soft capsule, in the scope bar's capsule ground and
  /// secondary ink; no pill.
  func pinaxScopeMenuCapsule() -> some View {
    self
      .pinaxCapsuleLabel()
      .foregroundStyle(.secondary)
      .padding(.horizontal, DesignMetrics.soft.capsuleHorizontalPadding)
      .frame(height: DesignMetrics.soft.capsuleHeight)
      .background(PinaxPalette.soft, in: Capsule())
      .contentShape(Capsule())
  }
}

/// ⓘ on a scope bar: a round glyph whose popover says what the page lists,
/// on hover or on a click.
struct ScopeInfoButton: View {
  let text: String
  @State private var isShown = false

  static let symbol = "info.circle"

  var body: some View {
    Button {
      isShown.toggle()
    } label: {
      Image(systemName: Self.symbol)
        .imageScale(.medium)
        .foregroundStyle(.secondary)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { isShown = $0 }
    .popover(isPresented: $isShown, arrowEdge: .bottom) {
      Text(text)
        .pinaxSecondary()
        .fixedSize(horizontal: false, vertical: true)
        .padding(DesignMetrics.spacing.l)
        .frame(width: 260, alignment: .leading)
    }
    .accessibilityLabel("About this page")
    .help(text)
  }
}

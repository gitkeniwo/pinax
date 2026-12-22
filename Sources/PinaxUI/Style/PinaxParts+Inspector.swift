import SwiftUI

// The inspector's parts.

extension StatPill {
  /// The inspector's size pill: purple, a vertical double arrow.
  public static func size(_ figure: String) -> StatPill {
    StatPill(figure, systemImage: "arrow.up.and.down", tone: .purple)
  }

  /// A loaded image's size — orange from the large
  /// line up.
  public static func size(bytes: Int64) -> StatPill {
    StatPill(
      PinaxFormat.fileSize(bytes), systemImage: "arrow.up.and.down",
      tone: PinaxFormat.isLarge(bytes) ? .orange : .purple)
  }

  /// The inspector's dimensions pill: blue, a diagonal double arrow.
  public static func dimensions(_ figure: String) -> StatPill {
    StatPill(figure, systemImage: "arrow.up.left.and.arrow.down.right", tone: .blue)
  }
}

extension View {
  /// An inspector text field's face (the note and "+ Add tag…"):
  /// fieldbg, a 0.5 pt fieldline, corner 6; the line turns accent while the
  /// field has focus. The field inside is `.plain`.
  public func pinaxFieldChrome(
    focused: Bool, minHeight: CGFloat, horizontalPadding: CGFloat, verticalPadding: CGFloat = 0
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: DesignMetrics.inspectorField.radius, style: .continuous)
    return self
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, verticalPadding)
      .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
      .background(PinaxPalette.fieldGround, in: shape)
      .overlay {
        shape.strokeBorder(
          focused ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(PinaxPalette.fieldLine),
          lineWidth: focused
            ? DesignMetrics.inspectorField.focusedLineWidth : DesignMetrics.inspectorField.lineWidth)
      }
  }
}

/// A project's membership switch (the Projects row): a 34 × 18
/// green plate with a white check at its right when on; the count ground,
/// unmarked, when off. A click flips it.
public struct PinaxMembershipToggleStyle: ToggleStyle {
  @Environment(\.isEnabled) private var isEnabled

  public init() {}

  /// What the plate shows for a state: its fill and its mark.
  static func face(isOn: Bool) -> (fill: PinaxPalette.Token, mark: String?) {
    isOn ? (.green, "checkmark") : (.gray, nil)
  }

  public func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: DesignMetrics.membershipSwitch.radius, style: .continuous)
    let face = Self.face(isOn: configuration.isOn)
    return ZStack(alignment: .trailing) {
      if configuration.isOn {
        shape.fill(PinaxPalette.color(face.fill))
      } else {
        shape.fill(PinaxPalette.count)
      }
      if let mark = face.mark {
        Image(systemName: mark)
          .pinaxGlyph(DesignMetrics.membershipSwitch.check, weight: .heavy)
          .foregroundStyle(.white)
          .padding(.trailing, DesignMetrics.membershipSwitch.checkInset)
      }
    }
    .frame(width: DesignMetrics.membershipSwitch.width, height: DesignMetrics.membershipSwitch.height)
    .opacity(isEnabled ? 1 : 0.5)
    .contentShape(shape)
    .onTapGesture {
      guard isEnabled else { return }
      configuration.isOn.toggle()
    }
    // Read by VoiceOver as the system switch it stands in for.
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }
    }
  }
}

extension ToggleStyle where Self == PinaxMembershipToggleStyle {
  public static var pinaxMembership: PinaxMembershipToggleStyle { PinaxMembershipToggleStyle() }
}

/// A pop-up menu's face on grp: its current choice and a small chevron
/// (22 high, padding 0 × 8, corner 6, 11.5 pt, a 10 pt chevron 3 after it).
/// The menu itself stays the system's `Menu`; this is only its label.
public struct PinaxPopupLabel: View {
  let title: String

  public init(_ title: String) {
    self.title = title
  }

  public var body: some View {
    HStack(spacing: DesignMetrics.inspectorLink.popupSpacing) {
      Text(title)
        .pinaxPopupLabel()
        .lineLimit(1)
      Image(systemName: "chevron.down")
        .pinaxGlyph(DesignMetrics.inspectorLink.popupChevron, weight: .bold)
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, DesignMetrics.inspectorLink.popupHorizontalPadding)
    .frame(height: DesignMetrics.inspectorLink.popupHeight)
    .background(
      PinaxPalette.grp,
      in: RoundedRectangle(cornerRadius: DesignMetrics.inspectorLink.popupRadius, style: .continuous))
    .contentShape(Rectangle())
  }
}

// MARK: - Scheme B Inspector Cards & Controls

/// S3 restrained dual stat pill under the preview: centered semantic glyph and
/// tabular figure (`26 pt` high, corner `6`). Uses the card's neutral surface
/// for normal sizes, soft orange for large files (≥ 1 MB), and Pinax's soft
/// teal surface for dimensions.
struct InspectorStatBadge: View {
  enum Style {
    case neutral, muted, large, accent
  }

  let figure: String
  let systemImage: String?
  let style: Style

  init(_ figure: String, systemImage: String?, style: Style) {
    self.figure = figure
    self.systemImage = systemImage
    self.style = style
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: DesignMetrics.inspectorStats.radius, style: .continuous)
    HStack(spacing: DesignMetrics.inspectorStats.itemSpacing) {
      if let systemImage {
        Image(systemName: systemImage)
          .pinaxGlyph(DesignMetrics.inspectorStats.icon, weight: .medium)
          .foregroundStyle(iconStyle)
      }
      Text(figure)
        .font(.callout.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(textStyle)
    }
    .padding(.horizontal, DesignMetrics.spacing.s)
    .frame(maxWidth: .infinity)
    .frame(height: DesignMetrics.inspectorStats.height)
    .background(backgroundStyle, in: shape)
    .overlay {
      if showsRing {
        shape.strokeBorder(
          PinaxPalette.inspectorCardRing, lineWidth: DesignMetrics.inspectorStats.ringWidth)
      }
    }
  }

  private var showsRing: Bool {
    style == .neutral || style == .muted
  }

  private var backgroundStyle: AnyShapeStyle {
    switch style {
    case .neutral, .muted: return AnyShapeStyle(PinaxPalette.inspectorCard)
    case .large: return AnyShapeStyle(PinaxPalette.inspectorLargeStatFill)
    case .accent: return AnyShapeStyle(PinaxPalette.soft)
    }
  }

  private var iconStyle: AnyShapeStyle {
    switch style {
    case .neutral: return AnyShapeStyle(.secondary)
    case .muted: return AnyShapeStyle(.tertiary)
    case .large: return AnyShapeStyle(PinaxPalette.ink(.orange))
    case .accent: return AnyShapeStyle(PinaxPalette.accent)
    }
  }

  private var textStyle: AnyShapeStyle {
    switch style {
    case .neutral: return AnyShapeStyle(.primary)
    case .muted: return AnyShapeStyle(.tertiary)
    case .large: return AnyShapeStyle(PinaxPalette.ink(.orange))
    case .accent: return AnyShapeStyle(PinaxPalette.accent)
    }
  }
}

/// Scheme B collapsible inspector section: lightweight header outside above
/// a floating grouped card (corner 10, `inspectorCard` fill, 0.5 pt hairline
/// ring). Opening and closing is immediate (no animation) and persisted per
/// window via `@SceneStorage`.
struct InspectorCardSection<Content: View>: View {
  let title: String
  let count: String?
  let isFocused: Bool
  let content: Content
  @SceneStorage private var isExpanded: Bool
  @State private var isHeaderHovered = false

  init(
    _ title: String, storageKey: String, expandedByDefault: Bool = true,
    count: String? = nil, isFocused: Bool = false,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.count = count
    self.isFocused = isFocused
    self.content = content()
    self._isExpanded = SceneStorage(wrappedValue: expandedByDefault, storageKey)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspectorCard.headerSpacing) {
      Button {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isExpanded.toggle() }
      } label: {
        HStack(spacing: DesignMetrics.inspectorCard.headerTitleSpacing) {
          Text(title)
            .pinaxCardHeaderTitle()
            .lineLimit(1)
          if let count {
            Text(count)
              .pinaxCardHeaderCount()
              .lineLimit(1)
              .padding(.horizontal, DesignMetrics.inspectorCard.countHorizontalPadding)
              .padding(.vertical, DesignMetrics.inspectorCard.countVerticalPadding)
              .background(PinaxPalette.count, in: Capsule())
          }
          Spacer(minLength: 0)
          Image(systemName: SectionBand.chevron(expanded: isExpanded))
            .pinaxGlyph(DesignMetrics.inspectorCard.chevron, weight: .semibold)
            .foregroundStyle(isHeaderHovered ? .secondary : .tertiary)
        }
        .padding(.horizontal, DesignMetrics.inspectorCard.headerHorizontalPadding)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { isHeaderHovered = $0 }
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

      if isExpanded {
        let shape = RoundedRectangle(
          cornerRadius: DesignMetrics.inspectorCard.radius, style: .continuous)
        content
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(PinaxPalette.inspectorCard, in: shape)
          .clipShape(shape)
          .overlay {
            shape.strokeBorder(
              isFocused
                ? AnyShapeStyle(PinaxPalette.accentFill)
                : AnyShapeStyle(PinaxPalette.inspectorCardRing),
              lineWidth: isFocused
                ? DesignMetrics.inspectorCard.focusedRingWidth
                : DesignMetrics.inspectorCard.ringWidth)
          }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 0.5 pt hairline divider between rows inside an `InspectorCardSection`.
struct InspectorCardDivider: View {
  var body: some View {
    Rectangle()
      .fill(PinaxPalette.inspectorCardDivider)
      .frame(height: DesignMetrics.inspectorCard.dividerHeight)
      .padding(.leading, DesignMetrics.inspectorCard.dividerLeadingInset)
  }
}

extension View {
  /// Standard inner padding for a row inside an `InspectorCardSection` (11 × 9 pt).
  func inspectorCardRow() -> some View {
    padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
      .padding(.vertical, DesignMetrics.inspectorCard.rowVerticalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 26 × 24 (or custom-width) bordered icon button in the Source & Link action bar.
struct InspectorActionIconButtonStyle: ButtonStyle {
  var width: CGFloat = DesignMetrics.inspectorLink.iconButtonWidth
  @State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.inspectorLink.actionRadius, style: .continuous)
    configuration.label
      .labelStyle(.iconOnly)
      .pinaxGlyph(DesignMetrics.iconButton.symbol)
      .foregroundStyle(isHovered && isEnabled ? .primary : .secondary)
      .frame(
        width: width,
        height: DesignMetrics.inspectorLink.actionHeight)
      .background(
        isHovered && isEnabled ? PinaxPalette.inspectorButtonHover : PinaxPalette.grp,
        in: shape)
      .overlay {
        shape.strokeBorder(
          PinaxPalette.inspectorButtonRing, lineWidth: DesignMetrics.inspectorLink.actionRingWidth)
      }
      .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.65 : 1))
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }
}

/// Text pill in the Source & Link action bar's look: grp fill, hairline ring,
/// `subheadline` medium label, 24 pt tall by default. For labelled actions that sit beside
/// `InspectorActionIconButtonStyle` buttons.
struct InspectorActionPillButtonStyle: ButtonStyle {
  var foreground: AnyShapeStyle = AnyShapeStyle(.primary)
  var height: CGFloat = DesignMetrics.inspectorLink.actionHeight
  @State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.inspectorLink.actionRadius, style: .continuous)
    configuration.label
      .labelStyle(PillLabelStyle())
      .font(.subheadline.weight(.medium))
      .foregroundStyle(foreground)
      .lineLimit(1)
      .padding(.horizontal, DesignMetrics.inspectorLink.splitMainHorizontalPadding)
      .frame(height: height)
      .background(
        isHovered && isEnabled ? PinaxPalette.inspectorButtonHover : PinaxPalette.grp,
        in: shape)
      .overlay {
        shape.strokeBorder(
          PinaxPalette.inspectorButtonRing, lineWidth: DesignMetrics.inspectorLink.actionRingWidth)
      }
      .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.65 : 1))
      .contentShape(shape)
      .onHover { isHovered = $0 }
  }

  private struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: DesignMetrics.inspectorLink.splitMainSpacing) {
        configuration.icon.pinaxGlyph(11)
        configuration.title
      }
    }
  }
}

/// 20 × 18 lightweight copy icon button aligned in Identity card row headers.
struct InspectorMiniCopyButton: View {
  let title: String
  let copied: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.inspectorIdentity.copyRadius, style: .continuous)
    Button(action: action) {
      Image(systemName: copied ? "checkmark" : "doc.on.doc")
        .pinaxGlyph(DesignMetrics.inspectorIdentity.copyGlyph, weight: copied ? .semibold : .regular)
        .foregroundStyle(copied ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.secondary))
        .opacity(copied || isHovered ? 1 : 0.65)
        .frame(
          width: DesignMetrics.inspectorIdentity.copyWidth,
          height: DesignMetrics.inspectorIdentity.copyHeight)
        .background(isHovered ? PinaxPalette.grp : .clear, in: shape)
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(title)
    .accessibilityLabel(title)
  }
}

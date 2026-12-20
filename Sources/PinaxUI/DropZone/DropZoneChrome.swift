import AppKit
import CatalogCore
import SwiftUI

// MARK: - Glyphs

/// The SF Symbols on the panels' header and List cards, each at its own
/// point size and nudged up or down, so symbols of different shapes come
/// out the same height on the same centre line: at one size `doc.on.doc`
/// is half as tall again as `folder`.
enum DropZoneGlyph {
  struct Spec: Equatable {
    let size: CGFloat
    /// Down is positive.
    let offset: CGFloat
  }

  /// The measured table; anything else at 12 pt, the close button at 13.
  static func spec(_ symbol: String) -> Spec {
    switch symbol {
    case "arrow.uturn.backward": Spec(size: 12, offset: -0.6)
    case "folder": Spec(size: 11.5, offset: 0.3)
    case "doc.on.doc": Spec(size: 10, offset: 0.1)
    case "arrow.up.forward.square": Spec(size: 12, offset: -0.2)
    case "arrow.clockwise": Spec(size: 11, offset: 0.4)
    case "pin", "pin.fill": Spec(size: 11, offset: 0)
    case "photo.stack": Spec(size: 11, offset: 0)
    case "gearshape": Spec(size: 12, offset: 0.2)
    case "xmark.circle.fill": Spec(size: 13, offset: 0)
    case "link": Spec(size: 11.5, offset: 0)
    case "chevron.left.forwardslash.chevron.right": Spec(size: 10.5, offset: 0)
    case "eye": Spec(size: 11, offset: 0)
    case "macwindow": Spec(size: 11.5, offset: 0)
    case "doc.viewfinder": Spec(size: 11.5, offset: 0)
    case "photo.on.rectangle": Spec(size: 11, offset: 0)
    case "slider.horizontal.3": Spec(size: 11.5, offset: 0)
    default: Spec(size: 12, offset: 0)
    }
  }
}

/// A font size that animates: a glyph or a word grows by being drawn
/// larger, not by scaling its pixels, so it stays sharp.
struct AnimatedFontSize: ViewModifier, Animatable {
  var size: CGFloat
  var weight: Font.Weight

  var animatableData: CGFloat {
    get { size }
    set { size = newValue }
  }

  func body(content: Content) -> some View {
    content.pinaxGlyph(size, weight: weight)
  }
}

extension EnvironmentValues {
  /// The pointer is on the card these buttons belong to.
  @Entry var dropZoneCardHovered = false
  /// The card is a Compact row: its icons sit on the smaller grid.
  @Entry var dropZoneCompact = false
  /// Five action buttons share the row: narrow each button slightly so a
  /// 280 pt panel never overflows.
  @Entry var dropZoneFiveButtons = false
}

/// The header's and a List card's icon buttons: a semibold monochrome
/// symbol at its own size, and under the pointer a round ground that fades
/// in and grows from 70 % while the symbol grows a little. On a card the
/// symbols rest at half strength and come up when the card is hovered.
struct DropZoneGlyphButtonStyle: ButtonStyle {
  enum Place { case header, card }

  let symbol: String
  var place: Place = .card
  var tint: Color? = nil

  func makeBody(configuration: Configuration) -> some View {
    Face(
      configuration: configuration, spec: DropZoneGlyph.spec(symbol), place: place, tint: tint)
  }

  private struct Face: View {
    let configuration: Configuration
    let spec: DropZoneGlyph.Spec
    let place: Place
    let tint: Color?
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.dropZoneCardHovered) private var cardHovered
    @Environment(\.dropZoneCompact) private var compact
    @Environment(\.dropZoneFiveButtons) private var fiveButtons

    private typealias M = DesignMetrics.dropZone

    private var isHeader: Bool { place == .header }
    private var isCompact: Bool { compact && !isHeader }

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      let active = hovered && isEnabled
      let pressed = configuration.isPressed && isEnabled
      let grow = isHeader ? M.headerGlyphHoverScale : M.cardGlyphHoverScale
      let scale = reducesMotion ? 1 : pressed ? M.glyphPressScale : active ? grow : 1
      let ground =
        isHeader ? M.headerGlyphGround : isCompact ? M.compactGlyphGround : M.cardGlyphGround
      let width =
        isHeader
        ? M.headerGlyphButton
        : isCompact
          ? (fiveButtons ? M.compactFiveButtonGlyphWidth : M.compactGlyphWidth)
          : (fiveButtons ? M.cardFiveButtonGlyphWidth : M.cardGlyphWidth)
      let height =
        isHeader ? M.headerGlyphButton : isCompact ? M.compactGlyphHeight : M.cardGlyphHeight
      let size = spec.size * (isCompact ? M.compactGlyphScale : 1)
      let tinted = tint != nil && isEnabled
      let foreground =
        tinted ? (tint ?? palette.primary) : (isHeader && !active ? palette.secondary : palette.primary)
      let groundFill =
        active
        ? (tint?.opacity(0.18) ?? palette.iconHover)
        : (tinted ? (tint?.opacity(0.12) ?? palette.iconHover) : palette.iconHover)
      configuration.label
        .symbolRenderingMode(.monochrome)
        .animation(DropZoneChromeMotion.spring(reducesMotion: reducesMotion)) {
          $0.modifier(AnimatedFontSize(size: size * scale, weight: .semibold))
        }
        .offset(y: spec.offset)
        .foregroundStyle(foreground)
        .opacity(opacity)
        .frame(width: width, height: height)
        .background {
          Circle()
            .fill(groundFill)
            .frame(width: ground, height: ground)
            .animation(.easeOut(duration: DropZoneChromeMotion.groundFade)) {
              $0.opacity(active || tinted ? 1 : 0)
            }
            .animation(DropZoneChromeMotion.spring(reducesMotion: reducesMotion)) {
              $0.scaleEffect(active || tinted || reducesMotion ? 1 : M.glyphGroundStartScale)
            }
        }
        .animation(.easeOut(duration: DropZoneChromeMotion.capsuleFade), value: cardHovered)
        .animation(.easeOut(duration: DropZoneChromeMotion.capsuleFade), value: active)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private var opacity: Double {
      if isHeader { return isEnabled ? 1 : M.reviewDimmedOpacity }
      if !isEnabled { return M.glyphDisabledOpacity }
      if hovered { return 1 }
      if tint != nil { return cardHovered ? 1 : M.glyphCardHoverOpacity }
      return cardHovered ? M.glyphCardHoverOpacity : M.glyphRestOpacity
    }
  }
}

/// The panels' chrome motion: springs of 0.25 s (buttons), 0.16 s (format
/// choices coming out) and 0.22 s (one under the pointer); fades of 0.1 s
/// (a ground), 0.12 s (the icons stepping back) and 0.15 s (the capsule).
/// With Reduce Motion only the fades are left.
enum DropZoneChromeMotion {
  static let groundFade: Double = 0.1
  /// A card's ground under the pointer.
  static let cardFade: Double = 0.12
  static let stepBack: Double = 0.12
  static let capsuleFade: Double = 0.15
  static let choiceFade: Double = 0.09
  static let helpFade: Double = 0.1

  static func spring(reducesMotion: Bool) -> Animation? {
    reducesMotion ? nil : .spring(response: 0.25, dampingFraction: 0.72)
  }

  static func choiceSpring(index: Int, reducesMotion: Bool) -> Animation? {
    reducesMotion
      ? nil
      : .spring(response: 0.16, dampingFraction: 0.66)
        .delay(Double(index) * DesignMetrics.dropZone.formatChoiceStagger)
  }

  static func choiceHover(reducesMotion: Bool) -> Animation? {
    reducesMotion ? nil : .spring(response: 0.22, dampingFraction: 0.6)
  }
}

/// Opaque chrome over the cards: white (dark grey in dark), a hairline and
/// a small shadow, raised a little more when `raised`.
struct DropZoneSolidChrome<S: Shape>: View {
  let shape: S
  var raised = false
  var rim: Color?
  var rimWidth: CGFloat = DesignMetrics.dropZone.cardRimWidth
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    shape.fill(palette.solid)
      .overlay(shape.stroke(rim ?? palette.solidRim, lineWidth: rimWidth))
      .shadow(
        color: .black.opacity(raised ? M.raisedShadowOpacity : M.chromeShadowOpacity),
        radius: raised ? M.raisedShadowRadius : M.chromeShadowRadius,
        y: raised ? M.raisedShadowOffset : M.chromeShadowOffset)
  }
}

/// A hovered List card's icon row on a capsule that fades in and widens
/// from 94 %. A row with nothing enabled has no capsule.
struct DropZoneActionCapsule: ViewModifier {
  let shown: Bool
  var isActive = true
  @Environment(\.accessibilityReduceMotion) private var reducesMotion

  private typealias M = DesignMetrics.dropZone

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, M.actionCapsulePadding)
      .background {
        if isActive {
          DropZoneSolidChrome(
            shape: RoundedRectangle(cornerRadius: M.actionCapsuleRadius, style: .continuous))
            .animation(.easeOut(duration: DropZoneChromeMotion.capsuleFade)) {
              $0.opacity(shown ? 1 : 0)
            }
            .animation(DropZoneChromeMotion.spring(reducesMotion: reducesMotion)) {
              $0.scaleEffect(x: shown || reducesMotion ? 1 : M.actionCapsuleStartWidth, y: 1)
            }
        }
      }
  }
}

// MARK: - Help

/// The panels' help. A drop zone panel never becomes key and is up while
/// another app is active, where AppKit shows no tooltips; so after 0.6 s the
/// words are drawn by the panel itself, on its top layer where no card
/// covers them: 3 pt below the button, above it near the panel's bottom,
/// kept inside the panel. A line cut short opens in full where it stands.
struct DropZoneHelpEntry {
  enum Kind: Equatable {
    /// A button's help, lined up with its leading edge, centre or
    /// trailing edge.
    case button(HorizontalAlignment)
    /// A cut-off line of secondary text, over itself.
    case fullText
  }

  let text: String
  let kind: Kind
  let anchor: Anchor<CGRect>
}

struct DropZoneHelpKey: PreferenceKey {
  static var defaultValue: [DropZoneHelpEntry] = []
  static func reduce(value: inout [DropZoneHelpEntry], nextValue: () -> [DropZoneHelpEntry]) {
    value.append(contentsOf: nextValue())
  }
}

/// A button's help: shown after the pause, gone on exit or a click.
struct DropZoneHelp: ViewModifier {
  let text: String
  var alignment: HorizontalAlignment = .center
  var suppressed = false
  @State private var shown = false
  @State private var pending: Task<Void, Never>?

  static let delay: Duration = .milliseconds(600)

  /// The ends of a row of `count` buttons align their help to that end.
  static func alignment(index: Int, count: Int) -> HorizontalAlignment {
    index == 0 ? .leading : index == count - 1 ? .trailing : .center
  }

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        pending?.cancel()
        if inside && !suppressed {
          pending = Task { @MainActor in
            try? await Task.sleep(for: Self.delay)
            if !Task.isCancelled && !suppressed {
              withAnimation(.easeOut(duration: DropZoneChromeMotion.helpFade)) { shown = true }
            }
          }
        } else {
          shown = false
        }
      }
      .onChange(of: suppressed) { _, now in
        if now {
          pending?.cancel()
          shown = false
        }
      }
      .simultaneousGesture(TapGesture().onEnded { pending?.cancel(); shown = false })
      .onDisappear { pending?.cancel(); shown = false }
      .anchorPreference(key: DropZoneHelpKey.self, value: .bounds) { anchor in
        shown && !suppressed ? [DropZoneHelpEntry(text: text, kind: .button(alignment), anchor: anchor)] : []
      }
  }
}

/// A line that may be cut short: when it is, resting the pointer on it
/// for 0.6 s opens the whole line in place. One that fits shows nothing.
struct DropZoneFullText: ViewModifier {
  let text: String
  @State private var width: CGFloat = 0
  @State private var ideal: CGFloat = 0
  @State private var shown = false
  @State private var pending: Task<Void, Never>?

  private var isCut: Bool { ideal > width + 0.5 }

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .background(alignment: .leading) {
        DropZoneFullTextWords(text: text)
          .fixedSize()
          .hidden()
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ideal = $0 }
      }
      .onHover { inside in
        pending?.cancel()
        if inside {
          pending = Task { @MainActor in
            try? await Task.sleep(for: DropZoneHelp.delay)
            if !Task.isCancelled && isCut {
              withAnimation(.easeOut(duration: DropZoneChromeMotion.helpFade)) { shown = true }
            }
          }
        } else {
          shown = false
        }
      }
      .onDisappear { pending?.cancel(); shown = false }
      .anchorPreference(key: DropZoneHelpKey.self, value: .bounds) { anchor in
        shown && isCut ? [DropZoneHelpEntry(text: text, kind: .fullText, anchor: anchor)] : []
      }
  }
}

/// A card's secondary line as `DropZoneFullText` measures and redraws it.
struct DropZoneFullTextWords: View {
  let text: String

  var body: some View {
    Text(text)
      .pinaxSecondary()
      .monospacedDigit()
      .lineLimit(1)
  }
}

extension View {
  /// `.help` for a button in a drop zone panel; see `DropZoneHelp`.
  func dropZoneHelp(
    _ text: String, alignment: HorizontalAlignment = .center, suppressed: Bool = false
  ) -> some View {
    modifier(DropZoneHelp(text: text, alignment: alignment, suppressed: suppressed))
  }

  /// A secondary line that opens in full when cut short; see
  /// `DropZoneFullText`.
  func dropZoneFullText(_ text: String) -> some View {
    modifier(DropZoneFullText(text: text))
  }

  /// The panel's top layer, where its help is drawn. `bottomReserve` is
  /// what the panel's bottom holds (the bars): help that would reach into
  /// it goes above its button instead.
  func dropZoneHelpLayer(bottomReserve: CGFloat) -> some View {
    overlayPreferenceValue(DropZoneHelpKey.self) { entries in
      GeometryReader { proxy in
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
          DropZoneHelpPlacement(
            target: proxy[entry.anchor], kind: entry.kind, bottomReserve: bottomReserve
          ) {
            DropZoneHelpCaption(entry: entry)
          }
          .transition(.opacity)
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}

/// Where a help caption goes in the panel: below its target, or above when
/// that would reach the bottom's bars; then moved sideways to stay inside.
struct DropZoneHelpPlacement: Layout {
  let target: CGRect
  let kind: DropZoneHelpEntry.Kind
  let bottomReserve: CGFloat

  private typealias M = DesignMetrics.dropZone

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let caption = subviews.first else { return }
    let room = max(bounds.width - 2 * M.helpEdgeInset, 0)
    let size = caption.sizeThatFits(ProposedViewSize(width: room, height: nil))
    let origin = Self.origin(
      target: target, size: size, kind: kind, panel: bounds.size, bottomReserve: bottomReserve)
    caption.place(
      at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
      proposal: ProposedViewSize(width: size.width, height: size.height))
  }

  /// The caption's top-left in the panel's space.
  static func origin(
    target: CGRect, size: CGSize, kind: DropZoneHelpEntry.Kind, panel: CGSize,
    bottomReserve: CGFloat
  ) -> CGPoint {
    var x: CGFloat
    let y: CGFloat
    switch kind {
    case .fullText:
      x = target.minX - M.fullTextLead
      y = target.minY - M.fullTextRise
    case .button(let alignment):
      switch alignment {
      case .leading: x = target.minX
      case .trailing: x = target.maxX - size.width
      default: x = target.midX - size.width / 2
      }
      let below = target.maxY + M.helpGap
      y = below + size.height > panel.height - bottomReserve
        ? target.minY - M.helpGap - size.height : below
    }
    x = min(max(x, M.helpEdgeInset), panel.width - M.helpEdgeInset - size.width)
    return CGPoint(x: max(x, M.helpEdgeInset), y: y)
  }
}

/// One help caption: a button's words in small medium type, or a cut-off
/// line in its own type, on opaque chrome.
private struct DropZoneHelpCaption: View {
  let entry: DropZoneHelpEntry
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let shape = RoundedRectangle(cornerRadius: M.helpRadius, style: .continuous)
    Group {
      switch entry.kind {
      case .button:
        Text(entry.text)
          .pinaxHelpCaption()
          .foregroundStyle(palette.primary)
          .padding(.horizontal, M.helpPadding)
      case .fullText:
        DropZoneFullTextWords(text: entry.text)
          .truncationMode(.middle)
          .foregroundStyle(palette.secondary)
          .padding(.horizontal, M.fullTextPadding)
      }
    }
    .lineLimit(1)
    .padding(.vertical, M.helpPaddingV)
    .background { DropZoneSolidChrome(shape: shape, raised: true) }
  }
}

// MARK: - Saving mark

/// `−82%` on a small green pill; a file that grew gets a grey one.
struct DropZoneSavingMark: View {
  let percent: String
  let isSaving: Bool
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    Text(percent)
      .pinaxChipLabel(weight: .bold)
      .monospacedDigit()
      .foregroundStyle(isSaving ? palette.savingText : palette.secondary)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, M.savingPadding)
      .frame(height: M.savingHeight)
      .background(isSaving ? palette.savingFill : palette.tokenFill, in: Capsule())
  }
}

// MARK: - Bottom bar

/// The frame of the compress zone's two bottom pills: the header pill's
/// fill and rim at its height and rounding, no shadow.
struct DropZoneBarPill: ViewModifier {
  var hovered = false
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  func body(content: Content) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    let shape = RoundedRectangle(cornerRadius: M.pillRadius, style: .continuous)
    content
      .frame(height: M.barHeight)
      .background(hovered ? palette.pillHover : palette.pillFill, in: shape)
      .overlay(shape.strokeBorder(palette.pillStroke, lineWidth: M.rimWidth))
  }
}

/// Clear All and Stop All: semibold words in the icons' grey on a bar
/// pill, lighter with darker words under the pointer.
struct DropZoneBarButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration)
  }

  private struct Face: View {
    let configuration: Configuration
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      configuration.label
        .pinaxBarLabel()
        .fontWeight(.semibold)
        .foregroundStyle(hovered ? palette.primary : palette.secondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, DesignMetrics.dropZone.barButtonPadding)
        .modifier(DropZoneBarPill(hovered: hovered))
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: DropZoneChromeMotion.stepBack), value: hovered)
        .onHover { hovered = $0 }
    }
  }
}

// MARK: - Format pill

/// A List card's format pill at its bottom right. Under the pointer the
/// formats it can change to come out to its left, nearest first; a click
/// on one makes the copy again in it. The pill itself is still the menu
/// with each choice's note. `isOpen` tells the card, whose icons step back
/// while the choices are out.
struct CompressFormatChooser: View {
  let card: CompressZoneModel.Card
  let choice: CompressFormatChoice
  @ObservedObject var model: CompressZoneModel
  var short = false
  @Binding var isOpen: Bool
  @State private var onPill = false
  @State private var onChoices = false
  /// Shut after a choice until the pointer leaves, so the choices do not
  /// come straight back over the card that is compressing again.
  @State private var shut = false
  @State private var closing: Task<Void, Never>?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reducesMotion

  private typealias M = DesignMetrics.dropZone

  private var shortens: Bool { short && choice.shortLabel != choice.label }

  var body: some View {
    let items = choice.items(placement: model.settings(for: card.origin).placement)
    let others = items.filter { !$0.isChecked }
    let open = isOpen
    Menu {
      ForEach(items) { item in
        Toggle(
          isOn: Binding(
            get: { item.isChecked },
            set: { _ in model.setOutput(card.id, item.output) })
        ) {
          Text(item.title)
          Text(item.note)
        }
      }
    } label: {
      DropZoneFormatPillLabel(text: shortens ? choice.shortLabel : choice.label)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(ChipStyle(highlighted: onPill || open))
    .fixedSize()
    .help(shortens ? choice.shortHelp : choice.label)
    .accessibilityLabel("\(choice.label) \(card.filename)")
    .onHover { inside in
      onPill = inside
      update()
    }
    .overlay(alignment: .leading) {
      if !others.isEmpty {
        choices(others, open: open)
          .fixedSize()
          .frame(width: 0, alignment: .trailing)
      }
    }
    .onDisappear { closing?.cancel() }
  }

  /// Nearest the pill first, so the row reads away from it.
  private func choices(_ others: [CompressFormatChoice.Item], open: Bool) -> some View {
    HStack(spacing: M.formatChoiceGap) {
      ForEach(Array(others.enumerated().reversed()), id: \.element.id) { index, item in
        FormatChoiceButton(
          label: Self.label(item.output, sourceKind: choice.sourceKind), index: index,
          shown: open, reducesMotion: reducesMotion
        ) {
          shut = true
          update()
          model.setOutput(card.id, item.output)
        }
        .accessibilityLabel(item.title)
      }
    }
    .padding(.trailing, M.formatChoiceGap)
    .contentShape(Rectangle())
    .onHover { inside in
      onChoices = inside
      update()
    }
    .allowsHitTesting(open)
  }

  /// The pointer may cross the gap between pill and choices: closing
  /// waits a moment for it to arrive.
  private func update() {
    closing?.cancel()
    let inside = onPill || onChoices
    if !inside { shut = false }
    let wanted = inside && !shut
    if wanted {
      isOpen = true
    } else {
      closing = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(80))
        if !Task.isCancelled { isOpen = false }
      }
    }
  }

  /// A choice's word: the format it makes.
  static func label(_ output: LocalOutputFormat, sourceKind: String) -> String {
    switch output {
    case .jpeg: "JPEG"
    case .png: "PNG"
    case .webp: "WebP"
    case .keepFormat, .automatic: sourceKind
    }
  }

  /// The pill's frame: a light chip with a hairline; the words and a
  /// stronger line come up under the pointer.
  private struct ChipStyle: ButtonStyle {
    let highlighted: Bool

    func makeBody(configuration: Configuration) -> some View {
      Face(configuration: configuration, highlighted: highlighted)
    }

    private struct Face: View {
      let configuration: Configuration
      let highlighted: Bool
      @Environment(\.colorScheme) private var colorScheme

      var body: some View {
        let palette = DropZonePalette.of(colorScheme)
        configuration.label
          .foregroundStyle(highlighted ? palette.primary : palette.secondary)
          .padding(.horizontal, DesignMetrics.dropZone.formatPillPadding)
          .frame(height: DesignMetrics.dropZone.formatPillHeight)
          .background(palette.tokenFill, in: Capsule())
          .overlay(
            Capsule().strokeBorder(
              highlighted ? palette.tertiary : palette.chipRim,
              lineWidth: highlighted ? 1 : DesignMetrics.dropZone.cardRimWidth))
          .opacity(configuration.isPressed ? 0.7 : 1)
          .contentShape(Capsule())
          .animation(.easeOut(duration: DropZoneChromeMotion.stepBack), value: highlighted)
      }
    }
  }
}

/// One format coming out of the pill: it slides from the pill growing from
/// 60 %, a little after the one before; under the pointer its words grow to
/// 12 pt and it takes a stronger line.
private struct FormatChoiceButton: View {
  let label: String
  let index: Int
  let shown: Bool
  let reducesMotion: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    Button(action: action) {
      Text(label)
        .lineLimit(1)
        .animation(DropZoneChromeMotion.choiceHover(reducesMotion: reducesMotion)) {
          $0.modifier(
            AnimatedFontSize(
              size: hovered ? M.formatChoiceHoverFont : M.formatChoiceFont, weight: .semibold))
        }
        .foregroundStyle(palette.primary)
        .padding(.horizontal, M.formatPillPadding)
        .frame(height: M.formatPillHeight)
        .background {
          DropZoneSolidChrome(
            shape: Capsule(), raised: hovered, rim: hovered ? palette.primary : nil,
            rimWidth: hovered ? M.formatChoiceHoverRim : M.cardRimWidth)
        }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: DropZoneChromeMotion.choiceFade).delay(delay)) {
      $0.opacity(shown ? 1 : 0)
    }
    .animation(DropZoneChromeMotion.choiceSpring(index: index, reducesMotion: reducesMotion)) {
      $0
        .scaleEffect(shown || reducesMotion ? 1 : M.formatChoiceStartScale, anchor: .trailing)
        .offset(x: shown || reducesMotion ? 0 : M.formatChoiceTravel)
    }
  }

  private var delay: Double { reducesMotion ? 0 : Double(index) * M.formatChoiceStagger }
}

// MARK: - Cards

/// A card's ground: its fill and hairline, lighter under the pointer. A
/// List card is rounded 14 and lifted by a shadow; a Compact row is
/// rounded 10 and lies flat.
struct DropZoneCardGround: ViewModifier {
  let hovered: Bool
  var compact = false
  @Environment(\.colorScheme) private var colorScheme
  /// Settings ▸ Drop Zone ▸ Look ▸ Transparency: the fill's strength.
  @Environment(\.dropZoneGlass) private var glass

  private typealias M = DesignMetrics.dropZone

  func body(content: Content) -> some View {
    let palette = DropZonePalette.of(colorScheme).glass(glass)
    content.background {
      let shape = RoundedRectangle(
        cornerRadius: compact ? M.compactRadius : M.cardRadius, style: .continuous)
      shape
        .fill(hovered ? palette.cardHoverFill : palette.cardFill)
        .overlay(
          shape.strokeBorder(
            hovered ? palette.cardHoverRim : palette.cardRim, lineWidth: M.cardRimWidth))
        .shadow(
          color: compact ? .clear : hovered ? palette.cardHoverShadow : palette.cardShadow,
          radius: hovered ? M.cardHoverShadowRadius : M.cardShadowRadius,
          y: hovered ? M.cardHoverShadowOffset : M.cardShadowOffset)
        .animation(.easeOut(duration: DropZoneChromeMotion.cardFade), value: hovered)
    }
  }
}

/// A Compact row, 66 pt high: the name; the status with the pixel size at
/// its end; the icon row. The name keeps room for the ×.
struct DropZoneCompactCard<Status: View, Row: View>: View {
  let name: String
  var nameHelp: String?
  let detail: String
  @ViewBuilder let status: () -> Status
  @ViewBuilder let row: () -> Row
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    VStack(alignment: .leading, spacing: 0) {
      Text(name)
        .fontWeight(.semibold)
        .pinaxBody()
        .lineLimit(1)
        .truncationMode(.middle)
        .help(nameHelp ?? name)
        .padding(.trailing, M.removeButtonSize)
        .frame(height: M.compactNameHeight)
      HStack(spacing: M.compactStatusGap) {
        status()
          .layoutPriority(1)
        Spacer(minLength: 0)
        if !detail.isEmpty {
          Text(detail)
            .font(.system(size: M.compactDetailSize))
            .foregroundStyle(palette.tertiary)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
      }
      .frame(height: M.compactStatusHeight)
      .padding(.top, M.compactStatusTop)
      row()
        .frame(height: M.compactRowHeight)
        .padding(.top, M.compactRowTop)
        .padding(.leading, -M.compactRowLead)
    }
    .padding(M.compactPadding)
    .frame(maxWidth: .infinity, minHeight: M.compactHeight, alignment: .topLeading)
    .environment(\.dropZoneCompact, true)
  }
}

/// The ring before a Compact row's status: empty while the image waits;
/// filled to its share where the share is known (a batch); otherwise a
/// quarter in the zone's colour turning once a second, still under Reduce
/// Motion.
struct DropZoneProgressRing: View {
  let waiting: Bool
  var share: Double?
  let tint: Color
  let reducesMotion: Bool
  @State private var turning = false
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    ZStack {
      Circle().stroke(palette.chipRim, lineWidth: M.compactRingWidth)
      if let share {
        Circle()
          .trim(from: 0, to: min(max(share, 0), 1))
          .stroke(tint, style: StrokeStyle(lineWidth: M.compactRingWidth, lineCap: .butt))
          .rotationEffect(.degrees(-90))
      } else if !waiting {
        Circle()
          .trim(from: 0, to: M.ringArc)
          .stroke(tint, style: StrokeStyle(lineWidth: M.compactRingWidth, lineCap: .butt))
          .rotationEffect(.degrees(turning ? 270 : -90))
      }
    }
    .frame(width: M.ringSize, height: M.ringSize)
    .onAppear {
      guard !waiting, share == nil, !reducesMotion else { return }
      withAnimation(.linear(duration: M.ringTurn).repeatForever(autoreverses: false)) {
        turning = true
      }
    }
    .accessibilityHidden(true)
  }
}

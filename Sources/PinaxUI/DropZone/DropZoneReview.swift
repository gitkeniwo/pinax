import SwiftUI

/// A reviewed card's switch: on sends the compressed copy, off the
/// original. Turned off and dimmed while the card is still being prepared,
/// and for good on a card with no copy to choose.
struct DropZoneReviewSwitch: View {
  let card: DropZoneModel.UploadCard
  @ObservedObject var model: DropZoneModel
  /// The List puts "Compress" beside it; the Shelf's capsule has no room.
  var showsLabel = true
  @Environment(\.colorScheme) private var colorScheme

  static let label = "Compress"

  /// What the switch shows: on only for a ready card set to its copy.
  static func isOn(_ card: DropZoneModel.UploadCard) -> Bool {
    guard case .review(let useOriginal) = card.phase else { return false }
    return card.canCompress && !useOriginal
  }

  static func isEnabled(_ card: DropZoneModel.UploadCard) -> Bool {
    card.phase.isReview && card.canCompress
  }

  /// Why a ready card's switch is off for good, in plain words; nil while
  /// it can be turned or is still being prepared.
  static func disabledReason(_ card: DropZoneModel.UploadCard) -> String? {
    guard card.phase.isReview, !card.canCompress, let prepared = card.prepared else { return nil }
    if DropZoneConvertChoice(prepared: prepared)?.keepsOriginal == true {
      return "Converting is off for this format, so the original is sent."
    }
    switch prepared.originalReason ?? .notSmaller {
    case .notSmaller:
      return "Compressing wouldn't make this image smaller."
    case .notCompressible:
      if prepared.traits?.isAnimated == true { return "Animated images are sent as they are." }
      return prepared.traits?.isTransparent == true
        ? "Transparent images are sent as they are."
        : "Pinax can't compress this format, so the original is sent."
    case .inLibrary:
      return "This image is already in the library, so nothing is sent."
    }
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let enabled = Self.isEnabled(card)
    HStack(spacing: DesignMetrics.dropZone.metaSpacing) {
      Toggle(
        Self.label,
        isOn: Binding(
          get: { Self.isOn(card) },
          set: { model.setCompresses(card.id, $0) })
      )
      .toggleStyle(DropZoneSwitchStyle())
      // On in the app's teal, as the settings' switches.
      .tint(PinaxPalette.accentFill)
      .controlSize(.mini)
      .labelsHidden()
      if showsLabel {
        Text(Self.label)
          .foregroundStyle(palette.primary)
          .pinaxSecondary()
          .lineLimit(1)
          .opacity(enabled ? 1 : DesignMetrics.dropZone.reviewDimmedOpacity)
      }
    }
    // The switch dims itself.
    .disabled(!enabled)
    .fixedSize()
    // Outside `disabled`, so a switch that is off for good still says why.
    .dropZoneHelp(Self.disabledReason(card) ?? Self.label)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(Self.label) \(card.filename)")
    .dropZoneLayout(.reviewSwitch, card: card.id)
  }
}

/// Review's bottom bar, two rows of floating pills over the cards: the
/// batch in numbers beside Compress All | Use Originals, then Cancel (Esc)
/// and Upload (Return) across the rest of the width.
struct DropZoneReviewBar: View {
  @ObservedObject var model: DropZoneModel
  @ObservedObject var settings: DropZoneReviewSettingsState
  /// The app's panel answers Esc and Return; the settings preview must not
  /// take them from the Settings window.
  let handlesKeys: Bool
  @Environment(\.colorScheme) private var colorScheme

  private typealias M = DesignMetrics.dropZone

  static let compressAll = "Compress All"
  static let useOriginals = "Use Originals"
  static let originals = "Originals"
  static let cancel = "Cancel"
  static let upload = "Upload"
  static let cancelSymbol = "xmark.circle.fill"
  static let uploadSymbol = "arrow.up"

  /// The summary pill's words, longest first: `5 images`, the sizes and the
  /// saving; without the sizes; the images symbol, `5` and the saving.
  struct Words: Equatable {
    var lead: String
    var sizes: String?
    var percent: String?
    /// The bare count: the images symbol goes before it.
    var showsSymbol = false
  }

  static let imagesSymbol = "photo.on.rectangle"

  static func words(_ summary: ReviewSummary) -> [Words] {
    var sizes: String?
    var percent: String?
    if summary.sourceBytes > 0 {
      sizes =
        summary.sourceBytes == summary.uploadBytes
        ? PinaxFormat.fileSize(summary.uploadBytes)
        : "\(PinaxFormat.fileSize(summary.sourceBytes)) → \(PinaxFormat.fileSize(summary.uploadBytes))"
      if summary.uploadBytes < summary.sourceBytes {
        percent = CompressCardStatus.percent(
          before: Int(summary.sourceBytes), after: Int(summary.uploadBytes))
      }
    }
    return [
      Words(lead: summary.countText, sizes: sizes, percent: percent),
      Words(lead: summary.countText, sizes: nil, percent: percent),
      Words(lead: "\(summary.count)", sizes: nil, percent: percent, showsSymbol: true),
    ]
  }

  var body: some View {
    let summary = model.reviewSummary
    let words = Self.words(summary)
    VStack(spacing: M.barGap) {
      // Where the panel is narrow the sizes go first, then the word
      // "images" and "Use", and last the symbol; the count and the saving
      // always stay.
      ViewThatFits(in: .horizontal) {
        choiceRow(summary, words[0], short: false)
        choiceRow(summary, words[1], short: false)
        choiceRow(summary, words[2], short: true)
        choiceRow(summary, Self.bare(words[2]), short: true)
      }
      HStack(spacing: M.barGap) {
        cancelButton
        uploadButton(summary)
      }
    }
    .frame(maxWidth: .infinity)
  }

  /// The shortest words without their symbol, for the narrowest bar.
  private static func bare(_ words: Words) -> Words {
    var bare = words
    bare.showsSymbol = false
    return bare
  }

  private func choiceRow(_ summary: ReviewSummary, _ words: Words, short: Bool) -> some View {
    HStack(spacing: M.barGap) {
      summaryPill(words, help: summary.text)
      pair(summary, short: short)
    }
  }

  /// `5 images 8,8 MB → 1,8 MB −83%`, the count bold, the saving green.
  private func summaryPill(_ words: Words, help: String) -> some View {
    HStack(spacing: M.barSummaryGap) {
      summaryWords(words)
        .help(help)
        .frame(maxWidth: .infinity, alignment: .leading)
      batchButton
    }
    .padding(.leading, M.barSummaryPadding)
    .padding(.trailing, (M.barHeight - M.settingsBarButton) / 2)
    .modifier(DropZoneBarPill())
  }

  private var batchButton: some View {
    DropZoneSettingsButton(
      isOpen: settings.target == .batch, size: M.settingsBarButton,
      isEnabled: !model.adjustableReviewCards.isEmpty, label: DropZoneSettingsButton.batchHelp
    ) { [settings] in settings.toggle(.batch) }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DropZoneView.space)) } action: {
      [settings] in settings.batchAnchor = $0
    }
  }

  private func summaryWords(_ words: Words) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    return HStack(spacing: M.barSummaryGap) {
      if words.showsSymbol {
        Image(systemName: Self.imagesSymbol)
          .imageScale(.small)
          .accessibilityHidden(true)
      }
      Text(words.lead).fontWeight(.semibold).foregroundStyle(palette.primary)
      if let sizes = words.sizes {
        Text(sizes)
      }
      if let percent = words.percent {
        Text(percent).fontWeight(.semibold).foregroundStyle(palette.done)
      }
    }
    .foregroundStyle(palette.secondary)
    .pinaxBarLabel()
    .monospacedDigit()
    .lineLimit(1)
    // The bare count gives way rather than push the bar past the panel.
    .fixedSize(horizontal: !words.showsSymbol, vertical: false)
  }

  /// Compress All | Use Originals on one pill, a hairline between; the
  /// choice every ready card already has is in the primary ink.
  private func pair(_ summary: ReviewSummary, short: Bool) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    let allCompressed = summary.canUseOriginals && !summary.canCompressAll
    let allOriginals = summary.canCompressAll && !summary.canUseOriginals
    return HStack(spacing: DesignMetrics.spacing.none) {
      Button(Self.compressAll) { model.setAllCompress(true) }
        .buttonStyle(ReviewPairButtonStyle(isOn: allCompressed, short: short))
        .disabled(!summary.canCompressAll)
      Rectangle()
        .fill(palette.pillStroke)
        .frame(width: M.reviewPairRule, height: M.reviewPairRuleHeight)
      Button(short ? Self.originals : Self.useOriginals) { model.setAllCompress(false) }
        .buttonStyle(ReviewPairButtonStyle(isOn: allOriginals, short: short))
        .disabled(!summary.canUseOriginals)
        .accessibilityLabel(Self.useOriginals)
    }
    .fixedSize()
    .modifier(DropZoneBarPill())
  }

  /// Cancel (Esc): the close glyph on a square pill.
  private var cancelButton: some View {
    keyed(
      Button { model.cancelReview() } label: {
        Image(systemName: Self.cancelSymbol)
      },
      .cancelAction
    )
    .buttonStyle(ReviewCancelButtonStyle())
    .dropZoneHelp(Self.cancel, alignment: .leading)
    .accessibilityLabel(Self.cancel)
  }

  /// Upload N (Return), across the rest of the row in the app's teal.
  private func uploadButton(_ summary: ReviewSummary) -> some View {
    keyed(
      Button { model.uploadReviewed() } label: {
        Label("\(Self.upload) \(summary.count)", systemImage: Self.uploadSymbol)
      },
      .defaultAction
    )
    .buttonStyle(ReviewUploadButtonStyle())
    .disabled(summary.isRecompressing)
  }

  @ViewBuilder
  private func keyed(_ button: some View, _ shortcut: KeyboardShortcut) -> some View {
    if handlesKeys {
      button.keyboardShortcut(shortcut)
    } else {
      button
    }
  }
}

/// Cancel and Upload: 22 pt high, a light ground; Upload in its deep green
/// with white words.
struct ReviewButtonStyle: ButtonStyle {
  let isPrimary: Bool

  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, isPrimary: isPrimary)
  }

  private struct Face: View {
    let configuration: Configuration
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      configuration.label
        .fontWeight(isPrimary ? .semibold : .regular)
        .foregroundStyle(isPrimary ? Color.white : palette.primary)
        .pinaxSecondary()
        .lineLimit(1)
        .padding(.horizontal, DesignMetrics.dropZone.reviewButtonPadding)
        .frame(height: DesignMetrics.dropZone.reviewButtonHeight)
        .background(
          isPrimary ? palette.primaryButton : palette.buttonFill,
          in: RoundedRectangle(cornerRadius: DesignMetrics.dropZone.reviewButtonRadius))
        .opacity(
          isEnabled ? (configuration.isPressed ? 0.7 : 1) : DesignMetrics.dropZone.reviewDimmedOpacity)
        .contentShape(Rectangle())
        .fixedSize()
    }
  }
}

/// One half of Compress All | Use Originals: semibold words, in the
/// primary ink when it is the batch's choice or under the pointer, greyed
/// when there is nothing for it to change.
private struct ReviewPairButtonStyle: ButtonStyle {
  let isOn: Bool
  /// The narrow bar's: the words closer in.
  var short = false

  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, isOn: isOn, short: short)
  }

  private struct Face: View {
    let configuration: Configuration
    let isOn: Bool
    let short: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      let inked = isOn || (hovered && isEnabled)
      configuration.label
        .pinaxBarLabel()
        .fontWeight(.semibold)
        .foregroundStyle(inked ? palette.primary : palette.secondary)
        .lineLimit(1)
        .fixedSize()
        .padding(
          .horizontal,
          short ? DesignMetrics.dropZone.reviewPairShortPadding : DesignMetrics.dropZone.reviewPairPadding)
        .frame(height: DesignMetrics.dropZone.barHeight)
        .opacity(
          isEnabled || isOn
            ? (configuration.isPressed ? 0.6 : 1) : DesignMetrics.dropZone.reviewDimmedOpacity)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
  }
}

/// Cancel: the close glyph in the icons' grey on a 26 pt square bar pill,
/// darker on a lighter pill under the pointer.
private struct ReviewCancelButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration)
  }

  private struct Face: View {
    let configuration: Configuration
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      let palette = DropZonePalette.of(colorScheme)
      let spec = DropZoneGlyph.spec(DropZoneReviewBar.cancelSymbol)
      configuration.label
        .symbolRenderingMode(.monochrome)
        .pinaxGlyph(spec.size, weight: .semibold)
        .offset(y: spec.offset)
        .foregroundStyle(hovered ? palette.primary : palette.secondary)
        .frame(width: DesignMetrics.dropZone.barHeight)
        .modifier(DropZoneBarPill(hovered: hovered))
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: DropZoneChromeMotion.stepBack), value: hovered)
        .onHover { hovered = $0 }
    }
  }
}

/// Upload: white semibold words and arrow on the app's teal, the width of
/// the row, a bar pill's height and rounding with a faint dark rim.
private struct ReviewUploadButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration)
  }

  private struct Face: View {
    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled

    private typealias M = DesignMetrics.dropZone

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: M.pillRadius, style: .continuous)
      configuration.label
        .labelStyle(ReviewUploadLabelStyle())
        .pinaxBarLabel()
        .fontWeight(.semibold)
        .foregroundStyle(Color.white)
        .lineLimit(1)
        .padding(.horizontal, M.barButtonPadding)
        .frame(maxWidth: .infinity)
        .frame(height: M.barHeight)
        .background(PinaxPalette.accentFill, in: shape)
        .overlay(shape.strokeBorder(Color.black.opacity(M.reviewUploadRimOpacity), lineWidth: M.rimWidth))
        .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : M.reviewDimmedOpacity)
        .contentShape(shape)
    }
  }
}

private struct ReviewUploadLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: DesignMetrics.dropZone.barSummaryGap) {
      configuration.icon
      configuration.title
    }
  }
}

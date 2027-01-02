import AppKit
import CatalogCore
import SwiftUI

/// Which of Review's settings popovers is open. The popover itself is
/// mounted over the panel, outside the list's scroll view.
@MainActor
final class DropZoneReviewSettingsState: ObservableObject {
  enum Target: Equatable {
    case card(UUID)
    case batch
  }

  @Published private(set) var target: Target?
  /// The summary pill's button, in the panel's space.
  var batchAnchor = CGRect.zero

  func toggle(_ next: Target) { target = target == next ? nil : next }

  func dismiss() {
    if target != nil { target = nil }
  }
}

/// The sliders glyph on a card, in the summary pill and on a Shelf capsule.
struct DropZoneSettingsButton: View {
  let isOpen: Bool
  var size = DesignMetrics.dropZone.settingsButton
  /// Why it is off; nil while it works.
  var disabledReason: String?
  var isEnabled = true
  let label: String
  let action: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  static let symbol = "slider.horizontal.3"
  static let help = "Settings for This Image"
  static let batchHelp = "Settings for All Images"
  static let compressOff = "Compress is off, so the original is sent."

  private typealias M = DesignMetrics.dropZone

  /// Why a reviewed card's settings cannot change; nil while they can, or
  /// while it is still being prepared.
  @MainActor
  static func disabledReason(_ card: DropZoneModel.UploadCard) -> String? {
    guard card.phase.isReview, card.prepared != nil, !DropZoneModel.canAdjust(card) else {
      return nil
    }
    return card.canCompress ? compressOff : DropZoneReviewSwitch.disabledReason(card)
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    Button(action: action) {
      Image(systemName: Self.symbol)
        .font(.system(size: M.settingsGlyph, weight: .semibold))
        .foregroundStyle(isOpen ? palette.primary : palette.secondary)
        .frame(width: size, height: size)
        .background(
          Circle().fill(palette.primary.opacity(isOpen ? M.settingsOpenGround : M.settingsGround)))
        .contentShape(Circle())
    }
    .buttonStyle(DropZoneUndimmedButtonStyle())
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : M.reviewDimmedOpacity)
    // Outside `disabled`, so a button that is off still says why.
    .dropZoneHelp(disabledReason ?? label, alignment: .trailing)
    .accessibilityLabel(label)
  }
}

/// What the popover shows for the cards it changes; nil where they differ.
struct DropZoneReviewValues: Equatable {
  var quality: Int?
  /// The share of each original's size: the one chosen, or what the
  /// project's longest edge comes to.
  var downscale: Double?
  /// The copies' size, where they all come out alike.
  var pixels: Pixels?
  var keepsMetadata: Bool?

  struct Pixels: Equatable {
    var width: Int
    var height: Int
  }

  @MainActor
  init(cards: [DropZoneModel.UploadCard]) {
    let settings = cards.compactMap(\.reviewSettings)
    func shared<Value: Equatable>(_ values: [Value]) -> Value? {
      guard let first = values.first, values.count == cards.count,
        values.allSatisfy({ $0 == first })
      else { return nil }
      return first
    }
    quality = shared(settings.map(\.quality.percent))
    keepsMetadata = shared(settings.map(\.keepsMetadata))
    // To the percent the readout shows.
    let shares = cards.compactMap(Self.share).map { ($0 * 100).rounded() / 100 }
    downscale = shared(shares)
    pixels = shared(cards.compactMap(Self.pixels))
  }

  @MainActor
  private static func share(_ card: DropZoneModel.UploadCard) -> Double? {
    guard let settings = card.reviewSettings else { return nil }
    if let chosen = settings.downscale { return chosen }
    guard let edge = settings.longestEdge, let width = card.prepared?.sourceWidth,
      let height = card.prepared?.sourceHeight, max(width, height) > edge
    else { return 1 }
    return Double(edge) / Double(max(width, height))
  }

  @MainActor
  private static func pixels(_ card: DropZoneModel.UploadCard) -> Pixels? {
    // The copy itself, once it is made; else worked out from the original.
    if !card.isRecompressing, let width = card.compression?.width, let height = card.compression?.height
    {
      return Pixels(width: width, height: height)
    }
    guard let share = share(card), let width = card.prepared?.sourceWidth,
      let height = card.prepared?.sourceHeight
    else { return nil }
    return Pixels(
      width: max(1, Int((Double(width) * share).rounded())),
      height: max(1, Int((Double(height) * share).rounded())))
  }

  /// `78% · 942 × 2048`.
  var downscaleReadout: String? {
    guard let downscale else { return nil }
    let percent = CompressSettingsPane.downscaleLabel(downscale)
    return pixels.map { "\(percent) · \($0.width) × \($0.height)" } ?? percent
  }

  func isSelected(_ choice: Double) -> Bool {
    downscale.map { abs($0 - choice) < 0.005 } ?? false
  }
}

/// The popover over the panel: a clear layer that closes it, and its card by
/// the button that opened it.
struct DropZoneReviewSettingsOverlay: View {
  @ObservedObject var popover: DropZoneReviewSettingsState
  @ObservedObject var model: DropZoneModel
  let hover: DropZoneHoverPreview
  let isCompact: Bool
  let isShelf: Bool
  let reducesMotion: Bool

  private typealias M = DesignMetrics.dropZone

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .topLeading) {
        if let target = popover.target, let content = content(target) {
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture { popover.dismiss() }
          DropZoneReviewSettingsCard(
            title: content.title, values: content.values, anchor: content.anchor,
            panel: geometry.size, reducesMotion: reducesMotion,
            onChange: { [model] in model.setReviewSetting($0, for: content.ids) },
            dismiss: { popover.dismiss() }
          )
          .id(content.ids)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
      .animation(
        reducesMotion ? .easeOut(duration: DropZoneChromeMotion.stepBack)
          : DropZoneChromeMotion.spring(reducesMotion: false),
        value: popover.target)
    }
  }

  private struct Content {
    let title: String
    let values: DropZoneReviewValues
    let anchor: CGRect
    let ids: Set<UUID>
  }

  private func content(_ target: DropZoneReviewSettingsState.Target) -> Content? {
    switch target {
    case .card(let id):
      guard model.reviewBatch.contains(id), let card = model.cards.first(where: { $0.id == id }),
        DropZoneModel.canAdjust(card), let frame = hover.cardFrames[id]
      else { return nil }
      return Content(
        title: card.filename, values: DropZoneReviewValues(cards: [card]),
        anchor: Self.anchor(card: frame, isCompact: isCompact, isShelf: isShelf), ids: [id])
    case .batch:
      let cards = model.adjustableReviewCards
      guard !cards.isEmpty else { return nil }
      return Content(
        title: Self.batchTitle(cards.count), values: DropZoneReviewValues(cards: cards),
        anchor: popover.batchAnchor, ids: Set(cards.map(\.id)))
    }
  }

  static func batchTitle(_ count: Int) -> String {
    count == 1 ? "All 1 image" : "All \(count) images"
  }

  /// The card's button, from the card's frame: no frame of its own is read.
  static func anchor(card: CGRect, isCompact: Bool, isShelf: Bool) -> CGRect {
    let size = isShelf ? M.settingsImageButton : M.settingsButton
    let inset =
      isShelf ? M.imagePillInset : isCompact ? M.settingsCompactInset : M.settingsButtonInset
    return CGRect(
      x: card.maxX - inset - size, y: card.minY + inset, width: size, height: size)
  }

  /// Below the button, above it where there is no room, else as low as fits;
  /// always inside the panel.
  static func placement(anchor: CGRect, size: CGSize, panel: CGSize) -> (
    origin: CGPoint, isAbove: Bool
  ) {
    let margin = M.settingsPopoverMargin
    let x = max(margin, min(anchor.maxX - size.width, panel.width - margin - size.width))
    let below = anchor.maxY + M.settingsPopoverGap
    if below + size.height <= panel.height - margin {
      return (CGPoint(x: x, y: below), false)
    }
    let above = anchor.minY - M.settingsPopoverGap - size.height
    if above >= margin { return (CGPoint(x: x, y: above), true) }
    return (CGPoint(x: x, y: max(margin, panel.height - margin - size.height)), false)
  }
}

/// Quality, downscale and Keep metadata, for one card or the batch. A
/// drag moves the readout only; the change is made on release.
private struct DropZoneReviewSettingsCard: View {
  let title: String
  let values: DropZoneReviewValues
  let anchor: CGRect
  let panel: CGSize
  let reducesMotion: Bool
  let onChange: (ReviewOverrides.Change) -> Void
  let dismiss: () -> Void

  @AppStorage(CompressionScaleMode.storageKey) private var scaleMode: CompressionScaleMode =
    .quality
  @Environment(\.colorScheme) private var colorScheme
  @State private var slider = CompressionQuality.default.percent
  @State private var liveQuality: Int?
  @State private var size = CGSize(width: DesignMetrics.dropZone.settingsPopoverWidth, height: 210)
  @State private var keys = PopoverEventMonitor()

  static let mixed = "Mixed"

  private typealias M = DesignMetrics.dropZone

  private var width: CGFloat {
    min(M.settingsPopoverWidth, panel.width - 2 * M.settingsPopoverMargin)
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let placed = DropZoneReviewSettingsOverlay.placement(anchor: anchor, size: size, panel: panel)
    let shape = RoundedRectangle(cornerRadius: M.settingsPopoverRadius, style: .continuous)
    let inner = width - 2 * M.settingsPopoverPadding

    VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      Text(title)
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(palette.primary)
        .lineLimit(1)
        .truncationMode(.middle)
      row(
        scaleMode.rowTitle,
        value: (liveQuality ?? values.quality).map {
          CompressCardPopoverState.sliderReadout($0, mode: scaleMode)
        } ?? Self.mixed)
      SettingsCapsuleSlider(
        scaleMode.rowTitle,
        value: $slider,
        scale: SettingsQualitySlider.scale,
        width: inner,
        preset: SettingsQualitySlider.presetLabel,
        fillFromTrailing: true,
        valueLabel: { [scaleMode] in scaleMode.formattedPercent(for: $0) },
        leadingPreset: scaleMode == .quality,
        edgeLineVisible: { [scaleMode] value, _, width in
          SettingsQualitySlider.showsEdgeLine(forPercent: value, mode: scaleMode, width: width)
        },
        accessibilityText: { [scaleMode] in
          SettingsQualitySlider.accessibilityValue(for: CompressionQuality($0), mode: scaleMode)
        },
        onPreview: { liveQuality = $0 },
        onCommit: { final in
          liveQuality = nil
          onChange(.quality(CompressionQuality(final)))
        },
        isMixed: values.quality == nil
      )
      .accessibilityHint(scaleMode.accessibilityHint)
      row(CompressSettingsPane.downscaleTitle, value: values.downscaleReadout ?? Self.mixed)
      downscales(palette)
      Divider()
      HStack {
        Text(CompressSettingsPane.metadataTitle)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(palette.primary)
        Spacer(minLength: DesignMetrics.spacing.s)
        if values.keepsMetadata == nil {
          Text(Self.mixed)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(palette.primary)
        }
        Toggle(
          CompressSettingsPane.metadataTitle,
          isOn: Binding(
            get: { values.keepsMetadata ?? false },
            set: { onChange(.keepsMetadata($0)) })
        )
        .toggleStyle(DropZoneSwitchStyle())
        .tint(PinaxPalette.accentFill)
        .controlSize(.mini)
        .labelsHidden()
      }
    }
    .frame(width: inner, alignment: .leading)
    .padding(M.settingsPopoverPadding)
    .background {
      shape.fill(.regularMaterial)
        .overlay(shape.fill(palette.solid.opacity(0.65)))
        .overlay(shape.strokeBorder(palette.solidRim, lineWidth: M.cardRimWidth))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
    // A click on the card itself does not close it.
    .contentShape(shape)
    .onTapGesture {}
    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    .offset(x: placed.origin.x, y: placed.origin.y)
    .transition(
      reducesMotion
        ? .opacity
        : .opacity.combined(
          with: .scale(scale: 0.96, anchor: placed.isAbove ? .bottomTrailing : .topTrailing)))
    .onChange(of: values.quality, initial: true) { _, quality in
      if let quality { slider = quality }
    }
    .onAppear { keys.start(dismiss) }
    .onDisappear { keys.stop() }
  }

  private func row(_ title: String, value: String) -> some View {
    let palette = DropZonePalette.of(colorScheme)
    return HStack {
      Text(title)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(palette.secondary)
      Spacer(minLength: DesignMetrics.spacing.s)
      Text(value)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(palette.primary)
        .monospacedDigit()
    }
  }

  /// The Compress Zone's choices, in two rows.
  private func downscales(_ palette: DropZonePalette) -> some View {
    let choices = LocalCompressDefaults.downscaleChoices
    let half = choices.count / 2
    let shape = RoundedRectangle(cornerRadius: M.settingsSegmentHeight / 2 + 2, style: .continuous)
    return VStack(spacing: 2) {
      downscaleRow(Array(choices.prefix(half)), palette)
      downscaleRow(Array(choices.dropFirst(half)), palette)
    }
    .padding(2)
    .background(shape.fill(palette.primary.opacity(M.settingsGround)))
  }

  private func downscaleRow(_ choices: [Double], _ palette: DropZonePalette) -> some View {
    HStack(spacing: DesignMetrics.spacing.none) {
      ForEach(choices, id: \.self) { choice in
        let isOn = values.isSelected(choice)
        let label = CompressSettingsPane.downscaleLabel(choice)
        Button {
          onChange(.downscale(choice))
        } label: {
          Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isOn ? Color.white : palette.primary)
            .monospacedDigit()
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: M.settingsSegmentHeight)
            .background {
              if isOn { Capsule().fill(PinaxPalette.accentFill) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(CompressSettingsPane.downscaleTitle) \(label)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
      }
    }
  }
}

/// While the popover is open: Esc and Return close it without reaching
/// Review's Cancel and Upload, and a scroll closes it.
@MainActor
private final class PopoverEventMonitor {
  private var monitor: Any?

  func start(_ dismiss: @escaping () -> Void) {
    stop()
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { event in
      guard event.window is DropZonePanel else { return event }
      if event.type == .scrollWheel {
        MainActor.assumeIsolated { dismiss() }
        return event
      }
      // Esc, Return, Enter.
      guard [53, 36, 76].contains(event.keyCode) else { return event }
      MainActor.assumeIsolated { dismiss() }
      return nil
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

import AppKit
import CatalogCore
import SwiftUI

/// Panel-level hover presets and click capsule-slider state for compress cards.
/// Held by `CompressZoneView` so overlays sit outside `ScrollView` and never clip.
@MainActor
final class CompressCardPopoverState: ObservableObject {
  enum Mode: Equatable {
    case presets(UUID)
    case slider(UUID)
  }

  static let presetRows: [[Int]] = [
    [5, 15, 20, 25, 30],
    [40, 50, 64, 75, 85],
  ]
  static let presets: [Int] = presetRows.flatMap { $0 }
  static let contextPresets: [Int] = [5, 15, 20, 25, 30, 40, 50, 64, 75, 85]

  @Published var mode: Mode?
  /// Anchor frames of each card's compression button in `DropZoneView.space`.
  var anchors: [UUID: CGRect] = [:]

  var hoverIntentDelay: Duration = .milliseconds(60)
  var closeGraceDelay: Duration = .milliseconds(140)

  private var buttonHoveredCardID: UUID?
  private var overlayHoveredCardID: UUID?
  private var suppressedUntilExitCardID: UUID?
  private var hoverIntentTask: Task<Void, Never>?
  private var closeGraceTask: Task<Void, Never>?

  var activeCardID: UUID? {
    switch mode {
    case .presets(let id), .slider(let id): id
    case nil: nil
    }
  }

  func buttonHover(_ inside: Bool, cardID: UUID, enabled: Bool = true) {
    if inside {
      if case .slider = mode { return }
      guard enabled, suppressedUntilExitCardID != cardID else { return }
      closeGraceTask?.cancel()
      closeGraceTask = nil
      if buttonHoveredCardID != cardID {
        hoverIntentTask?.cancel()
        hoverIntentTask = nil
      }
      buttonHoveredCardID = cardID
      if mode == .presets(cardID) { return }
      if case .presets(let other) = mode, other != cardID {
        mode = nil
      }
      let delay = hoverIntentDelay
      hoverIntentTask = Task { @MainActor [weak self] in
        if delay > .zero {
          try? await Task.sleep(for: delay)
        }
        guard let self, !Task.isCancelled else { return }
        if case .slider = self.mode { return }
        guard self.buttonHoveredCardID == cardID,
          self.suppressedUntilExitCardID != cardID
        else { return }
        self.mode = .presets(cardID)
      }
    } else {
      if buttonHoveredCardID == cardID { buttonHoveredCardID = nil }
      if suppressedUntilExitCardID == cardID { suppressedUntilExitCardID = nil }
      hoverIntentTask?.cancel()
      hoverIntentTask = nil
      scheduleCloseIfNeeded(for: cardID)
    }
  }

  func overlayHover(_ inside: Bool, cardID: UUID) {
    if inside {
      overlayHoveredCardID = cardID
      closeGraceTask?.cancel()
      closeGraceTask = nil
    } else {
      if overlayHoveredCardID == cardID { overlayHoveredCardID = nil }
      scheduleCloseIfNeeded(for: cardID)
    }
  }

  func toggleSlider(for cardID: UUID) {
    hoverIntentTask?.cancel()
    hoverIntentTask = nil
    closeGraceTask?.cancel()
    closeGraceTask = nil
    overlayHoveredCardID = nil
    suppressedUntilExitCardID = nil
    if mode == .slider(cardID) {
      mode = nil
    } else {
      mode = .slider(cardID)
    }
  }

  func dismiss(suppressingCard suppressedID: UUID? = nil) {
    guard mode != nil || hoverIntentTask != nil || closeGraceTask != nil || overlayHoveredCardID != nil
    else { return }
    hoverIntentTask?.cancel()
    hoverIntentTask = nil
    closeGraceTask?.cancel()
    closeGraceTask = nil
    overlayHoveredCardID = nil
    if let suppressedID, buttonHoveredCardID == suppressedID {
      suppressedUntilExitCardID = suppressedID
    }
    if mode != nil { mode = nil }
  }

  func forget(_ cardID: UUID) {
    anchors[cardID] = nil
    if buttonHoveredCardID == cardID { buttonHoveredCardID = nil }
    if overlayHoveredCardID == cardID { overlayHoveredCardID = nil }
    if suppressedUntilExitCardID == cardID { suppressedUntilExitCardID = nil }
    if activeCardID == cardID { dismiss() }
  }

  private func scheduleCloseIfNeeded(for cardID: UUID) {
    guard mode == .presets(cardID),
      buttonHoveredCardID != cardID,
      overlayHoveredCardID != cardID
    else { return }
    closeGraceTask?.cancel()
    let delay = closeGraceDelay
    closeGraceTask = Task { @MainActor [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      guard let self, !Task.isCancelled else { return }
      guard self.mode == .presets(cardID),
        self.buttonHoveredCardID != cardID,
        self.overlayHoveredCardID != cardID
      else { return }
      self.mode = nil
    }
  }

  /// Pure panel placement: centered on `anchor.midX`, above `anchor.minY - gap`,
  /// clamped horizontally inside `margin`, and flipped below `anchor.maxY + gap`
  /// when top headroom is insufficient and there is room below.
  static func placement(
    anchor: CGRect,
    overlaySize: CGSize,
    panelSize: CGSize,
    margin: CGFloat = 8,
    gap: CGFloat = 4
  ) -> (origin: CGPoint, flippedBelow: Bool) {
    let maxX = max(margin, panelSize.width - margin - overlaySize.width)
    let x = min(max(anchor.midX - overlaySize.width / 2, margin), maxX)
    let aboveY = anchor.minY - gap - overlaySize.height
    let belowY = anchor.maxY + gap
    if aboveY < margin && panelSize.height - margin - belowY >= overlaySize.height {
      return (CGPoint(x: x, y: belowY), true)
    }
    return (CGPoint(x: x, y: max(aboveY, margin)), false)
  }

  static func contextCompressionValues(current: Int) -> (custom: Int?, presets: [Int]) {
    let custom = contextPresets.contains(current) ? nil : current
    return (custom, contextPresets)
  }

  static func presetLabel(_ strength: Int, mode: CompressionScaleMode = .quality) -> String {
    mode.formattedPercent(for: strength)
  }

  static func contextCompressionLabel(
    _ percent: Int, mode: CompressionScaleMode = .quality
  ) -> String {
    let formatted = mode.formattedPercent(for: percent)
    switch percent {
    case 30: return "\(formatted) (Normal)"
    case 64: return "\(formatted) (Aggressive)"
    default: return formatted
    }
  }

  static func sliderReadout(_ percent: Int, mode: CompressionScaleMode = .quality) -> String {
    let formatted = mode.formattedPercent(for: percent)
    switch percent {
    case 30: return "\(formatted) · Normal"
    case 64: return "\(formatted) · Aggressive"
    default: return formatted
    }
  }

  static func presetAccessibilityLabel(
    _ percent: Int, mode: CompressionScaleMode = .quality
  ) -> String {
    let formatted = mode.formattedPercent(for: percent)
    switch percent {
    case 30: return "\(formatted), Normal"
    case 64: return "\(formatted), Aggressive"
    default: return formatted
    }
  }

  static func downscaleLabel(_ scale: Double) -> String {
    scale >= 1.0 ? "Original (100%)" : "\(Int((scale * 100).rounded()))%"
  }
}

/// Top-level overlay mounted on `CompressZoneView` outside `ScrollView`.
struct CompressCardPopoverOverlay: View {
  @ObservedObject var popover: CompressCardPopoverState
  @ObservedObject var model: CompressZoneModel
  let panelSize: CGSize
  let reducesMotion: Bool

  var body: some View {
    if let mode = popover.mode {
      switch mode {
      case .presets(let cardID):
        if let card = model.cards.first(where: { $0.id == cardID }),
          let anchor = popover.anchors[cardID],
          panelSize.width > 0, panelSize.height > 0
        {
          PresetsStack(
            card: card,
            anchor: anchor,
            panelSize: panelSize,
            reducesMotion: reducesMotion,
            popover: popover,
            model: model,
            preferences: model.preferences
          )
          .id(cardID)
        }
      case .slider(let cardID):
        if let card = model.cards.first(where: { $0.id == cardID }),
          let anchor = popover.anchors[cardID],
          panelSize.width > 0, panelSize.height > 0
        {
          ZStack(alignment: .topLeading) {
            Color.clear
              .frame(width: panelSize.width, height: panelSize.height)
              .contentShape(Rectangle())
              .onTapGesture { popover.dismiss() }

            SliderPopoverCard(
              card: card,
              anchor: anchor,
              panelSize: panelSize,
              reducesMotion: reducesMotion,
              popover: popover,
              model: model,
              preferences: model.preferences
            )
            .id(cardID)
          }
          .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
        }
      }
    }
  }
}

private struct PresetsStack: View {
  let card: CompressZoneModel.Card
  let anchor: CGRect
  let panelSize: CGSize
  let reducesMotion: Bool
  @ObservedObject var popover: CompressCardPopoverState
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var preferences: LocalCompressPreferences

  @Environment(\.colorScheme) private var colorScheme
  @State private var open = false
  @State private var hoveredPreset: Int?
  @State private var stackSize = CGSize(width: 226, height: 48)

  private static let bridgeOverlap: CGFloat = 6

  var body: some View {
    let activePercent = card.effectiveCompression(default: preferences.quality).percent
    let scaleMode = preferences.scaleMode
    let placed = CompressCardPopoverState.placement(
      anchor: anchor, overlaySize: stackSize, panelSize: panelSize, margin: 4)
    let rows = CompressCardPopoverState.presetRows
    let rowCount = rows.count

    VStack(spacing: 4) {
      ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
        let distanceFromButton = placed.flippedBelow ? rowIdx : (rowCount - 1 - rowIdx)
        HStack(spacing: 4) {
          ForEach(Array(row.enumerated()), id: \.element) { colIdx, preset in
            PresetPill(
              preset: preset,
              scaleMode: scaleMode,
              isActive: preset == activePercent,
              isHovered: hoveredPreset == preset,
              open: open,
              flippedBelow: placed.flippedBelow,
              staggerIndex: distanceFromButton * 2 + colIdx,
              closedOffsetY: (placed.flippedBelow ? -1 : 1) * CGFloat(distanceFromButton + 1) * 6,
              reducesMotion: reducesMotion,
              onSelect: {
                popover.dismiss(suppressingCard: card.id)
                model.setCompression(card.id, CompressionQuality(preset))
              },
              onHoverChanged: { inside in
                hoveredPreset = inside ? preset : (hoveredPreset == preset ? nil : hoveredPreset)
              }
            )
          }
        }
      }
    }
    .fixedSize()
    .onGeometryChange(for: CGSize.self) { $0.size } action: { stackSize = $0 }
    // Hit-test bridge extending across the 4 pt gap so pointer travel stays seamless.
    .padding(placed.flippedBelow ? .top : .bottom, Self.bridgeOverlap)
    .contentShape(Rectangle())
    .onHover { popover.overlayHover($0, cardID: card.id) }
    .offset(
      x: placed.origin.x,
      y: placed.origin.y - (placed.flippedBelow ? Self.bridgeOverlap : 0)
    )
    .onAppear { open = true }
  }
}

private struct PresetPill: View {
  let preset: Int
  let scaleMode: CompressionScaleMode
  let isActive: Bool
  let isHovered: Bool
  let open: Bool
  let flippedBelow: Bool
  let staggerIndex: Int
  let closedOffsetY: CGFloat
  let reducesMotion: Bool
  let onSelect: () -> Void
  let onHoverChanged: (Bool) -> Void

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let appearAnimation: Animation? = reducesMotion
      ? .easeOut(duration: 0.1)
      : .spring(response: 0.16, dampingFraction: 0.68).delay(Double(staggerIndex) * 0.012)

    Button(action: onSelect) {
      Text(CompressCardPopoverState.presetLabel(preset, mode: scaleMode))
        .font(.system(size: 11, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(isActive ? Color.white : palette.primary)
        .padding(.horizontal, 7)
        .frame(minWidth: 46)
        .frame(height: 22)
        .background { pillBackground(palette: palette) }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .compositingGroup()
    .scaleEffect(isHovered ? 1.10 : 1)
    .animation(
      reducesMotion ? nil : .spring(response: 0.2, dampingFraction: 0.65),
      value: isHovered
    )
    .opacity(open ? 1 : 0)
    .scaleEffect(
      reducesMotion ? 1 : (open ? 1 : 0.72),
      anchor: flippedBelow ? .top : .bottom
    )
    .offset(y: reducesMotion ? 0 : (open ? 0 : closedOffsetY))
    .animation(appearAnimation, value: open)
    .onHover(perform: onHoverChanged)
    .accessibilityLabel(CompressCardPopoverState.presetAccessibilityLabel(preset, mode: scaleMode))
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }

  private func pillBackground(palette: DropZonePalette) -> some View {
    Capsule()
      .fill(isActive ? PinaxPalette.accentFill : palette.solid)
      .overlay {
        if !isActive {
          Capsule()
            .strokeBorder(
              isHovered ? PinaxPalette.accentFill : palette.solidRim,
              lineWidth: isHovered ? 1 : 0.5)
        }
      }
      .shadow(color: .black.opacity(0.14), radius: 3, y: 1.5)
  }
}

private struct SliderPopoverCard: View {
  let card: CompressZoneModel.Card
  let anchor: CGRect
  let panelSize: CGSize
  let reducesMotion: Bool
  @ObservedObject var popover: CompressCardPopoverState
  @ObservedObject var model: CompressZoneModel
  @ObservedObject var preferences: LocalCompressPreferences

  @Environment(\.colorScheme) private var colorScheme
  @StateObject private var session = SliderKeySession()
  @State private var cardSize: CGSize

  private var sliderWidth: CGFloat {
    min(192, max(150, panelSize.width - 56))
  }

  init(
    card: CompressZoneModel.Card,
    anchor: CGRect,
    panelSize: CGSize,
    reducesMotion: Bool,
    popover: CompressCardPopoverState,
    model: CompressZoneModel,
    preferences: LocalCompressPreferences
  ) {
    self.card = card
    self.anchor = anchor
    self.panelSize = panelSize
    self.reducesMotion = reducesMotion
    self.popover = popover
    self.model = model
    self.preferences = preferences
    let initialSliderWidth = min(192, max(150, panelSize.width - 56))
    _cardSize = State(initialValue: CGSize(width: initialSliderWidth + 20, height: 64))
  }

  var body: some View {
    let palette = DropZonePalette.of(colorScheme)
    let scaleMode = preferences.scaleMode
    let initialPercent = card.effectiveCompression(default: preferences.quality).percent
    let displayedPercent = session.liveValue ?? session.value
    let placed = CompressCardPopoverState.placement(
      anchor: anchor, overlaySize: cardSize, panelSize: panelSize)
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(scaleMode.rowTitle)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(palette.secondary)
        Spacer(minLength: 8)
        Text(CompressCardPopoverState.sliderReadout(displayedPercent, mode: scaleMode))
          .font(.system(size: 11, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(palette.primary)
      }
      .frame(width: sliderWidth)

      SettingsCapsuleSlider(
        scaleMode.rowTitle,
        value: $session.value,
        scale: SettingsQualitySlider.scale,
        width: sliderWidth,
        preset: SettingsQualitySlider.presetLabel,
        fillFromTrailing: true,
        valueLabel: { scaleMode.formattedPercent(for: $0) },
        leadingPreset: scaleMode == .quality,
        edgeLineVisible: { value, _, width in
          SettingsQualitySlider.showsEdgeLine(forPercent: value, mode: scaleMode, width: width)
        },
        accessibilityText: {
          SettingsQualitySlider.accessibilityValue(for: CompressionQuality($0), mode: scaleMode)
        },
        onPreview: { session.liveValue = $0 },
        onCommit: { final in
          session.liveValue = nil
          popover.dismiss(suppressingCard: card.id)
          if card.phase == .restored || final != initialPercent {
            model.setCompression(card.id, CompressionQuality(final))
          }
        }
      )
      .accessibilityHint(scaleMode.accessibilityHint)
    }
    .fixedSize()
    .padding(10)
    .background {
      shape.fill(.regularMaterial)
        .overlay(shape.fill(palette.solid.opacity(0.65)))
        .overlay(shape.strokeBorder(palette.solidRim, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
    .offset(x: placed.origin.x, y: placed.origin.y)
    .transition(reducesMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
    .onAppear {
      session.start(
        initialPercent: initialPercent,
        cardID: card.id,
        popover: popover,
        model: model)
    }
    .onDisappear { session.stop() }
  }
}

@MainActor
private final class SliderKeySession: ObservableObject {
  @Published var value: Int = CompressionQuality.default.percent
  @Published var liveValue: Int?
  private var keyMonitor: Any?

  deinit {
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
    }
  }

  func start(
    initialPercent: Int,
    cardID: UUID,
    popover: CompressCardPopoverState,
    model: CompressZoneModel
  ) {
    value = initialPercent
    liveValue = nil
    stop()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
      [weak self, weak popover, weak model] event in
      guard let self, let popover else { return event }
      switch event.keyCode {
      case 53:  // Esc
        MainActor.assumeIsolated { popover.dismiss() }
        return nil
      case 123:  // Left arrow
        MainActor.assumeIsolated {
          self.step(by: -1, cardID: cardID, model: model)
        }
        return nil
      case 124:  // Right arrow
        MainActor.assumeIsolated {
          self.step(by: 1, cardID: cardID, model: model)
        }
        return nil
      case 36, 76:  // Return / Enter
        MainActor.assumeIsolated { popover.dismiss() }
        return nil
      default:
        return event
      }
    }
  }

  func stop() {
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
      self.keyMonitor = nil
    }
  }

  private func step(by delta: Int, cardID: UUID, model: CompressZoneModel?) {
    let base = liveValue ?? value
    let next = CompressionQuality(base + delta).percent
    guard next != value else { return }
    liveValue = nil
    value = next
    model?.setCompression(cardID, CompressionQuality(next))
  }
}

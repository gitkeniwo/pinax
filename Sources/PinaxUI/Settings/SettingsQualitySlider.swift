import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// The compression capsule over 5%–100%, shared between Projects ▸
/// Compression, Settings ▸ Compress, Batch Compress, and Optimize: every
/// whole percent, no magnetic snapping, preset ticks at 30 and 64.
struct SettingsQualitySlider: View {
  let title: String
  @Binding var quality: CompressionQuality
  private let explicitMode: CompressionScaleMode?
  @AppStorage(CompressionScaleMode.storageKey) private var storedMode: CompressionScaleMode = .quality

  private var activeMode: CompressionScaleMode {
    explicitMode ?? storedMode
  }

  init(_ title: String, quality: Binding<CompressionQuality>, mode: CompressionScaleMode? = nil) {
    self.title = title
    self._quality = quality
    self.explicitMode = mode
  }

  static let scale = SettingsCapsuleSlider.Scale(
    range: CompressionQuality.range, step: 1, ticks: CompressionQuality.ticks)
  static let bounds = Double(CompressionQuality.range.lowerBound)...Double(CompressionQuality.range.upperBound)

  /// Horizontal divider coordinate (pt) for `percent` (clamped to 5...100).
  /// Formula: `x = (p - 5) * 220 / 95`.
  static func x(forPercent percent: Int) -> CGFloat {
    SettingsCapsuleSlider.x(for: percent, in: scale)
  }

  /// Whole percentage (clamped to 5...100, rounded without snapping) for a horizontal point `x`.
  static func percent(forX x: CGFloat) -> Int {
    SettingsCapsuleSlider.value(forX: x, in: scale)
  }

  /// Display preset label for exact reference values only.
  static func presetLabel(for percent: Int) -> String? {
    switch percent {
    case 30: return "Normal"
    case 64: return "Aggressive"
    default: return nil
    }
  }

  /// Spoken accessibility value, e.g. `"70%, Normal"` (Quality) or `"−30%, Normal"` (Compression).
  static func accessibilityValue(
    for quality: CompressionQuality, mode: CompressionScaleMode = .quality
  ) -> String {
    let formatted = mode.formattedPercent(for: quality.percent)
    if let preset = presetLabel(for: quality.percent) {
      return "\(formatted), \(preset)"
    }
    return formatted
  }

  /// The inner edge handle is drawn only when the green fill is at least 16 pt
  /// wide and the handle will not collide with the active percentage label.
  static func showsEdgeLine(
    forPercent percent: Int,
    mode: CompressionScaleMode = .quality,
    width: CGFloat = Metrics.qualityCapsuleWidth
  ) -> Bool {
    let clamped = CompressionQuality(percent).percent
    let dividerX = SettingsCapsuleSlider.x(for: clamped, in: scale, width: width)
    let greenWidth = width - dividerX
    guard greenWidth >= Metrics.qualityEdgeLineMinFillWidth else { return false }
    switch mode {
    case .quality:
      return greenWidth >= 48
    case .compression:
      return dividerX >= 48
    }
  }

  /// Whether a preset tick notch falls inside the green (remaining quality) portion of the capsule.
  static func isTickInFill(tickPercent: Int, currentPercent: Int) -> Bool {
    CompressionQuality(tickPercent).percent >= CompressionQuality(currentPercent).percent
  }

  var body: some View {
    let mode = activeMode
    SettingsCapsuleSlider(
      title,
      value: Binding(get: { quality.percent }, set: { quality = CompressionQuality($0) }),
      scale: Self.scale,
      preset: Self.presetLabel,
      fillFromTrailing: true,
      valueLabel: { mode.formattedPercent(for: $0) },
      leadingPreset: mode == .quality,
      edgeLineVisible: { value, _, width in
        Self.showsEdgeLine(forPercent: value, mode: mode, width: width)
      },
      accessibilityText: { Self.accessibilityValue(for: CompressionQuality($0), mode: mode) }
    )
    .accessibilityHint(mode.accessibilityHint)
  }
}

/// Settings ▸ Drop Zone ▸ Look ▸ Transparency: the quality capsule's look
/// over 0%–100% in steps of 5.
struct SettingsTransparencySlider: View {
  let title: String
  @Binding var value: Int

  init(_ title: String, value: Binding<Int>) {
    self.title = title
    self._value = value
  }

  static let scale = SettingsCapsuleSlider.Scale(
    range: DropZoneTransparency.range, step: DropZoneTransparency.step, ticks: [])

  var body: some View {
    SettingsCapsuleSlider(title, value: $value, scale: Self.scale, preset: { _ in nil })
  }
}

/// A custom capsule-fill control over a range of whole numbers, shown as
/// percentages.
///
/// The full 220 × 24 area accepts clicks and drags; drags update only local
/// state with implicit animations disabled and commit once on release.
/// Values land on the scale's steps, with no magnetic snapping beyond them.
/// Arrow keys move one step and commit immediately.
struct SettingsCapsuleSlider: View {
  /// The values the control can take, and the preset notches drawn on it.
  struct Scale: Equatable {
    let range: ClosedRange<Int>
    let step: Int
    let ticks: [Int]

    func clamped(_ value: Int) -> Int {
      let stepped = range.lowerBound
        + Int((Double(value - range.lowerBound) / Double(step)).rounded()) * step
      return min(max(stepped, range.lowerBound), range.upperBound)
    }
  }

  let title: String
  @Binding var value: Int
  let scale: Scale
  let width: CGFloat
  let preset: (Int) -> String?
  let fillFromTrailing: Bool
  let valueLabel: ((Int) -> String)?
  let leadingPreset: Bool
  let edgeLineVisible: ((Int, Scale, CGFloat) -> Bool)?
  let accessibilityText: ((Int) -> String)?
  let onPreview: ((Int) -> Void)?
  let onCommit: ((Int) -> Void)?
  /// Stands for several values that differ: an empty capsule until a drag.
  let isMixed: Bool

  @Environment(\.isEnabled) private var isEnabled
  @FocusState private var isFocused: Bool
  /// The value shown mid-drag; nil at rest so the control reflects the binding.
  @State private var dragValue: Int?
  @State private var tickCrossCount = 0

  init(
    _ title: String, value: Binding<Int>, scale: Scale,
    width: CGFloat = Metrics.qualityCapsuleWidth,
    preset: @escaping (Int) -> String?,
    fillFromTrailing: Bool = false,
    valueLabel: ((Int) -> String)? = nil,
    leadingPreset: Bool = false,
    edgeLineVisible: ((Int, Scale, CGFloat) -> Bool)? = nil,
    accessibilityText: ((Int) -> String)? = nil,
    onPreview: ((Int) -> Void)? = nil,
    onCommit: ((Int) -> Void)? = nil,
    isMixed: Bool = false
  ) {
    self.title = title
    self._value = value
    self.scale = scale
    self.width = width
    self.preset = preset
    self.fillFromTrailing = fillFromTrailing
    self.valueLabel = valueLabel
    self.leadingPreset = leadingPreset
    self.edgeLineVisible = edgeLineVisible
    self.accessibilityText = accessibilityText
    self.onPreview = onPreview
    self.onCommit = onCommit
    self.isMixed = isMixed
  }

  /// Horizontal divider / fill coordinate (pt) for `value`, clamped to the scale.
  static func x(
    for value: Int, in scale: Scale, width: CGFloat = Metrics.qualityCapsuleWidth
  ) -> CGFloat {
    let clamped = min(max(value, scale.range.lowerBound), scale.range.upperBound)
    let span = CGFloat(scale.range.upperBound - scale.range.lowerBound)
    return CGFloat(clamped - scale.range.lowerBound) * width / span
  }

  /// The value on the scale's steps nearest a horizontal point `x`.
  static func value(
    forX x: CGFloat, in scale: Scale, width: CGFloat = Metrics.qualityCapsuleWidth
  ) -> Int {
    let span = Double(scale.range.upperBound - scale.range.lowerBound)
    let fraction = Double(x / max(width, 1))
    let raw = Double(scale.range.lowerBound) + fraction * span
    return scale.clamped(Int(raw.rounded()))
  }

  /// Spoken accessibility value, e.g. `"30%, Normal"` or `"50%"`.
  static func accessibilityValue(for value: Int, preset: (Int) -> String?) -> String {
    if let preset = preset(value) {
      return "\(value)%, \(preset)"
    }
    return "\(value)%"
  }

  /// The inner edge handle is drawn only when the fill is at least 16 pt wide.
  static func showsEdgeLine(
    for value: Int, in scale: Scale, width: CGFloat = Metrics.qualityCapsuleWidth
  ) -> Bool {
    x(for: value, in: scale, width: width) >= Metrics.qualityEdgeLineMinFillWidth
  }

  private var shown: Int {
    dragValue ?? scale.clamped(value)
  }

  private func commit(_ next: Int) {
    if next != value { value = next }
  }

  private func step(by steps: Int) -> KeyPress.Result {
    guard isEnabled else { return .ignored }
    let next = scale.clamped(shown + steps * scale.step)
    dragValue = nil
    commit(next)
    onCommit?(next)
    return .handled
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        guard isEnabled else { return }
        let next = Self.value(forX: value.location.x, in: scale, width: width)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          dragValue = next
        }
        onPreview?(next)
      }
      .onEnded { value in
        guard isEnabled else { return }
        let final = Self.value(forX: value.location.x, in: scale, width: width)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          dragValue = nil
        }
        commit(final)
        onCommit?(final)
      }
  }

  var body: some View {
    let current = shown
    let dividerX = Self.x(for: current, in: scale, width: width)
    let isBlank = isMixed && dragValue == nil
    let fillWidth = isBlank ? 0 : fillFromTrailing ? (width - dividerX) : dividerX
    let capsuleShape = Capsule()
    let formattedValue = valueLabel?(current) ?? "\(current)%"
    let presetText = preset(current)
    let showEdge =
      !isBlank
      && (edgeLineVisible?(current, scale, width)
        ?? Self.showsEdgeLine(for: current, in: scale, width: width))
    let edgeX = fillFromTrailing
      ? dividerX + Metrics.qualityEdgeLineTrailingInset + Metrics.qualityEdgeLineWidth / 2
      : dividerX - Metrics.qualityEdgeLineTrailingInset - Metrics.qualityEdgeLineWidth / 2
    let a11yValue =
      accessibilityText?(current)
      ?? Self.accessibilityValue(for: current, preset: preset)

    ZStack(alignment: .leading) {
      if isFocused && isEnabled {
        capsuleShape
          .inset(by: -Metrics.qualityFocusRingWidth / 2)
          .stroke(PinaxPalette.Settings.qualityFocusRing, lineWidth: Metrics.qualityFocusRingWidth)
          .frame(width: width, height: Metrics.qualityCapsuleHeight)
      }

      ZStack(alignment: fillFromTrailing ? .trailing : .leading) {
        capsuleShape
          .fill(PinaxPalette.Settings.qualityTrack)

        LinearGradient(
          colors: [PinaxPalette.Settings.qualityFillTop, PinaxPalette.Settings.qualityFillBottom],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(width: max(0, fillWidth), height: Metrics.qualityCapsuleHeight)

        ForEach(scale.ticks, id: \.self) { tick in
          let inFill = fillFromTrailing ? (tick >= current) : (tick <= current)
          Rectangle()
            .fill(
              inFill
                ? PinaxPalette.Settings.qualityTickFilled
                : PinaxPalette.Settings.qualityTick
            )
            .frame(width: Metrics.qualityTickWidth, height: Metrics.qualityTickHeight)
            .position(x: Self.x(for: tick, in: scale, width: width), y: Metrics.qualityCapsuleHeight / 2)
        }

        if showEdge {
          RoundedRectangle(cornerRadius: Metrics.qualityEdgeLineRadius, style: .continuous)
            .fill(PinaxPalette.Settings.qualityEdgeLine)
            .frame(width: Metrics.qualityEdgeLineWidth, height: Metrics.qualityEdgeLineHeight)
            .position(x: edgeX, y: Metrics.qualityCapsuleHeight / 2)
            .allowsHitTesting(false)
        }

        HStack {
          if leadingPreset {
            if let presetText {
              Text(presetText)
                .font(.system(size: Metrics.qualityLabelFontSize, weight: .regular))
                .foregroundStyle(PinaxPalette.Settings.qualityPresetText)
            }
            Spacer(minLength: 0)
            Text(formattedValue)
              .font(.system(size: Metrics.qualityLabelFontSize, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(fillWidth >= 32 ? Color.white : Color.primary)
          } else {
            // Near the leading end the value would straddle the fill's edge,
            // so it moves inside the fill.
            let insideFill = fillFromTrailing && dividerX < 48
            Text(formattedValue)
              .font(.system(size: Metrics.qualityLabelFontSize, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(fillFromTrailing && !insideFill ? Color.primary : Color.white)
              .padding(.leading, insideFill ? dividerX : 0)
            Spacer(minLength: 0)
            if let presetText {
              Text(presetText)
                .font(.system(size: Metrics.qualityLabelFontSize, weight: .regular))
                .foregroundStyle(
                  fillFromTrailing ? Color.white.opacity(0.9) : PinaxPalette.Settings.qualityPresetText)
            }
          }
        }
        .padding(.horizontal, Metrics.qualityLabelHorizontalInset)
        .opacity(isBlank ? 0 : 1)
        .allowsHitTesting(false)

        capsuleShape
          .strokeBorder(
            PinaxPalette.Settings.qualityTrackBorder,
            lineWidth: Metrics.qualityCapsuleStrokeWidth
          )
      }
      .frame(width: width, height: Metrics.qualityCapsuleHeight)
      .clipShape(capsuleShape)
    }
    .frame(width: width, height: Metrics.qualityHitHeight)
    .contentShape(Rectangle())
    .gesture(dragGesture)
    .focusable(isEnabled)
    .focused($isFocused)
    .focusEffectDisabled()
    .onKeyPress(.leftArrow) { step(by: -1) }
    .onKeyPress(.rightArrow) { step(by: 1) }
    .onChange(of: current) { oldValue, newValue in
      guard oldValue != newValue else { return }
      let crossed = scale.ticks.contains { tick in
        (oldValue < tick && newValue >= tick) || (oldValue > tick && newValue <= tick)
      }
      if crossed { tickCrossCount += 1 }
    }
    .sensoryFeedback(.alignment, trigger: tickCrossCount)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(isBlank ? "Mixed" : a11yValue)
    .accessibilityAdjustableAction { direction in
      guard isEnabled else { return }
      switch direction {
      case .increment:
        dragValue = nil
        commit(scale.clamped(current + scale.step))
      case .decrement:
        dragValue = nil
        commit(scale.clamped(current - scale.step))
      @unknown default:
        break
      }
    }
  }
}

import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Custom capsule-fill quality control over 40%–100%, shared between
/// Projects ▸ Compression and Maintenance ▸ Optimize Images.
///
/// The full 220 × 32 area accepts clicks and drags; drags update only local
/// state with implicit animations disabled and commit once on release.
/// No magnetic snapping is applied. Arrow keys step by 1% and commit
/// immediately.
struct SettingsQualitySlider: View {
  let title: String
  @Binding var quality: CompressionQuality

  @Environment(\.isEnabled) private var isEnabled
  @FocusState private var isFocused: Bool
  /// The percentage shown mid-drag; nil at rest so the control reflects the binding.
  @State private var dragPercent: Int?
  @State private var tickCrossCount = 0

  init(_ title: String, quality: Binding<CompressionQuality>) {
    self.title = title
    self._quality = quality
  }

  static let bounds = Double(CompressionQuality.range.lowerBound)...Double(CompressionQuality.range.upperBound)

  /// Horizontal center (pt) of the knob and fill boundary for `percent` (clamped to 40...100).
  /// Formula: `x = 12 + (p - 40) * 196 / 60`.
  static func x(forPercent percent: Int) -> CGFloat {
    let clamped = CompressionQuality(percent).percent
    let lower = CompressionQuality.range.lowerBound
    let span = CGFloat(CompressionQuality.range.upperBound - lower)
    return Metrics.qualityCapsuleInset + CGFloat(clamped - lower) * Metrics.qualityTrackWidth / span
  }

  /// Whole percentage (clamped to 40...100, rounded without snapping) for a horizontal point `x`.
  static func percent(forX x: CGFloat) -> Int {
    let lower = Double(CompressionQuality.range.lowerBound)
    let span = Double(CompressionQuality.range.upperBound - CompressionQuality.range.lowerBound)
    let fraction = Double((x - Metrics.qualityCapsuleInset) / Metrics.qualityTrackWidth)
    let raw = lower + fraction * span
    return CompressionQuality(Int(raw.rounded())).percent
  }

  /// Display preset label shown next to the percentage for exact reference values only.
  static func presetLabel(for percent: Int) -> String? {
    switch percent {
    case 60: return "Low"
    case 75: return "Medium"
    case 85: return "High"
    default: return nil
    }
  }

  /// Spoken accessibility value, e.g. `"85%, High"` or `"74%"`.
  static func accessibilityValue(for quality: CompressionQuality) -> String {
    if let preset = presetLabel(for: quality.percent) {
      return "\(quality.percent)%, \(preset)"
    }
    return "\(quality.percent)%"
  }

  /// A tick notch is drawn only on the unfilled side and only when clear of the knob.
  static func isTickVisible(tickPercent: Int, currentPercent: Int) -> Bool {
    let tickX = x(forPercent: tickPercent)
    let knobX = x(forPercent: currentPercent)
    return tickX - Metrics.qualityTickWidth / 2 > knobX + Metrics.qualityKnobWidth / 2
  }

  private var shown: CompressionQuality {
    dragPercent.map { CompressionQuality($0) } ?? quality
  }

  private func commit(_ percent: Int) {
    let next = CompressionQuality(percent)
    if next != quality { quality = next }
  }

  private func step(by delta: Int) -> KeyPress.Result {
    guard isEnabled else { return .ignored }
    let next = CompressionQuality(shown.percent + delta).percent
    dragPercent = nil
    commit(next)
    return .handled
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        guard isEnabled else { return }
        let next = Self.percent(forX: value.location.x)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          dragPercent = next
        }
      }
      .onEnded { value in
        guard isEnabled else { return }
        let finalPercent = Self.percent(forX: value.location.x)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          dragPercent = nil
        }
        commit(finalPercent)
      }
  }

  var body: some View {
    let current = shown
    let knobX = Self.x(forPercent: current.percent)
    let capsuleShape = Capsule()
    let knobShape = RoundedRectangle(cornerRadius: Metrics.qualityKnobRadius, style: .continuous)

    ZStack(alignment: .leading) {
      if isFocused && isEnabled {
        capsuleShape
          .inset(by: -Metrics.qualityFocusRingWidth / 2)
          .stroke(PinaxPalette.Settings.qualityFocusRing, lineWidth: Metrics.qualityFocusRingWidth)
          .frame(width: Metrics.qualityCapsuleWidth, height: Metrics.qualityCapsuleHeight)
      }

      ZStack(alignment: .leading) {
        capsuleShape
          .fill(PinaxPalette.Settings.qualityTrack)

        LinearGradient(
          colors: [PinaxPalette.Settings.qualityFillTop, PinaxPalette.Settings.qualityFillBottom],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(width: knobX, height: Metrics.qualityCapsuleHeight)
        .frame(
          width: Metrics.qualityCapsuleWidth,
          height: Metrics.qualityCapsuleHeight,
          alignment: .leading
        )
        .clipShape(capsuleShape)

        capsuleShape
          .strokeBorder(
            PinaxPalette.Settings.qualityTrackBorder,
            lineWidth: Metrics.qualityCapsuleStrokeWidth
          )

        ForEach(CompressionQuality.ticks, id: \.self) { tick in
          if Self.isTickVisible(tickPercent: tick, currentPercent: current.percent) {
            Rectangle()
              .fill(PinaxPalette.Settings.qualityTick)
              .frame(width: Metrics.qualityTickWidth, height: Metrics.qualityTickHeight)
              .position(x: Self.x(forPercent: tick), y: Metrics.qualityCapsuleHeight / 2)
          }
        }

        HStack(spacing: Metrics.qualityLabelSpacing) {
          Text("\(current.percent)%")
            .font(.system(size: Metrics.qualityLabelFontSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color.white)
          if let preset = Self.presetLabel(for: current.percent) {
            Text(preset)
              .font(.system(size: Metrics.qualityLabelFontSize, weight: .regular))
              .foregroundStyle(PinaxPalette.Settings.qualityPresetText)
          }
        }
        .padding(.leading, Metrics.qualityLabelLeading)
        .allowsHitTesting(false)
      }
      .frame(width: Metrics.qualityCapsuleWidth, height: Metrics.qualityCapsuleHeight)

      knobShape
        .fill(Color.white)
        .overlay(
          knobShape.strokeBorder(
            PinaxPalette.Settings.qualityKnobBorder,
            lineWidth: Metrics.qualityKnobStrokeWidth
          )
        )
        .frame(width: Metrics.qualityKnobWidth, height: Metrics.qualityKnobHeight)
        .shadow(
          color: .black.opacity(0.5),
          radius: Metrics.qualityKnobShadowRadius,
          y: Metrics.qualityKnobShadowY
        )
        .position(x: knobX, y: Metrics.qualityKnobHeight / 2)
        .allowsHitTesting(false)
    }
    .frame(width: Metrics.qualityCapsuleWidth, height: Metrics.qualityKnobHeight)
    .contentShape(Rectangle())
    .gesture(dragGesture)
    .focusable(isEnabled)
    .focused($isFocused)
    .focusEffectDisabled()
    .onKeyPress(.leftArrow) { step(by: -1) }
    .onKeyPress(.rightArrow) { step(by: 1) }
    .onChange(of: current.percent) { oldValue, newValue in
      guard oldValue != newValue else { return }
      let crossed = CompressionQuality.ticks.contains { tick in
        (oldValue < tick && newValue >= tick) || (oldValue > tick && newValue <= tick)
      }
      if crossed { tickCrossCount += 1 }
    }
    .sensoryFeedback(.alignment, trigger: tickCrossCount)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(Self.accessibilityValue(for: current))
    .accessibilityAdjustableAction { direction in
      guard isEnabled else { return }
      switch direction {
      case .increment:
        dragPercent = nil
        commit(CompressionQuality(current.percent + 1).percent)
      case .decrement:
        dragPercent = nil
        commit(CompressionQuality(current.percent - 1).percent)
      @unknown default:
        break
      }
    }
    .padding(.vertical, -Metrics.qualityRowVerticalOutset)
  }
}

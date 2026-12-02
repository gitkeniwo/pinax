import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Custom capsule-fill quality control over 40%–100%, shared between
/// Projects ▸ Compression and Maintenance ▸ Optimize Images.
///
/// The full 220 × 24 area accepts clicks and drags; drags update only local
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

  /// Horizontal fill width (pt) for `percent` (clamped to 40...100).
  /// Formula: `x = (p - 40) * 220 / 60`.
  static func x(forPercent percent: Int) -> CGFloat {
    let clamped = CompressionQuality(percent).percent
    let lower = CompressionQuality.range.lowerBound
    let span = CGFloat(CompressionQuality.range.upperBound - lower)
    return CGFloat(clamped - lower) * Metrics.qualityCapsuleWidth / span
  }

  /// Whole percentage (clamped to 40...100, rounded without snapping) for a horizontal point `x`.
  static func percent(forX x: CGFloat) -> Int {
    let lower = Double(CompressionQuality.range.lowerBound)
    let span = Double(CompressionQuality.range.upperBound - CompressionQuality.range.lowerBound)
    let fraction = Double(x / Metrics.qualityCapsuleWidth)
    let raw = lower + fraction * span
    return CompressionQuality(Int(raw.rounded())).percent
  }

  /// Display preset label shown at the trailing edge for exact reference values only.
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

  /// The inner edge handle is drawn only when the fill is at least 16 pt wide.
  static func showsEdgeLine(forPercent percent: Int) -> Bool {
    x(forPercent: percent) >= Metrics.qualityEdgeLineMinFillWidth
  }

  /// Whether a preset tick notch falls inside the filled portion of the capsule.
  static func isTickInFill(tickPercent: Int, currentPercent: Int) -> Bool {
    CompressionQuality(tickPercent).percent <= CompressionQuality(currentPercent).percent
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
    let fillWidth = Self.x(forPercent: current.percent)
    let capsuleShape = Capsule()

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
        .frame(width: fillWidth, height: Metrics.qualityCapsuleHeight)

        ForEach(CompressionQuality.ticks, id: \.self) { tick in
          Rectangle()
            .fill(
              Self.isTickInFill(tickPercent: tick, currentPercent: current.percent)
                ? PinaxPalette.Settings.qualityTickFilled
                : PinaxPalette.Settings.qualityTick
            )
            .frame(width: Metrics.qualityTickWidth, height: Metrics.qualityTickHeight)
            .position(x: Self.x(forPercent: tick), y: Metrics.qualityCapsuleHeight / 2)
        }

        if Self.showsEdgeLine(forPercent: current.percent) {
          RoundedRectangle(cornerRadius: Metrics.qualityEdgeLineRadius, style: .continuous)
            .fill(PinaxPalette.Settings.qualityEdgeLine)
            .frame(width: Metrics.qualityEdgeLineWidth, height: Metrics.qualityEdgeLineHeight)
            .position(
              x: fillWidth - Metrics.qualityEdgeLineTrailingInset - Metrics.qualityEdgeLineWidth / 2,
              y: Metrics.qualityCapsuleHeight / 2
            )
            .allowsHitTesting(false)
        }

        HStack {
          Text("\(current.percent)%")
            .font(.system(size: Metrics.qualityLabelFontSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color.white)
          Spacer(minLength: 0)
          if let preset = Self.presetLabel(for: current.percent) {
            Text(preset)
              .font(.system(size: Metrics.qualityLabelFontSize, weight: .regular))
              .foregroundStyle(PinaxPalette.Settings.qualityPresetText)
          }
        }
        .padding(.horizontal, Metrics.qualityLabelHorizontalInset)
        .allowsHitTesting(false)

        capsuleShape
          .strokeBorder(
            PinaxPalette.Settings.qualityTrackBorder,
            lineWidth: Metrics.qualityCapsuleStrokeWidth
          )
      }
      .frame(width: Metrics.qualityCapsuleWidth, height: Metrics.qualityCapsuleHeight)
      .clipShape(capsuleShape)
    }
    .frame(width: Metrics.qualityCapsuleWidth, height: Metrics.qualityHitHeight)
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
  }
}

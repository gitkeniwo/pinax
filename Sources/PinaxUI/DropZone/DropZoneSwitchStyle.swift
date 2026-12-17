import SwiftUI

/// A mini switch drawn by SwiftUI, sized and coloured as the system's mini
/// switch. The system switch is an AppKit view, which the edge blur's layer
/// effect cannot draw: inside a card it showed as SwiftUI's yellow
/// placeholder. On in the tint; the knob slides.
struct DropZoneSwitchStyle: ToggleStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reducesMotion

  private typealias M = DesignMetrics.dropZone

  func makeBody(configuration: Configuration) -> some View {
    let isOn = configuration.isOn
    Button {
      configuration.isOn.toggle()
    } label: {
      ZStack(alignment: isOn ? .trailing : .leading) {
        Capsule()
          .fill(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
        Circle()
          .fill(.white)
          .shadow(color: .black.opacity(M.switchKnobShadowOpacity), radius: 0.5, y: 0.5)
          .padding(M.switchKnobInset)
      }
      .frame(width: M.switchWidth, height: M.switchHeight)
      .contentShape(Capsule())
      .animation(reducesMotion ? nil : .snappy(duration: 0.15), value: isOn)
    }
    .buttonStyle(.plain)
    .opacity(isEnabled ? 1 : M.switchDisabledOpacity)
    .accessibilityValue(isOn ? "On" : "Off")
    .accessibilityAddTraits(.isToggle)
  }
}

extension DesignMetrics.dropZone {
  /// The system's mini switch.
  static let switchWidth: CGFloat = 26
  static let switchHeight: CGFloat = 15
  static let switchKnobInset: CGFloat = 1.5
  static let switchKnobShadowOpacity = 0.3
  static let switchDisabledOpacity = 0.5
}

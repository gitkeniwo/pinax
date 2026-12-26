import SwiftUI

private typealias Metrics = DesignMetrics.devices

/// The page before anything syncs: what it is for and the one button that
/// starts it.
struct DeviceWelcome<Action: View>: View {
  let summary: DevicesSummary
  @ViewBuilder let action: Action

  var body: some View {
    VStack(spacing: DesignMetrics.spacing.l) {
      DeviceWelcomeMark()
        .frame(width: Metrics.markWidth, height: Metrics.markHeight)
      VStack(spacing: DesignMetrics.spacing.xs) {
        Text(summary.title)
          .pinaxTitle()
          .accessibilityAddTraits(.isHeader)
        Text(summary.subtitle)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: Metrics.welcomeTextMaxWidth)
      action
        .controlSize(.large)
    }
    .frame(maxWidth: .infinity)
    .padding(.top, Metrics.welcomeTopPadding)
  }
}

/// A Mac and an iPhone with the same pictures on them.
struct DeviceWelcomeMark: View {
  private static let canvas = CGSize(width: 148, height: 92)
  private static let pictures: [PinaxPalette.Token] = [
    .blue, .orange, .aqua, .yellow, .purple, .green,
  ]

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / Self.canvas.width, size.height / Self.canvas.height)
      context.scaleBy(x: scale, y: scale)
      let frame = GraphicsContext.Shading.color(PinaxPalette.Devices.markBody)
      let screen = GraphicsContext.Shading.color(PinaxPalette.Devices.markScreen)
      func rounded(_ rect: CGRect, _ radius: CGFloat) -> Path {
        Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
      }
      func pictures(in rect: CGRect, columns: Int, rows: Int, gap: CGFloat, radius: CGFloat) {
        let width = (rect.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let height = (rect.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for index in 0..<columns * rows {
          let tile = CGRect(
            x: rect.minX + CGFloat(index % columns) * (width + gap),
            y: rect.minY + CGFloat(index / columns) * (height + gap), width: width, height: height)
          context.fill(
            rounded(tile, radius),
            with: .color(PinaxPalette.color(Self.pictures[index % Self.pictures.count])))
        }
      }

      // The Mac.
      context.fill(rounded(CGRect(x: 14, y: 2, width: 108, height: 74), 7), with: frame)
      context.fill(rounded(CGRect(x: 18, y: 6, width: 100, height: 66), 4), with: screen)
      pictures(
        in: CGRect(x: 25, y: 13, width: 86, height: 52), columns: 3, rows: 2, gap: 5, radius: 3)
      context.fill(
        Path(
          roundedRect: CGRect(x: 2, y: 76, width: 132, height: 8),
          cornerRadii: RectangleCornerRadii(
            topLeading: 1.5, bottomLeading: 6, bottomTrailing: 6, topTrailing: 1.5)),
        with: frame)

      // The iPhone in front, cut clear of the Mac.
      let phone = CGRect(x: 104, y: 24, width: 38, height: 66)
      context.blendMode = .clear
      context.fill(rounded(phone.insetBy(dx: -3, dy: -3), 11), with: .color(.black))
      context.blendMode = .normal
      context.fill(rounded(phone, 8), with: frame)
      context.fill(rounded(phone.insetBy(dx: 3, dy: 3), 5.5), with: screen)
      pictures(
        in: phone.insetBy(dx: 7, dy: 9), columns: 2, rows: 3, gap: 3, radius: 2)
    }
    .accessibilityHidden(true)
  }
}

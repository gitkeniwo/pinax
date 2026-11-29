import AppKit
import CatalogCore
import SwiftUI

/// Settings ▸ Backends ▸ <backend> ▸ Tools ▸ Missing objects.
struct BackendMissingObjectsControls: View {
  let details: BackendDetails
  @ObservedObject var model: MissingObjectsModel

  static let title = MissingObjectsRowContent.title
  static let subtitle = MissingObjectsRowContent.subtitle

  var content: MissingObjectsRowContent {
    .make(
      state: model.state,
      bucket: details.bucket,
      credentialsConfigured: details.credentialsConfigured,
      canCheck: model.canCheck
    )
  }

  var body: some View {
    let content = content
    HStack(
      alignment: content.statusLines.isEmpty ? .center : .top,
      spacing: DesignMetrics.settings.rowSpacing
    ) {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: DesignMetrics.settings.rowSubtitleSpacing) {
          Text(Self.title)
          Text(Self.subtitle)
            .pinaxSettingsRowSubtitle()
            .fixedSize(horizontal: false, vertical: true)
        }

        if !content.statusLines.isEmpty {
          VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
            ForEach(Array(content.statusLines.enumerated()), id: \.offset) { _, line in
              statusLineView(line)
            }
            if let progress = content.progress {
              MissingObjectsProgressBar(value: progress)
                .padding(.top, 2)
                .padding(.trailing, DesignMetrics.spacing.xs)
            }
          }
          .padding(.top, DesignMetrics.spacing.s)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: DesignMetrics.settings.rowSpacing) {
        if content.showsReview {
          Button("Review…") { model.openReview() }
        }
        if let checkTitle = content.checkTitle {
          Button(checkTitle) {
            Task { await model.check(backendSlug: details.slug) }
          }
          .disabled(!content.checkEnabled)
        }
        if content.showsCancel {
          Button("Cancel") { model.cancelCheck() }
        }
      }
    }
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight, alignment: .leading)
    .sheet(
      isPresented: Binding(
        get: { model.isReviewPresented && model.reviewReport != nil },
        set: { shown in if !shown { model.dismissReview() } }
      )
    ) {
      if let report = model.reviewReport {
        MissingObjectsReviewSheet(
          model: model,
          report: report,
          backendSlug: details.slug
        )
      }
    }
  }

  @ViewBuilder
  private func statusLineView(_ line: MissingObjectsRowContent.StatusLine) -> some View {
    switch line.tone {
    case .spinner:
      HStack(spacing: 7) {
        ProgressView()
          .controlSize(.mini)
          .frame(width: 12, height: 12)
        Text(line.text)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }

    case .success:
      HStack(spacing: 7) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 12))
          .foregroundStyle(MissingObjectsColors.successIcon)
        Text(line.text)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }

    case .warning:
      HStack(spacing: 7) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 12))
          .foregroundStyle(MissingObjectsColors.warningIcon)
        Text(line.text)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }

    case .error:
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 12))
          .foregroundStyle(PinaxPalette.red)
        Text(line.text)
          .font(.system(size: 11))
          .pinaxError()
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }

    case .note:
      Text(line.text)
        .pinaxSettingsRowSubtitle()
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// 4 pt rounded progress bar in the app's teal accent fill.
private struct MissingObjectsProgressBar: View {
  let value: Double

  var body: some View {
    GeometryReader { proxy in
      let clamped = min(1, max(0, value))
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.primary.opacity(0.10))
        Capsule()
          .fill(PinaxPalette.accentFill)
          .frame(width: max(clamped > 0 ? 4 : 0, proxy.size.width * clamped))
      }
    }
    .frame(height: 4)
  }
}

/// Adaptive light/dark colours matching `design/missing/README.md`.
enum MissingObjectsColors {
  static func adaptive(light: Int, lightAlpha: CGFloat = 1, dark: Int, darkAlpha: CGFloat = 1) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let hex = isDark ? dark : light
        let alpha = isDark ? darkAlpha : lightAlpha
        return NSColor(
          srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
          green: CGFloat((hex >> 8) & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255,
          alpha: alpha
        )
      }
    )
  }

  static let successIcon = adaptive(light: 0x3a9a4c, dark: 0x4ec065)
  static let warningIcon = adaptive(light: 0xe3a008, dark: 0xf5b82e)
  static let warningText = adaptive(light: 0x9a6200, dark: 0xf5c249)
  static let warningBodyText = adaptive(light: 0x6b4a00, dark: 0xe8c778)
  static let warningSurface = adaptive(light: 0xfcf5e1, dark: 0x332a14)
  static let warningBorder = adaptive(light: 0xeedba3, dark: 0x614f23)
  static let warningDivider = adaptive(light: 0xeedfb4, dark: 0x52431d)
  static let warningIndentRule = adaptive(light: 0xe6d29a, dark: 0x6b5726)
  static let warningChipFill = adaptive(light: 0xf3e4b6, dark: 0x54441d)
  static let warningChipText = adaptive(light: 0x7a5200, dark: 0xf5c85c)

  static let keyHash = adaptive(light: 0x2f7f8c, dark: 0x83a598)
  static let bucketIcon = adaptive(light: 0xe0701b, dark: 0xfe8019)
  static let removeIcon = adaptive(light: 0x2f7f8c, dark: 0x3d7c80)
  static let unverifiedIcon = adaptive(light: 0x8e8e93, dark: 0x7c7c82)

  static let archivedChipFill = adaptive(light: 0xe4e4e7, dark: 0x3a3a3e)
  static let archivedChipText = adaptive(light: 0x55555a, dark: 0xc7c7cc)
  static let activeChipFill = adaptive(light: 0xdcebee, dark: 0x1f3c42)
  static let activeChipText = adaptive(light: 0x24606a, dark: 0x8fcad3)
  static let pendingChipFill = adaptive(light: 0xf8e4d3, dark: 0x472a14)
  static let pendingChipText = adaptive(light: 0x9c4808, dark: 0xf7a86b)
  static let lineChipFill = adaptive(light: 0xe4e4e7, dark: 0x3a3a3e)
}

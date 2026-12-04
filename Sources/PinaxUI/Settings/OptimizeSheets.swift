import CatalogCore
import SwiftUI

extension OptimizeApplyPlan: Identifiable {
  public var id: Int64 { fromRunID }
}

/// Optimize confirmation sheet, matching `ExternalMigrationSheet`'s layout
/// (width 600, 4-row summary card, Cloudflare cache tip, Cancel / Optimize).
struct OptimizeConfirmSheet: View {
  @ObservedObject var model: OptimizeModel
  let plan: OptimizeApplyPlan

  static let width: CGFloat = 600
  static let summaryRowHeight: CGFloat = 36
  static let rowInset: CGFloat = DesignMetrics.spacing.m
  static let subtitle =
    "Pinax saves each original to your folder, then replaces the object at the same key, one at a time. Links keep working."
  static let tip =
    "Cloudflare keeps serving the old copies until you purge its cache."

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
      Text(model.confirmTitle)
        .pinaxTitle()
        .lineLimit(1)
      Text(Self.subtitle)
        .pinaxSecondary()
        .fixedSize(horizontal: false, vertical: true)

      summaryCard

      if model.migrationLock.isBusy {
        HStack(alignment: .firstTextBaseline, spacing: DesignMetrics.spacing.s) {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(PinaxPalette.red)
          Text(MigrationLock.busyHelp)
            .pinaxSecondary()
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      Text(Self.tip)
        .pinaxCaption()
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      HStack {
        Spacer()
        Button("Cancel") { model.dismissConfirmSheet() }
          .keyboardShortcut(.cancelAction)
        Button("Optimize") {
          Task { await model.confirmOptimize() }
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(!model.canConfirmOptimize)
      }
    }
    .padding(DesignMetrics.spacing.xl)
    .frame(width: Self.width)
    .onExitCommand { model.dismissConfirmSheet() }
  }

  private var summaryCard: some View {
    VStack(spacing: 0) {
      summaryRow(color: PinaxPalette.orange, symbol: "cylinder.fill", label: "Backend") {
        HStack(spacing: 6) {
          Text(plan.params.backend)
          if let kind = model.selectedBackend?.kindLabel {
            Text(kind)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(Capsule().fill(.quaternary))
          }
          if !plan.params.assetIDs.isEmpty {
            Text("·").foregroundStyle(.tertiary)
            Text("\(plan.params.assetIDs.count.formatted()) selected")
              .foregroundStyle(.secondary)
              .lineLimit(1)
          } else if !plan.params.prefix.isEmpty {
            Text("·").foregroundStyle(.tertiary)
            Text(plan.params.prefix)
              .font(.system(.body, design: .monospaced))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
      }
      Divider().opacity(0.35)
      summaryRow(color: PinaxPalette.accent, symbol: "photo.fill", label: "Images") {
        HStack(spacing: 4) {
          Text(plan.candidates.count.formatted()).monospacedDigit()
          Text("of").foregroundStyle(.secondary)
          Text(plan.totalRemaining.formatted()).monospacedDigit()
          Text("·").foregroundStyle(.tertiary)
          Text("largest first").foregroundStyle(.secondary)
        }
      }
      Divider().opacity(0.35)
      summaryRow(color: Color.green, symbol: "arrow.down.circle.fill", label: "Expected") {
        HStack(spacing: 4) {
          Text("about").foregroundStyle(.secondary)
          Text(PinaxFormat.fileSize(plan.totalBytes)).monospacedDigit()
          if let expectedAfter = model.confirmExpectedAfterBytes {
            Text("→").foregroundStyle(.secondary)
            Text(PinaxFormat.fileSize(expectedAfter)).monospacedDigit()
          }
        }
      }
      Divider().opacity(0.35)
      summaryRow(color: PinaxPalette.gray, symbol: "folder.fill", label: "Originals") {
        HStack(spacing: DesignMetrics.spacing.s) {
          Text(model.originalsDisplayPath)
            .font(model.originalsFolderURL == nil ? .body : .system(.body, design: .monospaced))
            .foregroundStyle(model.originalsFolderURL == nil ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.middle)
          Button("Choose…") {
            model.chooseOriginals()
          }
          .controlSize(.small)
        }
      }
    }
    .optimizeCard()
  }

  private func summaryRow<Value: View>(
    color: Color, symbol: String, label: String, @ViewBuilder value: () -> Value
  ) -> some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      ColorSquare(size: .sidebar, color: color, content: .symbol(symbol))
      Text(label)
        .fontWeight(.semibold)
        .lineLimit(1)
        .fixedSize()
      Spacer(minLength: DesignMetrics.spacing.m)
      value()
    }
    .padding(.horizontal, Self.rowInset)
    .frame(height: Self.summaryRowHeight)
  }
}

private extension View {
  func optimizeCard() -> some View {
    background(PinaxPalette.band, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

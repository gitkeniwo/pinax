import CatalogCore
import SwiftUI

/// Measurement Report sheet (width 700, fixed header/summary/group switcher/footer,
/// scrollable grouped table and lazy-loaded collapsible All Images list).
struct OptimizeReportSheet: View {
  enum GroupMode: String, CaseIterable {
    case byFilename = "By Filename"
    case byFolder = "By Folder"
  }

  @ObservedObject var model: OptimizeModel
  @State private var groupMode: GroupMode = .byFilename

  static let width: CGFloat = 700
  static let maxHeight: CGFloat = 620

  var body: some View {
    if let measurement = model.measurement {
      let report = measurement.report
      let isFolder = groupMode == .byFolder
      let grouped = model.reportGroups(byFolder: isFolder)
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
        header(report)
        summaryGrid(report)

        VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
          groupHeader(totalGroups: grouped.totalGroups, isFolder: isFolder)

          ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
              groupedTableSection(report, rows: grouped.rows, isFolder: isFolder)
              allImagesSection(report)
            }
            .padding(.vertical, 2)
          }
          .frame(maxHeight: .infinity)
        }

        footer
      }
      .padding(DesignMetrics.spacing.xl)
      .frame(width: Self.width, height: Self.maxHeight)
      .onExitCommand { model.closeReport() }
    } else {
      VStack {
        Text("No measurement available.")
          .pinaxSecondary()
        Button("Close") { model.closeReport() }
      }
      .padding(DesignMetrics.spacing.xl)
      .frame(width: 360)
    }
  }

  private func header(_ report: OptimizeReport) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Measurement Report")
        .pinaxTitle()
        .lineLimit(1)
      Text(Self.conditionLine(report, measuredAt: model.measuredAt))
        .pinaxSecondary()
        .lineLimit(1)
        .truncationMode(.middle)
    }
  }

  private func summaryGrid(_ report: OptimizeReport) -> some View {
    let columns = [
      GridItem(.flexible(), spacing: 0),
      GridItem(.flexible(), spacing: 0),
    ]
    let skipped = OptimizeModel.skippedSummaryItems(from: report)
    let skippedText =
      skipped.isEmpty
      ? "None"
      : skipped.map { "\($0.count.formatted()) \($0.label)" }.joined(separator: " · ")

    return LazyVGrid(columns: columns, spacing: 0) {
      summaryCell(
        label: "Selected",
        value: "\(report.selection.images.formatted()) JPEGs · \(PinaxFormat.fileSize(report.selection.bytes))")
      summaryCell(
        label: "Sample",
        value: "\(report.sampled.formatted()) of \(report.selection.images.formatted())")
      summaryMeasuredCell(report)
      summaryCell(
        label: "Estimate for all",
        value: report.estimatedBytesAfter.map {
          "\(PinaxFormat.fileSize(report.selection.bytes)) → about \(PinaxFormat.fileSize($0))"
        } ?? "—")
      summaryCell(label: "Skipped", value: skippedText)
      summaryCell(
        label: "PNG",
        value: report.png.images > 0
          ? "\(report.png.images.formatted()) · \(PinaxFormat.fileSize(report.png.bytes)) not touched"
          : "None")
    }
    .optimizeCard()
  }

  private func summaryCell(label: String, value: String) -> some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(label)
        .fontWeight(.semibold)
        .lineLimit(1)
      Spacer(minLength: 8)
      Text(value)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 32)
  }

  private func summaryMeasuredCell(_ report: OptimizeReport) -> some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text("Measured")
        .fontWeight(.semibold)
        .lineLimit(1)
      Spacer(minLength: 8)
      HStack(spacing: 4) {
        Text("\(PinaxFormat.fileSize(report.savings.bytesBefore)) → \(PinaxFormat.fileSize(report.savings.bytesAfter))")
          .monospacedDigit()
          .lineLimit(1)
        if let ratio = report.savings.savedRatio, ratio > 0 {
          let pct = Int((ratio * 100.0).rounded())
          Text("−\(pct)%")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.green)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.green.opacity(0.16)))
        }
      }
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 32)
  }

  private func groupHeader(totalGroups: Int, isFolder: Bool) -> some View {
    let noun = isFolder ? (totalGroups == 1 ? "folder" : "folders") : (totalGroups == 1 ? "name" : "names")

    return HStack {
      Picker("Group", selection: $groupMode) {
        ForEach(GroupMode.allCases, id: \.self) { mode in
          Text(mode.rawValue).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(width: 220)
      Spacer()
      Text("\(totalGroups.formatted()) \(noun)")
        .pinaxCaption()
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
  }

  private func groupedTableSection(
    _ report: OptimizeReport, rows: [OptimizeNameRow], isFolder: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      VStack(spacing: 0) {
        groupTableRow(
          col1: isFolder ? "Folder" : "Name",
          col2: "Selected",
          col3: "Sampled",
          col4: "Measured",
          col5: "Est. Savings",
          isHeader: true,
          isGreyEstimated: false)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          Divider().opacity(0.35)
          let est = OptimizeReport.estimatedSavings(
            for: row, overallSavedRatio: report.savings.savedRatio)
          let label: String = {
            if let merged = row.mergedNames {
              let unit = isFolder ? "folders" : "names"
              return "Other (\(merged) \(unit))"
            }
            return row.name
          }()
          let measuredText: String = {
            if row.savings.measured > 0 {
              return "\(PinaxFormat.fileSize(row.savings.bytesBefore)) → \(PinaxFormat.fileSize(row.savings.bytesAfter))"
            }
            return "not sampled"
          }()
          groupTableRow(
            col1: label,
            col2: "\(row.selection.images.formatted()) · \(PinaxFormat.fileSize(row.selection.bytes))",
            col3: "\(row.sampled.formatted())",
            col4: measuredText,
            col5: PinaxFormat.fileSize(est.bytes),
            isHeader: false,
            isGreyEstimated: est.usesOverallRate)
        }
      }
      .optimizeCard()

      Text("Groups without a sample use the overall rate, shown in grey.")
        .pinaxCaption()
        .foregroundStyle(.secondary)
    }
  }

  private func groupTableRow(
    col1: String, col2: String, col3: String, col4: String, col5: String,
    isHeader: Bool, isGreyEstimated: Bool
  ) -> some View {
    HStack(spacing: 8) {
      Text(col1)
        .font(isHeader ? .caption.weight(.semibold) : .system(.callout, design: .monospaced))
        .foregroundStyle(isHeader ? .secondary : .primary)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(col2)
        .font(isHeader ? .caption.weight(.semibold) : .callout)
        .monospacedDigit()
        .foregroundStyle(isHeader ? .secondary : .primary)
        .lineLimit(1)
        .frame(width: 120, alignment: .trailing)
      Text(col3)
        .font(isHeader ? .caption.weight(.semibold) : .callout)
        .monospacedDigit()
        .foregroundStyle(isHeader || isGreyEstimated ? .secondary : .primary)
        .lineLimit(1)
        .frame(width: 54, alignment: .trailing)
      Text(col4)
        .font(isHeader ? .caption.weight(.semibold) : .callout)
        .monospacedDigit()
        .foregroundStyle(isHeader || isGreyEstimated ? .secondary : .primary)
        .lineLimit(1)
        .frame(width: 144, alignment: .trailing)
      Text(col5)
        .font(isHeader ? .caption.weight(.semibold) : .callout)
        .monospacedDigit()
        .foregroundStyle(isHeader || isGreyEstimated ? .secondary : .primary)
        .lineLimit(1)
        .frame(width: 80, alignment: .trailing)
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: isHeader ? 24 : 26)
  }

  private func allImagesSection(_ report: OptimizeReport) -> some View {
    VStack(spacing: 0) {
      Button {
        model.isAllImagesExpanded.toggle()
      } label: {
        HStack(spacing: DesignMetrics.spacing.s) {
          Image(systemName: model.isAllImagesExpanded ? "chevron.down" : "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text("All Images")
            .fontWeight(.semibold)
          Spacer()
          Text(report.selection.images.formatted())
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DesignMetrics.spacing.m)
        .frame(height: 32)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if model.isAllImagesExpanded {
        Divider().opacity(0.35)
        allImagesHeader
        Divider().opacity(0.35)
        LazyVStack(spacing: 0) {
          ForEach(model.allImagesRows) { row in
            allImagesRow(row)
          }
        }
        if report.selection.images > OptimizeModel.allImagesRowLimit {
          Divider().opacity(0.35)
          Text(
            "Showing first \(OptimizeModel.allImagesRowLimit) of \(report.selection.images.formatted()) images. Use pinax optimize --format json for the full list."
          )
          .pinaxCaption()
          .foregroundStyle(.secondary)
          .padding(.horizontal, DesignMetrics.spacing.m)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .optimizeCard()
  }

  private var allImagesHeader: some View {
    HStack(spacing: 8) {
      Text("Key").frame(maxWidth: .infinity, alignment: .leading)
      Text("Before").frame(width: 72, alignment: .trailing)
      Text("After").frame(width: 72, alignment: .trailing)
      Text("Saved").frame(width: 120, alignment: .trailing)
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 22)
  }

  private func allImagesRow(_ row: OptimizeReportImageRow) -> some View {
    HStack(spacing: 8) {
      Text(row.key)
        .font(.system(.caption, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(PinaxFormat.fileSize(row.bytesBefore))
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: 72, alignment: .trailing)
      switch row.status {
      case let .smaller(bytesAfter, _, savedPercent):
        Text(PinaxFormat.fileSize(bytesAfter))
          .font(.caption)
          .monospacedDigit()
          .frame(width: 72, alignment: .trailing)
        Text("−\(savedPercent)%")
          .font(.caption.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(Color.green)
          .frame(width: 120, alignment: .trailing)
      case let .skipped(reason):
        Text("")
          .frame(width: 72, alignment: .trailing)
        Text(reason)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(width: 120, alignment: .trailing)
      case .notMeasured:
        Text("")
          .frame(width: 72, alignment: .trailing)
        Text("not measured")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .frame(width: 120, alignment: .trailing)
      }
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 24)
  }

  private var footer: some View {
    HStack {
      Spacer()
      Button("Close") { model.closeReport() }
        .keyboardShortcut(.cancelAction)
      if let title = model.optimizeButtonTitle {
        Button(title) {
          Task { await model.openConfirmSheet() }
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(model.migrationLock.isBusy || model.isApplying)
      }
    }
  }

  static func conditionLine(_ report: OptimizeReport, measuredAt: Date?) -> String {
    var parts: [String] = [report.params.backend]
    if !report.params.prefix.isEmpty {
      parts.append(report.params.prefix)
    }
    var compressionParts: [String] = []
    if let edge = report.params.longestEdge {
      compressionParts.append("\(edge) px")
    }
    compressionParts.append(report.params.quality.description)
    compressionParts.append(report.params.keepMetadata ? "keep metadata" : "strip metadata")
    parts.append(compressionParts.joined(separator: ", "))
    if let measuredAt {
      parts.append(OptimizeSettingsSection.lastRunTimeText(measuredAt))
    }
    return parts.joined(separator: " · ")
  }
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
          if !plan.params.prefix.isEmpty {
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

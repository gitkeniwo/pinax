import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Maintenance ▸ Optimize Images section.
struct OptimizeSettingsSection: View {
  @ObservedObject var model: OptimizeModel
  @FocusState private var isPrefixFocused: Bool
  @State private var showsCompletions = false

  var body: some View {
    SettingsSection("Optimize Images") {
      SettingsGroup {
        if model.backends.isEmpty {
          SettingsRow("Add backend credentials before optimizing images.")
        } else {
          backendRow
          SettingsRowDivider()
          prefixRow
          SettingsRowDivider()
          qualityRow
          if let last = model.lastApply {
            SettingsRowDivider()
            lastRunRow(last.result.report, finishedAt: last.finishedAt)
          }
          if model.isMeasuring {
            SettingsRowDivider()
            measuringRow
          } else if let measurement = model.measurement {
            measuredRows(measurement.report)
          } else {
            SettingsRowDivider()
            idleRow
          }
          if let error = model.errorMessage {
            SettingsRowDivider()
            Text(error)
              .pinaxBody()
              .pinaxError()
              .textSelection(.enabled)
              .padding(.vertical, Metrics.rowVerticalPadding)
              .padding(.horizontal, Metrics.rowHorizontalPadding)
              .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
          }
        }
      }
    }
    .task { await model.loadBackends() }
    .sheet(isPresented: $model.isReportPresented) {
      OptimizeReportSheet(model: model)
    }
    .sheet(item: $model.confirmPlan) { plan in
      OptimizeConfirmSheet(model: model, plan: plan)
    }
  }

  private var backendRow: some View {
    SettingsRow("Backend") {
      SettingsMenuPicker("Backend", selection: $model.selectedBackendSlug) {
        ForEach(model.backends) { backend in
          Text(backend.slug).tag(Optional(backend.slug))
        }
      } label: {
        Text(model.selectedBackendSlug ?? "")
      }
      .disabled(model.isMeasuring || model.isApplying)
    }
  }

  private var prefixRow: some View {
    SettingsRow("Prefix") {
      TextField("All keys", text: $model.prefix)
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .font(.system(.body, design: .monospaced))
        .frame(width: 180)
        .disabled(model.isMeasuring || model.isApplying)
        .focused($isPrefixFocused)
        .onChange(of: isPrefixFocused) { _, focused in
          showsCompletions = focused
          if focused {
            Task { await model.loadPrefixCompletions() }
          }
        }
        .onChange(of: model.prefix) { _, _ in
          if isPrefixFocused {
            showsCompletions = true
            Task { await model.loadPrefixCompletions() }
          }
        }
        .popover(
          isPresented: Binding(
            get: { showsCompletions && isPrefixFocused && !model.completions.isEmpty },
            set: { showsCompletions = $0 }
          ),
          arrowEdge: .bottom
        ) {
          prefixCompletionPopover
        }
    }
  }

  private var qualityRow: some View {
    let busy = model.isMeasuring || model.isApplying
    return SettingsRow("Quality") {
      SettingsQualitySlider("Quality", quality: $model.quality)
        .disabled(busy)
        .opacity(busy ? Metrics.disabledOpacity : 1)
    }
  }

  private var prefixCompletionPopover: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(model.completions.prefix(12), id: \.prefix) { item in
        Button {
          model.applyCompletion(item)
          showsCompletions = false
        } label: {
          HStack(spacing: DesignMetrics.spacing.s) {
            Text(item.prefix)
              .font(.system(.callout, design: .monospaced))
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: DesignMetrics.spacing.s)
            Text(item.count.formatted())
              .font(.caption)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .frame(minWidth: 200, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(6)
  }

  private var idleRow: some View {
    HStack(spacing: Metrics.rowSpacing) {
      Text("Re-encodes JPEGs in place to shrink them.")
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Measure…") {
        Task { await model.measure() }
      }
      .disabled(model.selectedBackendSlug == nil || model.isApplying)
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }

  private var measuringRow: some View {
    HStack(spacing: Metrics.rowSpacing) {
      ProgressView()
        .controlSize(.small)
      Text(model.measuringText)
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Measure…") {}
        .disabled(true)
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }

  private func lastRunRow(_ report: OptimizeApplyReport, finishedAt: Date) -> some View {
    let attempted = report.optimized + report.totalSkipped + report.failed
    return SettingsRow("Last run", subtitle: Self.lastRunTimeText(finishedAt)) {
      HStack(spacing: 6) {
        Text("\(report.optimized.formatted())")
          .monospacedDigit()
        Text("of")
          .foregroundStyle(.secondary)
        Text("\(attempted.formatted())")
          .monospacedDigit()
        if report.savedBytes > 0 {
          Text("·").foregroundStyle(.tertiary)
          Text("saved")
            .foregroundStyle(.secondary)
          Text(PinaxFormat.fileSize(report.savedBytes))
            .monospacedDigit()
        }
      }
      .lineLimit(1)
    }
  }

  @ViewBuilder
  private func measuredRows(_ report: OptimizeReport) -> some View {
    SettingsRowDivider()
    if let measuredAt = model.measuredAt {
      TimelineView(.periodic(from: measuredAt, by: 60)) { context in
        SettingsRow("Sample", subtitle: Self.measuredTimeText(at: measuredAt, now: context.date)) {
          sampleValue(report)
        }
      }
    } else {
      SettingsRow("Sample") {
        sampleValue(report)
      }
    }

    SettingsRowDivider()
    SettingsRow("Measured") {
      measuredValue(report)
    }

    if let estAfter = report.estimatedBytesAfter {
      SettingsRowDivider()
      SettingsRow("Estimate for all") {
        HStack(spacing: 4) {
          Text(PinaxFormat.fileSize(report.selection.bytes))
            .monospacedDigit()
          Text("→").foregroundStyle(.secondary)
          Text("about").foregroundStyle(.secondary)
          Text(PinaxFormat.fileSize(estAfter))
            .monospacedDigit()
        }
        .lineLimit(1)
      }
    }

    let skipped = OptimizeModel.skippedSummaryItems(from: report)
    if !skipped.isEmpty {
      SettingsRowDivider()
      SettingsRow("Skipped in sample") {
        HStack(spacing: 6) {
          ForEach(Array(skipped.enumerated()), id: \.offset) { idx, item in
            if idx > 0 {
              Text("·").foregroundStyle(.tertiary)
            }
            Text("\(item.count.formatted()) \(item.label)")
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        }
        .lineLimit(1)
        .truncationMode(.tail)
      }
    }

    if report.png.images > 0 {
      SettingsRowDivider()
      SettingsRow("PNG") {
        Text("\(report.png.images.formatted()) · \(PinaxFormat.fileSize(report.png.bytes)) not touched")
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }

    SettingsRowDivider()
    HStack(spacing: DesignMetrics.spacing.s) {
      Button("View Report…") {
        Task { await model.openReport() }
      }
      Spacer()
      Button("Measure Again") {
        Task { await model.measure() }
      }
      .disabled(model.isApplying)
      if let title = model.optimizeButtonTitle {
        Button(title) {
          Task { await model.openConfirmSheet() }
        }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(model.migrationLock.isBusy || model.isApplying)
        .help(model.migrationLock.isBusy ? MigrationLock.busyHelp : "")
      }
    }
    .padding(.vertical, Metrics.rowVerticalPadding)
    .padding(.horizontal, Metrics.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight)
  }

  private func sampleValue(_ report: OptimizeReport) -> some View {
    HStack(spacing: 4) {
      Text(report.sampled.formatted())
        .monospacedDigit()
      Text("of").foregroundStyle(.secondary)
      Text(report.selection.images.formatted())
        .monospacedDigit()
      Text("JPEGs").foregroundStyle(.secondary)
    }
    .lineLimit(1)
  }

  private func measuredValue(_ report: OptimizeReport) -> some View {
    HStack(spacing: 6) {
      Text(PinaxFormat.fileSize(report.savings.bytesBefore))
        .monospacedDigit()
      Text("→").foregroundStyle(.secondary)
      Text(PinaxFormat.fileSize(report.savings.bytesAfter))
        .monospacedDigit()
      if let ratio = report.savings.savedRatio, ratio > 0 {
        let pct = Int((ratio * 100.0).rounded())
        Text("−\(pct)%")
          .font(.caption.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(Color.green)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Capsule().fill(Color.green.opacity(0.16)))
      }
    }
    .lineLimit(1)
  }

  static func measuredTimeText(at date: Date, now: Date, locale: Locale = .current) -> String {
    guard now.timeIntervalSince(date) >= 60 else { return "Measured just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.unitsStyle = .full
    return "Measured \(formatter.localizedString(for: date, relativeTo: now))"
  }

  static func lastRunTimeText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter.string(from: date)
  }
}

extension OptimizeApplyPlan: Identifiable {
  public var id: Int64 { fromRunID }
}

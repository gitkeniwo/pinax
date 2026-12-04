import AppKit
import CatalogCore
import SwiftUI

/// Full-window destination for Reports ▸ Optimize.
struct OptimizePageView: View {
  @ObservedObject var model: GalleryModel

  var body: some View {
    if let optimize = model.optimize {
      OptimizePageContent(model: optimize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OverviewPalette.page)
    } else {
      ContentUnavailableView(
        "Optimize Unavailable",
        systemImage: "arrow.down.right.and.arrow.up.left",
        description: Text("Open a library to optimize JPEGs.")
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(OverviewPalette.page)
    }
  }
}

private struct OptimizePageContent: View {
  enum GroupMode: String, CaseIterable {
    case byFilename = "By Filename"
    case byFolder = "By Folder"
  }

  @ObservedObject var model: OptimizeModel
  @FocusState private var isPrefixFocused: Bool
  @State private var showsCompletions = false
  @State private var suppressNextFocusCompletion = false
  @State private var hoveredCompletion: String?
  @State private var groupMode: GroupMode = .byFilename
  @State private var sortOrder: OptimizeGroupSortOrder = .descending

  private static let controlsWrapBreakpoint: CGFloat = 760
  private static let summaryTwoColumnBreakpoint: CGFloat = 500
  private static let compactTableBreakpoint: CGFloat = 560

  var body: some View {
    GeometryReader { proxy in
      let contentWidth = max(0, proxy.size.width - DesignMetrics.spacing.l * 2)
      ScrollView {
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.m) {
          if model.backends.isEmpty {
            header(subtitle: nil, showsMeasuredActions: false, compact: contentWidth < Self.summaryTwoColumnBreakpoint)
            emptyBackendsCard
          } else if let measurement = model.measurement {
            let report = measurement.report
            header(
              subtitle: model.measuredConditionLine,
              showsMeasuredActions: true,
              compact: contentWidth < Self.summaryTwoColumnBreakpoint)
            controlsBar(contentWidth: contentWidth)
              .zIndex(10)
            if let lastApply = model.lastApply {
              lastApplyCard(lastApply.result.report, finishedAt: lastApply.finishedAt)
            }
            if let error = model.errorMessage {
              errorCard(error)
            }
            summaryGrid(report, columnsCount: contentWidth >= Self.summaryTwoColumnBreakpoint ? 2 : 1)
            groupedReportSection(report, contentWidth: contentWidth)
            eachImageSection(report)
          } else {
            header(
              subtitle: model.preMeasureHeaderSummary,
              showsMeasuredActions: false,
              compact: contentWidth < Self.summaryTwoColumnBreakpoint)
            preMeasureCard
              .zIndex(10)
            if let error = model.errorMessage {
              errorCard(error)
            }
          }
        }
        .frame(maxWidth: DesignMetrics.overview.pageMaxWidth, alignment: .leading)
        .padding(DesignMetrics.spacing.l)
        .frame(maxWidth: .infinity, alignment: .center)
        .background {
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
              dismissCompletionsAndEndEditing()
            }
        }
      }
    }
    .task { await model.loadBackends() }
    .onChange(of: model.focusPrefixToken, initial: true) { _, token in
      guard token > 0, model.assetIDs.isEmpty else { return }
      Task { @MainActor in
        await Task.yield()
        suppressNextFocusCompletion = true
        isPrefixFocused = true
      }
    }
    .onChange(of: isPrefixFocused) { _, focused in
      if focused {
        if suppressNextFocusCompletion {
          suppressNextFocusCompletion = false
        } else {
          showsCompletions = true
          Task { await model.loadPrefixCompletions() }
        }
      } else {
        showsCompletions = false
      }
    }
    .onChange(of: model.prefix) { _, _ in
      if isPrefixFocused {
        showsCompletions = true
        Task { await model.loadPrefixCompletions() }
      }
    }
    .onExitCommand {
      if showsCompletions {
        showsCompletions = false
      }
    }
    .sheet(item: $model.confirmPlan) { plan in
      OptimizeConfirmSheet(model: model, plan: plan)
    }
  }

  // MARK: - Header

  @ViewBuilder
  private func header(subtitle: String?, showsMeasuredActions: Bool, compact: Bool) -> some View {
    if compact && showsMeasuredActions {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.s) {
        headerTitleAndSubtitle(subtitle: subtitle)
        measuredHeaderActions
      }
    } else {
      HStack(alignment: .center, spacing: DesignMetrics.spacing.m) {
        headerTitleAndSubtitle(subtitle: subtitle)
          .frame(maxWidth: .infinity, alignment: .leading)
        if showsMeasuredActions {
          measuredHeaderActions
        }
      }
    }
  }

  private func headerTitleAndSubtitle(subtitle: String?) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: DesignMetrics.spacing.s) {
      Text("Optimize")
        .pinaxTitle()
        .lineLimit(1)
      if let subtitle {
        Text(subtitle)
          .pinaxSecondary()
          .monospacedDigit()
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
  }

  @ViewBuilder
  private var measuredHeaderActions: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      if model.isMeasuring {
        ProgressView().controlSize(.small)
        Text(model.measuringText)
          .pinaxSecondary()
          .monospacedDigit()
          .lineLimit(1)
        Button("Cancel") { model.cancelActiveRun() }
      } else if model.isApplying {
        ProgressView().controlSize(.small)
        Text(applyStatusText)
          .pinaxSecondary()
          .monospacedDigit()
          .lineLimit(1)
        Button("Stop") { model.cancelActiveRun() }
      } else {
        Button("Measure Again") {
          Task { await model.measure() }
        }
        .disabled(!model.canMeasure)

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
    }
  }

  private var applyStatusText: String {
    if let p = model.applyProgress, p.total > 0 {
      return "Optimizing \(p.completed) of \(p.total)…"
    }
    return "Optimizing…"
  }

  // MARK: - Empty Backends

  private var emptyBackendsCard: some View {
    SettingsRow("Add backend credentials before optimizing images.")
      .optimizeSurfaceCard()
  }

  // MARK: - Pre-Measure Card

  private var preMeasureCard: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow("Backend") {
        backendPicker
      }
      SettingsRowDivider()
      if model.assetIDs.isEmpty {
        SettingsRow("Prefix", subtitle: model.sourceHint) {
          prefixField(width: 170)
        }
        .zIndex(5)
      } else {
        SettingsRow("Selection", subtitle: model.sourceHint) {
          selectionScopeCapsule
        }
      }
      SettingsRowDivider()
      SettingsRow("Quality") {
        qualitySlider
      }
      SettingsRowDivider()
      preMeasureActionRow
    }
    .optimizeSurfaceCard()
  }

  private var preMeasureActionRow: some View {
    HStack(spacing: DesignMetrics.spacing.m) {
      if model.isMeasuring {
        ProgressView()
          .controlSize(.small)
        Text(model.measuringText)
          .monospacedDigit()
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Cancel") {
          model.cancelActiveRun()
        }
      } else {
        Text(model.idleMeasurePrompt)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button(model.idleMeasureButtonTitle) {
          Task { await model.measure() }
        }
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(!model.canMeasure)
        .fixedSize()
      }
    }
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight)
  }

  // MARK: - Measured Controls Bar

  @ViewBuilder
  private func controlsBar(contentWidth: CGFloat) -> some View {
    let busy = model.isMeasuring || model.isApplying
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.s) {
      if contentWidth >= Self.controlsWrapBreakpoint {
        HStack(spacing: DesignMetrics.spacing.l) {
          labeledBackendControl
          labeledScopeControl
          labeledQualityControl
          Spacer(minLength: DesignMetrics.spacing.s)
          paramsLabel
        }
        .frame(minHeight: 44)
      } else {
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.s) {
          HStack(spacing: DesignMetrics.spacing.m) {
            labeledBackendControl
            labeledScopeControl
            Spacer(minLength: 0)
          }
          .zIndex(5)
          HStack(spacing: DesignMetrics.spacing.m) {
            labeledQualityControl
            Spacer(minLength: DesignMetrics.spacing.s)
            paramsLabel
          }
        }
        .padding(.vertical, DesignMetrics.spacing.s)
      }
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .opacity(busy ? DesignMetrics.settings.disabledOpacity : 1)
    .optimizeSurfaceCard()
  }

  private var labeledBackendControl: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text("Backend")
        .foregroundStyle(.secondary)
      backendPicker
    }
  }

  @ViewBuilder
  private var labeledScopeControl: some View {
    if model.assetIDs.isEmpty {
      HStack(spacing: DesignMetrics.spacing.s) {
        Text("Prefix")
          .foregroundStyle(.secondary)
        prefixField(width: 150)
      }
      .zIndex(5)
    } else {
      HStack(spacing: DesignMetrics.spacing.s) {
        Text("Selection")
          .foregroundStyle(.secondary)
        selectionScopeCapsule
      }
    }
  }

  private var labeledQualityControl: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text("Quality")
        .foregroundStyle(.secondary)
      qualitySlider
    }
  }

  private var paramsLabel: some View {
    Text(model.compressionSummaryText)
      .pinaxCaption()
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .lineLimit(1)
  }

  // MARK: - Shared Controls

  private var backendPicker: some View {
    SettingsMenuPicker("Backend", selection: $model.selectedBackendSlug) {
      ForEach(model.backends) { backend in
        Text(backend.slug).tag(Optional(backend.slug))
      }
    } label: {
      Text(model.selectedBackendSlug ?? "")
        .fontWeight(.medium)
    }
    .disabled(model.isMeasuring || model.isApplying)
  }

  private var qualitySlider: some View {
    SettingsQualitySlider("Quality", quality: $model.quality)
      .disabled(model.isMeasuring || model.isApplying)
  }

  private var selectionScopeCapsule: some View {
    HStack(spacing: 6) {
      Text("\(model.assetIDs.count.formatted()) selected")
        .pinaxCaption()
        .foregroundStyle(.primary)
        .monospacedDigit()
      Button {
        model.clearAssetSelection()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .disabled(model.isMeasuring || model.isApplying)
      .help("Switch back to Prefix")
      .accessibilityLabel("Clear selected images")
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(PinaxPalette.count, in: Capsule())
  }

  private func prefixField(width: CGFloat) -> some View {
    let showsDropdown = showsCompletions && isPrefixFocused && !model.completions.isEmpty
    return TextField("All keys", text: $model.prefix)
      .textFieldStyle(.plain)
      .font(.system(.callout, design: .monospaced))
      .padding(.horizontal, 8)
      .frame(width: width, height: 24)
      .background(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(Color(nsColor: .textBackgroundColor))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .strokeBorder(
            isPrefixFocused ? PinaxPalette.accentFill : Color.primary.opacity(0.18),
            lineWidth: isPrefixFocused ? 1.5 : 0.5)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .stroke(PinaxPalette.accentFill.opacity(0.32), lineWidth: isPrefixFocused ? 3 : 0)
          .padding(-1.5)
      )
      .disabled(model.isMeasuring || model.isApplying)
      .focused($isPrefixFocused)
      .simultaneousGesture(
        TapGesture().onEnded {
          guard !(model.isMeasuring || model.isApplying) else { return }
          showsCompletions = true
          Task { await model.loadPrefixCompletions() }
        }
      )
      .overlay(alignment: .topLeading) {
        if showsDropdown {
          prefixCompletionDropdown(minWidth: width)
            .offset(y: 28)
            .zIndex(100)
        }
      }
  }

  private func prefixCompletionDropdown(minWidth: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    return VStack(alignment: .leading, spacing: 2) {
      ForEach(model.completions.prefix(12), id: \.prefix) { item in
        let isHovered = hoveredCompletion == item.prefix
        Button {
          model.applyCompletion(item)
          showsCompletions = false
        } label: {
          HStack(spacing: DesignMetrics.spacing.s) {
            Text(item.prefix)
              .font(.system(.callout, design: .monospaced))
              .foregroundStyle(isHovered ? Color.white : Color.primary)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: DesignMetrics.spacing.s)
            Text(item.count.formatted())
              .font(.caption)
              .monospacedDigit()
              .foregroundStyle(isHovered ? Color.white.opacity(0.85) : Color.secondary)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .frame(minWidth: max(minWidth, 180), alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .fill(isHovered ? PinaxPalette.accentFill : Color.clear)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
          if inside {
            hoveredCompletion = item.prefix
          } else if hoveredCompletion == item.prefix {
            hoveredCompletion = nil
          }
        }
      }
    }
    .padding(5)
    .fixedSize(horizontal: true, vertical: true)
    .background(PinaxPalette.Settings.group, in: shape)
    .overlay(shape.strokeBorder(PinaxPalette.Settings.groupRing, lineWidth: 0.5))
    .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 6)
  }

  // MARK: - Last Apply & Error Cards

  private func lastApplyCard(_ report: OptimizeApplyReport, finishedAt: Date) -> some View {
    let attempted = report.optimized + report.totalSkipped + report.failed
    return SettingsRow("Last run", subtitle: OptimizeModel.lastRunTimeText(finishedAt)) {
      HStack(spacing: 6) {
        Text("\(report.optimized.formatted())")
          .monospacedDigit()
        Text("of")
          .foregroundStyle(.secondary)
        Text("\(attempted.formatted())")
          .monospacedDigit()
        if report.savedBytes > 0 {
          Text("·").foregroundStyle(.tertiary)
          Text("saved").foregroundStyle(.secondary)
          Text(PinaxFormat.fileSize(report.savedBytes))
            .monospacedDigit()
        }
      }
      .lineLimit(1)
    }
    .optimizeSurfaceCard()
  }

  private func errorCard(_ message: String) -> some View {
    Text(message)
      .pinaxBody()
      .pinaxError()
      .textSelection(.enabled)
      .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
      .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
      .optimizeSurfaceCard()
  }

  // MARK: - 6-Cell Summary Grid

  private func summaryGrid(_ report: OptimizeReport, columnsCount: Int) -> some View {
    let columns = Array(
      repeating: GridItem(.flexible(), spacing: columnsCount > 1 ? 28 : 0),
      count: columnsCount)
    let skipped = OptimizeModel.skippedSummaryItems(from: report)
    let skippedText =
      skipped.isEmpty
      ? "None"
      : skipped.map { "\($0.count.formatted()) \($0.label)" }.joined(separator: " · ")

    return LazyVGrid(columns: columns, spacing: 0) {
      summaryCell(
        label: "Selected",
        value: "\(report.selection.images.formatted()) JPEGs · \(PinaxFormat.fileSize(report.selection.bytes))",
        hasBottomDivider: true)
      summaryCell(
        label: "Sample",
        value: "\(report.sampled.formatted()) of \(report.selection.images.formatted())",
        hasBottomDivider: true)
      summaryMeasuredCell(report, hasBottomDivider: true)
      summaryCell(
        label: "Estimate for all",
        value: report.estimatedBytesAfter.map {
          "\(PinaxFormat.fileSize(report.selection.bytes)) → about \(PinaxFormat.fileSize($0))"
        } ?? "—",
        hasBottomDivider: true)
      summaryCell(
        label: "Skipped",
        value: skippedText,
        hasBottomDivider: columnsCount == 1)
      summaryCell(
        label: "PNG",
        value: report.png.images > 0
          ? "\(report.png.images.formatted()) · \(PinaxFormat.fileSize(report.png.bytes)) not touched"
          : "None",
        hasBottomDivider: false)
    }
    .padding(.horizontal, DesignMetrics.spacing.l)
    .padding(.vertical, DesignMetrics.spacing.xs)
    .optimizeSurfaceCard()
  }

  private func summaryCell(label: String, value: String, hasBottomDivider: Bool) -> some View {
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
    .frame(height: 30)
    .overlay(alignment: .bottom) {
      if hasBottomDivider {
        Rectangle()
          .fill(PinaxPalette.Settings.rowDivider)
          .frame(height: 0.5)
      }
    }
  }

  private func summaryMeasuredCell(_ report: OptimizeReport, hasBottomDivider: Bool) -> some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text("Measured")
        .fontWeight(.semibold)
        .lineLimit(1)
      Spacer(minLength: 8)
      HStack(spacing: 5) {
        Text(
          "\(PinaxFormat.fileSize(report.savings.bytesBefore)) → \(PinaxFormat.fileSize(report.savings.bytesAfter))"
        )
        .monospacedDigit()
        .lineLimit(1)
        if let ratio = report.savings.savedRatio, ratio > 0 {
          let pct = Int((ratio * 100.0).rounded())
          Text("−\(pct)%")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.green)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.green.opacity(0.16)))
        }
      }
    }
    .frame(height: 30)
    .overlay(alignment: .bottom) {
      if hasBottomDivider {
        Rectangle()
          .fill(PinaxPalette.Settings.rowDivider)
          .frame(height: 0.5)
      }
    }
  }

  // MARK: - Grouped Report Table

  private func groupedReportSection(_ report: OptimizeReport, contentWidth: CGFloat) -> some View {
    let isFolder = groupMode == .byFolder
    let display = model.reportDisplayRows(byFolder: isFolder, sortOrder: sortOrder)
    let compact = contentWidth < Self.compactTableBreakpoint

    return VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      groupHeader(totalGroups: display.totalGroups, isFolder: isFolder)

      if !display.rows.isEmpty {
        VStack(spacing: 0) {
          groupedHeaderRow(isFolder: isFolder, compact: compact)
          ForEach(Array(display.rows.enumerated()), id: \.element.id) { index, row in
            Rectangle()
              .fill(PinaxPalette.Settings.rowDivider)
              .frame(height: 0.5)
            groupedDataRow(row, isStriped: index.isMultiple(of: 2), compact: compact)
          }
        }
        .optimizeSurfaceCard()
      }

      if display.rows.contains(where: \.isEstimatedGrey) {
        Text("Groups without a sample use the overall rate, shown in grey.")
          .pinaxCaption()
          .foregroundStyle(.secondary)
      }
    }
  }

  private func groupHeader(totalGroups: Int, isFolder: Bool) -> some View {
    let noun = isFolder
      ? (totalGroups == 1 ? "folder" : "folders")
      : (totalGroups == 1 ? "name" : "names")
    let shownCount = min(totalGroups, OptimizeNameRow.limit)
    let countText =
      totalGroups > OptimizeNameRow.limit
      ? "\(totalGroups.formatted()) \(noun) · \(shownCount.formatted()) shown"
      : "\(totalGroups.formatted()) \(noun)"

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
      Text(countText)
        .pinaxCaption()
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
  }

  private func groupedHeaderRow(isFolder: Bool, compact: Bool) -> some View {
    HStack(spacing: 8) {
      Text(isFolder ? "Folder" : "Name")
        .frame(maxWidth: .infinity, alignment: .leading)
      if !compact {
        Text("Selected")
          .frame(width: 96, alignment: .trailing)
        Text("Sampled")
          .frame(width: 56, alignment: .trailing)
      }
      Text("Measured")
        .frame(width: compact ? 104 : 144, alignment: .trailing)
      Button {
        sortOrder = sortOrder == .descending ? .ascending : .descending
      } label: {
        HStack(spacing: 3) {
          Text("Est. Savings")
          Image(systemName: sortOrder == .descending ? "chevron.down" : "chevron.up")
            .font(.system(size: 8, weight: .semibold))
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .frame(width: compact ? 76 : 92, alignment: .trailing)
      .help("Sort by estimated savings")
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 26)
    .background(PinaxPalette.band.opacity(0.35))
  }

  private func groupedDataRow(
    _ row: OptimizeGroupedRowDisplay,
    isStriped: Bool,
    compact: Bool
  ) -> some View {
    let nameStyle: Color = row.isDimmed ? .secondary : (row.isOther ? .secondary : .primary)
    let numberStyle: Color = (row.isDimmed || row.isOther || row.isEstimatedGrey) ? .secondary : .primary

    return HStack(spacing: 8) {
      Text(row.label)
        .font(row.isOther ? .callout : .system(.callout, design: .monospaced))
        .foregroundStyle(nameStyle)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !compact {
        Text(row.selectedText)
          .font(.callout)
          .monospacedDigit()
          .foregroundStyle(numberStyle)
          .lineLimit(1)
          .frame(width: 96, alignment: .trailing)
        Text(row.sampledText)
          .font(.callout)
          .monospacedDigit()
          .foregroundStyle(numberStyle)
          .lineLimit(1)
          .frame(width: 56, alignment: .trailing)
      }
      Text(row.measuredText)
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(numberStyle)
        .lineLimit(1)
        .frame(width: compact ? 104 : 144, alignment: .trailing)
      Text(row.estSavingsText)
        .font(.callout.weight(!row.isNotSmaller && !row.isDimmed && !row.isOther && !row.isEstimatedGrey ? .semibold : .regular))
        .monospacedDigit()
        .foregroundStyle(numberStyle)
        .lineLimit(1)
        .frame(width: compact ? 76 : 92, alignment: .trailing)
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 25)
    .background(
      row.isOther
        ? PinaxPalette.band.opacity(0.6)
        : (isStriped ? PinaxPalette.band.opacity(0.22) : Color.clear)
    )
  }

  // MARK: - Each Image Disclosure

  private func eachImageSection(_ report: OptimizeReport) -> some View {
    VStack(spacing: 0) {
      Button {
        model.isAllImagesExpanded.toggle()
      } label: {
        HStack(spacing: DesignMetrics.spacing.s) {
          Image(systemName: model.isAllImagesExpanded ? "chevron.down" : "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text("Each Image")
            .fontWeight(.semibold)
          Text(
            model.allImagesRows.isEmpty
              ? "\(report.selection.images.formatted()) · loads when opened"
              : report.selection.images.formatted()
          )
          .pinaxCaption()
          .monospacedDigit()
          .foregroundStyle(.secondary)
          Spacer()
          Text("sorted by savings")
            .pinaxCaption()
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DesignMetrics.spacing.m)
        .frame(height: 34)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if model.isAllImagesExpanded {
        Rectangle()
          .fill(PinaxPalette.Settings.rowDivider)
          .frame(height: 0.5)
        eachImageHeader
        Rectangle()
          .fill(PinaxPalette.Settings.rowDivider)
          .frame(height: 0.5)
        LazyVStack(spacing: 0) {
          ForEach(model.allImagesRows) { row in
            eachImageRow(row)
          }
        }
        if report.selection.images > OptimizeModel.allImagesRowLimit {
          Rectangle()
            .fill(PinaxPalette.Settings.rowDivider)
            .frame(height: 0.5)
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
    .optimizeSurfaceCard()
  }

  private var eachImageHeader: some View {
    HStack(spacing: 8) {
      Text("Key").frame(maxWidth: .infinity, alignment: .leading)
      Text("Before").frame(width: 72, alignment: .trailing)
      Text("After").frame(width: 72, alignment: .trailing)
      Text("Saved").frame(width: 112, alignment: .trailing)
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 24)
  }

  private func eachImageRow(_ row: OptimizeReportImageRow) -> some View {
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
          .frame(width: 112, alignment: .trailing)
      case let .skipped(reason):
        Text("")
          .frame(width: 72, alignment: .trailing)
        Text(reason)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(width: 112, alignment: .trailing)
      case .notMeasured:
        Text("")
          .frame(width: 72, alignment: .trailing)
        Text("not measured")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .frame(width: 112, alignment: .trailing)
      }
    }
    .padding(.horizontal, DesignMetrics.spacing.m)
    .frame(height: 24)
  }

  // MARK: - Helpers

  private func dismissCompletionsAndEndEditing() {
    showsCompletions = false
    NSApp.keyWindow?.makeFirstResponder(nil)
  }
}

private extension View {
  func optimizeSurfaceCard() -> some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    return frame(maxWidth: .infinity, alignment: .leading)
      .background(PinaxPalette.Settings.group, in: shape)
      .overlay(shape.strokeBorder(PinaxPalette.Settings.groupRing, lineWidth: 0.5))
  }
}

import AppKit
import CatalogCore
import SwiftUI

/// The activity panel: Xcode's
/// debug area. It rises under the status bar — the bar stays its top bar;
/// left the runs, right the log, and a bottom bar across both. Its
/// height drags at the bar's top edge (`ActivityPanelResizeHandle`), the
/// run list's width at its divider, each remembered per window.
struct ActivityPanelView: View {
  @ObservedObject var model: ActivityPanelModel
  /// `@SceneStorage("activityRunListWidth")`, unclamped.
  @Binding var runListWidth: Double

  @State private var panelWidth: CGFloat = 0
  @State private var dragStart: CGFloat?
  @State private var hoveringDivider = false

  static let filterWidth: CGFloat = 240
  static let filterMinWidth: CGFloat = 80
  static let animation = Animation.easeInOut(duration: 0.2)
  static let handleThickness: CGFloat = 6

  private var shownRunListWidth: CGFloat {
    ActivityPanelModel.clampedRunListWidth(CGFloat(runListWidth), panelWidth: panelWidth)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if model.showsRunList {
          ActivityRunList(model: model)
            .frame(width: shownRunListWidth)
          Divider()
            .overlay { runListDivider }
        }
        ActivityLog(model: model)
          .frame(maxWidth: .infinity)
      }
      .frame(maxHeight: .infinity)
      ActivityPanelBar(model: model, runListWidth: shownRunListWidth, panelWidth: panelWidth)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
    .overlay(alignment: .top) { Divider() }
    .sheet(
      isPresented: Binding(
        get: { model.changesDiff != nil },
        set: { if !$0 { model.changesDiff = nil } })
    ) {
      ChangesDiffSheet(text: model.changesDiff ?? "") { model.changesDiff = nil }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("activity-panel")
  }

  /// The divider's wider, invisible grip.
  private var runListDivider: some View {
    Color.clear
      .frame(width: Self.handleThickness)
      .contentShape(Rectangle())
      .onHover { inside in
        guard inside != hoveringDivider else { return }
        hoveringDivider = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let origin = dragStart ?? shownRunListWidth
            dragStart = origin
            runListWidth = Double(
              ActivityPanelModel.clampedRunListWidth(origin + drag.translation.width, panelWidth: panelWidth))
          }
          .onEnded { _ in dragStart = nil })
      .accessibilityHidden(true)
  }
}

/// The panel's top edge — the status bar's — drags its height.
struct ActivityPanelResizeHandle: View {
  /// `@SceneStorage("activityPanelHeight")`, unclamped.
  @Binding var height: Double
  let windowHeight: CGFloat

  @State private var dragStart: CGFloat?
  @State private var hovering = false

  var body: some View {
    Color.clear
      .frame(height: ActivityPanelView.handleThickness)
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
      .offset(y: -ActivityPanelView.handleThickness / 2)
      .onHover { inside in
        guard inside != hovering else { return }
        hovering = inside
        if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let origin = dragStart
              ?? ActivityPanelModel.clampedHeight(CGFloat(height), windowHeight: windowHeight)
            dragStart = origin
            height = Double(
              ActivityPanelModel.clampedHeight(origin - drag.translation.height, windowHeight: windowHeight))
          }
          .onEnded { _ in dragStart = nil })
      .accessibilityHidden(true)
  }
}

/// The runs, grouped by day, or a filtered empty state when active filters hide all runs.
private struct ActivityRunList: View {
  @ObservedObject var model: ActivityPanelModel
  @State private var contextMenuRunID: Int64?

  var body: some View {
    if model.runs.isEmpty && model.hasActiveRunFilters && model.hasAnyRuns {
      VStack(spacing: 6) {
        Image(systemName: "line.3.horizontal.decrease.circle")
          .font(.system(size: 28))
          .foregroundStyle(.quaternary)
          .padding(.bottom, 2)
        Text("No Matching Runs")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
        Text(model.emptyFilteredRunsMessage)
          .font(.system(size: 11))
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
        Button("Clear Filters") {
          model.clearRunFilters()
        }
        .controlSize(.small)
        .padding(.top, 4)
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(model.groups, id: \.title) { group in
            Text(group.title)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 14)
              .padding(.top, 6)
              .padding(.bottom, 3)
            ForEach(group.rows) { row in
              runRow(row)
            }
          }
        }
        .padding(.vertical, 6)
      }
    }
  }

  private func runRow(_ row: ActivityRunRow) -> some View {
    let selected = row.id == model.selectedRunID
    let contextTargeted = contextMenuRunID == row.id && !selected
    return HStack(spacing: 6) {
      ActivityRunGlyph(row: row)
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(ActivityRunGlyph.color(row)))
      HStack(spacing: 4) {
        // The action primary, the subject secondary; title truncates before pills or time.
        (Text(row.action)
          + Text(row.subject.map { " \($0)" } ?? "")
            .foregroundColor(selected ? .white.opacity(0.75) : .secondary))
          .lineLimit(1)
          .truncationMode(.tail)
        if let count = row.countBadge {
          countCapsule(count, selected: selected)
            .fixedSize()
        }
        if row.isPreview {
          statusPill("Preview", selected: selected)
            .fixedSize()
        } else if row.isCancelled {
          statusPill("Cancelled", selected: selected)
            .fixedSize()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .help(row.name)
      Text(row.time)
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        .fixedSize()
    }
    .font(.callout)
    .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
    .padding(.horizontal, 8)
    .frame(height: 26)
    .background(
      RoundedRectangle(cornerRadius: 5).fill(selected ? AnyShapeStyle(PinaxPalette.accentFill) : AnyShapeStyle(.clear))
    )
    .overlay {
      if contextTargeted {
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(PinaxPalette.accentFill, lineWidth: 2)
      }
    }
    .overlay {
      RunRowContextMenuBridge(
        onSelect: { model.selectedRunID = row.id },
        onCopyLog: { Task { await model.copyLog(ofRun: row.id) } },
        onExportLog: { Task { await model.exportLog(ofRun: row.id) } },
        onMenuVisibilityChange: { open in
          contextMenuRunID = open ? row.id : (contextMenuRunID == row.id ? nil : contextMenuRunID)
        }
      )
    }
    .contentShape(Rectangle())
    .padding(.horizontal, 6)
  }

  private func countCapsule(_ count: Int, selected: Bool) -> some View {
    Text(count.formatted())
      .font(.system(size: 10, weight: .semibold))
      .monospacedDigit()
      .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
      .padding(.horizontal, 5)
      .frame(height: 14)
      .background(
        RoundedRectangle(cornerRadius: 7)
          .fill(selected ? Color.white.opacity(DesignMetrics.countCapsule.onAccentOpacity) : PinaxPalette.count)
      )
  }

  private func statusPill(_ title: String, selected: Bool) -> some View {
    Text(title)
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
      .padding(.horizontal, 4)
      .frame(height: 14)
      .overlay(
        RoundedRectangle(cornerRadius: 4)
          .strokeBorder(
            selected ? AnyShapeStyle(.white.opacity(0.5)) : AnyShapeStyle(.quaternary),
            lineWidth: 0.5)
      )
  }
}

/// Transparent AppKit overlay for a run row: handles left-click selection and a native
/// right-click `NSMenu` (`Copy Log`, `Export Log…`) with open/close callbacks so the
/// row draws a 2 pt `accentFill` target ring without changing selection.
private struct RunRowContextMenuBridge: NSViewRepresentable {
  let onSelect: () -> Void
  let onCopyLog: () -> Void
  let onExportLog: () -> Void
  let onMenuVisibilityChange: (Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> BridgeView {
    let view = BridgeView()
    view.coordinator = context.coordinator
    updateCoordinator(context.coordinator)
    return view
  }

  func updateNSView(_ nsView: BridgeView, context: Context) {
    nsView.coordinator = context.coordinator
    updateCoordinator(context.coordinator)
  }

  private func updateCoordinator(_ coordinator: Coordinator) {
    coordinator.onSelect = onSelect
    coordinator.onCopyLog = onCopyLog
    coordinator.onExportLog = onExportLog
    coordinator.onMenuVisibilityChange = onMenuVisibilityChange
  }

  final class BridgeView: NSView {
    weak var coordinator: Coordinator?

    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control) {
        super.mouseDown(with: event)
        return
      }
      coordinator?.onSelect()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let coordinator else { return nil }
      let menu = NSMenu()
      menu.delegate = coordinator
      let copyItem = NSMenuItem(title: "Copy Log", action: #selector(Coordinator.copyLog), keyEquivalent: "")
      copyItem.target = coordinator
      menu.addItem(copyItem)
      let exportItem = NSMenuItem(title: "Export Log…", action: #selector(Coordinator.exportLog), keyEquivalent: "")
      exportItem.target = coordinator
      menu.addItem(exportItem)
      return menu
    }
  }

  final class Coordinator: NSObject, NSMenuDelegate {
    var onSelect: () -> Void = {}
    var onCopyLog: () -> Void = {}
    var onExportLog: () -> Void = {}
    var onMenuVisibilityChange: (Bool) -> Void = { _ in }

    @objc func copyLog() { onCopyLog() }
    @objc func exportLog() { onExportLog() }

    func menuWillOpen(_ menu: NSMenu) {
      onMenuVisibilityChange(true)
    }

    func menuDidClose(_ menu: NSMenu) {
      onMenuVisibilityChange(false)
    }
  }
}

private struct ActivityRunGlyph: View {
  let row: ActivityRunRow

  static func symbol(_ row: ActivityRunRow) -> String {
    switch row.state {
    case .running: return "arrow.triangle.2.circlepath.circle.fill"
    case .finished: return row.hasWarnings ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
    case .failed, .cancelled: return "xmark.circle.fill"
    case .interrupted: return "exclamationmark.circle.fill"
    }
  }

  static func color(_ row: ActivityRunRow) -> AnyShapeStyle {
    switch row.state {
    case .running: return AnyShapeStyle(PinaxPalette.accent)
    case .finished: return AnyShapeStyle(row.hasWarnings ? Color.orange : Color.green)
    case .failed: return AnyShapeStyle(Color.red)
    case .cancelled: return AnyShapeStyle(.secondary)
    case .interrupted: return AnyShapeStyle(Color.orange)
    }
  }

  var body: some View {
    Image(systemName: Self.symbol(row))
      .help(row.state == .interrupted ? "Interrupted" : row.state.rawValue.capitalized)
  }
}

/// The header, then Events or Raw.
private struct ActivityLog: View {
  @ObservedObject var model: ActivityPanelModel
  @FocusState private var logFocused: Bool

  var body: some View {
    if model.selectedRun == nil {
      Text(model.hasAnyRuns ? "No Run Selected" : "No activity yet")
        .font(.system(size: 13))
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      VStack(spacing: 0) {
        header
        Divider()
        if isFilteredEmpty {
          filteredEmptyState
        } else {
          switch model.logView {
          case .events: events
          case .raw: raw
          }
        }
      }
    }
  }

  private var isFilteredEmpty: Bool {
    guard !model.events.isEmpty else { return false }
    switch model.logView {
    case .events: return model.visibleEvents.isEmpty
    case .raw: return model.rawRows.isEmpty
    }
  }

  private var filteredEmptyState: some View {
    VStack(spacing: 8) {
      Text("No Matching Lines")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
      Button("Clear Filter") {
        model.clearLogFilter()
      }
      .controlSize(.small)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var header: some View {
    HStack(spacing: 12) {
      if let headerTitle = model.headerTitle {
        HStack(spacing: 0) {
          Text(headerTitle.action)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .fixedSize()
          if let subject = headerTitle.subject, !subject.isEmpty {
            Text(subject)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .padding(.leading, 4)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          if let subtitle = headerTitle.subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(.system(size: 12))
              .foregroundStyle(.tertiary)
              .padding(.leading, 10)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(headerTitle.fullText)
      }
      ForEach(model.tallies, id: \.kind) { tally in
        HStack(spacing: 4) {
          Image(systemName: ActivityEventStyle.tallySymbol(tally.kind))
            .font(.system(size: 14))
            .foregroundStyle(ActivityEventStyle.tallyColor(tally.kind))
          Text(tally.count.formatted())
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
        }
        .fixedSize()
        .help(tally.kind.help)
      }
    }
    .padding(.horizontal, 14)
    .frame(height: 28)
  }

  /// Rows select like a list — click, ⇧ range, ⌘ add or remove —
  /// and ⌘C or the row's Copy copies them.
  private var events: some View {
    let sections = model.pagedEventSections
    return ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(Array(sections.enumerated()), id: \.element.records.first?.seq) { sectionIndex, section in
          if let title = section.title {
            ActivityLogHeading(title: title, isFirst: sectionIndex == 0)
          }
          let sectionSeqs = section.records.map(\.seq)
          ForEach(Array(section.records.enumerated()), id: \.element.seq) { rowIndex, record in
            let selected = model.selectedLines.contains(record.seq)
            let corners = ActivityPanelModel.selectionCorners(
              at: rowIndex, in: sectionSeqs, selected: model.selectedLines)
            ActivityLogRow(record: record, selected: selected)
              .padding(.horizontal, 8)
              .frame(height: 22)
              .background(selectionPlate(selected, corners: corners))
              .padding(.horizontal, 6)
              .modifier(LogRowSelecting(model: model, seq: record.seq, focus: $logFocused))
          }
        }
        if model.hasMoreEvents {
          loadMoreRow(shown: model.pagedEvents.count, total: model.visibleEvents.count)
        }
      }
      .padding(.top, 4)
    }
    .modifier(LogCopying(model: model, focus: $logFocused))
  }

  /// Raw scrolls sideways so a long line shows whole; every row is
  /// as wide as the longest, so a selected row's plate spans the line.
  private var raw: some View {
    let rows = model.pagedRawRows
    let rowSeqs = rows.map(\.seq)
    return GeometryReader { proxy in
      let width = max(proxy.size.width, Self.rawWidth(rows.map(\.line)) + 2 * 14)
      ScrollView([.vertical, .horizontal]) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(rows.enumerated()), id: \.element.seq) { rowIndex, row in
            let selected = model.selectedLines.contains(row.seq)
            let corners = ActivityPanelModel.selectionCorners(
              at: rowIndex, in: rowSeqs, selected: model.selectedLines)
            Text(row.line)
              .font(Self.rawFont)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
              .padding(.horizontal, 8)
              .frame(width: width - 12, height: 18, alignment: .leading)
              .background(selectionPlate(selected, corners: corners))
              .padding(.horizontal, 6)
              .modifier(LogRowSelecting(model: model, seq: row.seq, focus: $logFocused))
          }
          if model.hasMoreRawRows {
            loadMoreRow(shown: rows.count, total: model.rawRows.count)
          }
        }
        .padding(.vertical, 4)
      }
    }
    .modifier(LogCopying(model: model, focus: $logFocused))
  }

  private func loadMoreRow(shown: Int, total: Int) -> some View {
    HStack(spacing: 8) {
      Text("Showing \(shown.formatted()) of \(total.formatted()) events")
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
      Button("Show More") {
        model.loadMoreEvents()
      }
      .buttonStyle(.plain)
      .font(.caption.weight(.semibold))
      .foregroundStyle(PinaxPalette.accent)
      Spacer()
    }
    .padding(.horizontal, 14)
    .frame(height: 26)
  }

  static let rawFont = Font.system(size: 11, design: .monospaced)

  /// The widest raw line, measured on the longest few (monospaced, so
  /// length tracks width but for wide characters).
  static func rawWidth(_ lines: [String]) -> CGFloat {
    let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    return lines.sorted { $0.utf16.count > $1.utf16.count }.prefix(20)
      .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
      .max() ?? 0
  }

  private func selectionPlate(_ selected: Bool, corners: SelectionCorners) -> some View {
    UnevenRoundedRectangle(
      topLeadingRadius: corners.top,
      bottomLeadingRadius: corners.bottom,
      bottomTrailingRadius: corners.bottom,
      topTrailingRadius: corners.top
    )
    .fill(selected ? AnyShapeStyle(PinaxPalette.accentFill) : AnyShapeStyle(.clear))
  }
}

/// A plain-text section heading; +6 pt top padding from the 2nd section onward.
private struct ActivityLogHeading: View {
  let title: String
  let isFirst: Bool

  var body: some View {
    Text(title)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 14)
      .frame(height: 22)
      .padding(.top, isFirst ? 0 : 6)
  }
}

/// One event on one line, in four layers — the verb (label),
/// the object (monospaced, a size down, secondary; truncated first), the
/// detail (tertiary; truncated at the tail if it exceeds the available width;
/// a large size orange, a failed reason red) and
/// the time (monospaced, tertiary). A planned step is a level down; the
/// summary's verb is the only bold one. Selected, the layers are white at
/// falling opacity.
struct ActivityLogRow: View {
  let record: RunEventRecord
  let selected: Bool

  var body: some View {
    let parts = record.event.summaryParts
    let style = ActivityEventStyle(record)
    let planned = ActivityPanelModel.isPlanned(record.event)
    HStack(spacing: 7) {
      Image(systemName: style.symbol)
        .foregroundStyle(
          selected ? AnyShapeStyle(.white) : planned ? AnyShapeStyle(.tertiary) : AnyShapeStyle(style.color))
      if parts.objectFirst, let object = parts.object {
        objectText(object)
        verb(parts.verb, planned: planned)
      } else {
        verb(parts.verb, planned: planned)
        if let object = parts.object { objectText(object) }
      }
      Spacer(minLength: 0)
      if let detail = parts.detail {
        Text(detail)
          .monospacedDigit()
          .foregroundStyle(detailStyle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Text(ActivityPanelModel.eventTime(record.at))
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(layer(0.6, .tertiary))
        .fixedSize()
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .font(.callout)
    .help(record.event.summaryLine)
  }

  private func verb(_ text: String, planned: Bool) -> some View {
    Text(text)
      .fontWeight(ActivityPanelModel.isSummary(record.event) ? .semibold : .regular)
      .foregroundStyle(layer(1, planned ? .secondary : .primary))
      .lineLimit(1)
      .fixedSize()
  }

  private func objectText(_ text: String) -> some View {
    Text(text)
      .font(.system(.caption, design: .monospaced))
      .foregroundStyle(layer(0.85, .secondary))
      .lineLimit(1)
      .truncationMode(.middle)
      .layoutPriority(-1)
  }

  private var detailStyle: AnyShapeStyle {
    if ActivityPanelModel.hasErrorDetail(record.event), !selected { return AnyShapeStyle(Color.red) }
    if ActivityPanelModel.hasLargeDetail(record.event), !selected { return AnyShapeStyle(PinaxPalette.orange) }
    return layer(0.75, .tertiary)
  }

  private func layer(_ opacity: Double, _ style: HierarchicalShapeStyle) -> AnyShapeStyle {
    selected ? AnyShapeStyle(.white.opacity(opacity)) : AnyShapeStyle(style)
  }
}

/// A log row's click (with ⇧ / ⌘ read off the event) and its
/// context menu's Copy.
private struct LogRowSelecting: ViewModifier {
  let model: ActivityPanelModel
  let seq: Int
  var focus: FocusState<Bool>.Binding

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      // The modifiers are declared on the gestures,
      // not read off `NSEvent.modifierFlags` in a plain tap.
      .gesture(Self.click { extending, toggling in
        model.clickLine(seq, extending: extending, toggling: toggling)
        focus.wrappedValue = true
      })
      .contextMenu {
        Button("Copy") { model.copyLines(from: seq) }
      }
  }

  /// ⌘⇧, ⌘, ⇧, then a plain click, the first that matches.
  static func click(_ action: @escaping (_ extending: Bool, _ toggling: Bool) -> Void) -> some Gesture {
    TapGesture().modifiers([.command, .shift]).onEnded { action(true, true) }
      .exclusively(before: TapGesture().modifiers(.command).onEnded { action(false, true) })
      .exclusively(before: TapGesture().modifiers(.shift).onEnded { action(true, false) })
      .exclusively(before: TapGesture().onEnded { action(false, false) })
  }
}

/// The log takes focus on a click, so Edit ▸ Copy (⌘C) reaches it.
private struct LogCopying: ViewModifier {
  let model: ActivityPanelModel
  var focus: FocusState<Bool>.Binding

  func body(content: Content) -> some View {
    content
      // `.edit`: a click focuses it whatever the Keyboard Navigation
      // setting, so ⌘A / ⌘C reach it.
      .focusable(interactions: .edit)
      .focusEffectDisabled()
      .focused(focus)
      .onCommand(#selector(NSText.copy(_:))) { model.copySelectedLines() }
      .onCommand(#selector(NSText.selectAll(_:))) { model.selectAllLines() }
  }
}

/// Run list filter (left segment), then View, warnings only, Filter Log,
/// Changed Files, Reveal, Copy Log, Export Log, and the run list toggle.
private struct ActivityPanelBar: View {
  @ObservedObject var model: ActivityPanelModel
  let runListWidth: CGFloat
  let panelWidth: CGFloat

  private var rightWidth: CGFloat {
    guard panelWidth > 0 else { return 600 }
    return max(0, panelWidth - (model.showsRunList ? runListWidth + 0.5 : 0))
  }

  private var isCompact: Bool { rightWidth < 290 }
  private var showsLogFilter: Bool { rightWidth >= 245 }
  private var itemSpacing: CGFloat { isCompact ? 4 : DesignMetrics.spacing.s }
  private var rightPadding: CGFloat { isCompact ? 6 : ChromeMetrics.horizontalPadding }

  var body: some View {
    HStack(spacing: 0) {
      if model.showsRunList {
        runListFilterSegment
          .padding(.leading, ChromeMetrics.horizontalPadding)
          .padding(.trailing, DesignMetrics.spacing.s)
          .frame(width: max(0, runListWidth))
        Rectangle()
          .fill(.separator)
          .frame(width: 0.5, height: ChromeMetrics.barHeight)
      }

      HStack(spacing: itemSpacing) {
        Menu {
          Picker("Log", selection: $model.logView) {
            ForEach(ActivityLogView.allCases, id: \.self) { view in
              Text(view.title).tag(view)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        } label: {
          HStack(spacing: 4) {
            Text(model.logView.title)
            Image(systemName: "chevron.up.chevron.down")
              .imageScale(.small)
          }
          .font(.caption)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()

        barDivider

        Button {
          model.warningsOnly.toggle()
        } label: {
          Image(systemName: "exclamationmark.triangle.fill")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(model.warningsOnly ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.secondary))
        .help("Show only warnings and errors in this log")

        if let show = model.onShowCompressHistory, !model.selectedCompressBackupRuns.isEmpty {
          Button("Show in History") { show(model.selectedCompressBackupRuns) }
            .controlSize(.small)
            .fixedSize()
        }

        Spacer(minLength: 0)

        if showsLogFilter {
          TextField("Filter Log", text: $model.filter)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            // 240 when there is room, shrinking smoothly in a narrow column.
            .frame(minWidth: isCompact ? 40 : ActivityPanelView.filterMinWidth,
              idealWidth: ActivityPanelView.filterWidth,
              maxWidth: ActivityPanelView.filterWidth)
            .layoutPriority(-1)

          barDivider
        }

        Button {
          model.showsChangedFiles = true
        } label: {
          Image(systemName: "doc.text.fill")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(
          model.isPreviewSelected
            ? "Files this preview would change" : "Files this run changed")
        .disabled(model.changedFiles.isEmpty)
        .popover(isPresented: $model.showsChangedFiles, arrowEdge: .top) {
          ActivityChangedFiles(model: model)
        }

        Button {
          model.revealChangedFiles()
        } label: {
          Image(systemName: "folder.fill")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Reveal the changed files in Finder")
        .disabled(model.changedFileURLs.isEmpty)

        Button {
          model.copyLog()
        } label: {
          Image(systemName: "doc.on.doc.fill")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(model.logView == .events ? "Copy the log as shown" : "Copy the JSONL as shown")
        .disabled(model.selectedRun == nil)

        Menu {
          Button("Export as Text (.log)…") {
            Task { await model.exportLog(format: .text) }
          }
          Button("Export as JSONL (.jsonl)…") {
            Task { await model.exportLog(format: .jsonl) }
          }
        } label: {
          Image(systemName: "square.and.arrow.up")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Export Log")
        .disabled(model.selectedRun == nil)

        barDivider

        Button {
          withAnimation(ActivityPanelView.animation) { model.showsRunList.toggle() }
        } label: {
          Image(systemName: "rectangle.leftthird.inset.filled")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(model.showsRunList ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.secondary))
        .help(model.showsRunList ? "Hide the run list" : "Show the run list")
      }
      .padding(.horizontal, rightPadding)
      .frame(minWidth: 0, maxWidth: .infinity)
    }
    .frame(height: ChromeMetrics.barHeight)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
  }

  private var runListFilterSegment: some View {
    HStack(spacing: 4) {
      Menu {
        Picker("Category", selection: $model.runCategory) {
          Text("All Runs").tag(RunCategory?.none)
          Text("Migrations").tag(RunCategory?.some(.migrations))
          Text("Maintenance").tag(RunCategory?.some(.maintenance))
          Text("Library").tag(RunCategory?.some(.library))
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Toggle("Warnings & Errors Only", isOn: $model.runWarningsOnly)
        Toggle("Show Previews", isOn: $model.showPreviews)
        Divider()
        Button("Clear Filters") {
          model.clearRunFilters()
        }
        .disabled(!model.hasActiveRunFilters)
      } label: {
        HStack(spacing: 3) {
          Image(
            systemName: model.hasActiveRunFilters
              ? "line.3.horizontal.decrease.circle.fill"
              : "line.3.horizontal.decrease.circle"
          )
          .font(.system(size: 14))
          if let label = model.runFilterLabel {
            Text(label)
              .font(.system(size: 11, weight: .semibold))
              .lineLimit(1)
              .truncationMode(.tail)
          }
          Image(systemName: "chevron.down")
            .font(.system(size: 7, weight: .semibold))
        }
        .foregroundStyle(
          model.hasActiveRunFilters ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.secondary)
        )
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .help(model.runFilterHelp)

      Spacer(minLength: 0)

      if model.hasActiveRunFilters {
        Button {
          model.clearRunFilters()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 14))
            .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .help("Clear Filters")
      }
    }
  }

  private var barDivider: some View {
    Divider().frame(height: 16)
  }
}

/// Changed Files: an apply's `changed_files_by_repo`, by repository (a
/// file opens); a preview's planned files, by project · source, and Show
/// Changes…
private struct ActivityChangedFiles: View {
  @ObservedObject var model: ActivityPanelModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(model.changedFiles, id: \.title) { repository in
            Text(repository.title)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .padding(.top, 4)
            ForEach(repository.paths, id: \.self) { path in
              if repository.root == nil {
                Text(path)
                  .foregroundStyle(repository.planned == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .help(path)
              } else {
                Button(path) {
                  if let url = repository.url(path) { model.open(url) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(PinaxPalette.accent)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
              }
            }
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 320)
      if model.canShowChanges {
        Divider()
        HStack {
          Spacer()
          Button("Show Changes…") {
            Task { await model.showChanges() }
          }
          .buttonStyle(.plain)
          .fontWeight(.semibold)
          .foregroundStyle(PinaxPalette.accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }
    }
    .frame(width: 360)
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// An event's `.fill` symbol and semantic colour: warnings and
/// errors by level, the rest by type.
/// The blues are the project's teal (`accent`, which has a dark value) and
/// gruvbox aqua / blue, never the system accent.
struct ActivityEventStyle {
  let symbol: String
  let color: Color

  init(_ record: RunEventRecord) {
    switch record.level {
    case .error:
      (symbol, color) = ("xmark.circle.fill", .red)
      return
    case .warning:
      (symbol, color) = ("exclamationmark.circle.fill", .orange)
      return
    case .info:
      break
    }
    switch record.event {
    case .runStarted, .migrationStarted, .activityStarted:
      (symbol, color) = ("play.circle.fill", PinaxPalette.accent)
    case .downloadFinished, .objectCommitted, .recoveredCommitted, .objectPlanned, .objectMeasured:
      (symbol, color) = ("arrow.down.circle.fill", PinaxPalette.accent)
    case .uploadFinished, .assetUploaded:
      (symbol, color) = ("arrow.up.circle.fill", PinaxPalette.accent)
    case .assetReused, .assetUploadReused:
      (symbol, color) = ("equal.circle.fill", PinaxPalette.aqua)
    case .fileWritten:
      (symbol, color) = ("pencil.circle.fill", .purple)
    case .rescanFinished:
      (symbol, color) = ("arrow.clockwise.circle.fill", .green)
    case .runFinished, .targetVerified, .activityFinished:
      (symbol, color) = ("checkmark.circle.fill", .green)
    case .prefixChanged, .keyChanged:
      (symbol, color) = ("arrow.left.arrow.right.circle.fill", PinaxPalette.blue)
    case .missingUnverified:
      (symbol, color) = ("questionmark.circle.fill", PinaxPalette.gray)
    case .objectDeleted:
      (symbol, color) = ("trash.circle.fill", PinaxPalette.accent)
    case .recordRemoved, .missingRecordRemoved:
      (symbol, color) = ("minus.circle.fill", PinaxPalette.gray)
    case .scanSourceFinished:
      (symbol, color) = ("doc.circle.fill", PinaxPalette.gray)
    default:
      (symbol, color) = ("info.circle.fill", .secondary)
    }
  }

  static func tallySymbol(_ kind: ActivityTally.Kind) -> String {
    switch kind {
    case .uploaded: return "arrow.up.circle.fill"
    case .reused: return "equal.circle.fill"
    case .skipped: return "exclamationmark.circle.fill"
    case .filesChanged: return "pencil.circle.fill"
    case .failed: return "xmark.circle.fill"
    case .checked: return "magnifyingglass.circle.fill"
    case .missing: return "exclamationmark.circle.fill"
    case .inUse: return "link.circle.fill"
    case .unverified: return "questionmark.circle.fill"
    case .deleted: return "trash.circle.fill"
    case .files: return "doc.circle.fill"
    case .refs: return "link.circle.fill"
    case .warnings: return "exclamationmark.circle.fill"
    case .optimized: return "arrow.down.circle.fill"
    case .compressed: return "arrow.down.right.and.arrow.up.left.circle.fill"
    }
  }

  static func tallyColor(_ kind: ActivityTally.Kind) -> Color {
    switch kind {
    case .uploaded: return PinaxPalette.accent
    case .reused: return PinaxPalette.aqua
    case .skipped: return .orange
    case .filesChanged: return .purple
    case .failed: return .red
    case .checked: return PinaxPalette.gray
    case .missing: return .orange
    case .inUse: return PinaxPalette.blue
    case .unverified: return PinaxPalette.gray
    case .deleted: return PinaxPalette.accent
    case .files: return PinaxPalette.gray
    case .refs: return PinaxPalette.blue
    case .warnings: return .orange
    case .optimized: return PinaxPalette.accent
    case .compressed: return PinaxPalette.accent
    }
  }
}

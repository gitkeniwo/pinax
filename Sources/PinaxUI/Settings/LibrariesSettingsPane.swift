import AppKit
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// The libraries this Mac knows: switch, rename, locate, remove from the list.
/// Only the open one's numbers are shown; no other database is opened.
struct LibrariesSettingsPane: View {
  @ObservedObject var app: PinaxAppModel

  static let environmentNote = "Set by PINAX_DB. Start Pinax without it to switch."

  var body: some View {
    SettingsPage {
      if app.isLibrarySetByEnvironment {
        SettingsGroup {
          HStack(spacing: Metrics.rowSpacing) {
            LibraryRowIcon(isMissing: false)
            LibraryRowLabel(
              name: app.libraryName, subtitle: Self.environmentNote, help: app.catalogURL.path)
            LibraryCurrentMark()
          }
          .libraryRowInsets()
        }
      }
      SettingsSection("On This Mac", note: "Switching relaunches Pinax.") {
        SettingsGroup {
          ForEach(LibrarySettingsRow.rows(app)) { row in
            rowView(row)
            SettingsRowDivider()
          }
          HStack(spacing: Metrics.rowSpacing) {
            Button("New Library…") { Task { await app.newLibrary() } }
            Button("Open Library…") { Task { await app.openLibraryFromPanel() } }
          }
          .disabled(!app.canChooseLibrary)
          .libraryRowInsets()
        }
      }
    }
    .task { await app.refreshLibraryPage() }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      Task { await app.refreshLibraryPage() }
    }
  }

  private func rowView(_ row: LibrarySettingsRow) -> some View {
    HStack(spacing: Metrics.rowSpacing) {
      LibraryRowIcon(isMissing: row.isMissing)
      LibraryRowLabel(
        name: row.name, subtitle: row.subtitle, help: row.path, isWarning: row.isMissing)
      switch row.trailing {
      case .current: LibraryCurrentMark()
      case .switchTo:
        Button("Switch") { Task { await app.switchToLibrary(row.id) } }
          .disabled(!app.canChooseLibrary)
      case .locate:
        Button("Locate…") { Task { await app.locateLibrary(row.id) } }
      }
      menu(row)
    }
    .libraryRowInsets()
  }

  private func menu(_ row: LibrarySettingsRow) -> some View {
    Menu {
      ForEach(row.menu, id: \.self) { item in
        if item == .remove { Divider() }
        Button(item.title) { perform(item, row) }
          .disabled(item == .remove && !row.canRemove)
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuIndicator(.hidden)
    .frame(width: Metrics.libraryMenuWidth)
    .accessibilityLabel("More for \(row.name)")
    .help("More")
  }

  private func perform(_ item: LibrarySettingsRow.MenuItem, _ row: LibrarySettingsRow) {
    switch item {
    case .locate: Task { await app.locateLibrary(row.id) }
    case .rename: Task { await app.renameLibrary(row.id) }
    case .showInFinder: app.showLibraryInFinder(row.id)
    case .remove: Task { await app.removeLibrary(row.id) }
    }
  }
}

/// A row of the list as it is drawn.
struct LibrarySettingsRow: Identifiable, Equatable {
  enum Trailing: Equatable { case current, switchTo, locate }

  enum MenuItem: Equatable {
    case locate, rename, showInFinder, remove

    var title: String {
      switch self {
      case .locate: "Locate…"
      case .rename: "Rename…"
      case .showInFinder: "Show in Finder"
      case .remove: "Remove from List…"
      }
    }
  }

  let id: Library.ID
  let name: String
  let subtitle: String
  let path: String
  let isMissing: Bool
  let trailing: Trailing
  let canRemove: Bool

  var menu: [MenuItem] {
    isMissing ? [.locate, .rename, .remove] : [.rename, .showInFinder, .remove]
  }

  @MainActor
  static func rows(_ app: PinaxAppModel) -> [LibrarySettingsRow] {
    app.listedLibraries.map { library in
      let isCurrent = library.id == app.currentLibraryID
      let isMissing = app.missingLibraries.contains(library.id)
      let place = library.place.joined(separator: " › ")
      var subtitle = isMissing ? "Not found" : place
      if isCurrent, !isMissing, app.openState == .open, let counts = app.libraryCounts {
        subtitle = [
          PinaxFormat.count(counts.images, singular: "image"),
          PinaxFormat.count(counts.backends, singular: "backend"), place,
        ].joined(separator: " · ")
      }
      return LibrarySettingsRow(
        id: library.id, name: library.name, subtitle: subtitle, path: library.catalogURL.path,
        isMissing: isMissing, trailing: isMissing ? .locate : isCurrent ? .current : .switchTo,
        canRemove: app.canRemoveLibrary(library.id))
    }
  }
}

private struct LibraryRowIcon: View {
  let isMissing: Bool

  var body: some View {
    Image(systemName: isMissing ? "exclamationmark.triangle.fill" : "books.vertical")
      .font(.system(size: Metrics.libraryIconSize))
      .foregroundStyle(
        isMissing ? AnyShapeStyle(PinaxPalette.color(.orange)) : AnyShapeStyle(.secondary))
      .frame(width: Metrics.libraryIconWidth)
      .accessibilityHidden(true)
  }
}

private struct LibraryRowLabel: View {
  let name: String
  let subtitle: String
  let help: String
  var isWarning = false

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.rowSubtitleSpacing) {
      Text(name)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(name)
      Group {
        if isWarning {
          Text(subtitle)
            .foregroundStyle(PinaxPalette.StatusInk.warning)
        } else {
          Text(subtitle)
        }
      }
      .pinaxSettingsRowSubtitle()
      .monospacedDigit()
      .lineLimit(1)
      .truncationMode(.tail)
      .help(help)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// As on Backends › Domains.
private struct LibraryCurrentMark: View {
  var body: some View {
    Text("Current")
      .font(.caption.weight(.semibold))
      .foregroundStyle(PinaxPalette.accent)
      .fixedSize()
  }
}

extension View {
  fileprivate func libraryRowInsets() -> some View {
    padding(.vertical, Metrics.rowVerticalPadding)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
  }
}

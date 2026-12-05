import SwiftUI

/// The inspector's Used In group: up to
/// five references, then Show All (N) — Usage ▸ Images as a table with this
/// image open. One selection only; more reads "—".
struct UsedInGroup: View {
  let state: UsedInState?
  let isMultiple: Bool
  /// In the library inspector's band — no title of its own, and
  /// each row the reference's line in a capsule before a 12 pt
  /// "project · path".
  var inBand = false
  /// The Usage page only: a row is the file's name over
  /// "project › directory", with the reference's line in a capsule.
  var showsReferenceDetail = false
  /// A click on a Used In row in the band: show that file's images in Usage ▸
  /// Files. Without it the rows stay plain text.
  var showImagesInDocument: ((UsedInRow) -> Void)?
  let showAll: () -> Void

  /// The rows as they read, for the tests.
  var rowTexts: [String] {
    guard !isMultiple, let state else { return ["—"] }
    switch state {
    case .unknown: return ["Unknown"]
    case .notUsed: return ["Not used"]
    // The band draws the line in its capsule, not in the text.
    case let .used(rows, _, _): return rows.map { inBand ? $0.title : $0.text }
    }
  }

  /// The structured rows, for the Usage page's two-line form.
  var referenceRows: [UsedInRow] {
    guard !isMultiple, case let .used(rows, _, _) = state else { return [] }
    return rows
  }

  var showAllTitle: String? {
    guard !isMultiple, case let .used(rows, total, _) = state, total > rows.count else {
      return nil
    }
    return "Show All (\(total.formatted()))"
  }

  var body: some View {
    if inBand {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        if case .used = state, !isMultiple {
          ForEach(Array(referenceRows.enumerated()), id: \.offset) { index, row in
            if index > 0 {
              InspectorCardDivider()
            }
            bandRow(row)
              .inspectorCardRow()
          }
        } else {
          Text(rowTexts.joined())
            .pinaxFieldValue()
            .foregroundStyle(.tertiary)
            .inspectorCardRow()
        }
        if let showAllTitle {
          InspectorCardDivider()
          Button(showAllTitle, action: showAll)
            .buttonStyle(.link)
            .pinaxFieldValue()
            .inspectorCardRow()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      VStack(alignment: .leading, spacing: DesignMetrics.inspector.rowSpacing) {
        Text("Used In")
          .pinaxSectionTitle()
        if case .used = state, !isMultiple {
          if showsReferenceDetail {
            ForEach(Array(referenceRows.enumerated()), id: \.offset) { _, row in
              referenceRow(row)
            }
          } else {
            ForEach(rowTexts, id: \.self) { line in
              Text(line)
                .pinaxBody()
                .lineLimit(1)
                .truncationMode(.middle)
                .help(line)
            }
          }
        } else {
          Text(rowTexts.joined())
            .pinaxBody()
            .foregroundStyle(.tertiary)
        }
        if let showAllTitle {
          Button(showAllTitle, action: showAll)
            .buttonStyle(.link)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private func bandRow(_ row: UsedInRow) -> some View {
    if let showImagesInDocument {
      UsedInReferenceRowView(row: row, showImagesInDocument: showImagesInDocument)
    } else {
      referenceRow(row)
    }
  }

  /// The Usage page's row: a document glyph, the file over
  /// "project › directory", the line in a capsule at the trailing end.
  private func referenceRow(_ row: UsedInRow) -> some View {
    HStack(spacing: DesignMetrics.inspectorUsedIn.spacing) {
      Image(systemName: "doc")
        .pinaxGlyph(DesignMetrics.inspectorUsedIn.glyph)
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        Text(row.fileName)
          .pinaxLinkName()
          .lineLimit(1)
          .truncationMode(.middle)
        Text(row.location)
          .pinaxLinkPath()
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 0)
      if let line = row.line {
        UsageLineBadge(line: line)
      }
    }
    .help(row.text)
  }
}

/// The library inspector's row: the line in its capsule, the project, then
/// the file's path, which gives way in the middle. A reference without a
/// line keeps the capsule's room, so the names stay in one column.
struct UsedInLineRow: View {
  let row: UsedInRow

  var body: some View {
    HStack(spacing: DesignMetrics.inspectorUsedIn.spacing) {
      if let line = row.line {
        LineCapsule(line)
      } else {
        Color.clear
          .frame(width: DesignMetrics.externalsTable.lineCapsuleWidth, height: 0)
      }
      HStack(spacing: DesignMetrics.spacing.xs) {
        Text(row.project)
          .lineLimit(1)
        Group {
          Text("·")
          Text(row.path)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
      }
      .pinaxFieldValue()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .help(row.title)
  }
}

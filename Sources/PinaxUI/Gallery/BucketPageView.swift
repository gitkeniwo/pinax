import SwiftUI

/// Pure presentation helper for the shared Bucket top info bar (`BucketInfoBar`).
struct BucketInfoBarContent: Equatable {
  /// What the ⓘ popover says.
  let info: String
  let count: Int?
  let nounSingular: String
  let totalBytes: Int64?
  let checkedAt: Date?
  let isRefreshing: Bool

  typealias Piece = (text: String, isFigure: Bool)

  /// The left side: "261 objects" and "123,1 MB", each a figure with its
  /// unit after it; the groups are spaced apart by the bar.
  func summaryGroups() -> [[Piece]] {
    guard let count else { return [] }
    let noun = count == 1 ? nounSingular : nounSingular + "s"
    var groups: [[Piece]] = [[(count.formatted(), true), (" \(noun)", false)]]
    if count > 0, let totalBytes {
      let size = PinaxFormat.fileSize(totalBytes)
      if let space = size.firstIndex(of: " ") {
        groups.append([(String(size[..<space]), true), (String(size[space...]), false)])
      } else {
        groups.append([(size, true)])
      }
    }
    return groups
  }

  /// The capsule's words: the time for today, "yesterday", or the day.
  func checkedText(
    now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current
  ) -> String {
    if isRefreshing { return "Checking…" }
    guard let checkedAt else { return "Not checked" }
    return "Checked " + PinaxFormat.checkedLabel(checkedAt, now: now, locale: locale, calendar: calendar)
  }
}

/// Shared Bucket top bar: the counts on the left; on the right an ⓘ that
/// says what the page lists, then a capsule with the last check and Check Now.
struct BucketInfoBar: View {
  let content: BucketInfoBarContent
  let onRefresh: () -> Void
  var now: Date = Date()
  var locale: Locale = .current

  static let checkSymbol = "clock"

  /// The bar never outgrows the centre column: the capsule gives way to
  /// the icon and the pill, then the pill alone.
  var body: some View {
    ViewThatFits(in: .horizontal) {
      ForEach(ScopeCapsule.Style.allCases, id: \.self) { bar(capsule: $0) }
    }
    .padding(.horizontal, DesignMetrics.bucket.infoBarHorizontalPadding)
    .frame(maxWidth: .infinity)
    .frame(height: DesignMetrics.bucket.infoBarHeight)
    .background(.bar)
    .overlay(alignment: .bottom) { Divider() }
  }

  private func bar(capsule style: ScopeCapsule.Style) -> some View {
    HStack(spacing: DesignMetrics.bucket.infoBarSpacing) {
      ForEach(Array(content.summaryGroups().enumerated()), id: \.offset) { _, group in
        HStack(spacing: 0) {
          ForEach(Array(group.enumerated()), id: \.offset) { _, piece in
            if piece.isFigure {
              Text(piece.text).pinaxScopeFigure()
            } else {
              Text(piece.text).pinaxScopeSummary()
            }
          }
        }
        .lineLimit(1)
      }
      Spacer(minLength: DesignMetrics.bucket.infoBarSpacing)
      ScopeInfoButton(text: content.info)
      ScopeCapsule(
        symbol: Self.checkSymbol,
        showsSpinner: content.isRefreshing,
        text: content.checkedText(now: now, locale: locale),
        pill: content.isRefreshing ? nil : .init(title: "Check Now", perform: onRefresh),
        style: style)
    }
  }
}

/// Shared empty state for Bucket pages when backend and library are in sync.
struct BucketEmptyMatchView: View {
  let title: String
  let checkedAt: Date
  var now: Date = Date()
  var locale: Locale = .current

  static func checkedSubtitle(_ checkedAt: Date, now: Date = Date(), locale: Locale = .current)
    -> String
  {
    "Checked \(PinaxFormat.checkedTime(checkedAt, now: now, locale: locale))"
  }

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 6) {
        Image(systemName: "checkmark")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(PinaxPalette.Status.pass)
        Text(title)
          .font(.system(size: 14, weight: .semibold))
      }
      Text(Self.checkedSubtitle(checkedAt, now: now, locale: locale))
        .pinaxSecondary()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Shared two-column Bucket page container (left folder tree + right folder header
/// and grid/table content), collapsing cleanly on narrow widths.
struct BucketSplitBrowser<Item: BucketObjectItem & Equatable, FolderAction: View, Content: View>: View {
  let tree: BucketFolderTree<Item>
  let itemNounSingular: String
  @Binding var selectedFolderID: String?
  @Binding var sort: BucketFolderSort
  @Binding var groupByPrefix: Bool
  @Binding var collapsedGroups: Set<String>
  @Binding var listWidth: CGFloat
  let onToggleGroup: (String) -> Void
  let onMoveFolder: (Int) -> Void
  @ViewBuilder let folderAction: (_ isNarrow: Bool) -> FolderAction
  @ViewBuilder let content: () -> Content

  @State private var containerWidth: CGFloat = 0

  static func isNarrow(width: CGFloat) -> Bool {
    width > 0 && width < DesignMetrics.bucket.narrowThreshold
  }

  private var isNarrow: Bool { Self.isNarrow(width: containerWidth) }

  private var selectedFolder: BucketFolder<Item>? {
    guard let id = selectedFolderID else { return nil }
    return tree.folders.first(where: { $0.id == id })
  }

  private var headerTitle: String {
    selectedFolder?.label ?? "All folders"
  }

  private var headerCount: Int {
    selectedFolder?.items.count ?? tree.totalCount
  }

  private var headerBytes: Int64 {
    selectedFolder?.totalBytes ?? tree.totalBytes
  }

  var body: some View {
    HStack(spacing: 0) {
      if !isNarrow {
        BucketFolderListColumn(
          tree: tree,
          selectedFolderID: $selectedFolderID,
          sort: $sort,
          groupByPrefix: $groupByPrefix,
          collapsedGroups: collapsedGroups,
          onToggleGroup: onToggleGroup,
          onMoveFolder: onMoveFolder
        )
        .frame(width: listWidth)
        UsageListDivider(width: $listWidth)
      }

      VStack(alignment: .leading, spacing: 0) {
        rightHeader
        Divider()
        content()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
  }

  private var rightHeader: some View {
    HStack(spacing: DesignMetrics.bucket.folderHeaderSpacing) {
      if isNarrow {
        narrowFolderMenu
        Text(PinaxFormat.count(headerCount, singular: itemNounSingular))
          .pinaxUsageHeaderDetail()
          .lineLimit(1)
      } else {
        folderHeaderIcon
        VStack(alignment: .leading, spacing: 1) {
          Text(headerTitle)
            .pinaxUsageHeaderName()
            .lineLimit(1)
            .truncationMode(.middle)
          Text(
            "\(PinaxFormat.count(headerCount, singular: itemNounSingular)) · \(PinaxFormat.fileSize(headerBytes))"
          )
          .pinaxUsageHeaderDetail()
          .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      folderAction(isNarrow)
    }
    .padding(.horizontal, DesignMetrics.bucket.folderHeaderHorizontalPadding)
    .frame(height: DesignMetrics.bucket.folderHeaderHeight)
  }

  @ViewBuilder
  private var folderHeaderIcon: some View {
    if selectedFolder == nil {
      ColorSquare(size: .header, color: PinaxPalette.gray, content: .symbol("square.grid.2x2"))
    } else {
      ColorSquare(size: .header, color: PinaxPalette.aqua, content: .symbol("folder.fill"))
    }
  }

  private var narrowFolderMenu: some View {
    Menu {
      Button {
        selectedFolderID = nil
      } label: {
        menuEntry(
          title: "All folders (\(tree.totalCount.formatted()))",
          selected: selectedFolderID == nil)
      }
      ForEach(tree.groups) { group in
        Divider()
        Section(group.title) {
          ForEach(group.folders) { folder in
            Button {
              selectedFolderID = folder.id
            } label: {
              menuEntry(
                title: "\(folder.label) (\(folder.items.count.formatted()))",
                selected: selectedFolderID == folder.id)
            }
          }
        }
      }
    } label: {
      HStack(spacing: 5) {
        Text(headerTitle)
          .font(.callout.weight(.semibold))
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .pinaxGlyph(9.5, weight: .semibold)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8)
      .frame(height: 24)
      .background(PinaxPalette.grp, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }

  @ViewBuilder
  private func menuEntry(title: String, selected: Bool) -> some View {
    if selected {
      Label(title, systemImage: "checkmark")
    } else {
      Text(title)
    }
  }
}

private struct BucketFolderListColumn<Item: BucketObjectItem & Equatable>: View {
  let tree: BucketFolderTree<Item>
  @Binding var selectedFolderID: String?
  @Binding var sort: BucketFolderSort
  @Binding var groupByPrefix: Bool
  let collapsedGroups: Set<String>
  let onToggleGroup: (String) -> Void
  let onMoveFolder: (Int) -> Void

  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: DesignMetrics.bucket.folderRowSpacing) {
            allFoldersRow
            ForEach(tree.groups) { group in
              groupHeader(group)
              if !collapsedGroups.contains(group.id) {
                ForEach(group.folders) { folder in
                  folderRow(folder)
                }
              }
            }
          }
          .padding(.horizontal, DesignMetrics.usageFiles.listHorizontalPadding)
          .padding(.vertical, DesignMetrics.usageFiles.listVerticalPadding)
        }
        .scrollIndicators(.hidden)
        .onChange(of: selectedFolderID) { _, id in
          proxy.scrollTo(id ?? "__all__")
        }
      }
      .focusable()
      .focusEffectDisabled()
      .focused($focused)
      .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
        onMoveFolder(press.key == .upArrow ? -1 : 1)
        return .handled
      }
    }
  }

  private var header: some View {
    HStack(spacing: DesignMetrics.spacing.xs) {
      let folderCount = tree.folders.count
      HStack(spacing: 0) {
        Text(folderCount.formatted()).pinaxScopeFigure()
        Text(" " + (folderCount == 1 ? "folder" : "folders")).pinaxScopeSummary()
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      sortMenu
    }
    .padding(.leading, DesignMetrics.usageRevision.listHeaderLeading)
    .padding(.trailing, DesignMetrics.usageRevision.listHeaderTrailing)
    .frame(height: DesignMetrics.bucket.infoBarHeight)
  }

  private var sortMenu: some View {
    Menu {
      Section("Sort By") {
        ForEach(BucketFolderSortField.allCases) { field in
          Toggle(
            field.label,
            isOn: Binding(
              get: { sort.field == field },
              set: { if $0 { sort = .picking(field) } }))
        }
      }
      Section {
        let labels = sort.field.directionLabels
        Toggle(labels.descending, isOn: direction(ascending: false))
        Toggle(labels.ascending, isOn: direction(ascending: true))
      }
      Section {
        Toggle("Group by Prefix", isOn: $groupByPrefix)
      }
    } label: {
      HStack(spacing: DesignMetrics.spacing.xs) {
        Image(systemName: "arrow.up.arrow.down")
          .imageScale(.small)
        Text(sort.field.label)
        Image(systemName: "chevron.down")
          .imageScale(.small)
      }
      .pinaxListSortLabel()
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Sort folders")
  }

  private func direction(ascending: Bool) -> Binding<Bool> {
    Binding(
      get: { sort.ascending == ascending },
      set: { if $0 { sort.ascending = ascending } })
  }

  private var allFoldersRow: some View {
    let selected = selectedFolderID == nil
    return Button {
      selectedFolderID = nil
      focused = true
    } label: {
      HStack(spacing: DesignMetrics.spacing.s) {
        RoundedRectangle(
          cornerRadius: DesignMetrics.bucket.allFoldersIconRadius, style: .continuous
        )
        .fill(selected ? Color.white.opacity(0.22) : PinaxPalette.count)
        .frame(
          width: DesignMetrics.bucket.allFoldersIconSize,
          height: DesignMetrics.bucket.allFoldersIconSize
        )
        .overlay {
          Image(systemName: "square.grid.2x2")
            .pinaxGlyph(11, weight: .semibold)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        }
        VStack(alignment: .leading, spacing: 0) {
          Text("All folders")
            .pinaxUsageFileName()
            .lineLimit(1)
          Text(PinaxFormat.fileSize(tree.totalBytes))
            .pinaxUsageFileDate()
            .foregroundStyle(
              selected
                ? AnyShapeStyle(.white.opacity(DesignMetrics.usageFiles.selectedSecondaryOpacity))
                : AnyShapeStyle(.secondary))
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        CountCapsule(tree.totalCount, onAccent: selected)
      }
      .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .padding(.horizontal, DesignMetrics.bucket.folderRowHorizontalPadding)
      .frame(height: DesignMetrics.bucket.folderRowHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(SidebarSelectionPlate(isSelected: selected, inset: 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .id("__all__")
  }

  private func groupHeader(_ group: BucketFolderGroup<Item>) -> some View {
    let isOpen = !collapsedGroups.contains(group.id)
    return HStack(spacing: DesignMetrics.usageRevision.groupSpacing) {
      Image(systemName: isOpen ? "folder.fill" : "folder")
        .pinaxGlyph(DesignMetrics.usageRevision.groupGlyph)
      Text(group.title)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
      Text(group.totalCount.formatted())
        .monospacedDigit()
    }
    .pinaxUsageGroupHeader()
    .padding(.horizontal, DesignMetrics.usageFiles.groupHorizontalPadding)
    .padding(.top, 4)
    .frame(height: DesignMetrics.usageRevision.groupHeaderHeight)
    .contentShape(Rectangle())
    .onTapGesture { onToggleGroup(group.id) }
  }

  private func folderRow(_ folder: BucketFolder<Item>) -> some View {
    let selected = selectedFolderID == folder.id
    return Button {
      selectedFolderID = folder.id
      focused = true
    } label: {
      HStack(spacing: DesignMetrics.spacing.s) {
        VStack(alignment: .leading, spacing: 0) {
          Text(folder.label)
            .pinaxUsageFileName()
            .lineLimit(1)
            .truncationMode(.middle)
          Text(PinaxFormat.fileSize(folder.totalBytes))
            .pinaxUsageFileDate()
            .foregroundStyle(
              selected
                ? AnyShapeStyle(.white.opacity(DesignMetrics.usageFiles.selectedSecondaryOpacity))
                : AnyShapeStyle(.secondary))
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        CountCapsule(folder.items.count, onAccent: selected)
      }
      .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .padding(.leading, DesignMetrics.bucket.folderRowLeadingIndent)
      .padding(.trailing, DesignMetrics.bucket.folderRowHorizontalPadding)
      .frame(height: DesignMetrics.bucket.folderRowHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(SidebarSelectionPlate(isSelected: selected, inset: 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .id(folder.id)
    .help(folder.id.isEmpty ? "/" : folder.id)
  }
}

// MARK: - Shared Bucket Chrome & Inspector Parts

/// Top-left red `"Gone"` pill badge on Missing Objects tiles and previews.
struct BucketGoneBadge: View {
  var body: some View {
    Text("Gone")
      .font(.system(size: DesignMetrics.bucket.goneBadgeFontSize, weight: .semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, DesignMetrics.bucket.usedInChipHorizontalPadding)
      .padding(.vertical, DesignMetrics.bucket.usedInChipVerticalPadding)
      .background(
        PinaxPalette.goneBadgeFill,
        in: RoundedRectangle(
          cornerRadius: DesignMetrics.bucket.usedInChipRadius, style: .continuous))
      .padding(DesignMetrics.bucket.usedInChipInset)
  }
}

/// Non-blocking inline warning/error strip under the Bucket info bar.
struct BucketNoticeBanner: View {
  let message: String

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(PinaxPalette.orange)
      Text(message)
        .pinaxBody()
        .lineLimit(2)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, DesignMetrics.bucket.infoBarHorizontalPadding)
    .padding(.vertical, DesignMetrics.spacing.s)
    .background(PinaxPalette.band)
    .overlay(alignment: .bottom) { Divider() }
  }
}

/// Shared Bucket grid tile container with square media slot, optional corner overlay,
/// selection border, and selectable filename caption plate.
struct BucketGridTileFrame<Media: View>: View {
  let filename: String
  let helpKey: String
  let isSelected: Bool
  let placeholderColor: Color
  let media: Media

  init(
    filename: String,
    helpKey: String,
    isSelected: Bool,
    placeholderColor: Color,
    @ViewBuilder media: () -> Media
  ) {
    self.filename = filename
    self.helpKey = helpKey
    self.isSelected = isSelected
    self.placeholderColor = placeholderColor
    self.media = media()
  }

  static var selectionRingColor: Color { PinaxPalette.accentFill }

  var body: some View {
    let thumbRadius = DesignMetrics.radius.thumbnail
    VStack(alignment: .leading, spacing: DesignMetrics.grid.captionSpacing) {
      Color.clear
        .aspectRatio(1, contentMode: .fit)
        .background(
          RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
            .fill(placeholderColor)
        )
        .overlay {
          media
        }
        .clipShape(RoundedRectangle(cornerRadius: thumbRadius, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
            .strokeBorder(
              isSelected ? Self.selectionRingColor : PinaxPalette.inspectorCardRing,
              lineWidth: isSelected ? DesignMetrics.bucket.tileSelectionRingWidth : 0.5)
        }

      Text(filename)
        .pinaxCaption()
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, isSelected ? 5 : 0)
        .background(
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(isSelected ? PinaxPalette.accentFill : .clear)
        )
        .help(helpKey)
    }
  }
}

/// Shared trackpad pinch-to-zoom modifier wired to `GalleryModel.zoomIn()` / `zoomOut()`.
struct BucketPinchZoomModifier: ViewModifier {
  @ObservedObject var gallery: GalleryModel
  @State private var accumulator = PinchZoomAccumulator()
  @State private var previousScale: CGFloat?

  func body(content: Content) -> some View {
    content.simultaneousGesture(
      MagnifyGesture()
        .onChanged { value in
          defer { previousScale = value.magnification }
          guard let previous = previousScale else { return }
          var rungs = accumulator.advance(by: value.magnification - previous)
          while rungs != 0 {
            if rungs > 0 { gallery.zoomIn() } else { gallery.zoomOut() }
            rungs += rungs > 0 ? -1 : 1
          }
        }
        .onEnded { _ in
          previousScale = nil
          accumulator.reset()
        }
    )
  }
}

/// Shared `Used In` rows for a single Bucket item in the right-hand inspector.
struct BucketSingleUsedInCard: View {
  let usages: [BucketUsageEntry]
  let storageKey: String
  var emptyText: String? = nil

  var body: some View {
    InspectorCardSection(
      "Used In",
      storageKey: storageKey,
      count: usages.isEmpty ? nil : usages.count.formatted()
    ) {
      VStack(alignment: .leading, spacing: 0) {
        if usages.isEmpty, let emptyText {
          Text(emptyText)
            .pinaxFieldValue()
            .foregroundStyle(.tertiary)
            .inspectorCardRow()
        } else {
          ForEach(Array(usages.enumerated()), id: \.offset) { index, usage in
            if index > 0 { InspectorCardDivider() }
            BucketUsedInRowView(usage: usage)
          }
        }
      }
    }
  }
}

/// One clickable broken/live reference row inside `BucketSingleUsedInCard`.
struct BucketUsedInRowView: View {
  let usage: BucketUsageEntry

  var body: some View {
    Button {
      if let url = usage.fileURL { NSWorkspace.shared.open(url) }
    } label: {
      HStack(spacing: DesignMetrics.inspectorUsedIn.spacing) {
        Image(systemName: "doc")
          .pinaxGlyph(DesignMetrics.inspectorUsedIn.glyph)
          .foregroundStyle(.secondary)
        Text(usage.row.fileName)
          .pinaxLinkName()
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        if let line = usage.row.line {
          LineCapsule(line)
        }
      }
      .inspectorCardRow()
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(usage.fileURL == nil)
    .help(usage.row.text)
  }
}

/// Shared grouped `Used In` card for multi-selection on Bucket pages.
struct BucketMultiUsedInCard: View {
  let entries: [BucketGroupedUsageRow]
  let storageKey: String

  var body: some View {
    InspectorCardSection(
      "Used In",
      storageKey: storageKey,
      count: entries.count.formatted()
    ) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
          if index > 0 { InspectorCardDivider() }
          Button {
            if let url = entry.fileURL { NSWorkspace.shared.open(url) }
          } label: {
            HStack(spacing: DesignMetrics.externalsInspector.usedInSpacing) {
              Image(systemName: "doc")
                .pinaxGlyph(DesignMetrics.externalsInspector.usedInGlyph)
                .foregroundStyle(.secondary)
              Text(entry.row.fileName)
                .pinaxLinkName()
                .lineLimit(1)
                .truncationMode(.middle)
              Spacer(minLength: 0)
              Text(entry.count.formatted())
                .pinaxSecondary()
                .monospacedDigit()
            }
            .padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
            .padding(.vertical, DesignMetrics.externalsInspector.compactUsedInVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(entry.fileURL == nil)
          .help(entry.row.title)
        }
      }
    }
  }
}

/// Shared key-value row inside Bucket inspector cards.
struct BucketKVRow: View {
  let key: String
  let value: String

  var body: some View {
    HStack(spacing: DesignMetrics.spacing.s) {
      Text(key)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer(minLength: DesignMetrics.spacing.s)
      Text(value)
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .monospacedDigit()
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
    .padding(.vertical, DesignMetrics.externalsInspector.kvRowVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

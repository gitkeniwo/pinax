import AppKit
import CatalogCore
import SwiftUI

/// Bucket ▸ Not in Library: all objects in the selected bucket not currently in the library,
/// reusing the shared Bucket two-column layout and grid/table view toggle.
struct NotInLibraryView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: NotInLibraryModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .sheet(item: $model.addSheet) { sheet in
      AddToLibrarySheetView(model: model, sheet: sheet)
    }
  }

  @ViewBuilder
  private var content: some View {
    if case let .loaded(snapshot) = model.presentation {
      loadedContent(snapshot)
    } else if case let .failed(message) = model.presentation {
      VStack(spacing: DesignMetrics.spacing.m) {
        FailureStateView(message: message)
        Button("Try Again") { Task { await model.refresh() } }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if model.presentation == .loading || gallery.isLoadingPage {
      ProgressView("Checking \(model.activeBackend?.slug ?? "bucket")…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if gallery.backendPresence == .none || model.backends.isEmpty {
      ContentUnavailableView(.noBucket)
    } else if !model.canImport {
      ContentUnavailableView(
        "Read-Only Library", systemImage: "externaldrive.fill.badge.plus",
        description: Text("Open the library writable to list bucket objects."))
    } else {
      ProgressView("Checking \(model.activeBackend?.slug ?? "bucket")…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder
  private func loadedContent(_ snapshot: NotInLibraryModel.Snapshot) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      BucketInfoBar(
        content: BucketInfoBarContent(
          sentence: model.infoSentence,
          count: snapshot.objects.count,
          nounSingular: "object",
          totalBytes: snapshot.totalBytes,
          checkedAt: snapshot.checkedAt,
          isRefreshing: model.isImporting),
        onRefresh: { Task { await model.refresh() } })

      if let error = model.importError {
        importErrorBanner(error)
      }

      if snapshot.objects.isEmpty {
        BucketEmptyMatchView(title: model.emptyMatchTitle, checkedAt: snapshot.checkedAt)
      } else {
        BucketSplitBrowser(
          tree: snapshot.tree,
          itemNounSingular: "object",
          selectedFolderID: $model.selectedFolderID,
          sort: $model.folderSort,
          groupByPrefix: $model.groupsByPrefix,
          collapsedGroups: $model.collapsedGroups,
          listWidth: $model.folderListWidth,
          onToggleGroup: { model.toggleGroup($0) },
          onMoveFolder: { model.moveFolderSelection(by: $0) }
        ) { isNarrow in
          Button(folderActionTitle(isNarrow: isNarrow)) {
            model.requestAddFolder()
          }
          .disabled(model.displayedObjects.isEmpty || model.isImporting || !model.canImport)
        } content: {
          switch gallery.viewMode {
          case .grid:
            NotInLibraryGridView(
              gallery: gallery,
              model: model,
              items: model.displayedObjects,
              backendSlug: snapshot.backendSlug)
          case .table:
            NotInLibraryTableView(
              gallery: gallery,
              model: model,
              items: model.displayedObjects)
          }
        }
      }
    }
  }

  private func folderActionTitle(isNarrow: Bool) -> String {
    if model.selectedFolderID == nil {
      return isNarrow ? "Add All…" : "Add All to Library…"
    }
    return isNarrow ? "Add Folder…" : "Add Folder to Library…"
  }

  private func importErrorBanner(_ message: String) -> some View {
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

// MARK: - Grid View

struct NotInLibraryGridView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: NotInLibraryModel
  let items: [NotInLibraryObject]
  let backendSlug: String

  @State private var pinchAccumulator = PinchZoomAccumulator()
  @State private var pinchPreviousScale: CGFloat?

  private var gridItems: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: AssetGridView.cellSpacing, alignment: .top),
      count: gallery.gridColumns)
  }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: gridItems, spacing: AssetGridView.rowSpacing) {
        ForEach(items) { item in
          NotInLibraryTile(
            item: item,
            backendSlug: backendSlug,
            cache: model.thumbnails,
            isSelected: model.selectedKeys.contains(item.key)
          )
          .contentShape(Rectangle())
          .onTapGesture {
            model.clickItem(item)
          }
          .contextMenu {
            Button("Add to Library…") {
              model.requestAddItem(item)
            }
            .disabled(!model.canImport || model.isImporting)
            Button("Copy URL") {
              PasteboardWriter.copy(item.url)
            }
          }
        }
      }
      .padding(AssetGridView.gridInset / 2)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      model.clearSelection()
    }
    .onCommand(#selector(NSText.copy(_:))) {
      model.copySelectionURLs()
    }
    .simultaneousGesture(
      MagnifyGesture()
        .onChanged { value in pinch(scale: value.magnification) }
        .onEnded { _ in
          pinchPreviousScale = nil
          pinchAccumulator.reset()
        }
    )
  }

  private func pinch(scale: CGFloat) {
    defer { pinchPreviousScale = scale }
    guard let previous = pinchPreviousScale else { return }
    var rungs = pinchAccumulator.advance(by: scale - previous)
    while rungs != 0 {
      if rungs > 0 { gallery.zoomIn() } else { gallery.zoomOut() }
      rungs += rungs > 0 ? -1 : 1
    }
  }
}

/// Grid tile for Not in Library: square thumbnail, ONLY "Used in N" bottom-left chip when
/// referenced by articles (never a "Needs download" badge), teal border + caption plate on select.
struct NotInLibraryTile: View {
  let item: NotInLibraryObject
  let backendSlug: String
  let cache: ThumbnailCache?
  let isSelected: Bool

  static var selectionRingColor: Color { PinaxPalette.accentFill }

  var body: some View {
    let thumbRadius = DesignMetrics.radius.thumbnail
    VStack(alignment: .leading, spacing: DesignMetrics.grid.captionSpacing) {
      Color.clear
        .aspectRatio(1, contentMode: .fit)
        .background(
          RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
            .fill(PinaxPalette.band)
        )
        .overlay {
          BucketThumbnailView(
            item: item,
            backendSlug: backendSlug,
            cache: cache,
            confined: true)
        }
        .overlay(alignment: .bottomLeading) {
          if let usedBadge = Self.usedInChipText(for: item) {
            Text(usedBadge)
              .font(.system(size: 10.5, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(.white)
              .padding(.horizontal, DesignMetrics.bucket.usedInChipHorizontalPadding)
              .padding(.vertical, DesignMetrics.bucket.usedInChipVerticalPadding)
              .background(
                Color.black.opacity(DesignMetrics.bucket.usedInChipOpacity),
                in: RoundedRectangle(
                  cornerRadius: DesignMetrics.bucket.usedInChipRadius, style: .continuous))
              .padding(DesignMetrics.bucket.usedInChipInset)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: thumbRadius, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
            .strokeBorder(
              isSelected ? Self.selectionRingColor : PinaxPalette.inspectorCardRing,
              lineWidth: isSelected ? DesignMetrics.bucket.tileSelectionRingWidth : 0.5)
        }

      Text(item.filename)
        .pinaxCaption()
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, isSelected ? 5 : 0)
        .background(
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(isSelected ? PinaxPalette.accentFill : .clear)
        )
        .help(item.key)
    }
  }

  /// Exposed purely so tests can assert tiles only show `"Used in N"` when referenced
  /// and never show `"Needs download"`.
  static func usedInChipText(for item: NotInLibraryObject) -> String? {
    item.usedInCount > 0 ? "Used in \(item.usedInCount.formatted())" : nil
  }
}

// MARK: - Table View

struct NotInLibraryTableView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: NotInLibraryModel
  let items: [NotInLibraryObject]

  var body: some View {
    Table(items, selection: $model.selectedKeys) {
      TableColumn("Name") { item in
        let selected = model.selectedKeys.contains(item.key)
        let side = max(24, min(gallery.tableRowHeight - DesignMetrics.table.thumbnailInset, 42))
        HStack(spacing: 10) {
          BucketThumbnailView(
            item: item,
            backendSlug: model.activeBackend?.slug ?? model.selectedBackendSlug ?? "",
            cache: model.thumbnails,
            confined: true)
            .frame(width: side, height: side)
            .background(
              PinaxPalette.band,
              in: RoundedRectangle(
                cornerRadius: DesignMetrics.bucket.tableThumbnailRadius, style: .continuous))
            .clipShape(
              RoundedRectangle(
                cornerRadius: DesignMetrics.bucket.tableThumbnailRadius, style: .continuous))
          VStack(alignment: .leading, spacing: 1) {
            Text(item.filename)
              .pinaxBody()
              .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
              .lineLimit(1)
              .truncationMode(.middle)
            if item.usedInCount > 0 {
              Text("Used in \(item.usedInCount.formatted())")
                .pinaxCaption()
                .monospacedDigit()
                .foregroundStyle(
                  selected
                    ? AnyShapeStyle(.white.opacity(DesignMetrics.assetTable.selectedSecondaryOpacity))
                    : AnyShapeStyle(.secondary))
                .lineLimit(1)
            }
          }
        }
        .contextMenu {
          Button("Add to Library…") {
            model.requestAddItem(item)
          }
          .disabled(!model.canImport || model.isImporting)
          Button("Copy URL") {
            PasteboardWriter.copy(item.url)
          }
        }
      }
      TableColumn("Size") { item in
        let selected = model.selectedKeys.contains(item.key)
        Text(PinaxFormat.fileSize(item.byteSize))
          .pinaxBody()
          .monospacedDigit()
          .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .width(min: 64, ideal: DesignMetrics.bucket.tableSizeColumnWidth, max: 110)

      TableColumn("Modified") { item in
        let selected = model.selectedKeys.contains(item.key)
        Text(item.modifiedDayText ?? "—")
          .pinaxBody()
          .monospacedDigit()
          .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .width(min: 80, ideal: DesignMetrics.bucket.tableModifiedColumnWidth, max: 140)
    }
    .tableStyle(.inset(alternatesRowBackgrounds: true))
    .background(AssetTableSelectionPlate(selectedIndexes: selectedRowIndexes, enabled: true))
    .onCommand(#selector(NSText.copy(_:))) {
      model.copySelectionURLs()
    }
  }

  private var selectedRowIndexes: IndexSet {
    IndexSet(items.indices.filter { model.selectedKeys.contains(items[$0].key) })
  }
}

// MARK: - Thumbnail Loader

struct BucketThumbnailView: View {
  let item: NotInLibraryObject
  let backendSlug: String
  let cache: ThumbnailCache?
  var contentMode: ContentMode = .fill
  var confined = true

  @State private var image: CGImage?

  init(
    item: NotInLibraryObject,
    backendSlug: String,
    cache: ThumbnailCache?,
    contentMode: ContentMode = .fill,
    confined: Bool = true
  ) {
    self.item = item
    self.backendSlug = backendSlug
    self.cache = cache
    self.contentMode = contentMode
    self.confined = confined
    _image = State(initialValue: cache?.peekMemoryImage(for: item.thumbnailCacheKey))
  }

  var body: some View {
    Group {
      if confined {
        Color.clear.overlay { picture }
      } else {
        ZStack { picture }
      }
    }
    .clipped()
    .task(id: item.thumbnailCacheKey) {
      guard let cache else {
        image = nil
        return
      }
      image = cache.peekMemoryImage(for: item.thumbnailCacheKey)
      let request = ThumbnailRequest(
        sha256: item.thumbnailCacheKey,
        sourceURL: URL(string: item.url) ?? URL(fileURLWithPath: "/dev/null"),
        backendSlug: backendSlug.isEmpty ? nil : backendSlug,
        objectKey: item.key)
      if let cached = await cache.cachedImage(for: request) {
        image = cached
        return
      }
      do {
        if let loaded = try await cache.image(for: request) {
          image = loaded
        }
      } catch is CancellationError {
      } catch {}
    }
  }

  @ViewBuilder
  private var picture: some View {
    if let image {
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: contentMode)
    } else {
      Image(systemName: "photo")
        .font(.title2)
        .foregroundStyle(.tertiary)
    }
  }
}

// MARK: - Add to Library Sheet

struct AddToLibrarySheetView: View {
  @ObservedObject var model: NotInLibraryModel
  let sheet: AddToLibrarySheetState

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(sheet.title)
        .font(.system(size: 15, weight: .bold))

      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      VStack(alignment: .leading, spacing: 0) {
        breakdownRow {
          HStack(spacing: 4) {
            Text(sheet.instantCount.formatted())
              .fontWeight(.semibold)
              .monospacedDigit()
            Text("add instantly")
          }
          if sheet.isProbingMetadata {
            Spacer(minLength: 8)
            ProgressView()
              .controlSize(.small)
          }
        }
        Divider()
          .padding(.leading, 12)
        breakdownRow {
          Group {
            if sheet.downloadCount == 0 {
              Text("0").fontWeight(.semibold).monospacedDigit() + Text(" need download")
            } else if sheet.downloadCount == 1 {
              Text("1").fontWeight(.semibold).monospacedDigit()
                + Text(" needs one download (about \(PinaxFormat.fileSize(sheet.downloadBytes))) to read size and hash")
            } else {
              Text(sheet.downloadCount.formatted()).fontWeight(.semibold).monospacedDigit()
                + Text(" need one download each (about \(PinaxFormat.fileSize(sheet.downloadBytes))) to read size and hash")
            }
          }
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .background(PinaxPalette.inspectorCard, in: shape)
      .overlay(shape.strokeBorder(PinaxPalette.inspectorCardRing, lineWidth: 0.5))

      HStack(spacing: 8) {
        Spacer()
        Button("Cancel") { model.dismissAddSheet() }
          .keyboardShortcut(.cancelAction)
        if let instantTitle = sheet.instantButtonTitle {
          Button(instantTitle) {
            Task { await model.confirmAddInstantOnly() }
          }
          .disabled(!sheet.canRunInstant)
        }
        if let allTitle = sheet.allButtonTitle {
          Button(allTitle) {
            Task { await model.confirmAddAll() }
          }
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .keyboardShortcut(.defaultAction)
          .disabled(!sheet.canRunAll)
        }
      }
    }
    .padding(20)
    .frame(width: DesignMetrics.bucket.addSheetWidth)
  }

  private func breakdownRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    HStack(spacing: 8) {
      content()
        .font(.callout)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
  }
}

// MARK: - Status Bar

struct NotInLibrarySelectionStatus: View {
  @ObservedObject var model: NotInLibraryModel

  var body: some View {
    if let text = model.selectionStatusText {
      ChromeMetrics.text(text)
    }
  }
}

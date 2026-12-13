import AppKit
import CatalogCore
import SwiftUI

/// Bucket ▸ Missing Objects: active library records whose object is confirmed gone
/// from the selected backend, reusing the shared Bucket two-column layout and grid/table toggle.
struct MissingObjectsView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: BucketMissingObjectsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .confirmationDialog(
      model.pendingArchive?.title ?? "",
      isPresented: Binding(
        get: { model.pendingArchive != nil },
        set: { if !$0 { model.cancelArchive() } }
      ),
      titleVisibility: .visible,
      presenting: model.pendingArchive
    ) { pending in
      Button(pending.confirmLabel) {
        Task { await model.confirmArchive(pending) }
      }
      Button("Cancel", role: .cancel) { model.cancelArchive() }
    } message: { pending in
      Text(pending.message)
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
      loadingView
    } else if gallery.backendPresence == .none || model.backends.isEmpty {
      ContentUnavailableView(.noBucket)
    } else if !model.canCheck {
      ContentUnavailableView(
        "Missing Objects Unavailable", systemImage: "externaldrive.fill.badge.exclamationmark",
        description: Text("Open the library to check missing objects."))
    } else {
      loadingView
    }
  }

  private var loadingView: some View {
    let label: String = if let progress = model.checkProgress, progress.total > 0 {
      "Checking \(model.backendDisplayName)… \(progress.completed.formatted()) of \(progress.total.formatted())"
    } else {
      "Checking \(model.backendDisplayName)…"
    }
    return ProgressView(label)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private func loadedContent(_ snapshot: BucketMissingObjectsModel.Snapshot) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      BucketInfoBar(
        content: BucketInfoBarContent(
          info: model.infoText,
          count: snapshot.records.count,
          nounSingular: "record",
          totalBytes: nil,
          checkedAt: snapshot.checkedAt,
          isRefreshing: model.isRefreshing),
        onRefresh: { Task { await model.refresh() } })

      if let error = model.archiveError {
        BucketNoticeBanner(message: error)
      } else if snapshot.unverifiedCount > 0 {
        BucketNoticeBanner(
          message:
            "\(PinaxFormat.count(snapshot.unverifiedCount, singular: "record")) could not be verified in \(model.backendDisplayName).")
      }

      if snapshot.records.isEmpty {
        BucketEmptyMatchView(title: model.emptyMatchTitle, checkedAt: snapshot.checkedAt)
      } else {
        BucketSplitBrowser(
          tree: snapshot.tree,
          itemNounSingular: "record",
          selectedFolderID: $model.selectedFolderID,
          sort: $model.folderSort,
          groupByPrefix: $model.groupsByPrefix,
          collapsedGroups: $model.collapsedGroups,
          listWidth: $model.folderListWidth,
          onToggleGroup: { model.toggleGroup($0) },
          onMoveFolder: { model.moveFolderSelection(by: $0) }
        ) { _ in
          Button("Archive \(model.displayedObjects.count.formatted())…") {
            model.requestArchiveDisplayed()
          }
          .disabled(model.displayedObjects.isEmpty || model.isArchiving || !model.canArchive)
        } content: {
          switch gallery.viewMode {
          case .grid:
            MissingObjectsGridView(
              gallery: gallery,
              model: model,
              items: model.displayedObjects,
              backendSlug: snapshot.backendSlug)
          case .table:
            MissingObjectsTableView(
              gallery: gallery,
              model: model,
              items: model.displayedObjects,
              backendSlug: snapshot.backendSlug)
          }
        }
      }
    }
  }
}

// MARK: - Grid View

struct MissingObjectsGridView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: BucketMissingObjectsModel
  let items: [MissingObjectItem]
  let backendSlug: String

  private var gridItems: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: AssetGridView.cellSpacing, alignment: .top),
      count: gallery.gridColumns)
  }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: gridItems, spacing: AssetGridView.rowSpacing) {
        ForEach(items) { item in
          MissingObjectTile(
            item: item,
            backendSlug: backendSlug,
            cache: model.thumbnails,
            isSelected: model.selectedIDs.contains(item.id)
          )
          .contentShape(Rectangle())
          .onTapGesture {
            model.clickItem(item)
          }
          .contextMenu {
            MissingObjectContextMenu(model: model, item: item)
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
    .modifier(BucketPinchZoomModifier(gallery: gallery))
  }
}

/// Grid tile for Bucket ▸ Missing Objects: renders cached thumbnail if present or a clean
/// neutral grey placeholder when uncached, overlaid with a top-left red `"Gone"` pill badge.
struct MissingObjectTile: View {
  let item: MissingObjectItem
  let backendSlug: String
  let cache: ThumbnailCache?
  let isSelected: Bool

  static let goneBadgeText = "Gone"

  var body: some View {
    BucketGridTileFrame(
      filename: item.filename,
      helpKey: item.key,
      isSelected: isSelected,
      placeholderColor: PinaxPalette.missingPlaceholderFill
    ) {
      MissingObjectCachedThumbnailView(
        item: item,
        backendSlug: backendSlug,
        cache: cache,
        confined: true)
        .overlay(alignment: .topLeading) {
          BucketGoneBadge()
        }
    }
  }
}

// MARK: - Table View

struct MissingObjectsTableView: View {
  @ObservedObject var gallery: GalleryModel
  @ObservedObject var model: BucketMissingObjectsModel
  let items: [MissingObjectItem]
  let backendSlug: String

  var body: some View {
    Table(items, selection: $model.selectedIDs) {
      TableColumn("Name") { item in
        let selected = model.selectedIDs.contains(item.id)
        let side = max(24, min(gallery.tableRowHeight - DesignMetrics.table.thumbnailInset, 42))
        HStack(spacing: 10) {
          MissingObjectCachedThumbnailView(
            item: item,
            backendSlug: backendSlug,
            cache: model.thumbnails,
            confined: true,
            tier: .compact)
            .frame(width: side, height: side)
            .background(
              PinaxPalette.missingPlaceholderFill,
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
            Text(subtitle(for: item))
              .pinaxCaption()
              .monospacedDigit()
              .foregroundStyle(
                selected
                  ? AnyShapeStyle(.white.opacity(DesignMetrics.assetTable.selectedSecondaryOpacity))
                  : AnyShapeStyle(.secondary))
              .lineLimit(1)
          }
        }
        .contextMenu {
          MissingObjectContextMenu(model: model, item: item)
        }
      }
      TableColumn("Size") { item in
        let selected = model.selectedIDs.contains(item.id)
        Text(PinaxFormat.fileSize(item.byteSize))
          .pinaxBody()
          .monospacedDigit()
          .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .width(min: 64, ideal: DesignMetrics.bucket.tableSizeColumnWidth, max: 110)

      TableColumn("Uploaded") { item in
        let selected = model.selectedIDs.contains(item.id)
        Text(item.uploadedDayText.isEmpty ? "—" : item.uploadedDayText)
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

  private func subtitle(for item: MissingObjectItem) -> String {
    item.usedInCount > 0
      ? "Gone · Used in \(item.usedInCount.formatted())"
      : "Gone"
  }

  private var selectedRowIndexes: IndexSet {
    IndexSet(items.indices.filter { model.selectedIDs.contains(items[$0].id) })
  }
}

private struct MissingObjectContextMenu: View {
  @ObservedObject var model: BucketMissingObjectsModel
  let item: MissingObjectItem

  var body: some View {
    let multiCount = model.selectedIDs.contains(item.id) ? model.selectedItems.count : 1
    let archiveTitle = multiCount > 1 ? "Archive \(multiCount.formatted())…" : "Archive…"
    Button(archiveTitle) {
      model.requestArchiveItem(item)
    }
    .disabled(!model.canArchive || model.isArchiving)
    Button("Copy URL") {
      PasteboardWriter.copy(item.url)
    }
  }
}

// MARK: - Cache-Only Thumbnail Loader

/// Renders an already-cached thumbnail by asset SHA-256 without issuing network
/// or signed-fallback downloads for objects that are gone from the bucket.
struct MissingObjectCachedThumbnailView: View {
  private struct LoadKey: Equatable {
    let sha256: String
    let tier: ThumbnailTier
  }

  let item: MissingObjectItem
  let backendSlug: String
  let cache: ThumbnailCache?
  var contentMode: ContentMode = .fill
  var confined = true
  var tier: ThumbnailTier = .full

  @State private var image: CGImage?

  init(
    item: MissingObjectItem,
    backendSlug: String,
    cache: ThumbnailCache?,
    contentMode: ContentMode = .fill,
    confined: Bool = true,
    tier: ThumbnailTier = .full
  ) {
    self.item = item
    self.backendSlug = backendSlug
    self.cache = cache
    self.contentMode = contentMode
    self.confined = confined
    self.tier = tier
    _image = State(initialValue: cache?.peekMemoryImage(for: item.sha256, tier: tier))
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
    .task(id: LoadKey(sha256: item.sha256, tier: tier)) {
      guard let cache else {
        image = nil
        return
      }
      if let mem = cache.peekMemoryImage(for: item.sha256, tier: tier) {
        image = mem
        return
      }
      let request = ThumbnailRequest(
        sha256: item.sha256,
        sourceURL: URL(string: item.url) ?? URL(fileURLWithPath: "/dev/null"),
        backendSlug: backendSlug.isEmpty ? nil : backendSlug,
        objectKey: item.key)
      image = await cache.cachedImage(for: request, tier: tier)
    }
  }

  @ViewBuilder
  private var picture: some View {
    if let image {
      Image(decorative: image, scale: 1)
        .resizable()
        .aspectRatio(contentMode: contentMode)
    } else {
      Color.clear
    }
  }
}

// MARK: - Status Bar

struct MissingObjectsSelectionStatus: View {
  @ObservedObject var model: BucketMissingObjectsModel

  var body: some View {
    if let text = model.selectionStatusText {
      ChromeMetrics.text(text)
    }
  }
}

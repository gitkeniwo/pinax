import AppKit
import CatalogCore
import SwiftUI

/// Toolbar-strip inspector header for Bucket ▸ Missing Objects.
struct MissingObjectsInspectorTitle: View {
  @ObservedObject var model: BucketMissingObjectsModel

  var body: some View {
    if let item = model.singleSelectedItem {
      FormatSquare(mime: item.mime)
      VStack(alignment: .leading, spacing: DesignMetrics.inspectorHeader.titleSpacing) {
        Text(item.filename)
          .pinaxInspectorTitle()
          .lineLimit(1)
          .truncationMode(.middle)
        Text(model.inspectorSubtitle(for: item))
          .pinaxSecondary()
          .lineLimit(1)
      }
    } else if model.selectedItems.count > 1 {
      let count = model.selectedItems.count
      ColorSquare(
        size: .sidebar,
        color: PinaxPalette.red,
        content: .symbol("externaldrive.fill.badge.exclamationmark"))
      VStack(alignment: .leading, spacing: DesignMetrics.inspectorHeader.titleSpacing) {
        Text(PinaxFormat.count(count, singular: "Record"))
          .pinaxInspectorTitle()
          .lineLimit(1)
        Text(model.multiSelectionHeaderSubtitle)
          .pinaxSecondary()
          .lineLimit(1)
      }
    }
  }
}

/// Right-hand inspector body for Bucket ▸ Missing Objects (single, multi, or empty).
struct MissingObjectsInspector: View {
  @ObservedObject var model: BucketMissingObjectsModel

  var body: some View {
    let selected = model.selectedItems
    if selected.isEmpty {
      InspectorEmptyState(kind: EmptyStates.inspectorKind(on: .missingObjects))
        .containerRelativeFrame(.vertical)
    } else if selected.count == 1, let item = selected.first {
      MissingObjectsSingleInspector(model: model, item: item)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignMetrics.inspector.padding)
    } else {
      MissingObjectsMultiInspector(model: model, items: selected)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignMetrics.inspector.padding)
    }
  }
}

private struct MissingObjectsSingleInspector: View {
  @ObservedObject var model: BucketMissingObjectsModel
  let item: MissingObjectItem

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspector.bandSpacing) {
      VStack(alignment: .leading, spacing: DesignMetrics.inspector.heroSpacing) {
        let shape = RoundedRectangle(
          cornerRadius: DesignMetrics.inspector.previewRadius, style: .continuous)
        MissingObjectCachedThumbnailView(
          item: item,
          backendSlug: model.activeBackend?.slug ?? model.selectedBackendSlug ?? "",
          cache: model.thumbnails,
          contentMode: .fill,
          confined: true)
          .frame(height: 170)
          .frame(maxWidth: .infinity)
          .background(PinaxPalette.missingPlaceholderFill, in: shape)
          .overlay(alignment: .topLeading) {
            BucketGoneBadge()
          }
          .clipShape(shape)
          .overlay {
            shape.strokeBorder(
              PinaxPalette.inspectorPreviewRing, lineWidth: DesignMetrics.inspector.previewRingWidth)
          }

        HStack(spacing: DesignMetrics.inspectorStats.spacing) {
          InspectorStatBadge(
            PinaxFormat.fileSize(item.byteSize),
            systemImage: "internaldrive",
            style: PinaxFormat.isLarge(item.byteSize) ? .large : .neutral)
          InspectorStatBadge(
            item.dimensionsText ?? "— × —",
            systemImage: "arrow.up.left.and.arrow.down.right",
            style: item.dimensionsText == nil ? .muted : .accent)
        }
      }

      BucketSingleUsedInCard(
        usages: item.usedIn,
        storageKey: "pinax.inspector.missingObjects.usedIn",
        emptyText: "Not used")

      InspectorCardSection("Source & Link", storageKey: "pinax.inspector.missingObjects.sourceLink") {
        VStack(alignment: .leading, spacing: 0) {
          BucketKVRow(
            key: "Uploaded",
            value: item.uploadedDayText.isEmpty ? "—" : item.uploadedDayText)
          InspectorCardDivider()
          BucketKVRow(
            key: model.lastSeenRowTitle,
            value: item.lastSeenDayText ?? "—")
        }
      }
    }
  }
}

private struct MissingObjectsMultiInspector: View {
  @ObservedObject var model: BucketMissingObjectsModel
  let items: [MissingObjectItem]

  static let stripLimit = 9
  static let stripColumns = 3

  static func archiveButtonTitle(count: Int) -> String {
    "Archive \(count.formatted())…"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspector.bandSpacing) {
      VStack(alignment: .leading, spacing: DesignMetrics.inspector.heroSpacing) {
        LazyVGrid(
          columns: Array(
            repeating: GridItem(.flexible(), spacing: DesignMetrics.spacing.s),
            count: Self.stripColumns),
          spacing: DesignMetrics.spacing.s
        ) {
          ForEach(items.prefix(Self.stripLimit)) { item in
            let shape = RoundedRectangle(
              cornerRadius: DesignMetrics.externalsInspector.previewRadius, style: .continuous)
            MissingObjectCachedThumbnailView(
              item: item,
              backendSlug: model.activeBackend?.slug ?? model.selectedBackendSlug ?? "",
              cache: model.thumbnails,
              contentMode: .fill,
              confined: true,
              tier: .compact)
              .aspectRatio(1, contentMode: .fit)
              .background(PinaxPalette.missingPlaceholderFill, in: shape)
              .clipShape(shape)
              .overlay {
                shape.strokeBorder(
                  PinaxPalette.inspectorPreviewRing,
                  lineWidth: DesignMetrics.inspector.previewRingWidth)
              }
          }
        }

        let totalBytes = model.selectedByteTotal
        let brokenLinks = items.reduce(0) { $0 + $1.usedInCount }
        HStack(spacing: DesignMetrics.inspectorStats.spacing) {
          InspectorStatBadge(
            PinaxFormat.fileSize(totalBytes),
            systemImage: "internaldrive",
            style: PinaxFormat.isLarge(totalBytes) ? .large : .neutral)
          InspectorStatBadge(
            brokenLinks == 0
              ? "Not used"
              : PinaxFormat.count(brokenLinks, singular: "broken link"),
            systemImage: "link",
            style: brokenLinks == 0 ? .muted : .accent)
        }
      }

      Button {
        model.requestArchiveSelection()
      } label: {
        Text(Self.archiveButtonTitle(count: items.count))
          .fontWeight(.semibold)
          .lineLimit(1)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .tint(PinaxPalette.accentFill)
      .controlSize(.large)
      .disabled(!model.canArchive || model.isArchiving)

      let usedIn = model.groupedUsedInForSelection
      if !usedIn.isEmpty {
        BucketMultiUsedInCard(
          entries: usedIn,
          storageKey: "pinax.inspector.missingObjects.multiUsedIn")
      }
    }
  }
}

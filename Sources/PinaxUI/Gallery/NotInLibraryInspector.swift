import AppKit
import CatalogCore
import SwiftUI

/// Toolbar-strip inspector header for Bucket ▸ Not in Library.
struct NotInLibraryInspectorTitle: View {
  @ObservedObject var model: NotInLibraryModel

  var body: some View {
    if let item = model.singleSelectedItem {
      let metadata = model.metadata(for: item.key)
      let mime = Self.resolvedMime(item: item, metadata: metadata)
      FormatSquare(mime: mime)
      VStack(alignment: .leading, spacing: DesignMetrics.inspectorHeader.titleSpacing) {
        Text(item.filename)
          .pinaxInspectorTitle()
          .lineLimit(1)
          .truncationMode(.middle)
        Text("In \(model.activeBackend?.slug ?? model.selectedBackendSlug ?? "bucket"), not in the library")
          .pinaxSecondary()
          .lineLimit(1)
      }
    } else if model.selectedItems.count > 1 {
      let count = model.selectedItems.count
      ColorSquare(
        size: .sidebar,
        color: PinaxPalette.yellow,
        content: .symbol("externaldrive.fill.badge.plus"))
      VStack(alignment: .leading, spacing: DesignMetrics.inspectorHeader.titleSpacing) {
        Text(PinaxFormat.count(count, singular: "Image"))
          .pinaxInspectorTitle()
          .lineLimit(1)
        Text(model.multiSelectionHeaderSubtitle)
          .pinaxSecondary()
          .lineLimit(1)
      }
    }
  }

  static func resolvedMime(item: NotInLibraryObject, metadata: BucketObjectMetadata) -> String {
    if case let .instant(candidate) = metadata, !candidate.mime.isEmpty {
      return candidate.mime
    }
    if case let .needsDownload(mime?, _, _) = metadata, !mime.isEmpty {
      return mime
    }
    return item.guessedMime
  }
}

/// Right-hand inspector body for Bucket ▸ Not in Library (single, multi, or empty).
struct NotInLibraryInspector: View {
  @ObservedObject var model: NotInLibraryModel

  var body: some View {
    let selected = model.selectedItems
    if selected.isEmpty {
      InspectorEmptyState(kind: EmptyStates.inspectorKind(on: .notInLibrary))
        .containerRelativeFrame(.vertical)
    } else if selected.count == 1, let item = selected.first {
      NotInLibrarySingleInspector(model: model, item: item)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignMetrics.inspector.padding)
    } else {
      NotInLibraryMultiInspector(model: model, items: selected)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignMetrics.inspector.padding)
    }
  }
}

private struct NotInLibrarySingleInspector: View {
  @ObservedObject var model: NotInLibraryModel
  let item: NotInLibraryObject
  @State private var copiedURL = false

  private var metadata: BucketObjectMetadata { model.metadata(for: item.key) }

  private var dimensionsText: String? {
    if case let .instant(candidate) = metadata {
      return PinaxFormat.dimensions(width: candidate.width, height: candidate.height)
    }
    return nil
  }

  private var metadataLabel: String {
    switch metadata {
    case .instant: return "In object headers"
    case .unchecked, .needsDownload: return "Needs download"
    }
  }

  private var lastModifiedText: String {
    if case let .needsDownload(_, lastModified?, _) = metadata,
      let date = PinaxFormat.parseTimestamp(lastModified)
    {
      return date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute(.twoDigits))
        .replacingOccurrences(of: ", ", with: " at ")
    }
    if let date = item.lastModifiedDate {
      return date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute(.twoDigits))
        .replacingOccurrences(of: ", ", with: " at ")
    }
    return item.lastModifiedISO ?? "—"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspector.bandSpacing) {
      VStack(alignment: .leading, spacing: DesignMetrics.inspector.heroSpacing) {
        let shape = RoundedRectangle(
          cornerRadius: DesignMetrics.inspector.previewRadius, style: .continuous)
        BucketThumbnailView(
          item: item,
          backendSlug: model.activeBackend?.slug ?? model.selectedBackendSlug ?? "",
          cache: model.thumbnails,
          contentMode: .fill,
          confined: true)
          .frame(height: 170)
          .frame(maxWidth: .infinity)
          .background(PinaxPalette.band, in: shape)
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
            dimensionsText ?? "— × —",
            systemImage: "arrow.up.left.and.arrow.down.right",
            style: dimensionsText == nil ? .muted : .accent)
        }
      }

      if !item.usedIn.isEmpty {
        BucketSingleUsedInCard(
          usages: item.usedIn,
          storageKey: "pinax.inspector.notInLibrary.usedIn")
      }

      InspectorCardSection("Details", storageKey: "pinax.inspector.notInLibrary.details") {
        VStack(alignment: .leading, spacing: 0) {
          BucketKVRow(key: "Metadata", value: metadataLabel)
          InspectorCardDivider()
          BucketKVRow(key: "Last modified", value: lastModifiedText)
          InspectorCardDivider()
          HStack(spacing: DesignMetrics.spacing.s) {
            Button {
              PasteboardWriter.copy(item.url)
              copiedURL = true
              Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                copiedURL = false
              }
            } label: {
              Label(copiedURL ? "Copied" : "Copy URL", systemImage: copiedURL ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(
              InspectorActionPillButtonStyle(
                foreground: copiedURL ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.primary))
            )
            Spacer(minLength: 0)
            Button("Add to Library…") {
              model.requestAddItem(item)
            }
            .buttonStyle(InspectorActionPillButtonStyle())
            .disabled(!model.canImport || model.isImporting)
          }
          .padding(.horizontal, DesignMetrics.inspectorCard.rowHorizontalPadding)
          .padding(.vertical, DesignMetrics.externalsInspector.kvRowVerticalPadding)
        }
      }
    }
  }
}

private struct NotInLibraryMultiInspector: View {
  @ObservedObject var model: NotInLibraryModel
  let items: [NotInLibraryObject]

  static let stripLimit = 9
  static let stripColumns = 3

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
            BucketThumbnailView(
              item: item,
              backendSlug: model.activeBackend?.slug ?? model.selectedBackendSlug ?? "",
              cache: model.thumbnails,
              contentMode: .fill,
              confined: true,
              tier: .compact)
              .aspectRatio(1, contentMode: .fit)
              .background(PinaxPalette.band, in: shape)
              .clipShape(shape)
              .overlay {
                shape.strokeBorder(
                  PinaxPalette.inspectorPreviewRing,
                  lineWidth: DesignMetrics.inspector.previewRingWidth)
              }
          }
        }

        let totalBytes = model.selectedByteTotal
        let needsDownload = model.selectedNeedsDownloadCount
        HStack(spacing: DesignMetrics.inspectorStats.spacing) {
          InspectorStatBadge(
            PinaxFormat.fileSize(totalBytes),
            systemImage: "internaldrive",
            style: PinaxFormat.isLarge(totalBytes) ? .large : .neutral)
          if needsDownload > 0 {
            InspectorStatBadge(
              needsDownload == 1 ? "1 needs download" : "\(needsDownload.formatted()) need download",
              systemImage: "arrow.down.circle",
              style: .muted)
          }
        }
      }

      Button {
        model.requestAddSelection()
      } label: {
        Text("Add \(items.count.formatted()) to Library…")
          .fontWeight(.semibold)
          .lineLimit(1)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .tint(PinaxPalette.accentFill)
      .controlSize(.large)
      .disabled(!model.canImport || model.isImporting)

      let usedIn = model.groupedUsedInForSelection
      if !usedIn.isEmpty {
        BucketMultiUsedInCard(
          entries: usedIn,
          storageKey: "pinax.inspector.notInLibrary.multiUsedIn")
      }
    }
  }
}

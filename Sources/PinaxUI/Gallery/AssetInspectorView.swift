import AppKit
import CatalogCore
import SwiftUI

/// One stable root: the `ScrollView` below is present in every
/// state, and so are the sections inside it. The old shape —
/// `Group { if let details ScrollView else Text }` — destroyed the whole
/// subtree whenever `selectedDetails` crossed nil, which happens on real
/// transitions (grid → orphans clears `rows` before the report lands), and a
/// destroyed subtree is what "inspector flicker" actually was. The fix is
/// identity, not animation: sections are structural, data
/// is optional.
///
/// Flat groups split by dividers, the way Photos' ⌘I
/// panel and Finder's Get Info are — preview, title block, Link, Note, Tags,
/// Used In, Projects, Identity. With nothing selected the column shows only "No
/// Selection"; the sections stay mounted underneath it, hidden and
/// taking no height, so the next selection fills them in instead of building
/// them. Live usage is per-asset and framed as a lower bound — `0 live`
/// never reads as proof an asset is unused.
struct AssetInspectorView: View {
  @ObservedObject var model: GalleryModel

  /// Identity instrument, exercised by the hosted stability test: it
  /// renders as the background of the Identity group's first row — the
  /// deepest always-present spot in the stable root — and must appear exactly
  /// once per hosting no matter how the selection (or its absence) changes.
  /// The test ships a falsifier twin of the old branch-swap shape proving
  /// this counter would re-fire if the identity broke again.
  var identityProbe: (() -> Void)? = nil

  /// Tests observe a real root-level `@State` value across window resizes:
  /// the docked inspector keeps its identity at every width.
  var presentationIdentityProbe: ((UUID) -> Void)? = nil
  /// The gallery's docked column: the translucent sidebar material, like the
  /// navigation sidebar opposite. Off for standalone hosting.
  var usesMaterialBackground = false
  /// Where the Link group's copy button writes; tests pass a private board.
  var pasteboard: NSPasteboard = .general
  /// Where the link row's Open in Browser sends the public URL; tests
  /// record it instead.
  var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

  @State private var pendingUnlink: PendingUnlink?
  @State private var presentationIdentity = UUID()
  @State private var copiedFeedback: CopiedFeedback?
  @State private var copyFeedbackTask: Task<Void, Never>?
  /// The text field being edited. Escape, a click on the column's empty
  /// space or a new selection ends the edit, so a note never keeps its
  /// focus with no way out.
  @FocusState private var focusedField: EditedField?

  enum EditedField: Hashable {
    case note, tag
  }

  private enum CopiedFeedback: Equatable {
    case link, key, sha
  }

  struct PendingUnlink: Identifiable {
    let id = UUID()
    let slug: String
    let name: String
    let liveCount: Int
  }

  private var details: CatalogAssetDetails? { model.selectedDetails }
  /// Two or more rows selected. `details` is nil then (the single
  /// path is driven by `selectedID`), so Link, Note and Identity read "—".
  private var multiCount: Int? {
    model.selectedIDs.count > 1 ? model.selectedIDs.count : nil
  }
  /// The selection's summary while two or more rows are selected.
  private var selectionSummary: LibrarySelectionSummary? {
    multiCount == nil ? nil : model.librarySelectionSummary
  }
  private var editable: Bool { model.editor != nil }
  /// Nothing to show — the column is "No Selection" alone. Also on
  /// the surfaces that list references, not assets.
  private var showsNoSelection: Bool {
    !model.showsAssetSelection || (details == nil && multiCount == nil)
  }

  var body: some View {
    ScrollView {
      ZStack(alignment: .top) {
        sections
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(DesignMetrics.inspector.padding)
          // Hidden, not removed: the sections keep their identity through
          // the empty state (the stable root).
          .frame(height: showsNoSelection ? 0 : nil, alignment: .top)
          .opacity(showsNoSelection ? 0 : 1)
          .allowsHitTesting(!showsNoSelection)
          .accessibilityHidden(showsNoSelection)
        if model.shownSelection == .externals {
          // A reference, not an asset — its own sections.
          ExternalInspector(model: model.externals)
        } else if model.shownSelection == .notInLibrary {
          NotInLibraryInspector(model: model.notInLibrary)
        } else if model.shownSelection == .missingObjects {
          MissingObjectsInspector(model: model.missingObjects)
        } else if showsNoSelection {
          InspectorEmptyState(kind: EmptyStates.inspectorKind(on: model.shownSelection))
            .containerRelativeFrame(.vertical)
        }
      }
      // The inspector column animates through proposals much narrower
      // than its final width. Keep the content's reported width bounded by
      // that final column and clip it during the transition, or its intrinsic
      // minimum can over-constrain the split view and push the sidebar left.
      .frame(width: GalleryWidthBudget.inspectorWidth, alignment: .leading)
      .clipped()
    }
    .scrollIndicators(.hidden)
    .background {
      if usesMaterialBackground {
        SidebarMaterialBackground()
      } else {
        Color(nsColor: .controlBackgroundColor)
      }
    }
    .background(
      Color.clear.onAppear {
        presentationIdentityProbe?(presentationIdentity)
      }
    )
    .confirmationDialog(
      "Remove “\(pendingUnlink?.name ?? "")”?",
      isPresented: Binding(
        get: { pendingUnlink != nil },
        set: { if !$0 { pendingUnlink = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button(
        "Remove anyway — the image will disappear from this project's manifest",
        role: .destructive
      ) {
        guard let slug = pendingUnlink?.slug else { return }
        Task {
          await model.setProjectMembership(false, slug: slug, confirmedUnlink: true)
        }
        pendingUnlink = nil
      }
      Button("Cancel", role: .cancel) { pendingUnlink = nil }
    } message: {
      Text(
        "The site still references this image \(pendingUnlink?.liveCount ?? 0)× in "
          + "\(pendingUnlink?.name ?? ""). Removing membership hides it from this "
          + "project's export immediately, and re-scanning will not restore it."
      )
    }
    .confirmationDialog(
      model.pendingSelectionUnlink?.title ?? "",
      isPresented: Binding(
        get: { model.pendingSelectionUnlink != nil },
        set: { if !$0 { model.cancelSelectionUnlink() } }
      ),
      titleVisibility: .visible,
      presenting: model.pendingSelectionUnlink
    ) { pending in
      Button(pending.confirmLabel, role: .destructive) {
        Task { await model.confirmSelectionUnlink(pending) }
      }
      Button("Cancel", role: .cancel) { model.cancelSelectionUnlink() }
    } message: { pending in
      Text(pending.message)
    }
  }

  // MARK: - Sections (top to bottom)

  /// The collapsible bands, in display order; each
  /// remembers per window whether it is open. Identity starts closed, as
  /// its disclosure group did.
  enum Band: String, CaseIterable {
    case sourceLink, note, tagsLabels, usedIn, projects, identity

    var title: String {
      switch self {
      case .sourceLink: return "Source & Link"
      case .note: return "Note"
      case .tagsLabels: return "Tags & Labels"
      case .projects: return "Projects"
      case .usedIn: return "Used In"
      case .identity: return "Identity"
      }
    }

    var storageKey: String { "pinax.inspector.band.\(rawValue)" }
    var expandedByDefault: Bool { self != .identity }
  }

  /// The bands top to bottom: Usage leads with Used In; every other page
  /// has it just above Projects.
  static func bandOrder(on surface: SidebarSelection) -> [Band] {
    surface == .usage
      ? [.usedIn, .sourceLink, .note, .tagsLabels, .projects, .identity]
      : [.sourceLink, .note, .tagsLabels, .usedIn, .projects, .identity]
  }

  private var sections: some View {
    // Usage leads with Used In; every other page keeps the
    // standard order. The first band reads `bandOrder`, which the
    // tests pin.
    let leadsWithUsedIn = Self.bandOrder(on: model.shownSelection).first == .usedIn
    return VStack(alignment: .leading, spacing: DesignMetrics.inspector.bandSpacing) {
      VStack(alignment: .leading, spacing: DesignMetrics.inspector.heroSpacing) {
        preview
        if let details {
          metadataRow(details)
        }
      }
      if let summary = selectionSummary {
        // A selection: its folders, the files using it and Optimize take
        // the place of the one image's link and note.
        LibrarySelectionBands(model: model, summary: summary)
      } else {
        if leadsWithUsedIn { usedInBand }
        band(.sourceLink) { sourceLinkFields }
        band(.note, isFocused: focusedField == .note) { noteField }
      }
      band(.tagsLabels) { tagsLabelsFields }
      if !leadsWithUsedIn, selectionSummary == nil { usedInBand }
      if selectionSummary == nil, let scope = model.singleOptimizeScope,
        let optimize = model.optimize
      {
        // After the image's facts and usage: measuring savings is not the
        // first thing to read.
        InspectorOptimizeBand(
          model: model, optimize: optimize, scope: scope,
          fileName: details.map(InspectorOptimizeBand.fileName) ?? "",
          pages: InspectorOptimizeBand.pages(model.usedIn),
          isPNG: details?.item.asset.mime == OptimizeFormat.png.mime)
      }
      band(.projects) { projectsRows }
      identityGroup
    }
    // A click on the column's empty space ends an edit; the controls above
    // keep their own clicks.
    .background {
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { focusedField = nil }
    }
    .onChange(of: model.selectedIDs) {
      focusedField = nil
      copiedFeedback = nil
    }
  }

  /// Both Library and Usage share the cleaner two-line reference row inside the Used In card.
  private var usedInBand: some View {
    band(.usedIn, count: usedInCount) {
      UsedInGroup(
        state: model.usedIn, isMultiple: multiCount != nil, inBand: true,
        showsReferenceDetail: true,
        showImagesInDocument: { [model] row in
          Task { await model.showImagesInDocument(row) }
        }
      ) { [model] in
        guard let id = model.selectedID else { return }
        Task { await model.showAllUsage(of: id) }
      }
    }
  }

  /// The Used In band's trailing figure (the reference
  /// count) once there is a single selection that something references.
  var usedInCount: String? {
    guard multiCount == nil, case let .used(_, total, _) = model.usedIn else { return nil }
    return total.formatted()
  }

  private func band<Content: View>(
    _ band: Band, count: String? = nil, isFocused: Bool = false,
    @ViewBuilder content: () -> Content
  ) -> some View {
    InspectorCardSection(
      band.title, storageKey: band.storageKey, expandedByDefault: band.expandedByDefault,
      count: count, isFocused: isFocused, content: content)
  }

  /// An empty field once something is selected.
  private func placeholder(_ text: String = "—") -> some View {
    Text(text)
      .pinaxFieldValue()
      .foregroundStyle(.tertiary)
  }

  /// The column inside the inspector's padding.
  static var columnWidth: CGFloat {
    GalleryWidthBudget.inspectorWidth - 2 * DesignMetrics.inspector.padding
  }

  // MARK: - 0. Title

  /// What the title names: the file over "date · kind". It is drawn in the
  /// column's strip under the toolbar (`InspectorTitleBar`), beside the
  /// toolbar's own inspector toggle.
  static func headerTitle(_ details: CatalogAssetDetails) -> (title: String, subtitle: String) {
    let asset = details.item.asset
    return (
      asset.originalFilename ?? "—",
      [PinaxFormat.date(asset.uploadedAt, style: .dayTime), PinaxFormat.kind(mime: asset.mime)]
        .joined(separator: " · ")
    )
  }

  // MARK: - 1. Preview

  /// The one rounded container in this file: the thumbnail's.
  @ViewBuilder
  private var preview: some View {
    if multiCount != nil {
      if let summary = model.librarySelectionSummary {
        LibrarySelectionHero(model: model, summary: summary)
      }
    } else if let details {
      let shape = RoundedRectangle(cornerRadius: DesignMetrics.inspector.previewRadius, style: .continuous)
      ThumbnailView(item: details.item, cache: model.thumbnails, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(height: Self.previewHeight(width: details.item.asset.width, height: details.item.asset.height))
        .background(.quaternary, in: shape)
        .clipShape(shape)
        .overlay {
          shape.strokeBorder(
            PinaxPalette.inspectorPreviewRing, lineWidth: DesignMetrics.inspector.previewRingWidth)
        }
    }
  }

  /// The asset's own aspect across the column's width, at least
  /// `previewMinHeight` and at most `previewMaxHeight`; an asset without
  /// dimensions gets the cap. Computed from constants, so the preview never
  /// negotiates its size.
  static func previewHeight(width: Int?, height: Int?) -> CGFloat {
    let maxHeight = DesignMetrics.inspector.previewMaxHeight
    guard let width, let height, width > 0, height > 0 else {
      return maxHeight
    }
    let aspect = columnWidth * CGFloat(height) / CGFloat(width)
    return min(maxHeight, max(DesignMetrics.inspector.previewMinHeight, aspect))
  }

  // MARK: - 2. S4 Quiet Metadata Row

  /// S4 single-line quiet metadata strip under the preview: file size on the
  /// left (highlighted in orange when large) and pixel dimensions on the right
  /// (omitted cleanly when absent).
  struct MetadataStrip: Equatable {
    let size: String
    let isLarge: Bool
    let dimensions: String?
  }

  static func metadataStrip(_ asset: Asset) -> MetadataStrip {
    MetadataStrip(
      size: PinaxFormat.fileSize(asset.byteSize),
      isLarge: PinaxFormat.isLarge(asset.byteSize),
      dimensions: PinaxFormat.dimensions(width: asset.width, height: asset.height))
  }

  private func metadataRow(_ details: CatalogAssetDetails) -> some View {
    let meta = Self.metadataStrip(details.item.asset)
    return HStack(spacing: DesignMetrics.inspectorStats.spacing) {
      InspectorStatBadge(
        meta.size,
        systemImage: "internaldrive",
        style: meta.isLarge ? .large : .neutral
      )
      .frame(width: DesignMetrics.inspectorStats.sizeWidth)
      .help("File size")
      InspectorStatBadge(
        meta.dimensions ?? "—",
        systemImage: "aspectratio",
        style: meta.dimensions != nil ? .accent : .muted
      )
      .help("Dimensions")
    }
  }

  // MARK: - 3. Source & Link

  /// Where the image came from, as `AssetSourceDescription` words it, with
  /// the entry date in `PinaxFormat`.
  static func sourceText(_ details: CatalogAssetDetails) -> String {
    AssetSourceDescription(asset: details.item.asset, backend: details.item.backend)
      .text(date: PinaxFormat.date(details.item.asset.createdAt, style: .day))
  }

  /// A migrated asset's original link, which its Source row opens.
  static func sourceOriginalURL(_ details: CatalogAssetDetails) -> URL? {
    AssetSourceDescription(asset: details.item.asset, backend: details.item.backend).originalURL
  }

  /// The source's square colour: the grid's (`SourceTint.token`); Pinax's
  /// own uploads, unmarked in the grid, are gray.
  static func sourceToken(_ source: AssetSource) -> PinaxPalette.Token {
    SourceCaption.tint(of: source)?.token ?? .gray
  }

  /// The link's two lines: its file name, then "host › directory › …".
  static func linkParts(_ link: String) -> (name: String, location: String) {
    guard let url = URL(string: link), let host = url.host, !host.isEmpty else {
      return (link, "")
    }
    let components = url.pathComponents.filter { $0 != "/" }
    guard let name = components.last else { return (host, "") }
    return (name, ([host] + components.dropLast()).joined(separator: " › "))
  }

  private var sourceLinkFields: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      sourceRow
        .inspectorCardRow()
      InspectorCardDivider()
      linkRow
        .inspectorCardRow()
    }
  }

  @ViewBuilder
  private var sourceRow: some View {
    if let details {
      let text = Self.sourceText(details)
      let original = Self.sourceOriginalURL(details)
      let source = AssetSource.of(meta: details.item.asset.meta)
      HStack(spacing: DesignMetrics.inspectorSource.spacing) {
        InspectorSourceSquare(source: source)
        if let original {
          // Migrated from <host> opens the image where it was copied from.
          Button {
            NSWorkspace.shared.open(original)
          } label: {
            sourceLabel(text)
              .lineLimit(2)
              .multilineTextAlignment(.leading)
          }
          .buttonStyle(.plain)
          .help(original.absoluteString)
        } else {
          sourceLabel(text)
            .lineLimit(2)
            .help(text)
        }
      }
    } else {
      placeholder()
    }
  }

  private func sourceLabel(_ text: String) -> Text {
    if let range = text.range(of: " · ") {
      let head = String(text[..<range.lowerBound])
      let tail = String(text[range.lowerBound...])
      return Text(head).font(.callout)
        + Text(tail).font(.callout).foregroundStyle(.secondary)
    }
    return Text(text).font(.callout)
  }

  @ViewBuilder
  private var linkRow: some View {
    if let details, !details.item.url.isEmpty {
      let url = details.item.url
      let parts = Self.linkParts(url)
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        VStack(alignment: .leading, spacing: DesignMetrics.inspectorLink.blockSpacing) {
          // Not selectable: a selectable Text drops its truncation. The copy button and ⌘C carry the link instead.
          VStack(alignment: .leading, spacing: DesignMetrics.inspectorFields.linkLineSpacing) {
            Text(parts.name)
              .pinaxLinkName()
              .lineLimit(1)
              .truncationMode(.middle)
            if !parts.location.isEmpty {
              Text(parts.location)
                .pinaxLinkPath()
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .help(url)
          linkActions
        }
        if let linkHealth = model.linkHealth {
          InspectorLinkHealthNotice(
            linkHealth: linkHealth,
            details: details,
            onOpenBackendSettings: { [model] in
              model.onOpenBackendSettings?(details.item.backend.slug)
            }
          )
        }
      }
    } else {
      placeholder()
    }
  }

  /// The link row's actions: copy (split primary button), download, open in browser.
  enum LinkAction: String, CaseIterable, Identifiable {
    case copy, download, openInBrowser

    var id: String { rawValue }

    var title: String {
      switch self {
      case .copy: return "Copy Link"
      case .download: return "Download Original"
      case .openInBrowser: return "Open in Browser"
      }
    }

    var systemImage: String {
      switch self {
      case .copy: return "doc.on.doc"
      case .download: return "arrow.down.to.line"
      case .openInBrowser: return "arrow.up.right.square"
      }
    }
  }

  /// The selected asset's public URL, as Open in Browser opens it.
  var browserURL: URL? {
    details.flatMap { URL(string: $0.item.url) }
  }

  func isEnabled(_ action: LinkAction) -> Bool {
    switch action {
    case .copy: return copyButtonFormat != nil
    case .download: return model.canDownloadSelection
    case .openInBrowser: return browserURL != nil
    }
  }

  /// A link button's click. Copy is ⌘C's own call; Download is File ▸
  /// Download Original's (`OriginalDownloader` through the gallery); Open
  /// hands the public URL to the default browser.
  func perform(_ action: LinkAction) async {
    switch action {
    case .copy:
      copyInDefaultFormat()
      triggerCopyFeedback(.link)
    case .download: await model.downloadSelection()
    case .openInBrowser:
      if let browserURL { openURL(browserURL) }
    }
  }

  private var linkActions: some View {
    HStack(spacing: DesignMetrics.inspectorLink.iconButtonSpacing) {
      splitCopyButton
      Spacer(minLength: 0)
      HStack(spacing: DesignMetrics.inspectorLink.iconButtonSpacing) {
        ForEach([LinkAction.download, .openInBrowser]) { action in
          Button {
            Task { await perform(action) }
          } label: {
            Label(action.title, systemImage: action.systemImage)
          }
          .buttonStyle(InspectorActionIconButtonStyle())
          .disabled(!isEnabled(action))
          .help(action.title)
        }
      }
    }
  }

  /// Split primary copy button: left half copies in the default format (⌘C),
  /// right half chevron menu lists the remaining Copy As formats.
  @ViewBuilder
  private var splitCopyButton: some View {
    if let format = copyButtonFormat {
      let otherFormats = model.copyFormats.filter { $0.id != format.id }
      let shape = RoundedRectangle(
        cornerRadius: DesignMetrics.inspectorLink.actionRadius, style: .continuous)
      let isCopied = copiedFeedback == .link
      HStack(spacing: DesignMetrics.spacing.none) {
        Button {
          copyInDefaultFormat()
          triggerCopyFeedback(.link)
        } label: {
          HStack(spacing: DesignMetrics.inspectorLink.splitMainSpacing) {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
              .pinaxGlyph(11, weight: isCopied ? .semibold : .regular)
            Text(isCopied ? "Copied" : format.name)
              .font(.subheadline.weight(.medium))
              .lineLimit(1)
          }
          .foregroundStyle(isCopied ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.primary))
          .padding(.horizontal, DesignMetrics.inspectorLink.splitMainHorizontalPadding)
          .frame(height: DesignMetrics.inspectorLink.actionHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled(.copy))
        .help("Copy as \(format.name) (⌘C)")

        if !otherFormats.isEmpty {
          Rectangle()
            .fill(PinaxPalette.inspectorButtonSep)
            .frame(
              width: DesignMetrics.inspectorLink.splitDividerWidth,
              height: DesignMetrics.inspectorLink.splitDividerHeight)

          Menu {
            ForEach(otherFormats) { other in
              Button(other.name) {
                copy(as: other)
                triggerCopyFeedback(.link)
              }
            }
          } label: {
            Image(systemName: "chevron.down")
              .pinaxGlyph(DesignMetrics.inspectorLink.popupChevron, weight: .semibold)
              .foregroundStyle(.secondary)
              .padding(.horizontal, DesignMetrics.inspectorLink.splitDropHorizontalPadding)
              .frame(height: DesignMetrics.inspectorLink.actionHeight)
              .contentShape(Rectangle())
          }
          .menuStyle(.button)
          .buttonStyle(.plain)
          .menuIndicator(.hidden)
          .fixedSize()
          .help("Copy As")
        }
      }
      .background(PinaxPalette.grp, in: shape)
      .clipShape(shape)
      .overlay {
        shape.strokeBorder(
          PinaxPalette.inspectorButtonRing, lineWidth: DesignMetrics.inspectorLink.actionRingWidth)
      }
    }
  }

  private func triggerCopyFeedback(_ target: CopiedFeedback) {
    copiedFeedback = target
    copyFeedbackTask?.cancel()
    copyFeedbackTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      guard !Task.isCancelled else { return }
      if copiedFeedback == target {
        copiedFeedback = nil
      }
    }
  }

  /// The format the copy button and the pop-up are named after: ⌘C's.
  var copyButtonFormat: CopyFormat? {
    model.defaultCopyFormat ?? model.copyFormats.first
  }

  /// The copy button's click.
  func copyInDefaultFormat() {
    model.copySelectionInDefaultFormat(to: pasteboard)
  }

  /// One of the pop-up's items.
  func copy(as format: CopyFormat) {
    model.copySelection(as: format, to: pasteboard)
  }

  // MARK: - 6. Note

  private var noteField: some View {
    let note = details?.item.asset.note
    return VStack(alignment: .leading, spacing: DesignMetrics.inspector.rowSpacing) {
      if editable, details != nil {
        TextField(
          "Note",
          text: $model.noteDraft,
          prompt: Text("Add a note…").foregroundColor(Color(nsColor: .tertiaryLabelColor)),
          axis: .vertical
        )
          .textFieldStyle(.plain)
          .pinaxFieldValue()
          .frame(maxWidth: .infinity, alignment: .leading)
          .focused($focusedField, equals: .note)
          .onExitCommand { focusedField = nil }
          .onSubmit { Task { await model.saveNote() } }
          .disabled(model.isSavingEdit)
        if model.isSavingEdit {
          ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else if model.noteDraft != (note ?? "") {
          Button("Save") { Task { await model.saveNote() } }
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      } else if let note {
        Text(note)
          .pinaxFieldValue()
          .textSelection(.enabled)
      } else {
        placeholder(details == nil ? "—" : "No note")
      }
    }
    .padding(.horizontal, DesignMetrics.inspectorCard.noteHorizontalPadding)
    .padding(.vertical, DesignMetrics.inspectorCard.noteVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .onTapGesture {
      if editable, details != nil {
        focusedField = .note
      }
    }
  }

  // MARK: - 8. Tags & Labels

  private var tagsLabelsFields: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      tagsValue
        .inspectorCardRow()
      InspectorCardDivider()
      labelsValue
        .inspectorCardRow()
    }
  }

  @ViewBuilder
  private var tagsValue: some View {
    if let details {
      if details.tags.isEmpty && !editable {
        placeholder("No tags")
      } else {
        VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
          if !details.tags.isEmpty {
            FlowLayout(spacing: DesignMetrics.spacing.xs) {
              ForEach(details.tags, id: \.self) { tag in
                HStack(spacing: DesignMetrics.spacing.xs) {
                  Text(tag)
                    .pinaxCaption()
                  if editable {
                    Button {
                      Task { await model.removeTag(tag) }
                    } label: {
                      Image(systemName: "xmark.circle.fill")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove tag “\(tag)”")
                    .disabled(model.isSavingEdit)
                  }
                }
                .metadataChipStyle()
              }
            }
          }
          if editable {
            TagComposer(focus: $focusedField) { name in
              await model.addTag(name)
            }
            .disabled(model.isSavingEdit)
          }
        }
      }
    } else if multiCount != nil, editable {
      TagComposer(focus: $focusedField) { name in
        await model.addTagToSelection(name)
      }
      .disabled(model.isSavingEdit)
    } else {
      placeholder()
    }
  }

  /// Favourite and Finder's seven labels, over the whole
  /// selection, as one band.
  @ViewBuilder
  private var labelsValue: some View {
    if editable, let target = model.selectionTargetIfAny {
      let favorite = model.favoriteState(of: target) == true
      let favShape = RoundedRectangle(
        cornerRadius: DesignMetrics.labelBand.favRadius, style: .continuous)
      HStack(spacing: DesignMetrics.labelBand.spacing) {
        Button {
          Task { await model.toggleFavorite(target) }
        } label: {
          Label(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.fill" : "heart")
            .labelStyle(.iconOnly)
            .pinaxGlyph(DesignMetrics.labelBand.heart)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(favorite ? AnyShapeStyle(PinaxPalette.red) : AnyShapeStyle(.secondary))
            .frame(
              width: DesignMetrics.labelBand.favWidth,
              height: DesignMetrics.labelBand.favHeight)
            .background(
              favorite ? PinaxPalette.inspectorFavOnFill : PinaxPalette.grp,
              in: favShape)
            .contentShape(favShape)
        }
        .buttonStyle(.plain)
        .help(favorite ? "Unfavorite" : "Favorite")
        labelBand(for: target)
      }
      .disabled(model.isSavingEdit)
    } else {
      placeholder()
    }
  }

  /// The band for a selection: each label's state over it, and a click
  /// that toggles that label over it — the old dots' call.
  func labelBand(for target: GalleryModel.ContextMenuTarget) -> LabelBand {
    LabelBand(
      states: Dictionary(
        uniqueKeysWithValues: AssetLabel.allCases.map { ($0, model.labelState($0, of: target)) })
    ) { [model] label in
      Task { await model.toggleLabel(label, for: target) }
    }
  }

  // MARK: - 10. Projects

  /// A project's letter on its square ("astro" reads "A").
  static func projectLetter(_ name: String) -> String {
    name.first.map { String($0).uppercased() } ?? "—"
  }

  /// What one project's row says about the shown asset: its live
  /// references there, and whether it is a member. The two are separate: a
  /// project can reference an image it does not have as a member.
  struct ProjectRowFacts: Equatable {
    let live: Int
    let isMember: Bool

    static let referencedOnlyNote = "Referenced, not a member"

    /// The line under the name, only while the project references an asset
    /// that is not its member.
    var note: String? { !isMember && live > 0 ? Self.referencedOnlyNote : nil }
  }

  /// One selection only: a set of rows has neither figure.
  func projectRowFacts(_ slug: String) -> ProjectRowFacts {
    ProjectRowFacts(
      live: details?.projects.first { $0.slug == slug }?.liveUsageCount ?? 0,
      isMember: details?.memberSlugs.contains(slug) ?? false)
  }

  /// Membership and per-asset live counts share one card. The counts come
  /// only from `details.projects`; `model.projects` carries project-wide
  /// usage, which is exactly the bug `d27b939` fixed and must not return.
  private var projectsRows: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
      if model.projects.isEmpty {
        if let projects = details?.projects, !projects.isEmpty {
          ForEach(Array(projects.enumerated()), id: \.element.slug) { index, project in
            if index > 0 {
              InspectorCardDivider()
            }
            let facts = projectRowFacts(project.slug)
            projectRow(project.name, note: facts.note) {
              liveCount(facts.live)
              membershipMark(facts.isMember)
            }
            .inspectorCardRow()
          }
        } else {
          placeholder(details == nil ? "—" : "Not in any project")
            .inspectorCardRow()
        }
      } else {
        ForEach(Array(model.projects.enumerated()), id: \.element.slug) { index, project in
          if index > 0 {
            InspectorCardDivider()
          }
          let facts = projectRowFacts(project.slug)
          projectRow(project.name, note: multiCount == nil ? facts.note : nil) {
            if multiCount != nil {
              // Mixed membership reads "—"; per-asset live counts do not
              // add up across a selection, so none is shown.
              Text(model.selectionMembership(ofProject: project.slug) == nil ? "—" : "")
                .pinaxSecondary()
                .foregroundStyle(.tertiary)
            } else {
              liveCount(facts.live)
            }
            if editable, multiCount != nil {
              membershipSwitch(project.name, isOn: Binding(
                get: { switchIsOn(project.slug) },
                set: { member in
                  Task { await model.setProjectMembershipForSelection(member, slug: project.slug) }
                }
              ))
            } else if editable, details != nil {
              membershipSwitch(project.name, isOn: Binding(
                get: { switchIsOn(project.slug) },
                set: { member in
                  if !member, facts.live > 0 {
                    pendingUnlink = PendingUnlink(
                      slug: project.slug,
                      name: project.name,
                      liveCount: facts.live
                    )
                  } else {
                    Task { await model.setProjectMembership(member, slug: project.slug) }
                  }
                }
              ))
            } else {
              membershipMark(facts.isMember)
            }
          }
          .inspectorCardRow()
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func projectRow<Trailing: View>(
    _ name: String, note: String?, @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    HStack(spacing: DesignMetrics.inspectorProjects.spacing) {
      ColorSquare(
        size: .sidebar, color: SidebarIconTint.project.color,
        content: .letters(Self.projectLetter(name)))
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        Text(name)
          .pinaxRowTitle()
          .lineLimit(1)
        if let note {
          Text(note)
            .pinaxCaption()
            .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      trailing()
    }
  }

  /// What a project's switch shows: on when the asset — or every selected
  /// asset — is in the project; a mixed selection reads off.
  func switchIsOn(_ slug: String) -> Bool {
    if multiCount != nil { return model.selectionMembership(ofProject: slug) == true }
    return projectRowFacts(slug).isMember
  }

  private func membershipSwitch(_ name: String, isOn: Binding<Bool>) -> some View {
    Toggle(name, isOn: isOn)
      .labelsHidden()
      .toggleStyle(.switch)
      .controlSize(.small)
      .tint(PinaxPalette.accentFill)
      .disabled(model.isSavingEdit)
  }

  private func liveCount(_ count: Int) -> some View {
    HStack(spacing: DesignMetrics.inspectorProjects.liveSpacing) {
      Circle()
        .fill(count > 0 ? AnyShapeStyle(PinaxPalette.liveDot) : AnyShapeStyle(.tertiary))
        .frame(width: DesignMetrics.inspectorProjects.liveDot, height: DesignMetrics.inspectorProjects.liveDot)
      Text("\(count) live")
        .pinaxSecondary()
        .monospacedDigit()
    }
    .help("Live usage is a lower bound and never authorizes destructive action")
  }

  private func membershipMark(_ member: Bool) -> some View {
    Image(systemName: member ? "checkmark.circle.fill" : "circle")
      .imageScale(.small)
      .foregroundStyle(member ? AnyShapeStyle(PinaxPalette.accent) : AnyShapeStyle(.secondary))
  }

  // MARK: - 12. Identity

  /// Copies the selected asset's storage key to `pasteboard`.
  func copyKey() {
    guard let key = details?.item.asset.key else { return }
    PasteboardWriter.copy(key, to: pasteboard)
  }

  /// Copies the selected asset's SHA-256 digest to `pasteboard`.
  func copySHA256() {
    guard let sha = details?.item.asset.sha256 else { return }
    PasteboardWriter.copy(sha, to: pasteboard)
  }

  private var identityGroup: some View {
    let asset = details?.item.asset
    return band(.identity) {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.none) {
        identityRow(
          "Key",
          value: asset?.key,
          copyTitle: "Copy Key",
          copied: copiedFeedback == .key
        ) {
          copyKey()
          triggerCopyFeedback(.key)
        }
        .inspectorCardRow()
        InspectorCardDivider()
        identityRow(
          "SHA-256",
          value: asset?.sha256,
          copyTitle: "Copy SHA-256",
          copied: copiedFeedback == .sha
        ) {
          copySHA256()
          triggerCopyFeedback(.sha)
        }
        .inspectorCardRow()
      }
    }
    .background(
      Group {
        if let identityProbe {
          Color.clear.onAppear { identityProbe() }
        }
      }
    )
  }

  private func identityRow(
    _ title: String,
    value: String?,
    copyTitle: String,
    copied: Bool,
    onCopy: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: DesignMetrics.inspectorIdentity.headerSpacing) {
      HStack(spacing: DesignMetrics.spacing.s) {
        Text(title)
          .pinaxIdentityLabel()
        Spacer(minLength: 0)
        if value != nil {
          InspectorMiniCopyButton(title: copyTitle, copied: copied, action: onCopy)
        }
      }
      if let value {
        Text(value)
          .pinaxMono()
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        placeholder()
      }
    }
  }
}

/// Yellow fallback notice shown under Source & Link when the asset's link domain
/// failed its latest public link check.
struct InspectorLinkHealthNotice: View {
  @ObservedObject var linkHealth: PublicLinkHealthStore
  let details: CatalogAssetDetails
  let onOpenBackendSettings: () -> Void
  @State private var linkHovered = false

  struct Presentation: Equatable {
    let host: String
    let reasonLine: String
    let signedReadLine: String
    let backendSlug: String
  }

  static func presentation(
    for details: CatalogAssetDetails,
    in linkHealth: PublicLinkHealthStore
  ) -> Presentation? {
    let rawHost = DomainHost.host(details.item.url)
    guard !rawHost.isEmpty, URL(string: details.item.url)?.host() != nil else { return nil }
    let normalizedHost = rawHost.lowercased()

    let matchingEntry: PublicLinkHealthStore.DomainEntry?
    if let slugEntry = linkHealth.entry(forBackendSlug: details.item.backend.slug),
       DomainHost.host(slugEntry.host).lowercased() == normalizedHost {
      matchingEntry = slugEntry
    } else {
      matchingEntry = linkHealth.entry(forHost: normalizedHost)
    }

    // Disappears automatically as soon as any check for that domain passes.
    let anyPassingForHost = linkHealth.entriesBySlug.values.contains { entry in
      DomainHost.host(entry.host).lowercased() == normalizedHost
        && entry.state.result?.isReachable == true
    }
    if anyPassingForHost {
      return nil
    }

    guard let entry = matchingEntry,
          case let .checked(.unreachable(failure, _), _) = entry.state
    else {
      return nil
    }

    let signedReadLine: String
    if case let .failed(readFailure) = linkHealth.signedReadByAssetSHA[details.item.asset.sha256] {
      signedReadLine = readFailure.inspectorLine
    } else {
      signedReadLine = "Preview loaded with your access key."
    }

    let displayHost = entry.host.isEmpty ? rawHost : entry.host
    return Presentation(
      host: displayHost,
      reasonLine: "\(displayHost): \(failure.shortReason).",
      signedReadLine: signedReadLine,
      backendSlug: details.item.backend.slug
    )
  }

  var body: some View {
    if let presentation = Self.presentation(for: details, in: linkHealth) {
      let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 4) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 13))
            .symbolRenderingMode(.palette)
            .foregroundStyle(
              PinaxPalette.LinkHealth.warningGlyph, PinaxPalette.LinkHealth.warningIcon)
          Text("Public link doesn't open")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(PinaxPalette.LinkHealth.warningText)
        }
        Text(presentation.reasonLine)
          .font(.system(size: 11.5))
          .foregroundStyle(PinaxPalette.LinkHealth.warningText)
          .fixedSize(horizontal: false, vertical: true)
        Text(presentation.signedReadLine)
          .font(.system(size: 11.5))
          .foregroundStyle(PinaxPalette.LinkHealth.secondaryText)
          .fixedSize(horizontal: false, vertical: true)
        Button {
          onOpenBackendSettings()
        } label: {
          Text("Backend Settings…")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(PinaxPalette.LinkHealth.linkAccent)
            .underline(linkHovered)
        }
        .buttonStyle(.plain)
        .background {
          LinkHealthHoverBridge(cursor: .pointingHand) { linkHovered = $0 }
        }
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(PinaxPalette.LinkHealth.warningFill, in: shape)
      .overlay {
        shape.strokeBorder(PinaxPalette.LinkHealth.warningStroke, lineWidth: 1)
      }
      .padding(.top, 8)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("inspector-link-health-notice")
    }
  }
}

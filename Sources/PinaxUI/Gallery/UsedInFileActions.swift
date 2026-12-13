// lint-allow-file: grid-no-cell-hover one Used In row each, no asset cells
import AppKit
import SwiftUI

// What a referencing file's row can do: the square it wears, the context menu
// every Used In row shares, and the popover that shows the whole path.

/// A source file's square: the document glyph, or its `MD` / `MDX` / `HTML`
/// letters, on the grey every file square uses.
struct SourceFileSquare: View {
  let path: String
  var size: ColorSquare.Size = .sidebar

  var body: some View {
    ColorSquare(
      size: size, color: PinaxPalette.gray,
      content: UsageSourceBadge.letters(forPath: path).map { .letters($0) }
        ?? .symbol(UsageSourceBadge.symbol))
  }
}

enum UsedInFileAction {
  /// Puts each file's absolute path on the pasteboard, a line per file.
  static func copyPaths(_ rows: [UsedInRow]) {
    let paths = rows.compactMap(\.absolutePath)
    guard !paths.isEmpty else { return }
    PasteboardWriter.copy(paths.joined(separator: "\n"))
  }

  static func copyRelativePaths(_ rows: [UsedInRow]) {
    let paths = rows.compactMap(\.relativePath)
    guard !paths.isEmpty else { return }
    PasteboardWriter.copy(paths.joined(separator: "\n"))
  }

  static func open(_ rows: [UsedInRow]) {
    rows.compactMap(\.localFile.existingURL).forEach { NSWorkspace.shared.open($0) }
  }

  static func reveal(_ rows: [UsedInRow]) {
    let urls = rows.compactMap(\.localFile.existingURL)
    guard !urls.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(urls)
  }
}

/// The context menu of a referencing file: an optional jump into Usage ▸
/// Files, Show Full Path, the two Copy items, then Open File and Reveal in
/// Finder. Items that do not apply are disabled, never hidden, so the menu
/// keeps its shape. Several rows copy a path each; Show Full Path then has no
/// single path to show.
struct UsedInFileMenu: View {
  let rows: [UsedInRow]
  /// The jump's action; nil leaves the jump and its divider out.
  var jump: (() -> Void)?
  let showFullPath: () -> Void

  static let jumpTitle = "Show Images in Document"

  var body: some View {
    if let jump {
      Button(Self.jumpTitle, action: jump)
        .disabled(rows.count != 1 || rows[0].fileID == nil)
      Divider()
    }
    Button("Show Full Path", action: showFullPath)
      .disabled(!canShowFullPath)
    Divider()
    Button("Copy Path") { UsedInFileAction.copyPaths(rows) }
      .disabled(!rows.contains(where: \.hasPath))
    Button("Copy Relative Path") { UsedInFileAction.copyRelativePaths(rows) }
      .disabled(!rows.contains(where: \.hasPath))
    Divider()
    Button("Open File") { UsedInFileAction.open(rows) }
      .disabled(!rows.contains(where: \.canOpen))
    Button("Reveal in Finder") { UsedInFileAction.reveal(rows) }
      .disabled(!rows.contains(where: \.canOpen))
  }

  private var canShowFullPath: Bool {
    rows.count == 1 && rows[0].hasPath
  }
}

/// The whole path, selectable, with the line under it. It breaks only after
/// a `/`.
struct UsedInPathPopover: View {
  let row: UsedInRow

  static let width: CGFloat = 236
  static let padding: CGFloat = 12

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.xs) {
      SelectablePathText(path: row.absolutePath ?? row.path, width: Self.width - 2 * Self.padding)
      if let line = row.line {
        Text("Line \(line.formatted())")
          .pinaxSecondary()
      }
    }
    .padding(Self.padding)
    .frame(width: Self.width, alignment: .leading)
  }
}

/// A read-only, selectable path that wraps only at its slashes. The display
/// text carries zero-width breaks and non-breaking stand-ins for the spaces
/// and hyphens that would also allow a break; Copy puts the plain path back.
private struct SelectablePathText: NSViewRepresentable {
  let path: String
  let width: CGFloat

  static let font = NSFont.systemFont(ofSize: 11.5)

  func makeNSView(context: Context) -> PathTextView {
    let view = PathTextView()
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = false
    view.isVerticallyResizable = false
    view.isHorizontallyResizable = false
    return view
  }

  func updateNSView(_ view: PathTextView, context: Context) {
    view.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
    view.textStorage?.setAttributedString(
      NSAttributedString(
        string: PathTextView.display(path),
        attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor]))
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView view: PathTextView, context: Context
  ) -> CGSize? {
    guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
    container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
  }
}

final class PathTextView: NSTextView {
  private static let zeroWidthBreak = "\u{200B}"
  private static let nonBreakingHyphen = "\u{2011}"
  private static let nonBreakingSpace = "\u{00A0}"

  static func display(_ path: String) -> String {
    path
      .replacingOccurrences(of: "-", with: nonBreakingHyphen)
      .replacingOccurrences(of: " ", with: nonBreakingSpace)
      .replacingOccurrences(of: "/", with: "/" + zeroWidthBreak)
  }

  static func plain(_ shown: String) -> String {
    shown
      .replacingOccurrences(of: zeroWidthBreak, with: "")
      .replacingOccurrences(of: nonBreakingHyphen, with: "-")
      .replacingOccurrences(of: nonBreakingSpace, with: " ")
  }

  override func copy(_ sender: Any?) {
    let selected = (string as NSString).substring(with: selectedRange())
    guard !selected.isEmpty else { return }
    PasteboardWriter.copy(Self.plain(selected))
  }
}

/// The inspector's Used In row: the file's square, its name over
/// "project › directory", and the line in a capsule. A click shows the
/// images in that document; hovering swaps the capsule for Copy Path and Open
/// File, and the context menu has the rest.
struct UsedInReferenceRowView: View {
  let row: UsedInRow
  let showImagesInDocument: (UsedInRow) -> Void

  @State private var isHovering = false
  @State private var isCopied = false
  @State private var showsPath = false
  @State private var copyResetTask: Task<Void, Never>?

  var body: some View {
    HStack(spacing: DesignMetrics.inspectorUsedIn.spacing) {
      SourceFileSquare(path: row.path)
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
      trailing
    }
    .contentShape(Rectangle())
    .onTapGesture { showImagesInDocument(row) }
    .onHover { inside in
      isHovering = inside
      if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
    .onDisappear {
      if isHovering { NSCursor.pop() }
      copyResetTask?.cancel()
    }
    .contextMenu {
      UsedInFileMenu(rows: [row], jump: { showImagesInDocument(row) }, showFullPath: { showsPath = true })
    }
    .popover(isPresented: $showsPath, arrowEdge: .bottom) { UsedInPathPopover(row: row) }
    .help(row.tooltip(action: UsedInFileMenu.jumpTitle))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: UsedInFileMenu.jumpTitle) { showImagesInDocument(row) }
  }

  @ViewBuilder
  private var trailing: some View {
    if isHovering, row.hasPath {
      HStack(spacing: DesignMetrics.inspectorLink.iconButtonSpacing) {
        Button(action: copyPath) {
          Label("Copy Path", systemImage: isCopied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(InspectorActionIconButtonStyle(width: Self.buttonWidth))
        .help("Copy Path")
        Button {
          UsedInFileAction.open([row])
        } label: {
          Label("Open File", systemImage: "arrow.up.forward.square")
        }
        .buttonStyle(InspectorActionIconButtonStyle(width: Self.buttonWidth))
        .disabled(!row.canOpen)
        .help(row.canOpen ? "Open File" : "File not found")
      }
    } else if let line = row.line {
      UsageLineBadge(line: line)
    }
  }

  static let buttonWidth: CGFloat = 24

  private func copyPath() {
    UsedInFileAction.copyPaths([row])
    isCopied = true
    copyResetTask?.cancel()
    copyResetTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled else { return }
      isCopied = false
    }
  }
}

/// The file menu and its Show Full Path popover on a view, for the rows that
/// only gain a context menu.
private struct UsedInFileContext: ViewModifier {
  let row: UsedInRow
  @State private var showsPath = false

  func body(content: Content) -> some View {
    content
      .contextMenu { UsedInFileMenu(rows: [row], showFullPath: { showsPath = true }) }
      .popover(isPresented: $showsPath, arrowEdge: .bottom) { UsedInPathPopover(row: row) }
  }
}

extension View {
  func usedInFileContext(_ row: UsedInRow) -> some View {
    modifier(UsedInFileContext(row: row))
  }
}

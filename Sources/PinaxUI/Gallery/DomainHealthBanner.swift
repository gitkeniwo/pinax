import AppKit
import CatalogCore
import SwiftUI

/// Center-column banner shown when one or more backends' public domains are
/// failing while thumbnails fall back to signed reads.
struct DomainHealthBanner: View {
  @ObservedObject var linkHealth: PublicLinkHealthStore
  let onOpenBackendSettings: (String) -> Void
  @State private var dismissHovered = false

  struct BannerCopy: Equatable {
    let emphasizedPrefix: String
    let bodySuffix: String
    var fullSentence: String { emphasizedPrefix + bodySuffix }
  }

  static func bannerCopy(for entries: [PublicLinkHealthStore.DomainEntry]) -> BannerCopy? {
    guard !entries.isEmpty else { return nil }
    if entries.count == 1 {
      return BannerCopy(
        emphasizedPrefix: entries[0].host,
        bodySuffix: " isn't opening. Thumbnails are loading with your access key."
      )
    }
    let shownHosts = entries.prefix(2).map(\.host).joined(separator: ", ")
    let domainList =
      entries.count > 2
      ? "\(shownHosts) and \(entries.count - 2) more"
      : shownHosts
    return BannerCopy(
      emphasizedPrefix: "\(entries.count) domains",
      bodySuffix: " aren't opening: \(domainList). Thumbnails are loading with your access key."
    )
  }

  static func menuItemTitle(for entry: PublicLinkHealthStore.DomainEntry) -> String {
    "\(entry.backendSlug) — \(entry.host)"
  }

  var body: some View {
    let entries = linkHealth.activeBannerEntries
    if let copy = Self.bannerCopy(for: entries) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 14))
          .symbolRenderingMode(.palette)
          .foregroundStyle(
            PinaxPalette.LinkHealth.warningGlyph, PinaxPalette.LinkHealth.warningIcon)
        (Text(copy.emphasizedPrefix)
          .fontWeight(.semibold)
          .foregroundColor(PinaxPalette.LinkHealth.warningText)
          + Text(copy.bodySuffix)
          .foregroundColor(PinaxPalette.LinkHealth.bannerBodyText))
          .font(.system(size: 12.5))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .help(copy.fullSentence)
        trailingAction(entries: entries)
        dismissButton(entries: entries)
      }
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .frame(minHeight: 34, maxHeight: 34)
      .frame(maxWidth: .infinity)
      .background(PinaxPalette.LinkHealth.warningFill)
      .overlay(alignment: .bottom) {
        Rectangle()
          .fill(PinaxPalette.LinkHealth.warningStroke)
          .frame(height: 1)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("domain-health-banner")
    }
  }

  @ViewBuilder
  private func trailingAction(entries: [PublicLinkHealthStore.DomainEntry]) -> some View {
    if entries.count == 1, let entry = entries.first {
      Button("Backend Settings…") {
        onOpenBackendSettings(entry.backendSlug)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .fixedSize()
    } else {
      Menu("Backend Settings") {
        ForEach(entries) { entry in
          Button(Self.menuItemTitle(for: entry)) {
            onOpenBackendSettings(entry.backendSlug)
          }
        }
      }
      .controlSize(.small)
      .fixedSize()
    }
  }

  private func dismissButton(entries: [PublicLinkHealthStore.DomainEntry]) -> some View {
    Button {
      linkHealth.dismissBanner(hosts: entries.map(\.host))
    } label: {
      Image(systemName: "xmark")
        .font(.system(size: 8, weight: .semibold))
        .foregroundStyle(PinaxPalette.LinkHealth.secondaryText)
        .frame(width: 16, height: 16)
        .background {
          if dismissHovered {
            Circle().fill(PinaxPalette.count)
          }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .background {
      LinkHealthHoverBridge(cursor: .pointingHand) { dismissHovered = $0 }
    }
    .accessibilityLabel("Dismiss")
    .help("Dismiss")
  }
}

/// Non-hit-testing AppKit tracking bridge providing cursor rects and hover state
/// without introducing SwiftUI per-cell hover modifiers in gallery sources.
struct LinkHealthHoverBridge: NSViewRepresentable {
  let cursor: NSCursor?
  let onHoverChanged: (Bool) -> Void

  func makeNSView(context: Context) -> BridgeNSView {
    let view = BridgeNSView()
    view.cursor = cursor
    view.onHoverChanged = onHoverChanged
    return view
  }

  func updateNSView(_ nsView: BridgeNSView, context: Context) {
    nsView.cursor = cursor
    nsView.onHoverChanged = onHoverChanged
    nsView.refreshTrackingRect()
  }

  final class BridgeNSView: NSView {
    var cursor: NSCursor?
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingTag: NSView.TrackingRectTag?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
      super.resetCursorRects()
      if let cursor {
        addCursorRect(bounds, cursor: cursor)
      }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil, let trackingTag {
        removeTrackingRect(trackingTag)
        self.trackingTag = nil
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      refreshTrackingRect()
    }

    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      refreshTrackingRect()
    }

    override func mouseEntered(with event: NSEvent) {
      onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
      onHoverChanged?(false)
    }

    func refreshTrackingRect() {
      if let trackingTag {
        removeTrackingRect(trackingTag)
        self.trackingTag = nil
      }
      guard let window, !bounds.isEmpty else { return }
      let mouseInWindow = window.mouseLocationOutsideOfEventStream
      let localPoint = convert(mouseInWindow, from: nil)
      trackingTag = addTrackingRect(
        bounds, owner: self, userData: nil, assumeInside: bounds.contains(localPoint))
      window.invalidateCursorRects(for: self)
    }
  }
}

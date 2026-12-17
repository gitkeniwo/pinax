import AppKit
import CatalogCore
import Foundation
@testable import PinaxUI
import SwiftUI
import Testing

/// Palette resolution, format and domain colours, the sidebar's row sizes,
/// and the title's project symbol.
@MainActor
@Suite struct StyleTokenTests {
  typealias Token = PinaxPalette.Token

  /// The dynamic colour resolves to the right group in each appearance.
  @Test("The dynamic colour follows the drawing appearance")
  func dynamicColourFollowsAppearance() throws {
    for token in Token.allCases {
      for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
        let appearance = try #require(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
          resolved = PinaxPalette.nsColor(token).usingColorSpace(.sRGB)
        }
        let color = try #require(resolved)
        let value = PinaxPalette.value(token, dark: dark)
        #expect(Int((color.redComponent * 255).rounded()) == value.r, "\(token) \(name)")
        #expect(Int((color.greenComponent * 255).rounded()) == value.g, "\(token) \(name)")
        #expect(Int((color.blueComponent * 255).rounded()) == value.b, "\(token) \(name)")
        #expect(abs(Double(color.alphaComponent) - value.alpha) < 0.001, "\(token) \(name)")
      }
    }
  }

  @Test("Format colour ignores case and falls back to gray; badges are upper-case")
  func formatColours() {
    #expect(PinaxPalette.formatToken(mime: "IMAGE/JPEG") == PinaxPalette.formatToken(mime: "image/jpeg"))
    #expect(PinaxPalette.formatToken(mime: "image/heic") == .gray)
    #expect(PinaxPalette.formatToken(mime: "") == .gray)
    #expect(PinaxPalette.formatBadge(mime: "image/jpeg") == "JPG")
    #expect(PinaxPalette.formatBadge(mime: "image/svg+xml") == "SVG")
  }

  /// Pinned values: a hash seeded per process (`hashValue`) would move
  /// them between runs; FNV-1a does not.
  @Test("A domain's colour is stable: same domain, same hue, fixed values")
  func domainColoursAreStable() {
    let fixtures: [(String, Token)] = [
      ("img.example.com", Self.pinned["img.example.com"]!),
      ("github.com", Self.pinned["github.com"]!),
      ("cdn.jsdelivr.net", Self.pinned["cdn.jsdelivr.net"]!),
      ("upload.wikimedia.org", Self.pinned["upload.wikimedia.org"]!),
    ]
    for (domain, token) in fixtures {
      #expect(PinaxPalette.domainToken(domain) == token, "\(domain)")
      #expect(PinaxPalette.domainToken(domain.uppercased()) == token, "\(domain) in capitals")
      #expect(PinaxPalette.domainTokens.contains(token))
    }
    #expect(PinaxPalette.stableHash("") == 0xcbf2_9ce4_8422_2325)
    #expect(PinaxPalette.stableHash("a") == 0xaf63_dc4c_8601_ec8c)
    #expect(Set(fixtures.map(\.1)).count > 1, "the fixtures do not all land on one hue")
  }

  static let pinned: [String: Token] = [
    // Cross-checked with an independent FNV-1a in Python.
    "img.example.com": .green,
    "github.com": .yellow,
    "cdn.jsdelivr.net": .purple,
    "upload.wikimedia.org": .blue,
  ]

  @Test("Finder's seven labels take their gruvbox namesakes")
  func labelColours() {
    let expected: [AssetLabel: Token] = [
      .red: .red, .orange: .orange, .yellow: .yellow, .green: .green,
      .blue: .blue, .purple: .purple, .gray: .gray,
    ]
    for label in AssetLabel.allCases {
      #expect(label.token == expected[label], "\(label)")
    }
  }

  @Test("Catalog folders are tinted as Catalog, their rows' squares 18; other rows 20")
  func catalogRowsUseTheFolderSquare() {
    let sections = SidebarModel.sections(
      navigator: .library, projects: [], tags: [], months: [],
      folderChildren: [.r2(nil): [(segment: "blog", assetCount: 3, hasSubPrefixes: false)]], catalogRoots: [FixtureBackend.root])
    let folder = try! #require(sections.first { $0.id == "catalog" }?.entries.first?.children.first)
    #expect(folder.iconTint == .catalog)
    #expect(SidebarEntrySquare.size(for: folder.iconTint).side == 18)
    let all = try! #require(sections.first?.entries.first)
    #expect(SidebarEntrySquare.size(for: all.iconTint).side == 20)
  }

  @Test("A sidebar row's content and list inset add up to its height")
  func sidebarRowAddsUp() {
    #expect(DesignMetrics.sidebarRow.contentHeight + DesignMetrics.sidebarRow.listVerticalInset
      == DesignMetrics.sidebarRow.height)
  }

  @Test("A section band's chevron: down open, right closed")
  func bandChevron() {
    #expect(SectionBand.chevron(expanded: true) == "chevron.down")
    #expect(SectionBand.chevron(expanded: false) == "chevron.right")
  }

  /// The title's project line shows the stack for All Projects and a
  /// folder for one project — read from the view the toolbar mounts, with
  /// the model's own current project.
  @Test("The title's project symbol switches between All Projects and one project")
  func projectSymbolFollowsTheCurrentProject() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      editor: EditableCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: directory.appendingPathComponent("thumbnails", isDirectory: true),
        fetcher: { _ in throw URLError(.unsupportedURL) }))
    func symbols() -> [String] {
      let title = WindowTitle.compose(
        selection: .all, projects: [], currentProjectSlug: model.currentProjectSlug)
      return allViews(in: ProjectTitleItem(model: model, title: title).body, typePrefix: "Image")
        .map { image in
          // The symbol's name sits in the image's provider box.
          var text = ""
          dump(image, to: &text)
          return text
        }
    }
    model.currentProjectSlug = nil
    #expect(symbols().contains { $0.contains("rectangle.stack.fill") }, "\(symbols())")
    #expect(!symbols().contains { $0.contains("\"folder.fill\"") })
    model.currentProjectSlug = "blog"
    #expect(symbols().contains { $0.contains("\"folder.fill\"") }, "\(symbols())")
    #expect(!symbols().contains { $0.contains("rectangle.stack.fill") })
    for name in ["rectangle.stack.fill", "folder.fill", "chevron.down", "chevron.right"] {
      #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
    }
  }
}

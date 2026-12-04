import AppKit
import CatalogCore
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import PinaxUI

/// The find strip's match controls are real query inputs, not chrome —
/// every control the strip draws must change what `AssetQuery` asks for
/// (a disabled or inert control copied for looks is a false guarantee). These
/// assert the wiring end to end through the same `reload()` the view layer
/// triggers; the SQL-level differences are asserted separately in
/// `AssetQueryTests`.
@MainActor
@Suite struct FindStripTests {
  private func makeModel(
    _ database: DatabasePool
  ) -> GalleryModel {
    GalleryModel(
      catalog: ReadOnlyCatalog(database: database),
      thumbnails: ThumbnailCache(
        cacheDirectory: FileManager.default.temporaryDirectory
          .appendingPathComponent("pinaxui-strip-\(UUID().uuidString)"),
        fetcher: { _ in throw URLError(.unsupportedURL) }
      )
    )
  }

  private func makeLoadedModel() async throws -> (GalleryModel, URL) {
    let (database, directory) = try makeUITestDatabase()
    try seedAsset(
      database, index: 0, uploadedAt: "2026-08-01T00:00:00Z",
      origFilename: "Screen-Shot.png", meta: #"{"imported_from":"picgo"}"#)
    try seedAsset(
      database, index: 1, uploadedAt: "2026-08-02T00:00:00Z",
      origFilename: "screenshot.png", meta: "{}")
    try seedAsset(
      database, index: 2, uploadedAt: "2026-08-03T00:00:00Z",
      origFilename: "notes.txt", meta: "{}")
    let model = makeModel(database)
    await model.loadInitialData()
    await model.refreshSourceCounts()
    return (model, directory)
  }

  @Test("makeQuery carries the strip's match controls with the search text")
  func queryCarriesMatchControls() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)

    var query = model.makeQuery()
    #expect(query.search == nil)
    #expect(query.searchMatch == .contains)
    #expect(query.searchCaseSensitive == false)

    model.searchText = "shot"
    model.searchMatch = .begins
    model.searchCaseSensitive = true
    query = model.makeQuery()
    #expect(query.search == "shot")
    #expect(query.searchMatch == .begins)
    #expect(query.searchCaseSensitive == true)
  }

  @Test("Case sensitivity and match mode change the loaded result set")
  func matchControlsChangeResults() async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    try seedAsset(database, index: 0, uploadedAt: "2026-08-01T00:00:00Z", origFilename: "Screen-Shot.png")
    try seedAsset(database, index: 1, uploadedAt: "2026-08-02T00:00:00Z", origFilename: "screenshot.png")
    try seedAsset(database, index: 2, uploadedAt: "2026-08-03T00:00:00Z", origFilename: "notes.txt")
    let model = makeModel(database)

    model.searchText = "shot"
    await model.reload()
    #expect(model.rows.count == 2, "folded contains matches both PNG rows")

    model.searchCaseSensitive = true
    await model.reload()
    #expect(
      model.rows.count == 1,
      "case-sensitive contains drops the mixed-case row; got \(model.rows.map { $0.item.asset.originalFilename ?? "?" })")

    model.searchCaseSensitive = false
    model.searchMatch = .matches
    await model.reload()
    #expect(model.rows.isEmpty, "whole-value match on 'shot' matches neither row")

    model.searchMatch = .contains
    model.searchText = ""
    await model.reload()
    #expect(model.rows.count == 3, "clearing the text restores every row")
  }

  /// Search and time are independent predicates.
  @Test("clearTimeFilter resets time without clearing search text")
  func clearTimeFilterKeepsSearchText() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)
    model.timeFilter = .last30Days
    model.searchText = "keep me"

    model.clearTimeFilter()

    #expect(model.timeFilter == .all)
    #expect(model.searchText == "keep me")
  }

  // MARK: - Redesigned labels and active state

  @Test("Updated labels for In, Match, and Source capsules and menus")
  func updatedLabelsAndBadges() async throws {
    let (model, directory) = try await makeLoadedModel()
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(FindStrip.scopeLabel(.all) == "All fields")
    #expect(FindStrip.scopeLabel(.filename) == "Filename")
    #expect(FindStrip.scopeLabel(.key) == "Key")
    #expect(FindStrip.scopeLabel(.note) == "Note")

    #expect(FindStrip.matchLabel(.contains) == "Contains")
    #expect(FindStrip.matchLabel(.begins) == "Begins with")
    #expect(FindStrip.matchLabel(.ends) == "Ends with")
    #expect(FindStrip.matchLabel(.matches) == "Matches pattern")

    #expect(FindStrip.sourceLabel(nil) == "All")
    #expect(FindStrip.sourceLabel(.pinax) == "Uploaded by Pinax")
    #expect(FindStrip.sourceLabel(.picgo) == "PicGo")
    #expect(FindStrip.sourceLabel(.bucket) == "Bucket")
    #expect(FindStrip.sourceLabel(.migrated) == "Migrated")
    #expect(FindStrip.sourceLabel(.otherImport) == "Other Imports")

    let defaultStrip = FindStrip(model: model)
    let defaultScopeTexts = collectViews(defaultStrip.scopeMenuLabel, as: Text.self).map { "\($0)" }
    let defaultMatchTexts = collectViews(defaultStrip.matchMenuLabel, as: Text.self).map { "\($0)" }
    let defaultSourceTexts = collectViews(defaultStrip.sourceMenuLabel, as: Text.self).map { "\($0)" }
    let defaultCompactTexts = collectViews(defaultStrip.compactFiltersLabel, as: Text.self).map { "\($0)" }

    #expect(defaultScopeTexts.description.contains("In"))
    #expect(defaultScopeTexts.description.contains("All fields"))
    #expect(defaultMatchTexts.description.contains("Match"))
    #expect(defaultMatchTexts.description.contains("Contains"))
    #expect(!defaultMatchTexts.description.contains("\"Aa\""))
    #expect(defaultSourceTexts.description.contains("Source"))
    #expect(defaultSourceTexts.description.contains("All"))
    #expect(defaultCompactTexts.description.contains("Filters"))
    #expect(!defaultCompactTexts.description.contains("\"0\""))

    // Verify menu item hints and Done button exist in the strip.
    let scopeMenuBody = "\(defaultStrip.scopeMenuItems(includeAllFieldsHint: true))"
    #expect(scopeMenuBody.contains("All fields"))
    #expect(scopeMenuBody.contains("filename, key, note"))
    let matchMenuBody = "\(defaultStrip.matchModeMenuItems()) \(defaultStrip.matchCaseToggle())"
    #expect(matchMenuBody.contains("Matches pattern"))
    #expect(matchMenuBody.contains("regex"))
    #expect(matchMenuBody.contains("Match case"))
    #expect(matchMenuBody.contains("Aa"))
    #expect(buttonAction(in: defaultStrip.stripRow(width: 760), label: { "\($0)".contains("Done") }) != nil)

    // Enabling Match case adds the Aa badge inside the Match capsule; Matches pattern updates value.
    model.searchMatch = .matches
    model.searchCaseSensitive = true
    model.sourceFilter = .picgo
    let activeStrip = FindStrip(model: model)
    let activeMatchTexts = collectViews(activeStrip.matchMenuLabel, as: Text.self).map { "\($0)" }
    let activeCompactTexts = collectViews(activeStrip.compactFiltersLabel, as: Text.self).map { "\($0)" }
    #expect(activeMatchTexts.description.contains("Matches pattern"))
    #expect(activeMatchTexts.description.contains("Aa"))
    #expect(activeCompactTexts.description.contains("Filters"))
    #expect(activeCompactTexts.description.contains("2"))
  }

  @Test("Active filter count and default/non-default detection")
  func activeFilterCountAndReset() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)

    #expect(!model.isSearchScopeFiltered)
    #expect(!model.isSearchMatchFiltered)
    #expect(!model.isSourceFiltered)
    #expect(model.activeFilterCount == 0)
    #expect(!model.hasActiveFilters)

    // In capsule non-default
    model.searchScope = .filename
    #expect(model.isSearchScopeFiltered)
    #expect(model.activeFilterCount == 1)

    // Match mode non-default
    model.searchMatch = .begins
    #expect(model.isSearchMatchFiltered)
    #expect(model.activeFilterCount == 2)

    // Adding Match case keeps Match as one active capsule filter (still 2)
    model.searchCaseSensitive = true
    #expect(model.isSearchMatchFiltered)
    #expect(model.activeFilterCount == 2)

    // Resetting Match mode back to Contains while Match case stays on keeps Match active
    model.searchMatch = .contains
    #expect(model.isSearchMatchFiltered)
    #expect(model.activeFilterCount == 2)

    // Source non-default brings count to 3
    model.sourceFilter = .picgo
    #expect(model.isSourceFiltered)
    #expect(model.activeFilterCount == 3)
    #expect(model.hasActiveFilters)

    // Reset Filters restores defaults for the three capsules while preserving search text
    model.searchText = "keep-text"
    model.resetFilters()
    #expect(!model.isSearchScopeFiltered)
    #expect(!model.isSearchMatchFiltered)
    #expect(!model.isSourceFiltered)
    #expect(model.activeFilterCount == 0)
    #expect(!model.hasActiveFilters)
    #expect(model.searchScope == .all)
    #expect(model.searchMatch == .contains)
    #expect(!model.searchCaseSensitive)
    #expect(model.sourceFilter == nil)
    #expect(model.searchText == "keep-text")
  }

  // MARK: - Exit and toggle behavior

  @Test("Done button collapses the bar and clears text while preserving capsule choices")
  func doneButtonDismissesAndPreservesFilters() async throws {
    let (model, directory) = try await makeLoadedModel()
    defer { try? FileManager.default.removeItem(at: directory) }

    model.focusSearch()
    model.searchText = "Screen"
    model.searchScope = .filename
    model.searchMatch = .begins
    model.searchCaseSensitive = true
    model.sourceFilter = .picgo
    await model.reload()
    #expect(model.rows.count == 1)
    #expect(GalleryView(model: model).showsFilterBar)

    let strip = FindStrip(model: model)
    let pressDone = try #require(
      buttonAction(in: strip.stripRow(width: 760), label: { "\($0)".contains("Done") }))
    pressDone()

    #expect(!model.isSearchPresented)
    #expect(!GalleryView(model: model).showsFilterBar)
    #expect(model.searchText == "")
    #expect(model.searchScope == .filename)
    #expect(model.searchMatch == .begins)
    #expect(model.searchCaseSensitive)
    #expect(model.sourceFilter == .picgo)

    // Source filter continues filtering the grid after the bar collapses.
    await model.reload()
    #expect(model.makeQuery().sources == [.picgo])
    #expect(model.rows.count == 1)
  }

  @Test("⌘F command toggles the filter bar and clears text without dropping filters")
  func commandFTogglesSearchBar() async throws {
    let (model, directory) = try await makeLoadedModel()
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(PinaxCommands.searchCommandTitle(isOpen: false) == "Focus Search")
    #expect(PinaxCommands.searchCommandTitle(isOpen: true) == "Hide Search")
    #expect(!model.isSearchPresented)

    // First ⌘F opens the bar.
    model.toggleSearch()
    #expect(model.isSearchPresented)
    #expect(GalleryView(model: model).showsFilterBar)

    model.searchText = "notes"
    model.searchScope = .key
    model.searchMatch = .ends
    model.searchCaseSensitive = true
    model.sourceFilter = .bucket

    // Second ⌘F collapses it with the same effect as Done.
    model.toggleSearch()
    #expect(!model.isSearchPresented)
    #expect(!GalleryView(model: model).showsFilterBar)
    #expect(model.searchText == "")
    #expect(model.searchScope == .key)
    #expect(model.searchMatch == .ends)
    #expect(model.searchCaseSensitive)
    #expect(model.sourceFilter == .bucket)

    // Reopening via ⌘F restores the preserved capsule choices.
    model.toggleSearch()
    #expect(model.isSearchPresented)
    #expect(model.searchScope == .key)
    #expect(model.searchMatch == .ends)
    #expect(model.searchCaseSensitive)
    #expect(model.sourceFilter == .bucket)
  }

  @Test("Two-step Escape clears non-empty text first, then collapses on empty text")
  func escapeTwoStepBehavior() throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(database)

    model.focusSearch()
    model.searchText = "90"
    model.searchScope = .note
    model.searchMatch = .matches
    model.searchCaseSensitive = true
    model.sourceFilter = .migrated

    // Step 1: non-empty search text is cleared; bar stays open and filters stay intact.
    model.handleSearchEscape()
    #expect(model.searchText == "")
    #expect(model.isSearchPresented)
    #expect(GalleryView(model: model).showsFilterBar)
    #expect(model.searchScope == .note)
    #expect(model.searchMatch == .matches)
    #expect(model.searchCaseSensitive)
    #expect(model.sourceFilter == .migrated)

    // Step 2: empty search text collapses the bar while preserving capsule choices.
    model.handleSearchEscape()
    #expect(!model.isSearchPresented)
    #expect(!GalleryView(model: model).showsFilterBar)
    #expect(model.searchScope == .note)
    #expect(model.searchMatch == .matches)
    #expect(model.searchCaseSensitive)
    #expect(model.sourceFilter == .migrated)
  }

  // MARK: - Narrow collapse threshold and zero overflow

  @Test("shouldCollapseToCompact respects search field minimum width of 150 pt")
  func narrowCollapseThreshold() {
    let spacing: CGFloat = 6
    let searchMin: CGFloat = 150
    let wideWidth: CGFloat = 280
    let doneWidth: CGFloat = 46
    let exactThreshold = searchMin + wideWidth + doneWidth + spacing * 2

    #expect(
      !FindStrip.shouldCollapseToCompact(
        availableWidth: exactThreshold,
        wideFiltersWidth: wideWidth,
        doneWidth: doneWidth,
        spacing: spacing,
        searchMinWidth: searchMin))
    #expect(
      FindStrip.shouldCollapseToCompact(
        availableWidth: exactThreshold - 1,
        wideFiltersWidth: wideWidth,
        doneWidth: doneWidth,
        spacing: spacing,
        searchMinWidth: searchMin))

    // Longer filter labels raise the width needed to stay in wide layout.
    #expect(
      FindStrip.shouldCollapseToCompact(
        availableWidth: exactThreshold,
        wideFiltersWidth: wideWidth + 60,
        doneWidth: doneWidth,
        spacing: spacing,
        searchMinWidth: searchMin))
  }

  nonisolated private func pumpRunLoop(until date: Date) {
    RunLoop.main.run(until: date)
  }

  private func spin(_ seconds: TimeInterval) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      pumpRunLoop(until: Date().addingTimeInterval(0.02))
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  @Test("Hosted FindStrip collapses to Filters at narrow widths with zero horizontal overflow")
  func hostedNarrowCollapseAndZeroOverflow() async throws {
    let (model, directory) = try await makeLoadedModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    model.isSearchPresented = true
    model.searchScope = .filename
    model.searchMatch = .begins
    model.searchCaseSensitive = true
    model.sourceFilter = .picgo

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: ChromeMetrics.stripHeight),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer {
      window.orderOut(nil)
    }

    for width in [CGFloat(760), 420, GalleryWidthBudget.detailMin, 250] {
      let host = NSHostingView(rootView: FindStrip(model: model).frame(width: width))
      window.setContentSize(NSSize(width: width, height: ChromeMetrics.stripHeight))
      host.frame = NSRect(x: 0, y: 0, width: width, height: ChromeMetrics.stripHeight)
      window.contentView = host
      window.layoutIfNeeded()
      await spin(0.05)

      // Every visible hosted view frame stays within the strip's horizontal bounds.
      var stack: [NSView] = [host]
      var textFieldRect: NSRect?
      while let view = stack.popLast() {
        if view.isHiddenOrHasHiddenAncestor { continue }
        stack.append(contentsOf: view.subviews)
        if view is NSTextField {
          textFieldRect = view.convert(view.bounds, to: host)
        }
        if view !== host, view.bounds.width > 0 {
          let rect = view.convert(view.bounds, to: host)
          #expect(rect.minX >= -0.5, "width \(width): view \(type(of: view)) minX=\(rect.minX)")
          #expect(rect.maxX <= width + 0.5, "width \(width): view \(type(of: view)) maxX=\(rect.maxX)")
        }
      }
      let field = try #require(textFieldRect, "width \(width) must host a text field")
      #expect(field.width > 0)
      if width >= 760 {
        #expect(field.width >= DesignMetrics.filterBar.searchMinWidth)
      }

      // Rendered bitmap height matches ChromeMetrics.stripHeight at every width.
      let renderer = ImageRenderer(content: FindStrip(model: model).frame(width: width))
      renderer.proposedSize = ProposedViewSize(width: width, height: nil)
      #expect(renderer.cgImage?.height == Int(ChromeMetrics.stripHeight), "width \(width)")
    }

    // Layout state switches between wide capsules and compact Filters + Reset Filters.
    let strip = FindStrip(model: model)
    #expect(!strip.isCompact(forStripWidth: 760))
    #expect(strip.isCompact(forStripWidth: 420))
    #expect(strip.isCompact(forStripWidth: GalleryWidthBudget.detailMin))

    let wideTexts = collectViews(strip.stripRow(width: 760), as: Text.self).map { "\($0)" }
    #expect(wideTexts.contains { $0.contains(": \"In\"") })
    #expect(wideTexts.contains { $0.contains(": \"Match\"") })
    #expect(wideTexts.contains { $0.contains(": \"Source\"") })
    #expect(!wideTexts.contains { $0.contains(": \"Filters\"") })
    #expect(!wideTexts.contains { $0.contains(": \"Reset Filters\"") })

    let narrowTexts = collectViews(strip.stripRow(width: 338), as: Text.self).map { "\($0)" }
    #expect(narrowTexts.contains { $0.contains(": \"Filters\"") })
    #expect(narrowTexts.contains { $0.contains(": \"Reset Filters\"") })

    let compactMenu = strip.compactFiltersMenuContent
    #expect("\(compactMenu)".contains("\"In\""))
    #expect("\(compactMenu)".contains("\"Match\""))
    #expect("\(compactMenu)".contains("\"Source\""))
    let resetAction = try #require(
      buttonAction(in: strip.resetFiltersButton, label: { "\($0)".contains("Reset Filters") }))
    resetAction()
    #expect(!model.hasActiveFilters)
    #expect(model.activeFilterCount == 0)
  }
}

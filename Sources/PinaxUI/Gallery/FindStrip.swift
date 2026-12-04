import AppKit
import CatalogCore
import SwiftUI

/// The in-content find strip: Safari/Xcode's ⌘F bar idiom — a search field,
/// labeled filter capsules (`In`, `Match`, `Source`), and a `Done` button.
/// Extracted from `GalleryView` so its height invariance and responsive layout
/// are assertable by hosting this view alone.
///
/// There are deliberately no previous / next-result buttons. Pinax removes
/// nonmatching assets instead of highlighting matches in place, so every
/// visible asset is already a match and there is no distinct "next match" to
/// navigate to.
///
/// In wide layouts the three filter capsules keep content-hugging widths and
/// sit beside the expanding search field and `Done`. When the strip cannot fit
/// the search field at its minimum width (`150 pt`) plus all three capsules
/// and `Done`, it collapses the three capsules into a single `Filters` menu
/// button so the search field shrinks cleanly without overflow.
struct FindStrip: View {
  @ObservedObject var model: GalleryModel
  @FocusState private var fieldFocused: Bool

  var body: some View {
    GeometryReader { proxy in
      stripRow(width: proxy.size.width)
    }
    .controlSize(.small)
    .frame(height: ChromeMetrics.stripHeight)
    .frame(maxWidth: .infinity)
    .clipped()
    .background(.bar)
    .overlay(alignment: .bottom) { Divider() }
    // ⌘F presents the strip; the task fires on every change of that flag,
    // including the strip's own appearance, and focuses the field.
    .task(id: model.isSearchPresented) {
      if model.isSearchPresented {
        fieldFocused = true
      }
    }
    // Escape must win against the field editor's own cancelOperation —
    // `onKeyPress` measurably never fires for it — so the strip installs a
    // local key monitor, scoped to the filter field's focus state.
    .background(
      EscapeMonitor(focus: $fieldFocused) {
        model.handleSearchEscape()
      }
    )
  }

  func isCompact(forStripWidth width: CGFloat) -> Bool {
    Self.shouldCollapseToCompact(
      availableWidth: max(0, width - ChromeMetrics.horizontalPadding * 2),
      wideFiltersWidth: wideFiltersWidth,
      doneWidth: Self.doneButtonWidth,
      noteWidth: appliesHere ? 0 : Self.notUsedHereWidth
    )
  }

  func stripRow(width: CGFloat) -> some View {
    let isCompact = isCompact(forStripWidth: width)

    return HStack(spacing: DesignMetrics.filterBar.spacing) {
      fieldGroup
      if isCompact {
        compactFiltersButton
      } else {
        wideFiltersGroup
      }
      if !appliesHere {
        Text(Self.notUsedHereTitle)
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .fixedSize()
      }
      doneButton
    }
    .padding(.horizontal, ChromeMetrics.horizontalPadding)
    .frame(width: width, height: ChromeMetrics.stripHeight)
  }

  // MARK: - Controls

  /// Field group: magnifier + text field + clear button in one capsule.
  private var fieldGroup: some View {
    HStack(spacing: DesignMetrics.filterBar.searchInnerSpacing) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
      TextField(
        "Filter", text: searchTextBinding,
        prompt: Text("Search filename, key, note")
      )
      .textFieldStyle(.plain)
      .focused($fieldFocused)
      .frame(minWidth: 0, maxWidth: .infinity)
      if !model.searchText.isEmpty {
        Button {
          model.searchText = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Clear the filter text")
      }
    }
    .padding(.leading, DesignMetrics.filterBar.searchLeadingPadding)
    .padding(.trailing, DesignMetrics.filterBar.searchTrailingPadding)
    .frame(height: DesignMetrics.filterBar.controlHeight)
    .background(
      PinaxPalette.FilterBar.capsuleGround,
      in: RoundedRectangle(cornerRadius: DesignMetrics.filterBar.cornerRadius, style: .continuous)
    )
    .clipped()
    .help(
      appliesHere
        ? "Filters the current view. Scopes select which columns match."
        : "The filter applies to asset views; this report does not use it.")
  }

  /// Three labeled capsules (`In`, `Match`, `Source`) at content-hugging width.
  private var wideFiltersGroup: some View {
    HStack(spacing: DesignMetrics.filterBar.spacing) {
      scopeMenu
      matchMenu
      sourceMenu
    }
    .fixedSize()
    .disabled(!appliesHere)
  }

  private var scopeMenu: some View {
    FilterMenuCapsule(isActive: model.isSearchScopeFiltered) {
      scopeMenuItems(includeAllFieldsHint: true)
    } label: {
      scopeMenuLabel
    }
    .help("Which columns the filter matches")
    .accessibilityLabel("In \(Self.scopeLabel(model.searchScope))")
  }

  @ViewBuilder
  var scopeMenuLabel: some View {
    Text("In")
      .pinaxFilterCapsuleLabel()
    Text(Self.scopeLabel(model.searchScope))
      .pinaxFilterCapsuleValue(isActive: model.isSearchScopeFiltered)
  }

  private var matchMenu: some View {
    FilterMenuCapsule(isActive: model.isSearchMatchFiltered) {
      matchModeMenuItems()
      Divider()
      matchCaseToggle()
    } label: {
      matchMenuLabel
    }
    .help("How the text must appear in the matching columns")
    .accessibilityLabel(
      "Match \(Self.matchLabel(model.searchMatch))\(model.searchCaseSensitive ? ", Match case" : "")"
    )
  }

  @ViewBuilder
  var matchMenuLabel: some View {
    Text("Match")
      .pinaxFilterCapsuleLabel()
    Text(Self.matchLabel(model.searchMatch))
      .pinaxFilterCapsuleValue(isActive: model.isSearchMatchFiltered)
    if model.searchCaseSensitive {
      Text("Aa")
        .pinaxFilterCaseBadge()
        .padding(.horizontal, DesignMetrics.filterBar.caseBadgeHorizontalPadding)
        .padding(.vertical, DesignMetrics.filterBar.caseBadgeVerticalPadding)
        .background(
          PinaxPalette.FilterBar.caseBadgeGround,
          in: RoundedRectangle(
            cornerRadius: DesignMetrics.filterBar.caseBadgeRadius, style: .continuous))
    }
  }

  private var sourceMenu: some View {
    FilterMenuCapsule(isActive: model.isSourceFiltered) {
      sourceItems.pickerStyle(.inline)
    } label: {
      sourceMenuLabel
    }
    .help("Which source the images came from")
    .accessibilityLabel("Source \(Self.sourceLabel(model.sourceFilter))")
  }

  @ViewBuilder
  var sourceMenuLabel: some View {
    Text("Source")
      .pinaxFilterCapsuleLabel()
    Text(Self.sourceLabel(model.sourceFilter))
      .pinaxFilterCapsuleValue(isActive: model.isSourceFiltered)
  }

  /// Single `Filters` menu used when the bar is too narrow for all three capsules.
  private var compactFiltersButton: some View {
    FilterMenuCapsule(isActive: model.hasActiveFilters) {
      compactFiltersMenuContent
    } label: {
      compactFiltersLabel
    }
    .help("Filter options")
    .accessibilityLabel(
      model.hasActiveFilters
        ? "Filters, \(model.activeFilterCount) active" : "Filters"
    )
    .disabled(!appliesHere)
  }

  @ViewBuilder
  var compactFiltersMenuContent: some View {
    Section("In") {
      scopeMenuItems(includeAllFieldsHint: false)
    }
    Section("Match") {
      matchModeMenuItems()
      matchCaseToggle()
    }
    Section("Source") {
      sourceItems.pickerStyle(.inline)
    }
    Divider()
    resetFiltersButton
  }

  var resetFiltersButton: some View {
    Button("Reset Filters") {
      model.resetFilters()
    }
    .disabled(!model.hasActiveFilters)
  }

  @ViewBuilder
  var compactFiltersLabel: some View {
    Image(systemName: "line.3.horizontal.decrease")
      .foregroundStyle(
        model.hasActiveFilters
          ? AnyShapeStyle(PinaxPalette.FilterBar.activeInk) : AnyShapeStyle(.secondary))
    Text("Filters")
      .pinaxFilterCapsuleValue(isActive: model.hasActiveFilters)
    if model.activeFilterCount > 0 {
      Text(model.activeFilterCount.formatted())
        .pinaxFilterCountBadge()
        .padding(.horizontal, DesignMetrics.filterBar.countBadgeHorizontalPadding)
        .frame(minWidth: DesignMetrics.filterBar.countBadgeMinWidth)
        .frame(height: DesignMetrics.filterBar.countBadgeHeight)
        .background(PinaxPalette.FilterBar.countBadgeFill, in: Capsule())
    }
  }

  var doneButton: some View {
    Button("Done") {
      model.dismissSearch()
    }
    .buttonStyle(.bordered)
    .fixedSize()
    .help("Close the filter bar")
  }

  // MARK: - Shared Menu Items

  @ViewBuilder
  func scopeMenuItems(includeAllFieldsHint: Bool) -> some View {
    Picker("In", selection: scopeBinding) {
      if includeAllFieldsHint {
        Text(Self.scopeLabel(.all))
          .badge("filename, key, note")
          .tag(GalleryModel.SearchScope.all)
      } else {
        Text(Self.scopeLabel(.all))
          .tag(GalleryModel.SearchScope.all)
      }
      Text(Self.scopeLabel(.filename)).tag(GalleryModel.SearchScope.filename)
      Text(Self.scopeLabel(.key)).tag(GalleryModel.SearchScope.key)
      Text(Self.scopeLabel(.note)).tag(GalleryModel.SearchScope.note)
    }
    .pickerStyle(.inline)
    .labelsHidden()
  }

  @ViewBuilder
  func matchModeMenuItems() -> some View {
    Picker("Match", selection: matchModeBinding) {
      Text(Self.matchLabel(.contains)).tag(SearchMatch.contains)
      Text(Self.matchLabel(.begins)).tag(SearchMatch.begins)
      Text(Self.matchLabel(.ends)).tag(SearchMatch.ends)
      Text(Self.matchLabel(.matches))
        .badge("regex")
        .tag(SearchMatch.matches)
    }
    .pickerStyle(.inline)
    .labelsHidden()
  }

  @ViewBuilder
  func matchCaseToggle() -> some View {
    Toggle("Match case", isOn: caseSensitiveBinding)
      .badge("Aa")
  }

  // MARK: - Labels & Layout Threshold

  /// The popup's items, over the gallery's own `sourceFilter` — the binding
  /// the tests write through to prove this popup and the sort menu's
  /// Show section read one filter.
  var sourceItems: SourceFilterItems {
    SourceFilterItems(source: $model.sourceFilter, counts: model.sourceCounts)
  }

  static func scopeLabel(_ scope: GalleryModel.SearchScope) -> String {
    switch scope {
    case .all: return "All fields"
    case .filename: return "Filename"
    case .key: return "Key"
    case .note: return "Note"
    }
  }

  static func matchLabel(_ match: SearchMatch) -> String {
    switch match {
    case .contains: return "Contains"
    case .begins: return "Begins with"
    case .ends: return "Ends with"
    case .matches: return "Matches pattern"
    }
  }

  static func sourceLabel(_ source: AssetSource?) -> String {
    SourceFilterItems.selectedTitle(for: source)
  }

  /// Whether the strip must collapse the three wide capsules into the single
  /// `Filters` button so the search field retains at least `searchMinWidth`.
  static func shouldCollapseToCompact(
    availableWidth: CGFloat,
    wideFiltersWidth: CGFloat,
    doneWidth: CGFloat,
    noteWidth: CGFloat = 0,
    spacing: CGFloat = DesignMetrics.filterBar.spacing,
    searchMinWidth: CGFloat = DesignMetrics.filterBar.searchMinWidth
  ) -> Bool {
    let noteReserve = noteWidth > 0 ? noteWidth + spacing : 0
    let requiredWidth = searchMinWidth + wideFiltersWidth + noteReserve + doneWidth + spacing * 2
    return availableWidth < requiredWidth
  }

  private static let notUsedHereTitle = "Not used here"

  private var wideFiltersWidth: CGFloat {
    let inWidth = Self.capsuleWidth(prefix: "In", value: Self.scopeLabel(model.searchScope))
    let matchWidth = Self.capsuleWidth(
      prefix: "Match",
      value: Self.matchLabel(model.searchMatch),
      includesCaseBadge: model.searchCaseSensitive
    )
    let sourceWidth = Self.capsuleWidth(
      prefix: "Source", value: Self.sourceLabel(model.sourceFilter))
    return inWidth + matchWidth + sourceWidth + DesignMetrics.filterBar.spacing * 2
  }

  private static func capsuleWidth(
    prefix: String, value: String, includesCaseBadge: Bool = false
  ) -> CGFloat {
    let baseSize = NSFont.preferredFont(forTextStyle: .subheadline).pointSize
    let regularFont = NSFont.systemFont(ofSize: baseSize, weight: .regular)
    let mediumFont = NSFont.systemFont(ofSize: baseSize, weight: .medium)
    let prefixWidth = ceil((prefix as NSString).size(withAttributes: [.font: regularFont]).width)
    let valueWidth = ceil((value as NSString).size(withAttributes: [.font: mediumFont]).width)
    let badgeWidth: CGFloat
    if includesCaseBadge {
      let badgeFont = NSFont.systemFont(ofSize: 10, weight: .bold)
      let textWidth = ceil(("Aa" as NSString).size(withAttributes: [.font: badgeFont]).width)
      badgeWidth =
        textWidth + DesignMetrics.filterBar.caseBadgeHorizontalPadding * 2
        + DesignMetrics.filterBar.capsuleSpacing
    } else {
      badgeWidth = 0
    }
    return DesignMetrics.filterBar.capsuleLeadingPadding
      + prefixWidth
      + DesignMetrics.filterBar.capsuleSpacing
      + valueWidth
      + badgeWidth
      + DesignMetrics.filterBar.capsuleSpacing
      + DesignMetrics.filterBar.indicatorWidth
      + DesignMetrics.filterBar.capsuleTrailingPadding
  }

  private static let doneButtonWidth: CGFloat = {
    let font = NSFont.systemFont(
      ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
    let textWidth = ceil(("Done" as NSString).size(withAttributes: [.font: font]).width)
    return textWidth + 16
  }()

  private static let notUsedHereWidth: CGFloat = {
    let font = NSFont.preferredFont(forTextStyle: .caption2)
    return ceil((notUsedHereTitle as NSString).size(withAttributes: [.font: font]).width)
  }()

  // MARK: - Inputs

  /// The orphan and usage reloads do not read the search text. The
  /// strip stays typeable (disabling it would resign focus on every report
  /// surface — measured: the focus-survival test went red) and says
  /// out loud, in words, that it does not filter these views; the reload
  /// token separately excludes the search inputs there, so keystrokes on a
  /// report re-run nothing.
  private var appliesHere: Bool {
    switch model.sidebarSelection {
    case .overview, .optimize, .orphans, .externals, .usage, .notInLibrary, .missingObjects: return false
    default: return true
    }
  }

  private var searchTextBinding: Binding<String> {
    Binding(
      get: { model.searchText },
      set: { model.searchText = $0 }
    )
  }

  private var scopeBinding: Binding<GalleryModel.SearchScope> {
    Binding(
      get: { model.searchScope },
      set: { model.searchScope = $0 }
    )
  }

  private var caseSensitiveBinding: Binding<Bool> {
    Binding(
      get: { model.searchCaseSensitive },
      set: { model.searchCaseSensitive = $0 }
    )
  }

  private var matchModeBinding: Binding<SearchMatch> {
    Binding(
      get: { model.searchMatch },
      set: { model.searchMatch = $0 }
    )
  }
}

// MARK: - Filter Capsule Chrome

/// Shared capsule appearance for `In`, `Match`, `Source`, and narrow `Filters`.
private struct FilterMenuCapsule<MenuContent: View, LabelContent: View>: View {
  let isActive: Bool
  @ViewBuilder let menuContent: () -> MenuContent
  @ViewBuilder let label: () -> LabelContent

  var body: some View {
    let shape = RoundedRectangle(
      cornerRadius: DesignMetrics.filterBar.cornerRadius, style: .continuous)
    Menu {
      menuContent()
    } label: {
      HStack(spacing: DesignMetrics.filterBar.capsuleSpacing) {
        label()
        Image(systemName: "chevron.up.chevron.down")
          .pinaxFilterPopUpChevron()
          .foregroundStyle(.secondary)
          .frame(
            width: DesignMetrics.filterBar.indicatorWidth,
            height: DesignMetrics.filterBar.indicatorHeight
          )
          .background(
            PinaxPalette.FilterBar.indicatorGround,
            in: RoundedRectangle(
              cornerRadius: DesignMetrics.filterBar.indicatorRadius, style: .continuous))
      }
      .padding(.leading, DesignMetrics.filterBar.capsuleLeadingPadding)
      .padding(.trailing, DesignMetrics.filterBar.capsuleTrailingPadding)
      .frame(height: DesignMetrics.filterBar.controlHeight)
      .background(
        isActive ? PinaxPalette.FilterBar.activeGround : PinaxPalette.FilterBar.capsuleGround,
        in: shape
      )
      .overlay {
        if isActive {
          shape.strokeBorder(
            PinaxPalette.FilterBar.activeStroke,
            lineWidth: DesignMetrics.filterBar.activeStrokeWidth)
        }
      }
      .contentShape(shape)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
  }
}

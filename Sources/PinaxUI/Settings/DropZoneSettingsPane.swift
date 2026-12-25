import AppKit
import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// The drop zone panels, modelled on Clop's own settings because Clop is
/// the app being collided with: the upload zone's switch on a card of its
/// own, then Uploads, Showing (each zone's corner among them) and Look,
/// which edits the zone the preview shows. What the compress zone does is
/// Settings ▸ Compress.
/// Every row binds to the preferences store; none of them touches the
/// catalog.
struct DropZoneSettingsPane: View {
  @ObservedObject var preferences: PreferencesStore
  /// Upload into's fixed choices.
  var projects: [Project] = []
  /// For the preview, as in the app's panel.
  var libraryName: String?
  @ObservedObject private var compress: LocalCompressPreferences
  /// Which zone the preview shows and Look edits.
  @State private var previewZone: DropZonePreviewZone
  /// Transparency has nothing to change while the system draws every
  /// panel solid.
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  /// The zone whose header button opened the page: the preview turns to it.
  private let requestedZone: DropZonePreviewZone

  static let reviewTitle = "Review before uploading"
  static let reviewSubtitle = "Check sizes and compression before uploading. Or hold ⇧ when you drop."
  static let reviewCompressionTitle = "Default compression preference"
  static let reviewCompressionSubtitle = "You can still change each image."

  init(
    preferences: PreferencesStore, projects: [Project] = [], libraryName: String? = nil,
    requestedZone: DropZonePreviewZone = .upload
  ) {
    self.preferences = preferences
    self.projects = projects
    self.libraryName = libraryName
    self.compress = preferences.localCompress
    self.requestedZone = requestedZone
    _previewZone = State(initialValue: requestedZone)
  }

  /// A fixed project that is gone shows as Current Project, which is what
  /// it means.
  var uploadIntoChoice: DropZoneUploadInto {
    preferences.dropZoneUploadInto.resolved(projects: projects.map(\.slug))
  }

  /// Upload into's chosen value, as its menu names it.
  private var uploadIntoName: String {
    switch uploadIntoChoice {
    case .currentProject: "Current Project"
    case .noProject: "No Project"
    case .project(let slug): projects.first { $0.slug == slug }?.name ?? slug
    }
  }

  private var uploadInto: Binding<DropZoneUploadInto> {
    Binding(get: { uploadIntoChoice }, set: { preferences.dropZoneUploadInto = $0 })
  }

  /// Look edits the zone the preview shows.
  private var editsCompress: Bool { previewZone == .compress }

  private var lookSize: CGSize { editsCompress ? compress.size : preferences.dropZoneSize }

  private func setLookSize(_ size: CGSize) {
    if editsCompress { compress.setSize(size) } else { preferences.setDropZoneSize(size) }
  }

  private var usesSeparateDraggingSize: Bool {
    editsCompress ? compress.usesSeparateDraggingSize : preferences.dropZoneUsesSeparateDraggingSize
  }

  private var usesSeparateDraggingSizeBinding: Binding<Bool> {
    editsCompress ? $compress.usesSeparateDraggingSize : $preferences.dropZoneUsesSeparateDraggingSize
  }

  private var lookDraggingSize: CGSize {
    editsCompress ? compress.draggingSize : preferences.dropZoneDraggingSize
  }

  private func setLookDraggingSize(_ size: CGSize) {
    if editsCompress {
      compress.setDraggingSize(size)
    } else {
      preferences.setDropZoneDraggingSize(size)
    }
  }

  private var isAtDefaultSizes: Bool {
    lookSize == DropZoneSize.defaultSize
      && (!usesSeparateDraggingSize || lookDraggingSize == DropZoneDraggingSize.defaultSize)
  }

  private var appearance: Binding<DropZoneAppearance> {
    editsCompress ? $compress.appearance : $preferences.dropZoneAppearance
  }

  private var layout: Binding<DropZoneLayout> {
    editsCompress ? $compress.layout : $preferences.dropZoneLayout
  }

  private var transparency: Binding<Int> {
    editsCompress ? $compress.transparency : $preferences.dropZoneTransparency
  }

  private func sizeBinding(_ axis: WritableKeyPath<CGSize, CGFloat>) -> Binding<Double> {
    Binding(
      get: { Double(lookSize[keyPath: axis]) },
      set: { value in
        var size = lookSize
        size[keyPath: axis] = CGFloat(value)
        setLookSize(size)
      })
  }

  private func draggingSizeBinding(_ axis: WritableKeyPath<CGSize, CGFloat>) -> Binding<Double> {
    Binding(
      get: { Double(lookDraggingSize[keyPath: axis]) },
      set: { value in
        var size = lookDraggingSize
        size[keyPath: axis] = CGFloat(value)
        setLookDraggingSize(size)
      })
  }

  /// "Width 280–560, height 280–800. …", from the preference's own ranges.
  static var sizeSubtitle: String {
    "\(DropZoneSize.rangeDescription). Dragging the panel's edge also changes it."
  }

  /// "Width 200–420, height 180–420. …", from the preference's own ranges.
  static var draggingSizeSubtitle: String {
    "\(DropZoneDraggingSize.rangeDescription). Used when empty or starting a drag."
  }

  var body: some View {
    HStack(alignment: .top, spacing: DesignMetrics.spacing.none) {
      form
        .frame(width: Metrics.contentWidth)
      // Beside the form and still while it scrolls; level with the switch.
      DropZonePreviewColumn(
        preferences: preferences, projects: projects, libraryName: libraryName,
        zone: $previewZone)
        .padding(.top, Metrics.pageTopInset)
        .padding(.trailing, Metrics.previewTrailingInset)
    }
    .onChange(of: requestedZone) { _, zone in previewZone = zone }
  }

  private var form: some View {
    SettingsPage {
      SettingsGroup {
        HStack(spacing: Metrics.rowSpacing) {
          SettingsIcon(kind: .dropZone, size: Metrics.switchCardIconSize)
          SettingsRowLabel(
            title: "Show drop zone while dragging",
            subtitle: "Watches for image drags anywhere and offers to upload them.")
          SettingsRowSwitch("Show drop zone while dragging", isOn: $preferences.isDropZoneEnabled)
        }
        .padding(.vertical, Metrics.switchCardVerticalPadding)
        .padding(.horizontal, Metrics.rowHorizontalPadding)
      }

      uploads
        .disabled(!preferences.isDropZoneEnabled)
        .opacity(preferences.isDropZoneEnabled ? 1 : Metrics.disabledOpacity)
      // The key and the pointer are both zones'; Look has a set for each.
      Group {
        showing
        look
      }
      .disabled(!sharedRowsEnabled)
      .opacity(sharedRowsEnabled ? 1 : Metrics.disabledOpacity)
    }
  }

  /// Showing and Look serve whichever zone is on.
  private var sharedRowsEnabled: Bool {
    preferences.isDropZoneEnabled || compress.isEnabled
  }

  private var uploads: some View {
    SettingsSection("Uploads") {
      SettingsGroup {
        SettingsRow(
          "Upload into",
          subtitle: "Current Project follows the main window. A fixed project is only where the panel starts."
        ) {
          SettingsMenuPicker("Upload into", selection: uploadInto) {
            Text("Current Project").tag(DropZoneUploadInto.currentProject)
            Text("No Project").tag(DropZoneUploadInto.noProject)
            if !projects.isEmpty {
              Divider()
              ForEach(projects, id: \.slug) { project in
                Text(project.name).tag(DropZoneUploadInto.project(project.slug))
              }
            }
          } label: {
            Text(uploadIntoName)
          }
        }
        SettingsRowDivider()
        SettingsRow("Copy links when a batch finishes", subtitle: "Uses the default format from General.") {
          SettingsRowSwitch("Copy links when a batch finishes", isOn: $preferences.copiesURLsOnUpload)
        }
        SettingsRowDivider()
        SettingsRow("Hide when idle for") {
          SettingsMenuPicker("Hide when idle for", selection: $preferences.dropZoneAutoHideSeconds) {
            ForEach(DropZoneAutoHide.choices, id: \.self) { seconds in
              Text(DropZoneAutoHide.label(seconds)).tag(seconds)
            }
          } label: {
            Text(DropZoneAutoHide.label(preferences.dropZoneAutoHideSeconds))
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.reviewTitle, subtitle: Self.reviewSubtitle) {
          SettingsRowSwitch(Self.reviewTitle, isOn: $preferences.dropZoneAlwaysReviews)
        }
        if preferences.dropZoneAlwaysReviews {
          SettingsRowDivider()
          SettingsRow(Self.reviewCompressionTitle, subtitle: Self.reviewCompressionSubtitle) {
            SettingsMenuPicker(
              Self.reviewCompressionTitle, selection: $preferences.dropZoneReviewCompression
            ) {
              ForEach(DropZoneReviewCompression.allCases, id: \.self) { choice in
                Text(choice.label).tag(choice)
              }
            } label: {
              Text(preferences.dropZoneReviewCompression.label)
            }
          }
          // Under the switch it belongs to.
          .padding(.leading, Metrics.subRowIndent)
        }
      }
    }
  }

  private var showing: some View {
    SettingsSection("Showing") {
      SettingsGroup {
        SettingsRow("Only while holding a key", subtitle: "Pick a key Clop doesn't use, or both panels appear.") {
          SettingsMenuPicker("Key", selection: $preferences.dropZoneModifier) {
            ForEach(DropZoneModifier.allCases, id: \.self) { modifier in
              Text(modifier.label).tag(modifier)
            }
          } label: {
            Text(preferences.dropZoneModifier.label)
          }
          .disabled(!preferences.dropZoneRequiresModifier)
          .opacity(preferences.dropZoneRequiresModifier ? 1 : Metrics.disabledOpacity)
          SettingsRowSwitch("Only while holding a key", isOn: $preferences.dropZoneRequiresModifier)
        }
        SettingsRowDivider()
        SettingsRow("Follow the pointer across displays") {
          SettingsRowSwitch("Follow the pointer across displays", isOn: $preferences.dropZoneFollowsCursor)
        }
        SettingsRowDivider()
        cornerRow(
          "Upload zone", selection: $preferences.dropZoneCorner,
          taken: compress.isEnabled ? compress.corner : nil, isOn: preferences.isDropZoneEnabled)
        SettingsRowDivider()
        cornerRow(
          "Compress zone", selection: $compress.corner,
          taken: preferences.isDropZoneEnabled ? preferences.dropZoneCorner : nil,
          isOn: compress.isEnabled)
      }
    }
  }

  /// One zone's corner, the other zone's drawn empty; faded while the
  /// zone is off.
  private func cornerRow(
    _ title: String, selection: Binding<DropZoneCorner>, taken: DropZoneCorner?, isOn: Bool
  ) -> some View {
    SettingsRow(title) {
      Text(selection.wrappedValue.label)
        .pinaxSettingsValue()
      DropZoneCornerPicker(selection: selection, taken: taken)
    }
    .padding(.vertical, Metrics.cornerRowVerticalPadding - Metrics.rowVerticalPadding)
    .disabled(!isOn)
    .opacity(isOn ? 1 : Metrics.disabledOpacity)
  }

  private var look: some View {
    SettingsSection("Look") {
      SettingsGroup {
        SettingsRow("Zone") {
          Picker("Zone", selection: $previewZone) {
            ForEach(DropZonePreviewZone.allCases, id: \.self) { zone in
              Text(zone.label).tag(zone)
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow("Appearance") {
          Picker("Appearance", selection: appearance) {
            ForEach(DropZoneAppearance.allCases, id: \.self) { appearance in
              Text(appearance.segmentLabel).tag(appearance)
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow("Layout", subtitle: "Compact fits more images, Shelf larger ones.") {
          Picker("Layout", selection: layout) {
            ForEach(DropZoneLayout.allCases, id: \.self) { layout in
              Text(layout.label).tag(layout)
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow(
          "Transparency", subtitle: reduceTransparency ? "Off while Reduce Transparency is on." : nil
        ) {
          SettingsTransparencySlider("Transparency", value: transparency)
            .disabled(reduceTransparency)
        }
        SettingsRowDivider()
        SettingsRow(
          usesSeparateDraggingSize ? "Results & Review size" : "Size",
          subtitle: Self.sizeSubtitle
        ) {
          HStack(spacing: Metrics.sizeFieldSpacing) {
            sizeField("Width", binding: sizeBinding(\.width), in: DropZoneSize.widthRange)
            Text(verbatim: "×").pinaxSettingsValue()
            sizeField("Height", binding: sizeBinding(\.height), in: DropZoneSize.heightRange)
            Text("pt").pinaxSettingsValue()
          }
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow(
          "Separate size while dragging",
          subtitle: "Use a compact panel when empty or dragging files."
        ) {
          SettingsRowSwitch(
            "Separate size while dragging", isOn: usesSeparateDraggingSizeBinding)
        }
        if usesSeparateDraggingSize {
          SettingsRowDivider()
          SettingsRow("Dragging & Empty size", subtitle: Self.draggingSizeSubtitle) {
            HStack(spacing: Metrics.sizeFieldSpacing) {
              sizeField(
                "Width", binding: draggingSizeBinding(\.width),
                in: DropZoneDraggingSize.widthRange)
              Text(verbatim: "×").pinaxSettingsValue()
              sizeField(
                "Height", binding: draggingSizeBinding(\.height),
                in: DropZoneDraggingSize.heightRange)
              Text("pt").pinaxSettingsValue()
            }
            .fixedSize()
          }
          .padding(.leading, Metrics.subRowIndent)
        }
        SettingsRowDivider()
        HStack {
          Spacer()
          Button(usesSeparateDraggingSize ? "Reset to Default Sizes" : "Reset to Default Size") {
            setLookSize(DropZoneSize.defaultSize)
            if usesSeparateDraggingSize {
              setLookDraggingSize(DropZoneDraggingSize.defaultSize)
            }
          }
          .buttonStyle(.link)
          .pinaxSettingsLink()
          .disabled(isAtDefaultSizes)
        }
        .padding(.horizontal, Metrics.rowHorizontalPadding)
        .frame(maxWidth: .infinity, minHeight: Metrics.linkRowMinHeight)
      }
    }
  }

  /// A number field and its stepper, one axis of the panel's size; the
  /// store clamps what either writes to the range.
  private func sizeField(
    _ title: String, binding: Binding<Double>, in range: ClosedRange<Double>
  ) -> some View {
    HStack(spacing: DesignMetrics.spacing.none) {
      TextField(title, value: binding, format: .number.precision(.fractionLength(0)))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .monospacedDigit()
        .frame(width: Metrics.sizeFieldWidth)
      Stepper(title, value: binding, in: range, step: Metrics.sizeStep)
        .labelsHidden()
    }
  }
}

extension DropZoneAppearance {
  /// The Look segment's word (`New-DropZone`: Light / Dark / Auto); the
  /// preference's own label stays for other places.
  var segmentLabel: String {
    self == .system ? "Auto" : label
  }
}

/// Position on screen (`New-DropZone` `.screen`): a little screen with a
/// button in each corner, the chosen one in the accent.
struct DropZoneCornerPicker: View {
  @Binding var selection: DropZoneCorner
  /// The other zone's corner, drawn as an empty grey frame. It can still
  /// be chosen: the two zones then stack.
  var taken: DropZoneCorner?

  var body: some View {
    let screen = RoundedRectangle(cornerRadius: Metrics.cornerScreenRadius, style: .continuous)
    ZStack {
      screen
        .fill(
          LinearGradient(
            colors: [PinaxPalette.Settings.cornerScreenTop, PinaxPalette.Settings.cornerScreenBottom],
            startPoint: .top, endPoint: .bottom))
        .overlay(screen.strokeBorder(PinaxPalette.Settings.cornerScreenEdge, lineWidth: Metrics.groupRingWidth))
      ForEach(DropZoneCorner.allCases, id: \.self) { corner in
        cornerButton(corner)
          .frame(
            maxWidth: .infinity, maxHeight: .infinity,
            alignment: Self.alignment(corner))
      }
      .padding(Metrics.cornerInset)
    }
    .frame(width: Metrics.cornerScreenWidth, height: Metrics.cornerScreenHeight)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Position on screen")
  }

  static func alignment(_ corner: DropZoneCorner) -> Alignment {
    switch corner {
    case .topLeft: .topLeading
    case .topRight: .topTrailing
    case .bottomLeft: .bottomLeading
    case .bottomRight: .bottomTrailing
    }
  }

  private func cornerButton(_ corner: DropZoneCorner) -> some View {
    let isSelected = corner == selection
    let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
    return Button {
      selection = corner
    } label: {
      shape
        .fill(
          isSelected
            ? PinaxPalette.Settings.systemAccent
            : corner == taken ? Color.clear : PinaxPalette.Settings.corner)
        .overlay {
          if corner == taken && !isSelected {
            shape.strokeBorder(Color.secondary, lineWidth: Metrics.groupRingWidth * 2)
          } else if !isSelected {
            shape.strokeBorder(PinaxPalette.Settings.cornerEdge, lineWidth: Metrics.groupRingWidth)
          }
        }
        .frame(width: Metrics.cornerWidth, height: Metrics.cornerHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(corner.label)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

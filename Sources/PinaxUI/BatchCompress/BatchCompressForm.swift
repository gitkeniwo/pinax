import AppKit
import CatalogCore
import SwiftUI

/// The inspector's settings in one column, in the settings window's
/// grouped cards: Save, Images, Size. Changes here apply to this batch only.
struct BatchCompressForm: View {
  @ObservedObject var model: BatchCompressModel
  @AppStorage(CompressionScaleMode.storageKey) private var scaleMode: CompressionScaleMode = .quality
  @FocusState private var isEditingLongestEdge: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: BatchCompressMetrics.sectionGap) {
      SettingsSection("Save") {
        SettingsGroup {
          SettingsRow(CompressSettingsPane.sameFormatTitle) { sameFormatMenu }
          SettingsRowDivider()
          SettingsRow(CompressSettingsPane.changedFormatTitle) { changedFormatMenu }
        }
      }
      SettingsSection("Images") {
        SettingsGroup {
          qualityRow
          SettingsRowDivider()
          SettingsRow("Convert to") {
            SettingsMenuPicker("Convert to", selection: $model.parameters.convertTo) {
              ForEach(BatchCompressParameters.ConvertTo.allCases, id: \.self) { value in
                Text(value.title).tag(value)
              }
            } label: {
              Text(model.parameters.convertTo.title)
            }
          }
          SettingsRowDivider()
          SettingsRow("Adaptive PNG ↔ JPEG") {
            SettingsRowSwitch("Adaptive PNG ↔ JPEG", isOn: adaptiveShown)
              .disabled(model.parameters.convertTo != .keepFormat)
          }
          SettingsRowDivider()
          SettingsRow("Keep metadata") {
            SettingsRowSwitch("Keep metadata", isOn: $model.parameters.keepsMetadata)
          }
          SettingsRowDivider()
          SettingsRow("Keep if larger") {
            SettingsRowSwitch("Keep if larger", isOn: $model.parameters.keepsLarger)
          }
        }
      }
      SettingsSection("Size") {
        SettingsGroup {
          SettingsRow("Downscale") {
            SettingsMenuPicker("Downscale", selection: $model.parameters.downscale) {
              ForEach(BatchCompressParameters.downscaleChoices, id: \.self) { value in
                Text(BatchCompressParameters.downscaleTitle(value)).tag(value)
              }
            } label: {
              Text(BatchCompressParameters.downscaleTitle(model.parameters.downscale))
                .monospacedDigit()
            }
          }
          SettingsRowDivider()
          SettingsRow("Longest edge") {
            TextField("No limit", value: $model.parameters.longestEdge, format: .number.grouping(.never))
              .textFieldStyle(.roundedBorder)
              .multilineTextAlignment(.trailing)
              .frame(width: BatchCompressMetrics.edgeFieldWidth)
              .focused($isEditingLongestEdge)
              .accessibilityLabel("Longest edge in pixels")
              .help("Pixels")
          }
        }
      }
    }
    .onChange(of: isEditingLongestEdge) { _, editing in model.isEditingLongestEdge = editing }
    .onDisappear { model.isEditingLongestEdge = false }
  }

  /// Off while converting to a fixed format; the stored choice stays.
  private var adaptiveShown: Binding<Bool> {
    Binding(
      get: { model.parameters.convertTo == .keepFormat && model.parameters.adaptive },
      set: { model.parameters.adaptive = $0 })
  }

  /// The inspector is as wide as the slider, so the row is the bar alone, at
  /// a normal row's height.
  private var qualityRow: some View {
    SettingsQualitySlider(
      scaleMode.rowTitle, quality: $model.parameters.quality, mode: scaleMode
    )
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .frame(maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight)
  }

  private var sameFormatMenu: some View {
    Menu {
      choice("Replace original", model.parameters.sameFormat == .replace) {
        model.parameters.sameFormat = .replace
      }
      choice("Save next to original", model.parameters.sameFormat == .besideOriginal) {
        model.parameters.sameFormat = .besideOriginal
      }
      Divider()
      folderChoice(isChosen: { if case .folder = model.parameters.sameFormat { return true } else { return false } }()) {
        model.parameters.sameFormat = .folder($0)
      }
    } label: {
      popUpLabel(BatchCompressParameters.sameFormatShortTitle(model.parameters.sameFormat))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(CompressSettingsPane.sameFormatTitle)
  }

  private var changedFormatMenu: some View {
    Menu {
      choice("Save next to original", model.parameters.changedFormat == .besideOriginal) {
        model.parameters.changedFormat = .besideOriginal
      }
      choice("Replace original", model.parameters.changedFormat == .replace) {
        model.parameters.changedFormat = .replace
      }
      Divider()
      folderChoice(isChosen: { if case .folder = model.parameters.changedFormat { return true } else { return false } }()) {
        model.parameters.changedFormat = .folder($0)
      }
    } label: {
      popUpLabel(BatchCompressParameters.changedFormatShortTitle(model.parameters.changedFormat))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(CompressSettingsPane.changedFormatTitle)
  }

  private func popUpLabel(_ title: String) -> some View {
    HStack(spacing: DesignMetrics.settings.popUpSpacing) {
      Text(title).lineLimit(1)
      SettingsPopUpIndicator()
    }
    .contentShape(Rectangle())
  }

  private func choice(_ title: String, _ isChosen: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      if isChosen { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
  }

  private func folderChoice(isChosen: Bool, choose: @escaping (URL) -> Void) -> some View {
    choice("Choose Folder…", isChosen) {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.allowsMultipleSelection = false
      panel.prompt = "Choose"
      if panel.runModal() == .OK, let url = panel.url { choose(url) }
    }
  }
}

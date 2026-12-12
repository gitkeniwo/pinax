import AppKit
import CatalogCore
import SwiftUI

/// The settings form in two columns, in the settings window's grouped
/// cards: Save to and Size on the left, Images on the right. Changes here
/// apply to this batch only.
struct BatchCompressForm: View {
  @ObservedObject var model: BatchCompressModel

  var body: some View {
    HStack(alignment: .top, spacing: BatchCompressMetrics.columnGap) {
      VStack(alignment: .leading, spacing: BatchCompressMetrics.columnGap) {
        SettingsSection("Save to") {
          SettingsGroup {
            SettingsRow("When the format stays") { sameFormatMenu }
            SettingsRowDivider()
            SettingsRow("When the format changes") { changedFormatMenu }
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
              HStack(spacing: DesignMetrics.spacing.xs) {
                TextField("No limit", value: $model.parameters.longestEdge, format: .number.grouping(.never))
                  .textFieldStyle(.roundedBorder)
                  .multilineTextAlignment(.trailing)
                  .frame(width: BatchCompressMetrics.edgeFieldWidth)
                  .accessibilityLabel("Longest edge")
                Text("px").foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity)
      SettingsSection("Images") {
        SettingsGroup {
          SettingsRow("Quality") {
            SettingsQualitySlider("Quality", quality: $model.parameters.quality)
          }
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
          SettingsRow("Adaptive (PNG ↔ JPEG)") {
            SettingsRowSwitch("Adaptive (PNG ↔ JPEG)", isOn: $model.parameters.adaptive)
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
      .frame(maxWidth: .infinity)
    }
  }

  private var sameFormatMenu: some View {
    Menu {
      choice("Replace original", model.parameters.sameFormat == .replace) {
        model.parameters.sameFormat = .replace
      }
      choice("Save beside original", model.parameters.sameFormat == .besideOriginal) {
        model.parameters.sameFormat = .besideOriginal
      }
      Divider()
      folderChoice(isChosen: { if case .folder = model.parameters.sameFormat { return true } else { return false } }()) {
        model.parameters.sameFormat = .folder($0)
      }
    } label: {
      popUpLabel(BatchCompressParameters.sameFormatTitle(model.parameters.sameFormat))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("When the format stays")
  }

  private var changedFormatMenu: some View {
    Menu {
      choice("Save beside original", model.parameters.changedFormat == .besideOriginal) {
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
      popUpLabel(BatchCompressParameters.changedFormatTitle(model.parameters.changedFormat))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("When the format changes")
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

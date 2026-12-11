import AppKit
import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Drop Zone's compress group, below Look: the switch on a card
/// of its own, then Compress, Images and Originals. Off by default; with
/// the switch off the three sections fade as the upload ones do.
struct CompressZoneSettings: View {
  @ObservedObject var preferences: LocalCompressPreferences
  /// The upload zone's corner, shown empty in the corner picker.
  let uploadCorner: DropZoneCorner?
  /// Show Backups…; nil until the backups sheet is wired.
  var showBackups: (() -> Void)?
  /// The folder panel; tests pass their own.
  var chooseFolder: @MainActor () -> URL? = CompressZoneSettings.runFolderPanel
  @State private var backups: (runs: Int, bytes: Int64)?

  static let switchTitle = "Compress drop zone"
  static let switchSubtitle = "Shrinks images on your Mac and keeps the originals."
  static let thresholdTitle = "Use the batch window for more than"
  static let sameFormatTitle = "When the format stays"
  static let changedFormatTitle = "When the format changes"
  static let metadataTitle = "Keep metadata"
  static let metadataSubtitle = "Color profiles are always kept."
  static let retentionTitle = "Keep originals for"
  static let backupsTitle = "Backups"
  static let showBackupsTitle = "Show Backups…"

  /// `6 runs · 184 MB`.
  static func backupsSummary(runs: Int, bytes: Int64) -> String {
    let count = runs == 1 ? "1 run" : "\(runs) runs"
    return runs == 0 ? "None" : "\(count) · \(PinaxFormat.fileSize(bytes))"
  }

  var body: some View {
    SettingsGroup {
      HStack(spacing: Metrics.rowSpacing) {
        SettingsIcon(kind: .dropZone, size: Metrics.switchCardIconSize, symbol: CompressingRing.symbol)
        SettingsRowLabel(title: Self.switchTitle, subtitle: Self.switchSubtitle)
        SettingsRowSwitch(Self.switchTitle, isOn: $preferences.isEnabled)
      }
      .padding(.vertical, Metrics.switchCardVerticalPadding)
      .padding(.horizontal, Metrics.rowHorizontalPadding)
    }
    Group {
      compress
      images
      originals
    }
    .disabled(!preferences.isEnabled)
    .opacity(preferences.isEnabled ? 1 : Metrics.disabledOpacity)
    .task(id: preferences.retentionDays) { await loadBackups() }
    .onReceive(NotificationCenter.default.publisher(for: .pinaxCompressBackupsChanged)) { _ in
      Task { await loadBackups() }
    }
  }

  private var compress: some View {
    SettingsSection("Compress") {
      SettingsGroup {
        SettingsRow("Position on screen") {
          Text(preferences.corner.label)
            .pinaxSettingsValue()
          DropZoneCornerPicker(selection: $preferences.corner, taken: uploadCorner)
        }
        .padding(.vertical, Metrics.cornerRowVerticalPadding - Metrics.rowVerticalPadding)
        SettingsRowDivider()
        SettingsRow(Self.thresholdTitle) {
          HStack(spacing: Metrics.sizeFieldSpacing) {
            HStack(spacing: DesignMetrics.spacing.none) {
              TextField(
                Self.thresholdTitle, value: $preferences.batchThreshold,
                format: .number.precision(.fractionLength(0)).grouping(.never)
              )
              .labelsHidden()
              .multilineTextAlignment(.trailing)
              .monospacedDigit()
              .frame(width: Metrics.sizeFieldWidth)
              Stepper(
                Self.thresholdTitle, value: $preferences.batchThreshold,
                in: LocalCompressPreferences.thresholdRange
              )
              .labelsHidden()
            }
            Text("images").pinaxSettingsValue()
          }
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow(Self.sameFormatTitle) {
          SettingsMenuPicker(Self.sameFormatTitle, selection: sameFormatBinding) {
            Text(CompressSameFormatChoice.replace.label).tag(CompressSameFormatChoice.replace)
            Text(CompressSameFormatChoice.beside.label).tag(CompressSameFormatChoice.beside)
            Divider()
            Text(folderLabel(preferences.sameFormatFolder)).tag(CompressSameFormatChoice.folder)
          } label: {
            Text(
              preferences.sameFormat == .folder
                ? folderName(preferences.sameFormatFolder) : preferences.sameFormat.label)
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.changedFormatTitle) {
          SettingsMenuPicker(Self.changedFormatTitle, selection: changedFormatBinding) {
            Text(CompressChangedFormatChoice.beside.label).tag(CompressChangedFormatChoice.beside)
            Text(CompressChangedFormatChoice.replace.label).tag(CompressChangedFormatChoice.replace)
            Divider()
            Text(folderLabel(preferences.changedFormatFolder)).tag(CompressChangedFormatChoice.folder)
          } label: {
            Text(
              preferences.changedFormat == .folder
                ? folderName(preferences.changedFormatFolder) : preferences.changedFormat.label)
          }
        }
      }
    }
  }

  private var images: some View {
    SettingsSection("Images") {
      SettingsGroup {
        SettingsRow("Quality") {
          SettingsQualitySlider("Quality", quality: $preferences.quality)
        }
        SettingsRowDivider()
        SettingsRow("Longest edge") {
          SettingsMenuPicker("Longest edge", selection: $preferences.longestEdge) {
            Text(LocalCompressPreferences.longestEdgeLabel(nil)).tag(Int?.none)
            ForEach(LocalCompressPreferences.longestEdgeChoices, id: \.self) { edge in
              Text(LocalCompressPreferences.longestEdgeLabel(edge)).tag(Int?.some(edge))
            }
          } label: {
            Text(LocalCompressPreferences.longestEdgeLabel(preferences.longestEdge))
          }
        }
        SettingsRowDivider()
        SettingsFormatsRow("Convert to JPEG", subtitle: nil, formats: $preferences.convertsToJPEG)
        SettingsRowDivider()
        SettingsRow(Self.metadataTitle, subtitle: Self.metadataSubtitle) {
          SettingsRowSwitch(Self.metadataTitle, isOn: $preferences.keepsMetadata)
        }
      }
    }
  }

  private var originals: some View {
    SettingsSection("Originals") {
      SettingsGroup {
        SettingsRow(Self.retentionTitle) {
          SettingsMenuPicker(Self.retentionTitle, selection: $preferences.retentionDays) {
            ForEach(LocalCompressPreferences.retentionChoices, id: \.self) { days in
              Text(LocalCompressPreferences.retentionLabel(days)).tag(days)
            }
          } label: {
            Text(LocalCompressPreferences.retentionLabel(preferences.retentionDays))
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.backupsTitle) {
          if let backups {
            Text(Self.backupsSummary(runs: backups.runs, bytes: backups.bytes))
              .pinaxSettingsValue()
              .monospacedDigit()
          }
          Button(Self.showBackupsTitle) { showBackups?() }
            .disabled(showBackups == nil)
        }
      }
    }
  }

  /// The folder choice opens the folder panel; cancelled, the choice stays
  /// as it was.
  private var sameFormatBinding: Binding<CompressSameFormatChoice> {
    Binding(
      get: { preferences.sameFormat },
      set: { choice in
        if choice == .folder {
          guard let folder = chooseFolder() else { return }
          preferences.sameFormatFolder = folder
        }
        preferences.sameFormat = choice
      })
  }

  private var changedFormatBinding: Binding<CompressChangedFormatChoice> {
    Binding(
      get: { preferences.changedFormat },
      set: { choice in
        if choice == .folder {
          guard let folder = chooseFolder() else { return }
          preferences.changedFormatFolder = folder
        }
        preferences.changedFormat = choice
      })
  }

  private func folderLabel(_ folder: URL?) -> String {
    folder.map { "\($0.lastPathComponent)…" } ?? CompressSameFormatChoice.folder.label
  }

  private func folderName(_ folder: URL?) -> String {
    folder?.lastPathComponent ?? CompressSameFormatChoice.folder.label
  }

  private func loadBackups() async {
    let root = LocalBackupStore().root
    let runs = await Task.detached(priority: .utility) {
      CompressBackupsModel.listed(LocalBackupStore(root: root).runs())
    }.value
    backups = (runs.count, runs.reduce(0) { $0 + $1.backupBytes })
  }

  static func runFolderPanel() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    return panel.runModal() == .OK ? panel.url : nil
  }
}

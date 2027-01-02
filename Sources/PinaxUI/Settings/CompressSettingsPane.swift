import AppKit
import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.settings

/// Settings ▸ Compress: the compress drop zone's switch on a card of its
/// own, then Where copies go, Images, Size, Batch and Originals. The rows
/// and controls are the batch window inspector's; their values are where
/// a batch starts. The menu bar's Compress Images… and `pinax compress`
/// use them too, so the switch greys nothing.
struct CompressSettingsPane: View {
  @ObservedObject var preferences: LocalCompressPreferences
  /// Show History…; nil until the catalog has opened.
  var showHistory: (() -> Void)?
  /// The folder panel; tests pass their own.
  var chooseFolder: @MainActor () -> URL? = CompressSettingsPane.runFolderPanel
  var photoLibrary: any PhotoAdding = SystemPhotoLibrary()
  @State private var isPhotosRefused = false
  @State private var history: (runs: Int, bytes: Int64)?
  @State private var loadedRuns: [LocalCompressHistoryRun] = []

  static let switchTitle = "Compress drop zone"
  static let switchSubtitle = "Shrinks images on your Mac and keeps the originals."
  static let thresholdTitle = "Use the batch window for more than"
  static let sameFormatTitle = "Not converted"
  static let changedFormatTitle = "Converted"
  static let receivedTitle = "Images from other apps"
  static let photosTitle = "Images from Photos"
  static let photosRefusedTitle = "Pinax Can’t Add to Photos"
  static let photosRefusedMessage =
    "You can allow access in System Settings > Privacy & Security > Photos."
  static let convertTitle = "Convert to"
  static let keepFormatNote = "HEIC, TIFF and other camera formats become JPEG if smaller."
  static let adaptiveTitle = "Adaptive (PNG ↔ JPEG)"
  static let metadataTitle = "Keep metadata"
  static let metadataSubtitle = "Color profiles are always kept."
  static let keepsLargerTitle = "Keep if larger"
  static let downscaleTitle = "Downscale"
  static let transparencyTitle = "Transparent images"
  static func transparencyLabel(_ value: TransparentImageHandling) -> String {
    switch value {
    case .leave: "Don't compress"
    case .flattenNearlyOpaque: "Flatten if nearly opaque"
    case .jpeg: "Convert to JPEG"
    case .webp: "Convert to WebP"
    }
  }
  static let longestEdgeTitle = "Longest edge"
  static let retentionTitle = "Keep originals for"
  static let historyRetentionTitle = "Keep history"
  static let historyRetentionSubtitle = "After the originals are deleted."
  static let historyTitle = "History"
  static let showHistoryTitle = "Show History…"
  static let clearHistoryTitle = "Clear History…"

  /// `9 runs · 184 MB`, or `None`.
  static func historySummary(runs: Int, bytes: Int64) -> String {
    runs == 0 ? "None" : "\(PinaxFormat.count(runs, singular: "run")) · \(PinaxFormat.fileSize(bytes))"
  }

  /// `100%`, `75%`.
  static func downscaleLabel(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

  var body: some View {
    SettingsPage {
      SettingsGroup {
        HStack(spacing: Metrics.rowSpacing) {
          SettingsIcon(kind: .compress, size: Metrics.switchCardIconSize)
          SettingsRowLabel(title: Self.switchTitle, subtitle: Self.switchSubtitle)
          SettingsRowSwitch(Self.switchTitle, isOn: $preferences.isEnabled)
        }
        .padding(.vertical, Metrics.switchCardVerticalPadding)
        .padding(.horizontal, Metrics.rowHorizontalPadding)
      }
      placement
      images
      size
      batch
      originals
    }
    .task(id: preferences.retentionDays) { await loadHistory() }
    .onReceive(NotificationCenter.default.publisher(for: .pinaxCompressHistoryChanged)) { _ in
      Task { await loadHistory() }
    }
  }

  private var placement: some View {
    SettingsSection("Where copies go") {
      SettingsGroup {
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
        SettingsRowDivider()
        SettingsRow(Self.receivedTitle) {
          SettingsMenuPicker(Self.receivedTitle, selection: receivedBinding) {
            Text(CompressReceivedChoice.downloads.label).tag(CompressReceivedChoice.downloads)
            Divider()
            Text(folderLabel(preferences.receivedChosenFolder)).tag(CompressReceivedChoice.folder)
          } label: {
            Text(
              preferences.received == .folder
                ? folderName(preferences.receivedChosenFolder) : preferences.received.label)
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.photosTitle) {
          SettingsMenuPicker(Self.photosTitle, selection: photosBinding) {
            ForEach(CompressPhotosChoice.allCases, id: \.self) { choice in
              Text(choice.label(folder: preferences.receivedFolder)).tag(choice)
            }
          } label: {
            Text(preferences.photos.label(folder: preferences.receivedFolder))
          }
        }
      }
    }
    .alert(Self.photosRefusedTitle, isPresented: $isPhotosRefused) {
      Button("OK") {}
    } message: {
      Text(Self.photosRefusedMessage)
    }
  }

  private var images: some View {
    SettingsSection("Images") {
      SettingsGroup {
        SettingsRow(preferences.scaleMode.rowTitle) {
          SettingsQualitySlider(
            preferences.scaleMode.rowTitle,
            quality: $preferences.quality,
            mode: preferences.scaleMode)
        }
        SettingsRowDivider()
        SettingsRow("Show scale as") {
          Picker("Show scale as", selection: $preferences.scaleMode) {
            ForEach(CompressionScaleMode.allCases, id: \.self) { mode in
              Text(mode.rowTitle).tag(mode)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }
        SettingsRowDivider()
        SettingsRow(Self.convertTitle) { convertMenu }
        SettingsRowDivider()
        SettingsRow(Self.transparencyTitle) {
          SettingsMenuPicker(Self.transparencyTitle, selection: $preferences.transparentImages) {
            ForEach(TransparentImageHandling.allCases, id: \.self) { value in
              Text(Self.transparencyLabel(value)).tag(value)
            }
          } label: {
            Text(Self.transparencyLabel(preferences.transparentImages))
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.adaptiveTitle) {
          SettingsRowSwitch(Self.adaptiveTitle, isOn: $preferences.adaptive)
            .disabled(preferences.convertTo != .keepFormat)
        }
        SettingsRowDivider()
        SettingsRow(Self.metadataTitle, subtitle: Self.metadataSubtitle) {
          SettingsRowSwitch(Self.metadataTitle, isOn: $preferences.keepsMetadata)
        }
        SettingsRowDivider()
        SettingsRow(Self.keepsLargerTitle) {
          SettingsRowSwitch(Self.keepsLargerTitle, isOn: $preferences.keepsLarger)
        }
      }
    }
  }

  /// Convert to, its Keep format saying which formats still become JPEG.
  private var convertMenu: some View {
    Menu {
      Picker(Self.convertTitle, selection: $preferences.convertTo) {
        ForEach(BatchCompressParameters.ConvertTo.allCases, id: \.self) { value in
          Text(value.title).tag(value)
        }
      }
      .labelsHidden()
      .pickerStyle(.inline)
      Divider()
      Text(Self.keepFormatNote)
    } label: {
      HStack(spacing: Metrics.popUpSpacing) {
        Text(preferences.convertTo.title)
        SettingsPopUpIndicator()
      }
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(Self.convertTitle)
  }

  private var size: some View {
    SettingsSection("Size") {
      SettingsGroup {
        SettingsRow(Self.downscaleTitle) {
          SettingsMenuPicker(Self.downscaleTitle, selection: $preferences.downscale) {
            ForEach(BatchCompressParameters.downscaleChoices, id: \.self) { value in
              Text(Self.downscaleLabel(value)).tag(value)
            }
          } label: {
            Text(Self.downscaleLabel(preferences.downscale)).monospacedDigit()
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.longestEdgeTitle) {
          HStack(spacing: Metrics.sizeFieldSpacing) {
            TextField(
              "No limit", value: $preferences.longestEdge, format: .number.grouping(.never)
            )
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: BatchCompressMetrics.edgeFieldWidth)
            .accessibilityLabel("Longest edge in pixels")
            Text("px").pinaxSettingsValue()
          }
          .fixedSize()
        }
      }
    }
  }

  private var batch: some View {
    SettingsSection("Batch") {
      SettingsGroup {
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
        SettingsRow(Self.historyRetentionTitle, subtitle: Self.historyRetentionSubtitle) {
          SettingsMenuPicker(Self.historyRetentionTitle, selection: $preferences.historyRetention) {
            ForEach(LocalHistoryRetention.allCases, id: \.self) { choice in
              Text(choice.label).tag(choice)
            }
          } label: {
            Text(preferences.historyRetention.label)
          }
        }
        SettingsRowDivider()
        SettingsRow(Self.historyTitle) {
          if let history {
            Text(Self.historySummary(runs: history.runs, bytes: history.bytes))
              .pinaxSettingsValue()
              .monospacedDigit()
          }
          Button(Self.showHistoryTitle) { showHistory?() }
            .disabled(showHistory == nil)
          Button(Self.clearHistoryTitle) { confirmClearHistory() }
            .disabled(loadedRuns.isEmpty)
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

  private var receivedBinding: Binding<CompressReceivedChoice> {
    Binding(
      get: { preferences.received },
      set: { choice in
        if choice == .folder {
          guard let folder = chooseFolder() else { return }
          preferences.receivedChosenFolder = folder
        }
        preferences.received = choice
      })
  }

  private var photosBinding: Binding<CompressPhotosChoice> {
    Binding(
      get: { preferences.photos },
      set: { choice in
        Task {
          if await !preferences.choosePhotos(choice, library: photoLibrary) { isPhotosRefused = true }
        }
      })
  }

  private func folderLabel(_ folder: URL?) -> String {
    folder.map { "\($0.lastPathComponent)…" } ?? CompressSameFormatChoice.folder.label
  }

  private func folderName(_ folder: URL?) -> String {
    folder?.lastPathComponent ?? CompressSameFormatChoice.folder.label
  }

  /// Runs as the history lists them, and the bytes of the originals they
  /// still keep.
  private func loadHistory() async {
    let root = LocalBackupStore().root
    let runs = await Task.detached(priority: .utility) {
      LocalCompressHistory.load(store: LocalBackupStore(root: root))
    }.value
    loadedRuns = runs
    history = (runs.count, runs.reduce(0) { $0 + $1.originalsBytes })
  }

  private func confirmClearHistory() {
    guard !loadedRuns.isEmpty else { return }
    let runs = loadedRuns
    let prompt = CompressHistoryModel.clearHistoryPrompt(for: runs)
    CompressHistoryModel.runDeleteAlert(prompt) { action in
      guard action != .cancel else { return }
      Task {
        let store = LocalBackupStore()
        let ids = runs.flatMap(\.runIDs)
        await Task.detached(priority: .userInitiated) {
          for id in ids {
            switch action {
            case .cancel: break
            case .deleteRecord: try? store.deleteRecord(id)
            case .moveOriginalsToTrash: try? store.trashOriginalsAndDelete(id)
            case .deleteRecordAndOriginals: try? store.delete(id)
            }
          }
        }.value
        await loadHistory()
        NotificationCenter.default.post(name: .pinaxCompressHistoryChanged, object: nil)
      }
    }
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

extension Notification.Name {
  /// Originals were restored or deleted; Settings ▸ Compress recounts.
  static let pinaxCompressHistoryChanged = Notification.Name("pinax.compressHistoryChanged")
}

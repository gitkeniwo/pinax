import CatalogCore
import Foundation
import SwiftUI

/// Which zone Settings ▸ Drop Zone's preview shows.
enum DropZonePreviewZone: CaseIterable, Hashable {
  case upload, compress

  var label: String {
    switch self {
    case .upload: "Upload"
    case .compress: "Compress"
    }
  }

  /// The compress zone has no review.
  var stages: [DropZonePreviewStage] {
    switch self {
    case .upload: DropZonePreviewStage.allCases
    case .compress: [.empty, .dragging, .results]
    }
  }
}

/// The compress zone's preview model and samples: the page's own, never
/// the app's zone. Its cards are made up; nothing is compressed.
@MainActor
final class CompressZonePreviewController: ObservableObject {
  let model: CompressZoneModel
  let state = DropZoneViewState()
  @Published private(set) var stage: DropZonePreviewStage = .results
  let directory: URL
  private var pictures: DropZonePreviewSamples.Pictures?
  private var usesSeparateDraggingSize = false

  init(preferences: LocalCompressPreferences, directory: URL = DropZonePreviewSamples.defaultDirectory)
  {
    self.directory = directory
    self.model = CompressZoneModel(preferences: preferences, preview: true)
  }

  func show(_ stage: DropZonePreviewStage) {
    let stage = stage == .review ? .results : stage
    self.stage = stage
    let pictures = self.pictures ?? DropZonePreviewSamples.pictures(in: directory)
    self.pictures = pictures
    model.seedPreview(
      cards: stage == .results ? Self.cards(pictures: pictures) : [],
      draggedFileURLs: stage == .dragging
        ? DropZonePreviewSamples.draggedFileURLs(for: .dragging, pictures: pictures) : [])
    state.isDropTargeted = stage == .dragging
    syncCompactMode()
  }

  func setUsesSeparateDraggingSize(_ uses: Bool) {
    guard usesSeparateDraggingSize != uses else { return }
    usesSeparateDraggingSize = uses
    syncCompactMode()
  }

  private func syncCompactMode() {
    state.isCompactMode = DropZonePreviewGeometry.usesCompactMode(
      for: stage, usesSeparateDraggingSize: usesSeparateDraggingSize)
  }

  /// Four cards: a PNG saved as a JPEG beside it, a JPEG replaced in
  /// place, one already compressed, one with too many colors.
  static func cards(pictures: DropZonePreviewSamples.Pictures) -> [CompressZoneModel.Card] {
    typealias Picture = DropZonePreviewSamples.Picture
    func url(_ picture: Picture, _ ext: String) -> URL {
      (pictures.urls[picture] ?? URL(fileURLWithPath: "/\(picture.rawValue)"))
        .deletingPathExtension().appendingPathExtension(ext)
    }
    func card(
      _ picture: Picture, _ ext: String, _ outcome: LocalCompressResult.Outcome, before: Int,
      after: Int? = nil, size: (Int, Int), outputExt: String? = nil, replaced: Bool = false
    ) -> CompressZoneModel.Card {
      let source = url(picture, ext)
      let output = outputExt.map { url(picture, $0) } ?? (after == nil ? nil : source)
      let pixels = LocalPixelSize(width: size.0, height: size.1)
      let result = LocalCompressResult(
        source: source, outcome: outcome, output: output, sourceBytes: before, outputBytes: after,
        sourceSize: pixels, outputSize: after == nil ? nil : pixels,
        sourceFormat: Self.mime(ext), outputFormat: Self.mime(outputExt ?? ext),
        replacedOriginal: replaced,
        backup: after == nil ? nil : LocalBackupRef(runID: "20261211-093828-a1b2", index: 0))
      return CompressZoneModel.Card(
        original: source, phase: .done(result), thumbnail: pictures.images[picture],
        originalBytes: before, result: result)
    }
    return [
      card(.sunset, "png", .compressed, before: 1_400_000, after: 250_000, size: (1920, 960), outputExt: "jpg"),
      card(.forest, "jpg", .compressed, before: 4_600_000, after: 1_100_000, size: (6000, 4000), replaced: true),
      card(.pier, "jpg", .skipped(.alreadyCompressed), before: 342_000, size: (2048, 1365)),
      card(.map, "png", .skipped(.compressor(.tooManyColors)), before: 2_100_000, size: (2400, 1500)),
    ]
  }

  private static func mime(_ ext: String) -> String {
    ext == "png" ? "image/png" : "image/jpeg"
  }
}

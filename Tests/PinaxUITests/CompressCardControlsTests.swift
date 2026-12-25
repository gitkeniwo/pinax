import AppKit
import CatalogCore
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import PinaxUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct CompressCardControlsTests {
  // MARK: Card Equatable & effective helpers

  @Test("Card equality compares requestedOutput, requestedCompression, and requestedDownscale")
  func cardEqualityAndEffectiveHelpers() {
    let source = URL(fileURLWithPath: "/tmp/sample.jpg")
    let base = CompressZoneModel.Card(original: source, phase: .waiting, originalBytes: 100_000)

    #expect(base.effectiveCompression(default: CompressionQuality(30)) == CompressionQuality(30))
    #expect(base.effectiveDownscale(default: 0.75) == 0.75)

    var withOutput = base
    withOutput.requestedOutput = .webp
    #expect(withOutput != base)

    var withCompression = base
    withCompression.requestedCompression = CompressionQuality(64)
    #expect(withCompression != base)
    #expect(withCompression.effectiveCompression(default: CompressionQuality(30)) == CompressionQuality(64))

    var withDownscale = base
    withDownscale.requestedDownscale = 0.5
    #expect(withDownscale != base)
    #expect(withDownscale.effectiveDownscale(default: 1.0) == 0.5)
  }

  // MARK: setCompression & setDownscale

  @Test("setCompression recompresses from backup, updates requestedCompression, preserves requestedOutput and requestedDownscale, and shrinks more at higher compression")
  func setCompressionPreservesOverrides() async throws {
    let box = try Box()
    defer { box.remove() }
    box.preferences.quality = 5
    let model = box.model()

    let file = try box.photo("photo.png", seed: 11, type: .png, width: 1200, height: 900)
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.first?.isCompressed == true }

    let initial = try #require(model.cards.first)
    #expect(initial.requestedCompression == nil)
    #expect(initial.requestedDownscale == nil)
    let bytesAt5 = try #require(initial.result?.outputBytes)

    // Set per-card output format and downscale first, then change compression.
    model.setOutput(initial.id, .webp)
    await waitUntil { !model.isProcessing && model.cards.first?.file.pathExtension == "webp" }

    model.setDownscale(initial.id, 0.5)
    await waitUntil {
      !model.isProcessing
        && model.cards.first?.result?.outputSize == LocalPixelSize(width: 600, height: 450)
    }

    // Recompress at 30% then 85% while downscale is 0.5 and output is .webp.
    model.setCompression(initial.id, CompressionQuality(30))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }
    let cardAt30 = try #require(model.cards.first)
    #expect(cardAt30.requestedCompression == CompressionQuality(30))
    #expect(cardAt30.requestedOutput == .webp)
    #expect(cardAt30.requestedDownscale == 0.5)
    #expect(cardAt30.result?.outputSize == LocalPixelSize(width: 600, height: 450))
    #expect(cardAt30.file.pathExtension == "webp")
    let bytesAt30 = try #require(cardAt30.result?.outputBytes)

    model.setCompression(initial.id, CompressionQuality(85))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }
    let cardAt85 = try #require(model.cards.first)
    #expect(cardAt85.requestedCompression == CompressionQuality(85))
    #expect(cardAt85.requestedOutput == .webp)
    #expect(cardAt85.requestedDownscale == 0.5)
    #expect(cardAt85.result?.outputSize == LocalPixelSize(width: 600, height: 450))
    #expect(cardAt85.file.pathExtension == "webp")
    let bytesAt85 = try #require(cardAt85.result?.outputBytes)
    #expect(bytesAt85 < bytesAt30)
    #expect(bytesAt85 < bytesAt5)
  }

  @Test("setDownscale reduces pixel dimensions from backup, preserves requestedCompression, and 1.0 restores full dimensions")
  func setDownscaleAndRestoreFullResolution() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()

    let file = try box.photo("landscape.jpg", seed: 12, type: .jpeg, width: 1200, height: 900)
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.first?.isCompressed == true }
    let card = try #require(model.cards.first)
    #expect(card.result?.outputSize == LocalPixelSize(width: 1200, height: 900))

    model.setCompression(card.id, CompressionQuality(64))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }

    model.setDownscale(card.id, 0.5)
    await waitUntil {
      !model.isProcessing
        && model.cards.first?.result?.outputSize == LocalPixelSize(width: 600, height: 450)
    }
    let scaled = try #require(model.cards.first)
    #expect(scaled.requestedDownscale == 0.5)
    #expect(scaled.requestedCompression == CompressionQuality(64))
    #expect(scaled.result?.sourceSize == LocalPixelSize(width: 1200, height: 900))
    #expect(scaled.result?.outputSize == LocalPixelSize(width: 600, height: 450))

    // Downscaling again from backup with 1.0 restores full pixel dimensions.
    model.setDownscale(card.id, 1.0)
    await waitUntil {
      !model.isProcessing
        && model.cards.first?.result?.outputSize == LocalPixelSize(width: 1200, height: 900)
    }
    let restoredDimensions = try #require(model.cards.first)
    #expect(restoredDimensions.requestedDownscale == 1.0)
    #expect(restoredDimensions.requestedCompression == CompressionQuality(64))
    #expect(restoredDimensions.result?.outputSize == LocalPixelSize(width: 1200, height: 900))

    // Values > 1.0 normalize to 1.0 and keep full pixel dimensions.
    model.setDownscale(card.id, 1.5)
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }
    let normalized = try #require(model.cards.first)
    #expect(normalized.requestedDownscale == 1.0)
    #expect(normalized.result?.outputSize == LocalPixelSize(width: 1200, height: 900))
  }

  @Test("setCompression recompresses a skipped alreadyCompressed card")
  func setCompressionOnAlreadyCompressedCard() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()

    let file = try box.photo("marked.jpg", seed: 13, type: .jpeg, width: 1200, height: 900)
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.first?.isCompressed == true }
    let firstBytes = try #require(model.cards.first?.result?.outputBytes)

    // Dropping the same compressed file produces a .skipped(.alreadyCompressed) card.
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.count == 2 && !model.isProcessing }
    let alreadyCard = model.cards[0]
    guard case .done(let skipped) = alreadyCard.phase else {
      Issue.record("expected done phase, got \(alreadyCard.phase)")
      return
    }
    #expect(skipped.outcome == .skipped(.alreadyCompressed))
    #expect(alreadyCard.backup == nil)

    model.setCompression(alreadyCard.id, CompressionQuality(85))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }

    let updated = model.cards[0]
    #expect(updated.requestedCompression == CompressionQuality(85))
    #expect(updated.isCompressed)
    #expect((updated.result?.outputBytes ?? Int.max) < firstBytes)
  }

  @Test("setCompression recompresses a skipped notSmaller card")
  func setCompressionOnNotSmallerCard() async throws {
    let box = try Box()
    defer { box.remove() }
    // Drop a pre-compressed 0.5-quality JPEG at 5% strength so the first pass skips as notSmaller.
    box.preferences.quality = 5
    let model = box.model()

    let file = try box.photo(
      "already-small.jpg", seed: 14, type: .jpeg, width: 1200, height: 900, jpegQuality: 0.5)
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.count == 1 && !model.isProcessing }

    let card = try #require(model.cards.first)
    guard case .done(let skipped) = card.phase else {
      Issue.record("expected done phase, got \(card.phase)")
      return
    }
    #expect(skipped.outcome == .skipped(.compressor(.notSmaller)))
    #expect(card.result?.backup == nil)

    model.setCompression(card.id, CompressionQuality(90))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }

    let recompressed = try #require(model.cards.first)
    #expect(recompressed.requestedCompression == CompressionQuality(90))
    #expect(recompressed.isCompressed)
    #expect((recompressed.result?.outputBytes ?? Int.max) < skipped.sourceBytes)
  }

  @Test("setCompression and setDownscale work on a restored card and preserve overrides in compressAgain")
  func restoredCardAndCompressAgainRespectOverrides() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()

    let file = try box.photo("restorable.jpg", seed: 15, type: .jpeg, width: 1200, height: 900)
    model.drop(fileURLs: [file])
    await waitUntil { model.cards.first?.isCompressed == true }
    let card = try #require(model.cards.first)

    model.setCompression(card.id, CompressionQuality(85))
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }
    model.setDownscale(card.id, 0.5)
    await waitUntil {
      !model.isProcessing
        && model.cards.first?.result?.outputSize == LocalPixelSize(width: 600, height: 450)
    }
    let expectedBytes = try #require(model.cards.first?.result?.outputBytes)

    model.restore(card.id)
    await waitUntil { model.cards.first?.phase == .restored }

    model.compressAgain(card.id)
    await waitUntil { !model.isProcessing && model.cards.first?.isCompressed == true }
    let again = try #require(model.cards.first)
    #expect(again.result?.outputSize == LocalPixelSize(width: 600, height: 450))
    #expect(again.result?.outputBytes == expectedBytes)

    // Restoring again then picking a new compression works directly from .restored.
    model.restore(card.id)
    await waitUntil { model.cards.first?.phase == .restored }
    model.setDownscale(card.id, 1.0)
    await waitUntil {
      !model.isProcessing
        && model.cards.first?.result?.outputSize == LocalPixelSize(width: 1200, height: 900)
    }
    #expect(model.cards.first?.requestedCompression == CompressionQuality(85))
    #expect(model.cards.first?.requestedDownscale == 1.0)
  }

  @Test("setCompression and setDownscale are ignored on notRestored and failed cards")
  func ignoredOnNotRestoredAndFailedCards() async throws {
    let box = try Box()
    defer { box.remove() }
    let model = box.model()

    // 1. .notRestored card
    let a = try box.photo("edited.jpg", seed: 16, type: .jpeg)
    model.drop(fileURLs: [a])
    await waitUntil { model.cards.first?.isCompressed == true }
    let notRestoredID = try #require(model.cards.first?.id)

    try Data("edited".utf8).write(to: a)
    model.restore(notRestoredID)
    await waitUntil {
      model.cards.first { $0.id == notRestoredID }?.phase == .notRestored(.outputChanged)
    }

    model.setCompression(notRestoredID, CompressionQuality(85))
    model.setDownscale(notRestoredID, 0.5)
    try? await Task.sleep(nanoseconds: 50_000_000)

    let notRestoredCard = try #require(model.cards.first { $0.id == notRestoredID })
    #expect(notRestoredCard.phase == .notRestored(.outputChanged))
    #expect(notRestoredCard.requestedCompression == nil)
    #expect(notRestoredCard.requestedDownscale == nil)
    #expect(try Data(contentsOf: a) == Data("edited".utf8))

    // 2. .done(.failed) card via a read-only destination folder
    let lockedDir = box.images.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
    let b = try box.photo("locked/fail.jpg", seed: 17, type: .jpeg)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
    }

    model.drop(fileURLs: [b])
    await waitUntil {
      model.cards.contains { $0.original.lastPathComponent == "fail.jpg" && $0.isFailed }
    }
    let failedCard = try #require(model.cards.first { $0.original.lastPathComponent == "fail.jpg" })
    #expect(failedCard.isFailed)

    model.setCompression(failedCard.id, CompressionQuality(85))
    model.setDownscale(failedCard.id, 0.5)
    try? await Task.sleep(nanoseconds: 50_000_000)

    let afterFailed = try #require(model.cards.first { $0.id == failedCard.id })
    #expect(afterFailed.isFailed)
    #expect(afterFailed.requestedCompression == nil)
    #expect(afterFailed.requestedDownscale == nil)
  }

  // MARK: Popover placement, presets & context menu helpers

  @Test("Popover placement places above by default, flips below at top, and clamps horizontally even at 280 pt")
  func popoverPlacementGeometry() {
    let panel = CGSize(width: 345, height: 480)
    let overlay = CGSize(width: 48, height: 126)

    // Normal: centered above anchor with 4 pt gap.
    let midAnchor = CGRect(x: 100, y: 220, width: 24, height: 22)
    let above = CompressCardPopoverState.placement(
      anchor: midAnchor, overlaySize: overlay, panelSize: panel)
    #expect(!above.flippedBelow)
    #expect(above.origin == CGPoint(x: 112 - 24, y: 220 - 4 - 126))

    // Top card: insufficient headroom above, plenty of room below -> flips below.
    let topAnchor = CGRect(x: 100, y: 40, width: 24, height: 22)
    let flipped = CompressCardPopoverState.placement(
      anchor: topAnchor, overlaySize: overlay, panelSize: panel)
    #expect(flipped.flippedBelow)
    #expect(flipped.origin == CGPoint(x: 112 - 24, y: 62 + 4))

    // Left edge clamp to margin = 8.
    let leftAnchor = CGRect(x: 4, y: 220, width: 24, height: 22)
    let leftClamped = CompressCardPopoverState.placement(
      anchor: leftAnchor, overlaySize: overlay, panelSize: panel)
    #expect(leftClamped.origin.x == 8)

    // Right edge clamp to panelWidth - margin - overlayWidth.
    let rightAnchor = CGRect(x: 320, y: 220, width: 24, height: 22)
    let rightClamped = CompressCardPopoverState.placement(
      anchor: rightAnchor, overlaySize: overlay, panelSize: panel)
    #expect(rightClamped.origin.x == panel.width - 8 - overlay.width)

    // Narrow 280 pt panel with slider popover (240 pt wide): fits within [8, 272].
    let narrowPanel = CGSize(width: 280, height: 320)
    let sliderSize = CGSize(width: 240, height: 64)
    let narrowPlaced = CompressCardPopoverState.placement(
      anchor: CGRect(x: 200, y: 180, width: 24, height: 22),
      overlaySize: sliderSize,
      panelSize: narrowPanel)
    #expect(!narrowPlaced.flippedBelow)
    #expect(narrowPlaced.origin.x >= 8)
    #expect(narrowPlaced.origin.x + sliderSize.width <= narrowPanel.width - 8)
    #expect(narrowPlaced.origin.x == narrowPanel.width - 8 - sliderSize.width)

    // Tight vertical space both above and below: does not flip below, clamps y >= margin.
    let tightPanel = CGSize(width: 280, height: 150)
    let tightAnchor = CGRect(x: 100, y: 50, width: 24, height: 22)
    let tightPlaced = CompressCardPopoverState.placement(
      anchor: tightAnchor, overlaySize: overlay, panelSize: tightPanel)
    #expect(!tightPlaced.flippedBelow)
    #expect(tightPlaced.origin.y == 8)
  }

  @Test("Preset list, context menu helpers, glyph spec, and capsule slider custom width")
  func presetsContextMenuAndSliderHelpers() {
    #expect(CompressCardPopoverState.presetRows == [
      [5, 15, 20, 25, 30],
      [40, 50, 64, 75, 85],
    ])
    #expect(CompressCardPopoverState.presets == [5, 15, 20, 25, 30, 40, 50, 64, 75, 85])

    let standard = CompressCardPopoverState.contextCompressionValues(current: 30)
    #expect(standard.custom == nil)
    #expect(standard.presets == [5, 15, 20, 25, 30, 40, 50, 64, 75, 85])

    let custom = CompressCardPopoverState.contextCompressionValues(current: 42)
    #expect(custom.custom == 42)
    #expect(custom.presets == [5, 15, 20, 25, 30, 40, 50, 64, 75, 85])

    // Calling dismiss() when idle must not fire objectWillChange (keeps scrolling smooth).
    let idlePopover = CompressCardPopoverState()
    var changeCount = 0
    let sub = idlePopover.objectWillChange.sink { changeCount += 1 }
    idlePopover.dismiss()
    idlePopover.dismiss()
    withExtendedLifetime(sub) {
      #expect(changeCount == 0)
    }

    #expect(CompressCardPopoverState.contextCompressionLabel(30) == "70% (Normal)")
    #expect(CompressCardPopoverState.contextCompressionLabel(64) == "36% (Aggressive)")
    #expect(CompressCardPopoverState.contextCompressionLabel(42) == "58%")
    #expect(CompressCardPopoverState.sliderReadout(30) == "70% · Normal")
    #expect(CompressCardPopoverState.sliderReadout(64) == "36% · Aggressive")
    #expect(CompressCardPopoverState.sliderReadout(42) == "58%")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(30) == "70%, Normal")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(64) == "36%, Aggressive")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(15) == "85%")
    #expect(CompressCardPopoverState.presetLabel(15, mode: .quality) == "85%")

    #expect(CompressCardPopoverState.contextCompressionLabel(30, mode: .compression) == "−30% (Normal)")
    #expect(CompressCardPopoverState.contextCompressionLabel(64, mode: .compression) == "−64% (Aggressive)")
    #expect(CompressCardPopoverState.contextCompressionLabel(42, mode: .compression) == "−42%")
    #expect(CompressCardPopoverState.sliderReadout(30, mode: .compression) == "−30% · Normal")
    #expect(CompressCardPopoverState.sliderReadout(64, mode: .compression) == "−64% · Aggressive")
    #expect(CompressCardPopoverState.sliderReadout(42, mode: .compression) == "−42%")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(30, mode: .compression) == "−30%, Normal")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(64, mode: .compression) == "−64%, Aggressive")
    #expect(CompressCardPopoverState.presetAccessibilityLabel(15, mode: .compression) == "−15%")
    #expect(CompressCardPopoverState.presetLabel(15, mode: .compression) == "−15%")

    #expect(
      LocalCompressDefaults.downscaleChoices == [1.0, 0.9, 0.85, 0.8, 0.75, 0.7, 0.6, 0.5, 0.4, 0.25])
    #expect(
      LocalCompressDefaults.downscaleChoices.map(CompressCardPopoverState.downscaleLabel)
        == ["Original (100%)", "90%", "85%", "80%", "75%", "70%", "60%", "50%", "40%", "25%"])

    #expect(DropZoneGlyph.spec("slider.horizontal.3") == DropZoneGlyph.Spec(size: 11.5, offset: 0))

    let scale = SettingsQualitySlider.scale
    #expect(SettingsCapsuleSlider.x(for: 100, in: scale, width: 200) == 200)
    #expect(SettingsCapsuleSlider.x(for: 5, in: scale, width: 200) == 0)
    #expect(SettingsCapsuleSlider.value(forX: 200, in: scale, width: 200) == 100)
    #expect(SettingsCapsuleSlider.value(forX: 0, in: scale, width: 200) == 5)
  }

  @Test("CompressCardPopoverState hover intent, close grace, toggleSlider, dismiss, and forget")
  func popoverStateTransitions() async {
    let state = CompressCardPopoverState()
    state.hoverIntentDelay = .milliseconds(10)
    state.closeGraceDelay = .milliseconds(25)

    let cardA = UUID()
    let cardB = UUID()

    // Quick exit cancels hover intent before presets open.
    state.buttonHover(true, cardID: cardA, enabled: true)
    state.buttonHover(false, cardID: cardA, enabled: true)
    try? await Task.sleep(for: .milliseconds(30))
    #expect(state.mode == nil)

    // Sustained hover opens presets.
    state.buttonHover(true, cardID: cardA, enabled: true)
    await waitUntil(timeout: 1) { state.mode == .presets(cardA) }
    #expect(state.activeCardID == cardA)

    // Moving from button onto overlay keeps presets open across button exit.
    state.overlayHover(true, cardID: cardA)
    state.buttonHover(false, cardID: cardA, enabled: true)
    try? await Task.sleep(for: .milliseconds(40))
    #expect(state.mode == .presets(cardA))

    // Leaving overlay starts close grace and closes presets.
    state.overlayHover(false, cardID: cardA)
    await waitUntil(timeout: 1) { state.mode == nil }

    // Hovering disabled button does not open presets.
    state.buttonHover(true, cardID: cardB, enabled: false)
    try? await Task.sleep(for: .milliseconds(30))
    #expect(state.mode == nil)

    // Clicking button toggles slider mode on and off.
    state.toggleSlider(for: cardA)
    #expect(state.mode == .slider(cardA))
    #expect(state.activeCardID == cardA)
    state.toggleSlider(for: cardA)
    #expect(state.mode == nil)

    // Forgetting active card dismisses and removes anchor.
    state.anchors[cardA] = CGRect(x: 10, y: 10, width: 24, height: 22)
    state.toggleSlider(for: cardA)
    state.forget(cardA)
    #expect(state.mode == nil)
    #expect(state.anchors[cardA] == nil)
  }

  // MARK: Action specs & canRecompress

  @Test("CompressCardActions specs and canRecompress cover all card states")
  func actionSpecsAndCanRecompress() {
    let source = URL(fileURLWithPath: "/tmp/sample.jpg")
    let backup = LocalBackupRef(runID: "20261219-120000-abcd", index: 0)

    func makeResult(
      _ outcome: LocalCompressResult.Outcome, backup: LocalBackupRef? = nil,
      photos: LocalCompressResult.PhotosOutcome? = nil
    ) -> LocalCompressResult {
      LocalCompressResult(
        source: source, outcome: outcome, output: outcome == .compressed ? source : nil,
        sourceBytes: 500_000, outputBytes: outcome == .compressed ? 180_000 : nil,
        sourceSize: LocalPixelSize(width: 1200, height: 900),
        outputSize: outcome == .compressed ? LocalPixelSize(width: 1200, height: 900) : nil,
        sourceFormat: "image/jpeg", outputFormat: "image/jpeg",
        replacedOriginal: true, backup: backup, photos: photos)
    }

    func cardStatus(_ card: CompressZoneModel.Card) -> CompressCardStatus {
      CompressCardStatus(card, retentionDays: 7, convertsToJPEG: ConvertibleFormat.defaults)
    }

    // Compressed with backup
    let compressedRes = makeResult(.compressed, backup: backup)
    let compressed = CompressZoneModel.Card(
      original: source, phase: .done(compressedRes), originalBytes: 500_000, result: compressedRes)
    let compressedStatus = cardStatus(compressed)
    #expect(
      CompressCardActions.specs(for: compressedStatus).map(\.id)
        == ["restore", "compression", "reveal", "copy", "open"])
    #expect(CompressCardActions.canRecompress(card: compressed, status: compressedStatus))
    #expect(
      CompressCardActions.isEnabled(
        CompressCardActions.compression, card: compressed, status: compressedStatus))

    // Skipped: alreadyCompressed
    let alreadyRes = makeResult(.skipped(.alreadyCompressed))
    let already = CompressZoneModel.Card(
      original: source, phase: .done(alreadyRes), originalBytes: 500_000, result: alreadyRes)
    let alreadyStatus = cardStatus(already)
    #expect(
      CompressCardActions.specs(for: alreadyStatus).map(\.id)
        == ["compressAgain", "compression", "reveal", "copy", "open"])
    #expect(CompressCardActions.canRecompress(card: already, status: alreadyStatus))
    #expect(
      CompressCardActions.isEnabled(
        CompressCardActions.compression, card: already, status: alreadyStatus))

    // Skipped: notSmaller
    let notSmallerRes = makeResult(.skipped(.compressor(.notSmaller)))
    let notSmaller = CompressZoneModel.Card(
      original: source, phase: .done(notSmallerRes), originalBytes: 500_000, result: notSmallerRes)
    let notSmallerStatus = cardStatus(notSmaller)
    #expect(
      CompressCardActions.specs(for: notSmallerStatus).map(\.id)
        == ["restore", "compression", "reveal", "copy", "open"])
    #expect(CompressCardActions.canRecompress(card: notSmaller, status: notSmallerStatus))

    // Restored with backup
    let restored = CompressZoneModel.Card(
      original: source, phase: .restored, originalBytes: 500_000, result: compressedRes)
    let restoredStatus = cardStatus(restored)
    #expect(
      CompressCardActions.specs(for: restoredStatus).map(\.id)
        == ["compressAgain", "compression", "reveal", "copy", "open"])
    #expect(CompressCardActions.canRecompress(card: restored, status: restoredStatus))

    // Not restored -> excludes compression
    let notRestored = CompressZoneModel.Card(
      original: source, phase: .notRestored(.outputChanged), originalBytes: 500_000,
      result: compressedRes)
    let notRestoredStatus = cardStatus(notRestored)
    #expect(
      CompressCardActions.specs(for: notRestoredStatus).map(\.id)
        == ["showOriginal", "reveal", "copy", "open"])
    #expect(!CompressCardActions.canRecompress(card: notRestored, status: notRestoredStatus))

    // Failed -> reveal only
    let failedRes = makeResult(.failed("Permission denied"))
    let failed = CompressZoneModel.Card(
      original: source, phase: .done(failedRes), originalBytes: 500_000, result: failedRes)
    let failedStatus = cardStatus(failed)
    #expect(CompressCardActions.specs(for: failedStatus).map(\.id) == ["reveal"])
    #expect(!CompressCardActions.canRecompress(card: failed, status: failedStatus))

    // Pending (waiting & compressing) -> disabled
    for phase: CompressZoneModel.Card.Phase in [.receiving, .waiting, .compressing] {
      let pending = CompressZoneModel.Card(
        original: source, phase: phase, originalBytes: 500_000, result: compressedRes)
      let pendingStatus = cardStatus(pending)
      #expect(!CompressCardActions.canRecompress(card: pending, status: pendingStatus))
      #expect(
        !CompressCardActions.isEnabled(
          CompressCardActions.compression, card: pending, status: pendingStatus))
    }

    // Trashed & backupExpired -> disabled
    for phase: CompressZoneModel.Card.Phase in [.movedToTrash, .backupExpired, .notReceived] {
      let inactive = CompressZoneModel.Card(
        original: source, phase: phase, originalBytes: 500_000, result: compressedRes)
      let inactiveStatus = cardStatus(inactive)
      #expect(!CompressCardActions.canRecompress(card: inactive, status: inactiveStatus))
      #expect(
        !CompressCardActions.isEnabled(
          CompressCardActions.compression, card: inactive, status: inactiveStatus))
    }

    // Photos-only (hasNoFile) -> openPhotos only
    var photosOnly = CompressZoneModel.Card(
      original: source, phase: .done(makeResult(.compressed, photos: .added)),
      originalBytes: 500_000, origin: .photos)
    photosOnly.addsToPhotos = true
    let photosStatus = cardStatus(photosOnly)
    #expect(CompressCardActions.specs(for: photosStatus).map(\.id) == ["openPhotos"])
    #expect(!CompressCardActions.canRecompress(card: photosOnly, status: photosStatus))
  }

  // MARK: Narrow 280 pt 5-button layout verification

  @Test("Narrow 280 pt panel fits 5 action buttons in List, Compact, and Shelf without overflow")
  func narrowPanelFiveButtonLayout() async throws {
    let suite = "compress-controls-narrow-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let preferences = LocalCompressPreferences(defaults: defaults)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-narrow-controls-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let preview = CompressZonePreviewController(preferences: preferences, directory: directory)
    preview.show(.results)
    let width = DropZoneSize.widthRange.lowerBound
    #expect(width == 280)

    for layout in [DropZoneLayout.list, .compact] {
      preview.state.layout = layout
      preview.state.panelSize = CGSize(width: width, height: 900)
      let frames = await hostView(
        CompressZoneView(model: preview.model, state: preview.state, isPreview: true),
        size: CGSize(width: width, height: 900),
        expectedCards: 4)
      let cards = frames.filter { $0.key.role == .card }
      #expect(cards.count == 4, "\(layout)")
      for (part, buttons) in frames where part.role == .buttons {
        let card = try #require(frames[.init(card: part.card, role: .card)], "\(layout)")
        #expect(buttons.minX >= card.minX - 0.5, "\(layout) \(buttons) in \(card)")
        #expect(buttons.maxX <= card.maxX + 0.5, "\(layout) \(buttons) in \(card)")
        #expect(buttons.height <= DesignMetrics.dropZone.iconButtonHeight + 0.5, "\(layout) \(buttons)")
      }
    }

    // Shelf at 280 pt: 2 columns -> 125 pt cell width; verify 5-button compact actionBar fits inside cell.
    typealias M = DesignMetrics.dropZone
    let shelfWidth: CGFloat = 125
    let card = try #require(preview.model.cards.first)
    let popover = CompressCardPopoverState()
    popover.mode = .presets(card.id)
    preview.state.layout = .shelf
    preview.state.panelSize = CGSize(width: width, height: 480)
    let shelfFrames = await hostView(
      CompressShelfCell(
        card: card, model: preview.model, state: preview.state, popover: popover
      )
      .frame(width: shelfWidth),
      size: CGSize(width: shelfWidth, height: 200),
      expectedCards: 1)
    let shelfCard = try #require(shelfFrames[.init(card: card.id, role: .card)])
    let shelfBar = try #require(shelfFrames[.init(card: card.id, role: .shelfBar)])
    #expect(shelfBar.minX >= shelfCard.minX - 0.5)
    #expect(shelfBar.maxX <= shelfCard.maxX + 0.5)
    let expectedMaxBar =
      5 * M.compactFiveButtonGlyphWidth + 4 * M.imagePillButtonGap + 2 * M.imagePillPadding
      + 2 * M.imagePillInset
    #expect(expectedMaxBar <= shelfWidth)
    #expect(shelfBar.width <= shelfWidth + 0.5)
  }

  // MARK: Helpers

  private func hostView(_ view: some View, size: CGSize, expectedCards: Int) async
    -> [DropZoneLayoutKey.Part: CGRect]
  {
    let box = LayoutFramesBox()
    let root = view
      .frame(width: size.width, height: size.height)
      .coordinateSpace(name: DropZoneView.space)
      .onPreferenceChange(DropZoneLayoutKey.self) { frames in
        MainActor.assumeIsolated { box.frames = frames }
      }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: root)
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    await waitUntil(timeout: 3) {
      box.frames.filter { $0.key.role == .card }.count >= expectedCards
    }
    try? await Task.sleep(nanoseconds: 250_000_000)
    return box.frames
  }

  private func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

@MainActor
private final class Box {
  let root: URL
  let images: URL
  let originals: URL
  let trash: URL
  let preferences: LocalCompressPreferences

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("pinax-compress-card-controls-\(UUID().uuidString)", isDirectory: true)
    images = root.appendingPathComponent("images", isDirectory: true)
    originals = root.appendingPathComponent("Originals", isDirectory: true)
    trash = root.appendingPathComponent("Trash", isDirectory: true)
    for folder in [images, originals, trash] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let suite = "compress-card-controls-\(UUID().uuidString)"
    preferences = LocalCompressPreferences(defaults: UserDefaults(suiteName: suite)!)
  }

  var store: LocalBackupStore { LocalBackupStore(root: originals) }

  func model() -> CompressZoneModel {
    let trash = self.trash
    let compressor = LocalCompressor(store: store) { url in
      try FileManager.default.moveItem(
        at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }
    let model = CompressZoneModel(preferences: preferences, compressor: compressor)
    model.fileRevealer = { _ in }
    model.fileOpener = { _ in }
    model.fileCopier = { _ in }
    return model
  }

  func photo(
    _ name: String, seed: UInt64, type: UTType = .jpeg, width: Int = 1200, height: Int = 900,
    jpegQuality: Double = 1.0
  ) throws -> URL {
    let url = images.appendingPathComponent(name)
    var state = seed &* 6_364_136_223_846_793_005 &+ 1
    func next() -> UInt8 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 56)
    }
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let offset = (y * width + x) * 4
        pixels[offset] = UInt8((x * 255) / width) &+ next() / 16
        pixels[offset + 1] = UInt8((y * 255) / height) &+ next() / 16
        pixels[offset + 2] = UInt8(((x + y) * 127) / (width + height)) &+ next() / 16
      }
    }
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
}

@MainActor
private final class LayoutFramesBox {
  var frames: [DropZoneLayoutKey.Part: CGRect] = [:]
}

import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.setup

/// Import PicGo Gallery: optional step between saving a PicGo backend and
/// creating the first project, inside the same setup sheet.
struct FirstRunPicGoGalleryView: View {
  @ObservedObject var flow: FirstRunModel
  let added: FirstRunModel.AddedBackend

  private var state: PicGoGalleryState {
    flow.picGoGallery ?? PicGoGalleryState(source: flow.defaultPicGoGallerySource)
  }

  private var nextTitle: String {
    added.hasExistingProjects ? "Done" : "Continue"
  }

  private var fileSubtitle: String {
    if state.source == flow.defaultPicGoGallerySource {
      return SetupCopy.picGoGalleryDefaultSubtitle
    }
    return (state.source.path as NSString).abbreviatingWithTildeInPath
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.spacing) {
      HStack(spacing: DesignMetrics.spacing.s) {
        SetupMark.passed
        Text("\(added.slug) added")
          .pinaxSecondary()
      }
      SetupTitle(title: SetupCopy.picGoGalleryTitle, subtitle: SetupCopy.picGoGallerySubtitle)
      SetupCard {
        SettingsRow(state.source.lastPathComponent, subtitle: fileSubtitle) {
          Button("Choose…") { flow.choosePicGoGallery() }
            .disabled(state.isImporting || state.isDone)
        }
        .help(state.source.path)
      }
      phaseCard
      if showsFootnote {
        Text(SetupCopy.picGoGalleryFootnote)
          .pinaxSecondary()
          .padding(.leading, Metrics.noteInset)
      }
      buttons
    }
    .onExitCommand {
      guard !flow.isImportingPicGo else { return }
      switch state.phase {
      case .done:
        flow.continueAfterPicGoGallery()
      case let .ready(result) where result.imported == 0:
        flow.continueAfterPicGoGallery()
      default:
        flow.skipPicGoGallery()
      }
    }
  }

  private var showsFootnote: Bool {
    switch state.phase {
    case .checking, .ready, .importing: return true
    case .done, .readError, .importError: return false
    }
  }

  @ViewBuilder
  private var phaseCard: some View {
    switch state.phase {
    case let .checking(progress):
      let completed = progress?.completed ?? 0
      let total = progress?.total ?? 0
      let title =
        total > 0
        ? "Checking \(total) \(total == 1 ? "record" : "records")…"
        : "Checking gallery…"
      progressCard(title: title, completed: completed, total: total)

    case let .ready(result):
      summaryCard(result)

    case let .importing(progress, expectedTotal):
      let total = progress?.total ?? expectedTotal
      let completed = progress?.completed ?? 0
      progressCard(title: "Importing…", completed: completed, total: total)

    case let .done(result):
      SetupCard {
        statusRow(
          mark: AnyView(SetupMark.passed),
          title: "\(result.imported) \(result.imported == 1 ? "image" : "images") imported",
          subtitle: result.skipped.isEmpty
            ? "The run is in Activity."
            : "\(result.skipped.count) skipped. The run is in Activity.")
      }

    case let .readError(message):
      SetupCard {
        statusRow(
          mark: AnyView(
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(PinaxPalette.Status.failure)),
          title: "Can’t read \(state.source.lastPathComponent)",
          subtitle: message)
      }

    case let .importError(message, _):
      SetupCard {
        statusRow(
          mark: AnyView(
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(PinaxPalette.Status.failure)),
          title: "Import failed",
          subtitle: message)
      }
    }
  }

  private func progressCard(title: String, completed: Int, total: Int) -> some View {
    let fraction = total > 0 ? min(1, max(0, Double(completed) / Double(total))) : 0
    return SetupCard {
      VStack(alignment: .leading, spacing: DesignMetrics.spacing.s) {
        HStack(spacing: DesignMetrics.spacing.s) {
          ProgressView()
            .controlSize(.small)
          Text(title)
          Spacer()
          if total > 0 {
            Text("\(completed) of \(total)")
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        }
        SetupProgressBar(fraction: fraction)
      }
      .padding(.vertical, DesignMetrics.spacing.m)
      .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    }
  }

  private func summaryCard(_ result: PicGoImportResult) -> some View {
    let skippedGroups = PicGoSkippedGroup.groups(from: result.skipped, publicURL: added.publicURL)
    return SetupCard {
      SettingsRow(
        "To import",
        subtitle: "From \(result.recordsRead) PicGo \(result.recordsRead == 1 ? "record" : "records")"
      ) {
        countText(result.imported)
      }
      if result.duplicateSourceRecords > 0 {
        SettingsRowDivider()
        SettingsRow("Duplicates in PicGo", subtitle: "Each image is imported once.") {
          countText(result.duplicateSourceRecords)
        }
      }
      if result.alreadyPresent > 0 {
        SettingsRowDivider()
        SettingsRow("Already in Pinax") {
          countText(result.alreadyPresent)
        }
      }
      if !skippedGroups.isEmpty {
        SettingsRowDivider()
        Button {
          flow.togglePicGoSkippedExpanded()
        } label: {
          SettingsRow("Skipped") {
            HStack(spacing: DesignMetrics.spacing.s) {
              countText(result.skipped.count)
              Image(systemName: state.isSkippedExpanded ? "chevron.down" : "chevron.right")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          state.isSkippedExpanded
            ? "Hide \(result.skipped.count) skipped"
            : "Show \(result.skipped.count) skipped")
        if state.isSkippedExpanded {
          ForEach(skippedGroups) { group in
            SettingsRowDivider()
            SettingsRow(group.title, subtitle: group.subtitle) {
              countText(group.count)
            }
          }
        }
      }
    }
  }

  private func statusRow(mark: AnyView, title: String, subtitle: String) -> some View {
    HStack(spacing: DesignMetrics.settings.rowSpacing) {
      mark
        .frame(width: Metrics.markSize, height: Metrics.markSize)
        .accessibilityHidden(true)
      SettingsRowLabel(title: title, subtitle: subtitle)
    }
    .padding(.vertical, DesignMetrics.settings.rowVerticalPadding)
    .padding(.horizontal, DesignMetrics.settings.rowHorizontalPadding)
    .frame(
      maxWidth: .infinity, minHeight: DesignMetrics.settings.rowMinHeight, alignment: .leading)
  }

  private func countText(_ count: Int) -> some View {
    Text("\(count)")
      .monospacedDigit()
      .foregroundStyle(.secondary)
  }

  @ViewBuilder
  private var buttons: some View {
    HStack {
      Spacer()
      switch state.phase {
      case .checking:
        Button("Skip") { flow.skipPicGoGallery() }
          .keyboardShortcut(.cancelAction)
        Button("Import") {}
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .disabled(true)

      case let .ready(result):
        if result.imported > 0 {
          Button("Skip") { flow.skipPicGoGallery() }
            .keyboardShortcut(.cancelAction)
          Button(importButtonTitle(result.imported)) { flow.startPicGoImport() }
            .buttonStyle(.borderedProminent)
            .tint(PinaxPalette.accentFill)
            .keyboardShortcut(.defaultAction)
        } else {
          Button(nextTitle) { flow.continueAfterPicGoGallery() }
            .buttonStyle(.borderedProminent)
            .tint(PinaxPalette.accentFill)
            .keyboardShortcut(.defaultAction)
        }

      case let .importing(_, expectedTotal):
        Button("Skip") {}
          .disabled(true)
        Button(importButtonTitle(expectedTotal)) {}
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .disabled(true)

      case .done:
        Button(nextTitle) { flow.continueAfterPicGoGallery() }
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .keyboardShortcut(.defaultAction)

      case .readError, .importError:
        Button("Skip") { flow.skipPicGoGallery() }
          .keyboardShortcut(.cancelAction)
        Button("Try Again") { flow.retryPicGoGallery() }
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .keyboardShortcut(.defaultAction)
      }
    }
  }

  private func importButtonTitle(_ count: Int) -> String {
    "Import \(count) \(count == 1 ? "Image" : "Images")"
  }
}

private struct SetupProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { proxy in
      let width = max(0, min(1, fraction)) * proxy.size.width
      ZStack(alignment: .leading) {
        Capsule()
          .fill(PinaxPalette.Settings.chip)
        Capsule()
          .fill(PinaxPalette.accentFill)
          .frame(width: width)
      }
    }
    .frame(height: 5)
  }
}

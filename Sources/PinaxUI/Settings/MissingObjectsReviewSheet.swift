import AppKit
import CatalogCore
import SwiftUI

/// Review sheet for Settings ▸ Backends ▸ Tools ▸ Missing objects.
struct MissingObjectsReviewSheet: View {
  @ObservedObject var model: MissingObjectsModel
  let report: MissingObjectsReport
  let backendSlug: String

  static let width: CGFloat = 560
  static let summaryRowHeight: CGFloat = 46
  static let listRowHeight: CGFloat = 40
  static let sectionMaxHeight: CGFloat = 240
  static let cardHorizontalInset: CGFloat = 14
  static let summaryDividerInset: CGFloat = 50

  @State private var isRemovableExpanded = true
  @State private var isSkippedExpanded = true
  @State private var isUnverifiedExpanded = true
  @State private var expandedUsedIDs: Set<Int64> = []
  @State private var didCopyPaths = false

  var content: MissingObjectsReviewContent {
    .make(report: report)
  }

  var body: some View {
    let content = content
    VStack(alignment: .leading, spacing: 0) {
      // Header
      Text(content.title)
        .font(.system(size: 20, weight: .bold))
        .fixedSize(horizontal: false, vertical: true)

      Text(content.subtitle)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 10)

      // Summary card
      summaryCard(content)
        .padding(.top, 18)

      // Section A: Will be removed from library
      if !report.removable.isEmpty {
        removableSection
          .padding(.top, 20)
      }

      // Section B: Skipped, still used in documents
      if !report.skippedUsed.isEmpty {
        skippedUsedSection(content)
          .padding(.top, 20)
      }

      // Section C: Could not verify
      if !report.unverified.isEmpty {
        unverifiedSection
          .padding(.top, 20)
      }

      // Removal error (if any)
      if let error = model.removalError {
        HStack(alignment: .firstTextBaseline, spacing: DesignMetrics.spacing.s) {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(PinaxPalette.red)
          Text(error)
            .pinaxSecondary()
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, DesignMetrics.spacing.m)
      }

      // Footer
      footer(content)
        .padding(.top, 24)
    }
    .padding(.top, 26)
    .padding(.horizontal, 24)
    .padding(.bottom, 22)
    .frame(width: Self.width)
    .onExitCommand { model.dismissReview() }
  }

  // MARK: - Summary Card

  private func summaryCard(_ content: MissingObjectsReviewContent) -> some View {
    VStack(spacing: 0) {
      summaryRow(
        icon: "cylinder",
        iconColor: MissingObjectsColors.bucketIcon,
        label: "Bucket",
        isFirst: true
      ) {
        HStack(spacing: 8) {
          Text(content.bucket)
            .font(.system(size: 14))
            .lineLimit(1)
            .truncationMode(.middle)
          Text(content.backendSlug)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(MissingObjectsColors.archivedChipText)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
              MissingObjectsColors.archivedChipFill,
              in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
        }
      }

      summaryRow(
        icon: "minus",
        iconColor: MissingObjectsColors.removeIcon,
        label: "Will remove",
        isFirst: false
      ) {
        if report.removable.isEmpty {
          Text("None")
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
        } else {
          HStack(spacing: 8) {
            countText(report.removable.count, singular: "record")
              .font(.system(size: 14))
            if let detail = content.willRemoveDetail {
              Text("|")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
              Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
          }
        }
      }

      if !report.skippedUsed.isEmpty {
        summaryRow(
          icon: "exclamationmark",
          iconColor: MissingObjectsColors.warningIcon,
          label: "Skipped, still used",
          isFirst: false
        ) {
          HStack(spacing: 8) {
            countText(report.skippedUsed.count, singular: "record")
              .font(.system(size: 14))
              .foregroundStyle(MissingObjectsColors.warningText)
            Text("|")
              .font(.system(size: 13))
              .foregroundStyle(.tertiary)
            countText(report.affectedFileCount, singular: "file")
              .font(.system(size: 14))
              .foregroundStyle(MissingObjectsColors.warningText)
          }
        }
      }

      if !report.unverified.isEmpty {
        summaryRow(
          icon: "questionmark",
          iconColor: MissingObjectsColors.unverifiedIcon,
          label: "Could not verify",
          isFirst: false
        ) {
          Text(PinaxFormat.count(report.unverified.count, singular: "record"))
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
    }
    .padding(.vertical, 2)
    .background(PinaxPalette.band, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func summaryRow<Trailing: View>(
    icon: String,
    iconColor: Color,
    label: String,
    isFirst: Bool,
    @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    VStack(spacing: 0) {
      if !isFirst {
        Divider()
          .padding(.leading, Self.summaryDividerInset)
      }
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(iconColor)
            .frame(width: 24, height: 24)
          Image(systemName: icon)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
        }
        Text(label)
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
        Spacer(minLength: DesignMetrics.spacing.m)
        trailing()
      }
      .padding(.horizontal, Self.cardHorizontalInset)
      .frame(height: Self.summaryRowHeight)
    }
  }

  private func countText(_ count: Int, singular: String) -> Text {
    let noun = count == 1 ? singular : "\(singular)s"
    return Text(count.formatted()).bold().monospacedDigit() + Text(" \(noun)")
  }

  // MARK: - Section A: Will Be Removed

  private var removableSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(
        title: "WILL BE REMOVED FROM LIBRARY · \(report.removable.count.formatted())",
        isExpanded: $isRemovableExpanded
      )

      if isRemovableExpanded {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(Array(report.removable.enumerated()), id: \.element.id) { index, record in
              if index > 0 {
                Divider()
                  .padding(.leading, Self.cardHorizontalInset)
              }
              HStack(spacing: 10) {
                coloredKeyText(record.key)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .help(record.key)

                statusPill(for: record.kind)

                Text(PinaxFormat.fileSize(record.byteSize))
                  .font(.system(size: 12))
                  .foregroundStyle(.secondary)
                  .monospacedDigit()
                  .frame(width: 56, alignment: .trailing)
              }
              .padding(.horizontal, Self.cardHorizontalInset)
              .frame(height: Self.listRowHeight)
            }
          }
        }
        .frame(maxHeight: Self.sectionMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(PinaxPalette.band, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }
  }

  private func statusPill(for kind: MissingRemovableRecord.Kind) -> some View {
    let label = MissingObjectsReviewContent.statusBadge(for: kind)
    let (fill, ink): (Color, Color) =
      switch kind {
      case .asset(_, .archived):
        (MissingObjectsColors.archivedChipFill, MissingObjectsColors.archivedChipText)
      case .asset(_, .active):
        (MissingObjectsColors.activeChipFill, MissingObjectsColors.activeChipText)
      case .pendingDeletion:
        (MissingObjectsColors.pendingChipFill, MissingObjectsColors.pendingChipText)
      }
    return Text(label)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(ink)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      .fixedSize()
  }

  // MARK: - Section B: Skipped, Still Used

  private func skippedUsedSection(_ content: MissingObjectsReviewContent) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Button {
          withAnimation(.easeInOut(duration: 0.15)) {
            isSkippedExpanded.toggle()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: isSkippedExpanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 10)
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 11))
              .foregroundStyle(MissingObjectsColors.warningIcon)
            Text("SKIPPED, STILL USED IN DOCUMENTS · \(report.skippedUsed.count.formatted())")
              .font(.system(size: 11, weight: .semibold))
              .tracking(0.5)
              .foregroundStyle(.secondary)
          }
        }
        .buttonStyle(.plain)

        Spacer()

        Button(didCopyPaths ? "Copied" : "Copy Paths") {
          copyAffectedPaths(content.copyPathsText)
        }
        .controlSize(.small)
        .disabled(content.copyPathsText.isEmpty)
      }
      .padding(.leading, 2)

      if isSkippedExpanded {
        VStack(alignment: .leading, spacing: 0) {
          if !content.isNothingToRemove {
            Text(
              "These files are gone, but your documents still link to them. Pinax keeps the records until you fix those links."
            )
            .font(.system(size: 12))
            .foregroundStyle(MissingObjectsColors.warningBodyText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.cardHorizontalInset)
            .padding(.vertical, 11)

            Rectangle()
              .fill(MissingObjectsColors.warningDivider)
              .frame(height: 1)
          }

          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(Array(report.skippedUsed.enumerated()), id: \.element.id) { index, record in
                if index > 0 {
                  Rectangle()
                    .fill(MissingObjectsColors.warningDivider)
                    .frame(height: 1)
                }
                usedRecordGroup(record)
              }
            }
            .padding(.horizontal, Self.cardHorizontalInset)
            .padding(.top, 4)
            .padding(.bottom, 8)
          }
          .frame(maxHeight: Self.sectionMaxHeight)
          .fixedSize(horizontal: false, vertical: true)
        }
        .background(
          MissingObjectsColors.warningSurface,
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(MissingObjectsColors.warningBorder, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }
  }

  private func usedRecordGroup(_ record: MissingUsedRecord) -> some View {
    let isExpanded = expandedUsedIDs.contains(record.assetID)
    let split = MissingObjectsReviewContent.visibleReferences(
      record.references,
      expanded: isExpanded
    )

    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 10) {
        coloredKeyText(record.key)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .help(record.key)

        Text(PinaxFormat.count(record.fileCount, singular: "file"))
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(MissingObjectsColors.warningChipText)
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(
            MissingObjectsColors.warningChipFill,
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
          )
          .fixedSize()
      }
      .frame(height: 26)

      HStack(alignment: .top, spacing: 0) {
        Rectangle()
          .fill(MissingObjectsColors.warningIndentRule)
          .frame(width: 1)
          .padding(.leading, 14)

        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(split.visible.enumerated()), id: \.offset) { _, ref in
            HStack(spacing: 7) {
              Image(systemName: "doc")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 11)
              Text(ref.displayPath)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(ref.displayPath)
              Spacer(minLength: DesignMetrics.spacing.s)
              if let line = ref.line {
                Text("L\(line)")
                  .font(.system(size: 11))
                  .foregroundStyle(.secondary)
                  .monospacedDigit()
                  .padding(.horizontal, 5)
                  .padding(.vertical, 1)
                  .background(
                    MissingObjectsColors.lineChipFill,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                  )
              }
            }
            .frame(height: 22)
          }

          if split.hiddenCount > 0 {
            Button("and \(split.hiddenCount.formatted()) more") {
              expandedUsedIDs.insert(record.assetID)
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(PinaxPalette.accent)
            .padding(.leading, 18)
            .frame(height: 22, alignment: .leading)
          }
        }
        .padding(.leading, 12)
      }
    }
    .padding(.vertical, 6)
  }

  // MARK: - Section C: Could Not Verify

  private var unverifiedSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        sectionHeader(
          title: "COULD NOT VERIFY · \(report.unverified.count.formatted())",
          isExpanded: $isUnverifiedExpanded
        )
        Spacer()
        Text("Left as is")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }

      if isUnverifiedExpanded {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(Array(report.unverified.enumerated()), id: \.element.id) { index, record in
              if index > 0 {
                Divider()
                  .padding(.leading, Self.cardHorizontalInset)
              }
              HStack(spacing: 10) {
                coloredKeyText(record.key)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .help(record.key)

                Text(record.errorSummary)
                  .font(.system(size: 12))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              .padding(.horizontal, Self.cardHorizontalInset)
              .frame(height: Self.listRowHeight)
            }
          }
        }
        .frame(maxHeight: Self.sectionMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(PinaxPalette.band, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }
  }

  // MARK: - Footer

  private func footer(_ content: MissingObjectsReviewContent) -> some View {
    HStack(spacing: 10) {
      Button("Check Again") {
        Task { await model.check(backendSlug: backendSlug) }
      }
      .disabled(model.isRemoving)

      Spacer()

      if let removeTitle = content.removeButtonTitle {
        Button("Cancel") {
          model.dismissReview()
        }
        .keyboardShortcut(.cancelAction)
        .disabled(model.isRemoving)

        Button(removeTitle) {
          Task { await model.removeMissing() }
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
        .disabled(model.isRemoving)
      } else {
        Button("Done") {
          model.dismissReview()
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .tint(PinaxPalette.accentFill)
      }
    }
  }

  // MARK: - Helpers

  private func sectionHeader(title: String, isExpanded: Binding<Bool>) -> some View {
    Button {
      withAnimation(.easeInOut(duration: 0.15)) {
        isExpanded.wrappedValue.toggle()
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 10)
        Text(title)
          .font(.system(size: 11, weight: .semibold))
          .tracking(0.5)
          .foregroundStyle(.secondary)
      }
    }
    .buttonStyle(.plain)
    .padding(.leading, 2)
  }

  /// Renders a bucket key with faint directory & extension, primary stem, and
  /// teal trailing hash — matching `ExternalMigrationConfirmation.keySegments`.
  private func coloredKeyText(_ key: String) -> Text {
    let segments = ExternalMigrationConfirmation.keySegments(key)
    var combined = Text("")
    for segment in segments {
      let color: Color =
        switch segment.style {
        case .faint: .secondary
        case .hash: MissingObjectsColors.keyHash
        default: .primary
        }
      combined =
        combined
        + Text(segment.text)
        .font(.system(size: 12, design: .monospaced))
        .foregroundColor(color)
    }
    return combined
  }

  private func copyAffectedPaths(_ text: String) {
    guard !text.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    didCopyPaths = true
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      didCopyPaths = false
    }
  }
}

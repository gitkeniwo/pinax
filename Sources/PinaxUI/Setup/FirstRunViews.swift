import CatalogCore
import SwiftUI

private typealias Metrics = DesignMetrics.setup

/// No Bucket Connected, in place of No Assets while there is no backend.
struct NoBucketState: View {
  @ObservedObject var model: GalleryModel
  @ObservedObject var flow: FirstRunModel

  /// Only while the catalog is empty: a restore replaces what is in it.
  var showsRestore: Bool { model.showsCatalogRestore }
  var showsOpenLibrary: Bool { model.onOpenLibrary != nil }
  var showsPicGo: Bool { flow.picGoConfig != nil }

  /// The Restore button's action: the one restore every entry calls.
  var restoreAction: () async -> Void {
    { [model] in await model.requestRestore() }
  }

  var body: some View {
    ContentUnavailableView(.noBucket) {
      VStack(spacing: Metrics.startButtonSpacing) {
        button("Connect a Bucket…") { flow.connect() }
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .keyboardShortcut(.defaultAction)
        if showsRestore {
          button("Restore from Backup…") { Task { await restoreAction() } }
        }
        if showsOpenLibrary {
          button("Open Library…") { model.onOpenLibrary?() }
        }
        if showsPicGo {
          button("Import from PicGo…") { flow.importFromPicGo() }
        }
      }
      .frame(width: Metrics.startButtonWidth)
    }
    .task { await flow.lookForPicGo() }
  }

  private func button(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).frame(maxWidth: .infinity)
    }
  }
}

/// The flow's pages after Start, in one sheet on the main window.
struct FirstRunView: View {
  @ObservedObject var flow: FirstRunModel
  @ObservedObject var setup: BackendSetupModel
  /// Keeps the last page drawn while the sheet animates closed after `stage`
  /// returns to `.start`.
  @State private var lastStage: FirstRunModel.Stage

  init(flow: FirstRunModel) {
    self.flow = flow
    self.setup = flow.setup
    self._lastStage = State(initialValue: flow.stage)
  }

  private var shownStage: FirstRunModel.Stage {
    flow.stage == .start ? lastStage : flow.stage
  }

  var body: some View {
    Group {
      switch shownStage {
      case .start:
        EmptyView()
      case .connect:
        BackendSetupView(
          setup: setup,
          title: setup.isFromPicGo ? SetupCopy.importFromPicGoTitle : SetupCopy.connectTitle
        ) { flow.cancel() }
      case let .picGoGallery(added):
        FirstRunPicGoGalleryView(flow: flow, added: added)
      case let .project(added):
        FirstProjectView(flow: flow, added: added)
      }
    }
    .animation(nil, value: shownStage)
    .padding(Metrics.sheetPadding)
    .frame(width: Metrics.sheetWidth)
    .interactiveDismissDisabled(flow.isBusy)
    .onChange(of: flow.stage) { _, newStage in
      if newStage != .start { lastStage = newStage }
    }
  }
}

/// Create a Project: optional, after the first backend.
struct FirstProjectView: View {
  @ObservedObject var flow: FirstRunModel
  let added: FirstRunModel.AddedBackend
  @FocusState private var isNameFocused: Bool
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.spacing) {
      HStack(spacing: DesignMetrics.spacing.s) {
        SetupMark.passed
        Text("\(added.slug) added")
          .pinaxSecondary()
      }
      SetupTitle(title: "Create a Project", subtitle: "Optional. Projects group your uploads.")
      SetupCard {
        SetupFieldRow {
          Text("Name")
        } field: {
          TextField("Name", text: $flow.projectName, prompt: Text(""))
            .focused($isNameFocused)
        }
        SettingsRowDivider()
        SetupFieldRow {
          Text("Key prefix")
        } field: {
          TextField("Key prefix", text: $flow.projectKeyPrefix, prompt: Text("none"))
            .autocorrectionDisabled()
        }
      }
      if let projectError = flow.projectError {
        Text(projectError)
          .pinaxBody()
          .pinaxError()
          .fixedSize(horizontal: false, vertical: true)
      }
      if added.hasImages && !added.didImportPicGo {
        SetupCard {
          SettingsRow(
            SetupCopy.bucketHasImages,
            subtitle: added.isFromPicGo ? SetupCopy.picGoHint : SetupCopy.reindexHint
          ) {
            Button("Open Settings…") {
              flow.showBackend()
              openSettings()
            }
          }
        }
      }
      HStack {
        Spacer()
        Button("Skip") { flow.skipProject() }
          .keyboardShortcut(.cancelAction)
        Button("Create Project") { Task { await flow.submitProject() } }
          .buttonStyle(.borderedProminent)
          .tint(PinaxPalette.accentFill)
          .keyboardShortcut(.defaultAction)
          .disabled(!flow.canCreateProject)
      }
    }
    .disabled(flow.isCreatingProject)
    .task { isNameFocused = true }
  }
}

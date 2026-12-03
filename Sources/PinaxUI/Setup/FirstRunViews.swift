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

/// The flow's pages after Start, over the whole content area.
struct FirstRunView: View {
  @ObservedObject var flow: FirstRunModel
  @State private var viewportHeight: CGFloat = 0

  var body: some View {
    ScrollView {
      Group {
        switch flow.stage {
        case .start:
          EmptyView()
        case .connect:
          BackendSetupView(
            setup: flow.setup, title: SetupCopy.connectTitle, cancelTitle: "Back",
            cancel: { flow.backToStart() })
        case let .project(added):
          FirstProjectView(flow: flow, added: added)
        }
      }
      .frame(maxWidth: Metrics.columnWidth)
      .padding(Metrics.columnInset)
      .frame(maxWidth: .infinity, minHeight: viewportHeight)
    }
    .scrollBounceBehavior(.basedOnSize)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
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
      SettingsGroup {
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
      if added.hasImages {
        SettingsGroup {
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
          .keyboardShortcut(.defaultAction)
          .disabled(!flow.canCreateProject)
      }
    }
    .disabled(flow.isCreatingProject)
    .task { isNameFocused = true }
  }
}

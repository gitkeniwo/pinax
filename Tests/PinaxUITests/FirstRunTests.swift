import AppKit
import CatalogCore
import GRDB
import SwiftUI
import Testing

@testable import PinaxUI

/// The first-run flow as the app wires it: an empty catalog, a stand-in
/// Keychain and a check that answers when the test says so.
@MainActor
@Suite struct FirstRunTests {
  private struct Fixture {
    let app: PinaxAppModel
    let database: DatabasePool
    let service: StubBackendSetup
    let keychain: MemoryKeychain
    let gallery: GalleryModel
    let flow: FirstRunModel
    let zone: DropZoneModel
  }

  private func withApp(
    empty: Bool = true, project: Bool = false, _ body: (Fixture) async throws -> Void
  ) async throws {
    let (database, directory) = try makeUITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }
    if empty {
      try await database.write { db in
        try db.execute(sql: "DELETE FROM project; DELETE FROM backend")
        if project {
          try db.execute(
            sql: """
              INSERT INTO project (slug, name, key_prefix, created_at, updated_at)
              VALUES ('old', 'Old', '', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
              """)
        }
      }
    }
    let suite = "pinaxui-firstrun-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let keychain = MemoryKeychain()
    let service = StubBackendSetup(database: database, keychain: keychain)
    let config = try picGoConfig(endpoint: "https://abc.r2.cloudflarestorage.com")
    let app = PinaxAppModel(
      dockIcon: inertDockIcon, defaults: defaults, databaseOpener: { database },
      credentialExists: { _ in true }, keychain: keychain, backendSetup: { _ in service },
      loadPicGoConfig: { config })
    await app.start()
    let gallery = try #require(app.gallery)
    try await body(
      Fixture(
        app: app, database: database, service: service, keychain: keychain, gallery: gallery,
        flow: try #require(gallery.firstRun), zone: try #require(app.dropZone?.model)))
  }

  private func addBackend(_ fixture: Fixture, hasImages: Bool = true) async {
    let setup = fixture.flow.setup
    fillSetupForm(setup)
    setup.startCheck()
    await waitForSetup { fixture.service.connections.count == 1 }
    fixture.service.finish(.passing(hasImages: hasImages))
    await waitForSetup { setup.report != nil }
    await setup.add()
  }

  @Test("The app knows at launch whether there is a backend, without reading a key")
  func launch() async throws {
    try await withApp { fixture in
      #expect(fixture.app.backendPresence == .none)
      #expect(fixture.gallery.backendPresence == .none)
      #expect(!fixture.zone.hasBackend)
      #expect(MenuBarSummary(app: fixture.app, clipboard: nil).isFirstRun)
    }
    try await withApp(empty: false) { fixture in
      #expect(fixture.app.backendPresence == .some)
      #expect(fixture.zone.hasBackend)
      #expect(!MenuBarSummary(app: fixture.app, clipboard: nil).isFirstRun)
      #expect(fixture.keychain.loads == 0)
      fixture.flow.connect()
      #expect(fixture.flow.stage == .start)
    }
  }

  @Test("Connect, check, add, then a first project that becomes the current one")
  func wholeFlow() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      #expect(fixture.gallery.isSettingUp)
      await addBackend(fixture)
      #expect(
        fixture.flow.stage
          == .project(.init(slug: "blog-images", hasImages: true, isFromPicGo: false)))
      #expect(fixture.gallery.isSettingUp)
      #expect(fixture.app.backendPresence == .some)
      #expect(fixture.gallery.backendPresence == .some)
      #expect(fixture.zone.hasBackend)
      #expect(!fixture.gallery.showsCatalogRestore)

      let place = fixture.gallery.sidebarSelection
      #expect(!fixture.flow.canCreateProject)
      fixture.flow.projectName = "Travel Notes"
      await fixture.flow.submitProject()
      #expect(fixture.flow.projectError == nil)
      #expect(fixture.flow.stage == .start)
      #expect(!fixture.gallery.isSettingUp)
      #expect(fixture.gallery.sidebarSelection == place)
      #expect(fixture.app.preferences.currentProjectSlug == "travel-notes")
      #expect(fixture.zone.projects.map(\.slug) == ["travel-notes"])
      #expect(fixture.app.projectSettings?.snapshot?.rows.first?.backendSlug == "blog-images")
    }
  }

  @Test("Skip leaves the backend and no project; a catalog with projects skips the step")
  func skipping() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      await addBackend(fixture)
      fixture.flow.skipProject()
      #expect(fixture.flow.stage == .start)
      #expect(fixture.app.backendPresence == .some)
      let projects = try CatalogConfiguration.projects(in: fixture.database)
      #expect(projects.isEmpty)
    }
    try await withApp(project: true) { fixture in
      fixture.flow.connect()
      await addBackend(fixture)
      #expect(fixture.flow.stage == .start)
      #expect(fixture.app.backendPresence == .some)
    }
  }

  @Test("Choosing another place leaves the flow and clears the secret")
  func leaving() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      fillSetupForm(fixture.flow.setup)
      fixture.gallery.sidebarSelection = .archived
      #expect(fixture.flow.stage == .start)
      #expect(!fixture.gallery.isSettingUp)
      #expect(fixture.flow.setup[.secretAccessKey].isEmpty)
      #expect(fixture.flow.setup[.bucket] == "blog-images")
    }
  }

  @Test("A backend added in Settings ends the flow; removing the last one brings the first-run state back")
  func settingsStaysInStep() async throws {
    try await withApp { fixture in
      let backends = try #require(fixture.app.backends)
      fixture.flow.connect()
      backends.beginAddition()
      let setup = try #require(backends.addition)
      fillSetupForm(setup)
      setup.startCheck()
      await waitForSetup { fixture.service.connections.count == 1 }
      fixture.service.finish(.passing())
      await waitForSetup { setup.report != nil }
      await setup.add()
      #expect(backends.addition == nil)
      #expect(backends.selectedSlug == "blog-images")
      #expect(backends.details?.credentialsConfigured == true)
      #expect(fixture.flow.stage == .start)
      #expect(fixture.zone.hasBackend)

      await backends.requestDeletion(slug: "blog-images")
      await backends.confirmDeletion(try #require(backends.pendingDeletion))
      #expect(fixture.app.backendPresence == .none)
      #expect(fixture.gallery.backendPresence == .none)
      #expect(!fixture.zone.hasBackend)
      #expect(fixture.keychain.entry(ofNewBackend: "blog-images") == nil)
    }
  }

  @Test("Settings ▸ Projects without a backend: Add Backend… opens New Backend")
  func projectsWithoutABackend() async throws {
    try await withApp { fixture in
      fixture.app.addBackendInSettings()
      #expect(fixture.app.settingsTab == .backends)
      #expect(fixture.app.backends?.addition != nil)
    }
  }

  @Test("Set Up Backend… opens the main window on the form; the drop zone says there is no bucket")
  func setUpBackend() async throws {
    try await withApp { fixture in
      var opened = 0
      fixture.app.setUpBackend { opened += 1 }
      #expect(opened == 1)
      #expect(fixture.flow.stage == .connect)

      #expect(fixture.zone.onSetUpBackend != nil)
      let state = DropZoneView(model: fixture.zone).emptyStateContent
      #expect(state.title == "No Bucket Connected")
      #expect(state.destination == "Connect one to upload.")
      fixture.zone.hasBackend = true
      #expect(DropZoneView(model: fixture.zone).emptyStateContent.title == "Drop images here")
    }
  }

  @Test("Import from PicGo shows only with a config, and opens the form filled in")
  func picGo() async throws {
    try await withApp { fixture in
      let state = NoBucketState(model: fixture.gallery, flow: fixture.flow)
      #expect(state.showsRestore)
      #expect(!state.showsPicGo)
      await fixture.flow.lookForPicGo()
      #expect(state.showsPicGo)
      fixture.flow.importFromPicGo()
      #expect(fixture.flow.stage == .connect)
      #expect(fixture.flow.setup.isFromPicGo)

      // Cancelling PicGo and opening Connect a Bucket… starts a clean form.
      fixture.flow.cancel()
      fixture.flow.connect()
      #expect(fixture.flow.stage == .connect)
      #expect(!fixture.flow.setup.isFromPicGo)
      #expect(fixture.flow.setup[.endpoint].isEmpty)
      #expect(fixture.flow.setup[.bucket].isEmpty)
      #expect(fixture.flow.setup[.publicURL].isEmpty)
      #expect(fixture.flow.setup[.accessKeyID].isEmpty)
    }
  }

  @Test("Cancel clears the secret and keeps the other fields")
  func cancelClearsSecretAndKeepsOtherFields() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      fillSetupForm(fixture.flow.setup)
      fixture.flow.cancel()
      #expect(fixture.flow.stage == .start)
      #expect(!fixture.gallery.isSettingUp)
      #expect(fixture.flow.setup[.secretAccessKey].isEmpty)
      #expect(fixture.flow.setup[.endpoint] == "https://abc.r2.cloudflarestorage.com")
      #expect(fixture.flow.setup[.bucket] == "blog-images")
      #expect(fixture.flow.setup[.publicURL] == "https://img.example.com")
      #expect(fixture.flow.setup[.accessKeyID] == "AKID-SENTINEL")
    }
  }

  @Test("Dismissal is refused while saving a backend or creating a project")
  func dismissRefusedWhileSaving() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      let setup = fixture.flow.setup
      fillSetupForm(setup)
      setup.startCheck()
      await waitForSetup { fixture.service.connections.count == 1 }
      fixture.service.finish(.passing(hasImages: false))
      await waitForSetup { setup.report != nil }

      fixture.service.holdSave()
      let saveTask = Task { await setup.add() }
      await waitForSetup { setup.isSaving }
      #expect(fixture.flow.isBusy)
      fixture.flow.dismiss()
      #expect(fixture.flow.stage == .connect)
      #expect(fixture.gallery.isSettingUp)

      fixture.service.releaseSave()
      await saveTask.value
      #expect(!fixture.flow.isBusy)
      #expect(
        fixture.flow.stage
          == .project(.init(slug: "blog-images", hasImages: false, isFromPicGo: false)))
      #expect(fixture.gallery.backendPresence == .some)

      let originalCreate = try #require(fixture.flow.createProject)
      var resumeProject: CheckedContinuation<Void, Never>?
      fixture.flow.createProject = { draft in
        await withCheckedContinuation { resumeProject = $0 }
        try await originalCreate(draft)
      }
      fixture.flow.projectName = "Travel Notes"
      let projectTask = Task { await fixture.flow.submitProject() }
      await waitForSetup { fixture.flow.isCreatingProject && resumeProject != nil }
      #expect(fixture.flow.isBusy)
      fixture.flow.dismiss()
      fixture.flow.skipProject()
      #expect(fixture.gallery.isSettingUp)
      #expect(fixture.flow.stage != .start)

      resumeProject?.resume()
      await projectTask.value
      #expect(!fixture.flow.isBusy)
      #expect(fixture.flow.stage == .start)
      #expect(!fixture.gallery.isSettingUp)
    }
  }

  @Test("The sheet is 528 wide and the gallery surface keeps its size behind it")
  func layout() async throws {
    try await withApp { fixture in
      fixture.flow.connect()
      for size in [CGSize(width: 820, height: 560), CGSize(width: GalleryWidthBudget.detailMin, height: 300)] {
        let host = NSHostingController(rootView: GallerySurface(model: fixture.gallery))
        #expect(host.sizeThatFits(in: size) == size)
      }
      let firstRunSheet = NSHostingController(rootView: FirstRunView(flow: fixture.flow))
      #expect(firstRunSheet.sizeThatFits(in: CGSize(width: 2000, height: 2000)).width == 528)
      let sheet = NSHostingController(rootView: NewBackendSheet(setup: fixture.flow.setup) {})
      #expect(sheet.sizeThatFits(in: CGSize(width: 2000, height: 2000)).width == 528)
    }
  }
}

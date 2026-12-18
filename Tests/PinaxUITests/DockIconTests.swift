import AppKit
import Foundation
import ImageIO
@testable import PinaxUI
import Testing

/// Settings ▸ Appearance ▸ App Icon. The Dock icon
/// is swapped at run time only; these tests never touch `NSApp`'s icon —
/// the applier's image source and icon setter are the test's own — and use
/// their own UserDefaults suites.
@MainActor
@Suite struct DockIconTests {
  // MARK: - Preferences

  @Test("Defaults are match off and the bundle icon everywhere, the dark slot included")
  func defaults() throws {
    let store = PreferencesStore(defaults: try makeDefaults())
    #expect(store.dockIconID == "limestone")
    #expect(store.dockIconMatchesSystem == false)
    #expect(store.dockIconLightID == nil)
    #expect(store.effectiveDockIconLightID == "limestone")
    #expect(store.dockIconDarkID == "limestone")
  }

  @Test("Every field survives a relaunch")
  func roundTrip() throws {
    let defaults = try makeDefaults()
    let first = PreferencesStore(defaults: defaults)
    first.dockIconID = "ivory-glyph"
    first.dockIconMatchesSystem = true
    first.dockIconLightID = "limestone-spotlight"
    first.dockIconDarkID = "museum-spotlight"

    let second = PreferencesStore(defaults: defaults)
    #expect(second.dockIconID == "ivory-glyph")
    #expect(second.dockIconMatchesSystem == true)
    #expect(second.dockIconLightID == "limestone-spotlight")
    #expect(second.dockIconDarkID == "museum-spotlight")
  }

  @Test("The first time Match System Appearance is turned on, Light takes the current icon and Dark Linenas")
  func firstMatchSeedsTheSlots() throws {
    let defaults = try makeDefaults()
    let store = PreferencesStore(defaults: defaults)
    store.dockIconID = "ivory-glyph"
    store.dockIconMatchesSystem = true
    #expect(store.dockIconLightID == "ivory-glyph")
    #expect(store.dockIconDarkID == "limestone")
    #expect(PreferencesStore(defaults: defaults).dockIconLightID == "ivory-glyph")

    // Only the first time: a Light chosen since stays when the icon changes.
    store.dockIconMatchesSystem = false
    store.dockIconID = "limestone-spotlight"
    store.dockIconMatchesSystem = true
    #expect(store.dockIconLightID == "ivory-glyph")
  }

  @Test("A stored id that is no longer offered reads as that slot's default")
  func unknownIDsFallBack() throws {
    let defaults = try makeDefaults()
    for key in [
      "pinax.appearance.dockIcon", "pinax.appearance.dockIcon.light",
      "pinax.appearance.dockIcon.dark",
    ] {
      defaults.set("retired-icon", forKey: key)
    }
    let store = PreferencesStore(defaults: defaults)
    #expect(store.dockIconID == "limestone")
    #expect(store.dockIconLightID == nil)
    #expect(store.effectiveDockIconLightID == "limestone")
    #expect(store.dockIconDarkID == "limestone")
  }

  static let removedIDs = [
    "spotlight", "gilded-damask", "crimson-velvet", "midnight-polychrome",
    "ivory-linen", "sage-linen", "ivory-glyph-spotlight",
  ]

  @Test("The seven removed icons are in none of the three lists")
  func removedIconsAreGone() throws {
    #expect(DockIconCatalog.icons.count == 4)
    for id in Self.removedIDs {
      #expect(!DockIconCatalog.icons.contains { $0.id == id }, "\(id) in icons")
      let manifest = try String(
        contentsOf: repositoryRoot.appendingPathComponent("Design/AppIcon/dock-icons.json"),
        encoding: .utf8)
      #expect(!manifest.contains("\"\(id)\""), "\(id) in manifest")
      let set = repositoryRoot.appendingPathComponent(
        "PinaxApp/PinaxApp/Assets.xcassets/DockIcons/DockIcon-\(id).imageset")
      #expect(!FileManager.default.fileExists(atPath: set.path), "\(id) image set")
    }
  }

  @Test("With fresh preferences the single pick, and Light and Dark once Match System Appearance is on, are all Linenas")
  func freshPreferencesAreLinenasEverywhere() throws {
    let store = PreferencesStore(defaults: try makeDefaults())
    #expect(store.dockIconID == "limestone")
    store.dockIconMatchesSystem = true
    #expect(store.effectiveDockIconLightID == "limestone")
    #expect(store.dockIconDarkID == "limestone")
    for dark in [false, true] {
      #expect(
        DockIconCatalog.iconID(
          matchesSystem: true, selected: store.dockIconID, light: store.effectiveDockIconLightID,
          dark: store.dockIconDarkID, systemIsDark: dark) == "limestone")
    }
  }

  @Test("Removed ids stored in any of the three keys read as Linenas and are not written back")
  func removedStoredIDsReadAsLinenasAndStay() throws {
    let keys = [
      "pinax.appearance.dockIcon", "pinax.appearance.dockIcon.light",
      "pinax.appearance.dockIcon.dark",
    ]
    for (offset, id) in Self.removedIDs.enumerated() {
      let defaults = try makeDefaults()
      for key in keys { defaults.set(id, forKey: key) }
      defaults.set(true, forKey: "pinax.appearance.dockIcon.matchesSystem")
      let store = PreferencesStore(defaults: defaults)
      #expect(store.dockIconID == "limestone", "\(id)")
      #expect(store.effectiveDockIconLightID == "limestone", "\(id)")
      #expect(store.dockIconDarkID == "limestone", "\(id)")
      for dark in [false, true] {
        #expect(
          DockIconCatalog.iconID(
            matchesSystem: true, selected: id, light: id, dark: id, systemIsDark: dark)
            == "limestone", "\(id)")
        #expect(
          DockIconCatalog.iconID(
            matchesSystem: false, selected: id, light: id, dark: id, systemIsDark: dark)
            == "limestone", "\(id)")
      }
      // Reading changed nothing on disk, even after a second launch.
      _ = PreferencesStore(defaults: defaults)
      for key in keys { #expect(defaults.string(forKey: key) == id, "\(offset) \(key)") }
    }
  }

  // MARK: - Which icon

  @Test("(match, selected, light, dark, system dark) → icon, every combination")
  func choiceIsExhaustive() {
    let ids = DockIconCatalog.icons.map(\.id) + ["retired-icon"]
    let offered = Set(DockIconCatalog.icons.map(\.id))
    var checked = 0
    for matches in [false, true] {
      for systemIsDark in [false, true] {
        for selected in ids {
          for light in ids {
            for dark in ids {
              let chosen: String
              switch (matches, systemIsDark) {
              case (false, _): chosen = selected
              case (true, false): chosen = light
              case (true, true): chosen = dark
              }
              let expected = offered.contains(chosen) ? chosen : "limestone"
              let got = DockIconCatalog.iconID(
                matchesSystem: matches, selected: selected, light: light, dark: dark,
                systemIsDark: systemIsDark)
              #expect(got == expected, "\(matches) \(selected) \(light) \(dark) \(systemIsDark)")
              checked += 1
            }
          }
        }
      }
    }
    // Every offered icon plus one retired id, in each of the three slots.
    let n = DockIconCatalog.icons.count + 1
    #expect(checked == 2 * 2 * n * n * n)
    // Spot checks written out.
    #expect(DockIconCatalog.iconID(
      matchesSystem: false, selected: "ivory-glyph", light: "limestone-spotlight",
      dark: "museum-spotlight", systemIsDark: true) == "ivory-glyph")
    #expect(DockIconCatalog.iconID(
      matchesSystem: true, selected: "ivory-glyph", light: "limestone-spotlight",
      dark: "museum-spotlight", systemIsDark: true) == "museum-spotlight")
    #expect(DockIconCatalog.iconID(
      matchesSystem: true, selected: "ivory-glyph", light: "limestone-spotlight",
      dark: "museum-spotlight", systemIsDark: false) == "limestone-spotlight")
  }

  // MARK: - Manifest, code and asset catalog agree

  @Test("The manifest, the code's list and the asset catalog's DockIcons agree; every image is 1024 px")
  func manifestCodeAndAssetsAgree() throws {
    struct Manifest: Decodable {
      struct Icon: Decodable {
        let id: String
        let name: String
        let bundle: Bool?
      }
      let icons: [Icon]
    }
    let manifest = try JSONDecoder().decode(
      Manifest.self,
      from: Data(contentsOf: repositoryRoot.appendingPathComponent("Design/AppIcon/dock-icons.json")))
    #expect(manifest.icons.count >= 2)
    #expect(manifest.icons.map(\.id) == DockIconCatalog.icons.map(\.id))
    #expect(manifest.icons.map(\.name) == DockIconCatalog.icons.map(\.name))
    #expect(manifest.icons.map { $0.bundle ?? false } == DockIconCatalog.icons.map(\.isBundle))
    #expect(DockIconCatalog.icons.filter(\.isBundle).map(\.id) == [DockIconCatalog.bundleID])
    #expect(DockIconCatalog.icons.contains { $0.id == DockIconCatalog.darkDefaultID })

    let folder = repositoryRoot.appendingPathComponent(
      "PinaxApp/PinaxApp/Assets.xcassets/DockIcons", isDirectory: true)
    let expected = DockIconCatalog.icons.compactMap(\.assetName).map { "\($0).imageset" }
    try verifyAssetFolder(folder, expectedSetNames: expected, expectedPixels: 1024)
  }

  @Test("Every selectable icon has a 128 px preview image set in DockIconPreviews")
  func previewAssetsMatchAndAre128px() throws {
    let folder = repositoryRoot.appendingPathComponent(
      "PinaxApp/PinaxApp/Assets.xcassets/DockIconPreviews", isDirectory: true)
    let expected = DockIconCatalog.icons.compactMap(\.previewAssetName).map { "\($0).imageset" }
    try verifyAssetFolder(folder, expectedSetNames: expected, expectedPixels: 128)
  }

  @Test("DockIconPicker requests 128 px DockIconPreview assets and never the 1024 px DockIcon assets")
  func pickerUsesPreviewAssets() throws {
    let fallback = NSImage(size: NSSize(width: 32, height: 32))
    let previewsFolder = repositoryRoot.appendingPathComponent(
      "PinaxApp/PinaxApp/Assets.xcassets/DockIconPreviews", isDirectory: true)

    for icon in DockIconCatalog.icons {
      var requestedNames: [String] = []
      var fallbackCount = 0

      if icon.isBundle {
        #expect(icon.assetName == nil)
        #expect(icon.previewAssetName == nil)
        let image = DockIconPicker.thumbnail(
          for: icon,
          namedImage: { name in
            requestedNames.append(name)
            return nil
          },
          bundleIcon: {
            fallbackCount += 1
            return fallback
          })
        #expect(requestedNames.isEmpty)
        #expect(fallbackCount == 1)
        #expect(image === fallback)
        continue
      }

      let assetName = try #require(icon.assetName)
      let previewAssetName = try #require(icon.previewAssetName)
      #expect(previewAssetName == "DockIconPreview-\(icon.id)")
      #expect(previewAssetName != assetName)

      let previewPNG = previewsFolder
        .appendingPathComponent("\(previewAssetName).imageset", isDirectory: true)
        .appendingPathComponent("\(icon.id).png")
      let previewImage = try #require(NSImage(contentsOf: previewPNG))
      let rep = try #require(previewImage.representations.first)
      #expect(rep.pixelsWide == 128)
      #expect(rep.pixelsHigh == 128)

      let chosen = DockIconPicker.thumbnail(
        for: icon,
        namedImage: { name in
          requestedNames.append(name)
          return name == previewAssetName ? previewImage : nil
        },
        bundleIcon: {
          fallbackCount += 1
          return fallback
        })
      #expect(requestedNames == [previewAssetName])
      #expect(!requestedNames.contains(assetName))
      #expect(fallbackCount == 0)
      #expect(chosen === previewImage)

      let missed = DockIconPicker.thumbnail(
        for: icon,
        namedImage: { _ in nil },
        bundleIcon: {
          fallbackCount += 1
          return fallback
        })
      #expect(fallbackCount == 1)
      #expect(missed === fallback)
    }
  }

  private func verifyAssetFolder(
    _ folder: URL, expectedSetNames: [String], expectedPixels: Int
  ) throws {
    let sets = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0.hasSuffix(".imageset") }
    #expect(!expectedSetNames.isEmpty)
    #expect(Set(sets) == Set(expectedSetNames), "\(sets.sorted())")

    struct ImageSet: Decodable {
      struct Image: Decodable { let filename: String? }
      let images: [Image]
    }
    for name in expectedSetNames {
      let set = folder.appendingPathComponent(name, isDirectory: true)
      let contents = try JSONDecoder().decode(
        ImageSet.self, from: Data(contentsOf: set.appendingPathComponent("Contents.json")))
      let files = contents.images.compactMap(\.filename)
      #expect(files.count == 1, "\(name)")
      for file in files {
        #expect(file.hasSuffix(".png"), "\(name)/\(file)")
        let url = set.appendingPathComponent(file)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "\(name)/\(file)")
        let properties = try #require(
          CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == expectedPixels, "\(name)/\(file)")
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == expectedPixels, "\(name)/\(file)")
      }
    }
  }

  // MARK: - The applier

  @Test("A change applies at once; the bundle icon restores the app's own; a missing image is not a blank")
  func applierFollowsPreferences() throws {
    let store = PreferencesStore(defaults: try makeDefaults())
    var isDark = false
    var applied: [String?] = []
    // One image per id, told apart by identity.
    let images = Dictionary(
      uniqueKeysWithValues: DockIconCatalog.icons.map { ($0.id, NSImage(size: NSSize(width: 1, height: 1))) })
    let applier = DockIconApplier(
      preferences: store,
      image: { id in id == "limestone-spotlight" ? nil : images[id] },
      systemIsDark: { isDark },
      setIcon: { image in
        applied.append(image.map { image in images.first { $0.value === image }?.key ?? "<other image>" })
      })
    applier.start()
    #expect(applied == [nil])  // the bundle icon: restore, not a copy of it

    store.dockIconID = "ivory-glyph"
    #expect(applied.last == "ivory-glyph")

    // An image the app cannot find restores the app's own icon.
    store.dockIconID = "limestone-spotlight"
    #expect(applied.last == .some(nil))

    // Match System Appearance: the system's appearance decides.
    store.dockIconID = "ivory-glyph"
    store.dockIconMatchesSystem = true
    #expect(applied.last == "ivory-glyph")
    isDark = true
    applier.appearanceDidChange()
    #expect(applied.last == .some(nil))  // Dark slot defaults to the bundle icon: restore

    // The Dock tile coming back re-applies the same choice.
    let count = applied.count
    applier.reapply()
    #expect(applied.count == count + 1)
    #expect(applied.last == .some(nil))
  }

  @Test("Following the system with Light ≠ the selected icon — light shows Light, dark shows Dark")
  func lightSlotIsShown() throws {
    let store = PreferencesStore(defaults: try makeDefaults())
    store.dockIconID = "ivory-glyph"
    store.dockIconMatchesSystem = true
    store.dockIconLightID = "limestone-spotlight"
    store.dockIconDarkID = "museum-spotlight"
    var isDark = false
    var applied: [String?] = []
    let images = Dictionary(
      uniqueKeysWithValues: DockIconCatalog.icons.map { ($0.id, NSImage(size: NSSize(width: 1, height: 1))) })
    let applier = DockIconApplier(
      preferences: store,
      image: { images[$0] },
      systemIsDark: { isDark },
      setIcon: { image in
        applied.append(image.map { image in images.first { $0.value === image }?.key ?? "<other image>" })
      })
    applier.start()
    #expect(applied == ["limestone-spotlight"])
    isDark = true
    applier.appearanceDidChange()
    #expect(applied.last == "museum-spotlight")
    isDark = false
    applier.appearanceDidChange()
    #expect(applied.last == "limestone-spotlight")
  }

  // MARK: - Installed at launch

  @Test("The app model installs the applier at launch — applied once, no window hosted")
  func appInstallsTheApplierAtLaunch() throws {
    let defaults = try makeDefaults()
    let seeded = PreferencesStore(defaults: defaults)
    seeded.dockIconID = "ivory-glyph"
    seeded.dockIconMatchesSystem = true
    seeded.dockIconLightID = "limestone-spotlight"
    var setCount = 0
    let app = PinaxAppModel(
      dockIcon: { preferences in
        DockIconApplier(
          preferences: preferences, image: { _ in nil }, systemIsDark: { false },
          setIcon: { _ in setCount += 1 })
      },
      defaults: defaults)
    #expect(setCount == 1)
    #expect(app.dockIconApplier?.appliedID == "limestone-spotlight")

    // The installed applier follows the app's own preferences.
    app.preferences.dockIconMatchesSystem = false
    #expect(setCount == 2)
    #expect(app.dockIconApplier?.appliedID == "ivory-glyph")
  }

  // MARK: - Helpers

  private var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func makeDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "pinaxui-dock-icon-\(UUID().uuidString)"))
  }
}

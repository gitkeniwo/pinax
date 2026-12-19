import Foundation
import Testing

@testable import CatalogCore

@Suite("Local compress defaults and doctor encoders")
struct LocalCompressDefaultsTests {
  private func withIsolatedSuite(
    _ body: (UserDefaults, String) throws -> Void
  ) throws {
    let suite = "pinax.tests.defaults.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults, suite)
  }

  @Test("Empty defaults read expected initial values and LocalCompressSettings")
  func defaultsSnapshot() throws {
    try withIsolatedSuite { defaults, _ in
      let snapshot = LocalCompressDefaults.load(from: defaults)
      #expect(snapshot.sameFormat == .replace)
      #expect(snapshot.sameFormatFolder == nil)
      #expect(snapshot.changedFormat == .beside)
      #expect(snapshot.changedFormatFolder == nil)
      #expect(snapshot.quality == .default)
      #expect(snapshot.longestEdge == nil)
      #expect(snapshot.convertTo == .keepFormat)
      #expect(snapshot.adaptive == true)
      #expect(snapshot.keepsLarger == false)
      #expect(snapshot.downscale == 1)
      #expect(snapshot.keepsMetadata == false)
      #expect(snapshot.retentionDays == 7)
      #expect(snapshot.retention == 7 * 86_400)
      #expect(snapshot.historyRetention == .ninetyDays)
      #expect(snapshot.includeCompressHistory == true)
      #expect(snapshot.convertsToJPEG == ConvertibleFormat.defaults)
      #expect(snapshot.placement == .default)
      #expect(snapshot.settings == .default)
    }
  }

  @Test("Custom values, bounds clamping, and settings mapping")
  func customValues() throws {
    try withIsolatedSuite { defaults, suite in
      let sameFolder = URL(fileURLWithPath: "/tmp/pinax-same-\(UUID().uuidString)", isDirectory: true)
      let changedFolder = URL(
        fileURLWithPath: "/tmp/pinax-changed-\(UUID().uuidString)", isDirectory: true)

      defaults.set(LocalCompressSameFormatChoice.folder.rawValue, forKey: LocalCompressDefaults.Keys.sameFormat)
      defaults.set(sameFolder.path, forKey: LocalCompressDefaults.Keys.sameFormatFolder)
      defaults.set(
        LocalCompressChangedFormatChoice.folder.rawValue,
        forKey: LocalCompressDefaults.Keys.changedFormat)
      defaults.set(changedFolder.path, forKey: LocalCompressDefaults.Keys.changedFormatFolder)
      defaults.set(60, forKey: LocalCompressDefaults.Keys.compression)
      defaults.set(1600, forKey: LocalCompressDefaults.Keys.longestEdge)
      defaults.set(LocalCompressConvertTo.jpeg.rawValue, forKey: LocalCompressDefaults.Keys.convertTo)
      defaults.set(false, forKey: LocalCompressDefaults.Keys.adaptive)
      defaults.set(true, forKey: LocalCompressDefaults.Keys.keepsLarger)
      defaults.set(0.5, forKey: LocalCompressDefaults.Keys.downscale)
      defaults.set(false, forKey: LocalCompressDefaults.Keys.keepsMetadata)
      defaults.set(14, forKey: LocalCompressDefaults.Keys.retentionDays)
      defaults.set(LocalHistoryRetention.oneYear.rawValue, forKey: LocalCompressDefaults.Keys.historyRetention)
      defaults.set(false, forKey: LocalCompressDefaults.Keys.includeCompressHistory)

      let snapshot = LocalCompressDefaults.load(
        environment: [LocalCompressDefaults.suiteEnvKey: suite])
      #expect(snapshot.sameFormat == .folder)
      #expect(snapshot.sameFormatFolder == sameFolder)
      #expect(snapshot.changedFormat == .folder)
      #expect(snapshot.changedFormatFolder == changedFolder)
      #expect(snapshot.quality == CompressionQuality(60))
      #expect(snapshot.longestEdge == 1600)
      #expect(snapshot.convertTo == .jpeg)
      #expect(snapshot.adaptive == false)
      #expect(snapshot.keepsLarger == true)
      #expect(snapshot.downscale == 0.5)
      #expect(snapshot.keepsMetadata == false)
      #expect(snapshot.retentionDays == 14)
      #expect(snapshot.retention == 14 * 86_400)
      #expect(snapshot.historyRetention == .oneYear)
      #expect(snapshot.includeCompressHistory == false)

      let settings = snapshot.settings
      #expect(settings.output == .jpeg)
      #expect(settings.keepsLarger == true)
      #expect(settings.downscale == 0.5)
      #expect(
        settings.placement
          == LocalPlacement(sameFormat: .folder(sameFolder), changedFormat: .folder(changedFolder)))
      #expect(settings.options.quality == 60)
      #expect(settings.options.longestEdge == 1600)
      #expect(settings.options.removesMetadata == true)
      #expect(settings.options.convertsToJPEG == LocalCompressDefaults.keepFormatConversions)

      // Out-of-range values fall back or clamp safely.
      defaults.set(20_000, forKey: LocalCompressDefaults.Keys.longestEdge)
      defaults.set(0.33, forKey: LocalCompressDefaults.Keys.downscale)
      defaults.set(99, forKey: LocalCompressDefaults.Keys.retentionDays)
      defaults.set(2, forKey: LocalCompressDefaults.Keys.compression)
      let clamped = LocalCompressDefaults.load(from: defaults)
      #expect(clamped.longestEdge == 16_384)
      #expect(clamped.downscale == 1)
      #expect(clamped.settings.downscale == nil)
      #expect(clamped.retentionDays == LocalCompressDefaults.defaultRetentionDays)
      #expect(clamped.quality == CompressionQuality(5))

      defaults.set(150, forKey: LocalCompressDefaults.Keys.compression)
      #expect(LocalCompressDefaults.load(from: defaults).quality == CompressionQuality(100))

      defaults.set(0, forKey: LocalCompressDefaults.Keys.longestEdge)
      #expect(LocalCompressDefaults.load(from: defaults).longestEdge == nil)
    }
  }

  @Test("Legacy quality migrates to compression strength and Keys.compression takes precedence")
  func legacyQualityMigration() throws {
    try withIsolatedSuite { defaults, _ in
      for (legacy, expected) in [(100, 5), (95, 5), (85, 30), (75, 43), (60, 62), (40, 78)] {
        defaults.removeObject(forKey: LocalCompressDefaults.Keys.compression)
        defaults.set(legacy, forKey: LocalCompressDefaults.Keys.quality)
        #expect(
          LocalCompressDefaults.load(from: defaults).quality == CompressionQuality(expected),
          "legacy \(legacy) -> \(expected)")
      }

      // Saving writes Keys.compression, which overrides untouched legacy Keys.quality.
      defaults.set(85, forKey: LocalCompressDefaults.Keys.quality)
      LocalCompressDefaults.save(CompressionQuality(64), to: defaults)
      #expect(defaults.object(forKey: LocalCompressDefaults.Keys.compression) as? Int == 64)
      #expect(LocalCompressDefaults.load(from: defaults).quality == CompressionQuality(64))
    }
  }

  @Test("WebP convertTo and default metadata/savings settings map as expected")
  func webpAndDefaultRules() throws {
    #expect(LocalCompressConvertTo.allCases.contains(.webp))
    #expect(LocalOutputFormat.allCases.contains(.webp))
    #expect(LocalOutputFormat.webp.displayName == "WebP")

    let defaultSettings = LocalCompressSettings.default
    #expect(LocalCompressSettings.defaultOptions.removesMetadata == true)
    #expect(defaultSettings.options.removesMetadata == true)
    for format in LocalOutputFormat.allCases {
      let settings = LocalCompressSettings(output: format)
      #expect(settings.formatRules.requiresMinimumSavings == false)
    }
    let webpSettings = LocalCompressSettings(output: .webp, keepsLarger: true)
    #expect(webpSettings.formatRules.prefersWebP == true)
    #expect(webpSettings.formatRules.keepsAnySize == true)
    #expect(webpSettings.formatRules.requiresMinimumSavings == false)

    try withIsolatedSuite { defaults, _ in
      defaults.set(LocalCompressConvertTo.webp.rawValue, forKey: LocalCompressDefaults.Keys.convertTo)
      let snapshot = LocalCompressDefaults.load(from: defaults)
      #expect(snapshot.convertTo == .webp)
      #expect(snapshot.settings.output == .webp)
      #expect(snapshot.settings.options.removesMetadata == true)

      defaults.set(true, forKey: LocalCompressDefaults.Keys.keepsMetadata)
      #expect(LocalCompressDefaults.load(from: defaults).settings.options.removesMetadata == false)
    }
  }

  @Test("Legacy convertsToJPEG migrates adaptive state when adaptive key is absent")
  func legacyConvertsToJPEG() throws {
    try withIsolatedSuite { defaults, _ in
      // Without png in convertsToJPEG, adaptive starts false.
      defaults.set(["heic", "tiff"], forKey: LocalCompressDefaults.Keys.convertsToJPEG)
      let withoutPNG = LocalCompressDefaults.load(from: defaults)
      #expect(withoutPNG.adaptive == false)
      #expect(withoutPNG.convertsToJPEG == LocalCompressDefaults.keepFormatConversions)
      #expect(withoutPNG.settings.options.convertsToJPEG == LocalCompressDefaults.keepFormatConversions)

      // With png in convertsToJPEG, adaptive starts true.
      defaults.set(["heic", "png"], forKey: LocalCompressDefaults.Keys.convertsToJPEG)
      let withPNG = LocalCompressDefaults.load(from: defaults)
      #expect(withPNG.adaptive == true)
      #expect(withPNG.convertsToJPEG == ConvertibleFormat.defaults)

      // Explicit adaptive key overrides the legacy list.
      defaults.set(false, forKey: LocalCompressDefaults.Keys.adaptive)
      let overridden = LocalCompressDefaults.load(from: defaults)
      #expect(overridden.adaptive == false)
    }
  }

  @Test("Folder placement falls back to defaults when no folder is chosen")
  func folderFallback() throws {
    try withIsolatedSuite { defaults, _ in
      defaults.set(
        LocalCompressSameFormatChoice.folder.rawValue,
        forKey: LocalCompressDefaults.Keys.sameFormat)
      defaults.set(
        LocalCompressChangedFormatChoice.folder.rawValue,
        forKey: LocalCompressDefaults.Keys.changedFormat)

      let noFolders = LocalCompressDefaults.load(from: defaults)
      #expect(noFolders.sameFormat == .folder)
      #expect(noFolders.changedFormat == .folder)
      #expect(noFolders.sameFormatFolder == nil)
      #expect(noFolders.changedFormatFolder == nil)
      #expect(noFolders.placement == LocalPlacement(sameFormat: .replace, changedFormat: .nextTo))

      // Empty strings also fall back rather than resolving to the working directory.
      defaults.set("", forKey: LocalCompressDefaults.Keys.sameFormatFolder)
      defaults.set("", forKey: LocalCompressDefaults.Keys.changedFormatFolder)
      let emptyStrings = LocalCompressDefaults.load(from: defaults)
      #expect(emptyStrings.sameFormatFolder == nil)
      #expect(emptyStrings.changedFormatFolder == nil)
      #expect(emptyStrings.placement == .default)
    }
  }

  @Test("CatalogDoctor encoders check reports pass when both exist and non-blocking warning otherwise")
  func doctorEncodersCheck() throws {
    let both = CatalogDoctor.encodersCheck(
      environment: ["PINAX_CJPEG": "/opt/bin/cjpeg", "PINAX_OXIPNG": "/opt/bin/oxipng"],
      isExecutable: { _ in true })
    #expect(both.name == "encoders")
    #expect(both.status == .pass)
    #expect(both.detail == "cjpeg: /opt/bin/cjpeg, oxipng: /opt/bin/oxipng")

    let missingCjpeg = CatalogDoctor.encodersCheck(
      environment: ["PINAX_CJPEG": "/missing/cjpeg", "PINAX_OXIPNG": "/opt/bin/oxipng"],
      isExecutable: { $0 == "/opt/bin/oxipng" })
    #expect(missingCjpeg.name == "encoders")
    #expect(missingCjpeg.status == .warning)
    #expect(missingCjpeg.detail.contains("cjpeg:") && missingCjpeg.detail.contains("ImageIO"))
    #expect(missingCjpeg.detail.contains("oxipng: /opt/bin/oxipng"))

    let missingOxipng = CatalogDoctor.encodersCheck(
      environment: ["PINAX_CJPEG": "/opt/bin/cjpeg", "PINAX_OXIPNG": "/missing/oxipng"],
      isExecutable: { $0 == "/opt/bin/cjpeg" })
    #expect(missingOxipng.name == "encoders")
    #expect(missingOxipng.status == .warning)
    #expect(missingOxipng.detail.contains("cjpeg: /opt/bin/cjpeg"))
    #expect(missingOxipng.detail.contains("oxipng:") && missingOxipng.detail.contains("ImageIO"))

    let missingBoth = CatalogDoctor.encodersCheck(
      environment: ["PINAX_CJPEG": "/missing/cjpeg", "PINAX_OXIPNG": "/missing/oxipng"],
      isExecutable: { _ in false })
    #expect(missingBoth.name == "encoders")
    #expect(missingBoth.status == .warning)
    #expect(missingBoth.detail.contains("cjpeg:") && missingBoth.detail.contains("oxipng:"))
    #expect(missingBoth.detail.contains("ImageIO"))
    #expect(missingBoth.status != .failure)

    // Bundle / executable / libexec / Homebrew search order works without falling back past a set env var.
    let bundleFound = CatalogDoctor.encodersCheck(
      environment: [:],
      bundleURL: URL(fileURLWithPath: "/Applications/Pinax.app"),
      executableURL: URL(fileURLWithPath: "/opt/pinax/bin/pinax"),
      isExecutable: { $0.hasPrefix("/Applications/Pinax.app/Contents/Helpers/") })
    #expect(bundleFound.status == .pass)
    #expect(
      bundleFound.detail
        == "cjpeg: /Applications/Pinax.app/Contents/Helpers/cjpeg, oxipng: /Applications/Pinax.app/Contents/Helpers/oxipng")

    let libexecFound = CatalogDoctor.encodersCheck(
      environment: [:],
      bundleURL: URL(fileURLWithPath: "/opt/pinax/bin"),
      executableURL: URL(fileURLWithPath: "/opt/pinax/bin/pinax"),
      isExecutable: { $0.hasPrefix("/opt/pinax/libexec/pinax/") })
    #expect(libexecFound.status == .pass)
    #expect(
      libexecFound.detail
        == "cjpeg: /opt/pinax/libexec/pinax/cjpeg, oxipng: /opt/pinax/libexec/pinax/oxipng")

    let siblingVsHomebrew = CatalogDoctor.encodersCheck(
      environment: [:],
      bundleURL: URL(fileURLWithPath: "/opt/pinax/bin"),
      executableURL: URL(fileURLWithPath: "/opt/pinax/bin/pinax"),
      isExecutable: {
        $0 == "/opt/pinax/bin/cjpeg" || $0 == "/usr/local/bin/oxipng"
      })
    #expect(siblingVsHomebrew.status == .pass)
    #expect(
      siblingVsHomebrew.detail
        == "cjpeg: /opt/pinax/bin/cjpeg, oxipng: /usr/local/bin/oxipng")

    // Invalid non-empty env override stops without falling back to Homebrew.
    let noEnvFallback = CatalogDoctor.encodersCheck(
      environment: ["PINAX_CJPEG": "/nonexistent/cjpeg"],
      bundleURL: URL(fileURLWithPath: "/opt/pinax/bin"),
      executableURL: nil,
      isExecutable: { $0 == "/opt/homebrew/opt/mozjpeg/bin/cjpeg" || $0 == "/opt/homebrew/bin/oxipng" })
    #expect(noEnvFallback.status == .warning)
    #expect(noEnvFallback.detail.contains("cjpeg: missing (falls back to ImageIO)"))
    #expect(noEnvFallback.detail.contains("oxipng: /opt/homebrew/bin/oxipng"))
  }
}

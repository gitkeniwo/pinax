import ArgumentParser
import CatalogCore
import Foundation
import Testing

@testable import pinax

@Suite("Shared CLI compression arguments and doctor encoder check", .timeLimit(.minutes(2)))
struct CompressionArgumentsTests {
  // MARK: - ScaleFactor

  @Test("ScaleFactor parses percentages, decimals, and none, and rejects out-of-range values")
  func scaleFactorParsing() {
    #expect(ScaleFactor(argument: "75%")?.factor == 0.75)
    #expect(ScaleFactor(argument: "50%")?.factor == 0.5)
    #expect(ScaleFactor(argument: "25%")?.factor == 0.25)
    #expect(ScaleFactor(argument: "12.5%")?.factor == 0.125)
    #expect(ScaleFactor(argument: "100%")?.factor == nil)
    #expect(ScaleFactor(argument: "100%") == ScaleFactor(factor: nil))

    #expect(ScaleFactor(argument: "0.75")?.factor == 0.75)
    #expect(ScaleFactor(argument: "0.5")?.factor == 0.5)
    #expect(ScaleFactor(argument: "0.25")?.factor == 0.25)
    #expect(ScaleFactor(argument: "1")?.factor == nil)
    #expect(ScaleFactor(argument: "1.0")?.factor == nil)
    #expect(ScaleFactor(argument: "none")?.factor == nil)
    #expect(ScaleFactor(argument: "NONE")?.factor == nil)

    for invalid in [
      "", "  ", "0", "0%", "-0.5", "-25%", "1.01", "101%", "75", "%", "50 %", "abc", "NaN", "inf",
      "nan%",
    ] {
      #expect(ScaleFactor(argument: invalid) == nil, "should reject '\(invalid)'")
    }
  }

  // MARK: - PlacementChoice

  @Test("PlacementChoice parses replace, beside/next-to, and folder paths")
  func placementChoiceParsing() {
    let replace = PlacementChoice(argument: "replace")
    #expect(replace == .replace)
    #expect(replace?.sameFormatPlacement == .replace)
    #expect(replace?.changedFormatPlacement == .replace)
    #expect(PlacementChoice(argument: "Replace") == .replace)

    for alias in ["beside", "next-to", "Next-To"] {
      let parsed = PlacementChoice(argument: alias)
      #expect(parsed == .beside, "\(alias)")
      #expect(parsed?.sameFormatPlacement == .suffix(SameFormatPlacement.defaultSuffix))
      #expect(parsed?.changedFormatPlacement == .nextTo)
    }

    let absolute = PlacementChoice(argument: "/tmp/pinax-out")
    #expect(absolute == .folder(URL(fileURLWithPath: "/tmp/pinax-out", isDirectory: true)))
    #expect(
      absolute?.sameFormatPlacement
        == .folder(URL(fileURLWithPath: "/tmp/pinax-out", isDirectory: true)))
    #expect(
      absolute?.changedFormatPlacement
        == .folder(URL(fileURLWithPath: "/tmp/pinax-out", isDirectory: true)))

    let tilde = PlacementChoice(argument: "~/Pictures/Compressed")
    let expanded = ("~/Pictures/Compressed" as NSString).expandingTildeInPath
    #expect(tilde == .folder(URL(fileURLWithPath: expanded, isDirectory: true)))

    #expect(PlacementChoice(argument: "") == nil)
    #expect(PlacementChoice(argument: "   ") == nil)
  }

  // MARK: - LongestEdge

  @Test("LongestEdge parses positive pixel counts and none")
  func longestEdgeParsing() {
    #expect(LongestEdge(argument: "2048")?.pixels == 2048)
    #expect(LongestEdge(argument: "900")?.pixels == 900)
    #expect(LongestEdge(argument: "none")?.pixels == nil)
    #expect(LongestEdge(argument: "NONE")?.pixels == nil)

    for invalid in ["", "0", "-1", "big", "10.5"] {
      #expect(LongestEdge(argument: invalid) == nil, "should reject '\(invalid)'")
    }
  }

  // MARK: - CompressionQuality, LegacyCompressionQuality & CompressionOutputFormat

  @Test("CompressionQuality parses 5...100, normal, aggressive, and legacy names")
  func compressionStrengthParsing() {
    #expect(CompressionQuality(argument: "5")?.percent == 5)
    #expect(CompressionQuality(argument: "30")?.percent == 30)
    #expect(CompressionQuality(argument: "64")?.percent == 64)
    #expect(CompressionQuality(argument: "100")?.percent == 100)
    #expect(CompressionQuality(argument: "normal")?.percent == 30)
    #expect(CompressionQuality(argument: "Normal")?.percent == 30)
    #expect(CompressionQuality(argument: "aggressive")?.percent == 64)
    #expect(CompressionQuality(argument: "AGGRESSIVE")?.percent == 64)

    for invalid in ["", "4", "0", "-1", "101", "30.5", "best"] {
      #expect(CompressionQuality(argument: invalid) == nil, "should reject '\(invalid)'")
    }
  }

  @Test("LegacyCompressionQuality converts 40...100 and high/medium/small")
  func legacyQualityParsing() {
    #expect(LegacyCompressionQuality(argument: "85")?.quality.percent == 30)
    #expect(LegacyCompressionQuality(argument: "75")?.quality.percent == 43)
    #expect(LegacyCompressionQuality(argument: "60")?.quality.percent == 62)
    #expect(LegacyCompressionQuality(argument: "40")?.quality.percent == 78)
    #expect(LegacyCompressionQuality(argument: "100")?.quality.percent == 5)
    #expect(LegacyCompressionQuality(argument: "high")?.quality.percent == 30)
    #expect(LegacyCompressionQuality(argument: "medium")?.quality.percent == 43)
    #expect(LegacyCompressionQuality(argument: "small")?.quality.percent == 62)

    for invalid in ["", "39", "30", "0", "-1", "101", "85.5", "normal", "aggressive", "best"] {
      #expect(LegacyCompressionQuality(argument: invalid) == nil, "should reject '\(invalid)'")
    }
  }

  @Test("CompressionOutputFormat parses automatic, auto, and webp")
  func compressionOutputFormatParsing() {
    #expect(CompressionOutputFormat(argument: "automatic") == .automatic)
    #expect(CompressionOutputFormat(argument: "auto") == .automatic)
    #expect(CompressionOutputFormat(argument: "webp") == .webp)
    #expect(CompressionOutputFormat(argument: "WEBP") == .webp)

    for invalid in ["", "jpeg", "png", "keep"] {
      #expect(CompressionOutputFormat(argument: invalid) == nil, "should reject '\(invalid)'")
    }
  }

  // MARK: - MetadataPreference & shared help

  @Test("MetadataPreference parses --strip-metadata and --keep-metadata with uncluttered help")
  func metadataPreferenceFlag() throws {
    struct Probe: ParsableCommand {
      @Flag(help: "Metadata handling.")
      var metadata: MetadataPreference?

      @Option(help: ArgumentHelp(CompressionQuality.cliHelp))
      var compression: CompressionQuality?
    }

    let stripped = try Probe.parse(["--strip-metadata"])
    #expect(stripped.metadata == .stripMetadata)
    #expect(stripped.metadata?.removesMetadata == true)

    let kept = try Probe.parse(["--keep-metadata"])
    #expect(kept.metadata == .keepMetadata)
    #expect(kept.metadata?.removesMetadata == false)

    func flatHelp(_ text: String) -> String {
      text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let help = flatHelp(Probe.helpMessage())
    #expect(help.contains("--strip-metadata/--keep-metadata"))
    #expect(help.contains("5 to 100 (normal=30, aggressive=64; default 30)."))
    #expect(flatHelp(CompressFilesCommand.helpMessage()).contains(CompressionQuality.cliHelp))
    #expect(flatHelp(OptimizeCommand.helpMessage()).contains(CompressionQuality.cliHelp))
    #expect(flatHelp(ProjectSet.helpMessage()).contains(CompressionQuality.cliHelp))
    #expect(flatHelp(UploadCommand.helpMessage()).contains(CompressionQuality.cliHelp))
  }

  // MARK: - DoctorCommand encoder check

  @Test("pinax doctor reports external encoders when present and warns non-blockingly when missing")
  func doctorCommandEncoders() throws {
    let (_, directory) = try makeCLITestDatabase()
    defer { try? FileManager.default.removeItem(at: directory) }

    let bin = directory.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let cjpeg = bin.appendingPathComponent("cjpeg")
    let oxipng = bin.appendingPathComponent("oxipng")
    for script in [cjpeg, oxipng] {
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    func encodersCheck(env: [String: String]) throws -> (statusCode: Int32, check: [String: Any], table: CLIProcess.Result) {
      let json = try CLIProcess.run(["doctor", "--format", "json"], in: directory, environment: env)
      let doc = try #require(
        JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any])
      let checks = try #require(doc["checks"] as? [[String: Any]])
      let encoders = try #require(checks.first { ($0["name"] as? String) == "encoders" })
      let table = try CLIProcess.run(["doctor"], in: directory, environment: env)
      return (json.status, encoders, table)
    }

    let bothFound = try encodersCheck(env: [
      "PINAX_CJPEG": cjpeg.path,
      "PINAX_OXIPNG": oxipng.path,
    ])
    #expect(bothFound.statusCode == 0)
    #expect(bothFound.check["status"] as? String == "pass")
    #expect(
      bothFound.check["detail"] as? String == "cjpeg: \(cjpeg.path), oxipng: \(oxipng.path)")
    #expect(bothFound.table.status == 0)
    #expect(
      bothFound.table.stdout.contains(
        "PASS\tencoders\tcjpeg: \(cjpeg.path), oxipng: \(oxipng.path)"))

    let missingCjpeg = try encodersCheck(env: [
      "PINAX_CJPEG": directory.appendingPathComponent("missing-cjpeg").path,
      "PINAX_OXIPNG": oxipng.path,
    ])
    #expect(missingCjpeg.statusCode == 0)
    #expect(missingCjpeg.check["status"] as? String == "warning")
    let partialDetail = try #require(missingCjpeg.check["detail"] as? String)
    #expect(partialDetail.contains("cjpeg:") && partialDetail.contains("ImageIO"))
    #expect(partialDetail.contains("oxipng: \(oxipng.path)"))
    #expect(missingCjpeg.table.status == 0)
    #expect(missingCjpeg.table.stderr.contains("WARNING\tencoders\t"))

    let missingBoth = try encodersCheck(env: [
      "PINAX_CJPEG": directory.appendingPathComponent("missing-cjpeg").path,
      "PINAX_OXIPNG": directory.appendingPathComponent("missing-oxipng").path,
    ])
    #expect(missingBoth.statusCode == 0)
    #expect(missingBoth.check["status"] as? String == "warning")
    let noneDetail = try #require(missingBoth.check["detail"] as? String)
    #expect(noneDetail.contains("cjpeg:") && noneDetail.contains("oxipng:"))
    #expect(noneDetail.contains("ImageIO"))
    #expect(missingBoth.table.status == 0)
  }
}
